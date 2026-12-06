import AppKit
import Combine
import ServiceManagement

final class AppPreferences: ObservableObject {
    let defaults: UserDefaults
    @Published var aliases: [String: String] { didSet { defaults.set(aliases, forKey: "aliases") } }
    @Published var startHidden: Bool { didSet { defaults.set(startHidden, forKey: "startHidden") } }
    @Published var checkUpdatesOnStart: Bool { didSet { defaults.set(checkUpdatesOnStart, forKey: "checkUpdatesOnStart") } }
    @Published var hotkeysEnabled: Bool { didSet { defaults.set(hotkeysEnabled, forKey: "hotkeysEnabled") } }
    @Published var shortcut: BrightnessShortcut { didSet { defaults.set(shortcut.rawValue, forKey: "brightnessShortcut") } }
    @Published var externalMediaKeys: Bool { didSet { defaults.set(externalMediaKeys, forKey: "externalMediaKeys") } }
    @Published var shortcutStatus = ""
    @Published var mediaKeyStatus = ""
    @Published var followSystemBrightness: Bool { didSet { defaults.set(followSystemBrightness, forKey: "followSystemBrightness") } }
    @Published var brightnessTarget: String { didSet { defaults.set(brightnessTarget, forKey: "brightnessTarget") } }
    @Published var selectedTargets: Set<String> { didSet { defaults.set(Array(selectedTargets), forKey: "selectedTargets") } }
    @Published var brightnessStep: Int { didSet { defaults.set(brightnessStep, forKey: "brightnessStep") } }
    @Published var hdmiSafeMode: Bool { didSet { defaults.set(hdmiSafeMode, forKey: "hdmiSafeMode") } }
    private let demo: Bool

    init(defaults: UserDefaults = .standard, demo: Bool = false) {
        self.defaults = defaults
        self.demo = demo
        defaults.register(defaults: ["checkUpdatesOnStart": true, "brightnessStep": 5, "hdmiSafeMode": true,
                                     "externalMediaKeys": true, "followSystemBrightness": true])
        aliases = defaults.dictionary(forKey: "aliases") as? [String: String] ?? [:]
        startHidden = defaults.bool(forKey: "startHidden")
        checkUpdatesOnStart = defaults.bool(forKey: "checkUpdatesOnStart")
        hotkeysEnabled = defaults.bool(forKey: "hotkeysEnabled")
        shortcut = defaults.string(forKey: "brightnessShortcut").flatMap(BrightnessShortcut.init(rawValue:)) ?? .controlOption
        externalMediaKeys = defaults.bool(forKey: "externalMediaKeys")
        followSystemBrightness = defaults.bool(forKey: "followSystemBrightness")
        brightnessTarget = defaults.string(forKey: "brightnessTarget") ?? "all"
        selectedTargets = Set(defaults.stringArray(forKey: "selectedTargets") ?? [])
        brightnessStep = min(20, max(1, defaults.integer(forKey: "brightnessStep")))
        hdmiSafeMode = defaults.bool(forKey: "hdmiSafeMode")
    }

    func requestMediaKeyAccess() {
        if !demo && !CGPreflightListenEventAccess() { _ = CGRequestListenEventAccess() }
    }

    var loginEnabled: Bool {
        if demo { return defaults.bool(forKey: "demoLogin") }
        return [.enabled, .requiresApproval].contains(SMAppService.mainApp.status)
    }

    func setLoginEnabled(_ enabled: Bool) throws {
        guard enabled != loginEnabled else { return }
        if demo { defaults.set(enabled, forKey: "demoLogin") }
        else if enabled {
            try SMAppService.mainApp.register()
            if SMAppService.mainApp.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
        } else { try SMAppService.mainApp.unregister() }
        objectWillChange.send()
    }
}
