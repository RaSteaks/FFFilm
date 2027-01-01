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
    /// Numbers and bars still read on this much film edge or black.
    private static let least: CGFloat = 44

    let frame: CGRect
    /// The scale stands beside the photo, or lies below it with dark on the left.
    let axis: Axis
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
        axis = .vertical
        coversEdge = !beside && image.minX >= 48
        // The rail of a phone in portrait is nearly as wide, so it stops where the picture starts.
        frame = CGRect(x: 0, y: start + (room - height) / 2,
                       width: coversEdge ? min(width, image.minX) : width, height: height)
        dialsLeading = aside && (space.width - CameraParameterPanel.maxWidth) / 2 < clear ? clear : margin
    }

    /// A phone held on its side, in the space of the upright photo. The scale
    /// lies down below the photo to read the right way up. With the top of the
    /// phone to the left, that is the film edge it covers in portrait, so the
    /// histogram stays put on the screen like the picture. With too little film
    /// or black there it stands to the left of the photo, using the `outside`
    /// that is free beyond both ends of the finder. Only if neither side has
    /// room does it cover the photo, and then as little of it as it can.
    init(sideways gate: CameraGate, outside: CGFloat, in space: CGSize) {
        let image = gate.image
        let below = space.height - image.maxY, beside = image.minX + outside
        axis = below >= Self.least || beside < Self.least ? .horizontal : .vertical
        let room = axis == .horizontal ? below : beside
        coversEdge = room >= Self.least
        let depth = coversEdge ? min(Self.full.width, room) : Self.least
        let side = axis == .horizontal ? image.width : image.height
        let length = max(0, min(Self.full.height, side - 2 * Self.margin))
        frame = axis == .horizontal
            ? CGRect(x: image.midX - length / 2, y: space.height - depth, width: length, height: depth)
            : CGRect(x: min(0, image.minX - depth), y: image.midY - length / 2, width: depth, height: length)
        dialsLeading = Self.margin
    }
}

/// Scene brightness in EV100 beside or below the picture, measured before the
/// film look. This is the only view that reads `feed.histogram`, so its updates
/// never redraw the finder or the controls.
struct CameraHistogramView: View {
    let feed: CameraFeed
    let highlight: Double
    let shadow: Double
    let placement: CameraHistogramPlacement

