#if os(iOS)
import CoreImage
import Foundation

nonisolated struct FilmKernels: Sendable {
    static let shared = Result { try FilmKernels() }
    let bounceGrid, bounceX, bounceY: CIKernel
    let reflected: CIColorKernel
    let lookup, appleLogLook, logOutput, rgbOutput, view: CIKernel
    let pattern, expose, adaptiveExposure, mixedExposure: CIKernel
    let develop, matchExposure, finderSceneLight, layerLog: CIColorKernel

    private init() throws {
        guard let url = Bundle.main.url(forResource: "default", withExtension: "metallib") else {
            throw CameraPhotoError.processing
        }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        bounceGrid = try CIKernel(functionName: "filmBounceGrid", fromMetalLibraryData: data, outputPixelFormat: .RGBAh)
        bounceX = try CIKernel(functionName: "filmBounceX", fromMetalLibraryData: data, outputPixelFormat: .RGBAh)
        bounceY = try CIKernel(functionName: "filmBounceY", fromMetalLibraryData: data, outputPixelFormat: .RGBAh)
        reflected = try CIColorKernel(functionName: "filmReflectedLight", fromMetalLibraryData: data)
        lookup = try CIKernel(functionName: "filmLookup", fromMetalLibraryData: data)
        appleLogLook = try CIKernel(functionName: "filmAppleLogLook", fromMetalLibraryData: data)
        logOutput = try CIKernel(functionName: "filmLogOutput", fromMetalLibraryData: data)
        rgbOutput = try CIKernel(functionName: "filmRGBOutput", fromMetalLibraryData: data)
        expose = try CIKernel(functionName: "filmExpose", fromMetalLibraryData: data, outputPixelFormat: .RGBAh)
        adaptiveExposure = try CIKernel(functionName: "filmAdaptiveExposure", fromMetalLibraryData: data,
                                       outputPixelFormat: .RGBAh)
        mixedExposure = try CIKernel(functionName: "filmMixedExposure", fromMetalLibraryData: data,
                                    outputPixelFormat: .RGBAh)
        layerLog = try CIColorKernel(functionName: "filmLayerLog", fromMetalLibraryData: data)
        view = try CIKernel(functionName: "filmView", fromMetalLibraryData: data)
        // Preserve signed grain if Core Image needs an intermediate.
        pattern = try CIKernel(functionName: "grainField", fromMetalLibraryData: data, outputPixelFormat: .RGBAh)
        develop = try CIColorKernel(functionName: "developGrain", fromMetalLibraryData: data)
        matchExposure = try CIColorKernel(functionName: "matchExposure", fromMetalLibraryData: data)
        finderSceneLight = try CIColorKernel(functionName: "finderSceneLight", fromMetalLibraryData: data)
    }
}

