#if os(macOS)
import Foundation

/// A fit to measured gap centers, in analysis pixels. Predicted gaps never
/// count as independent observations, including after overlapping tile merges.
nonisolated struct FilmGapSequence {
    static let slotTolerance = 0.08
    struct Anchor {
        let slot: Int
        let gap: FilmDetectedGap
        let index: Int
    }
    let pitch: Double
    let origin: Double
    let anchors: [Anchor]

    static func fit(_ gaps: [FilmDetectedGap], length: Double, cross: Double,
                    preferredPitches: [Double]) -> Self? {
        let measured = gaps.filter { $0.quality > 0 }
        // Above twice the document limit the signal is too dense to be
        // useful as a frame grid. Fall back to independently strong gaps.
        guard (3...(FilmProject.maximumFrames * 2)).contains(measured.count) else { return nil }
        var best: Self?
        var bestScore = -Double.infinity

        // Bound the number of hypotheses even on a preview filled with
        // repeating stripes. Looking one gap ahead can skip a false positive
        // or span two adjacent slots.
        let step = max(1, (measured.count - 1) / 24)
        for index in stride(from: 0, to: measured.count - 1, by: step) {
            let origin = measured[index].center * length
            var pitches = preferredPitches
            for next in (index + 1)..<min(index + 3, measured.count) {
                let delta = measured[next].center * length - origin
                pitches.append(delta)
                pitches.append(delta / 2)
            }
            for trial in pitches where (0.55...1.8).contains(trial / cross) {
                let first = matches(measured, length: length, pitch: trial, origin: origin).anchors
                guard first.count >= 3 else { continue }
                // Refit the phase as well as the period. A floating intercept
                // avoids a one-period jump just before phase zero.
                let meanSlot = first.reduce(0.0) { $0 + Double($1.slot) } / Double(first.count)
                let mean = first.reduce(0.0) { $0 + $1.gap.center * length } / Double(first.count)
                var variance = 0.0, covariance = 0.0
                for anchor in first {
                    let offset = Double(anchor.slot) - meanSlot
                    variance += offset * offset
                    covariance += offset * (anchor.gap.center * length - mean)
                }
                let pitch = covariance / variance
                guard (0.55...1.8).contains(pitch / cross) else { continue }
                let phase = mean - meanSlot * pitch
                let path = matches(measured, length: length, pitch: pitch, origin: phase)
                let anchors = path.anchors
                guard anchors.count >= 3, anchors.count * 4 >= measured.count * 3 else { continue }
                let steps = zip(anchors, anchors.dropFirst()).map { $1.slot - $0.slot }
                // A few arbitrary distances can always fit a subharmonic.
                // Require two directly observed periods and penalize missing
                // slots. Format and perforation hints only break close ties.
                let direct = steps.count { $0 == 1 }
                guard direct >= 2, steps.allSatisfy({ $0 <= 3 }) else { continue }
                let missing = steps.reduce(0) { $0 + $1 - 1 }
                guard missing <= direct else { continue }
                // A lone stripe centered in a full frame supplies two adjacent
                // half-steps. If the remaining bands still support the full
                // grid, require independent evidence for the shorter pitch.
                if direct == 2, missing > 0, pitch * 2 <= 1.8 * cross,
                   (anchors.count - 1) * 4 >= measured.count * 3,
                   steps.allSatisfy({ $0 <= 2 }),
                   zip(steps, steps.dropFirst()).contains(where: { $0 == 1 && $1 == 1 }) {
                    // A half-frame roll with a missing gap can still have two
                    // complete end frames. Mixed formats are checked separately.
                    let head = anchors[0].gap.center * length
                    let tail = (1 - anchors[anchors.count - 1].gap.center) * length
                    guard abs(head - pitch) <= 0.12 * pitch, abs(tail - pitch) <= 0.12 * pitch else { continue }
                }
                let preferred = preferredPitches.contains { abs($0 - pitch) <= 0.08 * pitch }
                let score = path.score + (preferred ? 0.15 : 0)
                if score > bestScore {
                    bestScore = score
                    best = Self(pitch: pitch, origin: phase, anchors: anchors)
                }
            }
        }
        return best
    }

    private struct Path {
        var score = 0.0
        var anchors: [Anchor] = []
    }

    /// Nodes are measured candidates near a slot. Keep competing nodes in
    /// the same slot until both neighbors have contributed to the decision.
    /// Only the previous three slots can supply a predecessor, so long blank
    /// stretches never get bridged merely because the phase lines up again.
    private static func matches(_ gaps: [FilmDetectedGap], length: Double,
                                pitch: Double, origin: Double) -> Path {
        var nodes: [Anchor] = []
        var totals: [Double] = []
        var previous: [Int?] = []
        var end: Int?
        var best = 0.0
        let skipCost = 0.12
        for (index, gap) in gaps.enumerated() {
            let offset = gap.center * length - origin
            let slot = Int((offset / pitch).rounded())
            let error = abs(offset - Double(slot) * pitch) / pitch
            guard error <= slotTolerance else { continue }
            let reward = 0.5 + gap.quality + (gap.corroborated ? 0.2 : 0) - 2 * error
            var total = reward - Double(index) * skipCost
            var parent: Int?
            for j in nodes.indices.reversed() {
                let candidate = nodes[j]
                let distance = slot - candidate.slot
                if distance > 3 { break }
                guard distance > 0 else { continue }
                let delta = (gap.center - candidate.gap.center) * length / pitch
                let spacingError = abs(delta - Double(distance))
                let skipped = index - candidate.index - 1
                let penalty = 0.4 * Double(distance - 1) + 3 * spacingError + Double(skipped) * skipCost
                let score = totals[j] + reward - penalty
                if score > total { total = score; parent = j }
            }
            let score = total - Double(gaps.count - index - 1) * skipCost
            if score > best { best = score; end = nodes.count }
            nodes.append(Anchor(slot: slot, gap: gap, index: index))
            totals.append(total)
            previous.append(parent)
        }
        var result = Path(score: best)
        while let index = end {
            result.anchors.append(nodes[index])
            end = previous[index]
        }
        result.anchors.reverse()
        return result
    }
}
#endif
