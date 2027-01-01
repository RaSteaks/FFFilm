#if os(iOS)
import CoreImage
import Metal

/// One chooser job freezes a single gate. The 13 comparisons share its
/// downsampled input, never the live finder's current stock or exposure.
actor StockThumbnails {
    private let renderer = FilmPhotoRenderer()
    private static let commands = MTLCreateSystemDefaultDevice()?.makeCommandQueue()
    private static let context: CIContext = {
        let options: [CIContextOption: Any] = [.workingColorSpace: CameraColor.working,
                                                .workingFormat: CIFormat.RGBAh, .cacheIntermediates: false]
        guard let commands else { return CIContext(options: options) }
        return CIContext(mtlCommandQueue: commands, options: options)
    }()
    private let recipe: PhotoRecipe
    private var source: CIImage
    private var prepared = false
    // Long exposures can feed different amounts of light to the same
    // reflection profile. Only share fields with the same effective exposure.
    private struct ReflectionKey: Hashable {
        let profile: FilmHalation.Profile
        let loss: Double
    }
    private var reflections: [ReflectionKey: FilmHalation] = [:]

    init(source: CIImage, recipe: PhotoRecipe) {
        self.source = source
        self.recipe = recipe
    }

    // Four independent 420px-square RGBA8 targets cost at most 2.7 MiB.
    // Submit each batch once. Translating lazy CI graphs into a shared strip
    // can otherwise shift the sampling of high-contrast edges between cells.
    static let batchSize = 4

    func thumbnails(_ stocks: ArraySlice<FilmStock>) throws -> [FilmStock: CGImage] {
        try Task.checkCancellation()
        guard !stocks.isEmpty else { return [:] }
        return try autoreleasepool {
            try prepareSource()
            let width = Int(source.extent.width), height = Int(source.extent.height)
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm,
                                                                       width: width, height: height, mipmapped: false)
            descriptor.storageMode = .shared
            descriptor.usage = [.renderTarget, .shaderRead, .shaderWrite]
            guard let command = Self.commands?.makeCommandBuffer() else {
                return try individually(stocks)
            }
            var frames: [(FilmStock, MTLTexture)] = []
            for stock in stocks {
                try Task.checkCancellation()
                guard let texture = command.device.makeTexture(descriptor: descriptor) else {
                    return try individually(stocks)
                }
                let target = CIRenderDestination(mtlTexture: texture, commandBuffer: command)
                target.colorSpace = CameraColor.display
                target.isFlipped = true
                target.alphaMode = .premultiplied
                _ = try Self.context.startTask(toRender: printImage(stock), to: target)
                frames.append((stock, texture))
            }
            try Task.checkCancellation()
            command.commit()
            // Only this thumbnail actor waits. Never block the UI or capture
            // queue, and never return a partially completed command buffer.
            command.waitUntilCompleted()
            guard command.status == .completed else { throw CameraPhotoError.processing }
            var images: [FilmStock: CGImage] = [:]
            for (stock, texture) in frames {
                try Task.checkCancellation()
                var data = Data(count: width * height * 4)
                data.withUnsafeMutableBytes { bytes in
                    texture.getBytes(bytes.baseAddress!, bytesPerRow: width * 4,
                                     from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
                }
                guard let provider = CGDataProvider(data: data as CFData) else { throw CameraPhotoError.processing }
                images[stock] = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                    bytesPerRow: width * 4, space: CameraColor.display,
                    bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                    provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
            }
            return images
        }
    }

    private func individually(_ stocks: ArraySlice<FilmStock>) throws -> [FilmStock: CGImage] {
        var images: [FilmStock: CGImage] = [:]
        for stock in stocks {
            try Task.checkCancellation()
            let image = try printImage(stock)
            images[stock] = Self.context.createCGImage(image, from: image.extent, format: .RGBA8, colorSpace: CameraColor.display)
        }
        return images
    }

    private func prepareSource() throws {
        guard !prepared else { return }
        let small = try renderer.framedLight(source, recipe: recipe, longEdge: 420)
        // Freeze the signed working components once. Keep the numerical
        // working space unchanged and defer stock-specific adaptation.
        guard let pixels = Self.context.createCGImage(small, from: small.extent, format: .RGBAh,
                                                      colorSpace: CameraColor.working) else {
            throw CameraPhotoError.processing
        }
        source = CIImage(cgImage: pixels, options: [.colorSpace: NSNull()])
        prepared = true
    }

    private func printImage(_ stock: FilmStock) throws -> CIImage {
        var selected = recipe
        selected.stock = stock
        // Compare each alternative against the same ungraded finder sample.
        // The currently loaded LUT must never leak onto the stock thumbnails.
        selected.lut = nil
        if let exposure = recipe.filmExposure {
            let effective = FilmReciprocity(stock: stock).effective(exposure.seconds)
            selected.filmExposure?.reciprocityLoss = log2(exposure.seconds / effective)
        }
        let size = source.extent.size
        let clipped = recipe.signal == .photo
        return try renderer.develop(filmLight: source, recipe: selected, quality: .normal, frameSize: size,
                                    clippedHighlights: clipped) { [self] light in
            // Only a legacy Log-coordinate recipe enters this closure.
            // V4 shares the linear input, never a different stock's layers.
            let profile = FilmHalation.Profile(selected)
            let key = ReflectionKey(profile: profile, loss: selected.filmExposure?.loss ?? 0)
            if let field = reflections[key] { return field }
            let field = FilmHalation(light: light, profile: profile, shortSide: min(size.width, size.height),
                                     quality: .normal, clippedHighlights: clipped, reusable: true)
            reflections[key] = field
            return field
        }
    }

    func thumbnail(for item: CameraLUT, file: URL) throws -> CGImage {
        try Task.checkCancellation()
        try prepareSource()
        var selected = recipe
        if selected.sceneLUT?.id != item.id { selected.lut = try item.loaded(from: file) }
        let image = try renderer.develop(filmLight: source, recipe: selected, quality: .normal,
                                         frameSize: source.extent.size, clippedHighlights: false)
        guard let thumb = Self.context.createCGImage(image, from: image.extent, format: .RGBA8,
                                                    colorSpace: CameraColor.display) else {
            throw CameraPhotoError.processing
        }
        return thumb
    }
}
#endif
