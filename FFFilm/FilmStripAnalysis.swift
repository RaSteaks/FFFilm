#if os(macOS)
import Foundation
import simd

/// One observation in oriented whole-strip coordinates. Resolution and tile
/// context travel with it until duplicates from overlapping tiles are reconciled.
nonisolated struct FilmGapObservation {
    let gap: FilmDetectedGap
    let pixel: Double
    var context = 1.0

    private var weight: Double {
        let support = gap.corroborated ? 1.0 : 0.65
        return max(0.01, gap.quality) * support * context / pixel
    }

    static func merge(_ observations: [Self]) -> [FilmDetectedGap] {
        let ordered = observations.sorted { $0.gap.center < $1.gap.center }
        var gaps: [FilmDetectedGap] = []
        var index = 0
        while index < ordered.count {
            let first = ordered[index]
            var end = index + 1
            // Compare with the first interval, not the previous one. A chain of
            // weak, broad observations must not join two distinct boundaries.
            while end < ordered.count {
                let next = ordered[end]
                let uncertainty = first.pixel + next.pixel
                guard next.gap.start <= first.gap.end ||
                        next.gap.center - first.gap.center <= uncertainty else { break }
                end += 1
            }
            let group = ordered[index..<end]
            let measured = group.filter { !$0.gap.inferred }
            if let best = measured.max(by: { $0.weight < $1.weight }) {
                var result = best.gap
                // Pool comparable measurements only. A blurred overview is useful
                // corroboration but cannot enlarge or displace a narrow source gap.
                let close = measured.filter {
                    $0.pixel <= 2 * best.pixel && abs($0.gap.center - best.gap.center) <= best.pixel
                }
                let weight = close.reduce(0) { $0 + $1.weight }
                result.start = close.reduce(0) { $0 + $1.gap.start * $1.weight } / weight
                result.end = close.reduce(0) { $0 + $1.gap.end * $1.weight } / weight
                result.corroborated = measured.contains { $0.gap.corroborated }
                gaps.append(result)
            } else if let weak = group.max(by: { $0.weight < $1.weight }) {
                gaps.append(weak.gap)
            }
            index = end
        }
        return gaps
    }
}

extension FilmFrameCandidate {
    nonisolated func adjacentGaps(in gaps: [FilmDetectedGap], horizontal: Bool) -> [FilmCropEdge: FilmDetectedGap] {
        let origin = horizontal ? slot.x : slot.y
        let end = origin + (horizontal ? slot.width : slot.height)
        var adjacent: [FilmCropEdge: FilmDetectedGap] = [:]
        // Invalid slots can be skipped during assembly, so the frame index alone
        // cannot identify the corresponding gaps.
        for gap in gaps {
            if abs(gap.center - origin) < 1e-8 { adjacent[horizontal ? .left : .top] = gap }
            if abs(gap.center - end) < 1e-8 { adjacent[horizontal ? .right : .bottom] = gap }
        }
        return adjacent
    }

    nonisolated func confidenceForEdges(_ scores: [FilmCropEdge: Double], slopes: [FilmCropEdge: Double],
                                        adjacent: [FilmCropEdge: FilmDetectedGap], baseSupport: Double,
                                        horizontal: Bool, options: FilmDetectionOptions) -> FilmDetectionConfidence {
        let separation = adjacent.values.map { gap -> Double in
            if gap.inferred { return min(0.4, gap.quality) }
            return gap.corroborated ? gap.quality : min(0.45, gap.quality)
        }.min() ?? 1
        var geometry = 1.0
        for (first, last) in [(FilmCropEdge.left, FilmCropEdge.right), (.top, .bottom)] {
            // Opposite sides should have similar slopes. Diverging edges are
            // a reason to inspect the result, never a reason to trim it more.
            if let a = slopes[first], let b = slopes[last] {
                geometry = min(geometry, max(0, 1 - abs(a - b) / 0.08))
            }
        }
        for edge in FilmCropEdge.allCases {
            guard let expected = expectedEdge(edge, horizontal: horizontal, options: options) else { continue }
            let observed = crop.position(of: edge)
            let size = edge == .left || edge == .right ? slot.width : slot.height
            geometry = min(geometry, max(0, 1 - abs(observed - expected) / (size * 0.16)))
        }
        return FilmDetectionConfidence(base: baseSupport, separation: separation, geometry: geometry, edges: scores)
    }

    /// The calibrated crop belongs to its own slot. Transfer relative insets
    /// instead of assuming the strip is centered or all exposures are equal.
    nonisolated func expectedEdge(_ edge: FilmCropEdge, horizontal: Bool, options: FilmDetectionOptions) -> Double? {
        guard let hint = options.calibration else { return nil }
        let vertical = edge == .left || edge == .right
        let lower = edge == .left || edge == .top
        let size = vertical ? hint.width : hint.height
        let position = hint.position(of: edge)
        if vertical != horizontal { return position }
        let start = vertical ? slot.x : slot.y
        let span = vertical ? slot.width : slot.height
        if let reference = options.calibrationSlot, reference.valid {
            let relative = (position - (vertical ? reference.x : reference.y)) /
                (vertical ? reference.width : reference.height)
            return start + span * min(1, max(0, relative))
        }
        return start + (span + (lower ? -size : size)) / 2
    }
}
#endif
