import AppIntents
import Combine
import Foundation
import ImageIO

/// Shortcuts captures the *previous* app before this foreground action runs.
/// Run in the app target so no shared container or screenshot file is required.
struct PaymentCaptureIntent: AppIntent {
    static var title: LocalizedStringResource = "识别付款截图"
    static var description = IntentDescription("接收截屏图像，打开记账核对收支。确认后才会入账。")
    static var openAppWhenRun: Bool { true }
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresLocalDeviceAuthentication }

    // `supportedContentTypes` was introduced for this parameter overload in iOS 18.
    // The app still supports iOS 17, so use the type-identifier form instead.
    @Parameter(
        title: "付款截图",
        supportedTypeIdentifiers: ["public.image"],
        inputConnectionBehavior: .connectToPreviousIntentResult
    )
    var screenshot: IntentFile

    static var parameterSummary: some ParameterSummary {
        Summary("识别\(\.$screenshot)")
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        let session = AppSession.shared
        if session.api == nil, session.hasPendingRestore { await session.restore() }
        if session.isRestoring {
            for await restoring in session.$isRestoring.values {
                if !restoring { break }
            }
        }
        try Task.checkCancellation()
        guard !session.isBusy, let api = session.api, api.hasSession,
              let scope = PaymentCapture.scope(server: api.baseURL, userID: session.user?.id)
        else { throw PaymentCaptureError.login }
        guard PaymentCapturePreferences(scope: scope).enabled else { throw PaymentCaptureError.disabled }
        guard session.paymentCapture == nil else { throw PaymentCaptureError.busy }

        let data = screenshot.data
        guard Self.accepts(data) else { throw PaymentCaptureError.invalidImage }
        session.paymentCapture = PaymentCapture(apiIdentity: api.identity, scope: scope, image: data)
        return .result()
    }

    static func accepts(_ data: Data) -> Bool {
        guard !data.isEmpty, data.count <= 20 * 1024 * 1024,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) == 1,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, width <= 24_000_000 / height else { return false }
        return true
    }
}
