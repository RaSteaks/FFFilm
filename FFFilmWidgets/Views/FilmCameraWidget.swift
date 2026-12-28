import SwiftUI
import WidgetKit

struct FilmCameraWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: CameraWidgetKind.widget, provider: CameraTimelineProvider()) { entry in
            FilmCameraWidgetView(entry: entry)
        }
        .configurationDisplayName("widget.camera.title")
        .description("widget.camera.description")
        .supportedFamilies([.systemSmall, .accessoryCircular, .accessoryRectangular, .accessoryInline])
    }
}

struct FilmCameraWidgetView: View {
    let entry: CameraWidgetEntry

    @Environment(\.widgetFamily) private var family

    var body: some View {
        content
            .filmCameraAccessibility(entry.snapshot)
            // Labels follow Dynamic Type up to a size the fixed widget faces can still hold.
            .dynamicTypeSize(...DynamicTypeSize.xxLarge)
            // The whole face opens the finder. The app resolves the current film at launch.
            .widgetURL(CameraLaunchURL.camera)
    }

    @ViewBuilder private var content: some View {
        switch family {
        case .accessoryCircular:
            CircularCameraWidgetView(snapshot: entry.snapshot)
        case .accessoryRectangular:
            RectangularCameraWidgetView(snapshot: entry.snapshot)
        case .accessoryInline:
            InlineCameraWidgetView(snapshot: entry.snapshot)
        default:
            SmallCameraWidgetView(snapshot: entry.snapshot)
        }
    }
}

#Preview("Small", as: .systemSmall) {
    FilmCameraWidget()
} timeline: {
    CameraWidgetEntry(date: .now, snapshot: .gallery)
    CameraWidgetEntry(date: .now, snapshot: CameraWidgetSnapshot(stock: .xtra400, position: RollPosition(exposures: 107), updatedAt: .now))
    CameraWidgetEntry(date: .now, snapshot: CameraWidgetSnapshot(stock: .cine800t, position: RollPosition(exposures: 36), updatedAt: .now))
    CameraWidgetEntry(date: .now, snapshot: nil)
}

#Preview("Circular", as: .accessoryCircular) {
    FilmCameraWidget()
} timeline: {
    CameraWidgetEntry(date: .now, snapshot: .gallery)
    CameraWidgetEntry(date: .now, snapshot: nil)
}

#Preview("Rectangular", as: .accessoryRectangular) {
    FilmCameraWidget()
} timeline: {
    CameraWidgetEntry(date: .now, snapshot: .gallery)
    CameraWidgetEntry(date: .now, snapshot: nil)
}

#Preview("Inline", as: .accessoryInline) {
    FilmCameraWidget()
} timeline: {
    CameraWidgetEntry(date: .now, snapshot: .gallery)
    CameraWidgetEntry(date: .now, snapshot: nil)
}