/// One shared film texture, already integrated over a range of pixel areas.
/// No scene data, renderer, or per-exposure image is retained here.
nonisolated struct GrainField: Sendable {
    static let shared = Result { try GrainField() }

    private struct Library: Decodable {
        struct Sample: Decodable {
            let footprint, amplitude, rms: CGFloat
            let side: Int
            let rgba: Data
        }
        let version: Int
        let levels: [Sample]
    }

    private struct Level {
        let footprint, amplitude, rms: CGFloat
        let tile: CIImage
    }

    private let levels: [Level]
    private let kernels: FilmKernels

    private init() throws {
        kernels = try FilmKernels.shared.get()
        guard let resource = Bundle.main.url(forResource: "GrainField", withExtension: "plist") else {
            throw CameraPhotoError.processing
        }
        let library = try PropertyListDecoder().decode(Library.self, from: Data(contentsOf: resource, options: .mappedIfSafe))
        let samples = library.levels
        guard library.version == 1, samples.count >= 2, samples.first?.footprint == 0,
              samples.first?.side == 512,
              zip(samples, samples.dropFirst()).allSatisfy({ $0.footprint < $1.footprint }) else {
            throw CameraPhotoError.processing
        }
        levels = try samples.map { sample in
            guard (2...512).contains(sample.side), sample.footprint.isFinite,
                  sample.rms.isFinite, sample.rms > 0, sample.amplitude.isFinite, sample.amplitude > 0 else {
                throw CameraPhotoError.processing
            }
            let size = sample.side + 2  // Bilinear wrap guards.
            guard sample.rgba.count == size * size * 4 else { throw CameraPhotoError.processing }
            let tile = CIImage(bitmapData: sample.rgba, bytesPerRow: size * 4, size: CGSize(width: size, height: size),
                               format: .RGBA8, colorSpace: nil)
            return Level(footprint: sample.footprint, amplitude: sample.amplitude, rms: sample.rms, tile: tile)
        }
    }

    /// The gate is in full image coordinates. A stripe changes only extent.
    /// Use the original aspect on both axes. Even a fraction of a pixel
    /// lost on the short side shifts the far ends of a long scan.
    func noise(stock: FilmStock, seed: UInt32, gate: CGRect, aspect: CGFloat, extent: CGRect) throws -> CIImage {
        let reference = FilmStock.gold200.texture
        let pitch = 6 * stock.texture.size / reference.size
        let footprint = 24_000 / min(gate.width, gate.height) / pitch
        let (fine, coarse, weight) = levels(for: footprint)
        let (a, b, t) = levels(for: (24_000.0 / 2688) / pitch)
        // Match the deviation curves at 8.93 µm per pixel. The prefiltered
        // samples already contain the attenuation at every other scale.
        let referenceRMS = a.rms + t * (b.rms - a.rms)
        let gain = stock.texture.grain / reference.grain * min(1, coarse.footprint / footprint) / referenceRMS
        let gainsAndSeed = CIVector(x: gain * (1 - weight) * fine.amplitude, y: gain * weight * coarse.amplitude,
                                    z: CGFloat(seed & 65535), w: CGFloat(seed >> 16))

        let periods = 24_000 / (pitch * 512)
        let sx = periods * max(1, aspect) / gate.width
        let sy = periods * max(1, 1 / aspect) / gate.height
        let phase = seed &* 0x9E37_79B9
        let coordinates = CIVector(x: sx, y: sy,
                                   z: CGFloat(phase & 65535) / 65536 - gate.midX * sx,
                                   w: CGFloat(phase >> 16) / 65536 - gate.midY * sy)
        let regions = [fine.tile.extent, coarse.tile.extent]
        guard let image = kernels.pattern.apply(extent: extent, roiCallback: { index, _ in regions[Int(index)] },
                                               arguments: [fine.tile, coarse.tile, coordinates, gainsAndSeed]) else {
            throw CameraPhotoError.processing
        }
        if stock != .triX400 { return image }
        let silver = CIVector(x: 0, y: 1, z: 0, w: 0)
        return image.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": silver, "inputGVector": silver, "inputBVector": silver
        ])
    }

    private func levels(for width: CGFloat) -> (Level, Level, CGFloat) {
        let hi = levels.dropFirst().firstIndex { $0.footprint >= width } ?? levels.count - 1
        let a = levels[hi - 1], b = levels[hi]
        // Near a point sample the box filter changes quadratically in
        // width. At larger scales the RMS of an area average falls roughly
        // as 1/width. Interpolating there avoids a boost between mip levels.
        if a.footprint == 0 {
            let scale = width / b.footprint
            return (a, b, scale * scale)
        }
        let fraction = (1 - a.footprint / width) / (1 - a.footprint / b.footprint)
        return (a, b, min(1, fraction))
    }

    func apply(to dyes: CIImage, noise: CIImage, deviation: Data, contextSpace: CGColorSpace) throws -> CIImage {
        let sigma = dyes.applyingFilter("CIColorCurves", parameters: [
            "inputColorSpace": contextSpace, "inputCurvesDomain": CameraColor.curvesDomain,
            "inputCurvesData": deviation
        ])
        guard let result = kernels.develop.apply(extent: dyes.extent, arguments: [dyes, noise, sigma]) else {
            throw CameraPhotoError.processing
        }
        return result
    }
}
#endif
