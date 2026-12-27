#if os(macOS)
import Foundation
import simd

/// Finds film-base bands in bounded, top-left RGBA previews without altering source pixels.
/// Color, transverse texture and two-sided transitions retain evidence lost by a luminance average.
nonisolated enum FilmFrameDetection {
    private typealias Color = SIMD3<Double>
    private struct Row {
        var lanes: [Color]
        var laneTextures: [Double]
        var color: Color
        var texture: Double
    }
    private struct Gap {
        var start: Int
        var end: Int
        var center: Int { (start + end) / 2 }
        var color: Color
        var quality: Double
        var edgeSupport: Double
        var strong: Bool
        var slope = 0.0
    }

    /// Compatibility entry point: callers measuring pitch still receive gap-center intervals.
    static func frames(pixels: [UInt8], width: Int, height: Int) -> [FilmRect] {
        analyze(pixels: pixels, width: width, height: height).splitFrames
    }

    static func analyze(pixels: [UInt8], width: Int, height: Int) -> FilmDetectionResult {
        var performance = FilmPerformance()
        return analyze(pixels: pixels, width: width, height: height, performance: &performance)
    }

    static func analyze(pixels: [UInt8], width: Int, height: Int,
                        performance: inout FilmPerformance, baseColor: SIMD3<Double>? = nil, baseCrossPosition: Double = 0.5,
                        preferredPitches: [Double] = [], perforationPitch: Double? = nil,
                        format: FilmFormat? = nil) -> FilmDetectionResult {
        let started = ContinuousClock.now
        let (area, overflow) = width.multipliedReportingOverflow(by: height)
        guard width > 0, height > 0, !overflow, area <= Int.max / 4,
              pixels.count == area * 4 else { return FilmDetectionResult() }
        let horizontal = width >= height
        let length = horizontal ? width : height, cross = horizontal ? height : width
        guard length > 10, cross > 4 else { return FilmDetectionResult() }
        func pixel(_ position: Int, _ transverse: Int) -> Color {
            let offset = horizontal ? (transverse * width + position) * 4 : (position * width + transverse) * 4
            return Color(Double(pixels[offset]), Double(pixels[offset + 1]), Double(pixels[offset + 2]))
        }

        var rows = measureRows(length: length, cross: cross, pixel: pixel)
        // Adapt to scan grain, but cap tolerance so textured scenes cannot teach us to ignore texture.
        let noise = min(10, max(3, percentile(rows.map(\.texture), 0.15) * 1.5 + 2))
        let colorTolerance = noise * 1.75
        let baseTolerance = max(14, noise * 2.5)
        let sceneColor = median(rows.map(\.color))
        var marginColor: Color? = baseColor
        var manualReference = baseColor
        var rails: FilmRailEvidence?
        // Prefer the innermost stable pair of margins. An outer black scanner holder must
        // not make black objects inside a negative look more convincing than the orange base.
        for fraction in [0.04, 0.09, 0.14] {
            let first = (0..<24).map { pixel(min(length - 1, (2 * $0 + 1) * length / 48), Int(Double(cross) * fraction)) }
            let last = (0..<24).map { pixel(min(length - 1, (2 * $0 + 1) * length / 48), min(cross - 1, Int(Double(cross) * (1 - fraction)))) }
            let firstColor = median(first), lastColor = median(last)
            let color = (firstColor + lastColor) / 2
            if difference(color, sceneColor) > max(6, noise),
               first.filter({ difference($0, firstColor) <= colorTolerance }).count >= 20,
               last.filter({ difference($0, lastColor) <= colorTolerance }).count >= 20,
               let pair = FilmRailEvidence(fraction: fraction, first: firstColor, last: lastColor, tolerance: colorTolerance) {
                // A click guides gap classification. Keep independently measured
                // rails only if their illumination at the click agrees with it.
                if let baseColor {
                    let corrected = baseColor - pair.gradient * (baseCrossPosition - 0.5)
                    guard difference(corrected, color) <= baseTolerance else { continue }
                    manualReference = corrected
                }
                marginColor = color
                rails = pair
            }
        }
        if let rails, rails.gradient != .zero {
            rows = measureRows(length: length, cross: cross, gradient: rails.gradient, pixel: pixel)
        }
        let minimumWidth = max(2, length / 900)
        let maximumWidth = min(length / 8, max(12, Int(Double(cross) * 0.18)))
        let flankWidth = max(3, min(12, cross / 30))
        let minimumFrame = max(6, Int(Double(cross) * 0.35))
        var gaps: [Gap] = []
        var index = 0
        while index < length {
            guard rows[index].texture <= noise else { index += 1; continue }
            let start = index, reference = rows[index].color
            // Use the candidate's own noise floor for color changes. Texture elsewhere in the
            // scene must not merge a faint, clean base band into its neighboring frame.
            let localTolerance = min(colorTolerance, max(4, rows[start].texture * 1.5 + 3))
            var goodRows = 0
            func matches(_ position: Int) -> Bool {
                position < length && rows[position].texture <= noise
                    && difference(rows[position].color, reference) <= localTolerance
            }
            while index < length {
                if matches(index) { goodRows += 1; index += 1 }
                // Bridge one damaged scan line only when the same base color resumes immediately.
                else if matches(index + 1) { index += 1 }
                else { break }
            }
            let end = index, span = end - start
            guard goodRows >= minimumWidth, span <= maximumWidth,
                  start >= minimumFrame, end <= length - minimumFrame else { continue }
            let color = median(rows[start..<end].map(\.color))
            let minimumContrast = max(6, percentile(rows[start..<end].map(\.texture), 0.5) * 2 + 3)
            var contrasts: [Double] = []
            for lane in 0..<7 {
                let before = median(rows[(start - flankWidth)..<start].map { $0.lanes[lane] })
                let after = median(rows[end..<(end + flankWidth)].map { $0.lanes[lane] })
                if let strength = twoSidedContrast(of: color, before: before, after: after, minimum: minimumContrast) {
                    contrasts.append(strength)
                }
            }
            guard contrasts.count >= 3 else { continue }
            let contrast = percentile(contrasts, 0.5)
            let quality = Double(contrasts.count) / 7 * (0.5 + 0.5 * min(1, contrast / 24))
                * (1 - 0.5 * Double(span) / Double(maximumWidth))
            // Persistent matching color on BOTH film margins helps distinguish base from sky/shadows.
            // It is supporting evidence only: tightly cropped scans may have no visible margins.
            let support = marginColor.map { max(0, 1 - difference($0, color) / colorTolerance) } ?? 0
            gaps.append(Gap(start: start, end: end, color: color, quality: quality,
                            edgeSupport: support, strong: contrasts.count >= 6))
        }

        // A slanted seam can be narrower than its displacement across the
        // strip. Recheck each lane before rejecting it for high row texture.
        if cross >= 64 {
            let slanted = slantedGaps(rows, cross: cross, minimumFrame: minimumFrame,
                                     maximumWidth: maximumWidth, flank: flankWidth,
                                     noise: noise, margin: marginColor)
            for gap in slanted {
                if let index = gaps.firstIndex(where: { $0.start < gap.end && gap.start < $0.end }) {
                    gaps[index] = gap
                } else { gaps.append(gap) }
            }
        }

        // Learn one base color from compatible gaps; never mix unrelated dark and bright scene bands.
        // Repetition has a capped bonus, so numerous weak scene candidates cannot win by count alone.
        // Use the same minimum frame extent as candidate eligibility. A stricter second
        // cutoff discards alternating valid frames after aspect-preserving resampling.
        let separation = max(8, minimumFrame)
        var best: [Gap] = [], bestScore = 0.0
        var bestCorroborated = false
        for seed in gaps where seed.strong {
            if let manualReference, difference(seed.color, manualReference) > baseTolerance { continue }
            let compatible = gaps.filter { $0.strong && difference($0.color, seed.color) <= baseTolerance }
                .sorted { $0.quality > $1.quality }
            var group: [Gap] = []
            for gap in compatible where group.allSatisfy({ abs($0.center - gap.center) >= separation }) {
                group.append(gap)
            }
            let quality = group.map(\.quality).reduce(0, +) / Double(group.count)
            let support = group.map(\.edgeSupport).reduce(0, +) / Double(group.count)
            guard quality >= 0.5 else { continue }
            // Independent matching gaps or matching film margins corroborate a base color.
            // An isolated, unsupported scene stripe remains a fallback even if its narrow
            // width gives it a higher local score. Groups must pass the quality floor above;
            // additional repeats beyond the second do not raise this priority.
            let corroborated = group.count > 1 || support >= 0.5
            let score = quality + 0.45 * support + (group.count > 1 ? 0.15 : 0)
            if (corroborated && !bestCorroborated) || (corroborated == bestCorroborated && score > bestScore) {
                best = group; bestScore = score; bestCorroborated = corroborated
            }
        }
        // Keep close competitors until the sequence fit. Picking the locally
        // sharpest stripe first could otherwise discard the true gap.
        let reference = manualReference ?? best.first?.color
        let plausible = gaps.filter { gap in
            reference.map { difference(gap.color, $0) <= baseTolerance } ?? true
        }
        func normalized(_ gap: Gap, corroborated: Bool = false) -> FilmDetectedGap {
            FilmDetectedGap(start: Double(gap.start) / Double(length), end: Double(gap.end) / Double(length),
                            color: gap.color, corroborated: corroborated || gap.edgeSupport >= 0.5,
                            inferred: !gap.strong, quality: gap.quality, slope: gap.slope)
        }
        let measured = plausible.sorted { $0.center < $1.center }.map { normalized($0) }
        let fallback = best.sorted { $0.center < $1.center }.map { normalized($0, corroborated: best.count > 1) }
        let normalizedGaps = optimizedGaps(measured, fallback: fallback, rows: rows,
                                           cross: cross, noise: noise, preferredPitches: preferredPitches,
                                           perforationPitch: perforationPitch, format: format)
        performance.record(.coarseDetection, since: started)
        let boundaryStart = ContinuousClock.now
        let result = assemble(gaps: normalizedGaps, marginColor: marginColor, tolerance: colorTolerance,
                              pixels: pixels, width: width, height: height, rails: rails)
        performance.record(.boundaries, since: boundaryStart)
        return result
    }

    private static func measureRows(length: Int, cross: Int, gradient: Color = .zero, pixel: (Int, Int) -> Color) -> [Row] {
        // Seven independent bands cover the image area, leaving edge markings and sprockets out.
        // Medians of five samples tolerate isolated dust without scanning every preview pixel.
        // On wider previews the three central samples stay close enough to
        // see a narrow oblique seam. The two outer samples still test texture.
        let spacing = min(0.2, 6 * 7 / (0.6 * Double(cross)))
        let fractions = [0.1, 0.5 - spacing, 0.5, 0.5 + spacing, 0.9]
        let samplesByLane = (0..<7).map { lane in
            fractions.map { sample in
                let fraction = 0.2 + 0.6 * (Double(lane) + sample) / 7
                let index = min(cross - 1, Int(Double(cross) * fraction))
                return (index, gradient * (Double(index) / Double(cross) - 0.5))
            }
        }
        return (0..<length).map { position in
            var lanes: [Color] = [], textures: [Double] = [], laneTextures: [Double] = []
            lanes.reserveCapacity(7)
            textures.reserveCapacity(7)
            laneTextures.reserveCapacity(7)
            for positions in samplesByLane {
                func sample(_ i: Int) -> Color { pixel(position, positions[i].0) - positions[i].1 }
                let lane = measureLane(sample(0), sample(1), sample(2), sample(3), sample(4))
                lanes.append(lane.color)
                textures.append(lane.fourth)
                laneTextures.append(lane.third)
            }
            let color = median(lanes)
            let spread = percentile(lanes.map { difference($0, color) }, 0.8)
            return Row(lanes: lanes, laneTextures: laneTextures, color: color, texture: max(spread, percentile(textures, 0.7)))
        }
    }

    /// The middle two of four values are the larger pair minimum and the
    /// smaller pair maximum (in either order). Inserting the fifth clips it
    /// to that interval for the median, independently for each RGB channel.
    private static func measureLane(_ a: Color, _ b: Color, _ c: Color, _ d: Color, _ e: Color)
        -> (color: Color, third: Double, fourth: Double) {
        let x = simd_max(simd_min(a, b), simd_min(c, d))
        let y = simd_min(simd_max(a, b), simd_max(c, d))
        let color = simd_clamp(e, simd_min(x, y), simd_max(x, y))

        // Texture uses both the third and fourth deviations. The latter is
        // the second largest, so it also needs the larger pair maximum.
        let da = difference(a, color), db = difference(b, color)
        let dc = difference(c, color), dd = difference(d, color)
        let de = difference(e, color)
        let left = max(da, db), right = max(dc, dd)
        let u = max(min(da, db), min(dc, dd)), v = min(left, right)
        let upper = max(u, v)
        let third = min(max(de, min(u, v)), upper)
        let fourth = max(upper, min(de, max(left, right)))
        return (color, third, fourth)
    }

    /// Consolidated tile observations are expressed in the whole preview's
    /// normalized coordinate system. Never treat the edge of a tile as a cut.
    static func optimizedGaps(_ gaps: [FilmDetectedGap], pixels: [UInt8], width: Int, height: Int,
                              preferredPitches: [Double], perforationPitch: Double? = nil,
                              rails: FilmRailEvidence? = nil, format: FilmFormat? = nil) -> [FilmDetectedGap] {
        let sorted = gaps.sorted { $0.center < $1.center }
        guard gaps.count >= 3 else { return sorted }
        let horizontal = width >= height
        let length = max(width, height), cross = min(width, height)
        let rows = measureRows(length: length, cross: cross, gradient: rails?.gradient ?? .zero) { position, transverse in
            let index = (horizontal ? transverse * width + position : position * width + transverse) * 4
            return Color(Double(pixels[index]), Double(pixels[index + 1]), Double(pixels[index + 2]))
        }
        let noise = min(10, max(3, percentile(rows.map(\.texture), 0.15) * 1.5 + 2))
        return optimizedGaps(sorted, fallback: sorted, rows: rows, cross: cross,
                             noise: noise, preferredPitches: preferredPitches, perforationPitch: perforationPitch,
                             format: format)
    }

    private static func optimizedGaps(_ gaps: [FilmDetectedGap], fallback: [FilmDetectedGap],
                                      rows: [Row], cross: Int, noise: Double,
                                      preferredPitches: [Double], perforationPitch: Double?,
                                      format: FilmFormat?) -> [FilmDetectedGap] {
        let length = Double(rows.count)
        guard let fit = FilmGapSequence.fit(gaps, length: length, cross: Double(cross), preferredPitches: preferredPitches),
              let first = fit.anchors.first, let last = fit.anchors.last else { return fallback }
        let base = median(fit.anchors.map { $0.gap.color })
        // A sequence of unrelated scene colors is not evidence of film base.
        guard fit.anchors.allSatisfy({ difference($0.gap.color, base) <= max(14, noise * 2.5) }) else { return fallback }
        var selected = fit.anchors.map { anchor in
            var gap = anchor.gap
            gap.corroborated = true
            return gap
        }
        // Two different 120 formats can span one long slot or nearly two
        // regular slots. A 135 half-frame needs a measured four-hole interval.
        // Either split also requires an independently supported band.
        let innerPitches = format == .film120 ? preferredPitches : perforationPitch.map { [4 * $0] } ?? []
        var measuredSplits = Set<Int>()
        func supportsInterval(_ fraction: Double) -> Bool {
            innerPitches.contains { abs(fraction * length - $0) <= max(1, $0 * 0.05) }
        }
        for gap in fallback {
            guard selected.allSatisfy({ abs($0.center - gap.center) * length > 0.2 * fit.pitch }) else { continue }
            if let (left, right) = zip(fit.anchors, fit.anchors.dropFirst()).first(where: { left, right in
                left.gap.center < gap.center && gap.center < right.gap.center
            }) {
                let periods = right.slot - left.slot
                if !left.gap.inferred, !right.gap.inferred, !gap.inferred,
                   gap.corroborated, gap.quality >= 0.5,
                   supportsInterval(gap.center - left.gap.center),
                   supportsInterval(right.gap.center - gap.center) {
                    measuredSplits.insert(left.slot)
                } else {
                    // A missing anchor leaves more room for an unrelated scene stripe.
                    // Admit a measured replacement only near an interior transport slot.
                    guard periods > 1 else { continue }
                    let offset = (gap.center - left.gap.center) * Double(periods) / (right.gap.center - left.gap.center)
                    let slot = offset.rounded()
                    guard slot >= 1, slot < Double(periods), abs(offset - slot) <= FilmGapSequence.slotTolerance else { continue }
                }
            }
            selected.append(gap)
        }
        let halfWidth = max(1, percentile(fit.anchors.map { ($0.gap.end - $0.gap.start) * length }, 0.5) / 2)
        let tolerance = noise * 1.75
        func consider(_ center: Double, pitch: Double) {
            guard selected.allSatisfy({ abs($0.center * length - center) > pitch * 0.2 }) else { return }
            let start = max(0, Int((center - halfWidth).rounded()))
            let end = min(rows.count, Int((center + halfWidth).rounded()))
            guard end > start else { return }
            let matching = rows[start..<end].count { $0.texture <= noise && difference($0.color, base) <= tolerance }
            guard matching * 4 >= (end - start) * 3 else { return }
            // Do not turn a clear leader/trailer into another exposure. A
            // narrow subject in one lane still counts on an underexposed scan.
            for direction in [-1.0, 1.0] {
                let middle = center + direction * pitch * 0.5
                let lo = max(0, Int(middle - 0.35 * pitch)), hi = min(rows.count, Int(middle + 0.35 * pitch))
                guard hi > lo else { return }
                let content = rows[lo..<hi].count {
                    $0.texture > noise || $0.lanes.contains { difference($0, base) > tolerance }
                }
                guard content >= max(3, (hi - lo) / 30) else { return }
            }
            selected.append(FilmDetectedGap(start: Double(start) / length, end: Double(end) / length,
                                            color: base, corroborated: true, inferred: true, quality: 0))
        }
        // Do not add a second, equally spaced cut inside a measured mixed pair.
        for (left, right) in zip(fit.anchors, fit.anchors.dropFirst()) where !measuredSplits.contains(left.slot) {
            let count = right.slot - left.slot
            let interval = (right.gap.center - left.gap.center) * length / Double(count)
            for step in 1..<count { consider(left.gap.center * length + Double(step) * interval, pitch: interval) }
        }
        // Extrapolate beyond the anchors only when both ends support the grid.
        let firstSlot = -fit.origin / fit.pitch, lastSlot = (length - fit.origin) / fit.pitch
        if abs(firstSlot.rounded() - firstSlot) <= 0.12, abs(lastSlot.rounded() - lastSlot) <= 0.12 {
            for slot in (Int(firstSlot.rounded()) + 1)..<Int(lastSlot.rounded()) where slot < first.slot || slot > last.slot {
                consider(fit.origin + Double(slot) * fit.pitch, pitch: fit.pitch)
            }
        }
        return selected.sorted { $0.center < $1.center }
    }

    /// Segment analysis contributes gaps only; tile ends must never become artificial cuts.
    static func assemble(gaps: [FilmDetectedGap], marginColor: SIMD3<Double>?, tolerance: Double = 6,
                         pixels: [UInt8], width: Int, height: Int, rails: FilmRailEvidence? = nil) -> FilmDetectionResult {
        let horizontal = width >= height
        let boundaries = [0.0] + gaps.map(\.center) + [1.0]
        let slots = zip(boundaries, boundaries.dropFirst()).map { start, end in
            horizontal ? FilmRect(x: start, y: 0, width: end - start, height: 1)
                : FilmRect(x: 0, y: start, width: 1, height: end - start)
        }
        let background = scannerBackground(pixels: pixels, width: width, height: height, horizontal: horizontal)
        let scannerBounds = background.map {
            scannerAperture(background: $0, pixels: pixels, width: width, height: height, horizontal: horizontal)
        }
        var candidates: [FilmFrameCandidate] = []
        for (index, slot) in slots.enumerated() where slot.valid {
            let neighbors = [index - 1, index].filter { gaps.indices.contains($0) }.map { gaps[$0] }
            let trusted = neighbors.filter { $0.corroborated && !$0.inferred && $0.quality > 0 }
            let base: Color
            if !trusted.isEmpty { base = median(trusted.map(\.color)) }
            else if let marginColor { base = marginColor }
            else if !neighbors.isEmpty { base = median(neighbors.map(\.color)) }
            else { continue }
            var candidate = fit(slot: slot, base: base, tolerance: tolerance,
                                pixels: pixels, width: width, height: height, gradient: rails?.gradient ?? .zero)
            if let background, let scannerBounds, difference(background, base) > 20 {
                let localBounds = fit(slot: slot, base: background, tolerance: 3,
                                      pixels: pixels, width: width, height: height)
                for edge in FilmCropEdge.allCases {
                    let atSourceEdge: Bool
                    switch edge {
                    case .left: atSourceEdge = slot.x == 0
                    case .right: atSourceEdge = abs(slot.x + slot.width - 1) < 0.000001
                    case .top: atSourceEdge = slot.y == 0
                    case .bottom: atSourceEdge = abs(slot.y + slot.height - 1) < 0.000001
                    }
                    guard atSourceEdge else { continue }
                    candidate.scannerEdges.insert(edge)
                    // Shared transverse evidence prevents a dark object touching one frame's
                    // edge from becoming that frame's aperture. Head/tail searches stay local.
                    let transverse = (edge == .left || edge == .right) != horizontal
                    let bounds = transverse ? scannerBounds : localBounds
                    candidate.scannerLimits[edge] = bounds.scannerLimits[edge]
                    guard bounds.edges[edge] != .insufficient else { continue }
                    let delta: Double
                    switch edge {
                    case .left: delta = bounds.crop.x - candidate.crop.x
                    case .right: delta = bounds.crop.x + bounds.crop.width - candidate.crop.x - candidate.crop.width
                    case .top: delta = bounds.crop.y - candidate.crop.y
                    case .bottom: delta = bounds.crop.y + bounds.crop.height - candidate.crop.y - candidate.crop.height
                    }
                    candidate.crop = candidate.crop.resizing(edge, by: delta)
                    candidate.edges[edge] = bounds.edges[edge]
                }
            }
            var lower = horizontal ? candidate.crop.x : candidate.crop.y
            var upper = horizontal ? candidate.crop.x + candidate.crop.width : candidate.crop.y + candidate.crop.height
            // The center of a tilted seam can cross real picture pixels near
            // the corners. Preserve its full transverse envelope on both sides.
            func overlap(_ gap: FilmDetectedGap) -> Double? {
                let longSide = Double(max(width, height))
                let sweep = abs(gap.slope) * Double(min(width, height)) / longSide
                if gap.inferred { return (gap.end - gap.start + sweep) / 2 }
                let protrusion = (sweep - (gap.end - gap.start)) / 2
                // A lane center is quantized to one preview pixel.
                return protrusion > 0 ? protrusion + 1 / longSide : nil
            }
            if index > 0, let padding = overlap(gaps[index - 1]) {
                let gap = gaps[index - 1]
                lower = max(0, gap.slope == 0 ? gap.start : gap.center - padding)
                candidate.edges[horizontal ? .left : .top] = .inferred
            }
            if index < gaps.count, let padding = overlap(gaps[index]) {
                let gap = gaps[index]
                upper = min(1, gap.slope == 0 ? gap.end : gap.center + padding)
                candidate.edges[horizontal ? .right : .bottom] = .inferred
            }
            // Retain the entire uncertain band on BOTH frames rather than erasing faint image
            // content. The transport slots remain non-overlapping for pitch and ordering.
            if horizontal { candidate.crop.x = lower; candidate.crop.width = upper - lower }
            else { candidate.crop.y = lower; candidate.crop.height = upper - lower }
            // A single frame needs a complete aperture, not just a scene stripe.
            if !gaps.isEmpty || candidate.edges.values.allSatisfy({ $0 != .insufficient }) {
                candidates.append(candidate)
            }
        }
        return FilmDetectionResult(gaps: gaps, splitFrames: gaps.isEmpty ? [] : slots,
                                   candidates: candidates, scannerBackground: background,
                                   marginColor: marginColor, tolerance: tolerance, rails: rails)
    }

    /// Look inward from a known base boundary, requiring independent rays to agree.
    /// The outermost supported transition preserves corners of slightly slanted frames.
    static func fit(slot: FilmRect, base: SIMD3<Double>, tolerance: Double,
                    pixels: [UInt8], width: Int, height: Int, minimumRays: Int = 8,
                    gradient: SIMD3<Double> = .zero) -> FilmFrameCandidate {
        let x0 = Int((slot.x * Double(width)).rounded()), y0 = Int((slot.y * Double(height)).rounded())
        let x1 = min(width, Int(((slot.x + slot.width) * Double(width)).rounded()))
        let y1 = min(height, Int(((slot.y + slot.height) * Double(height)).rounded()))
        var crop = slot
        var edges: [FilmCropEdge: FilmEdgeEvidence] = [:]
        for edge in FilmCropEdge.allCases {
            let vertical = edge == .left || edge == .right
            let lower = edge == .left || edge == .top
            let span = vertical ? x1 - x0 : y1 - y0
            let across = vertical ? y1 - y0 : x1 - x0
            let limit = max(0, Int(Double(span) * 0.24))
            var offsets: [Int] = []
            for ray in 0..<9 {
                let cross = Int(Double(across) * (0.2 + 0.6 * (Double(ray) + 0.5) / 9))
                var baseRun = 0, changedRun = 0
                for step in 0..<limit {
                    let along = lower ? step : span - 1 - step
                    let x = x0 + (vertical ? along : cross), y = y0 + (vertical ? cross : along)
                    let offset = (y * width + x) * 4
                    let color = Color(Double(pixels[offset]), Double(pixels[offset + 1]), Double(pixels[offset + 2]))
                    let fraction = width >= height ? Double(y) / Double(height) : Double(x) / Double(width)
                    if difference(color, base + gradient * (fraction - 0.5)) <= tolerance {
                        if changedRun > 0 { break }
                        baseRun += 1
                    } else {
                        changedRun += 1
                        if changedRun == 3 {
                            if baseRun >= 2 { offsets.append(baseRun) }
                            break
                        }
                    }
                }
            }
            guard offsets.count >= minimumRays, let inset = offsets.min(), inset > 0 else {
                edges[edge] = .insufficient
                continue
            }
            let spread = (offsets.max() ?? inset) - inset
            edges[edge] = spread > 1 ? .needsRefinement : .reliable
            // Central rays do not reach the corners. Expand a slanted coarse boundary until
            // source-precision line fitting can establish its complete outer envelope.
            let conservativeInset = max(0, inset - Int(ceil(Double(spread) / 3)))
            let normalized = Double(conservativeInset) / Double(vertical ? width : height)
            switch edge {
            case .left: crop.x += normalized; crop.width -= normalized
            case .right: crop.width -= normalized
            case .top: crop.y += normalized; crop.height -= normalized
            case .bottom: crop.height -= normalized
            }
        }
        return FilmFrameCandidate(slot: slot, crop: crop.valid ? crop : slot, base: base, edges: edges)
    }

    /// A scanner surround is paired, stable and connected to the SOURCE perimeter.
    /// Interior dark objects never seed this model; dark film base keeps its existing path.
    private static func scannerBackground(pixels: [UInt8], width: Int, height: Int,
                                          horizontal: Bool) -> Color? {
        let length = horizontal ? width : height, cross = horizontal ? height : width
        guard cross >= 16, length >= 32 else { return nil }
        func pixel(_ along: Int, _ across: Int) -> Color {
            let index = (horizontal ? across * width + along : along * width + across) * 4
            return Color(Double(pixels[index]), Double(pixels[index + 1]), Double(pixels[index + 2]))
        }
        let positions = (0..<24).map { min(length - 1, (2 * $0 + 1) * length / 48) }
        let band = max(1, min(3, cross / 100))
        let first = positions.flatMap { position in (0..<band).map { pixel(position, $0) } }
        let last = positions.flatMap { position in (0..<band).map { pixel(position, cross - 1 - $0) } }
        let color = median(first + last)
        guard max(color.x, color.y, color.z) <= 16,
              first.filter({ difference($0, color) <= 3 }).count * 10 >= first.count * 9,
              last.filter({ difference($0, color) <= 3 }).count * 10 >= last.count * 9,
              positions.filter({ difference(pixel($0, cross / 2), color) > 20 }).count >= 6 else { return nil }
        return color
    }

    /// Sparse global rays establish the common aperture without converting the full preview
    /// to floats. Use the same step detector as source refinement so low-level scanner halos
    /// do not enlarge the shared bound and block a valid per-frame refinement.
    private static func scannerAperture(background: Color, pixels: [UInt8], width: Int, height: Int,
                                        horizontal: Bool) -> FilmFrameCandidate {
        var bounds = fit(slot: FilmRect(), base: background, tolerance: 3,
                         pixels: pixels, width: width, height: height, minimumRays: 6)
        let length = horizontal ? width : height, cross = horizontal ? height : width
        let band = max(1, Int(Double(cross) * 0.24)), samples = min(length, 129)
        let base = FilmBaseSample(position: 0, color: FilmBaseSample.linear(background), noise: SIMD3(repeating: 0.0001))
        let edges: [FilmCropEdge] = horizontal ? [.top, .bottom] : [.left, .right]
        for edge in edges {
            let vertical = edge == .left || edge == .right
            let lower = edge == .left || edge == .top
            let start = lower ? 0 : cross - band
            let regionWidth = vertical ? band : samples, regionHeight = vertical ? samples : band
            var colors: [Color] = []
            colors.reserveCapacity(regionWidth * regionHeight)
            for y in 0..<regionHeight {
                for x in 0..<regionWidth {
                    let along = min(length - 1, Int((Double(vertical ? y : x) + 0.5) * Double(length) / Double(samples)))
                    let across = start + (vertical ? x : y)
                    let offset = (horizontal ? across * width + along : along * width + across) * 4
                    let encoded = Color(Double(pixels[offset]), Double(pixels[offset + 1]), Double(pixels[offset + 2]))
                    colors.append(FilmBaseSample.linear(encoded))
                }
            }
            let rect = vertical ? FilmRect(x: Double(start) / Double(width), width: Double(band) / Double(width))
                : FilmRect(y: Double(start) / Double(height), height: Double(band) / Double(height))
            let region = FilmPixelRegion(rect: rect, width: regionWidth, height: regionHeight, colors: colors)
            guard let found = FilmEdgeRefinement.boundary(in: region, edge: edge, base: base, scannerBackground: true) else { continue }
            let delta: Double
            switch edge {
            case .left: delta = found.position - bounds.crop.x
            case .right: delta = found.position - bounds.crop.x - bounds.crop.width
            case .top: delta = found.position - bounds.crop.y
            case .bottom: delta = found.position - bounds.crop.y - bounds.crop.height
            }
            bounds.crop = bounds.crop.resizing(edge, by: delta)
            bounds.edges[edge] = found.evidence
            bounds.scannerLimits[edge] = found.inwardLimit
        }
        return bounds
    }

    private static func twoSidedContrast(of color: Color, before: Color, after: Color,
                                         minimum: Double) -> Double? {
        let contrast = min(difference(color, before), difference(color, after))
        guard contrast >= minimum else { return nil }
        // Different scene hues are allowed, but not a reversal in one channel.
        let left = color - before, right = color - after
        for channel in 0..<3 where min(left[channel], right[channel]) < -minimum
            && max(left[channel], right[channel]) > minimum { return nil }
        return contrast
    }

    /// Link independently measured plateaus across lanes. Searching neighboring
    /// lanes at the same axial pixel would erase seams thinner than their tilt.
    private static func slantedGaps(_ rows: [Row], cross: Int, minimumFrame: Int, maximumWidth: Int,
                                    flank: Int, noise: Double, margin: Color?) -> [Gap] {
        struct Band {
            let center: Double
            let width: Int
            let color: Color
            let strength: Double
        }
        let spacing = Double(cross) * 0.6 / 7
        let widthLimit = min(maximumWidth, max(5, Int(ceil(spacing))))
        var lanes = Array(repeating: [Band](), count: 7)
        for lane in lanes.indices {
            var index = 0
            while index < rows.count {
                guard rows[index].laneTextures[lane] <= noise else { index += 1; continue }
                let start = index, reference = rows[start].lanes[lane]
                index += 1
                while index < rows.count, rows[index].laneTextures[lane] <= noise,
                      difference(rows[index].lanes[lane], reference) <= noise { index += 1 }
                let width = index - start
                guard width >= 2, width <= widthLimit, start >= minimumFrame,
                      index <= rows.count - minimumFrame else { continue }
                let before = median(rows[(start - flank)..<start].map { $0.lanes[lane] })
                let after = median(rows[index..<(index + flank)].map { $0.lanes[lane] })
                let color = median(rows[start..<index].map { $0.lanes[lane] })
                guard let strength = twoSidedContrast(of: color, before: before, after: after,
                                                      minimum: max(6, 2 * noise)) else { continue }
                lanes[lane].append(Band(center: Double(start + index) / 2, width: width, color: color, strength: strength))
            }
        }
        let tolerance = noise * 1.75
        var found: [Gap] = []
        // One lane may be obstructed. A six-lane line always spans lanes
        // 0...5, 1...6 or 0...6. Fit only small rotations in scan coordinates.
        for (left, right) in [(0, 6), (0, 5), (1, 6)] {
            for a in lanes[left] {
                for b in lanes[right] {
                    let step = (b.center - a.center) / Double(right - left)
                    guard abs(step) >= 0.4, abs(step) <= spacing * 0.1 + 0.25,
                          difference(a.color, b.color) <= tolerance else { continue }
                    let center = a.center + Double(3 - left) * step
                    guard !found.contains(where: { abs(Double($0.center) - center) <= 2 }) else { continue }
                    var support: [Band] = []
                    for lane in left...right {
                        let predicted = center + Double(lane - 3) * step
                        if let hit = lanes[lane].first(where: {
                            abs($0.center - predicted) <= 1.25 && abs($0.width - a.width) <= 2
                                && difference($0.color, a.color) <= tolerance
                        }) { support.append(hit) }
                    }
                    guard support.count >= 6 else { continue }
                    let color = median(support.map(\.color))
                    let width = Int(percentile(support.map { Double($0.width) }, 0.5))
                    let start = Int((center - Double(width) / 2).rounded())
                    let strength = percentile(support.map(\.strength), 0.5)
                    let quality = Double(support.count) / 7 * (0.5 + 0.5 * min(1, strength / 24))
                        * (1 - 0.5 * Double(width) / Double(maximumWidth))
                    let edge = margin.map { max(0, 1 - difference($0, color) / tolerance) } ?? 0
                    found.append(Gap(start: start, end: start + width, color: color, quality: quality,
                                     edgeSupport: edge, strong: true, slope: step / spacing))
                }
            }
        }
        return found
    }

    private static func difference(_ lhs: Color, _ rhs: Color) -> Double {
        simd_distance(lhs, rhs) / sqrt(3)
    }

    private static func median(_ colors: [Color]) -> Color {
        Color(percentile(colors.map(\.x), 0.5), percentile(colors.map(\.y), 0.5), percentile(colors.map(\.z), 0.5))
    }

    private static func percentile(_ values: [Double], _ fraction: Double) -> Double {
        let sorted = values.sorted()
        return sorted[min(sorted.count - 1, Int(Double(sorted.count - 1) * fraction))]
    }
}
#endif
