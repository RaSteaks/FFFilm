import CoreImage
import CoreImage.CIFilterBuiltins
import ImageIO
import UniformTypeIdentifiers
#if os(iOS)
import os
#endif

/// Kept platform-neutral for pixel/codec regression tests; only the iOS UI exposes it.
nonisolated enum NegativeFormat: String, CaseIterable, Identifiable, Sendable {
    case tiff, png, jpg
    var id: Self { self }
    var title: String { rawValue.uppercased() }
}

nonisolated struct NegativeFailure: LocalizedError, Sendable {
    let key: String
    // Renderer errors may be read off the main actor; resolve the persisted app preference.
    var errorDescription: String? {
        AppLanguage.initial().bundle.localizedString(forKey: key, value: nil, table: nil)
    }
}

nonisolated struct NegativeBase: Sendable, Equatable {
    let red: Float, green: Float, blue: Float
    let uneven: Bool
}

/// Common statistics for a nonempty, unclipped linear-light patch. The
/// desktop detector rejects unstable patches. Manual inversion warns instead.
nonisolated struct FilmBaseStatistics {
    let median: Double
    let noise: Double
    let spread: Double

    init(sorted values: [Double]) {
        let center = values[values.count / 2]
        let deviations = values.map { abs($0 - center) }.sorted()
        median = center
        noise = max(0.0001, deviations[deviations.count / 2] * 1.4826)
        spread = values[values.count * 9 / 10] - values[values.count / 10]
    }
}

nonisolated enum FilmPreviewInput: String, CaseIterable, Sendable {
    case colorNegative, monochromeNegative, slide, scene

    var localizationKey: String { "negative.inputType." + rawValue }
    var requiresBase: Bool { self == .colorNegative || self == .monochromeNegative }

    func exportContent(base: NegativeBase?) -> FilmExportContent? {
        switch self {
        case .slide: return .original
        case .scene: return nil
        case .colorNegative, .monochromeNegative:
            return base.map { .positive($0, monochrome: self == .monochromeNegative) }
        }
    }
}

/// Captures the exact image operation when export starts, independent of the viewing controls.
nonisolated enum FilmExportContent: Sendable {
    case original
    case positive(NegativeBase, monochrome: Bool = false)
}

/// Freeze the selected style before awaiting a file operation or Photos permission.
nonisolated enum NegativeExportStyle: Sendable {
    case standard
    #if os(iOS)
    case sourceSignal
    case film(CameraFilmLook, strength: Double)
    #endif
}

/// A source owns a private file copy until every preview/export job releases it.
nonisolated final class NegativeAsset: @unchecked Sendable {
    let image: CIImage
    // Live camera sources stay in native pixel buffers; only files/sampling need a bitmap.
    let preview: CGImage?
    let width: Int, height: Int
    let assumesSRGB: Bool
    let sourceName: String?
    let fileURL: URL?
    let filePixels: NegativeFilePixels?
    #if os(iOS)
    let lightSurvey: FileLightSurvey?
    #endif
    init(image: CIImage, preview: CGImage? = nil, assumesSRGB: Bool = false, fileURL: URL? = nil, filePixels: NegativeFilePixels? = nil, sourceName: String? = nil) {
        self.image = image; self.preview = preview
        width = Int(image.extent.width); height = Int(image.extent.height)
        self.assumesSRGB = assumesSRGB; self.fileURL = fileURL; self.filePixels = filePixels; self.sourceName = sourceName
        #if os(iOS)
        lightSurvey = preview.map(FileLightSurvey.init)
        #endif
    }
    func region(_ rect: CGRect) -> CIImage {
        filePixels?.region(rect) ?? image.cropped(to: rect)
    }
    deinit { if let fileURL { try? FileManager.default.removeItem(at: fileURL) } }
}

