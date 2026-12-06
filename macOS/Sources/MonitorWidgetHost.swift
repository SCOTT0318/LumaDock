import Combine
import Foundation
import OSLog
import WidgetKit

// Widget links navigate to a monitor. Device changes are performed only by the App Intent.
struct WidgetMonitorLink {
    let id: String?

    init?(_ url: URL) {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == "lumadock", parts.host?.lowercased() == "monitor",
              parts.port == nil, parts.user == nil, parts.password == nil, parts.fragment == nil,
              parts.path.isEmpty || parts.path == "/" else { return nil }
        let query = parts.queryItems ?? []
        if query.isEmpty { id = nil; return }
        guard query.count == 1, query[0].name == "id", let value = query[0].value,
              value.range(of: #"^[A-Za-z0-9-]{1,80}$"#, options: .regularExpression) != nil else { return nil }
        id = value
    }
}

enum WidgetControlError: LocalizedError {
    case unavailable, noBrightness, timeout, changed
    var errorDescription: String? {
        switch self {
        case .unavailable: return "모니터가 연결되어 있는지 확인하고 LumaDock을 여세요."
        case .noBrightness: return "이 모니터에서 밝기를 조절할 수 없습니다."
        case .timeout: return "모니터 응답을 기다리는 시간이 초과되었습니다."
        case .changed: return "모니터 연결이 바뀌었습니다. 다시 시도하세요."
        }
    }
}

@MainActor
final class MonitorWidgetHost {
    private let controller: DisplayController
    private let preferences: AppPreferences
    private let write: (WidgetMonitorSnapshot) throws -> Void
    private var observations = Set<AnyCancellable>()
    private var lastSnapshot: WidgetMonitorSnapshot?
    private var lastMeasurement: Date?
    private let reloadRequested = PassthroughSubject<Void, Never>()
    private let log = Logger(subsystem: "io.github.scott0318.LumaDock", category: "WidgetKit")

    init(controller: DisplayController, preferences: AppPreferences,
         write: @escaping (WidgetMonitorSnapshot) throws -> Void = WidgetSnapshotStore.write,
         reload: @escaping () -> Void = { WidgetCenter.shared.reloadTimelines(ofKind: WidgetSnapshotStore.kind) }) {
        self.controller = controller
        self.preferences = preferences
        self.write = write

        reloadRequested.debounce(for: .milliseconds(700), scheduler: RunLoop.main)
            .sink { reload() }.store(in: &observations)
        controller.confirmedValuesChanged.sink { [weak self] in
            self?.lastMeasurement = Date()
            self?.publish()
        }.store(in: &observations)
        preferences.$aliases.dropFirst().receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.publish() }.store(in: &observations)
    }

    // Sliders update the app immediately. Only settled device readings are shared with WidgetKit.
    private func publish() {
        guard controller.valuesAreSettled, let date = lastMeasurement else { return }
        let readings = controller.monitors.map { monitor in
            func value(_ kind: DisplayFeatureKind) -> Int? { monitor.features.first { $0.kind == kind }?.current }
            let name = preferences.aliases[monitor.id].flatMap { $0.isEmpty ? nil : $0 } ?? monitor.name
            return WidgetMonitorReading(id: monitor.id, name: name,
                                        brightness: value(.brightness), contrast: value(.contrast), volume: value(.volume))
        }
        let snapshot = WidgetMonitorSnapshot(updatedAt: date, monitors: readings)
        guard snapshot != lastSnapshot else { return }
        do {
            try write(snapshot)
            lastSnapshot = snapshot
            reloadRequested.send()
        } catch {
            log.error("Could not publish the widget snapshot: \(error.localizedDescription, privacy: .public)")
        }
    }

    func adjustBrightness(id: String, delta: Int) async throws {
        guard delta == -5 || delta == 5 else { throw WidgetControlError.noBrightness }
        try await Self.waitUntil { self.controller.hasScanned && !self.controller.isScanning }
        let generation = controller.scanGeneration
        guard let monitor = controller.monitors.first(where: { $0.id == id }) else { throw WidgetControlError.unavailable }
        guard let brightness = monitor.features.first(where: { $0.kind == .brightness }) else { throw WidgetControlError.noBrightness }
        controller.set(.brightness, value: min(100, max(0, brightness.current + delta)), on: id)
        try await Self.waitUntil { !self.controller.hasPendingBrightness(on: id) }
        guard controller.scanGeneration == generation else { throw WidgetControlError.changed }
        guard controller.monitors.first(where: { $0.id == id })?.features.contains(where: { $0.kind == .brightness }) == true else {
            throw WidgetControlError.noBrightness
        }
        publish()
    }

    static func waitUntil(_ predicate: () -> Bool) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(14))
        while !predicate() {
            guard clock.now < deadline else { throw WidgetControlError.timeout }
            try await Task.sleep(nanoseconds: 70_000_000)
        }
    }
}
