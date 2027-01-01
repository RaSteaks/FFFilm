#if os(iOS)
import CoreImage
import simd

/// An inverse of the *remaining* finder response after Core Image has
/// decoded the tagged video transfer. It never runs on a RAW image.
nonisolated struct CameraPreviewResponse: Equatable, Sendable {
    static let identity = Self()
    private static let y = SIMD3<Float>(CameraColor.rec2020ToXYZ.transpose[1])
    // Bounds in stops relative to 18%, followed by the change of log slope.
    private var curve = SIMD3<Float>.zero
    // Two chroma residuals. The third row is determined by conserving Y.
    private var colour = SIMD4<Float>.zero

    /// Limit the product of the endpoint and slope. Blending two valid
    /// parameter triples can otherwise exceed the 1.5-stop limit. Both
    /// the CPU meter and the Metal kernel consume these same endpoints.
    private static func boundedCurve(_ value: SIMD3<Float>) -> SIMD3<Float> {
        guard value.z != 0 else { return .zero }
        let limit = 1.5 / abs(value.z)
        return SIMD3(max(-limit, min(0, value.x)), min(limit, max(0, value.y)), value.z)
    }

    func offset(_ stops: Float) -> Float {
        min(curve.y, max(curve.x, stops)) * curve.z
    }

    func luminance(_ value: Float) -> Float {
        guard curve.z != 0, value > 0 else { return value }
        return value * exp2(offset(log2(value / 0.18)))
    }

    /// Match finderSceneLight in Metal, including the pre-correction
    /// clipping flag carried separately by the sparse light-field samples.
    func applying(to rgb: SIMD3<Float>) -> SIMD3<Float> {
        let y = simd_dot(rgb, Self.y)
        guard y > 0 else { return rgb }
        let r = (rgb.x - y) * colour.x + (rgb.z - y) * colour.y
        let b = (rgb.x - y) * colour.z + (rgb.z - y) * colour.w
        let g = -(Self.y.x * r + Self.y.z * b) / Self.y.y
        return (rgb + SIMD3(r, g, b)) * (luminance(y) / y)
    }

    func applying(to image: CIImage) throws -> CIImage {
        guard self != .identity else { return image }
        let tone = CIVector(x: CGFloat(curve.x), y: CGFloat(curve.y), z: CGFloat(curve.z))
        let rgb = CIVector(x: CGFloat(colour.x), y: CGFloat(colour.y), z: CGFloat(colour.z), w: CGFloat(colour.w))
        let kernel = try FilmKernels.shared.get().finderSceneLight
        guard let output = kernel.apply(extent: image.extent, arguments: [image, tone, rgb]) else {
            throw CameraPhotoError.processing
        }
        return output
    }

    private struct Pair {
        let index: Int
        let x, y: Float
        let input, target: SIMD2<Float>
    }

    /// The SDR signal cannot reveal overall scene radiance. Register the two
    /// frames at their shared middle tone and only transfer contrast from
    /// linear RAW to video. Unreliable pairs never train the next frame.
    static func fit(video: [SIMD3<Float>], raw: [SIMD3<Float>], previous: Self,
                    workingToVideo: simd_float3x3 = matrix_identity_float3x3) -> (ev: Float, response: Self?)? {
        var pairs = [Pair]()
        for i in video.indices {
            let f = video[i], r = raw[i]
            let a = simd_dot(f, y), b = simd_dot(r, y)
            // Check the original primaries. A clipped Display P3 red only
            // reaches about 0.75 in the wider working space.
            guard a > 0.008, a < 0.9, (workingToVideo * f).max() < 0.98, b > 0.0005, r.max() < 0.99,
                  abs(log2(a / b)) <= 6 else { continue }
            pairs.append(Pair(index: i, x: log2(a / 0.18), y: log2(b / 0.18),
                              input: SIMD2(f.x, f.z) / a - 1, target: SIMD2(r.x, r.z) / b - 1))
        }
        guard pairs.count >= max(12, video.count / 12) else { return nil }
        func median(_ samples: [Float]) -> Float {
            let s = samples.sorted()
            return (s[(s.count - 1) / 2] + s[s.count / 2]) * 0.5
        }
        pairs.sort { $0.x < $1.x }
        let dark = pairs.prefix(pairs.count / 3), bright = pairs.suffix(pairs.count / 3)
        let low = median(dark.map(\.x)), high = median(bright.map(\.x))
        // Fit the RAW scale from this pair alone. Using a previously learned
        // curve for its intercept makes the same exposure change on shot two
        // when the entire crop is on one side of middle grey.
        var measured = Self.identity
        let contrast = high - low >= 1
        if contrast {
            let slope = (median(bright.map(\.y)) - median(dark.map(\.y))) / (high - low)
            guard (0.55...2.25).contains(slope) else { return nil }
            // Extend the correction as a constant gain outside the observed
            // range. In particular a clipped white has no recoverable texture.
            let change = abs(slope - 1) < 0.04 ? 0 : slope - 1
            measured.curve = boundedCurve(SIMD3(pairs[pairs.count / 20].x,
                                                pairs[pairs.count * 19 / 20].x, change))
        }
        let offsets = pairs.map { $0.x + measured.offset($0.x) - $0.y }
        let ev = median(offsets)
        let inliers = zip(pairs, offsets).compactMap { abs($1 - ev) <= 0.35 ? $0 : nil }
        guard inliers.count * 3 >= pairs.count * 2 else { return nil }
        guard inliers.count >= 48, median(offsets.map { abs($0 - ev) }) < 0.12 else { return (ev, nil) }
        // A narrow tonal range can still contain enough colours to disprove
        // a stale chroma fit. Keep the old tone only on the preview side.
        measured.colour = colourFit(inliers, previous: previous.colour)
        if !contrast {
            guard measured.colour != previous.colour else { return (ev, nil) }
            measured.curve = previous.curve
        }
        return (ev, measured)
    }

    /// Fit a small neutral- and luminance-preserving correction to the
    /// decoded RAW colours. Reserve alternating cells to detect motion,
    /// insufficient colour diversity or a fit to the subject's texture.
    private static func colourFit(_ pairs: [Pair], previous: SIMD4<Float>) -> SIMD4<Float> {
        var xx = SIMD2<Float>.zero, xy: Float = 0
        var rx = SIMD2<Float>.zero, bx = SIMD2<Float>.zero
        var validation = [Pair]()
        for p in pairs {
            let c = p.input, d = p.target - c
            guard simd_length_squared(c) < 4, simd_length_squared(d) < 0.16 else { continue }
            if (p.index + p.index / CameraExposureReference.side).isMultiple(of: 2) {
                validation.append(p)
                continue
            }
            let w = 1 / max(1, simd_length(d) / 0.08)
            xx += w * c * c
            xy += w * c.x * c.y
            rx += w * d.x * c
            bx += w * d.y * c
        }
        let det = xx.x * xx.y - xy * xy
        guard validation.count >= 16, det > 0.1 * xx.sum() + 0.01 else { return previous }
        let a = xx + 0.15
        let inverse = simd_float2x2(columns: (SIMD2(a.y, -xy), SIMD2(-xy, a.x))) * (1 / (a.x * a.y - xy * xy))
        let r = inverse * rx, b = inverse * bx
        let weights = SIMD4(r.x, r.y, b.x, b.y)
        let oldR = SIMD2(previous.x, previous.y), oldB = SIMD2(previous.z, previous.w)
        var identity: Float = 0, prior: Float = 0, fitted: Float = 0
        var energy = SIMD2<Float>.zero, cross: Float = 0
        for p in validation {
            let c = p.input, d = p.target - c
            energy += c * c
            cross += c.x * c.y
            identity += simd_length(d)
            prior += simd_length(d - SIMD2(simd_dot(c, oldR), simd_dot(c, oldB)))
            fitted += simd_length(d - SIMD2(simd_dot(c, r), simd_dot(c, b)))
        }
        // Insufficient colour evidence is different from evidence that
        // the input is already accurate. Revalidate the old matrix too.
        guard energy.x * energy.y - cross * cross > 0.1 * energy.sum() + 0.01 else { return previous }
        let threshold = 0.9 * identity
        if max(weights.max(), -weights.min()) <= 0.25, fitted < min(prior, threshold) { return weights }
        return prior < threshold ? previous : .zero
    }

    /// Two nearby measured illuminants per physical camera session. Never
    /// carry a ProRAW fit across a format change or a virtual lens switch.
    struct Calibration {
        private struct Sample {
            let mired: Float
            let response: CameraPreviewResponse
        }
        private var samples = [Sample]()

        mutating func record(_ response: CameraPreviewResponse, kelvin: Float) {
            guard (2000...10000).contains(kelvin) else { return }
            let value = Sample(mired: 1e6 / kelvin, response: response)
            if let nearest = samples.indices.min(by: {
                abs(samples[$0].mired - value.mired) < abs(samples[$1].mired - value.mired)
            }), samples.count == 2 || abs(samples[nearest].mired - value.mired) < 20 {
                samples.remove(at: nearest)
            }
            samples.append(value)
            samples.sort { $0.mired < $1.mired }
        }

        func response(at kelvin: Float) -> CameraPreviewResponse {
            guard let a = samples.first, let b = samples.last, (2000...10000).contains(kelvin) else { return .identity }
            let x = 1e6 / kelvin
            let t = min(1, max(0, (x - a.mired) / max(1, b.mired - a.mired)))
            // Fade instead of extrapolating a daylight profile into tungsten.
            let trust = min(1, max(0, (75 - max(a.mired - x, x - b.mired)) / 50))
            var curve = a.response.curve + t * (b.response.curve - a.response.curve)
            curve.z *= trust
            let colour = trust * (a.response.colour + t * (b.response.colour - a.response.colour))
            return trust == 0 ? .identity : CameraPreviewResponse(curve: boundedCurve(curve), colour: colour)
        }
    }
}
#endif
