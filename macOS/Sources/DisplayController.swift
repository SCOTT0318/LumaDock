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

    fileprivate func discovered(safeHDMI: Bool, previous: DockMonitor?) -> DockMonitor {
        var monitor = self
        var brightness: Float = 0
        if LDGetAppleBrightness(displayID, &brightness) {
            monitor.features.append(DisplayFeature(kind: .brightness, current: Int((brightness * 100).rounded()), usesAppleBrightness: true))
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
        if feature.kind == .brightness {
            guard let confirmed = port.feature(.brightness) else {
                port.faulted = true
                return nil
            }
            port.remember(feature.kind, value: confirmed.current)
            return confirmed.current
        }
        port.remember(feature.kind, value: value)
        return value
    }
}

@MainActor
final class DisplayController: ObservableObject {
    @Published private(set) var monitors: [DockMonitor] = []
    @Published private(set) var isScanning = false
    var hdmiSafeMode = UserDefaults.standard.object(forKey: "hdmiSafeMode") as? Bool ?? true
    private let demo: Bool
    private let hardware = DispatchQueue(label: "org.lumadock.displays", qos: .userInitiated)
    private var nextScanAutomatic: Bool?
    private var sampleInFlight = false
    private var sampleGeneration = 0
    private var lastSystemValue: [String: Int] = [:]
    private var suppressSamplingUntil: [String: TimeInterval] = [:]
    private var scanGeneration = 0
    private var debounce: [String: DispatchWorkItem] = [:]
    private var revisions: [String: Int] = [:]

    init(demo: Bool = false) { self.demo = demo }

    func refresh(automatic: Bool = false) {
        if demo {
            isScanning = true
            if monitors.isEmpty { monitors = Self.demoMonitors() }
            isScanning = false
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
        for item in debounce.values { item.cancel() }
        debounce.removeAll()
        revisions.removeAll()
        let screens: [DockMonitor] = NSScreen.screens.compactMap { screen in
            guard let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value else { return nil }
            return DockMonitor(id: DockMonitor.currentID(id), displayID: id, name: screen.localizedName,
                               frame: screen.frame, isBuiltin: CGDisplayIsBuiltin(id) != 0)
        }
        let safe = hdmiSafeMode
        let previous = automatic ? monitors : []
        hardware.async {
            let found = screens.map { screen in
                screen.discovered(safeHDMI: safe, previous: previous.first { $0.id == screen.id })
            }
            DispatchQueue.main.async {
                self.monitors = found
                self.isScanning = false
                if let automatic = self.nextScanAutomatic {
                    self.nextScanAutomatic = nil
                    self.refresh(automatic: automatic)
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
        guard !demo else { return }

        if feature.usesAppleBrightness {
            // Suppress polling while the write is queued and while Apple's transition settles.
            suppressSamplingUntil[id] = .infinity
            lastSystemValue[id] = nil
        }
        let key = id + "/" + kind.rawValue
        let revision = (revisions[key] ?? 0) + 1, generation = scanGeneration
        revisions[key] = revision
        debounce[key]?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.revisions[key] == revision else { return }
            self.debounce[key] = nil
            self.hardware.async {
                let confirmed = monitor.write(feature, value: target)
                DispatchQueue.main.async {
                    guard self.scanGeneration == generation, let screen = self.monitors.firstIndex(where: { $0.id == id }) else { return }
                    if feature.usesAppleBrightness && self.revisions[key] == revision {
                        self.suppressSamplingUntil[id] = ProcessInfo.processInfo.systemUptime + 0.8
                    }
                    if confirmed == nil {
                        self.monitors[screen].features.removeAll { $0.usesAppleBrightness == feature.usesAppleBrightness }
                        self.monitors[screen].status = "모니터 통신이 중단되었습니다. 연결을 확인한 후 다시 검색하세요."
                    } else if self.revisions[key] == revision,
                              let row = self.monitors[screen].features.firstIndex(where: { $0.kind == kind }), let confirmed {
                        self.monitors[screen].features[row].current = confirmed
                    }
                }
            }
        }
        debounce[key] = item
        DispatchQueue.main.asyncAfter(deadline: .now() + (kind.isDiscrete ? 0 : 0.32), execute: item)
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
        hardware.async {
            var value: Float = 0
            let current: Int? = LDGetAppleBrightness(source.displayID, &value) ? Int((value * 100).rounded()) : nil
            DispatchQueue.main.async {
                self.sampleInFlight = false
                guard self.sampleGeneration == generation, self.revisions[key] == revision,
                      let current, let index = self.monitors.firstIndex(where: { $0.id == source.id }),
                      let row = self.monitors[index].features.firstIndex(where: { $0.usesAppleBrightness }) else { return }
                let previous = self.lastSystemValue.updateValue(current, forKey: source.id)
                if self.monitors[index].features[row].current != current { self.monitors[index].features[row].current = current }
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
