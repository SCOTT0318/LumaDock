import AppKit
import Combine

enum DisplayFeatureKind: String, CaseIterable, Codable, Sendable {
    case brightness, contrast, volume, input, preset, red, green, blue, sharpness

    fileprivate var code: UInt8 {
        switch self {
        case .brightness: return 0x10
        case .contrast: return 0x12
        case .volume: return 0x62
        case .input: return 0x60
        case .preset: return 0x14
        case .red: return 0x16
        case .green: return 0x18
        case .blue: return 0x1A
        case .sharpness: return 0x87
        }
    }

    var title: String {
        switch self {
        case .brightness: return "밝기"
        case .contrast: return "명암"
        case .volume: return "스피커 볼륨"
        case .input: return "입력 소스"
        case .preset: return "색상 프리셋"
        case .red: return "빨강 게인"
        case .green: return "초록 게인"
        case .blue: return "파랑 게인"
        case .sharpness: return "선명도"
        }
    }

    fileprivate var isDiscrete: Bool { self == .input || self == .preset }
}

struct DisplayFeature: Identifiable, Sendable {
    var id: DisplayFeatureKind { kind }
    let kind: DisplayFeatureKind
    var current: Int
    var choices: [Int] = []
    var title: String { kind.title }
    fileprivate var maximum = 100
    fileprivate var usesAppleBrightness = false

    func label(for value: Int) -> String {
        let inputs = [1: "VGA 1", 2: "VGA 2", 3: "DVI 1", 4: "DVI 2", 15: "DisplayPort 1",
                      16: "DisplayPort 2", 17: "HDMI 1", 18: "HDMI 2"]
        let presets = [1: "sRGB", 2: "모니터 기본 색상", 3: "4000 K", 4: "5000 K", 5: "6500 K",
                       6: "7500 K", 7: "8200 K", 8: "9300 K", 9: "10000 K", 10: "11500 K",
                       11: "사용자 설정 1", 12: "사용자 설정 2", 13: "사용자 설정 3"]
        if kind == .input { return inputs[value] ?? String(format: "입력 0x%02X", value) }
        if kind == .preset { return presets[value] ?? String(format: "프리셋 0x%02X", value) }
        return "\(value)%"
    }
}

// A connection represents the selected physical port, and expires on a rescan.
// Only the serial hardware queue calls its mutable methods.
private final class DisplayConnection: @unchecked Sendable {
    let handle: OpaquePointer
    var faulted = false
    var cachedHDMIFeatures: [DisplayFeature]?

    func remember(_ kind: DisplayFeatureKind, value: Int) {
        if let index = cachedHDMIFeatures?.firstIndex(where: { $0.kind == kind }) {
            cachedHDMIFeatures?[index].current = value
        }
    }

    init?(_ display: CGDirectDisplayID) {
        guard let opened = LDOpenDisplay(display) else { return nil }
        handle = opened
    }
    deinit { LDCloseDisplay(handle) }

    func feature(_ kind: DisplayFeatureKind, choices: [Int] = []) -> DisplayFeature? {
        var current: UInt16 = 0, maximum: UInt16 = 0
        guard LDGetVCP(handle, kind.code, &current, &maximum) else { return nil }
        if kind.isDiscrete {
            guard !choices.isEmpty else { return nil }
            return DisplayFeature(kind: kind, current: Int(current), choices: choices)
        }
        guard maximum > 0, current <= maximum else { return nil }
        let percent = Int((Double(current) * 100 / Double(maximum)).rounded())
        return DisplayFeature(kind: kind, current: percent, maximum: Int(maximum))
    }

    func capabilities() -> [UInt8: [Int]] {
        var buffer = [CChar](repeating: 0, count: 8192)
        guard LDReadCapabilities(handle, &buffer, buffer.count) else { return [:] }
        return parseCapabilities(String(cString: buffer))
    }
}

