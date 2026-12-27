#if os(macOS)
import Foundation
import CoreGraphics
import simd

/// Linear-light samples remain separate from the 8-bit display/gap-classification path.
nonisolated struct FilmBaseSample: Equatable, Sendable {
    var position: Double
    var color: SIMD3<Double>
    var noise: SIMD3<Double>
    var crossPosition = 0.5
    var isManual = false

    static func estimate(_ colors: [SIMD3<Double>], position: Double,
                         crossPosition: Double = 0.5, isManual: Bool = false) -> FilmBaseSample? {
        let usable = colors.filter { color in
            (0..<3).allSatisfy { color[$0].isFinite && color[$0] > 0.00001 && color[$0] < 0.995 }
        }
        guard usable.count >= 16, usable.count * 10 >= colors.count * 9 else { return nil }
        var center = SIMD3<Double>(), noise = SIMD3<Double>()
        for channel in 0..<3 {
            let stats = FilmBaseStatistics(sorted: usable.map { $0[channel] }.sorted())
            center[channel] = stats.median
            noise[channel] = stats.noise
            // Text, perforations and scene detail are not stable base samples.
            guard stats.spread <= max(0.004, center[channel] * 0.15) else { return nil }
        }
        return FilmBaseSample(position: position, color: center, noise: noise,
                              crossPosition: crossPosition, isManual: isManual)
    }

    static func linear(_ encoded: SIMD3<Double>) -> SIMD3<Double> {
        SIMD3<Double>((0..<3).map {
            let value = encoded[$0] / 255
            return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        })
    }

    var encoded: SIMD3<Double> {
        SIMD3<Double>((0..<3).map {
            let value = color[$0]
            return 255 * (value <= 0.0031308 ? value * 12.92 : 1.055 * pow(value, 1 / 2.4) - 0.055)
        })
    }
}

nonisolated struct FilmBaseModel: Sendable {
    private let bands: [[FilmBaseSample]]
    private let manual: FilmBaseSample?

    init(samples: [FilmBaseSample]) {
        manual = samples.last(where: \.isManual)
        // Samples from one gap share the same transport coordinate. Interpolate
        // within each band first so a shaded margin cannot darken the entire strip.
        bands = Dictionary(grouping: samples.filter { !$0.isManual }, by: \.position)
            .values.map { $0.sorted { $0.crossPosition < $1.crossPosition } }
            .sorted { $0[0].position < $1[0].position }
    }

    /// A side-rail model contains measurements at a single transverse coordinate.
    /// Unlike the general base estimate, it cannot use a fallback or extrapolate.
    func railSample(at position: Double) -> FilmBaseSample? {
        guard let first = bands.first?.first, let last = bands.last?.first,
              position >= first.position, position <= last.position else { return nil }
        return sample(at: position, crossPosition: first.crossPosition, fallback: .zero)
    }

    func sample(at position: Double, crossPosition: Double = 0.5, fallback: SIMD3<Double>) -> FilmBaseSample {
        guard !bands.isEmpty else {
            return manual ?? FilmBaseSample(position: position, color: FilmBaseSample.linear(fallback),
                                            noise: SIMD3(repeating: 0.001), crossPosition: crossPosition)
        }
        func mix(_ a: FilmBaseSample, _ b: FilmBaseSample, fraction: Double) -> FilmBaseSample {
            FilmBaseSample(position: position, color: a.color + (b.color - a.color) * fraction,
                           noise: a.noise + (b.noise - a.noise) * fraction, crossPosition: crossPosition)
        }
        func across(_ band: [FilmBaseSample]) -> FilmBaseSample {
            guard let i = band.firstIndex(where: { $0.crossPosition >= crossPosition }) else { return band[band.count - 1] }
            guard i > 0 else { return band[0] }
            let a = band[i - 1], b = band[i]
            return mix(a, b, fraction: (crossPosition - a.crossPosition) / (b.crossPosition - a.crossPosition))
        }
        // Clamp beyond the measured area. Extrapolating a light falloff into the
        // leader/trailer can make an actual image look like transparent film.
        var low = 0, high = bands.count
        while low < high {
            let mid = (low + high) / 2
            if bands[mid][0].position < position { low = mid + 1 } else { high = mid }
        }
        let a = bands[max(0, low - 1)], b = bands[min(low, bands.count - 1)]
        let span = b[0].position - a[0].position
        let estimate = mix(across(a), across(b), fraction: span > 0 ? (position - a[0].position) / span : 0)
        guard let manual else { return estimate }
        // A click is authoritative locally. Fade its influence across the strip
        // to retain independently observed illumination changes farther away.
        let along = (position - manual.position) / 0.15
        let cross = (crossPosition - manual.crossPosition) / 0.3
        return mix(estimate, manual, fraction: exp(-0.5 * (along * along + cross * cross)))
    }
}

