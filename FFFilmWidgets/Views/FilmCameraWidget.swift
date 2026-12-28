import SwiftUI
import WidgetKit

struct FilmCameraWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: CameraWidgetKind.widget, provider: CameraTimelineProvider()) { entry in
            Label {
                if let snapshot = entry.snapshot {
                    Text(verbatim: snapshot.stock.name)
                } else {
                    Text("widget.camera.title")
                }
            } icon: {
                Image(systemName: "camera.viewfinder")
            }
            .containerBackground(.fill.tertiary, for: .widget)
            .widgetURL(CameraLaunchURL.camera)
        }
        .configurationDisplayName("widget.camera.title")
        .description("widget.camera.description")
        .supportedFamilies([.systemSmall, .accessoryCircular, .accessoryRectangular, .accessoryInline])
    }
}
