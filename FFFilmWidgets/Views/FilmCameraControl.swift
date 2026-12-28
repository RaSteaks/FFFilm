import SwiftUI
import WidgetKit

struct FilmCameraControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        AppIntentControlConfiguration(kind: CameraWidgetKind.control, provider: CameraControlProvider()) { value in
            ControlWidgetButton(action: OpenFilmCameraIntent(target: value.target)) {
                Label {
                    if let stock = value.displayStock {
                        Text(verbatim: stock.name)
                    } else {
                        Text("widget.camera.title")
                    }
                } icon: {
                    Image(systemName: "camera.viewfinder")
                }
            }
        }
        .displayName("widget.camera.title")
        .description("widget.camera.description")
    }
}
