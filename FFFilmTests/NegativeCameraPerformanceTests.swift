#if os(iOS)
import Testing
import CoreImage
import CoreMedia
import CoreVideo
import Metal
@testable import FFFilm

struct NegativeCameraPerformanceTests {
    @MainActor @Test func filmLookStrengthsPersistIndependentlyAcrossSessions() throws {
        let suite = "fffilm-test-look-strengths-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = FilmLookPreferences(defaults: defaults)
        first[.film(.portra400)] = 0.35
        first[.film(.triX400)] = 0
        first[.softNegative] = 0.65
        first[.film(.e100)] = 0.45
        let reopened = FilmLookPreferences(defaults: defaults)
        #expect(reopened[.film(.portra400)] == 0.35)
        #expect(reopened[.film(.triX400)] == 0)
        #expect(reopened[.film(.ektar100)] == 1)
        #expect(reopened[.softNegative] == 0.65)
        #expect(reopened[.film(.e100)] == 0.45)
        #expect(CameraFilmLook.film(.e100).rawValue == "negative.look.ektachromeE100")
    }

    private func makeBuffer(_ format: OSType, width: Int = 98, height: Int = 64) throws -> CVPixelBuffer {
        var result: CVPixelBuffer?
        #expect(CVPixelBufferCreate(nil, width, height, format,
            [kCVPixelBufferIOSurfacePropertiesKey: [:], kCVPixelBufferMetalCompatibilityKey: true] as CFDictionary, &result) == kCVReturnSuccess)
        return try #require(result)
    }

    @Test func copiedCameraPlanesRemainExactAndKeepColorAttachments() throws {
        // Force both copy paths without assuming the device's IOSurface alignment.
        let pool = NegativeCameraBufferPool()
        let bgra = try #require(try pool.copy(makeBuffer(kCVPixelFormatType_32BGRA)))
        let paddedStride = CVPixelBufferGetBytesPerRow(bgra) + 64
        let storage = UnsafeMutableRawPointer.allocate(byteCount: paddedStride * 64, alignment: 64)
        defer { storage.deallocate() }
        var padded: CVPixelBuffer?
        try #require(CVPixelBufferCreateWithBytes(nil, 98, 64, kCVPixelFormatType_32BGRA, storage,
                                                  paddedStride, nil, nil, nil, &padded) == kCVReturnSuccess)
        for source in [bgra, try #require(padded), try makeBuffer(kCVPixelFormatType_420YpCbCr8BiPlanarFullRange),
                       try makeBuffer(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)] {
            let format = CVPixelBufferGetPixelFormatType(source)
            CVPixelBufferLockBaseAddress(source, [])
            let planes = CVPixelBufferGetPlaneCount(source)
            for plane in 0..<max(1, planes) {
                let address = planes == 0 ? CVPixelBufferGetBaseAddress(source)! : CVPixelBufferGetBaseAddressOfPlane(source, plane)!
                let stride = planes == 0 ? CVPixelBufferGetBytesPerRow(source) : CVPixelBufferGetBytesPerRowOfPlane(source, plane)
                let height = planes == 0 ? 64 : CVPixelBufferGetHeightOfPlane(source, plane)
                for y in 0..<height { memset(address.advanced(by: y * stride), Int32(30 + y + plane * 70), stride) }
            }
            CVPixelBufferUnlockBaseAddress(source, [])
            CVBufferSetAttachment(source, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
            let copy = try #require(try pool.copy(source))
            #expect(copy !== source && CVPixelBufferGetPixelFormatType(copy) == format)
            if planes == 0 {
                let sameStride = CVPixelBufferGetBytesPerRow(source) == CVPixelBufferGetBytesPerRow(copy)
                #expect(sameStride == (source === bgra))
            }
            let matrix = CVBufferCopyAttachment(copy, kCVImageBufferYCbCrMatrixKey, nil)
            #expect(matrix.map { CFEqual($0, kCVImageBufferYCbCrMatrix_ITU_R_709_2) } == true)
            CVPixelBufferLockBaseAddress(copy, .readOnly)
            // Check real row bytes across different allocation strides, including the chroma plane.
            for plane in 0..<max(1, planes) {
                let address = planes == 0 ? CVPixelBufferGetBaseAddress(copy)! : CVPixelBufferGetBaseAddressOfPlane(copy, plane)!
                let stride = planes == 0 ? CVPixelBufferGetBytesPerRow(copy) : CVPixelBufferGetBytesPerRowOfPlane(copy, plane)
                let height = planes == 0 ? 64 : CVPixelBufferGetHeightOfPlane(copy, plane)
                let activeBytes = planes == 0 ? 98 * 4 : 98
                for y in 0..<height {
                    let row = address.advanced(by: y * stride).assumingMemoryBound(to: UInt8.self)
                    #expect((0..<activeBytes).allSatisfy { row[$0] == UInt8(30 + y + plane * 70) })
                }
            }
            CVPixelBufferUnlockBaseAddress(copy, .readOnly)
            // A reused capture buffer must not mutate the independently retained source.
            CVPixelBufferLockBaseAddress(source, [])
            let original = planes == 0 ? CVPixelBufferGetBaseAddress(source)! : CVPixelBufferGetBaseAddressOfPlane(source, 0)!
            original.storeBytes(of: UInt8(0), as: UInt8.self)
            CVPixelBufferUnlockBaseAddress(source, [])
            CVPixelBufferLockBaseAddress(copy, .readOnly)
            let retained = planes == 0 ? CVPixelBufferGetBaseAddress(copy)! : CVPixelBufferGetBaseAddressOfPlane(copy, 0)!
            #expect(retained.load(as: UInt8.self) == 30)
            CVPixelBufferUnlockBaseAddress(copy, .readOnly)
        }
    }

    @MainActor @Test func cameraPoolBoundsBacklogAndRecoversAfterReleaseAndRotation() throws {
        let pool = NegativeCameraBufferPool(capacity: 2)
        let source = try makeBuffer(kCVPixelFormatType_420YpCbCr8BiPlanarFullRange)
        var held: [CVPixelBuffer] = []
        for _ in 0..<2 { held.append(try #require(try pool.copy(source))) }
        #expect(try pool.copy(source) == nil)
        held.removeAll()
        #expect(try pool.copy(source) != nil)
        // Hiding a stopped finder must release the last lazy CI graph even
        // while the view and the shared Metal queue remain alive.
        let view = NegativeMetalView(worker: NegativeMetalRenderer())
        try autoreleasepool {
            held.append(try #require(try pool.copy(source)))
            let frame = try #require(try pool.copy(source))
            view.show(.frame(CIImage(cvPixelBuffer: frame)), base: nil, look: .neutral)
        }
        #expect(try pool.copy(source) == nil)
        var failures = 0, completed = 0
        view.failed = { failures += 1 }
        view.frameCompleted = { _ in completed += 1 }
        let beforeClear = view.beginSubmission()
        view.clear()
        #expect(try pool.copy(source) != nil)
        let frame = CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: 32, height: 24))
        view.show(.frame(frame), base: nil, look: .neutral)
        view.complete(beforeClear, result: .failed)
        #expect(failures == 0 && completed == 0)
        // A reconnect may publish a replacement before SwiftUI delivers
        // an intervening clear, with exactly the same appearance.
        let previous = UUID(), current = UUID()
        view.show(.frame(frame, sessionID: previous), base: nil, look: .neutral)
        let beforeSwitch = view.beginSubmission()
        view.show(.frame(frame, sessionID: current), base: nil, look: .neutral)
        view.complete(beforeSwitch, result: .failed)
        #expect(failures == 0 && completed == 0)
        let live = view.beginSubmission()
        view.show(.frame(CIImage(color: .white).cropped(to: frame.extent), sessionID: current),
                  base: nil, look: .neutral)
        view.complete(live, result: .failed)
        #expect(failures == 1 && completed == 1)
        // The presenter must identify the drawable that finished, even if a
        // later tap has already queued a different aspect transition.
        var presented: [UUID] = []
        view.fieldPresented = { presented.append($0) }
        let first = UUID(), second = UUID()
        view.show(.finder(frame, sessionID: previous, transition: first), base: nil, look: .neutral)
        let skipped = view.beginSubmission()
        view.complete(skipped, result: .unavailable)
        #expect(presented.isEmpty && failures == 1 && completed == 1)
        let pending = view.beginSubmission()
        let next = CIImage(color: .white).cropped(to: frame.extent)
        view.show(.finder(next, sessionID: previous, transition: second), base: nil, look: .neutral)
        view.complete(pending, result: .rendered())
        #expect(presented == [first])
        let abandoned = view.beginSubmission()
        view.clear()
        view.complete(abandoned, result: .rendered())
        #expect(presented == [first])
        // Rotation/format changes create a correctly sized pool rather than stretching pixels.
        let rotated = try makeBuffer(kCVPixelFormatType_32BGRA, width: 64, height: 98)
        let copy = try #require(try pool.copy(rotated))
        #expect(CVPixelBufferGetWidth(copy) == 64 && CVPixelBufferGetHeight(copy) == 98)
    }

    @MainActor @Test func finderHistogramFollowsVisibleGateAndSession() throws {
        let sensor = try makeBuffer(kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, width: 192, height: 96)
        try #require(CVPixelBufferLockBaseAddress(sensor, []) == kCVReturnSuccess)
        let y = try #require(CVPixelBufferGetBaseAddressOfPlane(sensor, 0))
        let stride = CVPixelBufferGetBytesPerRowOfPlane(sensor, 0)
        for row in 0..<96 {
            let base = y.advanced(by: row * stride)
            memset(base, 0, 192)
            // The square crop contains only 18% gray and a one-stop brighter
            // patch. The black margins must never appear in its histogram.
            memset(base.advanced(by: 48), 118, 48)
            memset(base.advanced(by: 96), 162, 48)
        }
        CVPixelBufferUnlockBaseAddress(sensor, [])
        let image = CIImage(cvPixelBuffer: sensor)
        var recipe = PhotoRecipe(stock: .gold200, aspect: .square, portrait: true, mirror: true,
                                 savePlain: false, saveOriginal: false, seed: 17)
        let renderer = FilmPhotoRenderer()
        func reading(_ meter: CameraMeter, adjustment: Float = 0) throws -> CameraHistogram? {
            let frame = CameraFrame(image: image.oriented(.right), rotation: 90, meter: meter,
                                    quality: .normal, sensor: sensor, previewCorrection: adjustment, systemExposureOffset: 0)
            return try CameraHistogram(frame: frame, recipe: recipe, filmOffset: renderer.middleGrayOffset(recipe: recipe))
        }
        let meter = CameraMeter(iso: 100, seconds: 1 / 20, aperture: 2)
        #expect(abs(try #require(meter.ev100) - 6.322) < 0.001)
        let original = try #require(try reading(meter))
        #expect(CameraHistogramStyle.grayReading(-0.004) == "0.00")
        #expect(CameraHistogramStyle.grayReading(-1.256) == "−1.26")
        #expect(original.bins.count == 54 && original.bins[24] == 1 && original.bins[26] == 1)
        #expect(original.bins.reduce(0, +) == 2)
        let faster = try #require(try reading(CameraMeter(iso: 100, seconds: 1 / 40, aperture: 2), adjustment: -1))
        #expect(faster.bins == original.bins && abs(faster.grayEV - original.grayEV - 1) < 0.001)

        // The same two patches call for different exposure corrections.
        // Until the sensor actually changes, the grey line must stay put.
        let field = CGRect(x: 0.25, y: 0, width: 0.5, height: 1)
        let left = try #require(CameraMeteringMode.spot.region(in: field, at: CGPoint(x: 0.375, y: 0.5)))
        let right = try #require(CameraMeteringMode.spot.region(in: field, at: CGPoint(x: 0.625, y: 0.5)))
        var gray = CameraSampleMeter(region: left)
        var bright = CameraSampleMeter(region: right)
        var average = CameraSampleMeter(region: field)
        #expect(gray.update(sensor, time: 0, bias: 0, range: -3...3) == nil)
        let spotReading = bright.update(sensor, time: 0, bias: 0, range: -3...3)
        let averageReading = average.update(sensor, time: 0, bias: 0, range: -3...3)
        let darker = try #require(spotReading)
        let mixed = try #require(averageReading)
        #expect(darker < mixed && mixed < 0)
        #expect(bright.needsSample && average.needsSample)
        #expect(try reading(meter) == original)

        recipe.stock = .triX400
        let silver = try #require(try reading(meter))
        #expect(silver.bins == original.bins && abs(silver.grayEV - original.grayEV) > 0.1)
        // At 3200 K the blue glass balances GOLD. Only its two stops of
        // attenuation and ND4 remain relative to the daylight reference.
        recipe.stock = .gold200
        recipe.whiteBalanceKelvin = 3200
        recipe.pro = .init(filter: .blue80A, autoCorrectScan: false, nd: .nd4)
        let filtered = try #require(try reading(meter))
        #expect(filtered.bins == original.bins && abs(filtered.grayEV - original.grayEV - 4) < 0.001)
        recipe.cropZoom = 1
        recipe.aspect = .wide
        #expect(try #require(try reading(meter)).bins[0] > 0)
        recipe.cropZoom = 2
        #expect(try #require(try reading(meter)).bins[0] == 0)
        #expect(try reading(CameraMeter(aperture: 0)) == nil)

        let view = NegativeMetalView(worker: NegativeMetalRenderer())
        let lens = UUID()
        var updates: [CameraHistogram] = []
        view.histogramUpdated = { updates.append($0) }
        view.show(.finder(image, sessionID: lens), base: nil, look: .neutral, histogram: original)
        let first = view.beginSubmission()
        let newer = CIImage(color: .white).cropped(to: image.extent)
        view.show(.finder(newer, sessionID: lens), base: nil, look: .neutral, histogram: faster)
        view.complete(first, result: .rendered())
        #expect(updates == [original])
        let outgoing = view.beginSubmission()
        view.show(.finder(newer, sessionID: lens, transition: UUID()), base: nil, look: .neutral)
        view.complete(outgoing, result: .rendered())
        view.show(.finder(image, sessionID: lens), base: nil, look: .neutral, histogram: filtered)
        let oldLens = view.beginSubmission()
        view.show(.finder(image, sessionID: UUID()), base: nil, look: .neutral)
        view.complete(oldLens, result: .rendered())
        view.show(.frame(newer), base: nil, look: .neutral, histogram: filtered)
        view.complete(view.beginSubmission(), result: .rendered())
        #expect(updates == [original])

        // A late-mounted or rotated finder gets the existing frame without
        // waiting for another capture. Clear must reach only the replacement.
        let feed = CameraFeed()
        feed.frame = CameraFeed.Frame(image: image, transition: nil, histogram: original)
        var initial: [CameraHistogram?] = []
        feed.present = { frame, _ in initial.append(frame?.histogram) }
        feed.rendered(in: 0.01)
        let previousSession = feed.sessionID
        #expect(feed.presented && initial == [original])
        var replacement: [CameraHistogram?] = []
        feed.present = { frame, _ in replacement.append(frame?.histogram) }
        feed.frame = CameraFeed.Frame(image: newer, transition: nil, histogram: faster)
        feed.frame = nil
        #expect(replacement == [original, faster, nil] && initial == [original])
        #expect(!feed.presented && feed.sessionID != previousSession)
    }

    @Test func metalPreviewMatchesReferenceColorAndTopLeftOrientation() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let queue = try #require(device.makeCommandQueue())
        let context = CIContext(mtlCommandQueue: queue, options: [.workingColorSpace: NegativePixels.linear,
            .workingFormat: CIFormat.RGBAf, .cacheIntermediates: false])
        let extent = CGRect(x: 13, y: 17, width: 96, height: 64)
        let dark = CIImage(color: CIColor(red: 0.08, green: 0.12, blue: 0.2, alpha: 1, colorSpace: NegativePixels.linear)!).cropped(to: extent)
        let top = CIImage(color: CIColor(red: 0.6, green: 0.4, blue: 0.3, alpha: 1, colorSpace: NegativePixels.linear)!)
            .cropped(to: CGRect(x: 13, y: 49, width: 96, height: 32))
        let source = top.composited(over: dark)
        let base = NegativeBase(red: 0.6, green: 0.4, blue: 0.3, uneven: false)
        for calibration: NegativeBase? in [nil, base] {
            for size in [CGSize(width: 96, height: 64), CGSize(width: 48, height: 32)] {
                let width = Int(size.width), height = Int(size.height)
                let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: width, height: height, mipmapped: false)
                descriptor.storageMode = .shared; descriptor.usage = [.shaderRead, .shaderWrite, .renderTarget]
                let texture = try #require(device.makeTexture(descriptor: descriptor))
                let command = try #require(queue.makeCommandBuffer())
                try NegativeMetalRenderer.encode(.frame(source), appearance: .init(base: calibration),
                                                 texture: texture, context: context, command: command)
                command.commit(); command.waitUntilCompleted()
                #expect(command.status == .completed)
                var actual = [Float16](repeating: 0, count: width * height * 4)
                actual.withUnsafeMutableBytes { texture.getBytes($0.baseAddress!, bytesPerRow: width * 8, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0) }
                // Independent bitmap path is top-first, as are UIKit's drawable rows.
                let normalized = source.transformed(by: CGAffineTransform(translationX: -13, y: -17))
                let reference = try NegativePixels.preview(normalized, base: calibration, context: context, limit: size.width)
                let data = try #require(reference.dataProvider?.data)
                let bytes = try #require(CFDataGetBytePtr(data))
                var maxError: Float = 0
                for y in 0..<height { for x in 0..<width * 4 {
                    let offset = y * reference.bytesPerRow + x * 2
                    let bits = UInt16(bytes[offset]) | UInt16(bytes[offset + 1]) << 8
                    maxError = max(maxError, abs(Float(actual[y * width * 4 + x]) - Float(Float16(bitPattern: bits))))
                } }
                #expect(maxError < 0.002)
                // Explicit top/bottom color anchors catch a common shared-path vertical-flip bug.
                if calibration == nil {
                    #expect(abs(Float(actual[0]) - 0.6) < 0.002)
                    #expect(abs(Float(actual[(height - 1) * width * 4]) - 0.08) < 0.002)
                } else { #expect(Float(actual[0]) < 0.002 && Float(actual[(height - 1) * width * 4]) > 0.1) }
            }
        }
    }

    @Test func previewLooksPreserveTonalOrderAndUseTheCalibratedPositive() throws {
        let context = NegativePixels.context()
        let film = FilmPhotoRenderer()
        let bounds = CGRect(x: 0, y: 0, width: 1, height: 1)
        func read(_ image: CIImage) -> [Float] {
            var values = [Float](repeating: 0, count: 4)
            context.render(image, toBitmap: &values, rowBytes: 16, bounds: bounds, format: .RGBAf, colorSpace: NegativePixels.linear)
            return values
        }
        func pixel(_ rgb: (CGFloat, CGFloat, CGFloat), look: CameraFilmLook,
                   strength: Double = 1, base: NegativeBase? = nil, monochrome: Bool = false) throws -> [Float] {
            let color = try #require(CIColor(red: rgb.0, green: rgb.1, blue: rgb.2, alpha: 1, colorSpace: NegativePixels.linear))
            let source = CIImage(color: color).cropped(to: bounds)
            let style = NegativeMetalRenderer.Appearance(base: base, look: look, strength: strength, monochrome: monochrome)
            let image = try NegativeMetalRenderer.displayImage(.frame(source), appearance: style, size: bounds.size, film: film)
            return read(image)
        }
        for look in CameraFilmLook.allCases {
            let ramp = try [0.0, 0.04, 0.18, 0.5, 1.0].map { try pixel(($0, $0, $0), look: look)[0] }
            #expect(zip(ramp, ramp.dropFirst()).allSatisfy { $0 < $1 })
        }
        let colored: (CGFloat, CGFloat, CGFloat) = (0.6, 0.4, 0.3)
        for (shortcut, stock) in [(CameraFilmLook.softNegative, FilmStock.portra400),
                                  (.vividSlide, .e100), (.classicMono, .triX400)] {
            let alias = try pixel(colored, look: shortcut)
            let named = try pixel(colored, look: .film(stock))
            #expect(alias == named)
        }
        let mono = try pixel(colored, look: .classicMono)
        #expect(abs(mono[0] - mono[1]) < 0.002 && abs(mono[2] - mono[1]) < 0.002)
        let base = NegativeBase(red: 0.6, green: 0.4, blue: 0.3, uneven: false)
        let calibrated = try pixel(colored, look: .film(.portra400), base: base)
        let black = try pixel((0, 0, 0), look: .film(.portra400))
        for c in 0..<3 { #expect(abs(calibrated[c] - black[c]) < 0.003) }

        let shade: (CGFloat, CGFloat, CGFloat) = (0.12, 0.22, 0.15)
        let raw = try pixel(shade, look: .neutral)
        // A high-contrast pair distinguishes styling the reduced positive from averaging styled pixels.
        let left = CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: 1, height: 2))
        let pair = left.composited(over: CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 2, height: 2)))
        let tier = try NegativePixels.preview(pair, base: base, context: context, limit: 1)
        let tierInput = CIImage(cgImage: tier)
        let initial = read(tierInput)
        // The two halves are either fully white or fully black after
        // inversion. Reducing the negative first instead produces red ≈ 0.0068.
        #expect(initial.prefix(3).allSatisfy { abs($0 - 0.5) < 0.003 })
        let bitmap = try #require(context.createCGImage(pair, from: pair.extent, format: .RGBAh,
                                                       colorSpace: NegativePixels.linear))
        let scanned = NegativeFilePixels(cg: bitmap, space: NegativePixels.linear, orientation: 1)
        let striped = try scanned.preview(base: base, context: context, limit: 1)
        #expect(read(CIImage(cgImage: striped)).prefix(3).allSatisfy { abs($0 - 0.5) < 0.003 })
        for look in CameraFilmLook.allCases where look != .neutral {
            let reduced = read(try NegativeMetalRenderer.displayImage(.frame(pair),
                appearance: .init(base: base, look: look, strength: 0.5), size: bounds.size, film: film))
            let file = read(try film.applyLook(look, to: tierInput, strength: 0.5, frameSize: bounds.size))
            if look == .film(.gold200) {
                let fullFile = read(try film.applyLook(look, to: tierInput, strength: 1, frameSize: bounds.size))
                let fullLive = read(try NegativeMetalRenderer.displayImage(.frame(pair),
                    appearance: .init(base: base, look: look), size: bounds.size, film: film))
                #expect(read(tierInput) == initial)
                #expect(fullFile[0] > 0.05)
                for channel in 0..<3 {
                    #expect(abs(fullFile[channel] - fullLive[channel]) < 0.003)
                    #expect(abs(file[channel] - (initial[channel] + fullFile[channel]) * 0.5) < 0.003)
                }
            }
            for channel in 0..<3 {
                #expect(abs(reduced[channel] - file[channel]) < 0.003,
                        "\(look.rawValue), channel \(channel), live \(reduced), file \(file)")
            }
            let zero = try pixel(shade, look: look, strength: 0)
            let half = try pixel(shade, look: look, strength: 0.5)
            let full = try pixel(shade, look: look)
            for channel in 0..<3 {
                #expect(zero[channel] == raw[channel])
                #expect(abs(half[channel] - (raw[channel] + full[channel]) * 0.5) < 0.002)
            }
            let transparent = CIImage(color: .clear).cropped(to: bounds)
            let backed = read(try NegativeMetalRenderer.displayImage(.frame(transparent),
                appearance: .init(base: base, look: look), size: bounds.size, film: film))
            let white = try pixel((1, 1, 1), look: look)
            for channel in 0..<4 { #expect(abs(backed[channel] - white[channel]) < 0.002) }
        }
        let grayBase = try pixel(shade, look: .neutral, base: base, monochrome: true)
        #expect(abs(grayBase[0] - grayBase[2]) < 0.002)
        #expect(try pixel(shade, look: .neutral, monochrome: true) == raw)
    }

    @Test func cameraAndWorkbenchUseTheSameAppleGamutEmulsion() throws {
        let size = CGSize(width: 480, height: 320)
        let rect = CGRect(origin: .zero, size: size)
        let input = CIImage(color: CIColor(red: 0.26, green: 0.08, blue: 0.13, alpha: 1,
                                            colorSpace: NegativePixels.linear)!).cropped(to: rect)
        let camera = CIContext(options: [.workingColorSpace: CameraColor.working, .workingFormat: CIFormat.RGBAf])
        let finder = CIContext(options: [.workingColorSpace: CameraColor.working, .workingFormat: CIFormat.RGBAh])
        let tool = NegativePixels.context()
        let renderer = FilmPhotoRenderer()
        for stock in FilmStock.allCases {
            let recipe = PhotoRecipe(stock: stock, aspect: .classic, portrait: false, mirror: false,
                                     savePlain: false, saveOriginal: false, seed: 0x464646, whiteBalanceKelvin: 3200)
            let photo = try renderer.image(input, recipe: recipe, quality: .finalPhoto)
            let preview = try NegativeMetalRenderer.displayImage(.frame(input), appearance: .init(look: .film(stock)),
                                                                 size: size, film: renderer)
            func patch(_ image: CIImage, context: CIContext) -> [Float] {
                var rgba = [Float](repeating: 0, count: 4)
                context.render(image, toBitmap: &rgba, rowBytes: 16,
                               bounds: CGRect(x: 90, y: 120, width: 1, height: 1),
                               format: .RGBAf, colorSpace: NegativePixels.linear)
                return rgba
            }
            let rgb = patch(photo, context: camera)
            let displayed = patch(photo, context: finder)
            let compared = patch(preview, context: tool)
            #expect(zip(rgb, displayed).allSatisfy { abs($0 - $1) < 0.003 })
            #expect(zip(rgb, compared).allSatisfy { abs($0 - $1) < 0.003 })
        }
    }

    @Test func fileSliderReusesOnlyTheCurrentDevelopedTier() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let queue = try #require(device.makeCommandQueue())
        let ctx = CIContext(mtlCommandQueue: queue, options: [.workingColorSpace: NegativePixels.linear,
            .workingFormat: CIFormat.RGBAf, .cacheIntermediates: false])
        let film = FilmPhotoRenderer()
        let bounds = CGRect(x: 0, y: 0, width: 240, height: 160)
        let light = CIImage(color: CIColor(red: 0.8, green: 0.34, blue: 0.12)).cropped(to: bounds)
        // A top-only patch also catches flipped intermediates on the way
        // from the file tier to private textures, then the UIKit drawable.
        let dark = CIImage(color: .black).cropped(to: CGRect(x: 0, y: 80, width: 128, height: 80))
        let original = try NegativePixels.preview(dark.composited(over: light), context: ctx)
        let translucent = CIImage(color: CIColor(red: 0.6, green: 0.4, blue: 0.3, alpha: 0.5))
            .cropped(to: bounds)
        let replacement = try NegativePixels.preview(translucent, context: ctx)
        for image in [original, replacement] {
            let preview = FileFilmPreview(image: image, sceneReferred: false)
            for size in [bounds.size, CGSize(width: 120, height: 80)] {
                let width = Int(size.width), height = Int(size.height)
                let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: width,
                                                                    height: height, mipmapped: false)
                desc.storageMode = .shared
                desc.usage = [.shaderRead, .shaderWrite, .renderTarget]
                let target = try #require(device.makeTexture(descriptor: desc))
                for look in [CameraFilmLook.film(.portra400), .classicMono, .softNegative] {
                    for strength in [1.0, 0.35, 0.8, 0.0] {
                        let style = NegativeMetalRenderer.Appearance(look: look, strength: strength)
                        let command = try #require(queue.makeCommandBuffer())
                        try NegativeMetalRenderer.encode(.file(preview), appearance: style, texture: target,
                                                         context: ctx, command: command, film: film)
                        command.commit()
                        command.waitUntilCompleted()
                        try #require(command.status == .completed)
                        var actual = [Float16](repeating: 0, count: width * height * 4)
                        actual.withUnsafeMutableBytes { bytes in
                            target.getBytes(bytes.baseAddress!, bytesPerRow: width * 8,
                                            from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
                        }
                        let uncached = try NegativeMetalRenderer.displayImage(.frame(preview.source), appearance: style,
                                                                             size: size, film: film)
                        var expected = [Float16](repeating: 0, count: actual.count)
                        try expected.withUnsafeMutableBytes { bytes in
                            try NegativePixels.renderBitmap(uncached, context: ctx, toBitmap: bytes.baseAddress!,
                                rowBytes: width * 8, bounds: uncached.extent, format: .RGBAh, colorSpace: NegativePixels.linear)
                        }
                        let error = zip(actual, expected).reduce(Float(0)) { max($0, abs(Float($1.0) - Float($1.1))) }
                        #expect(error < 0.002)
                    }
                }
            }
        }
    }

    @Test func sharedFilmRendererReceivesCalibratedCameraRamps() throws {
        let film = FilmPhotoRenderer()
        let context = NegativePixels.context()
        let base = NegativeBase(red: 0.6, green: 0.4, blue: 0.3, uneven: false)
        let width = 256, height = 2
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        func pixels(_ image: CIImage) throws -> [Float] {
            var values = [Float](repeating: 0, count: width * height * 4)
            try values.withUnsafeMutableBytes { bytes in
                try NegativePixels.renderBitmap(image, context: context, toBitmap: bytes.baseAddress!,
                    rowBytes: width * 16, bounds: bounds, format: .RGBAf, colorSpace: NegativePixels.linear)
            }
            return values
        }
        for format in [kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
                       kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, kCVPixelFormatType_32BGRA] {
            let buffer = try makeBuffer(format, width: width, height: height)
            try #require(CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess)
            if format == kCVPixelFormatType_32BGRA {
                let bytes = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt8.self)
                for row in 0..<height {
                    let offset = row * CVPixelBufferGetBytesPerRow(buffer)
                    for x in 0..<width {
                        let pixel = offset + 4 * x
                        bytes[pixel] = UInt8(x / 2)
                        bytes[pixel + 1] = UInt8(255 - x)
                        bytes[pixel + 2] = UInt8(x)
                        bytes[pixel + 3] = 255
                    }
                }
            } else {
                let luma = CVPixelBufferGetBaseAddressOfPlane(buffer, 0)!.assumingMemoryBound(to: UInt8.self)
                for row in 0..<height {
                    let offset = row * CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
                    for x in 0..<width {
                        luma[offset + x] = UInt8(format == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange ? x : 16 + x * 219 / 255)
                    }
                }
                memset(CVPixelBufferGetBaseAddressOfPlane(buffer, 1), 128, width)
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            let source = CIImage(cvPixelBuffer: buffer)
            if format != kCVPixelFormatType_32BGRA { try #require(source.isOpaque) }
            for monochrome in [false, true] {
                let positive = NegativePixels.positive(source, base: base, monochrome: monochrome)
                for look in [CameraFilmLook.film(.portra400), .film(.ektar100), .film(.e100)] {
                    for strength in [0.0, 0.5, 1.0] {
                        let style = NegativeMetalRenderer.Appearance(base: base, look: look, strength: strength,
                                                                      monochrome: monochrome)
                        let preview = try NegativeMetalRenderer.displayImage(.frame(source), appearance: style, size: bounds.size, film: film)
                        let actual = try pixels(preview)
                        let expected = try pixels(film.applyLook(look, to: positive, strength: strength, frameSize: bounds.size))
                        #expect(zip(actual, expected).allSatisfy { abs($0 - $1) < 0.002 })
                    }
                }
            }
        }
    }

    @Test func finderSchedulingPreservesTheDevelopedTexture() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let queue = try #require(device.makeCommandQueue())
        let context = CIContext(mtlCommandQueue: queue, options: [.workingColorSpace: CameraColor.working,
            .workingFormat: CIFormat.RGBAh, .cacheIntermediates: false])
        try NegativeMetalRenderer.prepareFinder(stock: .gold200, device: device, context: context)
        let width = 157, height = 103
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: width,
                                                                   height: height, mipmapped: false)
        descriptor.storageMode = .shared
        descriptor.usage = [.shaderRead, .shaderWrite, .renderTarget]
        let target = try #require(device.makeTexture(descriptor: descriptor))
        let session = UUID()
        let renderer = FilmPhotoRenderer()
        // A dropped preview must return its only buffer even though the
        // renderer keeps the bicubic settings for the next frame.
        let pool = NegativeCameraBufferPool(capacity: 1)
        let source = try makeBuffer(kCVPixelFormatType_32BGRA, width: 366, height: 244)
        try autoreleasepool {
            let buffer = try #require(try pool.copy(source))
            let recipe = PhotoRecipe(stock: .gold200, aspect: .classic, portrait: false, mirror: false,
                                     savePlain: false, saveOriginal: false, seed: 17)
            _ = try renderer.framedLight(CIImage(cvPixelBuffer: buffer), recipe: recipe, longEdge: 192)
        }
        #expect(try pool.copy(source) != nil)
        func read() -> Data {
            var bytes = Data(count: width * height * 8)
            bytes.withUnsafeMutableBytes {
                target.getBytes($0.baseAddress!, bytesPerRow: width * 8,
                                from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
            }
            return bytes
        }
        // Exercise both a fractional bicubic reduction and a 2x average
        // followed by a fractional resize, then fit the print to the drawable.
        for (side, stock) in [(366, FilmStock.gold200), (480, .portra400)] {
            let area = CGRect(x: 0, y: 0, width: side, height: side * 2 / 3)
            let patch = CIImage(color: CIColor(red: 0.039089, green: 0.592597, blue: 0.307406,
                                               alpha: 1, colorSpace: CameraColor.working)!)
            let input = patch.cropped(to: CGRect(x: 20, y: 17, width: 111, height: 89))
                .composited(over: CIImage(color: .white).cropped(to: area))
            let recipe = PhotoRecipe(stock: stock, aspect: .classic, portrait: false, mirror: true,
                                     savePlain: false, saveOriginal: false, seed: 17, signal: .appleLog2)
            let light = try renderer.framedLight(input, recipe: recipe, longEdge: 192)
            let image = try renderer.develop(appleLight: light, recipe: recipe, quality: .normal,
                                             frameSize: light.extent.size, clippedHighlights: false)
            let task = try NegativeMetalRenderer.encode(.finder(image, sessionID: session), appearance: .init(),
                texture: target, context: context, command: nil, displaySpace: CameraColor.drawable)
            _ = try task.waitUntilCompleted()
            let finder = read()
            // Render the same graph using the previous single-buffer path.
            let command = try #require(queue.makeCommandBuffer())
            try NegativeMetalRenderer.encode(.frame(image), appearance: .init(), texture: target,
                                             context: context, command: command, displaySpace: CameraColor.drawable)
            command.commit()
            command.waitUntilCompleted()
            try #require(command.status == .completed)
            #expect(finder == read())
        }
    }

    @Test func completedGPUFramesReleaseNativePoolStorage() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let queue = try #require(device.makeCommandQueue())
        let context = CIContext(mtlCommandQueue: queue, options: [.workingColorSpace: NegativePixels.linear,
            .workingFormat: CIFormat.RGBAf, .cacheIntermediates: false])
        let source = try makeBuffer(kCVPixelFormatType_420YpCbCr8BiPlanarFullRange)
        CVPixelBufferLockBaseAddress(source, [])
        for plane in 0..<2 {
            memset(CVPixelBufferGetBaseAddressOfPlane(source, plane), 128,
                   CVPixelBufferGetBytesPerRowOfPlane(source, plane) * CVPixelBufferGetHeightOfPlane(source, plane))
        }
        CVPixelBufferUnlockBaseAddress(source, [])
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: 98, height: 64, mipmapped: false)
        descriptor.usage = [.shaderRead, .shaderWrite, .renderTarget]
        let texture = try #require(device.makeTexture(descriptor: descriptor))
        let pool = NegativeCameraBufferPool(capacity: 3)
        for _ in 0..<60 {
            try autoreleasepool {
                // CI/Metal must release old inputs; otherwise this bounded pool stalls after three frames.
                let copied = try #require(try pool.copy(source))
                let image = CIImage(cvPixelBuffer: copied)
                let command = try #require(queue.makeCommandBuffer())
                let base = NegativeBase(red: 0.6, green: 0.4, blue: 0.3, uneven: false)
                try NegativeMetalRenderer.encode(.frame(image), appearance: .init(base: base),
                                                 texture: texture, context: context, command: command)
                command.commit(); command.waitUntilCompleted()
                #expect(command.status == .completed)
                withExtendedLifetime(image) {}
            }
        }
        // The finder lets CI split development across multiple commands.
        // More than a pool's worth of real YUV inputs must still recycle.
        let finder = CIContext(mtlCommandQueue: queue, options: [.workingColorSpace: CameraColor.working,
            .workingFormat: CIFormat.RGBAh, .cacheIntermediates: false])
        let film = FilmPhotoRenderer()
        let recipe = PhotoRecipe(stock: .gold200, aspect: .classic, portrait: false, mirror: false,
                                 savePlain: false, saveOriginal: false, seed: 17)
        let session = UUID()
        for _ in 0..<6 {
            try autoreleasepool {
                let copied = try #require(try pool.copy(source))
                let image = try film.finderImage(CIImage(cvPixelBuffer: copied), recipe: recipe, quality: .minimum)
                let task = try NegativeMetalRenderer.encode(.finder(image, sessionID: session), appearance: .init(),
                    texture: texture, context: finder, command: nil, displaySpace: CameraColor.drawable)
                _ = try task.waitUntilCompleted()
                withExtendedLifetime(image) {}
            }
        }
        pool.flush()
        #expect(try pool.copy(source) != nil)
    }

    @Test func callbackJitterDoesNotDiscardThirtyFPSMediaFrames() {
        var cadence = NegativeFrameCadence()
        var oldLastArrival = -Double.infinity
        var oldCount = 0, delivered = 0
        for frame in 0..<300 {
            // Stable camera timestamps, but alternating one-millisecond queue latency.
            let timestamp = CMTime(value: Int64(frame), timescale: 30)
            let arrival = timestamp.seconds + (frame.isMultiple(of: 2) ? 0.001 : 0)
            if arrival - oldLastArrival >= 1.0 / 30 { oldLastArrival = arrival; oldCount += 1 }
            if cadence.shouldDeliver(timestamp, fps: 30) { delivered += 1 }
        }
        #expect(delivered == 300)
        #expect(oldCount < 200)
    }

    @Test func reducedRatesStayEvenAcrossRoundingGapsAndRateChanges() {
        for fps in [15.0, 10.0] {
            var cadence = NegativeFrameCadence()
            let accepted = (0..<300).filter { frame in
                // Slight source-clock rounding cannot shift the cadence by a whole frame.
                let seconds = Double(frame) / 30 + (frame.isMultiple(of: 2) ? 0.00001 : -0.00001)
                return cadence.shouldDeliver(CMTime(seconds: seconds, preferredTimescale: 1_000_000), fps: fps)
            }
            #expect(accepted == Array(stride(from: 0, to: 300, by: Int(30 / fps))))
        }
        var cadence = NegativeFrameCadence()
        // A fresh locked sample bypasses throttling; missing frames do not create a burst.
        let decisions = [
            cadence.shouldDeliver(CMTime(value: 0, timescale: 30), fps: 15),
            cadence.shouldDeliver(CMTime(value: 1, timescale: 30), fps: 15),
            cadence.shouldDeliver(CMTime(value: 1, timescale: 30), fps: 15, force: true),
            cadence.shouldDeliver(CMTime(value: 300, timescale: 30), fps: 15),
            cadence.shouldDeliver(CMTime(value: 301, timescale: 30), fps: 15),
            cadence.shouldDeliver(CMTime(value: 302, timescale: 30), fps: 30),
            cadence.shouldDeliver(.zero, fps: 30),
            cadence.shouldDeliver(.invalid, fps: 30)
        ]
        #expect(decisions == [true, false, true, true, false, true, true, false])
    }

    @Test func pixelFormatSelectionUsesOnlyAdvertisedFormats() {
        let full = kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        let video = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        let bgra = kCVPixelFormatType_32BGRA
        #expect(NegativeCapturePixelFormat.preferred(in: [bgra, video, full]) == full)
        #expect(NegativeCapturePixelFormat.preferred(in: [bgra, video]) == video)
        #expect(NegativeCapturePixelFormat.preferred(in: [bgra]) == bgra)
        #expect(NegativeCapturePixelFormat.preferred(in: []) == nil)
    }

    @Test func nativeYUVKeepsLinearSamplingAndFullResolution() throws {
        let context = NegativePixels.context()
        var bases: [NegativeBase] = []
        for fullRange in [true, false] {
            var optionalBuffer: CVPixelBuffer?
            let format = fullRange ? kCVPixelFormatType_420YpCbCr8BiPlanarFullRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
            #expect(CVPixelBufferCreate(nil, 96, 64, format,
                [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &optionalBuffer) == kCVReturnSuccess)
            let buffer = try #require(optionalBuffer)
            CVPixelBufferLockBaseAddress(buffer, [])
            // Equivalent neutral mid-gray in full-range and video-range Y'CbCr.
            memset(CVPixelBufferGetBaseAddressOfPlane(buffer, 0), fullRange ? 128 : 126,
                CVPixelBufferGetBytesPerRowOfPlane(buffer, 0) * 64)
            memset(CVPixelBufferGetBaseAddressOfPlane(buffer, 1), 128,
                CVPixelBufferGetBytesPerRowOfPlane(buffer, 1) * 32)
            CVPixelBufferUnlockBaseAddress(buffer, [])
            CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
            CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
            CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
            let image = CIImage(cvPixelBuffer: buffer)
            let cg = try #require(context.createCGImage(image, from: image.extent, format: .RGBAh, colorSpace: NegativePixels.linear))
            #expect(cg.width == 96 && cg.height == 64 && cg.bitsPerComponent == 16)
            let retained = CIImage(cgImage: cg)
            let base = try NegativePixels.sample(retained, point: CGPoint(x: 0.5, y: 0.5), context: context)
            #expect(abs(base.red - base.green) < 0.01 && abs(base.green - base.blue) < 0.01)
            #expect(base.red > 0.15 && base.red < 0.35)
            bases.append(base)
            let positive = try NegativePixels.preview(retained, base: base, context: context, limit: 96)
            #expect(positive.width == 96 && positive.height == 64)
        }
        #expect(abs(bases[0].red - bases[1].red) < 0.01)
    }
}
#endif
