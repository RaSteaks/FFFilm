#if os(iOS)
import AppIntents
import Foundation

/// The control and App Shortcut describe the same foreground action in both bundles.
struct OpenFilmCameraIntent: OpenIntent {
    static let title = LocalizedStringResource("intent.camera.open", table: "CameraIntents")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @Parameter(title: LocalizedStringResource("intent.camera.stock", table: "CameraIntents"), default: .current)
    var target: CameraLaunchTarget

    init() {}

    init(target: CameraLaunchTarget) {
        self.target = target
    }

    // The default perform() on TargetContentProvidingIntent requires iOS 26.
    // Supply an iOS 18 witness in both bundles. Only the app handles window navigation.
    #if !FFFILM_WIDGET_EXTENSION
    @MainActor
    #endif
    func perform() async throws -> some IntentResult {
        #if !FFFILM_WIDGET_EXTENSION
        // iOS 26 has already delivered the intent to the selected scene before perform().
        if #unavailable(iOS 26) {
            CameraIntentHandoff.shared.deliver(target)
        }
        #endif
        return .result()
    }
}

@available(iOS 26.0, *)
extension OpenFilmCameraIntent: TargetContentProvidingIntent {
    var contentIdentifier: String { CameraLaunchURL.camera.absoluteString }
}
#endif
