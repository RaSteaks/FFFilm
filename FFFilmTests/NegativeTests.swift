import Testing
import CoreImage
import ImageIO
import UniformTypeIdentifiers
@testable import FFFilm

@Suite(.serialized)
struct NegativeTests {
    @Test func sourceLoupePadsEdgesWithoutMovingTheSampleCenter() async throws {
        let source = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 1000, height: 600))
        let loupe = try await NegativeRenderer().loupe(NegativeAsset(image: source), point: CGPoint(x: 0.01, y: 0.5))
        // A clipped crop would narrow the loupe and mislabel the sample with a centered crosshair.
        #expect(loupe.width == 72 && loupe.height == 72)
        let bytes = pixels(loupe)
        #expect(bytes[0] == 0 && bytes[3] == 255)
        let center = (36 * 72 + 36) * 4
        #expect(bytes[center] == 255 && bytes[center + 3] == 255)
    }

    @Test func checkedBitmapMatchesLegacyRendering() throws {
        let context = NegativePixels.context()
        let image = fixture(width: 72, height: 600)
            .transformed(by: CGAffineTransform(translationX: 13, y: 17))
        // Compare a non-origin stripe to catch vertical flips and destination placement changes.
        let bounds = CGRect(x: 13, y: 211, width: 72, height: 63)
        for format in [CIFormat.RGBA8, .RGBA16, .RGBAh] {
            let rowBytes = 72 * (format == .RGBA8 ? 4 : 8)
            let space = format == .RGBAh ? NegativePixels.linear : NegativePixels.display
            var expected = Data(count: rowBytes * 63)
            var actual = Data(count: rowBytes * 63)
            expected.withUnsafeMutableBytes { bytes in
                context.render(image, toBitmap: bytes.baseAddress!, rowBytes: rowBytes,
                               bounds: bounds, format: format, colorSpace: space)
            }
            try actual.withUnsafeMutableBytes { bytes in
                try NegativePixels.renderBitmap(image, context: context, toBitmap: bytes.baseAddress!,
                    rowBytes: rowBytes, bounds: bounds, format: format, colorSpace: space)
            }
            #expect(actual == expected)
        }
    }

    @Test func ownedImportRetainsOriginalCopyAndCleansUpFailures() async throws {
        let renderer = NegativeRenderer()
        let file = temporary()
        defer { try? FileManager.default.removeItem(at: file) }
        try NegativePixels.context().writeTIFFRepresentation(of: fixture(), to: file,
            format: .RGBA16, colorSpace: NegativePixels.display)
        // The asset must retain the transferred URL rather than create another copy.
        var asset: NegativeAsset? = try await renderer.load(owned: file)
        #expect(asset?.fileURL == file)
        #expect(FileManager.default.fileExists(atPath: file.path))
        asset = nil
        #expect(!FileManager.default.fileExists(atPath: file.path))

        let invalid = temporary()
        try Data("invalid image".utf8).write(to: invalid)
        do {
            _ = try await renderer.load(owned: invalid)
            Issue.record("Invalid import unexpectedly succeeded")
        } catch {
            #expect(!FileManager.default.fileExists(atPath: invalid.path))
        }

        let cancelled = temporary()
        try Data().write(to: cancelled)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await renderer.load(owned: cancelled)
        }
        do {
            _ = try await task.value
            Issue.record("Cancelled import unexpectedly succeeded")
        } catch is CancellationError {
            #expect(!FileManager.default.fileExists(atPath: cancelled.path))
        }
    }

    private func temporary(_ suffix: String = "tiff") -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("negative-test-\(UUID().uuidString).\(suffix)")
    }
    private func fixture(width: Int = 96, height: Int = 600) -> CIImage {
        let extent = CGRect(x: 0, y: 0, width: width, height: height)
        let bottom = CIImage(color: CIColor(red: 0.12, green: 0.08, blue: 0.04, alpha: 1, colorSpace: NegativePixels.linear)!).cropped(to: extent)
        let top = CIImage(color: CIColor(red: 0.6, green: 0.4, blue: 0.2, alpha: 1, colorSpace: NegativePixels.linear)!)
            .cropped(to: CGRect(x: 0, y: height / 2, width: width, height: height - height / 2))
        return top.composited(over: bottom).cropped(to: extent)
    }
    private func pixels(_ cg: CGImage) -> [UInt8] {
        let context = NegativePixels.context()
        var bytes = [UInt8](repeating: 0, count: cg.width * cg.height * 4)
        context.render(CIImage(cgImage: cg), toBitmap: &bytes, rowBytes: cg.width * 4,
                       bounds: CGRect(x: 0, y: 0, width: cg.width, height: cg.height), format: .RGBA8, colorSpace: NegativePixels.display)
        return bytes
    }

    @Test func sampleUsesSourceCoordinatesAndRejectsBadRegions() throws {
        let image = fixture(), context = NegativePixels.context()
        let base = try NegativePixels.sample(image, point: CGPoint(x: 0.5, y: 0.1), context: context)
        #expect(abs(base.red - 0.6) < 0.001)
        #expect(abs(base.green - 0.4) < 0.001)
        #expect(abs(base.blue - 0.2) < 0.001)
        #expect(!base.uneven)
        // A narrow, colored piece of lettering covers one column of the
        // eight-pixel sample. Keep the clean film color and flag the patch.
        let mark = CIImage(color: CIColor(red: 0.15, green: 0.24, blue: 0.44, alpha: 1, colorSpace: NegativePixels.linear)!)
            .cropped(to: CGRect(x: 46, y: 536, width: 1, height: 8))
        let dusty = try NegativePixels.sample(mark.composited(over: image), point: CGPoint(x: 0.5, y: 0.1), context: context)
        #expect(dusty.uneven && abs(dusty.red - base.red) < 0.001 && abs(dusty.blue - base.blue) < 0.001)
        // One clipped pixel is below 2% of this 8×8 sample. Two cross the threshold.
        let samplePoint = CGPoint(x: 0.5, y: 0.1)
        let speck = CIImage(color: .black).cropped(to: CGRect(x: 46, y: 536, width: 1, height: 1))
        let spotted = try NegativePixels.sample(speck.composited(over: image), point: samplePoint, context: context)
        #expect(abs(spotted.red - base.red) < 0.001 && abs(spotted.blue - base.blue) < 0.001)
        let pair = CIImage(color: .black).cropped(to: CGRect(x: 46, y: 536, width: 2, height: 1))
        #expect(throws: NegativeFailure.self) {
            try NegativePixels.sample(pair.composited(over: image), point: samplePoint, context: context)
        }
        #expect(NegativePixels.sampleRect(point: CGPoint(x: 0, y: 0), extent: image.extent) == nil)
        #expect(throws: NegativeFailure.self) { try NegativePixels.sample(image, point: CGPoint(x: -1, y: 0.5), context: context) }
        for color in [CIColor.white, CIColor.black, CIColor.clear] {
            let invalid = CIImage(color: color).cropped(to: image.extent)
            #expect(throws: NegativeFailure.self) { try NegativePixels.sample(invalid, point: CGPoint(x: 0.5, y: 0.5), context: context) }
        }
    }

    @Test func inversionDomainAndMonotonicity() throws {
        let context = NegativePixels.context(), image = fixture()
        let base = try NegativePixels.sample(image, point: CGPoint(x: 0.5, y: 0.1), context: context)
        let result = try NegativePixels.preview(image, base: base, context: context)
        let bytes = pixels(result)
        // CI bitmap row zero is the visual top; fixture top equals the sampled base.
        #expect(bytes[0] < 3)
        let offset = (result.height - 1) * result.width * 4
        // 1 - sRGBEncode(0.2) ≈ 0.515, not 1 - 0.2 = 0.8.
        #expect(abs(Int(bytes[offset]) - 131) < 4)
        #expect(abs(Int(bytes[offset + 1]) - 131) < 4)
        #expect(abs(Int(bytes[offset + 2]) - 131) < 4)
    }

    @Test func exportAllFormatsPreservesSizeDepthProfileAndStripeOrder() async throws {
        let context = NegativePixels.context(), url = temporary()
        defer { try? FileManager.default.removeItem(at: url) }
        try context.writeTIFFRepresentation(of: fixture(), to: url, format: .RGBA16, colorSpace: NegativePixels.display)
        let renderer = NegativeRenderer(), asset = try await renderer.load(url)
        let base = try await renderer.sample(asset, point: CGPoint(x: 0.5, y: 0.1))
        let preview = try await renderer.render(asset, base: base)
        let expected = pixels(preview)
        for format in NegativeFormat.allCases {
            let output = try await renderer.export(asset, content: .positive(base), format: format)
            defer { try? FileManager.default.removeItem(at: output) }
            let source = try #require(CGImageSourceCreateWithURL(output as CFURL, nil))
            let cg = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
            #expect(cg.width == 96 && cg.height == 600)
            #expect(cg.bitsPerComponent == (format == .jpg ? 8 : 16))
            #expect(cg.colorSpace?.name == CGColorSpace.sRGB)
            let metadata = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any])
            #expect(metadata[kCGImagePropertyGPSDictionary as String] == nil)
            let actual = pixels(cg)
            for row in [0, 255, 256, 299, 300, 511, 512, 599] {
                let index = row * cg.width * 4
                #expect(abs(Int(actual[index]) - Int(expected[index])) <= (format == .jpg ? 4 : 1))
            }
        }
    }

    #if os(iOS)
    @Test(arguments: [CameraSignal.appleLog, .appleLog2, .hlg, .photo])
    func filePreviewAveragesDevelopedLightAtNativePixels(signal: CameraSignal) async throws {
        let context = NegativePixels.context()
        let width = 3600, height = 16
        // At the normal 1800-pixel fit tier, each displayed column covers
        // exactly one dark and one bright column of the original TIFF.
        let samples = (0..<(width * height)).map { index in
            let code: Float = index.isMultiple(of: 2) ? 0.25 : 0.9
            return SIMD4(code, code, code, 1)
        }
        let image = CIImage(bitmapData: samples.withUnsafeBytes { Data($0) }, bytesPerRow: width * 16,
                            size: CGSize(width: width, height: height), format: .RGBAf, colorSpace: nil)
        let url = temporary()
        defer { try? FileManager.default.removeItem(at: url) }
        if signal.isVideo {
            try CameraColor.videoOriginal(image, signal: signal).write(to: url)
        } else {
            let linearICC = try #require(CGColorSpace(name: CGColorSpace.linearSRGB))
            try context.writeTIFFRepresentation(of: image, to: url, format: .RGBA16, colorSpace: linearICC)
        }
        let renderer = NegativeRenderer()
        let asset = try await renderer.load(url)
        #expect(asset.filePixels?.isSceneReferred == signal.isVideo)

        func green(_ bitmap: CGImage, x: Int) throws -> Float {
            var pixel = SIMD4<Float>()
            try withUnsafeMutableBytes(of: &pixel) { bytes in
                try NegativePixels.renderBitmap(CIImage(cgImage: bitmap), context: context, toBitmap: bytes.baseAddress!,
                    rowBytes: 16, bounds: CGRect(x: x, y: bitmap.height / 2, width: 1, height: 1),
                    format: .RGBAf, colorSpace: NegativePixels.linear)
            }
            return pixel.y
        }
        func checkReduction(_ reduced: CGImage, full: CGImage) throws {
            try #require(reduced.width == width / 2 && full.width == width)
            let mean = try (green(full, x: 20) + green(full, x: 21)) / 2
            #expect(abs(try green(reduced, x: 10) - mean) < 0.004)
        }
        let full = try await renderer.filePreview(asset, limit: CGFloat(width))
        let reduced = try #require(asset.preview)
        try checkReduction(reduced, full: full)
        if signal.isVideo {
            #expect(try green(full, x: 21) > 1)
        } else {
            #expect(abs(try green(full, x: 20) - 0.25) < 0.002)
            // The calibrated positive must likewise be inverted before reduction.
            let base = NegativeBase(red: 1, green: 1, blue: 1, uneven: false)
            let positive = try await renderer.render(asset, base: base, limit: CGFloat(width))
            let fitPositive = try await renderer.render(asset, base: base)
            try checkReduction(fitPositive, full: positive)
            #expect(try green(positive, x: 20) > green(positive, x: 21))
        }
    }

    @Test func signalCopyPreservesRotatedSamplesAndStripsExtraMetadata() async throws {
        let file = temporary()
        defer { try? FileManager.default.removeItem(at: file) }
        let image = fixture(width: 64, height: 32)
        let bitmap = try #require(NegativePixels.context().createCGImage(image, from: image.extent,
                                                                        format: .RGBA16, colorSpace: NegativePixels.display))
        let writer = try #require(CGImageDestinationCreateWithURL(file as CFURL, UTType.tiff.identifier as CFString, 1, nil))
        let tiff = [kCGImagePropertyTIFFSoftware as String: "FFFilm",
                    kCGImagePropertyTIFFImageDescription as String: CameraSignal.appleLog2.tiffDescription,
                    kCGImagePropertyTIFFArtist as String: "Test author"]
        let gps: [String: Any] = [kCGImagePropertyGPSLatitude as String: 1.25, kCGImagePropertyGPSLatitudeRef as String: "N",
                                  kCGImagePropertyGPSLongitude as String: 2.5, kCGImagePropertyGPSLongitudeRef as String: "E"]
        let exif: [String: Any] = [kCGImagePropertyExifExposureTime as String: 0.008,
                                   kCGImagePropertyExifISOSpeedRatings as String: [320]]
        let tags: [String: Any] = [kCGImagePropertyOrientation as String: 6, kCGImagePropertyGPSDictionary as String: gps,
                                   kCGImagePropertyTIFFDictionary as String: tiff, kCGImagePropertyExifDictionary as String: exif]
        CGImageDestinationAddImage(writer, bitmap, tags as CFDictionary)
        try #require(CGImageDestinationFinalize(writer))

        func properties(_ url: URL) throws -> [String: Any] {
            let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
            return try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any])
        }
        // Establish that the source writer actually embedded both private fields.
        let original = try properties(file)
        try #require(original[kCGImagePropertyGPSDictionary as String] != nil)
        let originalTIFF = try #require(original[kCGImagePropertyTIFFDictionary as String] as? [String: Any])
        try #require(originalTIFF[kCGImagePropertyTIFFArtist as String] != nil)
        let renderer = NegativeRenderer()
        let asset = try await renderer.load(file)
        let copy = try await renderer.export(asset, content: .original, format: .tiff, style: .sourceSignal)
        defer { try? FileManager.default.removeItem(at: copy) }
        let output = try properties(copy)
        let details = try #require(output[kCGImagePropertyTIFFDictionary as String] as? [String: Any])
        let exposure = try #require(output[kCGImagePropertyExifDictionary as String] as? [String: Any])
        #expect(output[kCGImagePropertyGPSDictionary as String] == nil)
        #expect(details[kCGImagePropertyTIFFArtist as String] == nil)
        #expect(output[kCGImagePropertyOrientation as String] as? Int == 6)
        #expect(exposure[kCGImagePropertyExifISOSpeedRatings as String] as? [Int] == [320])
        let seconds = try #require(exposure[kCGImagePropertyExifExposureTime as String] as? Double)
        #expect(abs(seconds - 0.008) < 0.00001)
        let reopened = try await renderer.load(copy)
        #expect(reopened.width == 32 && reopened.height == 64)
        #expect(reopened.filePixels?.isSceneReferred == true)
        let before = try #require(asset.filePixels?.cg.dataProvider?.data)
        let after = try #require(reopened.filePixels?.cg.dataProvider?.data)
        #expect(CFEqual(before, after))
    }

    @Test(arguments: [CameraSignal.appleLog, .appleLog2, .hlg])
    func originalSignalAndSDRShareDifferentHighlightRanges(signal: CameraSignal) async throws {
        let context = NegativePixels.context()
        let codes: [CGFloat] = signal == .hlg
            ? [0.37825888, 0.75, 0.90, 1] : [0.48827246, 0.69455298, 0.86467598, 1]
        let rect = CGRect(x: 0, y: 0, width: 128, height: 64)
        var image = CIImage(color: .black).cropped(to: rect)
        for (i, code) in codes.enumerated() {
            let color = CIColor(red: code, green: code, blue: code)
            image = CIImage(color: color).cropped(to: CGRect(x: 32 * i, y: 0, width: 32, height: 64))
                .composited(over: image)
        }
        let source = temporary()
        defer { try? FileManager.default.removeItem(at: source) }
        try CameraColor.videoOriginal(image, signal: signal, meter: CameraMeter()).write(to: source)
        let renderer = NegativeRenderer()
        let asset = try await renderer.load(source)
        func levels(_ image: CIImage) -> [Float] {
            codes.indices.map { i in
                var value = SIMD4<Float>()
                context.render(image, toBitmap: &value, rowBytes: 16,
                               bounds: CGRect(x: 32 * i + 16, y: 32, width: 1, height: 1),
                               format: .RGBAf, colorSpace: NegativePixels.linear)
                return value.y
            }
        }
        let input = levels(asset.image)
        #expect(input[2] > 1 && input[3] > input[2])
        let signalFile = try await renderer.export(asset, content: .original, format: .tiff, style: .sourceSignal)
        defer { try? FileManager.default.removeItem(at: signalFile) }
        let restored = try await renderer.load(signalFile)
        #expect(restored.filePixels?.isSceneReferred == true)
        #expect(levels(restored.image) == input)
        let original = try #require(asset.filePixels?.cg)
        let exported = try #require(restored.filePixels?.cg)
        #expect(exported.bitsPerComponent == 16)
        let raw = levels(CIImage(cgImage: original, options: [.colorSpace: NSNull()]))
        #expect(levels(CIImage(cgImage: exported, options: [.colorSpace: NSNull()])) == raw)
        let reader = try #require(CGImageSourceCreateWithURL(signalFile as CFURL, nil))
        let properties = try #require(CGImageSourceCopyPropertiesAtIndex(reader, 0, nil) as? [String: Any])
        #expect(properties[kCGImagePropertyGPSDictionary as String] == nil)
        let exif = try #require(properties[kCGImagePropertyExifDictionary as String] as? [String: Any])
        #expect(exif[kCGImagePropertyExifExposureTime as String] != nil)
        await #expect(throws: NegativeFailure.self) {
            _ = try await renderer.export(asset, content: .original, format: .jpg, style: .sourceSignal)
        }

        let file = FileFilmPreview(image: try #require(asset.preview), sceneReferred: true)
        let preview = try NegativeMetalRenderer.displayImage(.file(file), appearance: .init(), size: rect.size)
        let standard = levels(preview)
        #expect(abs(standard[0] - 0.18) < 0.003)
        #expect(standard[1] < standard[2] && standard[2] < standard[3] && standard[3] < 1)
        for format in NegativeFormat.allCases {
            let style: NegativeExportStyle = format == .png ? .film(.film(.gold200), strength: 0) : .standard
            let output = try await renderer.export(asset, content: .original, format: format, style: style)
            defer { try? FileManager.default.removeItem(at: output) }
            let result = try #require(CIImage(contentsOf: output))
            let actual = levels(result)
            #expect(actual[1] < actual[2] && actual[2] < actual[3])
            for i in codes.indices { #expect(abs(actual[i] - standard[i]) < (format == .jpg ? 0.02 : 0.003)) }
        }
        let full = levels(try NegativeMetalRenderer.displayImage(.file(file), appearance: .init(look: .film(.gold200)),
                                                                 size: rect.size))
        let half = levels(try NegativeMetalRenderer.displayImage(.file(file), appearance: .init(look: .film(.gold200), strength: 0.5),
                                                                 size: rect.size))
        for i in codes.indices { #expect(abs(half[i] - (full[i] + standard[i]) / 2) < 0.003) }
    }

    @Test func localLampStaysRegisteredAcrossFilePreviewAndExportStripes() async throws {
        let context = NegativePixels.context()
        let rect = CGRect(x: 0, y: 0, width: 320, height: 768)
        let lamp = CGRect(x: 100, y: 192, width: 20, height: 48)
        let bright = CIColor(red: 1, green: 0.12, blue: 0.04, alpha: 1, colorSpace: NegativePixels.linear)!
        let dark = CIColor(red: 0.05, green: 0.05, blue: 0.05, alpha: 1, colorSpace: NegativePixels.linear)!
        let image = CIImage(color: bright).cropped(to: lamp)
            .composited(over: CIImage(color: dark).cropped(to: rect))
        let file = temporary()
        defer { try? FileManager.default.removeItem(at: file) }
        try context.writeTIFFRepresentation(of: image, to: file, format: .RGBA16, colorSpace: NegativePixels.display)
        let renderer = NegativeRenderer()
        let asset = try await renderer.load(file)
        let survey = try #require(asset.lightSurvey)
        let tier = FileFilmPreview(image: try #require(asset.preview), sceneReferred: false, survey: survey)
        let look = CameraFilmLook.film(.e100)
        let preview = try NegativeMetalRenderer.displayImage(.file(tier), appearance: .init(look: look), size: rect.size)
        let global = try NegativeMetalRenderer.displayImage(.frame(tier.source), appearance: .init(look: look), size: rect.size)
        let output = try await renderer.export(asset, content: .original, format: .png, style: .film(look, strength: 1))
        defer { try? FileManager.default.removeItem(at: output) }
        let exported = try #require(CIImage(contentsOf: output))
        // The lamp is in the short final stripe. A tile-local origin,
        // vertical flip or missing field would all select the global prior.
        func samples(_ image: CIImage) -> [UInt8] {
            var pixels = [UInt8](repeating: 0, count: 12 * 32 * 4)
            context.render(image, toBitmap: &pixels, rowBytes: 12 * 4, bounds: lamp.insetBy(dx: 4, dy: 8),
                           format: .RGBA8, colorSpace: NegativePixels.display)
            return pixels
        }
        let seen = samples(preview)
        #expect(zip(seen, samples(global)).contains { abs(Int($0) - Int($1)) > 3 })
        #expect(zip(seen, samples(exported)).allSatisfy { abs(Int($0) - Int($1)) <= 3 })
    }

    @Test(arguments: [FilmStock.cine800t, .gold200])
    func styledStripesMatchWholeFrameAtHalationBoundaries(stock: FilmStock) async throws {
        let ctx = NegativePixels.context()
        // With 512-row submissions the boundary lies at y=257. An odd
        // remaining height catches a tile-local shift of the blur or grain.
        let rect = CGRect(x: 0, y: 0, width: 721, height: 769)
        let background = CIImage(color: .white).cropped(to: rect)
        let highlight = CIImage(color: .black).cropped(to: CGRect(x: 0, y: 255, width: 721, height: 4))
        let negative = highlight.composited(over: background)
        let base = NegativeBase(red: 1, green: 1, blue: 1, uneven: false)
        let file = temporary()
        defer { try? FileManager.default.removeItem(at: file) }
        try ctx.writeTIFFRepresentation(of: negative, to: file, format: .RGBA16, colorSpace: NegativePixels.display)
        let renderer = NegativeRenderer()
        let asset = try await renderer.load(file)
        let look = CameraFilmLook.film(stock)
        let url = try await renderer.export(asset, content: .positive(base), format: .png,
                                            style: .film(look, strength: 0.75))
        defer { try? FileManager.default.removeItem(at: url) }
        let exported = try #require(CIImage(contentsOf: url))
        #expect(exported.extent == rect)
        let reference = try NegativeMetalRenderer.displayImage(.frame(negative),
            appearance: .init(base: base, look: look, strength: 0.75), size: rect.size)
        func samples(_ image: CIImage) -> [UInt8] {
            let patch = CGRect(x: 352, y: 236, width: 16, height: 40)
            var rgba = [UInt8](repeating: 0, count: 16 * 40 * 4)
            ctx.render(image, toBitmap: &rgba, rowBytes: 16 * 4, bounds: patch,
                       format: .RGBA8, colorSpace: NegativePixels.display)
            return rgba
        }
        let actual = samples(exported)
        #expect(zip(actual, samples(reference)).allSatisfy { abs(Int($0) - Int($1)) <= 3 })
        #expect(actual != samples(NegativePixels.positive(negative, base: base)))
    }
    #endif

    @Test func originalSlideAndMonochromePositiveKeepTheirSourceSemantics() async throws {
        let input = temporary("png"), context = NegativePixels.context()
        defer { try? FileManager.default.removeItem(at: input) }
        let bounds = CGRect(x: 0, y: 0, width: 48, height: 320)
        let clearEdge = CIImage(color: .clear).cropped(to: bounds)
        let patch = CIImage(color: CIColor(red: 0.48, green: 0.09, blue: 0.16, alpha: 1, colorSpace: NegativePixels.linear)!)
            .cropped(to: CGRect(x: 0, y: 0, width: 40, height: 320))
        let source = patch.composited(over: clearEdge)
        try context.writePNGRepresentation(of: source, to: input, format: .RGBA16, colorSpace: NegativePixels.display)
        let renderer = NegativeRenderer(), asset = try await renderer.load(input)
        let base = NegativeBase(red: 0.6, green: 0.4, blue: 0.2, uneven: false)
        let mono = try await renderer.render(asset, base: base, monochrome: true)
        let monoRGB = pixels(mono)
        #expect(monoRGB[0] == monoRGB[1] && monoRGB[1] == monoRGB[2] && monoRGB[0] > 10)
        let colorRGB = pixels(try await renderer.render(asset, base: base))
        #expect(abs(Int(colorRGB[0]) - Int(colorRGB[1])) > 40)

        let positiveURL = try await renderer.export(asset, content: .positive(base, monochrome: true), format: .png)
        defer { try? FileManager.default.removeItem(at: positiveURL) }
        let positiveSource = try #require(CGImageSourceCreateWithURL(positiveURL as CFURL, nil))
        let positiveRGB = pixels(try #require(CGImageSourceCreateImageAtIndex(positiveSource, 0, nil)))
        #expect(abs(Int(positiveRGB[0]) - Int(monoRGB[0])) <= 1 && positiveRGB[1] == positiveRGB[2])

        let original = pixels(try #require(asset.preview))
        for format in NegativeFormat.allCases {
            let url = try await renderer.export(asset, content: .original, format: format, name: "Roll01")
            defer { try? FileManager.default.removeItem(at: url) }
            #expect(url.lastPathComponent.hasPrefix("Roll01-original-"))
            let encoded = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
            let image = try #require(CGImageSourceCreateImageAtIndex(encoded, 0, nil))
            #expect(image.width == 48 && image.height == 320)
            let rgba = pixels(image)
            for channel in 0..<3 { #expect(abs(Int(rgba[channel]) - Int(original[channel])) <= (format == .jpg ? 5 : 1)) }
            let edge = (image.width * image.height - 1) * 4
            if format == .jpg { #expect(rgba[edge...edge + 2].allSatisfy { $0 >= 249 }) }
            else { #expect(rgba[edge + 3] == 0) }
        }
        #if os(iOS)
        // Styling must not turn the transparent slide margin into an opaque
        // white strip, even when the selected print is mixed with its source.
        let styled = try await renderer.export(asset, content: .original, format: .png, style: .film(.classicMono, strength: 0.65))
        defer { try? FileManager.default.removeItem(at: styled) }
        let decoded = try #require(CGImageSourceCreateWithURL(styled as CFURL, nil))
        let rgba = pixels(try #require(CGImageSourceCreateImageAtIndex(decoded, 0, nil)))
        #expect(rgba[3] == 255 && rgba[rgba.count - 1] == 0)
        #expect(rgba[0] != original[0])
        await #expect(throws: NegativeFailure.self) {
            _ = try await renderer.export(asset, content: .original, format: .tiff, style: .sourceSignal)
        }

        // A half-covered dark patch must expose the same dye layers as an
        // opaque patch of that colour. Matte white belongs only in the JPEG.
        let look = CameraFilmLook.film(.gold200)
        let solid = CIImage(color: CIColor(red: 0.055, green: 0.13, blue: 0.06, alpha: 1,
                                           colorSpace: NegativePixels.linear)!).cropped(to: bounds)
        let mask = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0.5)).cropped(to: bounds)
        let translucent = solid.applyingFilter("CISourceInCompositing", parameters: [kCIInputBackgroundImageKey: mask])
        let film = FilmPhotoRenderer()
        func sample(_ image: CIImage, x: CGFloat = 17) -> SIMD4<Float> {
            var result = SIMD4<Float>()
            context.render(image, toBitmap: &result, rowBytes: 16, bounds: CGRect(x: x, y: 17, width: 1, height: 1),
                           format: .RGBAf, colorSpace: NegativePixels.linear)
            return result
        }
        let highlight = CIImage(color: CIColor(red: 4, green: 2, blue: 1, alpha: 1,
                                               colorSpace: NegativePixels.linear)!).cropped(to: bounds)
        let mapped = sample(CameraColor.sdrImage(highlight))
        #expect(mapped.x > 0.8 && mapped.x < 1)
        #expect(abs(mapped.x - mapped.y * 2) < 0.002 && abs(mapped.x - mapped.z * 4) < 0.002)

        // A clear margin must not act as a bright light source spilling
        // a red halo onto an adjacent opaque black pixel.
        let wide = CGRect(x: 0, y: 0, width: 320, height: 320)
        let black = CIImage(color: .black).cropped(to: wide)
        let cut = black.cropped(to: CGRect(x: 0, y: 0, width: 160, height: 320))
            .composited(over: CIImage(color: .clear).cropped(to: wide))
        let dark = sample(try film.applyLook(.film(.cine800t), to: black, strength: 1, frameSize: wide.size), x: 159)
        let border = sample(try film.applyLook(.film(.cine800t), to: cut, strength: 1, frameSize: wide.size), x: 159)
        for c in 0..<4 { #expect(abs(dark[c] - border[c]) < 0.002) }

        let full = sample(try film.applyLook(look, to: solid, strength: 0.8, frameSize: bounds.size, quality: .finalPhoto))
        let partial = sample(try film.applyLook(look, to: translucent, strength: 0.8, frameSize: bounds.size))
        for c in 0..<4 { #expect(abs(partial[c] - 0.5 * full[c]) < 0.002) }
        for format in NegativeFormat.allCases {
            let url = try await renderer.export(NegativeAsset(image: translucent), content: .original, format: format,
                                                style: .film(look, strength: 0.8))
            defer { try? FileManager.default.removeItem(at: url) }
            let pixel = sample(try #require(CIImage(contentsOf: url)))
            if format == .jpg {
                #expect(pixel.w == 1)
                for c in 0..<3 { #expect(abs(pixel[c] - (partial[c] + 0.5)) < 0.025) }
            } else {
                for c in 0..<4 { #expect(abs(pixel[c] - partial[c]) < 0.003) }
            }
        }
        #endif
    }

    @Test func displayLimitSharpensFilePreviewTiers() async throws {
        let url = temporary(), context = NegativePixels.context()
        defer { try? FileManager.default.removeItem(at: url) }
        try context.writeTIFFRepresentation(of: fixture(width: 2200, height: 1400), to: url,
            format: .RGBA16, colorSpace: NegativePixels.display)
        let renderer = NegativeRenderer(), asset = try await renderer.load(url)
        #expect(asset.width == 2200 && asset.height == 1400)
        // Import keeps the bounded preview; explicit display tiers resize exactly and never upsample.
        // Imported files still provide a bitmap; GPU-only camera sources may omit it.
        let preview = try #require(asset.preview)
        #expect(preview.width == 1800 && preview.height == 1145)
        let base = try await renderer.sample(asset, point: CGPoint(x: 0.5, y: 0.1))
        let original = try await renderer.filePreview(asset, limit: 2000)
        #expect(original.width == 2000 && original.height == 1273)
        let positive = try await renderer.render(asset, base: base, limit: 2200)
        #expect(positive.width == 2200 && positive.height == 1400)
        let beyond = try await renderer.render(asset, base: base, limit: 9000)
        #expect(beyond.width == 2200 && beyond.height == 1400)
        // A full-resolution tier matches the single-shot render of the same extent.
        let reference = try NegativePixels.preview(asset.image, base: base, context: context, limit: 2200)
        #expect(reference.width == positive.width && reference.height == positive.height)
        let a = pixels(positive), b = pixels(reference)
        #expect(zip(a, b).allSatisfy { abs(Int($0) - Int($1)) <= 1 })
    }

    /// Check the optimized provider against ImageIO's color-managed output for both TIFF byte orders.
    @Test(arguments: ["little", "big"])
    func mappedPackedRGBMatchesDecoder(order: String) async throws {
        let bundle = Bundle(for: NegativeFixtureBundle.self)
        let url = try #require(bundle.url(forResource: "packed-rgb16-" + order, withExtension: "tiff"))
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let reference = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let space = NegativePixels.display
        let mapped = MappedTIFF.image(at: url, matching: reference, space: space)
        #expect((mapped != nil) == (order == "little"))
        let imported = try await NegativeRenderer().load(url)
        let decoded = try #require(imported.filePixels?.cg)
        let context = NegativePixels.context()
        func rendered(_ cg: CGImage) -> [UInt16] {
            let image = CIImage(cgImage: cg, options: [.colorSpace: space])
            var pixels = [UInt16](repeating: 0, count: 8 * 8 * 4)
            context.render(image, toBitmap: &pixels, rowBytes: 8 * 8, bounds: image.extent,
                           format: .RGBA16, colorSpace: space)
            return pixels
        }
        let a = rendered(decoded), b = rendered(reference)
        #expect(Set(a).count > 8)
        #expect(zip(a, b).allSatisfy { abs(Int($0) - Int($1)) <= 2 })
    }

    @Test func rejectsMultipageTIFF() async throws {
        let url = temporary(), context = NegativePixels.context()
        defer { try? FileManager.default.removeItem(at: url) }
        let cg = try NegativePixels.preview(fixture(), context: context)
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.tiff.identifier as CFString, 2, nil))
        CGImageDestinationAddImage(destination, cg, nil); CGImageDestinationAddImage(destination, cg, nil)
        #expect(CGImageDestinationFinalize(destination))
        await #expect(throws: NegativeFailure.self) { try await NegativeRenderer().load(url) }
    }

    @Test func orientationAndGrayscaleAreDecoded() async throws {
        let url = temporary(), grayURL = temporary()
        defer { try? FileManager.default.removeItem(at: url); try? FileManager.default.removeItem(at: grayURL) }
        let context = NegativePixels.context()
        let fixtureImage = fixture(width: 96, height: 128)
        let cg = try #require(context.createCGImage(fixtureImage, from: fixtureImage.extent, format: .RGBA16, colorSpace: NegativePixels.display))
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.tiff.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, cg, [kCGImagePropertyOrientation: 6] as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
        let rotated = try await NegativeRenderer().load(url)
        #expect(rotated.width == 128 && rotated.height == 96)
        let bytes = Data(repeating: 128, count: 64 * 64)
        let provider = try #require(CGDataProvider(data: bytes as CFData))
        let gray = try #require(CGImage(width: 64, height: 64, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: 64,
                                       space: CGColorSpace(name: CGColorSpace.genericGrayGamma2_2)!, bitmapInfo: [],
                                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let writer = try #require(CGImageDestinationCreateWithURL(grayURL as CFURL, UTType.tiff.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(writer, gray, nil); #expect(CGImageDestinationFinalize(writer))
        let renderer = NegativeRenderer(), asset = try await renderer.load(grayURL)
        let base = try await renderer.sample(asset, point: CGPoint(x: 0.5, y: 0.5))
        #expect(abs(base.red - base.green) < 0.001 && abs(base.green - base.blue) < 0.001)
    }

    @Test(arguments: [1, 5, 32773])
    func compressedTIFFPreservesSourcePrecision(compression: Int) async throws {
        let url = temporary()
        defer { try? FileManager.default.removeItem(at: url) }
        let context = NegativePixels.context()
        let image = fixture()
        let cg = try #require(context.createCGImage(image, from: image.extent, format: .RGBA16, colorSpace: NegativePixels.display))
        let writer = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.tiff.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(writer, cg, [kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFCompression: compression]] as CFDictionary)
        #expect(CGImageDestinationFinalize(writer))
        let renderer = NegativeRenderer(), asset = try await renderer.load(url)
        let base = try await renderer.sample(asset, point: CGPoint(x: 0.5, y: 0.1))
        #expect(abs(base.red - 0.6) < 0.002)
        #expect(abs(base.blue - 0.2) < 0.002)
        let output = try await renderer.export(asset, content: .positive(base), format: .png)
        defer { try? FileManager.default.removeItem(at: output) }
        let result = try #require(CGImageSourceCreateWithURL(output as CFURL, nil))
        #expect(CGImageSourceCreateImageAtIndex(result, 0, nil)?.bitsPerComponent == 16)
    }

    @Test(arguments: Array(1...8))
    func croppedSourceAgreesWithFullOrientation(orientation: Int) throws {
        let context = NegativePixels.context(), source = fixture(width: 72, height: 600)
        let cg = try #require(context.createCGImage(source, from: source.extent, format: .RGBA16, colorSpace: NegativePixels.display))
        let file = NegativeFilePixels(cg: cg, space: NegativePixels.display, orientation: Int32(orientation))
        let actual = try file.preview(context: context)
        let expected = try NegativePixels.preview(file.image, context: context)
        let a = pixels(actual), b = pixels(expected)
        #expect(actual.width == expected.width && actual.height == expected.height)
        #expect(zip(a, b).allSatisfy { abs(Int($0) - Int($1)) <= 1 })
    }

    @Test func embeddedP3ProfileReachesLinearSampling() async throws {
        let url = temporary()
        defer { try? FileManager.default.removeItem(at: url) }
        let p3 = CGColorSpace(name: CGColorSpace.displayP3)!
        let image = CIImage(color: CIColor(red: 0.6, green: 0.5, blue: 0.4, alpha: 1, colorSpace: p3)!)
            .cropped(to: CGRect(x: 0, y: 0, width: 64, height: 64))
        let context = NegativePixels.context(), renderer = NegativeRenderer()
        let expected = try NegativePixels.sample(image, point: CGPoint(x: 0.5, y: 0.5), context: context)
        try context.writeTIFFRepresentation(of: image, to: url, format: .RGBA16, colorSpace: p3)
        let asset = try await renderer.load(url)
        let actual = try await renderer.sample(asset, point: CGPoint(x: 0.5, y: 0.5))
        #expect(!asset.assumesSRGB)
        #expect(abs(actual.red - expected.red) < 0.001)
        #expect(abs(actual.green - expected.green) < 0.001)
        #expect(abs(actual.blue - expected.blue) < 0.001)
    }

    @Test func cancellationDoesNotPublishAnExport() async throws {
        let context = NegativePixels.context()
        let image = fixture()
        let asset = NegativeAsset(image: image, preview: try NegativePixels.preview(image, context: context))
        let renderer = NegativeRenderer()
        let task = Task {
            try Task.checkCancellation()
            return try await renderer.export(asset, content: .positive(NegativeBase(red: 0.6, green: 0.4, blue: 0.2, uneven: false)), format: .png)
        }
        task.cancel()
        do { let url = try await task.value; try? FileManager.default.removeItem(at: url); Issue.record("Cancelled export unexpectedly completed") }
        catch { #expect(error is CancellationError) }
    }

    /// Opt in for resource-intensive validation; regular unit runs stay small and deterministic.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["NEGATIVE_LARGE_TEST"] == "1"))
    func largeTIFFRoundTrip() async throws {
        let url = temporary(), context = NegativePixels.context()
        defer { try? FileManager.default.removeItem(at: url) }
        let scan = fixture(width: 5167, height: 16443)
        // A narrow, fully exposed line straddles the middle export boundary.
        // The odd image height puts the half-size blur on a fractional row.
        let line = CIImage(color: .black).cropped(to: CGRect(x: 0, y: 8247, width: 5167, height: 8))
        let image = line.composited(over: scan)
        try NegativeRaster.write(image, context: context, format: .tiff, to: url)
        let compressed = temporary()
        defer { try? FileManager.default.removeItem(at: compressed) }
        // Exercise a large LZW source too: small codec fixtures cannot reveal decode memory behavior.
        try autoreleasepool {
            let source = try #require(CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary))
            let cg = try #require(CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCache: false] as CFDictionary))
            let writer = try #require(CGImageDestinationCreateWithURL(compressed as CFURL, UTType.tiff.identifier as CFString, 1, nil))
            CGImageDestinationAddImage(writer, cg, [kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFCompression: 5]] as CFDictionary)
            #expect(CGImageDestinationFinalize(writer))
        }
        for source in [url, compressed] { try await verifyLargeFile(source) }
        #if os(iOS)
        // Exercise the largest halo separately from the three standard codecs.
        // Compare only a source-resolution patch to avoid a second 85 MP raster.
        let renderer = NegativeRenderer()
        let asset = try await renderer.load(url)
        let base = try await renderer.sample(asset, point: CGPoint(x: 0.5, y: 0.1))
        let look = CameraFilmLook.film(.cine800t)
        let output = try await renderer.export(asset, content: .positive(base), format: .tiff,
                                               style: .film(look, strength: 0.8))
        defer { try? FileManager.default.removeItem(at: output) }
        let encoded = try #require(CGImageSourceCreateWithURL(output as CFURL, nil))
        let bitmap = try #require(CGImageSourceCreateImageAtIndex(encoded, 0, [kCGImageSourceShouldCache: false] as CFDictionary))
        #expect(bitmap.width == 5167 && bitmap.height == 16443 && bitmap.bitsPerComponent == 16)
        let patch = CGRect(x: 2560, y: 8155, width: 48, height: 192)
        let result = NegativeFilePixels(cg: bitmap, space: NegativePixels.display, orientation: 1).region(patch)
        let reference = try NegativeMetalRenderer.displayImage(.frame(image),
            appearance: .init(base: base, look: look, strength: 0.8), size: image.extent.size)
        func samples(_ source: CIImage) throws -> [UInt8] {
            var values = [UInt8](repeating: 0, count: 48 * 192 * 4)
            try values.withUnsafeMutableBytes { bytes in
                try NegativePixels.renderBitmap(source, context: context, toBitmap: bytes.baseAddress!, rowBytes: 48 * 4,
                                                bounds: patch, format: .RGBA8, colorSpace: NegativePixels.display)
            }
            return values
        }
        let actual = try samples(result), expected = try samples(reference)
        #expect(zip(actual, expected).allSatisfy { abs(Int($0) - Int($1)) <= 3 })
        // A failed readback or a clipped black tile must not pass on equality.
        #expect(Int(actual[96 * 48 * 4]) > Int(actual[0]) + 20)
        #endif
    }

    private func verifyLargeFile(_ url: URL) async throws {
        let renderer = NegativeRenderer(), asset = try await renderer.load(url)
        #expect(asset.width == 5167 && asset.height == 16443)
        let preview = try #require(asset.preview)
        #expect(max(preview.width, preview.height) <= 1801)
        let base = try await renderer.sample(asset, point: CGPoint(x: 0.5, y: 0.1))
        for format in NegativeFormat.allCases {
            let output = try await renderer.export(asset, content: .positive(base), format: format)
            defer { try? FileManager.default.removeItem(at: output) }
            let source = try #require(CGImageSourceCreateWithURL(output as CFURL, nil))
            let properties = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any])
            #expect(properties[kCGImagePropertyPixelWidth as String] as? Int == 5167)
            #expect(properties[kCGImagePropertyPixelHeight as String] as? Int == 16443)
            #expect(properties[kCGImagePropertyDepth as String] as? Int == (format == .jpg ? 8 : 16))
        }
    }
}

private final class NegativeFixtureBundle {}
