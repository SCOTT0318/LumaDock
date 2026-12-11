import AppKit
import Sparkle

@MainActor
final class ReleaseUpdater {
    private let controller: SPUStandardUpdaterController?

    init(demo: Bool) {
        controller = demo ? nil : SPUStandardUpdaterController(updaterDelegate: nil, userDriverDelegate: nil)
    }

    func check() {
        guard let controller else {
            let alert = NSAlert()
            alert.messageText = "데모에서는 업데이트를 확인하지 않습니다."
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
            return
        }

        controller.checkForUpdates(nil)
    }
}