/// Crop the ImageIO image before giving pixels to CI, so a small request does not
/// upload the entire scan as a GPU texture. The decoder itself may cache CPU pixels.
nonisolated final class NegativeFilePixels: @unchecked Sendable {
    let cg: CGImage
    let space: CGColorSpace
    let transform: CGAffineTransform
    let image: CIImage
    private let decode: ((CGImage) -> CIImage)?
    // Only verified FFFilm camera TIFFs supply this linear-light decoder.
    var isSceneReferred: Bool { decode != nil }
    init(cg: CGImage, space: CGColorSpace, orientation: Int32, decode: ((CGImage) -> CIImage)? = nil) {
        self.decode = decode
        self.cg = cg; self.space = space
        let raw = decode?(cg) ?? CIImage(cgImage: cg, options: [.colorSpace: space])
        let rotation = raw.orientationTransform(forExifOrientation: orientation)
        let oriented = raw.transformed(by: rotation)
        let translation = CGAffineTransform(translationX: -oriented.extent.minX, y: -oriented.extent.minY)
        transform = rotation.concatenating(translation)
        image = raw.transformed(by: transform)
    }
    func region(_ rect: CGRect) -> CIImage {
        let rawRect = rect.applying(transform.inverted()).integral.intersection(CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        let topRect = CGRect(x: rawRect.minX, y: CGFloat(cg.height) - rawRect.maxY, width: rawRect.width, height: rawRect.height)
        guard let crop = cg.cropping(to: topRect) else { return CIImage.empty() }
        return (decode?(crop) ?? CIImage(cgImage: crop, options: [.colorSpace: space]))
            .transformed(by: CGAffineTransform(translationX: rawRect.minX, y: rawRect.minY))
            .transformed(by: transform).cropped(to: rect)
    }
    /// Display bitmaps stay inside the remaining process memory budget; when a zoom
    /// demands more than the budget affords, the limit drops to what fits instead of
    /// failing the preview. Preview downsampling is a display optimization only.
    static func affordableLimit(wanted: CGFloat, extent: CGRect) -> CGFloat {
        #if os(iOS) && !targetEnvironment(simulator)
        // Convert before subtracting: the OS reports an unsigned byte count.
        let budget = max(0, CGFloat(os_proc_available_memory()) - 96 * 1024 * 1024)
        guard budget > 0, extent.width > 0, extent.height > 0 else { return 1800 }
        // RGBAh output costs eight bytes per pixel; solve for the affordable long side.
        return min(wanted, max(1800, sqrt(budget / 8 / (extent.width * extent.height))
            * max(extent.width, extent.height)))
        #else
        return wanted
        #endif
    }

    func preview(base: NegativeBase? = nil, monochrome: Bool = false, context: CIContext, limit: CGFloat = 1800) throws -> CGImage {
        let scale = min(1, Self.affordableLimit(wanted: limit, extent: image.extent)
            / max(image.extent.width, image.extent.height))
        let width = max(1, Int((image.extent.width * scale).rounded()))
        let height = max(1, Int((image.extent.height * scale).rounded()))
        let sx = CGFloat(width) / image.extent.width, sy = CGFloat(height) / image.extent.height
        let rowBytes = width * 8
        // Bound work by the source footprint before signal decoding or inversion.
        // Normal files need fewer synchronous readbacks. An 85 MP scan at
        // fit-to-screen scale retains the existing 64-row low-memory path.
        let sourceRows = 3_145_728 / image.extent.width
        let stripeRows = min(512, max(64, Int(sourceRows * sy / 64) * 64))
        var data = Data(count: rowBytes * height)
        try data.withUnsafeMutableBytes { bytes in
            for start in stride(from: 0, to: height, by: stripeRows) {
                try Task.checkCancellation()
                let rows = min(stripeRows, height - start)
                let target = CGRect(x: 0, y: height - start - rows, width: width, height: rows)
                // Include source neighbors for the reduction filter at stripe boundaries.
                let sourceRect = target.applying(CGAffineTransform(scaleX: 1 / sx, y: 1 / sy))
                    .insetBy(dx: -2 / sx, dy: -2 / sy).integral.intersection(image.extent)
                try autoreleasepool {
                    let tile = region(sourceRect)
                    let display = NegativePixels.displayInput(tile, base: base, monochrome: monochrome,
                                                              sx: sx, sy: sy, sceneReferred: isSceneReferred)
                    try NegativePixels.renderBitmap(display,
                                   context: context, toBitmap: bytes.baseAddress!.advanced(by: start * rowBytes), rowBytes: rowBytes,
                                   bounds: target, format: .RGBAh, colorSpace: NegativePixels.linear)
                }
            }
        }
        guard let provider = CGDataProvider(data: data as CFData),
              let result = CGImage(width: width, height: height, bitsPerComponent: 16, bitsPerPixel: 64,
                                   bytesPerRow: rowBytes, space: NegativePixels.linear,
                                   bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
                                    .union([.floatComponents, .byteOrder16Little]),
                                   provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else {
            throw NegativeFailure(key: "negative.error.render")
        }
        return result
    }
}

nonisolated enum NegativePixels {
    /// Finish each stripe before its caller reads, flushes or releases the backing memory.
    /// Unlike render(toBitmap:), render tasks report both submission and execution errors.
    static func renderBitmap(_ image: CIImage, context: CIContext, toBitmap memory: UnsafeMutableRawPointer,
                             rowBytes: Int, bounds: CGRect, format: CIFormat, colorSpace: CGColorSpace) throws {
        let destination = CIRenderDestination(bitmapData: memory, width: Int(bounds.width),
                                              height: Int(bounds.height), bytesPerRow: rowBytes, format: format)
        destination.colorSpace = colorSpace
        destination.alphaMode = .premultiplied
        // CGImage providers consume top-first rows, including within each individual stripe.
        destination.isFlipped = true
        do {
            let task = try context.startTask(toRender: image, from: bounds, to: destination, at: .zero)
            _ = try task.waitUntilCompleted()
        } catch {
            throw NegativeFailure(key: "negative.error.render")
        }
    }

    static let linear = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
    static let display = CGColorSpace(name: CGColorSpace.sRGB)!
    static func context() -> CIContext {
        CIContext(options: [.workingColorSpace: linear, .workingFormat: CIFormat.RGBAf, .cacheIntermediates: false])
    }

    /// Normalize the sampled base before inversion. No film look participates in calibration.
    static func normalizedTransmission(_ image: CIImage, base: NegativeBase, monochrome: Bool) -> CIImage {
        let red = 1 / CGFloat(max(base.red, 0.000001))
        let green = 1 / CGFloat(max(base.green, 0.000001))
        let blue = 1 / CGFloat(max(base.blue, 0.000001))
        // Rec.709 luminance of base-normalized linear RGB gives one transmission value
        // for silver B&W film. Replicate it in all channels before the shared inversion.
        let gray = monochrome ? CIVector(x: 0.2126 * red, y: 0.7152 * green, z: 0.0722 * blue, w: 0) : nil
        return image.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": gray ?? CIVector(x: red, y: 0, z: 0, w: 0),
            "inputGVector": gray ?? CIVector(x: 0, y: green, z: 0, w: 0),
            "inputBVector": gray ?? CIVector(x: 0, y: 0, z: blue, w: 0)
        ]).applyingFilter("CIColorClamp", parameters: [
            "inputMinComponents": CIVector(x: 0, y: 0, z: 0, w: 0),
            "inputMaxComponents": CIVector(x: 1, y: 1, z: 1, w: 1)
        ])
    }

    /// RGB normalization happens in linear light, inversion in encoded sRGB.
    static func positive(_ image: CIImage, base: NegativeBase, monochrome: Bool = false) -> CIImage {
        let normalized = normalizedTransmission(image, base: base, monochrome: monochrome)
        let inverted = normalized.applyingFilter("CILinearToSRGBToneCurve")
            .applyingFilter("CIColorInvert").applyingFilter("CISRGBToneCurveToLinear")
        // Opaque camera planes need no background. Transparent file edges still print white.
        if image.isOpaque { return inverted.cropped(to: image.extent) }
        return inverted.composited(over: CIImage(color: .white).cropped(to: image.extent))
            .cropped(to: image.extent)
    }

    static func displayInput(_ image: CIImage, base: NegativeBase?, monochrome: Bool,
                             sx: CGFloat, sy: CGFloat, sceneReferred: Bool = false) -> CIImage {
        let converted = base.map { positive(image, base: $0, monochrome: monochrome) } ?? image
        guard sx != 1 || sy != 1 else { return converted }
        // CI may fuse this resize into the source sampler. Resolve a tagged
        // TIFF's Log/HLG decoding or a negative's inversion at native pixels
        // so interpolation averages linear light within each requested tile.
        let pixels = sceneReferred || base != nil ? converted.insertingIntermediate(cache: false) : converted
        return pixels.transformed(by: CGAffineTransform(scaleX: sx, y: sy))
    }

    static func preview(_ image: CIImage, base: NegativeBase? = nil, monochrome: Bool = false, context: CIContext,
                        limit: CGFloat = 1800, sceneReferred: Bool = false) throws -> CGImage {
        let scale = min(1, limit / max(image.extent.width, image.extent.height))
        let small = displayInput(image, base: base, monochrome: monochrome, sx: scale, sy: scale, sceneReferred: sceneReferred)
        guard let result = context.createCGImage(small, from: small.extent.integral, format: .RGBAh, colorSpace: linear) else {
            throw NegativeFailure(key: "negative.error.render")
        }
        return result
    }

    /// UI coordinates are top-left normalized; CI coordinates are bottom-left pixels.
    static func sampleRect(point: CGPoint, extent: CGRect) -> CGRect? {
        guard point.x.isFinite, point.y.isFinite, (0...1).contains(point.x), (0...1).contains(point.y) else { return nil }
        let side = max(8, min(extent.width, extent.height) * 0.01).rounded(.up)
        let x = extent.minX + point.x * extent.width - side / 2
        let y = extent.minY + (1 - point.y) * extent.height - side / 2
        let rect = CGRect(x: x.rounded(), y: y.rounded(), width: side, height: side)
        return extent.contains(rect) ? rect : nil
    }

    static func sample(_ image: CIImage, point: CGPoint, context: CIContext, entireRegion: Bool = false) throws -> NegativeBase {
        guard let rect = entireRegion ? image.extent : sampleRect(point: point, extent: image.extent) else { throw NegativeFailure(key: "negative.error.sampleBounds") }
        // Only a small source-precision region is read back, never screenshot pixels.
        let region = image.cropped(to: rect)
        let scale = min(1, 128 / rect.width)
        let small = region.transformed(by: CGAffineTransform(translationX: -rect.minX, y: -rect.minY))
            .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let bounds = small.extent.integral
        let count = Int(bounds.width * bounds.height)
        var pixels = [Float](repeating: 0, count: count * 4)
        context.render(small, toBitmap: &pixels, rowBytes: Int(bounds.width) * 16, bounds: bounds, format: .RGBAf, colorSpace: linear)
        var colors: [SIMD3<Double>] = []
        colors.reserveCapacity(count)
        var clipped = 0
        for index in stride(from: 0, to: pixels.count, by: 4) {
            let alpha = pixels[index + 3]
            guard alpha > 0.99 else { continue }
            let color = SIMD3(pixels[index], pixels[index + 1], pixels[index + 2]) / alpha
            guard color.x.isFinite, color.y.isFinite, color.z.isFinite else { continue }
            if color.max() >= 0.995 || color.min() <= 0.00001 { clipped += 1 }
            colors.append(SIMD3<Double>(color))
        }
        guard colors.count >= 32, colors.count >= count * 3 / 4 else { throw NegativeFailure(key: "negative.error.sampleBounds") }
        // Compare against 2% before rounding: one speck in an 8×8 patch is only 1.56%.
        guard clipped * 50 < colors.count else { throw NegativeFailure(key: "negative.error.sampleClipped") }
        let stats = (0..<3).map { channel in FilmBaseStatistics(sorted: colors.map { $0[channel] }.sorted()) }
        // Discard dust/lettering as RGB triplets so the three channel means
        // describe the same physical pixels. Preserve the original spread warning.
        let clean = colors.filter { color in
            (0..<3).allSatisfy { abs(color[$0] - stats[$0].median) <= max(0.004, 4 * stats[$0].noise) }
        }
        let stable = clean.count >= 32 && clean.count * 4 >= colors.count * 3
        let selected = stable ? clean : colors
        var means = SIMD3<Float>()
        var uneven = !stable || clean.count * 10 < colors.count * 9
        for channel in 0..<3 {
            let sorted = selected.map { $0[channel] }.sorted(), trim = selected.count / 10
            let middle = sorted[trim..<(sorted.count - trim)]
            let mean = middle.reduce(0, +) / Double(middle.count)
            guard mean > 0.0001 else { throw NegativeFailure(key: "negative.error.sampleClipped") }
            uneven = uneven || stats[channel].spread / mean > 0.25
            means[channel] = Float(mean)
        }
        return NegativeBase(red: means[0], green: means[1], blue: means[2], uneven: uneven)
    }
}