    var body: some View {
        let frame = placement.frame, axis = placement.axis
        if let histogram = feed.histogram, histogram.grayEV.isFinite, min(frame.width, frame.height) > 40 {
            ZStack {
                HistogramAxis(axis: axis, tint: placement.coversEdge ? 0.94 : 0.64, gray: histogram.grayEV)
                HistogramReadings(axis: axis, bins: histogram.bins, marks: marks(histogram.grayEV))
            }
            .frame(width: frame.width, height: frame.height)
            // Square where it meets the side of the screen, rounded towards the picture.
            .clipShape(UnevenRoundedRectangle(topLeadingRadius: axis == .horizontal ? 12 : 0,
                                              bottomTrailingRadius: axis == .vertical ? 12 : 0, topTrailingRadius: 12))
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

    var visible: Bool { HistogramScale.range.contains(CGFloat(ev)) }

    /// Beyond the scale there is no line, only which way it went.
    func label(_ axis: Axis) -> String {
        if visible { return text }
        if CGFloat(ev) > HistogramScale.range.upperBound { return axis == .vertical ? "↑" + text : text + "→" }
        return (axis == .vertical ? "↓" : "←") + text
    }
}

/// Geometry shared by the fixed axis and the moving readings. Positions run
/// along the scale from its top or left end, depths across it from the numbers
/// towards the picture.
private struct HistogramScale {
    static let range: ClosedRange<CGFloat> = -6...21
    let axis: Axis
    let length: CGFloat
    let depth: CGFloat
    let fontSize: CGFloat
    /// Where the plot starts, beyond the numbers.
    let split: CGFloat
    private let inset: CGFloat

    init(_ size: CGSize, axis: Axis) {
        self.axis = axis
        length = axis == .vertical ? size.height : size.width
        depth = axis == .vertical ? size.width : size.height
        let scale = length / CameraHistogramPlacement.full.height
        fontSize = min(11, max(8, 11 * scale))
        // Under a lying scale the numbers need only their height.
        split = axis == .vertical ? (depth * 0.42).rounded() : fontSize + 4
        // Half a number has to fit beyond the first and last mark.
        inset = max(fontSize / 2 + 3, 11 * scale)
    }

    var pointsPerEV: CGFloat { (length - 2 * inset) / (Self.range.upperBound - Self.range.lowerBound) }

    /// Bright is up on a standing scale and to the right on a lying one.
    func position(_ ev: CGFloat) -> CGFloat {
        inset + (axis == .vertical ? Self.range.upperBound - ev : ev - Self.range.lowerBound) * pointsPerEV
    }

    func rect(at position: CGFloat, thickness: CGFloat, from near: CGFloat, to far: CGFloat) -> CGRect {
        axis == .vertical ? CGRect(x: near, y: position, width: far - near, height: thickness)
            : CGRect(x: position, y: depth - far, width: thickness, height: far - near)
    }

    /// The least distance between two numbers. Side by side they need more than one above the other.
    var pitch: CGFloat { axis == .vertical ? fontSize + 1 : 2 * fontSize }

    /// Numbers end just short of the ticks, or stand centred under them.
    func number(at position: CGFloat) -> CGPoint {
        axis == .vertical ? CGPoint(x: split - 3, y: position) : CGPoint(x: position, y: depth - (split - 1) / 2)
    }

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
    let axis: Axis
    let tint: Double
    let gray: Float

    var body: some View {
        Canvas { context, size in
            let scale = HistogramScale(size, axis: axis)
            // A plain tint. A material would blur the moving picture on every frame.
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.black.opacity(tint)))
            var reading: CGFloat?
            if HistogramScale.range.contains(CGFloat(gray)) {
                let value = scale.text(CameraHistogramStyle.grayReading(gray), CameraHistogramStyle.gray).fontWeight(.medium)
                let label = context.resolve(value)
                let width = label.measure(in: size).width
                var position = scale.position(CGFloat(gray))
                if axis == .vertical {
                    let column = scale.split - 2
                    var digits = context
                    digits.translateBy(x: column, y: position)
                    digits.scaleBy(x: min(1, (column - 1) / width), y: 1)
                    digits.draw(label, at: .zero, anchor: .trailing)
                } else {
                    let half = width / 2 + 3
                    position = min(scale.length - half, max(half, position))
                    context.draw(label, at: scale.number(at: position))
                }
                reading = position
            }
            // Every third stop is numbered while the numbers fit, else every ninth.
            let spacing = scale.pointsPerEV * 3 >= scale.pitch ? 3 : 9
            for ev in -6...21 {
                let position = scale.position(CGFloat(ev))
                let major = ev % 3 == 0
                // Short ticks, as on a ruler. Lines across the plot would compete with the marks.
                let tick = scale.rect(at: position - 0.5, thickness: 1, from: scale.split, to: scale.split + (major ? 5 : 3))
                context.fill(Path(tick), with: .color(.white.opacity(major ? 0.55 : 0.28)))
                guard (ev + 6) % spacing == 0 else { continue }
                if let reading, abs(position - reading) < scale.pitch { continue }
                let number = ev > 0 ? "+\(ev)" : ev < 0 ? "−\(-ev)" : "0"
                context.draw(scale.text(number, Palette.text.opacity(0.86)), at: scale.number(at: position),
                             anchor: axis == .vertical ? .trailing : .center)
            }
        }
    }
}

private struct HistogramReadings: View {
    let axis: Axis
    let bins: [Float]
    let marks: [HistogramMark]

    var body: some View {
        Canvas { context, size in
            let scale = HistogramScale(size, axis: axis)
            drawBars(in: context, scale: scale)
            for mark in marks where mark.visible {
                let line = scale.rect(at: scale.position(CGFloat(mark.ev)) - 0.75, thickness: 1.5, from: scale.split, to: scale.depth)
                context.fill(Path(line), with: .color(mark.color))
            }
            let labels = marks.map { context.resolve(scale.text($0.label(axis), $0.color)) }
            let widths = labels.map { $0.measure(in: size).width }
            let boxes = axis == .vertical ? standingLabels(scale, widths) : lyingLabels(scale, widths)
            for (label, box) in zip(labels, boxes) {
                guard let box else { continue }
                // Keeps the figures readable over a white bar.
                context.fill(Path(roundedRect: box.insetBy(dx: axis == .vertical ? -1.5 : -0.5, dy: 0), cornerRadius: 2),
                             with: .color(.black.opacity(0.72)))
                context.draw(label, at: CGPoint(x: box.maxX, y: box.midY), anchor: .trailing)
            }
        }
    }

