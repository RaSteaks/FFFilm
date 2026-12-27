#if os(iOS)
import CoreImage
import simd

/// A sparse, scene-relative bridge between the ISP's SDR finder and a
/// separately exposed still. Never meter the film print or its black rails.
nonisolated struct CameraExposureReference: Codable, Equatable, Sendable {
    private static let side = 16
    private let levels: [Float]

    init(image: CIImage, recipe: PhotoRecipe, context: CIContext) throws {
        let extent = image.extent
        let crop = recipe.aspect.crop(in: extent.size, portrait: recipe.portrait,
                                      sharedAspect: recipe.sharedAspect, zoom: recipe.cropZoom)
            .offsetBy(dx: extent.minX, dy: extent.minY)
        guard !crop.isEmpty, !crop.isInfinite else { throw CameraPhotoError.processing }
        // Both images are upright and unmirrored here. Resolve the attached
        // profile before reduction so a small lamp does not dominate a cell
        // differently on a gamma-encoded preview and a linear RAW source.
        let size = CGFloat(Self.side)
        let grid = image.cropped(to: crop).transformed(by: .init(translationX: -crop.minX, y: -crop.minY))
            .insertingIntermediate(cache: false).clampedToExtent()
            .transformed(by: .init(scaleX: size / crop.width, y: size / crop.height), highQualityDownsample: true)
        var pixels = [SIMD4<Float>](repeating: .zero, count: Self.side * Self.side)
        try pixels.withUnsafeMutableBytes { bytes in
            try NegativePixels.renderBitmap(grid, context: context, toBitmap: bytes.baseAddress!,
                                            rowBytes: Self.side * MemoryLayout<SIMD4<Float>>.stride,
                                            bounds: CGRect(x: 0, y: 0, width: size, height: size),
                                            format: .RGBAf, colorSpace: CameraColor.working)
        }
        let y = SIMD4(SIMD3<Float>(CameraColor.rec2020ToXYZ.transpose[1]), 0)
        levels = pixels.map {
            let value = simd_dot($0, y)
            return value.isFinite ? value : 0
        }
    }

    /// Estimate one common exposure and, only when the scene spans enough
    /// stops, the difference in midtone contrast. Each cell votes once.
    /// The same gain goes to all colour channels, before glass and emulsion.
    func matching(_ still: Self, to image: CIImage) throws -> CIImage {
        guard levels.count == Self.side * Self.side, still.levels.count == levels.count else { return image }
        var pairs: [(ev: Float, delta: Float)] = []
        for (target, source) in zip(levels, still.levels) {
            // Neither the SDR clipping plateau nor the RAW black floor
            // measures the ratio. Allow for several stops of missing gain.
            guard target > 0.008, target < 0.9, source > 0.0005, source < 1 else { continue }
            let delta = log2(target / source)
            if abs(delta) <= 5 { pairs.append((log2(source), delta)) }
        }
        guard pairs.count >= levels.count / 12 else { return image }
        func median(_ values: [Float]) -> Float {
            let sorted = values.sorted()
            return (sorted[(sorted.count - 1) / 2] + sorted[sorted.count / 2]) * 0.5
        }
        pairs.sort { $0.ev < $1.ev }
        let dark = pairs.prefix(pairs.count / 3), bright = pairs.suffix(pairs.count / 3)
        let low = median(dark.map(\.ev)), high = median(bright.map(\.ev))
        var slope: Float = 0
        if high - low >= 1 {
            let change = median(bright.map(\.delta)) - median(dark.map(\.delta))
            if abs(change) > 0.12 { slope = min(0.35, max(-0.6, change / (high - low))) }
        }
        let span = max(0.01, high - low)
        let offsets = pairs.map { $0.delta - slope * min(span, max(0, $0.ev - low)) }
        let base = median(offsets)
        // A pan or a moving foreground can invalidate the correspondence.
        // Require agreement over most of the useful frame, not just its mean.
        guard offsets.filter({ abs($0 - base) <= 0.7 }).count * 3 >= pairs.count * 2 else { return image }
        let end = base + slope * span
        guard max(abs(base), abs(end)) >= 0.08 else { return image }
        let parameters = CIVector(x: CGFloat(low), y: CGFloat(span), z: CGFloat(base), w: CGFloat(slope))
        let kernel = try FilmKernels.shared.get().matchExposure
        guard let result = kernel.apply(extent: image.extent, arguments: [image, parameters]) else {
            throw CameraPhotoError.processing
        }
        return result.settingProperties(image.properties)
    }
}
#endif
