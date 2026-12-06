import AppIntents
import Foundation

@MainActor
enum WidgetBrightnessIntentHost {
    // Registered by the app on launch. The widget extension never opens a hardware connection.
    static var perform: ((String, Int) async throws -> Void)?
}

@available(macOS 14.0, *)
struct AdjustWidgetBrightness: AppIntent {
    static var title: LocalizedStringResource = "위젯에서 밝기 조절"
    static var isDiscoverable: Bool { false }
    static var openAppWhenRun: Bool { true }

    #if compiler(>=6.2)
    @available(macOS 26.0, *)
    static var supportedModes: IntentModes { .foreground(.immediate) }
    #endif
    #if compiler(>=6.4)
    @available(macOS 27.0, *)
    static var allowedExecutionTargets: IntentExecutionTargets { .main }
    #endif

    @Parameter(title: "모니터 ID") var monitorID: String
    @Parameter(title: "밝기 변화량") var delta: Int

    init() {}
    init(monitorID: String, delta: Int) {
        self.monitorID = monitorID
        self.delta = delta
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        guard !monitorID.isEmpty, delta == -5 || delta == 5 else {
            throw WidgetActionError.invalidRequest
        }
        guard let adjust = WidgetBrightnessIntentHost.perform else {
            throw WidgetActionError.appUnavailable
        }
        try await adjust(monitorID, delta)
        return .result()
    }

    private enum WidgetActionError: LocalizedError {
        case invalidRequest, appUnavailable
        var errorDescription: String? {
            switch self {
            case .invalidRequest: return "모니터와 밝기 단계를 확인하세요."
            case .appUnavailable: return "LumaDock을 실행한 후 다시 시도하세요."
            }
        }
    }
}