// Read only the direct children of vcp(...). Numbers inside an enum or table
// are possible values and must never be interpreted as additional VCP features.
func parseCapabilities(_ capabilities: String) -> [UInt8: [Int]] {
    guard let start = capabilities.range(of: #"\bvcp\s*\("#, options: [.regularExpression, .caseInsensitive]) else { return [:] }
    let chars = Array(capabilities[start.upperBound...])
    var i = 0, result: [UInt8: [Int]] = [:]
    while i < chars.count {
        if chars[i] == ")" { return result }
        if chars[i].isWhitespace { i += 1; continue }
        let token = i
        while i < chars.count && chars[i].isHexDigit { i += 1 }
        guard i > token, i - token <= 2, let code = UInt8(String(chars[token..<i]), radix: 16) else { return [:] }
        while i < chars.count && chars[i].isWhitespace { i += 1 }
        var values: [Int] = []
        if i < chars.count && chars[i] == "(" {
            let begin = i + 1
            var depth = 1, nested = false
            i += 1
            while i < chars.count && depth > 0 {
                if chars[i] == "(" { depth += 1; nested = true }
                if chars[i] == ")" { depth -= 1 }
                i += 1
            }
            guard depth == 0 else { return [:] }
            if !nested {
                for token in String(chars[begin..<(i - 1)]).split(whereSeparator: { $0.isWhitespace }) {
                    if token.count <= 4, token.allSatisfy(\.isHexDigit), let value = Int(token, radix: 16), !values.contains(value) {
                        values.append(value)
                    }
                }
            }
        }
        var merged = result[code] ?? []
        for value in values where !merged.contains(value) { merged.append(value) }
        result[code] = merged
    }
    return [:]
}

struct DockMonitor: Identifiable, Sendable {
    let id: String
    let displayID: CGDirectDisplayID
    let name: String
    let frame: CGRect
    let isBuiltin: Bool
    var features: [DisplayFeature] = []
    var status = ""
    var reportedCodes: [UInt8] = []
    fileprivate var connection: DisplayConnection?

    fileprivate func readAppleBrightness() -> Int? {
        var brightness: Float = 0
        return LDGetAppleBrightness(displayID, &brightness) ? Int((brightness * 100).rounded()) : nil
    }

    fileprivate func discovered(appleBrightness: Int?, safeHDMI: Bool, previous: DockMonitor?) -> DockMonitor {
        var monitor = self
        if let appleBrightness {
            monitor.features.append(DisplayFeature(kind: .brightness, current: appleBrightness, usesAppleBrightness: true))
        }
        guard let port = DisplayConnection(displayID) else {
            monitor.status = monitor.features.isEmpty ? "모니터의 DDC/CI 설정과 연결 방식을 확인하세요." : "macOS 밝기 제어"
            return monitor
        }
        monitor.connection = port
        let safe = safeHDMI && LDIsHDMI(port.handle)
        if let prior = previous?.connection, LDConnectionID(prior.handle) == LDConnectionID(port.handle) {
            if prior.faulted {
                port.faulted = true
                monitor.status = "모니터 통신이 중단되었습니다. 연결을 확인한 후 다시 검색하세요."
                return monitor
            }
            if safe, LDConnectionID(port.handle) != 0, let cached = prior.cachedHDMIFeatures {
                port.cachedHDMIFeatures = cached
                monitor.features += cached.filter { item in !monitor.features.contains(where: { $0.kind == item.kind }) }
                monitor.status = "HDMI 안정 모드 · 밝기와 명암만 조회합니다."
                return monitor
            }
        }
        for kind: DisplayFeatureKind in [.brightness, .contrast] {
            if !monitor.features.contains(where: { $0.kind == kind }), let feature = port.feature(kind) {
                monitor.features.append(feature)
            }
        }
        if safe {
            port.cachedHDMIFeatures = monitor.features.filter { !$0.usesAppleBrightness }
            if monitor.features.isEmpty { port.faulted = true }
        } else {
            let caps = port.capabilities()
            monitor.reportedCodes = caps.keys.sorted()
            for kind in DisplayFeatureKind.allCases where kind != .brightness && kind != .contrast {
                if let choices = caps[kind.code], let feature = port.feature(kind, choices: choices) {
                    monitor.features.append(feature)
                }
            }
        }
        if monitor.features.isEmpty {
            monitor.status = "제어 값을 읽을 수 없습니다. 모니터에서 DDC/CI를 켜고 다시 검색하세요."
        } else if safe {
            monitor.status = "HDMI 안정 모드 · 밝기와 명암만 조회합니다."
        } else {
            monitor.status = "DDC/CI 연결됨"
        }
        return monitor
    }

    fileprivate static func currentID(_ display: CGDirectDisplayID) -> String {
        if let uuid = CGDisplayCreateUUIDFromDisplayID(display)?.takeRetainedValue() {
            return CFUUIDCreateString(nil, uuid) as String
        }
        return "display-\(display)"
    }

    // Validate identity again just before a delayed write, after hotplug or wake.
    fileprivate func write(_ feature: DisplayFeature, value: Int) -> Int? {
        guard CGDisplayIsOnline(displayID) != 0, Self.currentID(displayID) == id else { return nil }
        if feature.usesAppleBrightness {
            return LDSetAppleBrightness(displayID, Float(value) / 100) ? value : nil
        }
        guard let port = connection, !port.faulted else { return nil }
        let raw = feature.kind.isDiscrete ? value : Int((Double(value * feature.maximum) / 100).rounded())
        guard let target = UInt16(exactly: raw), LDSetVCP(port.handle, feature.kind.code, target) else {
            port.faulted = true
            return nil
        }
        let applied = feature.kind == .brightness ? Int((Double(raw) * 100 / Double(feature.maximum)).rounded()) : value
        port.remember(feature.kind, value: applied)
        return applied
    }

    fileprivate func readBrightness() -> Int? {
        guard CGDisplayIsOnline(displayID) != 0, Self.currentID(displayID) == id,
              let port = connection, !port.faulted else { return nil }
        guard let confirmed = port.feature(.brightness) else {
            port.faulted = true
            return nil
        }
        port.remember(.brightness, value: confirmed.current)
        return confirmed.current
    }
}

@MainActor
final class DisplayController: ObservableObject {
    private struct WriteRequest: Sendable {
        let monitor: DockMonitor
        let feature: DisplayFeature
        let target: Int
        let generation: Int
        let revision: Int
        var key: String { monitor.id + "/" + feature.kind.rawValue }
    }

    @Published private(set) var monitors: [DockMonitor] = []
    @Published private(set) var isScanning = false
    var hdmiSafeMode = UserDefaults.standard.object(forKey: "hdmiSafeMode") as? Bool ?? true
    private let demo: Bool
    private let hardware = DispatchQueue(label: "org.lumadock.displays", qos: .userInitiated)
    private let nativeHardware = DispatchQueue(label: "org.lumadock.apple-brightness", qos: .userInitiated)
    private var nextScanAutomatic: Bool?
    private var sampleInFlight = false
    private var sampleGeneration = 0
    private var lastSystemValue: [String: Int] = [:]
    private var suppressSamplingUntil: [String: TimeInterval] = [:]
    private(set) var scanGeneration = 0
    private(set) var hasScanned = false
    private var unconfirmedWrites = Set<String>()
    let confirmedValuesChanged = PassthroughSubject<Void, Never>()
    var valuesAreSettled: Bool { hasScanned && !isScanning && unconfirmedWrites.isEmpty }

    var nativePanelID: String? {
        monitors.first { $0.isBuiltin && $0.features.contains(where: { $0.kind == .brightness && $0.usesAppleBrightness }) }?.id
    }

    func hasPendingBrightness(on id: String) -> Bool {
        unconfirmedWrites.contains(id + "/" + DisplayFeatureKind.brightness.rawValue)
    }
    private var scheduledWork: [String: DispatchWorkItem] = [:]
    private var pendingBrightnessWrites: [String: WriteRequest] = [:]
    private var brightnessWritesInFlight = Set<String>()
    private var revisions: [String: Int] = [:]

    init(demo: Bool = false) { self.demo = demo }

    private nonisolated static func deliverOnMain(_ action: @escaping @MainActor () -> Void) {
        // Keep draining hardware writes while AppKit tracks a dragged slider.
        let loop = CFRunLoopGetMain()
        CFRunLoopPerformBlock(loop, RunLoop.Mode.common.rawValue as CFString) { MainActor.assumeIsolated(action) }
        CFRunLoopWakeUp(loop)
    }

    func refresh(automatic: Bool = false) {
        if demo {
            isScanning = true
            if monitors.isEmpty { monitors = Self.demoMonitors() }
            hasScanned = true
            isScanning = false
            confirmedValuesChanged.send()
            return
        }
        guard !isScanning else {
            nextScanAutomatic = (nextScanAutomatic ?? true) && automatic
            return
        }
        resetSystemBrightnessObservation()
        suppressSamplingUntil.removeAll()
        isScanning = true
        scanGeneration += 1
        for item in scheduledWork.values { item.cancel() }
        scheduledWork.removeAll()
        pendingBrightnessWrites.removeAll()
        brightnessWritesInFlight.removeAll()
        revisions.removeAll()
        unconfirmedWrites.removeAll()
        let screens: [DockMonitor] = NSScreen.screens.compactMap { screen in
            guard let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value else { return nil }
            return DockMonitor(id: DockMonitor.currentID(id), displayID: id, name: screen.localizedName,
                               frame: screen.frame, isBuiltin: CGDisplayIsBuiltin(id) != 0)
        }
        let safe = hdmiSafeMode
        let previous = automatic ? monitors : []
        nativeHardware.async {
            let appleReadings = screens.map { $0.readAppleBrightness() }
            self.hardware.async {
                let found = zip(screens, appleReadings).map { screen, brightness in
                    screen.discovered(appleBrightness: brightness, safeHDMI: safe, previous: previous.first { $0.id == screen.id })
                }
                Self.deliverOnMain {
                    self.monitors = found
                    for panel in found where panel.isBuiltin {
                        if let sample = panel.features.first(where: { $0.usesAppleBrightness }) {
                            self.lastSystemValue[panel.id] = sample.current
                        }
                    }
                    self.hasScanned = true
                    self.isScanning = false
                    self.confirmedValuesChanged.send()
                    if let automatic = self.nextScanAutomatic {
                        self.nextScanAutomatic = nil
                        self.refresh(automatic: automatic)
                    }
                }
            }
        }
    }

    func set(_ kind: DisplayFeatureKind, value: Int, on id: String) {
        guard !isScanning, let index = monitors.firstIndex(where: { $0.id == id }),
              let row = monitors[index].features.firstIndex(where: { $0.kind == kind }) else { return }
        let monitor = monitors[index], feature = monitor.features[row]
        guard !kind.isDiscrete || feature.choices.contains(value) else { return }
        let target = kind.isDiscrete ? value : min(100, max(0, value))
        guard feature.current != target else { return }
        monitors[index].features[row].current = target
        if demo { confirmedValuesChanged.send(); return }

        if feature.usesAppleBrightness {
            // Suppress polling while the write is queued and while Apple's transition settles.
            suppressSamplingUntil[id] = .infinity
            lastSystemValue[id] = nil
        }
        let key = id + "/" + kind.rawValue
        unconfirmedWrites.insert(key)
        let revision = (revisions[key] ?? 0) + 1
        revisions[key] = revision
        scheduledWork.removeValue(forKey: key)?.cancel()
        let request = WriteRequest(monitor: monitor, feature: feature, target: target, generation: scanGeneration, revision: revision)
        if kind == .brightness {
            // Start immediately and keep only the latest value while a write is in flight.
            pendingBrightnessWrites[key] = request
            startBrightnessWrite(for: key)
        } else {
            schedule(request, delay: kind.isDiscrete ? 0 : 0.32) { $0.performWrite(request) }
        }
    }

    private func startBrightnessWrite(for key: String) {
        guard !brightnessWritesInFlight.contains(key), let pending = pendingBrightnessWrites.removeValue(forKey: key) else { return }
        brightnessWritesInFlight.insert(key)
        performWrite(pending)
    }

    private func schedule(_ request: WriteRequest, delay: TimeInterval, action: @escaping (DisplayController) -> Void) {
        let key = request.key
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.scanGeneration == request.generation, self.revisions[key] == request.revision else { return }
            self.scheduledWork.removeValue(forKey: key)
            action(self)
        }
        scheduledWork[key] = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    private func performWrite(_ request: WriteRequest) {
        let queue = request.feature.usesAppleBrightness ? nativeHardware : hardware
        queue.async {
            let applied = request.monitor.write(request.feature, value: request.target)
            Self.deliverOnMain {
                guard self.scanGeneration == request.generation else { return }
                let key = request.key
                let isBrightness = request.feature.kind == .brightness
                if isBrightness { self.brightnessWritesInFlight.remove(key) }
                if applied != nil && isBrightness && !request.feature.usesAppleBrightness {
                    if self.revisions[key] == request.revision {
                        self.schedule(request, delay: 0.16) { $0.confirmBrightness(request) }
                    }
                } else {
                    self.finishWrite(request, confirmed: applied)
                }
                if isBrightness { self.startBrightnessWrite(for: key) }
            }
        }
    }

    private func confirmBrightness(_ request: WriteRequest) {
        // Read back after the adjustment settles so DDC reads don't slow down live writes.
        hardware.async {
            let confirmed = request.monitor.readBrightness()
            Self.deliverOnMain { self.finishWrite(request, confirmed: confirmed) }
        }
    }

    private func finishWrite(_ request: WriteRequest, confirmed: Int?) {
        let key = request.key, id = request.monitor.id, feature = request.feature
        guard scanGeneration == request.generation, let screen = monitors.firstIndex(where: { $0.id == id }) else { return }
        if let confirmed {
            guard revisions[key] == request.revision,
                  let row = monitors[screen].features.firstIndex(where: { $0.kind == feature.kind }) else { return }
            if feature.usesAppleBrightness {
                suppressSamplingUntil[id] = ProcessInfo.processInfo.systemUptime + 0.8
            }
            monitors[screen].features[row].current = confirmed
            unconfirmedWrites.remove(key)
        } else {
            let affected = monitors[screen].features.filter { $0.usesAppleBrightness == feature.usesAppleBrightness }
            guard !affected.isEmpty else { return }
            for item in affected {
                let affectedKey = id + "/" + item.kind.rawValue
                scheduledWork.removeValue(forKey: affectedKey)?.cancel()
                pendingBrightnessWrites.removeValue(forKey: affectedKey)
                unconfirmedWrites.remove(affectedKey)
                revisions.removeValue(forKey: affectedKey)
            }
            monitors[screen].features.removeAll { $0.usesAppleBrightness == feature.usesAppleBrightness }
            monitors[screen].status = "모니터 통신이 중단되었습니다. 연결을 확인한 후 다시 검색하세요."
        }
        if unconfirmedWrites.isEmpty { confirmedValuesChanged.send() }
    }

    func resetSystemBrightnessObservation() {
        sampleGeneration += 1
        lastSystemValue.removeAll()
    }

    // macOS exposes native panel brightness without event taps or Accessibility
    // permission. Poll only while enabled and establish a new baseline after our
    // own slider writes, a scan or a preference change.
    func sampleSystemBrightness(onChange: @escaping (String, Int) -> Void) {
        guard !demo, !isScanning, !sampleInFlight,
              let source = monitors.first(where: { $0.isBuiltin && $0.features.contains(where: { $0.usesAppleBrightness }) }),
              ProcessInfo.processInfo.systemUptime >= (suppressSamplingUntil[source.id] ?? 0) else { return }
        let key = source.id + "/" + DisplayFeatureKind.brightness.rawValue
        let generation = sampleGeneration, revision = revisions[key]
        sampleInFlight = true
        nativeHardware.async {
            let current = source.readAppleBrightness()
            Self.deliverOnMain {
                self.sampleInFlight = false
                guard self.sampleGeneration == generation, self.revisions[key] == revision,
                      ProcessInfo.processInfo.systemUptime >= (self.suppressSamplingUntil[source.id] ?? 0),
                      let current, let index = self.monitors.firstIndex(where: { $0.id == source.id }),
                      let row = self.monitors[index].features.firstIndex(where: { $0.usesAppleBrightness }) else { return }
                let previous = self.lastSystemValue.updateValue(current, forKey: source.id)
                if self.monitors[index].features[row].current != current {
                    self.monitors[index].features[row].current = current
                    self.confirmedValuesChanged.send()
                }
                if let previous, previous != current { onChange(source.id, current - previous) }
            }
        }
    }

    private static func demoMonitors() -> [DockMonitor] {
        let screens: [(String, CGRect, [DisplayFeatureKind])] = [
            ("DELL U2723QE", CGRect(x: 0, y: 0, width: 3840, height: 2160), DisplayFeatureKind.allCases),
            ("LG ULTRAGEAR", CGRect(x: 3840, y: 0, width: 2560, height: 1440), [.brightness, .contrast, .input, .sharpness]),
            ("내장 디스플레이", CGRect(x: 0, y: -1200, width: 1920, height: 1200), [.brightness])
        ]
        return screens.enumerated().map { i, screen in
            let features = screen.2.map { kind -> DisplayFeature in
                switch kind {
                case .input: return DisplayFeature(kind: kind, current: 15, choices: i == 0 ? [15, 17, 18] : [15, 17])
                case .preset: return DisplayFeature(kind: kind, current: 5, choices: [5, 8, 11])
                case .brightness: return DisplayFeature(kind: kind, current: 72)
                case .contrast: return DisplayFeature(kind: kind, current: 65)
                case .volume: return DisplayFeature(kind: kind, current: 30)
                default: return DisplayFeature(kind: kind, current: 50)
                }
            }
            return DockMonitor(id: "demo-\(i + 1)", displayID: UInt32(i + 10000), name: screen.0,
                               frame: screen.1, isBuiltin: i == 2, features: features, status: "데모 모니터",
                               reportedCodes: screen.2.map(\.code).sorted())
        }
    }
}
