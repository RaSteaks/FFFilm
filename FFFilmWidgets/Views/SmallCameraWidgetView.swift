import SwiftUI
import WidgetKit

/// Home Screen small widget: the counter of the loaded roll on a dark camera body.
struct SmallCameraWidgetView: View {
    let snapshot: CameraWidgetSnapshot?

    var body: some View {
        Group {
            if let snapshot {
                // A face too short for the 50pt counter (about 118pt of content: iPhone SE, larger text)
                // takes the 40pt counter instead of clipping the ruler.
                ViewThatFits(in: .vertical) {
                    LoadedSmallLayout(snapshot: snapshot, readoutSize: 50, rulerGap: 10)
                    LoadedSmallLayout(snapshot: snapshot, readoutSize: 40, rulerGap: 6)
                }
            } else {
                EmptySmallLayout()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .containerBackground(for: .widget) { CameraBodyBackground() }
    }
}

/// The camera body stays dark in every appearance. The system removes it for tinted, clear and StandBy.
private struct CameraBodyBackground: View {
    var body: some View {
        LinearGradient(colors: [Color(white: 0.105), Color(white: 0.055)], startPoint: .top, endPoint: .bottom)
            .overlay {
                // One-pixel anodised edge that follows the system's widget corner.
                ContainerRelativeShape()
                    .strokeBorder(Color.white.opacity(0.07), lineWidth: 1)
            }
    }
}

private struct LoadedSmallLayout: View {
    let snapshot: CameraWidgetSnapshot
    let readoutSize: CGFloat
    let rulerGap: CGFloat

    @ScaledMetric(relativeTo: .caption2) private var rollSize: CGFloat = 11
    @ScaledMetric(relativeTo: .subheadline) private var nameSize: CGFloat = 15

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 0) {
                Image.filmViewfinder
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(WidgetInk.ink)
                    .widgetAccentable()
                Spacer(minLength: 4)
                Text(verbatim: snapshot.position.rollText)
                    .font(.system(size: rollSize, weight: .semibold, design: .monospaced))
                    .foregroundStyle(WidgetInk.muted)
            }
            Spacer(minLength: 0)
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(verbatim: snapshot.position.frameText)
                    .font(.system(size: readoutSize, weight: .medium, design: .monospaced))
                    .tracking(-2)
                    .foregroundStyle(WidgetInk.ink)
                    .widgetAccentable()
                Text(verbatim: "/\(RollPosition.length)")
                    .font(.system(size: 14, weight: .medium, design: .monospaced))
                    .foregroundStyle(WidgetInk.deep)
            }
            Text(verbatim: snapshot.displayName)
                .font(.system(size: nameSize, weight: .semibold).monospacedDigit())
                .foregroundStyle(WidgetInk.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.65)
                .padding(.top, -2)
            FrameRuler(frame: snapshot.position.frame)
                .frame(height: 11)
                .padding(.top, rulerGap)
        }
    }
}

/// No snapshot yet (first install, camera never opened, no App Group): a launcher, never a made-up counter.
private struct EmptySmallLayout: View {
    @ScaledMetric(relativeTo: .subheadline) private var titleSize: CGFloat = 15
    @ScaledMetric(relativeTo: .caption) private var brandSize: CGFloat = 12

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Image.filmViewfinder
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(WidgetInk.ink)
                .widgetAccentable()
            Spacer(minLength: 0)
            BrandSlices()
                .frame(height: 50)
            Spacer(minLength: 0)
            Text("widget.camera.title")
                .font(.system(size: titleSize, weight: .semibold))
                .foregroundStyle(WidgetInk.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.65)
            Text(verbatim: "FFFilm")
                .font(.system(size: brandSize, weight: .medium))
                .foregroundStyle(WidgetInk.muted)
                .lineLimit(1)
        }
    }
}
