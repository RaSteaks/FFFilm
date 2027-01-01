import SwiftUI
import WidgetKit

/// Lock Screen circular: an open counter ring around the viewfinder, with the next frame in the opening.
struct CircularCameraWidgetView: View {
    let snapshot: CameraWidgetSnapshot?

    var body: some View {
        ZStack {
            AccessoryWidgetBackground()
            if let snapshot {
                FrameRing(completed: snapshot.position.completedFraction)
                GeometryReader { proxy in
                    // Offsets are measured on a 72pt face and scale with the system's circular size.
                    let unit = min(proxy.size.width, proxy.size.height) / 72
                    ZStack {
                        Image.filmViewfinder
                            .font(.system(size: 22, weight: .medium))
                            .widgetAccentable()
                            .offset(y: -3 * unit)
                        Text(verbatim: snapshot.position.frameText)
                            .font(.system(size: 12, weight: .semibold, design: .monospaced))
                            .widgetAccentable()
                            .offset(y: 26 * unit)
                    }
                    .frame(width: proxy.size.width, height: proxy.size.height)
                }
            } else {
                Image.filmViewfinder
                    .font(.system(size: 28, weight: .medium))
                    .widgetAccentable()
            }
        }
        .foregroundStyle(.white)
        .containerBackground(for: .widget) { Color.clear }
    }
}

/// Lock Screen rectangular: film, roll and next frame, then the frame ruler.
struct RectangularCameraWidgetView: View {
    let snapshot: CameraWidgetSnapshot?

    @ScaledMetric(relativeTo: .subheadline) private var titleSize: CGFloat = 15
    @ScaledMetric(relativeTo: .subheadline) private var detailSize: CGFloat = 14

    var body: some View {
        VStack(alignment: .leading, spacing: snapshot == nil ? 2 : 3) {
            HStack(spacing: 5) {
                Image.filmViewfinder
                    .font(.system(size: 14, weight: .semibold))
                    .widgetAccentable()
                title
                    .font(.system(size: titleSize, weight: .semibold).monospacedDigit())
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .foregroundStyle(.white)
            Text(verbatim: snapshot?.position.label ?? "FFFilm")
                .font(.system(size: detailSize, weight: .medium).monospacedDigit())
                .foregroundStyle(.white.opacity(0.72))
                .lineLimit(1)
            if let snapshot {
                FrameRuler(frame: snapshot.position.frame,
                           exposed: .white,
                           remaining: .white.opacity(0.32),
                           index: .white)
                    .frame(height: 9)
                    .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .containerBackground(for: .widget) { Color.clear }
    }

    private var title: Text {
        if let snapshot {
            Text(verbatim: snapshot.displayName)
        } else {
            Text("widget.camera.title")
        }
    }
}

/// Lock Screen inline: one line above the time. The system sets its font.
struct InlineCameraWidgetView: View {
    let snapshot: CameraWidgetSnapshot?

    var body: some View {
        Group {
            if let snapshot {
                // The date shares the line, so a long film name gives way to the counter.
                ViewThatFits {
                    Label {
                        Text(verbatim: "\(snapshot.displayName) · \(snapshot.position.frameOfRollText)")
                    } icon: {
                        Image.filmViewfinder
                    }
                    Label {
                        Text(verbatim: snapshot.position.frameOfRollText)
                    } icon: {
                        Image.filmViewfinder
                    }
                }
            } else {
                Label {
                    Text("widget.camera.title")
                } icon: {
                    Image.filmViewfinder
                }
            }
        }
        .containerBackground(for: .widget) { Color.clear }
    }
}
