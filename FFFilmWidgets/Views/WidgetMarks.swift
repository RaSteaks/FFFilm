import SwiftUI
import WidgetKit

/// One tick per frame with long ticks at 1, 12, 24 and 36, and a full-height index on the next frame.
/// The exposed ticks and the index form the accent layer; the frames still to shoot stay in the default layer.
struct FrameRuler: View {
    let frame: Int
    var exposed = WidgetInk.ink.opacity(0.88)
    var remaining = WidgetInk.deep
    var index = WidgetInk.ink

    @Environment(\.displayScale) private var displayScale

    var body: some View {
        ZStack {
            // The tick under the index is left out, so a translucent index never shows it through.
            RulerTicks(first: frame + 1, last: RollPosition.length, scale: displayScale)
                .fill(remaining)
            ZStack {
                RulerTicks(first: 1, last: frame - 1, scale: displayScale)
                    .fill(exposed)
                RulerIndex(frame: frame, scale: displayScale)
                    .fill(index)
            }
            .widgetAccentable()
        }
        .accessibilityHidden(true)
    }
}

private enum RulerGeometry {
    /// Tick centres run from 1pt inside one edge to 1pt inside the other, so the 2pt index never clips.
    static func centre(of frame: Int, in rect: CGRect) -> CGFloat {
        let pitch = (rect.width - 2) / CGFloat(RollPosition.length - 1)
        return rect.minX + 1 + CGFloat(frame - 1) * pitch
    }

    /// Hairlines start on a device pixel so every tick keeps the same weight.
    static func snap(_ value: CGFloat, scale: CGFloat) -> CGFloat {
        guard scale > 0 else { return value }
        return (value * scale).rounded() / scale
    }
}

private struct RulerTicks: Shape {
    let first: Int
    let last: Int
    let scale: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path()
        guard first <= last else { return path }
        for frame in first...last {
            let notch = frame == 1 || frame % 12 == 0
            let width: CGFloat = notch ? 1.5 : 1
            let height = rect.height * (notch ? 0.72 : 0.42)
            let minX = RulerGeometry.snap(RulerGeometry.centre(of: frame, in: rect) - width / 2, scale: scale)
            path.addRoundedRect(in: CGRect(x: minX, y: rect.maxY - height, width: width, height: height),
                                cornerSize: CGSize(width: width / 2, height: width / 2))
        }
        return path
    }
}

private struct RulerIndex: Shape {
    let frame: Int
    let scale: CGFloat

    func path(in rect: CGRect) -> Path {
        let minX = RulerGeometry.snap(RulerGeometry.centre(of: frame, in: rect) - 1, scale: scale)
        return Path(roundedRect: CGRect(x: minX, y: rect.minY, width: 2, height: rect.height), cornerRadius: 1)
    }
}

/// A 270° counter ring that opens downwards and fills with the exposed share of the roll.
struct FrameRing: View {
    let completed: Double

    var body: some View {
        ZStack {
            Circle()
                .trim(from: 0, to: Self.sweep)
                .stroke(Color.white.opacity(0.28), style: Self.stroke)
            Circle()
                .trim(from: 0, to: Self.sweep * completed)
                .stroke(Color.white, style: Self.stroke)
                .widgetAccentable()
        }
        .rotationEffect(.degrees(135))
        .padding(5)
        .accessibilityHidden(true)
    }

    private static var sweep: Double { 0.75 }
    private static var stroke: StrokeStyle { StrokeStyle(lineWidth: 4.5, lineCap: .round) }
}

/// The app icon's three time slices, measured from design/icon/source and normalised to 100 × 112.
struct BrandSlices: View {
    var body: some View {
        ZStack {
            ForEach(0..<3, id: \.self) { index in
                SliceShape(index: index).fill(WidgetInk.slices[index])
            }
        }
        .aspectRatio(100 / 112, contentMode: .fit)
        .accessibilityHidden(true)
    }
}

private struct SliceShape: Shape {
    let index: Int

    func path(in rect: CGRect) -> Path {
        let quads: [[CGPoint]] = [
            [CGPoint(x: 0, y: 35.1), CGPoint(x: 31.4, y: 18.1), CGPoint(x: 31.4, y: 96.5), CGPoint(x: 0, y: 112)],
            [CGPoint(x: 35.1, y: 25.1), CGPoint(x: 64.9, y: 8.7), CGPoint(x: 64.9, y: 92.3), CGPoint(x: 35.1, y: 106.8)],
            [CGPoint(x: 68.3, y: 17.7), CGPoint(x: 100, y: 0), CGPoint(x: 100, y: 86.5), CGPoint(x: 68.3, y: 103.1)],
        ]
        var path = Path()
        path.addLines(quads[index].map {
            CGPoint(x: rect.minX + $0.x / 100 * rect.width, y: rect.minY + $0.y / 112 * rect.height)
        })
        path.closeSubpath()
        return path
    }
}
