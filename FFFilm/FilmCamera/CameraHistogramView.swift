#if os(iOS)
import SwiftUI

/// The finder's marks and the settings that move them share colours and text.
enum CameraHistogramStyle {
    static let highlight = Color(red: 0.95, green: 0.29, blue: 0.28)
    static let gray = Color(red: 0.98, green: 0.82, blue: 0.22)
    static let shadow = Color(red: 0.31, green: 0.75, blue: 0.93)

    /// "+3.0", or "+3" for a whole stop when `trimmed`.
    static func offset(_ ev: Double, trimmed: Bool = false) -> String {
        let tenths = (ev * 10).rounded() / 10
        let text = String(format: trimmed && tenths == tenths.rounded() ? "%+.0f" : "%+.1f", tenths)
        return text.replacingOccurrences(of: "-", with: "−")
    }

    static func setting(_ ev: Double) -> String { offset(ev, trimmed: true) + " EV" }

    /// Two stocks can place grey only a few hundredths of a stop apart,
    /// less than a pixel on the full scene scale.
    static func grayReading(_ ev: Float) -> String {
        let value = abs(ev) < 0.005 ? Float.zero : ev
        return String(format: "%.2f", value).replacingOccurrences(of: "-", with: "−")
    }

    static func filmOffset(_ ev: Float) -> String {
        (ev >= 0.005 ? "+" : "") + grayReading(ev) + " EV"
    }
}

/// The histogram is docked to the side of the screen, whatever the picture's
/// shape. On a phone it then lies over the film edge before it covers any of the
/// picture. Like `CameraPlacement`, it leaves room for the Pro dials whether or
/// not they are out, so it never jumps.
struct CameraHistogramPlacement: Equatable {
    static let full = CGSize(width: 54, height: 261)
    private static let margin: CGFloat = 8

    let frame: CGRect
    /// Lies on the film edge alone. Its lettering must not show through the numbers.
    let coversEdge: Bool
    /// Inset that keeps the dials clear of the histogram in a wide window.
    let dialsLeading: CGFloat

    init(gate: CameraGate, top: CGFloat, in space: CGSize, shutterBelow: Bool, dialsHeight: CGFloat) {
        let margin = Self.margin
        // Level with the picture. Beside a narrow one it has the whole height.
        let beside = gate.outer.minX >= Self.full.width
        let image = beside ? CGRect(origin: .zero, size: space)
            : gate.image.offsetBy(dx: 0, dy: top - gate.outer.minY)
        let clear = Self.full.width + margin
        // A landscape phone is too low for both, one above the other.
        let aside = !shutterBelow && space.width - clear - margin >= 400
        let floor = aside ? space.height : space.height - dialsHeight - margin
        let start = image.minY + margin
        let room = max(min(image.maxY, floor) - margin - start, min(80, image.height - 2 * margin), 0)
        let height = min(Self.full.height, room)
        let width = max(48, Self.full.width * height / Self.full.height)
        coversEdge = !beside && image.minX >= 48
        // The rail of a phone in portrait is nearly as wide, so it stops where the picture starts.
        frame = CGRect(x: 0, y: start + (room - height) / 2,
                       width: coversEdge ? min(width, image.minX) : width, height: height)
        dialsLeading = aside && (space.width - CameraParameterPanel.maxWidth) / 2 < clear ? clear : margin
    }
}

/// Scene brightness in EV100 on the side of the picture, measured before the
/// film look. This is the only view that reads `feed.histogram`, so its updates
/// never redraw the finder or the controls.
struct CameraHistogramView: View {
    let feed: CameraFeed
    let highlight: Double
    let shadow: Double
    let placement: CameraHistogramPlacement

    var body: some View {
        let frame = placement.frame
        if let histogram = feed.histogram, histogram.grayEV.isFinite, frame.height > 40 {
            ZStack {
                HistogramAxis(tint: placement.coversEdge ? 0.94 : 0.64, gray: histogram.grayEV)
                HistogramReadings(bins: histogram.bins, marks: marks(histogram.grayEV))
            }
            .frame(width: frame.width, height: frame.height)
            // Square where it meets the side of the screen.
            .clipShape(UnevenRoundedRectangle(bottomTrailingRadius: 12, topTrailingRadius: 12))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("camera.histogram")
            .accessibilityValue(Text(verbatim: spoken(histogram)))
            .accessibilityAddTraits(.updatesFrequently)
            .accessibilityIdentifier("camera-histogram")
            .position(x: frame.midX, y: frame.midY)
            // Focus, exposure and zoom gestures belong to the picture below.
            .allowsHitTesting(false)
        }
    }

