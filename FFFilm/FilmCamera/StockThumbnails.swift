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
    private var reflections: [FilmHalation.Profile: FilmHalation] = [:]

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
        // Freeze the signed Apple Gamut components once. Keep the numerical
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
        let profile = FilmHalation.Profile(selected)
        let size = source.extent.size
        let clipped = recipe.signal == .photo
        return try renderer.develop(appleLight: source, recipe: selected, quality: .normal, frameSize: size,
                                    clippedHighlights: clipped) { [self] light in
            // Stocks driven by Log coordinates share an Apple Gamut reflection
            // field. Layer-specific light transport stays inside develop().
            if let field = reflections[profile] { return field }
            let field = FilmHalation(light: light, profile: profile, shortSide: min(size.width, size.height),
                                     quality: .normal, clippedHighlights: clipped, reusable: true)
            reflections[profile] = field
            return field
        }
    }
}
#endif