    private func drawBars(in context: GraphicsContext, scale: HistogramScale) {
        let step = scale.pointsPerEV / 2
        let near = scale.split + 7
        let length = scale.depth - 5 - near
        for (index, value) in bins.enumerated() where value > 0.003 {
            // The end of the half stop nearer the start of the scale.
            let start = scale.position(HistogramScale.range.lowerBound + CGFloat(axis == .vertical ? index + 1 : index) / 2)
            guard start >= 0 else { break }
            let bar = scale.rect(at: start + step * 0.1, thickness: step * 0.8,
                                 from: near, to: near + max(1, length * CGFloat(min(1, value))))
            // The levels that fill most of the picture stand out in full white.
            context.fill(Path(bar), with: .color(.white.opacity(value >= 0.75 ? 1 : 0.72)))
        }
    }

    /// At the picture's side, one above the other.
    private func standingLabels(_ scale: HistogramScale, _ widths: [CGFloat]) -> [CGRect?] {
        zip(labelCenters(scale), widths).map { y, width in
            let width = min(width, scale.depth - scale.split - 4)
            return CGRect(x: scale.depth - 3.5 - width, y: y - scale.fontSize / 2, width: width, height: scale.fontSize)
        }
    }

    /// In one row under the picture. Each limit keeps to the outer side of its
    /// line and moves in only at the ends of the scale. Middle grey always has
    /// its reading underneath, so it is named only with room beside its line.
    private func lyingLabels(_ scale: HistogramScale, _ widths: [CGFloat]) -> [CGRect?] {
        // The gap is from the middle of a line. It lets the name fit between limits 7/3 EV away.
        let margin: CGFloat = 5, gap: CGFloat = 1.25
        let lines = marks.map { scale.position(CGFloat($0.ev)) }
        var leads = [lines[0] + gap, lines[1], lines[2] - gap - widths[2]]
        // From dark to bright. Marks beyond the scale meet at its end, where
        // their labels stay in order and apart.
        let row = marks[1].visible ? [2, 0] : [2, 1, 0]
        var edge = margin
        for index in row {
            leads[index] = max(leads[index], edge)
            edge = leads[index] + widths[index] + 2 * gap
        }
        edge = scale.length - margin
        for index in row.reversed() {
            leads[index] = min(leads[index], edge - widths[index])
            edge = leads[index] - 2 * gap
        }
        var boxes: [CGRect?] = marks.indices.map {
            CGRect(x: leads[$0], y: 3, width: widths[$0], height: scale.fontSize)
        }
        if marks[1].visible {
            let line = lines[1], room = widths[1] + 2 * gap
            let darker = max(lines[2], leads[2] + widths[2]), brighter = min(lines[0], leads[0])
            if darker <= line, line + room <= brighter {
                boxes[1]?.origin.x = line + gap
            } else if line <= brighter, line - room >= darker {
                boxes[1]?.origin.x = line - room + gap
            } else {
                boxes[1] = nil
            }
        }
        return boxes
    }

    /// The marks can lie a third of a stop apart or beyond the axis. Find
    /// three places clear of all lines, giving visible marks first choice.
    private func labelCenters(_ scale: HistogramScale) -> [CGFloat] {
        let range = HistogramScale.range
        let height = scale.fontSize + 0.5
        let lines = marks.map { CGFloat($0.ev) }.filter(range.contains).map(scale.position)
        let first = height / 2, last = scale.length - height / 2
        let above = marks.indices.filter { CGFloat(marks[$0].ev) > range.upperBound }
        let below = marks.indices.filter { CGFloat(marks[$0].ev) < range.lowerBound }
        let visible = marks.indices.filter { range.contains(CGFloat(marks[$0].ev)) }
        var taken: [CGFloat] = []
        // Labels without a line stack from the edge inwards and keep their order.
        for index in visible + above + below.reversed() {
            let ev = CGFloat(marks[index].ev)
            let wanted = ev > range.upperBound ? first : ev < range.lowerBound ? last
                : scale.position(ev) + (marks[index].below ? 1 : -1) * (height / 2 + 1)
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
