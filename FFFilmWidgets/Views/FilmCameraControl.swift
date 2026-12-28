import SwiftUI
import WidgetKit

struct FilmCameraControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        AppIntentControlConfiguration(kind: CameraWidgetKind.control, provider: CameraControlProvider()) { value in
            // The action keeps the configured target, so "current" still resolves in the app at launch.
            // displayStock only names the film on the control.
            ControlWidgetButton(action: OpenFilmCameraIntent(target: value.target)) {
                Label {
                    Text("widget.camera.title")
                    if let stock = value.displayStock {
                        Text(verbatim: stock.name)
                    } else {
                        Text("widget.control.currentFilm")
                    }
                } icon: {
                    Image.filmViewfinder
                }
                // The Action button reads this as "Hold to Open Viewfinder".
                .controlWidgetActionHint("widget.control.actionHint")
            }
        }
        .displayName("widget.camera.title")
        .description("widget.control.description")
    }
}
