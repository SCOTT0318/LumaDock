import AppKit
import Foundation

@main
struct MacTests {
    @MainActor static func main() throws {
        let suite = "io.github.scott0318.LumaDock.tests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = AppPreferences(defaults: defaults, demo: true)
        precondition(prefs.hdmiSafeMode && prefs.checkUpdatesOnStart && prefs.brightnessStep == 5)
        prefs.aliases = ["demo-1": "작업 화면"]
        prefs.selectedTargets = ["demo-1"]
        try prefs.setLoginEnabled(true)
        let restored = AppPreferences(defaults: defaults, demo: true)
        precondition(restored.aliases == prefs.aliases && restored.selectedTargets == prefs.selectedTargets && restored.loginEnabled)
        let controller = DisplayController(demo: true)
        controller.refresh()
        precondition(controller.monitors.count == 3)
        let id = controller.monitors[0].id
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
        func release(_ url: String, _ tagName: String = tag, _ draft: Bool = false) -> MacRelease {
            MacRelease(tag_name: tagName, draft: draft, prerelease: false,
                       assets: [.init(name: name, size: 40, digest: digest, browser_download_url: URL(string: url)!)])
        }
        let url = MacRelease.root + tag + "/" + name
        precondition(release(url).installer?.name == name)
        precondition(release(url, tag, true).installer == nil)
        precondition(release(url, "v1.0.4").installer == nil)
        precondition(release(url.replacingOccurrences(of: "github.com", with: "example.org")).installer == nil)
        print("macOS preferences, demo controls and update checks passed.")
    }
}