/// Serial file work prevents concurrent full-resolution decoding and export jobs.
actor NegativeRenderer {
    #if os(iOS)
    private let film = FilmPhotoRenderer()
    #endif
    // Actor-isolated first use avoids GPU initialization on the caller's UI thread.
    private var renderContext: CIContext?
    private var context: CIContext {
        if let renderContext { return renderContext }
        let created = NegativePixels.context()
        renderContext = created
        return created
    }

    nonisolated static func copiedFile(_ url: URL) throws -> URL {
        let target = FileManager.default.temporaryDirectory.appendingPathComponent("negative-\(UUID().uuidString).\(url.pathExtension)")
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        do {
            // File-provider URLs may need materialization and coordinated access (for
            // example iCloud Drive). Copy under the read claim; never edit the source.
            var coordinationError: NSError?
            var copyError: Error?
            NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { source in
                do { try FileManager.default.copyItem(at: source, to: target) }
                catch { copyError = error }
            }
            if let coordinationError { throw coordinationError }
            if let copyError { throw copyError }
            return target
        } catch { try? FileManager.default.removeItem(at: target); throw error }
    }

    /// Reject a known-unaffordable decode before ImageIO allocates it. Available
    /// memory is a changing snapshot, so this is a guard, not a size guarantee.
    private func checkMemory(width: Int, height: Int, bytesPerPixel: Int) throws {
        let (pixels, overflow) = width.multipliedReportingOverflow(by: height)
        guard !overflow, pixels > 0, pixels < (Int.max - 64 * 1024 * 1024) / 12 else {
            throw NegativeFailure(key: "negative.error.size")
        }
        #if os(iOS) && !targetEnvironment(simulator)
        let estimated = pixels * bytesPerPixel + 64 * 1024 * 1024
        guard os_proc_available_memory() > estimated else { throw NegativeFailure(key: "negative.error.memory") }
        #endif
    }

    func load(_ url: URL) throws -> NegativeAsset {
        try Task.checkCancellation()
        return try load(owned: Self.copiedFile(url), sourceName: url.lastPathComponent)
    }

    /// Takes ownership immediately; failures and cancellation remove the copy,
    /// while a successful asset retains it until the asset is released.
    func load(owned: URL, sourceName: String? = nil) throws -> NegativeAsset {
        var committed = false
        defer { if !committed { try? FileManager.default.removeItem(at: owned) } }
        try Task.checkCancellation()
        guard let source = CGImageSourceCreateWithURL(owned as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let type = CGImageSourceGetType(source) as String?,
              [UTType.tiff.identifier, UTType.png.identifier, UTType.jpeg.identifier, UTType.heic.identifier, UTType.heif.identifier].contains(type),
              let metadata = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any],
              let width = metadata[kCGImagePropertyPixelWidth as String] as? Int,
              let height = metadata[kCGImagePropertyPixelHeight as String] as? Int, width > 0, height > 0 else {
            throw NegativeFailure(key: "negative.error.decode")
        }
        try checkMemory(width: width, height: height, bytesPerPixel: 0)
        if type == UTType.tiff.identifier && CGImageSourceGetCount(source) != 1 { throw NegativeFailure(key: "negative.error.pages") }
        let depth = metadata[kCGImagePropertyDepth as String] as? Int ?? 8
        guard type != UTType.tiff.identifier || depth == 8 || depth == 16 else { throw NegativeFailure(key: "negative.error.depth") }
        let model = metadata[kCGImagePropertyColorModel as String] as? String
        guard model == nil || model == kCGImagePropertyColorModelRGB as String || model == kCGImagePropertyColorModelGray as String else {
            throw NegativeFailure(key: "negative.error.depth")
        }
        // Lazy ImageIO/CI sources retain the file, not a second whole-file Data copy.
        // CI performs source-precision region sampling and stripe rendering for exports.
        // Decode into the shared raw provider below, without retaining another
        // decoder-side pixel cache. Request SDR for gain-map HEIF/JPEG inputs.
        guard let cg = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCache: false,
                kCGImageSourceDecodeRequest: kCGImageSourceDecodeToSDR] as CFDictionary) else {
            throw NegativeFailure(key: "negative.error.decode")
        }
        guard cg.bitsPerComponent == 8 || cg.bitsPerComponent == 16,
              type != UTType.tiff.identifier || !cg.bitmapInfo.contains(.floatComponents) else {
            throw NegativeFailure(key: "negative.error.depth")
        }
        let assumed = metadata[kCGImagePropertyProfileName as String] == nil
        // A custom ICC may have no profile-name metadata. Preserve the decoder's
        // calibrated space; only uncalibrated device RGB receives the sRGB fallback.
        let decodedSpace = cg.colorSpace ?? NegativePixels.display
        let space = CFEqual(decodedSpace, CGColorSpaceCreateDeviceRGB()) ? NegativePixels.display : decodedSpace
        let orientation = Int32(metadata[kCGImagePropertyOrientation as String] as? Int ?? 1)
        // ImageIO can re-run LZW/PackBits decoding for each cropped CGImage even
        // with caching enabled. An explicit raw provider shares one decoded buffer.
        let decoded: CGImage
        let tiff = metadata[kCGImagePropertyTIFFDictionary as String] as? [String: Any]
        if type == UTType.tiff.identifier, tiff?[kCGImagePropertyTIFFCompression as String] as? Int == 1,
           let mapped = MappedTIFF.image(at: owned, matching: cg, space: space) {
            decoded = mapped
        } else {
            try checkMemory(width: width, height: height, bytesPerPixel: 12)
            guard let bytes = cg.dataProvider?.data,
                  CFDataGetLength(bytes) >= cg.bytesPerRow * cg.height,
                  let provider = CGDataProvider(data: bytes),
                  let buffered = CGImage(width: cg.width, height: cg.height, bitsPerComponent: cg.bitsPerComponent,
                                        bitsPerPixel: cg.bitsPerPixel, bytesPerRow: cg.bytesPerRow,
                                        space: cg.colorSpace ?? space, bitmapInfo: cg.bitmapInfo, provider: provider,
                                        decode: cg.decode, shouldInterpolate: false, intent: cg.renderingIntent) else {
                throw NegativeFailure(key: "negative.error.decode")
            }
            decoded = buffered
        }
        try Task.checkCancellation()
        let decoder: ((CGImage) -> CIImage)?
        #if os(iOS)
        decoder = type == UTType.tiff.identifier && depth == 16 ? CameraColor.originalDecoder(tiff: tiff) : nil
        #else
        decoder = nil
        #endif
        let filePixels = NegativeFilePixels(cg: decoded, space: space, orientation: orientation, decode: decoder)
        let image = filePixels.image
        let preview = try filePixels.preview(context: context)
        try Task.checkCancellation()
        committed = true
        return NegativeAsset(image: image, preview: preview, assumesSRGB: assumed && decoder == nil, fileURL: owned, filePixels: filePixels, sourceName: sourceName)
    }

    func sample(_ asset: NegativeAsset, point: CGPoint) throws -> NegativeBase {
        try Task.checkCancellation()
        guard let rect = NegativePixels.sampleRect(point: point, extent: asset.image.extent) else { throw NegativeFailure(key: "negative.error.sampleBounds") }
        // Sample the source region at its native precision; crop-local center avoids a second coordinate transform.
        let crop = asset.region(rect).transformed(by: CGAffineTransform(translationX: -rect.minX, y: -rect.minY))
        return try NegativePixels.sample(crop, point: CGPoint(x: 0.5, y: 0.5), context: context, entireRegion: true)
    }

    /// A small source-resolution loupe also works for frozen GPU-only camera frames.
    func loupe(_ asset: NegativeAsset, point: CGPoint) throws -> CGImage {
        try Task.checkCancellation()
        let extent = asset.image.extent
        let side = min(extent.width, extent.height) * 0.12
        let rect = CGRect(x: extent.minX + point.x * extent.width - side / 2,
                          y: extent.minY + (1 - point.y) * extent.height - side / 2,
                          width: side, height: side).integral
        // Pad outside the source instead of shifting the loupe's center away from the crosshair.
        let crop = asset.region(rect.intersection(extent))
            .composited(over: CIImage(color: .black).cropped(to: rect)).cropped(to: rect)
        return try NegativePixels.preview(crop, context: context, limit: 360,
                                          sceneReferred: asset.filePixels?.isSceneReferred == true)
    }

    /// The original file preview at a zoom-demanded display tier; camera assets have no file pixels.
    func filePreview(_ asset: NegativeAsset, limit: CGFloat) throws -> CGImage {
        try Task.checkCancellation()
        guard let pixels = asset.filePixels else { throw NegativeFailure(key: "negative.error.render") }
        return try pixels.preview(context: context, limit: limit)
    }

    func render(_ asset: NegativeAsset, base: NegativeBase, monochrome: Bool = false, limit: CGFloat = 1800) throws -> CGImage {
        try Task.checkCancellation()
        if let pixels = asset.filePixels { return try pixels.preview(base: base, monochrome: monochrome, context: context, limit: limit) }
        // Camera snapshots follow the selected capture resolution in both comparison modes.
        return try NegativePixels.preview(asset.image, base: base, monochrome: monochrome, context: context, limit: CGFloat(max(asset.width, asset.height)))
    }

    func export(_ asset: NegativeAsset, content: FilmExportContent, format: NegativeFormat, name: String? = nil,
                style: NegativeExportStyle = .standard, progress: (@Sendable (Double) -> Void)? = nil) throws -> URL {
        try Task.checkCancellation()
        try checkMemory(width: asset.width, height: asset.height, bytesPerPixel: 4)
        let proposed = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        let stem = proposed.flatMap { $0.isEmpty ? nil : $0 } ?? asset.sourceName.map { URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent } ?? "Camera"
        // A single safe filename keeps the source association without borrowing the source's directory.
        let safe = String(stem.unicodeScalars.filter { !CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/:\\")).contains($0) }.prefix(42))
        var suffix: String
        let preserveAlpha: Bool
        let sceneReferred: Bool
        switch content {
        case .original:
            sceneReferred = asset.filePixels?.isSceneReferred == true
            suffix = sceneReferred ? "sdr" : "original"
            preserveAlpha = format != .jpg
        case .positive:
            suffix = "positive"; preserveAlpha = false
            sceneReferred = false
        }
        #if os(iOS)
        let padding: CGFloat
        let lightField: FilmLightField
        if case .sourceSignal = style {
            guard sceneReferred && format == .tiff else { throw NegativeFailure(key: "negative.error.export") }
            suffix = "signal"
            padding = 0
            lightField = .uniform
        } else if case .film(let look, let strength) = style, let stock = look.stock, strength > 0 {
            suffix = stock.rawValue
            let frameSize = asset.image.extent.size
            // All V4 colour stocks diffuse inhibitors across strip boundaries.
            let development = stock == .triX400 ? 0 : FilmNegativeResponse.padding(frameSize: frameSize)
            padding = FilmHalation.padding(stock: stock, frameSize: frameSize) + development
            switch content {
            case .original:
                lightField = try asset.lightSurvey?.field(base: nil, monochrome: false) ?? .uniform
            case .positive(let base, let monochrome):
                lightField = try asset.lightSurvey?.field(base: base, monochrome: monochrome) ?? .uniform
            }
        } else {
            padding = 0
            lightField = .uniform
        }
        #else
        let padding: CGFloat = 0
        #endif
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("\(safe)-\(suffix)-\(UUID().uuidString).\(format.rawValue)")
        do {
            #if os(iOS)
            if case .sourceSignal = style {
                guard let pixels = asset.filePixels, let source = asset.fileURL else {
                    throw NegativeFailure(key: "negative.error.export")
                }
                try CameraColor.exportSignal(pixels.cg, source: source, to: output)
                try Task.checkCancellation()
                progress?(1)
                return output
            }
            #endif
            // A disk-backed raster avoids allocating one giant output bitmap/GPU surface.
            // The image supplies the oriented extent; each stripe supplies its own source pixels.
            try NegativeRaster.write(asset.image, context: context, format: format, preserveAlpha: preserveAlpha, to: output, progress: progress) { rect in
                // Halation and development need neighbouring rows. Grain
                // and the output crop stay in full-frame coordinates.
                let sourceRect = padding > 0 ? rect.insetBy(dx: 0, dy: -padding).intersection(asset.image.extent) : rect
                let tile = asset.region(sourceRect)
                var positive: CIImage
                switch content {
                case .positive(let base, let monochrome):
                    positive = NegativePixels.positive(tile, base: base, monochrome: monochrome)
                case .original:
                    positive = tile
                }
                #if os(iOS)
                if case .film(let look, let strength) = style {
                    positive = try self.film.applyLook(look, to: positive, strength: strength, frameSize: asset.image.extent.size,
                                                       quality: .finalPhoto, sceneReferred: sceneReferred,
                                                       lightField: lightField)
                } else if sceneReferred {
                    positive = CameraColor.sdrImage(positive)
                }
                #endif
                // Composite only the finished image. Transparent slide edges
                // cannot light up adjacent pixels in the exposure simulation.
                let cropped = positive.cropped(to: rect)
                if format == .jpg && !cropped.isOpaque {
                    return cropped.composited(over: CIImage(color: .white).cropped(to: rect))
                }
                return cropped
            }
            try Task.checkCancellation()
            return output
        } catch {
            try? FileManager.default.removeItem(at: output)
            throw error
        }
    }
}
