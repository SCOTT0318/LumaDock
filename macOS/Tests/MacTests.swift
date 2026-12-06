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
        precondition(prefs.hdmiSafeMode && prefs.checkUpdatesOnStart && prefs.brightnessStep == 5)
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
        let name = "LumaDock-1.0.4-macOS-universal.dmg"
        let tag = "macos-v1.0.4"
        let digest = "sha256:" + String(repeating: "a", count: 64)
        func release(_ url: String, _ tagName: String = tag, draft: Bool = false, prerelease: Bool = false,
                     hash: String? = digest) -> MacRelease {
            MacRelease(tag_name: tagName, draft: draft, prerelease: prerelease,
                       assets: [.init(name: name, size: 40, digest: hash, browser_download_url: URL(string: url)!)])
        }
        let url = MacRelease.root + tag + "/" + name
        let legacy = release(url)
        let unified = release(MacRelease.root + "v1.0.4/" + name, "v1.0.4")
        precondition(legacy.installer?.name == name && unified.installer?.name == name)
        precondition(MacRelease.latest(in: [unified, legacy])?.tag_name == "v1.0.4")
        precondition(MacRelease.latest(in: [legacy, unified])?.tag_name == "v1.0.4")
        precondition(release(url, draft: true).installer == nil)
        precondition(release(url, prerelease: true).installer == nil)
        precondition(release(url, hash: nil).installer == nil)
        precondition(release(url, "v1.0.4").installer == nil)
        precondition(release(url.replacingOccurrences(of: "github.com", with: "example.org")).installer == nil)
        let checksum = String(repeating: "a", count: 64)
        let key = Curve25519.Signing.PrivateKey()
        let publicKey = key.publicKey.rawRepresentation.base64EncodedString()
        let signature = try key.signature(for: Data(checksum.utf8)).base64EncodedString()
        let signedChecksum = Data((signature + "\n").utf8)
        precondition(MacUpdateSignature.verifies(signedChecksum, checksum: checksum, publicKey: publicKey))
        precondition(!MacUpdateSignature.verifies(signedChecksum, checksum: String(repeating: "b", count: 64), publicKey: publicKey))
        precondition(!MacUpdateSignature.verifies(signedChecksum, checksum: checksum, publicKey: "invalid"))
        precondition(!MacUpdateSignature.verifies(Data(), checksum: checksum, publicKey: publicKey))
        print("macOS preference, display, WidgetKit routing and update checks passed.")
    }
}
