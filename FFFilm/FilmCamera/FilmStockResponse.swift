#if os(iOS)
import Accelerate
import CoreImage

/// The first axis varies fastest. Layer exposure and normalized density
/// always skip the display transfer function, including during replay.
nonisolated struct FilmCube: Sendable {
    enum Output { case linear, encodedPrint }
    typealias InputDomain = (minimum: CIVector, inverseSpan: CIVector)
    static let dimension = 49
    private enum Storage {
        case texture(CIImage, CIKernel, inputDomain: InputDomain? = nil)
        case archived(high: Data, low: Data?)
    }
    private let storage: Storage

    private static let displayCurve: [Float] = (0...65535).map { index in
        let light = Float(index) / 65535
        return light <= 0.0031308 ? 12.92 * light : 1.055 * pow(light, 1 / 2.4) - 0.055
    }
    private static let encoded16 = displayCurve.map { UInt16(clamping: Int(($0 * 65535).rounded())) }

    /// V4 print light and imported LUTs retain signed half-float nodes.
    /// Bind the optional look's domain once alongside its texture. The view
    /// kernel has its own address shaper for highlights and shadows.
    init(rgbaHalf: Data, side: Int, kernel: CIKernel? = nil, inputDomain: InputDomain? = nil) throws {
        let image = CIImage(bitmapData: rgbaHalf, bytesPerRow: side * 8, size: CGSize(width: side, height: side * side),
                            format: .RGBAh, colorSpace: nil)
        // LUT kernels with explicit domains interpolate all eight nodes. Other
        // cubes, including archived filters, rely on bilinear texture reads.
        let table = inputDomain == nil ? image : image.samplingNearest()
        storage = .texture(table, try kernel ?? FilmKernels.shared.get().lookup, inputDomain: inputDomain)
    }

    init(rgb16: Data, output: Output, process: PhotoRecipe.Process, side: Int = FilmCube.dimension) throws {
        let vertexCount = side * side * side
        guard rgb16.count == vertexCount * 6 else { throw CameraPhotoError.processing }
        let encoded = output == .encodedPrint ? Self.encoded16 : nil
        if process == .densityGrain {
            // Pack the slices once. A 49³ RGBA16 texture is 0.90 MiB,
            // compared with 3.59 MiB for two expanded RGBAf byte planes.
            var packed = Data(count: vertexCount * 8)
            try packed.withUnsafeMutableBytes { bytes in
                try rgb16.withUnsafeBytes { src in
                    // Both the resource and iOS use little-endian UInt16.
                    // Treat the contiguous table as a single strip.
                    let width = vImagePixelCount(vertexCount)
                    let flags = vImage_Flags(kvImageDoNotTile)
                    var rgb = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: src.baseAddress),
                                            height: 1, width: width, rowBytes: src.count)
                    var rgba = vImage_Buffer(data: bytes.baseAddress, height: 1, width: width, rowBytes: bytes.count)
                    guard vImageConvert_RGB16UtoRGBA16U(&rgb, nil, .max, &rgba, false, flags) == kvImageNoError else {
                        throw CameraPhotoError.processing
                    }
                    if let encoded {
                        // Apply the transfer curve in place. Its end point
                        // maps 65535 to itself, leaving opaque alpha intact.
                        rgba.width *= 4
                        var destination = rgba
                        guard vImageLookupTable_Planar16(&rgba, &destination, encoded, flags) == kvImageNoError else {
                            throw CameraPhotoError.processing
                        }
                    }
                }
            }
            let image = CIImage(bitmapData: packed, bytesPerRow: side * 8, size: CGSize(width: side, height: side * side),
                                format: .RGBA16, colorSpace: nil)
            storage = .texture(image, try FilmKernels.shared.get().lookup)
            return
        }

        let original = process == .original ? Self.displayCurve : nil
        let size = vertexCount * 4 * MemoryLayout<Float>.size
        var high = Data(count: size)
        var low = Data(count: original == nil ? size : 0)
        // On a stock change, decode each unaligned RGB16 node once for both
        // planes. Historical prints still use one unquantized float cube.
        high.withUnsafeMutableBytes { highBytes in
            let upper = highBytes.bindMemory(to: Float.self)
            low.withUnsafeMutableBytes { lowBytes in
                let lower = lowBytes.bindMemory(to: Float.self)
                rgb16.withUnsafeBytes { bytes in
                    for i in 0..<vertexCount {
                        let base = 4 * i
                        for c in 0..<3 {
                            let raw = bytes.loadUnaligned(fromByteOffset: 6 * i + 2 * c, as: UInt16.self)
                            let value = UInt16(littleEndian: raw)
                            if let original {
                                upper[base + c] = original[Int(value)]
                            } else {
                                let code = encoded?[Int(value)] ?? value
                                upper[base + c] = Float(code >> 8) / 255
                                lower[base + c] = Float(code & 255) / 255
                            }
                        }
                        upper[base + 3] = 1
                        if !lower.isEmpty { lower[base + 3] = 1 }
                    }
                }
            }
        }
        storage = .archived(high: high, low: low.isEmpty ? nil : low)
    }

    // The same achromatic scalar is used at every pixel. Keep the mask
    // unmanaged so a view's RGB transfer curve cannot change the weights.
    private static let lowWeight: CIImage = {
        var value = SIMD4<Float>(repeating: 1.0 / 257)
        value.w = 1
        return CIImage(bitmapData: withUnsafeBytes(of: value) { Data($0) }, bytesPerRow: 16,
                       size: CGSize(width: 1, height: 1), format: .RGBAf, colorSpace: nil).clampedToExtent()
    }()

    func apply(_ image: CIImage) throws -> CIImage {
        switch storage {
        case .texture(let table, let kernel, let inputDomain):
            // A crop needs only the corresponding input pixels, but its
            // colours can address any slice of the (small) lookup texture.
            let extent = table.extent
            let arguments: [Any]
            if let inputDomain {
                arguments = [image, table, inputDomain.minimum, inputDomain.inverseSpan]
            } else {
                arguments = [image, table]
            }
            guard let result = kernel.apply(extent: image.extent, roiCallback: { i, rect in i == 0 ? rect : extent },
                                            arguments: arguments) else { throw CameraPhotoError.processing }
            return result
        case .archived(let high, .none):
            return image.applyingFilter("CIColorCube", parameters: ["inputCubeDimension": Self.dimension, "inputCubeData": high])
        case .archived(let high, .some(let low)):
            // Keep the precise v2 interpolation (256 * high + low) / 65535.
            return image.applyingFilter("CIColorCubesMixedWithMask", parameters: [
                "inputCubeDimension": Self.dimension, "inputCube0Data": high, "inputCube1Data": low,
                kCIInputMaskImageKey: Self.lowWeight.cropped(to: image.extent)
            ])
        }
    }
}

