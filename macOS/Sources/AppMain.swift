import AppKit
import Combine
import Carbon

@MainActor
final class LumaDockDelegate: NSObject, NSApplicationDelegate {
    private let arguments = CommandLine.arguments
    private var controller: DisplayController!
    private var preferences: AppPreferences!
    private var widgets: WidgetManager!
    private var interface: MainInterface!
    private var updater: ReleaseUpdater!
    private var hotkeys: BrightnessKeys!
    private var observations = Set<AnyCancellable>()
    private var brightnessPolling: AnyCancellable?
    private var diagnosticURL: URL? {
        guard let i = arguments.firstIndex(of: "--diagnose"), arguments.indices.contains(i + 1) else { return nil }
        return URL(fileURLWithPath: arguments[i + 1])
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let demo = arguments.contains("--demo")
        controller = DisplayController(demo: demo)
        let defaults = demo ? UserDefaults(suiteName: "io.github.scott0318.LumaDock.demo")! : UserDefaults.standard
        preferences = AppPreferences(defaults: defaults, demo: demo)
        controller.hdmiSafeMode = preferences.hdmiSafeMode
        if arguments.contains("--diagnose") {
            guard diagnosticURL != nil else { fputs("--diagnose requires a file path\n", stderr); exit(2) }
            controller.$isScanning.dropFirst().filter { !$0 }.first().receive(on: DispatchQueue.main)
                .sink { [weak self] _ in self?.finishDiagnosis() }.store(in: &observations)
            controller.refresh()
            if !controller.isScanning { finishDiagnosis() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 90) { fputs("Display search timed out\n", stderr); exit(1) }
            return
        }
        updater = ReleaseUpdater(demo: demo)
        widgets = WidgetManager(controller: controller, defaults: defaults, displayName: { [weak self] in self?.preferences.aliases[$0] })
        interface = MainInterface(controller: controller, preferences: preferences,
            showWidgets: { [weak self] in self?.widgets.showSettings(for: $0) },
            toggleWidgets: { [weak self] in self?.widgets.toggleVisibility() },
            checkUpdates: { [weak self] in self?.updater.check() }, isDemo: demo)
        hotkeys = BrightnessKeys { [weak self] direction in
            guard let self else { return }
            self.adjustBrightness(delta: direction * self.preferences.brightnessStep)
        }
        preferences.$followSystemBrightness.removeDuplicates().receive(on: DispatchQueue.main).sink { [weak self] enabled in
            guard let self else { return }
            self.brightnessPolling = nil
            self.controller.resetSystemBrightnessObservation()
            guard enabled, !demo else { return }
            self.brightnessPolling = Timer.publish(every: 1, tolerance: 0.15, on: .main, in: .common)
                .autoconnect().sink { [weak self] _ in
                    self?.controller.sampleSystemBrightness { source, delta in self?.adjustBrightness(delta: delta, excluding: source) }
                }
        }.store(in: &observations)
        preferences.$hotkeysEnabled.removeDuplicates().receive(on: DispatchQueue.main).sink { [weak self] enabled in
            guard let self, !self.hotkeys.setEnabled(enabled) else { return }
            self.preferences.hotkeysEnabled = false
            let alert = NSAlert()
            alert.messageText = "단축키를 등록할 수 없습니다."
            alert.informativeText = "다른 앱의 Control + Option + 방향키 설정을 확인하세요."
            alert.runModal()
        }.store(in: &observations)
        preferences.$aliases.dropFirst().receive(on: DispatchQueue.main).sink { [weak self] _ in
            self?.widgets.refresh()
        }.store(in: &observations)
        preferences.$hdmiSafeMode.removeDuplicates().dropFirst().sink { [weak self] safe in
            self?.controller.hdmiSafeMode = safe
            self?.controller.refresh()
        }.store(in: &observations)
        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .debounce(for: .milliseconds(350), scheduler: RunLoop.main).sink { [weak self] _ in self?.controller.refresh(automatic: true) }
            .store(in: &observations)
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)
            .delay(for: .seconds(1), scheduler: RunLoop.main).sink { [weak self] _ in self?.controller.refresh(automatic: true) }
            .store(in: &observations)
        controller.refresh()
        let loginLaunch = NSAppleEventManager.shared().currentAppleEvent?
            .paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue == OSType(keyAELaunchedAsLogInItem)
        if !arguments.contains("--background") && !loginLaunch && (demo || !preferences.startHidden) { interface.showMainWindow() }
        if !demo && preferences.checkUpdatesOnStart { updater.check(silent: true) }
    }

    private func finishDiagnosis() {
        guard let path = diagnosticURL else { exit(2) }
        let monitors: [[String: Any]] = controller.monitors.map { monitor in
            ["id": monitor.id, "name": monitor.name, "builtIn": monitor.isBuiltin, "status": monitor.status,
             "features": monitor.features.map { ["kind": $0.kind.rawValue, "current": $0.current, "choices": $0.choices] as [String: Any] }]
        }
        do {
            try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONSerialization.data(withJSONObject: ["readOnly": true, "demo": arguments.contains("--demo"), "monitors": monitors],
                                       options: [.prettyPrinted, .sortedKeys]).write(to: path, options: .atomic)
            exit(0)
        } catch { fputs("\(error)\n", stderr); exit(1) }
    }

    private func adjustBrightness(delta: Int, excluding sourceID: String? = nil) {
        let point = NSEvent.mouseLocation
        for monitor in controller.monitors where monitor.id != sourceID {
            if preferences.brightnessTarget == "cursor", !monitor.frame.contains(point) { continue }
            if preferences.brightnessTarget == "selected", !preferences.selectedTargets.contains(monitor.id) { continue }
            guard let current = monitor.features.first(where: { $0.kind == .brightness })?.current else { continue }
            controller.set(.brightness, value: min(100, max(0, current + delta)), on: monitor.id)
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        interface?.showMainWindow()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) { widgets?.shutdown() }
}

@main
struct LumaDockApplication {
    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = LumaDockDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
