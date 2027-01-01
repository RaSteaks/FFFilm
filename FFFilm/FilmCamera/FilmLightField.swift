#if os(iOS)
import CoreImage
import CoreVideo
import simd

/// Two small, upright, unmirrored planes. The first carries cool-light fraction,
/// spectral family, local confidence and probability of direct emission.
/// The second guides upsampling using chromaticity, relative light and
/// remaining highlight headroom in the source primaries.
/// Pixels are in row-major top-first order, as in the video buffer.
nonisolated struct FilmLightField: Codable, Equatable, Sendable {
    static let side = 32
    static let uniform = FilmLightField(pixels: Data())
    private enum Model: Int, Codable { case mixed = 1 }
    /// The pivot is the cool light's share of Y at the camera's global
    /// white. Slopes are relative to that same mixture, independent of stock.
    struct Sources: Codable, Equatable, Sendable {
        let warm, cool: FilmIllumination
        let pivot: Float
        let coneSlope: SIMD3<Float>
    }

    private enum CodingKeys: String, CodingKey { case model, pixels, window, sources, guideEV }
    private let model: Model
    let sources: Sources?
    let pixels: Data
    private(set) var window: CGRect
    private(set) var guideEV: Float = 0
    let texture: CIImage

    fileprivate init(pixels: Data, sources: Sources? = nil) {
        model = .mixed
        self.pixels = pixels
        self.sources = sources
        window = CGRect(x: 0, y: 0, width: 1, height: 1)
        // The shader bypasses spatial sampling for a uniform prior. Always
        // bind a finite unmanaged texture, including during camera warm-up.
        let width = pixels.isEmpty ? 1 : Self.side
        let height = pixels.isEmpty ? 1 : Self.side * 2
        texture = CIImage(bitmapData: pixels.isEmpty ? Data(count: 4) : pixels, bytesPerRow: width * 4,
                          size: CGSize(width: width, height: height), format: .RGBA8, colorSpace: nil)
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        _ = try values.decode(Model.self, forKey: .model)
        let data = try values.decode(Data.self, forKey: .pixels)
        let window = try values.decode(CGRect.self, forKey: .window)
        let ev = try values.decode(Float.self, forKey: .guideEV)
        guard ev.isFinite, (data.isEmpty || data.count == Self.side * Self.side * 8),
              window.width > 0, window.height > 0, window.minX >= 0, window.minY >= 0,
              window.maxX <= 1.000001, window.maxY <= 1.000001 else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                                                    debugDescription: "Invalid film lighting field"))
        }
        let sources = try values.decodeIfPresent(Sources.self, forKey: .sources)
        if let sources {
            guard !data.isEmpty, sources.warm.position < sources.cool.position,
                  (0...1).contains(sources.pivot), simd_length_squared(sources.coneSlope).isFinite else {
                throw DecodingError.dataCorruptedError(forKey: .sources, in: values,
                                                       debugDescription: "Invalid mixed illuminants")
            }
        }
        self.init(pixels: data, sources: sources)
        self.window = window
        guideEV = ev
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.window == rhs.window && lhs.guideEV == rhs.guideEV && lhs.sources == rhs.sources && lhs.pixels == rhs.pixels
    }

    /// Store the common aperture in the *video* rectangle. The independent
    /// still may have a different sensor aspect ratio and pixel dimensions.
    func framed(size: CGSize, recipe: PhotoRecipe, previewCorrection: Float = 0) -> Self {
        guard !pixels.isEmpty else { return self }
        let crop = recipe.aspect.crop(in: size, portrait: recipe.portrait,
                                      sharedAspect: recipe.sharedAspect, zoom: recipe.cropZoom)
        var framed = self
        framed.window = crop.applying(.init(scaleX: 1 / size.width, y: 1 / size.height))
        // Guides come from the unadjusted buffer. The finder and matched
        // still already include the manual-exposure correction.
        framed.guideEV = previewCorrection
        return framed
    }

    func coordinates(gate: CGRect, mirror: Bool) -> CIVector {
        guard !pixels.isEmpty else { return CIVector(x: 0, y: 0, z: 0, w: 0) }
        let x = (mirror ? -window.width : window.width) / gate.width
        let y = window.height / gate.height
        return CIVector(x: x, y: y, z: (mirror ? window.maxX : window.minX) - x * gate.minX,
                        w: window.minY - y * gate.minY)
    }
}