/// Only immutable emulsion data is shared across the finder, still, thumbnail
/// and workbench queues. No filter, frame, colour context or seed lives here.
nonisolated final class FilmStockResponse: Sendable {
    enum Transform: Sendable {
        case cube(FilmCube)
        case silver(Data)

        func apply(_ image: CIImage, contextSpace: CGColorSpace) throws -> CIImage {
            switch self {
            case .cube(let cube): return try cube.apply(image)
            case .silver(let curve):
                return image.applyingFilter("CIColorCurves", parameters: [
                    "inputColorSpace": contextSpace, "inputCurvesDomain": CameraColor.curvesDomain,
                    "inputCurvesData": curve
                ])
            }
        }
    }

    enum Development: Sendable {
        case combined(grain: Data)
        case negative(FilmNegativeResponse)
        case density(Transform)
        case spectral(FilmLayers)
    }

    private struct DensityLibrary: Decodable {
        struct Pair: Decodable {
            let develop, print: Data
        }
        let version, dimension, printDimension: Int
        let input, output: String
        let stocks: [String: Pair]
        let deviation: [String: Data]
    }

    private static let densities: DensityLibrary? = {
        guard let url = Bundle.main.url(forResource: "FilmDensity", withExtension: "plist"),
              let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              let library = try? PropertyListDecoder().decode(DensityLibrary.self, from: data),
              library.input == CameraSignal.appleLog2.profile,
              library.output == "Linear BT.2020 / Display P3 gamut",
              library.version == 1, library.dimension == FilmCube.dimension,
              library.printDimension == 33 else { return nil }
        return library
    }()

    private struct Library: Decodable {
        let input: String
        let output: String
        let response: String
        let dimension: Int
        let tables: [String: Data]
        let grain: [String: Data]
    }

    private static let library: Library? = {
        guard let url = Bundle.main.url(forResource: "CameraStocksLog2", withExtension: "plist"),
              let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              let library = try? PropertyListDecoder().decode(Library.self, from: data),
              library.input == CameraSignal.appleLog2.profile,
              library.output == "Linear BT.2020 / Display P3 gamut",
              library.response == "print-or-slide-v1", library.dimension == FilmCube.dimension else { return nil }
        return library
    }()

    // Units are 49³ RGBAf planes (~1.8 MiB). V4 adds two illumination
    // atlases to the exposure and paper textures. V2 GOLD occupies four.
    private static let recent: NSCache<NSString, FilmStockResponse> = {
        let cache = NSCache<NSString, FilmStockResponse>()
        cache.countLimit = 3
        cache.totalCostLimit = 6
        return cache
    }()
    // Coalesce simultaneous misses for one emulsion without serializing the
    // finder behind unrelated exports. Cache hits take no expansion lock.
    private static let expansionLocks = Dictionary(uniqueKeysWithValues: FilmStock.allCases.map { ($0, NSLock()) })

    let development: Development
    let deviation: Data?
    private let printTransform: Transform

    static func response(for recipe: PhotoRecipe) throws -> FilmStockResponse {
        let stock = recipe.stock
        let key = "\(stock.rawValue).\(recipe.process.rawValue).\(recipe.usesDataSheet)"
        let cacheKey = (key + (recipe.observerID?.uuidString ?? "")) as NSString
        if let response = recent.object(forKey: cacheKey) { return response }
        guard let lock = expansionLocks[stock] else { throw CameraPhotoError.processing }
        return try lock.withLock {
            if let response = recent.object(forKey: cacheKey) { return response }
            let response = try FilmStockResponse(recipe)
            let cost: Int = switch recipe.process {
            case .layered: recipe.hasLegacyGoldLayers ? 4 : 2
            case .spectral: 2
            case .original, .densityGrain: 1
            }
            recent.setObject(response, forKey: cacheKey, cost: cost)
            return response
        }
    }

    private init(_ recipe: PhotoRecipe) throws {
        if recipe.process == .spectral {
            let profile = try FilmLayers.load(stock: recipe.stock, registered: recipe.usesDataSheet,
                                              observer: recipe.observerID)
            development = .spectral(profile.film)
            printTransform = profile.print
            deviation = profile.deviation
            return
        }
        let key = recipe.stock.rawValue
        let curveBytes = 4096 * 3 * MemoryLayout<Float>.size
        if recipe.process == .densityGrain {
            guard let library = Self.densities, let sigma = library.deviation[key], sigma.count == curveBytes else {
                throw CameraPhotoError.processing
            }
            deviation = sigma
            if !recipe.hasLegacyGoldLayers {
                guard let pair = library.stocks[key] else { throw CameraPhotoError.processing }
                if recipe.stock == .triX400 {
                    guard pair.develop.count == curveBytes, pair.print.count == curveBytes else {
                        throw CameraPhotoError.processing
                    }
                    development = .density(.silver(pair.develop))
                    printTransform = .silver(pair.print)
                } else {
                    development = .density(.cube(try FilmCube(rgb16: pair.develop, output: .linear, process: recipe.process)))
                    printTransform = .cube(try FilmCube(rgb16: pair.print, output: .encodedPrint, process: recipe.process,
                                                         side: library.printDimension))
                }
                return
            }
        } else {
            deviation = nil
        }
        if recipe.hasLegacyGoldLayers {
            let profile = try FilmNegativeResponse.gold200(process: recipe.process)
            development = .negative(profile.negative)
            printTransform = .cube(profile.paper)
            return
        }
        guard let library = Self.library, let rgb = library.tables[key],
              let grain = library.grain[key], grain.count == curveBytes else {
            throw CameraPhotoError.processing
        }
        development = .combined(grain: grain)
        printTransform = .cube(try FilmCube(rgb16: rgb, output: .encodedPrint, process: recipe.process))
    }

    /// Only V4 stores uncompressed print/scan light. Historical tables
    /// interpolate in display code and need the matching inverse transfer.
    func linearPrint(_ input: CIImage, contextSpace: CGColorSpace) throws -> CIImage {
        let result = try printTransform.apply(input, contextSpace: contextSpace)
        if case .spectral = development { return result }
        return result.applyingFilter("CISRGBToneCurveToLinear")
    }

    /// V1/V2 overlays and archived reference checks use the original codes.
    func encodedPrint(_ input: CIImage, contextSpace: CGColorSpace = CameraColor.working) throws -> CIImage {
        try printTransform.apply(input, contextSpace: contextSpace)
    }
}
#endif
