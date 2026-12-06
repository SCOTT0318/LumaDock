import AppKit
import CryptoKit
import Foundation

@main
struct MacTests {
    @MainActor static func main() async throws {
        let suite = "io.github.scott0318.LumaDock.tests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = AppPreferences(defaults: defaults, demo: true)
        precondition(prefs.hdmiSafeMode && prefs.brightnessStep == 5)
        precondition(!prefs.hotkeysEnabled && prefs.shortcut == .controlOption)
        precondition(prefs.externalMediaKeys && prefs.followSystemBrightness)
        precondition(Set(BrightnessShortcut.allCases.map(\.modifiers)).count == 3)
        prefs.shortcut = .controlShift
        prefs.hotkeysEnabled = false
        precondition(BrightnessMediaKeys.direction(subtype: 8, data: (2 << 16) | 0x0a00) == 1)
        precondition(BrightnessMediaKeys.direction(subtype: 8, data: (3 << 16) | 0x0a00) == -1)
        precondition(BrightnessMediaKeys.direction(subtype: 8, data: (3 << 16) | 0x0a01) == -1)
        precondition(BrightnessMediaKeys.direction(subtype: 8, data: (3 << 16) | 0x0b00) == nil)
        precondition(BrightnessMediaKeys.direction(subtype: 8, data: 0x0a00) == nil)
        precondition(BrightnessMediaKeys.direction(keyCode: 144) == 1 && BrightnessMediaKeys.direction(keyCode: 145) == -1)
        precondition(BrightnessMediaKeys.direction(keyCode: 122) == nil && BrightnessMediaKeys.direction(keyCode: 120) == nil)
        var echo = NativeBrightnessKeyEcho()
        precondition(echo.applyKey(1, on: "panel", at: 1) && echo.applyKey(-1, on: "panel", at: 1.1))
        precondition(!echo.applySample(7, on: "panel", at: 1.15) && !echo.applySample(-7, on: "panel", at: 1.15))
        precondition(echo.applySample(7, on: "panel", at: 1.3))
        precondition(!echo.applyKey(1, on: "panel", at: 1.31) && echo.applyKey(1, on: "panel", at: 1.32))
        precondition(echo.applySample(7, on: "other", at: 1.33))
        prefs.externalMediaKeys = false
        prefs.followSystemBrightness = false
        prefs.aliases = ["demo-1": "작업 화면"]
        prefs.selectedTargets = ["demo-1"]
        try prefs.setLoginEnabled(true)
        let restored = AppPreferences(defaults: defaults, demo: true)
        precondition(restored.shortcut == .controlShift && !restored.hotkeysEnabled)
        precondition(!restored.externalMediaKeys && !restored.followSystemBrightness)
        precondition(restored.aliases == prefs.aliases && restored.selectedTargets == prefs.selectedTargets && restored.loginEnabled)
        let controller = DisplayController(demo: true)
        var recorded: [WidgetMonitorSnapshot] = []
        let widgetHost = MonitorWidgetHost(controller: controller, preferences: prefs, write: { recorded.append($0) }, reload: {})
        controller.refresh()
        precondition(controller.monitors.count == 3)
        let id = controller.monitors[0].id
        precondition(recorded.last?.monitors.first?.name == "작업 화면")
        precondition(recorded.last?.monitors.count == 3)
        try await widgetHost.adjustBrightness(id: id, delta: -5)
        precondition(recorded.last?.monitors.first?.brightness == 67)
        do {
            try await widgetHost.adjustBrightness(id: "disconnected", delta: 5)
            preconditionFailure("Cannot control a disconnected display")
        } catch WidgetControlError.unavailable {}
        do {
            try await widgetHost.adjustBrightness(id: id, delta: -40)
            preconditionFailure("Only five-point widget steps are valid")
        } catch WidgetControlError.noBrightness {}
        precondition(WidgetMonitorLink(URL(string: "lumadock://monitor?id=demo-1")!)?.id == id)
        precondition(WidgetMonitorLink(URL(string: "lumadock://monitor")!) != nil)
        precondition(WidgetMonitorLink(URL(string: "lumadock://monitor?id=demo-1&delta=5")!) == nil)
        precondition(WidgetMonitorLink(URL(string: "https://monitor?id=demo-1")!) == nil)
        func current(_ kind: DisplayFeatureKind) -> Int? { controller.monitors[0].features.first { $0.kind == kind }?.current }
        controller.set(.brightness, value: 200, on: id)
        precondition(current(.brightness) == 100)
        controller.set(.brightness, value: -1, on: id)
        precondition(current(.brightness) == 0)
        let input = current(.input)
        controller.set(.input, value: 999, on: id)
        precondition(current(.input) == input)
        controller.set(.input, value: 17, on: id)
        precondition(current(.input) == 17)
        precondition(controller.monitors[1].features.first { $0.kind == .brightness }?.current == 72)
        let app = Bundle(path: CommandLine.arguments[1])!
        let feed = app.object(forInfoDictionaryKey: "SUFeedURL") as? String
        precondition(feed == "https://github.com/SCOTT0318/LumaDock/releases/latest/download/appcast.xml")
        precondition(app.object(forInfoDictionaryKey: "SUEnableAutomaticChecks") as? Bool == false)
        precondition(app.object(forInfoDictionaryKey: "SUAllowsAutomaticUpdates") as? Bool == false)
        precondition(app.object(forInfoDictionaryKey: "SUVerifyUpdateBeforeExtraction") as? Bool == true)
        let updateKey = app.object(forInfoDictionaryKey: "SUPublicEDKey") as! String
        precondition(updateKey == app.object(forInfoDictionaryKey: "LumaDockUpdatePublicKey") as? String)
        _ = try Curve25519.Signing.PublicKey(rawRepresentation: Data(base64Encoded: updateKey)!)
        print("macOS preferences, displays, WidgetKit routing and Sparkle configuration checks passed.")
    }
}
