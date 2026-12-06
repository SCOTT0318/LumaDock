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
    private var systemWidgets: MonitorWidgetHost?
    private var pendingWidgetLink: WidgetMonitorLink?
    private var updater: ReleaseUpdater!
    private var hotkeys: BrightnessKeys!
    private var mediaKeys: BrightnessMediaKeys!
    private var observations = Set<AnyCancellable>()
    private var brightnessPolling: AnyCancellable?
    private var nativeKeyEcho = NativeBrightnessKeyEcho()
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
            self.nativeKeyEcho = NativeBrightnessKeyEcho()
            self.controller.resetSystemBrightnessObservation()
            guard enabled, !demo else { return }
            self.pollNativeBrightness()
            self.brightnessPolling = Timer.publish(every: 0.075, tolerance: 0.01, on: .main, in: .common)
                .autoconnect().sink { [weak self] _ in
                    self?.pollNativeBrightness()
                }
        }.store(in: &observations)
        mediaKeys = BrightnessMediaKeys { [weak self] direction in
            self?.handleBrightnessKey(direction)
        }
        Publishers.CombineLatest(preferences.$hotkeysEnabled, preferences.$shortcut)
            .debounce(for: .milliseconds(25), scheduler: RunLoop.main)
            .sink { [weak self] enabled, choice in
                guard let self else { return }
                let registered = self.hotkeys.setEnabled(enabled, shortcut: choice)
                self.preferences.shortcutStatus = registered ? "" : "이 단축키를 등록할 수 없습니다. 다른 키 조합을 선택하세요."
            }.store(in: &observations)
        preferences.$externalMediaKeys.removeDuplicates().receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateMediaKeyListener(demo: demo) }.store(in: &observations)
        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in self?.updateMediaKeyListener(demo: demo) }.store(in: &observations)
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
            .delay(for: .seconds(1), scheduler: RunLoop.main).sink { [weak self] _ in
                self?.controller.refresh(automatic: true)
                self?.updater.checkAutomatically()
            }
            .store(in: &observations)
        if #available(macOS 14, *), !demo {
            systemWidgets = MonitorWidgetHost(controller: controller, preferences: preferences)
        }
        controller.confirmedValuesChanged.sink { [weak self] in self?.presentPendingWidgetLink() }
            .store(in: &observations)
        controller.refresh()
        let loginLaunch = NSAppleEventManager.shared().currentAppleEvent?
            .paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue == OSType(keyAELaunchedAsLogInItem)
        if !arguments.contains("--background") && !loginLaunch && (demo || !preferences.startHidden) { interface.showMainWindow() }
        if !demo {
            preferences.$checkUpdatesOnStart.removeDuplicates().receive(on: DispatchQueue.main)
                .sink { [weak self] in self?.updater.setAutomaticChecks($0) }.store(in: &observations)
            Timer.publish(every: 60 * 60, tolerance: 60, on: .main, in: .common).autoconnect()
                .sink { [weak self] _ in self?.updater.checkAutomatically() }.store(in: &observations)
        }
    }

    private func handleBrightnessKey(_ direction: Int) {
        let panel = controller.nativePanelID
        if let panel, preferences.followSystemBrightness {
            guard nativeKeyEcho.applyKey(direction, on: panel, at: ProcessInfo.processInfo.systemUptime) else { return }
        }
        adjustBrightness(delta: direction * preferences.brightnessStep, excluding: panel)
    }

    private func pollNativeBrightness() {
        controller.sampleSystemBrightness { [weak self] source, delta in
            guard let self, self.nativeKeyEcho.applySample(delta, on: source, at: ProcessInfo.processInfo.systemUptime) else { return }
            self.adjustBrightness(delta: delta, excluding: source)
        }
    }

    private func updateMediaKeyListener(demo: Bool) {
        guard !demo else { return }
        let ready = mediaKeys.setEnabled(preferences.externalMediaKeys)
        preferences.mediaKeyStatus = ready ? "" : "시스템 설정 → 개인정보 보호 및 보안 → 입력 모니터링에서 LumaDock을 허용한 뒤 앱을 다시 여세요."
    }

    func registerWidgetIntents() {
        if #available(macOS 14, *) {
            WidgetBrightnessIntentHost.perform = { [weak self] id, delta in
                guard let self, !self.arguments.contains("--demo"), !self.arguments.contains("--diagnose") else {
                    throw WidgetControlError.unavailable
                }
                // App Intents can invoke the app on a cold launch, before the delegate finishes setup.
                try await MonitorWidgetHost.waitUntil { self.systemWidgets != nil }
                guard let host = self.systemWidgets else { throw WidgetControlError.unavailable }
                try await host.adjustBrightness(id: id, delta: delta)
            }
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard let link = urls.compactMap(WidgetMonitorLink.init).last else { return }
        pendingWidgetLink = link
        presentPendingWidgetLink()
    }

    private func presentPendingWidgetLink() {
        guard let link = pendingWidgetLink, let interface, controller.hasScanned, !controller.isScanning else { return }
        pendingWidgetLink = nil
        interface.openWidgetMonitor(link.id)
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
        guard !controller.isScanning else { return }
        let point = NSEvent.mouseLocation
        var levels: [(monitor: DockMonitor, value: Int)] = []
        for monitor in controller.monitors where monitor.id != sourceID {
            if preferences.brightnessTarget == "cursor", !monitor.frame.contains(point) { continue }
            if preferences.brightnessTarget == "selected", !preferences.selectedTargets.contains(monitor.id) { continue }
            guard let current = monitor.features.first(where: { $0.kind == .brightness })?.current else { continue }
            let value = min(100, max(0, current + delta))
            controller.set(.brightness, value: value, on: monitor.id)
            levels.append((monitor, value))
        }
        interface.showBrightnessHUD(levels)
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
        delegate.registerWidgetIntents()
        withExtendedLifetime(delegate) { app.run() }
    }
}