/// A small survey of the pre-film light. Keep the illumination estimate
/// separate from white balance to preserve intentional colour contrasts.
nonisolated struct FilmLightTracker {
    private static let side = FilmLightField.side
    private static let knots: [Float] = [2000, 2400, 2856, 3200, 3600, 4000, 4700, 5500, 6500, 7500, 10000]
    private static let locus = knots.map { SIMD2<Float>(CameraColor.locus(Double($0))) }
    private static let cat16 = simd_double3x3(rows: [
        SIMD3(0.401288, 0.650173, -0.051461), SIMD3(-0.250268, 1.204414, 0.045854),
        SIMD3(-0.002079, 0.048952, 0.953127)
    ])
    private static let workingCones = cat16 * CameraColor.rec2020ToXYZ
    private var previous: [Cell] = []
    private var field = FilmLightField.uniform
    private var angle: CGFloat?
    private var time: TimeInterval?

    private struct Cell {
        var guide: SIMD4<Float>
        var colour: SIMD2<Float> { SIMD2(guide.x, guide.y) }
        var peak: Float
        var chroma: Float
        var white: SIMD3<Float>
        var support: Float
        var fraction: Float = 0
        var weights = SIMD4<Float>.zero
    }

    mutating func update(sensor: CVPixelBuffer, rotation: CGFloat, meter: CameraMeter, now: TimeInterval,
                         moving: Bool, reduced: Bool, response: CameraPreviewResponse = .identity) -> FilmLightField {
        // Never drag a spatial estimate across a pan, lens change or turn.
        guard !moving else {
            if time != nil { self = Self() }
            return .uniform
        }
        if angle != rotation { self = Self(); angle = rotation }
        if let time, now - time < 1.0 / (reduced ? 4 : 6) { return field }
        guard let rgb = CameraSampleMeter.sceneSamples(sensor, count: Self.side * 2, response: response) else {
            self = Self()
            return .uniform
        }
        return measure(rgb, rotation: rotation, kelvin: meter.kelvin, duv: meter.whitePoint?.duv, now: now)
    }

    /// Files are already in working primaries, without a video buffer.
    mutating func measure(_ rgb: [SIMD3<Float>], rotation: CGFloat, kelvin: Float, duv: Float?,
                          now: TimeInterval) -> FilmLightField {
        measure(rgb.map { SIMD4($0, $0.max()) }, rotation: rotation, kelvin: kelvin, duv: duv, now: now)
    }

    /// Use four samples per cell. Keep the brightest for lamp evidence,
    /// but estimate illuminant chromaticity from the mean in linear light.
    private mutating func measure(_ rgb: [SIMD4<Float>], rotation: CGFloat, kelvin: Float, duv: Float?,
                                  now: TimeInterval) -> FilmLightField {
        let n = Self.side
        let global = FilmIllumination(kelvin: kelvin, duv: duv)
        let white = CameraColor.whiteXYZ(Double(min(10000, max(2000, kelvin))), duv: duv ?? 0)
        // Invert the global adaptation for the survey only. A mixture is
        // linear in unit-Y XYZ, so one scalar describes its power ratio.
        let scale = (Self.cat16 * white) / (Self.workingCones * SIMD3(repeating: 1))
        let matrix = Self.cat16.inverse * simd_double3x3(diagonal: scale) * Self.workingCones
        let observed = simd_float3x3(rows: (0..<3).map { SIMD3<Float>(matrix.transpose[$0]) })
        var cells = [Cell]()
        cells.reserveCapacity(n * n)
        let orientation = Int(rotation.rounded())
        for y in 0..<n {
            for x in 0..<n {
                let index: Int = switch orientation {
                case 90: (n - 1 - x) * n + y
                case 180: n * n - 1 - (y * n + x)
                case 270: x * n + n - 1 - y
                default: y * n + x
                }
                let p = 4 * (index / n) * n + 2 * (index % n)
                let q = p + 2 * n
                let mean = (rgb[p] + rgb[p + 1] + rgb[q] + rgb[q + 1]) / 4
                let value = simd_max(SIMD3(mean.x, mean.y, mean.z), .zero)
                let maxima = simd_max(simd_max(rgb[p], rgb[p + 1]), simd_max(rgb[q], rgb[q + 1]))
                let peak = max(maxima.x, maxima.y, maxima.z)
                let headroom = Self.unit((0.95 - maxima.w) * 10)
                let sum = max(value.sum(), 1e-6)
                let guide = SIMD4(value.x / sum, value.z / sum, log2(max(value.max(), 1.0 / 256)), headroom)
                let chroma = (value.max() - value.min()) / max(1e-6, value.max())
                let xyz = observed * value
                let relative = xyz / max(1e-6, xyz.y)
                let distance = Self.locate(relative).distance
                // Reject clipped whites, dark noise and strong object colours.
                let support = Self.unit((xyz.y - 0.018) * 18) * Self.unit((1 - maxima.w) * 8)
                    * Self.unit((0.85 - chroma) * 4) / (1 + distance / 0.00012)
                cells.append(Cell(guide: guide, peak: peak, chroma: chroma, white: relative, support: support))
            }
        }
        let (modes, contrast) = Self.separate(&cells, white: SIMD3<Float>(white))
        var sources = modes
        let elapsed = now - (time ?? now)
        let compatible = previous.count == cells.count && angle == rotation && (sources == nil) == (field.sources == nil)
        var history = compatible && elapsed > 0 ? Float(exp(-elapsed / 0.25)) : 0
        if history > 0, let old = field.sources, let current = modes {
            // Smooth the endpoints too. Mixing old fractions with a new
            // pair across a cut would move the light on a static surface.
            if abs(current.pivot - old.pivot) > 0.18 || simd_distance(current.coneSlope, old.coneSlope) > 0.25 {
                history = 0
            } else {
                var warm = old.warm, cool = old.cool
                warm.follow(current.warm, elapsed: elapsed)
                cool.follow(current.cool, elapsed: elapsed)
                sources = .init(warm: warm, cool: cool,
                                pivot: current.pivot + history * (old.pivot - current.pivot),
                                coneSlope: current.coneSlope + history * (old.coneSlope - current.coneSlope))
            }
        }
        var packed = [SIMD4<UInt8>](repeating: .zero, count: 2 * n * n)
        var active = false
        for i in cells.indices {
            let x = i % n, y = i / n
            let centre = cells[i]
            var support: Float = 0, fraction: Float = 0, surround: Float = 0, weight: Float = 0
            var background = SIMD2<Float>.zero
            var lamp = centre
            var lamps: Float = 0
            for j in max(0, y - 2)...min(n - 1, y + 2) {
                for k in max(0, x - 2)...min(n - 1, x + 2) {
                    let cell = cells[j * n + k]
                    let radius = Float((x - k) * (x - k) + (y - j) * (y - j))
                    let evidence = cell.support / (1 + radius)
                    support += evidence
                    fraction += evidence * cell.fraction
                    if radius >= 4 {
                        surround += cell.peak
                        background += cell.colour
                        weight += 1
                    }
                    let score = cell.chroma * Self.unit((cell.peak - 0.55) * 3) / (1 + 0.13 * radius)
                    if score > lamps {
                        lamps = score
                        lamp = cell
                    }
                }
            }
            let context = surround / max(1, weight)
            background /= max(1, weight)
            // A bright pigment can easily exceed its surroundings. Seek
            // a stop of separation until the video signal nears clipping,
            // and always require local contrast on a bright background.
            let threshold = max(1.35 * context, min(2 * context, 0.75))
            func isolation(_ cell: Cell) -> Float {
                // A bright diffuser under a coloured light often has the
                // same chromaticity as the surrounding material. Brightness
                // alone cannot distinguish it from the actual lamp.
                let difference = simd_distance_squared(cell.colour, background)
                return Self.unit((cell.peak - threshold) * 4) * Self.unit((difference - 0.0004) / 0.008)
            }
            let emission = isolation(centre) * Self.unit((centre.peak - 0.50) * 3) * Self.unit(centre.chroma * 2)
            let colourTrust = lamps * isolation(lamp)
            let whiteTrust = contrast * Self.unit(support / 2)
            let confidence = max(whiteTrust, colourTrust)
            var local: Float = 0, family = global.family
            if let sources {
                let ratio = support > 0 ? fraction / support : sources.pivot
                local = sources.pivot + (ratio - sources.pivot) * whiteTrust / max(confidence, 1e-6)
                family = sources.warm.family + (sources.cool.family - sources.warm.family) * local
            }
            family += (4 - family) * colourTrust
            var estimate = SIMD4(local, family / 4, confidence, emission)
            if history > 0 {
                let old = previous[i]
                let diff = centre.guide - old.guide
                // Reject stale weights at moving boundaries independently
                // from the slower global AWB filter.
                let similarity = Self.unit(1 - 6 * (abs(diff.x) + abs(diff.y)) - abs(diff.z) / 1.5)
                estimate += (old.weights - estimate) * (history * similarity)
            }
            cells[i].weights = estimate
            packed[i] = Self.encode(estimate)
            active = active || packed[i].z > 0 || packed[i].w > 0
            packed[n * n + i] = Self.encode(SIMD4(centre.guide.x, centre.guide.y,
                                                    (centre.guide.z + 8) / 10, centre.guide.w))
        }
        previous = cells
        angle = rotation
        time = now
        field = active ? FilmLightField(pixels: packed.withUnsafeBytes { Data($0) }, sources: sources) : .uniform
        return field
    }

    /// Project a possible diffuser onto the Planckian locus in CIE 1960 u,v.
    private static func locate(_ xyz: SIMD3<Float>) -> (kelvin: Float, duv: Float, distance: Float) {
        let uv = SIMD2(4 * xyz.x, 6 * xyz.y) / max(1e-6, xyz.x + 15 * xyz.y + 3 * xyz.z)
        var best = Float.infinity, kelvin: Float = 0, duv: Float = 0
        for i in 1..<knots.count {
            let a = locus[i - 1]
            let v = locus[i] - a
            let f = unit(simd_dot(uv - a, v) / simd_length_squared(v))
            let offset = uv - (a + f * v)
            let distance = simd_length_squared(offset)
            if distance < best {
                best = distance
                kelvin = 1 / ((1 - f) / knots[i - 1] + f / knots[i])
                duv = simd_dot(offset, simd_normalize(SIMD2(v.y, -v.x)))
            }
        }
        return (kelvin, duv, best)
    }

    /// Robustly fit two diffuse-white modes on opposite sides of the global
    /// white. Project neighbours onto their segment only where it explains
    /// their colour, to avoid turning a coloured object into another light.
    private static func separate(_ cells: inout [Cell], white: SIMD3<Float>) -> (FilmLightField.Sources?, Float) {
        var warm = white, cool = white
        var a: Float = 0, b: Float = 0
        for step in 0..<4 {
            var left = SIMD3<Float>.zero, right = SIMD3<Float>.zero
            a = 0
            b = 0
            for cell in cells where cell.support > 0 {
                let d0 = simd_distance_squared(cell.white, warm)
                let d1 = simd_distance_squared(cell.white, cool)
                let w = step == 0 ? cell.support : cell.support / (1 + min(d0, d1) / 0.004)
                let warmer = step == 0 ? cell.white.z < white.z : d0 < d1
                if warmer {
                    a += w
                    left += cell.white * w
                } else {
                    b += w
                    right += cell.white * w
                }
            }
            guard min(a, b) >= 2 else { return (nil, 0) }
            warm = left / a
            cool = right / b
        }
        let span = cool - warm
        let power = simd_length_squared(span)
        guard power > 0.01 else { return (nil, 0) }
        let pivot = simd_dot(white - warm, span) / power
        guard (0.08...0.92).contains(pivot) else { return (nil, 0) }
        let reference = warm + pivot * span
        let error = simd_distance_squared(reference, white)
        let low = locate(warm), high = locate(cool)
        let start = FilmIllumination(kelvin: low.kelvin, duv: low.duv)
        let end = FilmIllumination(kelvin: high.kelvin, duv: high.duv)
        let left = SIMD3<Float>(cat16 * SIMD3<Double>(warm))
        let right = SIMD3<Float>(cat16 * SIMD3<Double>(cool))
        guard end.position > start.position, left.min() > 0, right.min() > 0 else { return (nil, 0) }
        // At a fixed white, the model families differ by about 0.3 EV rms
        // in the red record. Require about two such joint standard deviations
        // of short/long cone separation before estimating relative lamp power.
        let separation = log2((right.z * left.x) / (left.z * right.x))
        let t = unit((separation - 0.85) / 0.70)
        let confidence = t * t * (3 - 2 * t) * unit(min(a, b) / (0.04 * Float(cells.count)))
            * unit(1 - error / 0.0025)
        guard confidence > 0 else { return (nil, 0) }
        for i in cells.indices where cells[i].support > 0 {
            let fraction = unit(simd_dot(cells[i].white - warm, span) / power)
            let distance = simd_distance_squared(cells[i].white, warm + fraction * span)
            cells[i].support /= 1 + distance / 0.0016
            cells[i].fraction = fraction
        }
        let slope = (right - left) / (left + pivot * (right - left))
        return (.init(warm: start, cool: end, pivot: pivot, coneSlope: slope), confidence)
    }

    private static func unit(_ value: Float) -> Float { min(1, max(0, value)) }

    private static func encode(_ v: SIMD4<Float>) -> SIMD4<UInt8> {
        SIMD4<UInt8>(simd_clamp(v * 255, .zero, SIMD4(repeating: 255)) + 0.5)
    }
}
#endif
