#if os(iOS)
import SwiftUI

/// A wheel behind the lower edge of the picture. Each doubling of the
/// magnification takes the same angle, as on the system camera.
struct CameraZoomDial: View {
    let value: Double
    let setup: CameraSetup
    /// The lettering stands upright on a phone held sideways, the wheel does not turn.
    @Environment(\.cameraTurn) private var turn

    private static let height: CGFloat = 128
    private static let degreesPerStop = 16.0
    /// Matches the rim of the wheel on a phone, so the marks follow the finger.
    static let pointsPerStop: CGFloat = 62

    var body: some View {
        Canvas { context, size in draw(in: context, size: size) }
            .frame(maxWidth: 440).frame(height: Self.height)
            // Lettering between the marks keeps to its place on the wheel.
            .dynamicTypeSize(...DynamicTypeSize.xLarge)
            .contentShape(Rectangle())
            .accessibilityHidden(true)
    }

    private func draw(in context: GraphicsContext, size: CGSize) {
        // The rim touches the top in the middle and both lower corners.
        let half = size.width / 2
        let radius = (half * half + size.height * size.height) / (2 * size.height)
        let center = CGPoint(x: half, y: radius)
        context.fill(Path(ellipseIn: CGRect(x: center.x - radius, y: 0, width: radius * 2, height: radius * 2)),
                     with: .color(.black.opacity(0.55)))
        // Keeps the rim visible where the wheel leaves a short frame.
        context.stroke(Path(ellipseIn: CGRect(x: center.x - radius, y: 0.5, width: radius * 2, height: radius * 2)),
                       with: .color(Palette.line), lineWidth: 1)

        func rotated(to magnification: Double) -> (context: GraphicsContext, degrees: Double)? {
            let degrees = log2(magnification / value) * Self.degreesPerStop
            guard abs(degrees) < 72 else { return nil }
            var turned = context
            turned.translateBy(x: center.x, y: center.y)
            turned.rotate(by: .degrees(degrees))
            return (turned, degrees)
        }

        for (mark, major) in marks {
            guard let (turned, _) = rotated(to: mark) else { continue }
            var line = Path()
            line.move(to: CGPoint(x: 0, y: -radius + 12))
            line.addLine(to: CGPoint(x: 0, y: -radius + (major ? 27 : 23)))
            turned.stroke(line, with: .color(Palette.text.opacity(major ? 1 : 0.45)), lineWidth: major ? 1.5 : 1)
        }
        // The reading in the middle covers marks that pass beneath it.
        for stop in setup.stops {
            guard let (turned, degrees) = rotated(to: Double(stop.magnification)), abs(degrees) > 9 else { continue }
            upright(turned, Text(verbatim: Self.title(stop.magnification)).font(.footnote.weight(.semibold))
                .foregroundStyle(Palette.text), at: CGPoint(x: 0, y: -radius + 41))
            // Turned, the focal length would run into the magnification.
            if !turn.sideways, stop.zoom == 1, abs(degrees) > 13, let focal = stop.lens.focalLength {
                turned.draw(focalText(Double(focal)).foregroundStyle(Palette.text.opacity(0.6)),
                            at: CGPoint(x: 0, y: -radius + 57))
            }
        }
        var pointer = Path()
        pointer.addLines([CGPoint(x: half - 4, y: 5), CGPoint(x: half + 4, y: 5), CGPoint(x: half, y: 15)])
        pointer.closeSubpath()
        context.fill(pointer, with: .color(Palette.text))
        // On its side the two readings stand next to each other, the zoom above.
        let side: CGFloat = turn.sideways ? (turn > 0 ? 1 : -1) : 0
        let reading = side == 0 ? CGPoint(x: half, y: 42) : CGPoint(x: half + 10 * side, y: 50)
        let below = side == 0 ? CGPoint(x: half, y: 60) : CGPoint(x: half - 10 * side, y: 50)
        upright(context, Text(verbatim: Self.title(value) + "×").font(.callout.bold()).foregroundStyle(Palette.text),
                at: reading)
        if let lens = setup.coveringLens(value), let focal = lens.focalLength {
            upright(context, focalText(Double(focal) * value / Double(lens.factor)).foregroundStyle(Palette.text),
                    at: below)
        }
    }

    private func upright(_ context: GraphicsContext, _ text: Text, at point: CGPoint) {
        var turned = context
        turned.translateBy(x: point.x, y: point.y)
        turned.rotate(by: .degrees(turn))
        turned.draw(text, at: .zero)
    }

    private func focalText(_ millimetres: Double) -> Text {
        Text(verbatim: String(format: "%.0f MM", millimetres)).font(.caption2.weight(.medium))
    }

    /// Tenths up to 2×, halves up to 5×, then whole steps.
    private var marks: [(Double, Bool)] {
        let scale = setup.scale
        let tenths = stride(from: 1, to: 20, by: 1).map { Double($0) / 10 }
        let halves = stride(from: 4, to: 10, by: 1).map { Double($0) / 2 }
        let whole = stride(from: 5, through: 64, by: 1).map { Double($0) }
        let stops = setup.stops.map { Double($0.magnification) }
        return (tenths + halves + whole)
            .filter { scale.contains($0) }
            .map { mark in (mark, mark.rounded() == mark || stops.contains { abs($0 - mark) < 0.01 }) }
    }

    /// ".5", "1", "2.4", as engraved on the system camera.
    static func title(_ factor: Double) -> String {
        let tenths = (factor * 10).rounded()
        let text = String(format: tenths.truncatingRemainder(dividingBy: 10) == 0 ? "%.0f" : "%.1f", tenths / 10)
        return text.hasPrefix("0.") ? String(text.dropFirst()) : text
    }
}
#endif