nonisolated struct FilmDetectionOptions: Equatable, Sendable {
    var base: FilmBaseSample?
    var calibration: FilmRect?
    var calibrationAngle = 0.0
    var format: FilmFormat?
    var calibrationSlot: FilmRect?
}

nonisolated struct FilmDetectionProgress: Sendable {
    nonisolated enum Phase: Sendable { case segments, base, edges }
    var phase: Phase
    var completed: Int
    var total: Int
}

nonisolated struct FilmPixelRegion: Sendable {
    var rect: FilmRect
    var width: Int
    var height: Int
    var colors: [SIMD3<Double>]
    // The narrow ROI is downsampled independently on each axis for readback.
    var sourceSize: CGSize? = nil
}

nonisolated enum FilmEdgeRefinement {
    struct Boundary: Sendable {
        var position: Double
        var evidence: FilmEdgeEvidence
        var quality: Double
        var inwardLimit: Double? = nil
        var slope: Double? = nil
    }

    /// A strong change in one channel is sufficient. For a faint negative,
    /// also accept a small, coherent relative-density change in all channels.
    /// This is a local contrast cue in linear light, not calibrated film density.
    private static func contrast(_ value: SIMD3<Double>, base: SIMD3<Double>, noise: SIMD3<Double>) -> Double {
        let delta = value - base
        var peak = 0.0
        for channel in 0..<3 {
            let threshold = max(0.002, noise[channel] * 4, base[channel] * 0.018)
            peak = max(peak, abs(delta[channel]) / threshold)
        }
        guard peak <= 1, (delta.min() > 0 || delta.max() < 0),
              value.min() > 0, base.min() > 0 else { return peak }
        var shared = Double.infinity
        for channel in 0..<3 {
            let floor = max(0.001, 4 * noise[channel])
            guard abs(delta[channel]) > floor else { return peak }
            let density = abs(log(value[channel] / base[channel]))
            shared = min(shared, density / 0.012)
        }
        return max(peak, shared)
    }

    /// Fit the frame aperture, not scene contours: every ray must start in matching film base.
    /// A fitted line is extrapolated to both corners; its outer envelope preserves tilted images.
    static func boundary(in region: FilmPixelRegion, edge: FilmCropEdge, base: FilmBaseSample,
                         scannerBackground: Bool = false, expected: Double? = nil,
                         expectedSlope: Double? = nil, maximumBaseOffset: Int? = nil,
                         requireRailMatch: Bool = false) -> Boundary? {
        let vertical = edge == .left || edge == .right
        let lower = edge == .left || edge == .top
        let alongCount = vertical ? region.width : region.height
        let crossCount = vertical ? region.height : region.width
        guard alongCount >= 6, crossCount >= 5 else { return nil }
        func color(_ along: Int, _ cross: Int) -> SIMD3<Double> {
            region.colors[vertical ? cross * region.width + along : along * region.width + cross]
        }
        // Stratify over distinct pixels. Tiny regions must not gain apparent
        // support by casting several rays down exactly the same row.
        let margin = Int(Double(crossCount) * 0.08)
        let usable = crossCount - 2 * margin
        let rayCount = min(25, usable, max(9, usable / 4))
        var points: [SIMD3<Double>] = []  // Transverse fraction, boundary in ROI pixels, contrast.
        for ray in 0..<rayCount {
            let cross = margin + (2 * ray + 1) * usable / (2 * rayCount)
            let fraction = (Double(cross) + 0.5) / Double(crossCount)
            var outside: [SIMD3<Double>] = []
            var baseStart: Int?
            // Limited holder skipping must still find a sustained, color-compatible base plateau.
            for step in 0..<min(alongCount / 3, 64) {
                // After fitting the scanner surround, only an adjacent plateau
                // can be film base. Permit the full run to finish past this limit.
                if let maximumBaseOffset, baseStart == nil, step > maximumBaseOffset { break }
                let value = color(lower ? step : alongCount - 1 - step, cross)
                let compatible = (0..<3).allSatisfy {
                    abs(value[$0] - base.color[$0]) <= max(0.008, base.color[$0] * 0.18, base.noise[$0] * 6)
                }
                if compatible {
                    if baseStart == nil { baseStart = step }
                    outside.append(value)
                    if outside.count == 4 { break }
                } else if !scannerBackground, baseStart == 0, outside.count >= 2 {
                    // A narrow measured gap may have only two base pixels on
                    // this side. Do not skip past it to a plateau in the scene.
                    break
                } else { outside.removeAll(); baseStart = nil }
            }
            guard let start = baseStart,
                  outside.count == 4 || (!scannerBackground && start == 0 && outside.count >= 2) else { continue }
            // A second cut inside a scanner aperture needs a sustained match to
            // independently sampled film. Never let a faint subject redefine that base.
            if requireRailMatch {
                guard outside.count == 4, outside.allSatisfy({
                    contrast($0, base: base.color, noise: base.noise) <= 1
                }) else { continue }
            }
            var local = SIMD3<Double>()
            for channel in 0..<3 { local[channel] = outside.map { $0[channel] }.sorted()[outside.count / 2] }
            if scannerBackground {
                // Scanner masks often have a faint halo before the actual aperture. Fit the
                // sustained black-to-image step, not the first few nonzero noise values.
                let line = (0..<alongCount).map { color(lower ? $0 : alongCount - 1 - $0, cross) }
                var sums = [SIMD3<Double>(repeating: 0)]
                sums.reserveCapacity(alongCount + 1)
                for value in line { sums.append(sums.last! + value) }
                let window = max(2, min(16, alongCount / 32))
                guard start + 4 + window < alongCount - window else { continue }
                var bestStep = 0, bestChannel = 0, strength = 0.0, plateau = 0.0
                for step in (start + 4 + window)..<(alongCount - window) {
                    let before = (sums[step] - sums[step - window]) / Double(window)
                    let after = (sums[step + window] - sums[step]) / Double(window)
                    for channel in 0..<3 where after[channel] - before[channel] > strength {
                        strength = after[channel] - before[channel]
                        bestStep = step; bestChannel = channel; plateau = after[channel]
                    }
                }
                guard strength >= 0.01 else { continue }
                let threshold = local[bestChannel] + (plateau - local[bestChannel]) * 0.1
                let beginning = max(start + 4, bestStep - window * 2)
                var changed = 0
                // Even a two-pixel averaging window needs three post-edge samples to
                // confirm a sharp transition; otherwise clean masks fall back to coarse bounds.
                for step in beginning..<min(alongCount, bestStep + window + 2) {
                    changed = line[step][bestChannel] > threshold ? changed + 1 : 0
                    if changed == 3 {
                        let offset = step - 2
                        points.append(SIMD3(fraction, lower ? Double(offset) : Double(alongCount - offset), strength / 0.01))
                        break
                    }
                }
                continue
            }
            var changed = 0
            var strength = Double.infinity
            for step in (start + outside.count)..<alongCount {
                let value = color(lower ? step : alongCount - 1 - step, cross)
                let score = contrast(value, base: local, noise: base.noise)
                if score > 1 {
                    strength = min(strength, score)
                    changed += 1
                    if changed == 3 {
                        let offset = step - 2
                        let position = lower ? Double(offset) : Double(alongCount - offset)
                        points.append(SIMD3(fraction, position, strength))
                        break
                    }
                } else { changed = 0; strength = .infinity }
            }
        }
        let origin = vertical ? region.rect.x : region.rect.y
        let extent = vertical ? region.rect.width : region.rect.height
        let size = region.sourceSize ?? CGSize(width: region.width, height: region.height)
        let nativeAlong = Double(vertical ? size.width : size.height)
        let nativeCross = Double(vertical ? size.height : size.width)
        let centerHint = expected.map { ($0 - origin) / extent * Double(alongCount) }
        let slopeScale = nativeCross * Double(alongCount) / nativeAlong
        return fit(points, rayCount: rayCount, length: Double(alongCount), origin: origin, extent: extent,
                   lower: lower, scanner: scannerBackground, centerHint: centerHint,
                   slopeHint: expectedSlope.map { $0 * slopeScale }, slopeScale: slopeScale)
    }

    private static func fit(_ points: [SIMD3<Double>], rayCount: Int, length: Double,
                            origin: Double, extent: Double, lower: Bool, scanner: Bool,
                            centerHint: Double?, slopeHint: Double?, slopeScale: Double) -> Boundary? {
        let minimum = max(5, (3 * rayCount + 3) / 4)
        guard points.count >= minimum else { return nil }
        // Theil–Sen initialization bounds the effect of a few deep scene
        // contours before least-squares refinement. At most 25 rays / 300 pairs.
        var slopes: [Double] = []
        for i in points.indices {
            for j in 0..<i {
                slopes.append((points[i].y - points[j].y) / (points[i].x - points[j].x))
            }
        }
        let seed = slopes.sorted()[slopes.count / 2]
        let offset = points.map { $0.y - seed * $0.x }.sorted()[points.count / 2]
        let residuals = points.map { abs($0.y - offset - seed * $0.x) }.sorted()
        let tolerance = max(1.5, residuals[residuals.count / 2] * 3)
        let supported = points.filter { abs($0.y - offset - seed * $0.x) <= tolerance }
        guard supported.count >= minimum, let first = supported.first, let last = supported.last,
              last.x - first.x >= 0.55 else { return nil }
        // Hints can favor compatible measurements, but never create one or
        // select an inner scene edge over an independently supported boundary.
        let center = centerHint ?? (offset + 0.5 * seed)
        let direction = slopeHint ?? seed
        let uncertainty = max(2, length * 0.04)
        var weight = 0.0, x = 0.0, y = 0.0, xx = 0.0, xy = 0.0, strength = 0.0
        for point in supported {
            let distance = abs(point.y - center - direction * (point.x - 0.5))
            let w = (centerHint == nil && slopeHint == nil) ? 1 : 0.75 + 0.25 / (1 + distance / uncertainty)
            weight += w
            x += w * point.x
            y += w * point.y
            xx += w * point.x * point.x
            xy += w * point.x * point.y
            // At the detection floor (1×) there is no extra contrast evidence.
            strength += min(1, (point.z - 1) / 2)
        }
        let slope = (weight * xy - x * y) / (weight * xx - x * x)
        let intercept = (y - slope * x) / weight
        let error = supported.map { abs($0.y - intercept - slope * $0.x) }.max()! + 1
        // Large residuals indicate scene contours or a curved/ambiguous border; do not trim them.
        let errorLimit = max(3, uncertainty)
        guard error <= errorLimit else { return nil }
        let end = intercept + slope
        let fittedBound = lower ? min(intercept, end) - error : max(intercept, end) + error
        let bound: Double
        if scanner {
            // On a scanner surround, an early transition may be real protruding image
            // content. Keep it even if the straight-line fit treats it as an outlier.
            bound = lower ? min(fittedBound, points.map(\.y).min()! - 1)
                : max(fittedBound, points.map(\.y).max()! + 1)
        } else { bound = fittedBound }
        guard bound > 0, bound < length else { return nil }
        let inner = lower ? max(intercept, end) + error : min(intercept, end) - error
        // A support score, not a probability. The hard guards above are shared
        // by automatic and calibrated fits. Only a close fit can be reliable.
        let support = Double(supported.count) / Double(rayCount)
        let coverage = min(1, (last.x - first.x) / 0.75)
        let precision = 1 - (error - 1) / (errorLimit - 1)
        let contrast = strength / Double(supported.count)
        let displacement = centerHint.map { abs($0 - (intercept + 0.5 * slope)) } ?? 0
        let tilt = slopeHint.map { abs($0 - slope) * 0.5 } ?? 0
        let disagreement = min(1, (displacement + tilt) / (2 * uncertainty))
        let quality = max(0, min(1, 0.3 * support + 0.15 * coverage + 0.3 * precision + 0.25 * contrast - 0.15 * disagreement))
        return Boundary(position: origin + extent * bound / length, evidence: quality >= 0.8 ? .reliable : .needsRefinement,
                        quality: quality, inwardLimit: scanner ? origin + extent * inner / length : nil,
                        slope: slope / slopeScale)
    }
}
#endif
