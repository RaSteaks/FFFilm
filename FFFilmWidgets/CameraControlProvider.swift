import AppIntents
import Foundation
import WidgetKit

struct CameraControlConfigurationIntent: ControlConfigurationIntent {
    static let title = LocalizedStringResource("intent.camera.configure", table: "CameraIntents")

    @Parameter(title: LocalizedStringResource("intent.camera.stock", table: "CameraIntents"), default: .current)
    var target: CameraLaunchTarget
}

struct CameraControlValue: Sendable {
    // Keep .current in the action even when the label can display a specific film.
    let target: CameraLaunchTarget
    let displayName: String?
}

struct CameraControlProvider: AppIntentControlValueProvider {
    func previewValue(configuration: CameraControlConfigurationIntent) -> CameraControlValue {
        // The gallery shows what the control will do: Current Film follows the app, not a sample stock.
        CameraControlValue(target: configuration.target, displayName: configuration.target.stock?.name)
    }

    func currentValue(configuration: CameraControlConfigurationIntent) async throws -> CameraControlValue {
        CameraControlValue(target: configuration.target,
                           displayName: configuration.target.stock?.name ?? CameraWidgetStore.shared?.read()?.displayName)
    }
}