    /// From the brightest down. Both limits are relative to 18% grey.
    private func marks(_ gray: Float) -> [HistogramMark] {
        [HistogramMark(ev: gray + Float(highlight), text: CameraHistogramStyle.offset(highlight),
                       color: CameraHistogramStyle.highlight, below: false),
         HistogramMark(ev: gray, text: "18%", color: CameraHistogramStyle.gray, below: false),
         HistogramMark(ev: gray + Float(shadow), text: CameraHistogramStyle.offset(shadow),
                       color: CameraHistogramStyle.shadow, below: true)]
    }

    private func spoken(_ histogram: CameraHistogram) -> String {
        func reading(_ ev: Float) -> String {
            String(format: "%.1f", ev).replacingOccurrences(of: "-", with: "−")
        }
        let limits = String(format: AppText.key("camera.histogram.value"), CameraHistogramStyle.grayReading(histogram.grayEV),
                            CameraHistogramStyle.setting(highlight), CameraHistogramStyle.setting(shadow),
                            CameraHistogramStyle.filmOffset(histogram.filmOffset))
        // Ignore stray pixels at both ends of the scene.
        let bins = histogram.bins
        guard let low = bins.firstIndex(where: { $0 > 0.02 }), let high = bins.lastIndex(where: { $0 > 0.02 }) else {
            return limits
        }
        let bottom = Float(HistogramScale.range.lowerBound)
        return limits + ", " + String(format: AppText.key("camera.histogram.range"),
                                      reading(bottom + Float(low) / 2), reading(bottom + Float(high + 1) / 2))
    }
}

private struct HistogramMark {
    let ev: Float
    let text: String
    let color: Color
    /// The shadow limit is lettered under its line, the others above.
    let below: Bool
}

/// Geometry shared by the fixed axis and the moving readings.
private struct HistogramScale {
    static let range: ClosedRange<CGFloat> = -6...21
    let size: CGSize
    let fontSize: CGFloat
    /// Left edge of the plot, to the right of the numbers.
    let split: CGFloat
    private let inset: CGFloat

    init(_ size: CGSize) {
        self.size = size
        let scale = size.height / CameraHistogramPlacement.full.height
        fontSize = min(11, max(8, 11 * scale))
        split = (size.width * 0.42).rounded()
        // Half a number has to fit beyond the first and last mark.
        inset = max(fontSize / 2 + 3, 11 * scale)
    }

    var pointsPerEV: CGFloat { (size.height - 2 * inset) / (Self.range.upperBound - Self.range.lowerBound) }
    func y(_ ev: CGFloat) -> CGFloat { inset + (Self.range.upperBound - ev) * pointsPerEV }

    func text(_ string: String, _ color: Color) -> Text {
        // Thin strokes disappear at the smallest size.
        Text(verbatim: string)
            .font(.system(size: fontSize, weight: fontSize < 10 ? .regular : .light).width(.condensed).monospacedDigit())
            .foregroundStyle(color)
    }
}

/// Keep the fixed EV ticks. The live reading replaces only a number that
/// would overlap it, without taking space from the bars or the 18% marker.
private struct HistogramAxis: View {
    let tint: Double
    let gray: Float

    var body: some View {
        Canvas { context, size in
            let scale = HistogramScale(size)
            // A plain tint. A material would blur the moving picture on every frame.
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.black.opacity(tint)))
            let grayY = HistogramScale.range.contains(CGFloat(gray)) ? scale.y(CGFloat(gray)) : nil
            if let grayY {
                let value = scale.text(CameraHistogramStyle.grayReading(gray), CameraHistogramStyle.gray).fontWeight(.medium)
                let label = context.resolve(value)
                let width = scale.split - 2
                var digits = context
                digits.translateBy(x: width, y: grayY)
                digits.scaleBy(x: min(1, (width - 1) / label.measure(in: size).width), y: 1)
                digits.draw(label, at: .zero, anchor: .trailing)
            }
            // Every third stop is numbered while the numbers fit, else every ninth.
            let spacing = scale.pointsPerEV * 3 >= scale.fontSize + 1 ? 3 : 9
            for ev in -6...21 {
                let y = scale.y(CGFloat(ev))
                let major = ev % 3 == 0
                // Short ticks, as on a ruler. Lines across the plot would compete with the marks.
                context.fill(Path(CGRect(x: scale.split, y: y - 0.5, width: major ? 5 : 3, height: 1)),
                             with: .color(.white.opacity(major ? 0.55 : 0.28)))
                guard (ev + 6) % spacing == 0 else { continue }
                if let grayY, abs(y - grayY) < scale.fontSize + 1 { continue }
                let number = ev > 0 ? "+\(ev)" : ev < 0 ? "−\(-ev)" : "0"
                context.draw(scale.text(number, Palette.text.opacity(0.86)), at: CGPoint(x: scale.split - 3, y: y), anchor: .trailing)
            }
        }
    }
}

