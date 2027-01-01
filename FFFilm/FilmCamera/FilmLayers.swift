#if os(iOS)
import CoreImage
import simd

/// V4 keeps camera RGB, relative layer exposures, dye coefficients and
/// linear print light distinct. The small per-stock files are independently
/// mapped so a camera launch never has to load the other twelve emulsions.
nonisolated struct FilmLayers: Sendable {
    private struct Profile: Decodable {
        let version: Int
        let stock: String
        let xyz: [Double]
        var logWhite, sourceWhite: [Double]
        var exposure, lighting, receiver, print: Data
        let metamers, deviation: Data
        var donor: Data?
        let inhibition: [Double]?
        let registration: Registration?
    }

    /// A new neutral strip needs a paired donor/receiver and a new light
    /// estimate. CN-16 stocks also rebalance their printer filtration.
    private struct Registration: Decodable {
        let version: PhotoRecipe.Registration
        let donor, receiver: Data
        let lighting: LightingChange
        let exposure, print: Data?
        let logWhite, sourceWhite: [Double]?
    }

    private struct LightingChange: Decodable {
        let steps, delta: Data
        let id: UUID?
        let stock: FilmStock?

        /// Rebuild the same half-float layout once per cached stock. No extra
        /// textures, sampling or branching are needed in the per-pixel kernel.
        func applying(to base: Data) throws -> Data {
            let area = 64 * 64
            let count = 21 * 2
            guard base.count == count * area * 8, delta.count == count * area * 3, steps.count == count * 12
            else { throw CameraPhotoError.processing }
            let scale = steps.withUnsafeBytes { bytes in
                (0..<(count * 3)).map { bytes.loadUnaligned(fromByteOffset: 4 * $0, as: Float.self) }
            }
            guard scale.allSatisfy({ $0.isFinite && $0 >= 0 }) else { throw CameraPhotoError.processing }
            var result = base
            result.withUnsafeMutableBytes { (pixels: UnsafeMutableRawBufferPointer) in
                delta.withUnsafeBytes { bytes in
                    let changes = bytes.bindMemory(to: Int8.self)
                    for plane in stride(from: 0, to: count, by: 2) {
                        for i in 0..<area {
                            let j = plane * area + i
                            for c in 0..<3 {
                                let k = 3 * j + c
                                let offset = 8 * j + 2 * c
                                let mean = Float(pixels.loadUnaligned(fromByteOffset: offset, as: Float16.self))
                                let second = Float(pixels.loadUnaligned(fromByteOffset: offset + 8 * area, as: Float16.self))
                                let sigma = sqrt(max(0, second - mean * mean))
                                let m = mean + Float(changes[k]) * scale[plane * 3 + c]
                                let s = max(0, sigma + Float(changes[k + 3 * area]) * scale[plane * 3 + c + 3])
                                pixels.storeBytes(of: Float16(m), toByteOffset: offset, as: Float16.self)
                                pixels.storeBytes(of: Float16(m * m + s * s), toByteOffset: offset + 8 * area, as: Float16.self)
                            }
                        }
                    }
                }
            }
            return result
        }
    }

    private let response: CIImage
    private let metamers: CIImage
    private let lighting: CIImage
    private let sourceWhite: [SIMD3<Float>]
    private let toReference: simd_double3x3
    private let xyz: [CIVector]
    private let logOffset: CIVector
    private let donor: Data?
    private let inhibition: [String: CIVector]
    private let receiver: Data
    private let kernels: FilmKernels

    static func load(stock: FilmStock, registered: Bool, observer: UUID?) throws
        -> (film: Self, print: FilmStockResponse.Transform, deviation: Data) {
        var profile = try read(Profile.self, name: stock.rawValue)
        var lighting: LightingChange?
        if registered {
            guard let registration = profile.registration, registration.version == .dataSheet else {
                throw CameraPhotoError.processing
            }
            profile.donor = registration.donor
            profile.receiver = registration.receiver
            lighting = registration.lighting
            if let paper = registration.print { profile.print = paper }
            if stock == .fuji400 {
                guard let exposure = registration.exposure, let logWhite = registration.logWhite,
                      let sourceWhite = registration.sourceWhite else {
                    throw CameraPhotoError.processing
                }
                profile.exposure = exposure
                profile.logWhite = logWhite
                profile.sourceWhite = sourceWhite
            }
        }
        if let observer {
            // Sensor variants already include the registered print metric.
            // A saved recipe must never silently switch to a different table.
            let calibrated = try read(LightingChange.self, name: "camera_\(observer.uuidString)_\(stock.rawValue)")
            guard calibrated.id == observer, calibrated.stock == stock else { throw CameraPhotoError.processing }
            lighting = calibrated
        }
        if let lighting { profile.lighting = try lighting.applying(to: profile.lighting) }
        let silver = stock == .triX400
        let curveBytes = 4096 * 3 * MemoryLayout<Float>.size
        let knots = 256 * 3 * MemoryLayout<Float>.size
        let side = FilmCube.dimension
        guard profile.version == 4, profile.stock == stock.rawValue,
              profile.xyz.count == 9, profile.logWhite.count == 3,
              profile.exposure.count == 192 * 192 * 8, profile.metamers.count == 64 * 512 * 8,
              profile.lighting.count == 64 * 64 * 42 * 8,
              profile.sourceWhite.count == 60, profile.sourceWhite.allSatisfy({ $0.isFinite && $0 > 0 }),
              profile.deviation.count == curveBytes,
              profile.receiver.count == (silver ? curveBytes : knots),
              profile.print.count == (silver ? curveBytes : side * side * side * 8),
              silver ? (profile.donor == nil && profile.inhibition == nil)
                     : (profile.donor?.count == knots && profile.inhibition?.count == 9)
        else { throw CameraPhotoError.processing }
        let print: FilmStockResponse.Transform = silver ? .silver(profile.print)
            : .cube(try FilmCube(rgbaHalf: profile.print, side: side))
        return try (Self(profile), print, profile.deviation)
    }

    private static func read<T: Decodable>(_ type: T.Type, name: String) throws -> T {
        guard let url = Bundle.main.url(forResource: "FilmLayers_\(name)", withExtension: "plist") else {
            throw CameraPhotoError.processing
        }
        return try PropertyListDecoder().decode(type, from: Data(contentsOf: url, options: .mappedIfSafe))
    }

    private init(_ profile: Profile) throws {
        kernels = try FilmKernels.shared.get()
        response = CIImage(bitmapData: profile.exposure, bytesPerRow: 192 * 8,
                           size: CGSize(width: 192, height: 192), format: .RGBAh, colorSpace: nil)
        // Four temperature brackets × two illuminant families. The fourth
        // lane stores a second moment, so the atlas must stay unmanaged.
        metamers = CIImage(bitmapData: profile.metamers, bytesPerRow: 64 * 8,
                           size: CGSize(width: 64, height: 512), format: .RGBAh, colorSpace: nil)
        // Four temperatures × five surface families + the emission model.
        // Each has a pair of planes, preserving independent record variances.
        lighting = CIImage(bitmapData: profile.lighting, bytesPerRow: 64 * 8,
                           size: CGSize(width: 64, height: 64 * 42), format: .RGBAh, colorSpace: nil)
        let white = profile.sourceWhite.map(Float.init)
        sourceWhite = stride(from: 0, to: white.count, by: 3).map { SIMD3(white[$0], white[$0 + 1], white[$0 + 2]) }
        func vector(_ x: Double, _ y: Double, _ z: Double, _ w: CGFloat = 0) -> CIVector {
            CIVector(x: CGFloat(x), y: CGFloat(y), z: CGFloat(z), w: w)
        }
        let rows = [0, 3, 6].map { SIMD3(profile.xyz[$0], profile.xyz[$0 + 1], profile.xyz[$0 + 2]) }
        toReference = simd_double3x3(rows: rows)
        xyz = rows.map { vector($0.x, $0.y, $0.z) }
        // H is stored in units of the film's own white / 12. The exposure
        // axis spans seven decades, and the silver path uses one record.
        let bias = profile.logWhite.map { ($0 + log10(12.0) + 3) / 7 }
        logOffset = vector(bias[0], bias[1], bias[2], profile.donor == nil ? 1 : 0)
        donor = profile.donor
        receiver = profile.receiver
        if let m = profile.inhibition {
            // Donor-major matrix, already scaled by the donor density
            // ranges and the width of the log exposure axis.
            inhibition = ["inputRVector": vector(m[0], m[3], m[6]),
                          "inputGVector": vector(m[1], m[4], m[7]),
                          "inputBVector": vector(m[2], m[5], m[8])]
        } else {
            inhibition = [:]
        }
    }

    func exposeScene(_ scene: CIImage, recipe: PhotoRecipe, gate: CGRect? = nil) throws -> CIImage {
        guard let estimate = recipe.spectralLight else {
            return try layerExposure(CameraColor.adaptedLight(scene, recipe: recipe))
        }
        let adjustment = CameraColor.incidentTransform(recipe)
        let rows: [CIVector]
        if let basis = adjustment.basis {
            let matrix = (toReference * basis).transpose
            rows = (0..<3).map { i in
                let v = matrix[i]
                return CIVector(x: CGFloat(v.x), y: CGFloat(v.y), z: CGFloat(v.z), w: 0)
            }
        } else {
            rows = xyz
        }
        if let field = recipe.lightField {
            let parameters = CIVector(x: CGFloat(estimate.position), y: CGFloat(estimate.family),
                                      z: CGFloat(adjustment.transmission), w: CGFloat(field.sources?.pivot ?? 0))
            let cones, records: CIVector
            if let pair = field.sources {
                let warm = whiteExposure(pair.warm)
                let span = whiteExposure(pair.cool) - warm
                let slope = span / (warm + pair.pivot * span)
                cones = CIVector(x: CGFloat(pair.coneSlope.x), y: CGFloat(pair.coneSlope.y),
                                 z: CGFloat(pair.coneSlope.z), w: CGFloat(pair.warm.position))
                records = CIVector(x: CGFloat(slope.x), y: CGFloat(slope.y), z: CGFloat(slope.z),
                                   w: CGFloat(pair.cool.position - pair.warm.position))
            } else {
                cones = CIVector(x: 0, y: 0, z: 0, w: CGFloat(estimate.position))
                records = CIVector(x: 0, y: 0, z: 0, w: 0)
            }
            let coords = field.coordinates(gate: gate ?? scene.extent, mirror: recipe.mirror)
            let tables = [response.extent, lighting.extent, field.texture.extent]
            guard let result = kernels.mixedExposure.apply(extent: scene.extent,
                roiCallback: { index, rect in index == 0 ? rect : tables[Int(index) - 1] },
                arguments: [scene, response, lighting, field.texture, rows[0], rows[1], rows[2],
                            parameters, coords, cones, records, field.guideEV])
            else { throw CameraPhotoError.processing }
            return result
        }
        // Replay only. The earlier V4 atlas packed a single pooled variance.
        let position = CGFloat(estimate.position)
        let lower = min(floor(position), 2)
        let mix = CIVector(x: lower * 2, y: position - lower, z: CGFloat(estimate.bandWeight),
                           w: CGFloat(adjustment.transmission))
        let tables = [response.extent, metamers.extent]
        guard let result = kernels.adaptiveExposure.apply(extent: scene.extent,
            roiCallback: { index, rect in index == 0 ? rect : tables[Int(index) - 1] },
            arguments: [scene, response, metamers, rows[0], rows[1], rows[2], mix])
        else { throw CameraPhotoError.processing }
        return result
    }

    /// Absolute layer exposure of a unit-Y diffuser under one endpoint.
    /// Use the same temperature/family interpolation as the surface atlas.
    private func whiteExposure(_ light: FilmIllumination) -> SIMD3<Float> {
        let t = min(2, Int(light.position)), f = min(3, Int(light.family))
        func family(_ offset: Int) -> SIMD3<Float> {
            let i = offset * 5 + f
            return sourceWhite[i] + (sourceWhite[i + 1] - sourceWhite[i]) * (light.family - Float(f))
        }
        let warm = family(t)
        return warm + (family(t + 1) - warm) * (light.position - Float(t))
    }

    /// Original V4 and calibration charts. The surface residual vanishes
    /// for neutral incident light, including cards with a creative trim.
    func layerExposure(_ light: CIImage) throws -> CIImage {
        let table = response.extent
        guard let layers = kernels.expose.apply(extent: light.extent,
            roiCallback: { index, rect in index == 0 ? rect : table },
            arguments: [light, response, xyz[0], xyz[1], xyz[2]]) else { throw CameraPhotoError.processing }
        return layers
    }

    /// Integrate reflected light on a smaller grid. At a fixed gate the
    /// number of samples is bounded even for a full 48 MP image. Never
    /// reduce a grid where the entire first bounce is already subpixel.
    func reflected(_ light: CIImage, stock: FilmStock, shortSide: CGFloat,
                   quality: FinderQuality, clipped: Bool) throws -> CIImage {
        let radius = shortSide * (stock.isCinema ? 150 : 65) / 24_000
        guard radius * sqrt(3) >= 0.25 else { return light }
        let limit: CGFloat = switch quality {
        case .normal, .finalPhoto: 1.8
        case .reduced: 1.15
        case .minimum: 0.85
        }
        var divisor: CGFloat = 1
        while radius > limit * divisor { divisor *= 2 }
        let sigma = max(0.25, radius / divisor)
        let grid = try reflectionGrid(light, divisor: divisor, clipped: clipped)
        let bounds = grid.extent
        let reduced = grid.clampedToExtent()
        let support = ceil(3.5 * sqrt(3) * sigma)
        let exponent = -0.5 * log2(CGFloat(M_E)) / (sigma * sigma)
        let far = exponent / 3
        let lamp = exponent / (1.4 * 1.4)
        // The horizontal pair must also cover the rows required by the
        // vertical pass. Keep the grid anchored to full-frame coordinates.
        let extended = bounds.insetBy(dx: 0, dy: -support)
        func pair(_ x: CGFloat, _ y: CGFloat, glow: Bool) throws -> CIImage {
            let parameters = CIVector(x: x, y: y, z: support, w: glow ? 1 : 0)
            guard let result = kernels.bounceX.apply(extent: extended,
                roiCallback: { _, rect in rect.insetBy(dx: -support, dy: 0) },
                arguments: [reduced, parameters]) else { throw CameraPhotoError.processing }
            return result
        }
        let nearPair = try pair(exponent, exponent / 2, glow: false)
        let farPair = try pair(far, lamp, glow: clipped)
        let exponents = CIVector(x: exponent, y: exponent / 2, z: far, w: lamp)
        guard let field = kernels.bounceY.apply(extent: bounds,
            roiCallback: { i, rect in i == 2 ? rect : rect.insetBy(dx: 0, dy: -support) },
            arguments: [nearPair, farPair, reduced, exponents, support]) else { throw CameraPhotoError.processing }
        let expanded = field.clampedToExtent().transformed(by: .init(scaleX: divisor, y: divisor))
        // Backed film uses the stock family's reflection strengths. The
        // cinema proxies are backed VISION3, so use our unbacked estimates.
        // The single silver record only consumes the first lane.
        let (red, green): (CGFloat, CGFloat) = switch stock {
        case .gold200, .ultramax400, .fuji400, .c200, .xtra400: (0.08, 0.02)
        case .e100, .portra400, .ektar100, .provia100f: (0.015, 0.005)
        case .cine50d, .cine400d, .cine800t, .triX400: (stock.texture.halation, stock.texture.halation * 0.08)
        }
        let weights = CIVector(x: red / (1 + red), y: green / (1 + green), z: clipped ? 1 : 0, w: 0)
        guard let reflected = kernels.reflected.apply(extent: light.extent, arguments: [light, expanded, weights])
        else { throw CameraPhotoError.processing }
        return reflected
    }

    /// A single reduction covers every finder tier. Bound each block for
    /// large stills and average the already packed energy thereafter.
    private func reflectionGrid(_ light: CIImage, divisor: CGFloat, clipped: Bool) throws -> CIImage {
        guard clipped || divisor > 1 else { return light }
        var input = light
        var remaining = divisor
        repeat {
            let block = min(8, remaining)
            let packSpill = clipped && remaining == divisor
            let bounds = input.extent.applying(.init(scaleX: 1 / block, y: 1 / block)).integral
            guard let grid = kernels.bounceGrid.apply(extent: bounds,
                roiCallback: { _, rect in rect.applying(.init(scaleX: block, y: block)) },
                arguments: [input, block, packSpill ? 1.0 : 0.0]) else { throw CameraPhotoError.processing }
            input = grid
            remaining /= block
        } while remaining > 1
        return input
    }

    func develop(_ layers: CIImage, shortSide: CGFloat, quality: FinderQuality, contextSpace: CGColorSpace) throws -> CIImage {
        guard let log = kernels.layerLog.apply(extent: layers.extent, arguments: [layers, logOffset]) else {
            throw CameraPhotoError.processing
        }
        func curve(_ data: Data, on input: CIImage) -> CIImage {
            input.applyingFilter("CIColorCurves", parameters: [
                "inputColorSpace": contextSpace, "inputCurvesDomain": CameraColor.curvesDomain, "inputCurvesData": data
            ])
        }
        guard let donor else { return curve(receiver, on: log) }
        let inhibitor = curve(donor, on: log).applyingFilter("CIColorMatrix", parameters: inhibition)
        let diffused = FilmNegativeResponse.diffuse(inhibitor, shortSide: shortSide, quality: quality, retainReducedTail: true)
        let corrected = diffused.applyingFilter("CISubtractBlendMode", parameters: [kCIInputBackgroundImageKey: log])
        return curve(receiver, on: corrected).cropped(to: layers.extent)
    }

    private struct View: Decodable {
        let version: Int
        let displayP3, silver: Data
    }

    /// The viewing transform is shared by all stocks and runs after scan
    /// correction and creative grading. Its output is linear P3 light in
    /// the working primaries. The destination owns the final transfer curve.
    private static let display = Result {
        let view = try read(View.self, name: "view")
        guard view.version == 4, view.displayP3.count == 65 * 65 * 65 * 8,
              view.silver.count == 4096 * 3 * MemoryLayout<Float>.size else { throw CameraPhotoError.processing }
        let cube = try FilmCube(rgbaHalf: view.displayP3, side: 65, kernel: FilmKernels.shared.get().view)
        return (cube: cube, silver: view.silver)
    }

    static func displayLight(_ print: CIImage, silver: Bool, contextSpace: CGColorSpace = CameraColor.working) throws -> CIImage {
        let view = try display.get()
        guard silver else { return try view.cube.apply(print) }
        // The silver print is achromatic. A sampled neutral axis replaces
        // a full-frame 3D transform followed by a luminance projection.
        return print.applyingFilter("CIColorCurves", parameters: [
            "inputColorSpace": contextSpace, "inputCurvesDomain": CameraColor.curvesDomain,
            "inputCurvesData": view.silver
        ])
    }
}
#endif