private struct HistogramReadings: View {
    let bins: [Float]
    let marks: [HistogramMark]

    var body: some View {
        Canvas { context, size in
            let scale = HistogramScale(size)
            drawBars(in: context, scale: scale)
            let range = HistogramScale.range
            for mark in marks where range.contains(CGFloat(mark.ev)) {
                context.fill(Path(CGRect(x: scale.split, y: scale.y(CGFloat(mark.ev)) - 0.75,
                                         width: size.width - scale.split, height: 1.5)), with: .color(mark.color))
            }
            for (mark, y) in zip(marks, labelCenters(scale)) {
                // Beyond the axis there is no line, only which way it went.
                let arrow = CGFloat(mark.ev) > range.upperBound ? "↑" : CGFloat(mark.ev) < range.lowerBound ? "↓" : ""
                let label = context.resolve(scale.text(arrow + mark.text, mark.color))
                let width = min(label.measure(in: size).width, size.width - scale.split - 4)
                // Keeps the figures readable over a white bar.
                context.fill(Path(roundedRect: CGRect(x: size.width - 5 - width, y: y - scale.fontSize / 2,
                                                      width: width + 3, height: scale.fontSize), cornerRadius: 2),
                             with: .color(.black.opacity(0.72)))
                context.draw(label, at: CGPoint(x: size.width - 3.5, y: y), anchor: .trailing)
            }
        }
    }

    private func drawBars(in context: GraphicsContext, scale: HistogramScale) {
        let step = scale.pointsPerEV / 2
        let left = scale.split + 7
        let length = scale.size.width - 5 - left
        for (index, value) in bins.enumerated() where value > 0.003 {
            let top = scale.y(HistogramScale.range.lowerBound + CGFloat(index + 1) / 2)
            guard top >= 0 else { break }
            let bar = CGRect(x: left, y: top + step * 0.1, width: max(1, length * CGFloat(min(1, value))), height: step * 0.8)
            // The levels that fill most of the picture stand out in full white.
            context.fill(Path(bar), with: .color(.white.opacity(value >= 0.75 ? 1 : 0.72)))
        }
    }

    /// The marks can lie a third of a stop apart or beyond the axis. Find
    /// three places clear of all lines, giving visible marks first choice.
    private func labelCenters(_ scale: HistogramScale) -> [CGFloat] {
        let range = HistogramScale.range
        let height = scale.fontSize + 0.5
        let lines = marks.map { CGFloat($0.ev) }.filter(range.contains).map(scale.y)
        let first = height / 2, last = scale.size.height - height / 2
        let above = marks.indices.filter { CGFloat(marks[$0].ev) > range.upperBound }
        let below = marks.indices.filter { CGFloat(marks[$0].ev) < range.lowerBound }
        let visible = marks.indices.filter { range.contains(CGFloat(marks[$0].ev)) }
        var taken: [CGFloat] = []
        // Labels without a line stack from the edge inwards and keep their order.
        for index in visible + above + below.reversed() {
            let ev = CGFloat(marks[index].ev)
            let wanted = ev > range.upperBound ? first : ev < range.lowerBound ? last
                : scale.y(ev) + (marks[index].below ? 1 : -1) * (height / 2 + 1)
            // Search the half-point grid from the requested position out.
            // Most labels fit on the first try. Keep the lower point on a
            // tie, just as in an ascending scan of the entire scale.
            let limit = Int(floor((last - first) * 2))
            let target = min(CGFloat(limit), max(0, (wanted - first) * 2))
            var lower = Int(target), upper = lower + 1
            var center = min(last, max(first, wanted))
            while lower >= 0 || upper <= limit {
                let candidate: Int
                if upper > limit || (lower >= 0 && target - CGFloat(lower) <= CGFloat(upper) - target) {
                    candidate = lower
                    lower -= 1
                } else {
                    candidate = upper
                    upper += 1
                }
                let y = first + CGFloat(candidate) / 2
                guard lines.allSatisfy({ abs($0 - y) >= height / 2 + 0.5 }),
                      taken.allSatisfy({ abs($0 - y) >= height }) else { continue }
                center = y
                break
            }
            taken.append(center)
        }
        // All labels have the same height. Keep their visual order when
        // a limit runs off the scale or both limits crowd the grey line.
        return taken.sorted()
    }
}
#endif
