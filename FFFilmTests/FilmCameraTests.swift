#if os(iOS)
import AVFoundation
import CoreImage
import CoreMedia
import CoreVideo
import ImageIO
import SwiftUI
import Testing
import UIKit
@testable import FFFilm

@Suite(.serialized)
@MainActor
struct FilmCameraTests {
    private let context = CIContext(options: [.workingColorSpace: CameraColor.working,
                                              .workingFormat: CIFormat.RGBAf, .cacheIntermediates: false])

    private func input(width: Int = 480, height: Int = 360) -> CIImage {
        let size = CGRect(x: 0, y: 0, width: width, height: height)
        let left = CIImage(color: CIColor(red: 0.83, green: 0.05, blue: 0.03))
            .cropped(to: CGRect(x: 0, y: 0, width: width / 2, height: height))
        return left.composited(over: CIImage(color: CIColor(red: 0.03, green: 0.05, blue: 0.75)).cropped(to: size))
    }

    private func rgb(_ image: CIImage, x: CGFloat, y: CGFloat) -> [Float] {
        var pixel = [Float](repeating: 0, count: 4)
        context.render(image, toBitmap: &pixel, rowBytes: 16, bounds: CGRect(x: x, y: y, width: 1, height: 1),
                       format: .RGBAf, colorSpace: CameraColor.working)
        return Array(pixel.prefix(3))
    }

    private func recipe(_ stock: FilmStock = .gold200) -> PhotoRecipe {
        PhotoRecipe(stock: stock, aspect: .classic, portrait: false, mirror: false,
                    savePlain: false, saveOriginal: false, seed: 0x32123456)
    }

    private func jpeg() throws -> Data {
        try #require(context.jpegRepresentation(of: input(), colorSpace: CameraColor.display))
    }

    private func waitFor(_ predicate: () -> Bool) async throws {
        for _ in 0..<500 {
            if predicate() { return }
            try await Task.sleep(for: .milliseconds(30))
        }
        Issue.record("Timed out waiting for the real render and delivery tasks")
    }

    private func logInput(_ image: CIImage, recipe: PhotoRecipe) -> CIImage {
        let light = CameraColor.appleLight(image, signal: recipe.signal)
        return CameraColor.logCoordinates(CameraColor.adaptedLight(light, recipe: recipe))
    }

    @Test func appleLogReferencePointsAndWideGamutInput() throws {
        // Independent reference samples from the Apple Log Profile transfer function.
        for (light, code) in [(0.0, 0.15047645), (0.01, 0.20855532), (0.18, 0.48827246),
                              (1.0, 0.69455298), (4.0, 0.86467598), (12.0, 1.0)] {
            #expect(abs(CameraColor.encode(light) - code) < 0.000001)
            #expect(abs(CameraColor.decode(code) - light) < 0.00001)
        }
        let gray = CIImage(color: CIColor(red: 0.18, green: 0.18, blue: 0.18, alpha: 1,
                                          colorSpace: CameraColor.working)!).cropped(to: CGRect(x: 0, y: 0, width: 50, height: 50))
        let encoded = logInput(gray, recipe: recipe())
        for value in rgb(encoded, x: 20, y: 20) { #expect(abs(value - 0.48827246) < 0.002) }
        // A Display P3 red has significant green in the larger BT.2020 basis.
        let red = CIImage(color: CIColor(red: 1, green: 0, blue: 0, alpha: 1, colorSpace: CameraColor.display)!)
            .cropped(to: gray.extent)
        let linear = rgb(red, x: 20, y: 20)
        #expect(abs(linear[0] - 0.7538) < 0.004)
        #expect(abs(linear[1] - 0.0457) < 0.004)
        var native = recipe()
        native.signal = .appleLog
        let bypass = logInput(encoded, recipe: native)
        #expect(abs(rgb(bypass, x: 20, y: 20)[0] - 0.48827246) < 0.002)

        // Independent colour-science reference. Krystek chromaticities and
        // Bradford adaptation of 18% grey from 3200 K to 5600 K in Apple Gamut.
        var tungsten = recipe(.cine800t)
        tungsten.whiteBalanceKelvin = 3200
        let neutral = rgb(logInput(gray, recipe: tungsten), x: 20, y: 20)
        for channel in neutral { #expect(abs(channel - 0.48827246) < 0.002) }
        tungsten.whiteBalanceKelvin = 5600
        let day = rgb(logInput(gray, recipe: tungsten), x: 20, y: 20)
        tungsten.signal = .appleLog
        let logDay = rgb(logInput(encoded, recipe: tungsten), x: 20, y: 20)
        let expected: [Float] = [0.47547501, 0.51270754, 0.58064402]
        for i in expected.indices {
            #expect(abs(day[i] - expected[i]) < 0.002)
            #expect(abs(logDay[i] - day[i]) < 0.002)
        }
    }

    @Test func proFiltersBalanceTheIntendedLightAndCostRealExposure() throws {
        let source = CIImage(color: CIColor(red: 0.18, green: 0.18, blue: 0.18, alpha: 1, colorSpace: CameraColor.working)!)
            .cropped(to: CGRect(x: 0, y: 0, width: 32, height: 32))
        let light = CameraColor.appleLight(source, signal: .photo)
        func exposure(_ stock: FilmStock, _ kelvin: Float, _ filter: FilmFilter?, nd: FilmND = .clear) -> [Float] {
            var request = recipe(stock)
            request.whiteBalanceKelvin = kelvin
            request.pro = filter.map { PhotoRecipe.Pro(filter: $0, autoCorrectScan: false, nd: nd) }
            return rgb(CameraColor.adaptedLight(light, recipe: request), x: 10, y: 10).map { $0 * 12 }
        }
        let automatic = exposure(.gold200, 3200, nil)
        #expect(automatic.allSatisfy { abs($0 - 0.18) < 0.0001 })
        let warm = exposure(.gold200, 3200, .clear)
        #expect(warm[0] > warm[1] && warm[1] > warm[2])
        // GOLD 200 under 3200 K with 80A meters at EI 50 (Kodak E-7022).
        let blue = exposure(.gold200, 3200, .blue80A)
        #expect(blue.allSatisfy { abs($0 - 0.045) < 0.0001 })
        let cool = exposure(.cine800t, 5500, .clear)
        #expect(cool[2] > cool[1] && cool[1] > cool[0])
        let amber = exposure(.cine800t, 5500, .amber85B)
        #expect(amber.allSatisfy { abs($0 - 0.113393) < 0.0001 })
        let mild = exposure(.cine800t, 5500, .amber85)
        #expect(mild[2] > amber[2] && mild[0] < amber[0])
        // A warming filter can also be used deliberately on daylight film.
        let creative = exposure(.portra400, 5500, .amber85)
        #expect(creative[0] > creative[2])
        #expect(exposure(.triX400, 3200, .clear) == exposure(.triX400, 5500, .clear))
        let neutral = exposure(.gold200, 5500, .clear, nd: .nd8)
        #expect(neutral.allSatisfy { abs($0 - 0.0225) < 0.0001 })
        let stacked = exposure(.cine800t, 5500, .amber85, nd: .nd2)
        #expect(zip(stacked, mild).allSatisfy { abs(2 * $0 - $1) < 0.0001 })
        let deep = exposure(.cine800t, 5500, .amber85, nd: .nd64)
        #expect(zip(deep, mild).allSatisfy { abs(64 * $0 - $1) < 0.0001 })
        let silver = exposure(.triX400, 3200, .clear, nd: .nd64)
        for channel in silver {
            #expect(abs(channel - 0.0028125) < 0.00001, "TRI-X with ND64 measured \(channel)")
        }
        // The finder and still contexts use half-float intermediates.
        var halfRecipe = recipe(.gold200)
        halfRecipe.whiteBalanceKelvin = 5500
        halfRecipe.pro = .init(filter: .clear, autoCorrectScan: false, nd: .nd64)
        let half = CIContext(options: [.workingColorSpace: CameraColor.working, .workingFormat: CIFormat.RGBAh])
        var pixel = SIMD4<Float>()
        half.render(CameraColor.adaptedLight(light, recipe: halfRecipe), toBitmap: &pixel, rowBytes: 16,
                    bounds: CGRect(x: 10, y: 10, width: 1, height: 1), format: .RGBAf, colorSpace: CameraColor.working)
        for channel in [pixel.x, pixel.y, pixel.z] { #expect(abs(12 * channel - 0.0028125) < 0.00001) }
    }

    @Test(arguments: [false, true])
    func tintAdjustsFinderAndSavedPrints(scanCorrection: Bool) async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let card = CIImage(color: CIColor(red: 0.18, green: 0.18, blue: 0.18, alpha: 1, colorSpace: CameraColor.working)!)
            .cropped(to: CGRect(x: 0, y: 0, width: 192, height: 128))
        let original = try #require(context.jpegRepresentation(of: card, colorSpace: CameraColor.display))
        let file = folder.appending(path: "original.jpg")
        try original.write(to: file)
        let source = try #require(CameraColor.source(file, signal: .photo))
        let renderer = FilmPhotoRenderer()
        var request = recipe(.portra400)
        request.savePlain = true
        request.saveOriginal = true
        request.whiteBalanceKelvin = 4700
        if scanCorrection { request.pro = .init(filter: .clear, autoCorrectScan: true) }
        func patch(_ image: CIImage) -> [Float] {
            let center = CGRect(x: image.extent.midX - 16, y: image.extent.midY - 16, width: 32, height: 32)
            let mean = image.applyingFilter("CIAreaAverage", parameters: [kCIInputExtentKey: CIVector(cgRect: center)])
            return rgb(mean, x: 0, y: 0)
        }
        var previous: [Float]?
        for (index, tint) in [-100, 0, 100].enumerated() {
            request.tint = tint
            let finder = patch(try renderer.finderImage(source, recipe: request, quality: .normal))
            if let previous {
                #expect(finder[0] / finder[1] > previous[0] / previous[1] + 0.02)
                #expect(finder[2] / finder[1] > previous[2] / previous[1] + 0.02)
            }
            previous = finder
            let choices = try await StockThumbnails(source: source, recipe: request).thumbnails([request.stock])
            let thumbnail = patch(CIImage(cgImage: try #require(choices[request.stock])))
            #expect(zip(thumbnail, finder).allSatisfy { abs($0 - $1) < 0.02 })
            let shot = CameraShot(id: UUID(), date: Date(), recipe: request, position: RollPosition(exposures: index))
            let outputs = try renderer.render(shot: shot, source: file)
            try #require(outputs.count == 3 && outputs.last == file)
            for output in outputs.prefix(2) {
                let printPatch = patch(try #require(CIImage(contentsOf: output)))
                #expect(zip(printPatch, finder).allSatisfy { abs($0 - $1) < 0.02 })
            }
        }
        #expect(try Data(contentsOf: file) == original)
    }

    @Test(arguments: [FilmStock.gold200, .portra400, .cine800t, .e100])
    func scanCorrectionApproachesTheStockPrintWithoutCancellingFilterLoss(stock: FilmStock) throws {
        let renderer = FilmPhotoRenderer()
        let gray = CIImage(color: CIColor(red: 0.18, green: 0.18, blue: 0.18, alpha: 1, colorSpace: CameraColor.working)!)
            .cropped(to: CGRect(x: 0, y: 0, width: 96, height: 64))
        func printGray(_ kelvin: Float, _ filter: FilmFilter, correct: Bool, nd: FilmND = .clear) throws -> [Float] {
            var request = recipe(stock)
            request.whiteBalanceKelvin = kelvin
            request.pro = .init(filter: filter, autoCorrectScan: correct, nd: nd)
            let printImage = try renderer.image(gray, recipe: request, quality: .finalPhoto)
            let mean = printImage.applyingFilter("CIAreaAverage", parameters: [
                kCIInputExtentKey: CIVector(cgRect: printImage.extent)
            ])
            return rgb(mean, x: 0, y: 0)
        }
        let tungsten = stock == .cine800t
        let reference = try printGray(tungsten ? 3200 : 5500, .clear, correct: false)
        let kelvin: Float = tungsten ? 5500 : 3200
        let cast = try printGray(kelvin, .clear, correct: false)
        let corrected = try printGray(kelvin, .clear, correct: true)
        let balanced = try printGray(tungsten ? 3200 : 5500, .clear, correct: true)
        let filtered = try printGray(kelvin, tungsten ? .amber85B : .blue80A, correct: true)
        func distance(_ patch: [Float]) -> Float {
            zip(patch, reference).reduce(Float.zero) { $0 + abs($1.0 - $1.1) }
        }
        #expect(distance(cast) > 0.01)
        #expect(distance(corrected) < distance(cast) * 0.5)
        #expect(distance(balanced) < 0.001)
        #expect(filtered.reduce(0, +) < reference.reduce(0, +) * 0.9)
        // Changing only ND must invalidate the cached scan chart. Correction
        // should approach the darker reference exposed at the stock's white point.
        let darker = try printGray(tungsten ? 3200 : 5500, .clear, correct: false, nd: .nd4)
        _ = try printGray(kelvin, .clear, correct: true)
        let correctedND = try printGray(kelvin, .clear, correct: true, nd: .nd4)
        #expect(darker.reduce(0, +) < reference.reduce(0, +) * 0.9)
        #expect(zip(correctedND, darker).allSatisfy { abs($0 - $1) < 0.01 })
    }

    @Test func histogramGrayPredictsTheDevelopedCard() throws {
        let renderer = FilmPhotoRenderer()
        // Expose a neutral card at the indicated EV, then measure the actual
        // finder print, including grain. This also checks the sign of the offset.
        @discardableResult
        func check(_ request: PhotoRecipe) throws -> Float {
            let offset = try renderer.middleGrayOffset(recipe: request)
            let level = CGFloat(0.18 * exp2(offset))
            let color = CIColor(red: level, green: level, blue: level, alpha: 1, colorSpace: CameraColor.working)!
            let card = CIImage(color: color).cropped(to: CGRect(x: 0, y: 0, width: 192, height: 128))
            let print = try renderer.finderImage(card, recipe: request, quality: .normal)
            let average = print.applyingFilter("CIAreaAverage", parameters: [kCIInputExtentKey: CIVector(cgRect: print.extent)])
            let channels = rgb(average, x: 0, y: 0)
            let y = 0.2627 * channels[0] + 0.6780 * channels[1] + 0.0593 * channels[2]
            #expect(abs(y - 0.18) < 0.01, "\(request.stock) at \(request.whiteBalanceKelvin) K: \(offset) EV gave Y \(y)")
            return offset
        }
        for stock in FilmStock.allCases { try check(recipe(stock)) }
        var trimmed = recipe(.portra400)
        for tint in [-100, 100, 0] {
            trimmed.tint = tint
            try check(trimmed)
        }
        var tungsten = recipe(.cine800t)
        tungsten.whiteBalanceKelvin = 3200
        let balanced = try check(tungsten)
        tungsten.whiteBalanceKelvin = 5550
        let daylight = try check(tungsten)
        #expect(abs(daylight - balanced) > 0.01)
        tungsten.pro = .init(filter: .clear, autoCorrectScan: true)
        let corrected = try check(tungsten)
        #expect(abs(corrected - balanced) < abs(daylight - balanced))
        // With this strong blue cast, scan correction puts the crossing
        // more than three stops above the combined glass loss.
        tungsten.whiteBalanceKelvin = 6850
        tungsten.pro = .init(filter: .blue80A, autoCorrectScan: true, nd: .nd4)
        try check(tungsten)
        tungsten.tint = 65
        try check(tungsten)
        var silver = recipe(.triX400)
        silver.pro = .init(filter: .blue80A, autoCorrectScan: false, nd: .nd64)
        try check(silver)
    }

    @Test(arguments: [false, true])
    func virtualZoomUsesTheAvailablePhysicalLenses(includesTelephoto: Bool) {
        let wide = CameraLens(id: "wide", nameKey: "wide", front: false, cropZoom: 2)
        let tele = CameraLens(id: "tele", nameKey: "tele", front: false, factor: 5, cropZoom: 2)
        let ultra = CameraLens(id: "ultra", nameKey: "ultra", front: false, factor: 0.5)
        let automatic = CameraLens(id: "macro", nameKey: "macro", front: false,
                                   constituentIDs: includesTelephoto ? ["ultra", "wide", "tele"] : ["ultra", "wide"])
        let setup = CameraSetup(lenses: [wide, tele, ultra, automatic], lens: automatic, signal: .photo,
                                p3: true, dimensions: .init(width: 4000, height: 3000), iso: nil, seconds: nil,
                                bias: -2...2, maxZoom: 8, manualFocus: false, focusPoint: true, locks: [])

        // A button and a dial settling at 5× must choose the same device.
        let destination = includesTelephoto ? automatic : tele
        #expect(setup.lens(for: tele, at: 5) == destination)
        #expect(setup.lens(for: 5) == destination)
        #expect(setup.stop(at: 5)?.lens == (includesTelephoto ? tele : wide))
        #expect(setup.lens(for: wide, at: 2) == automatic)
        #expect(setup.magnification(0.5) == 0.5 && setup.lens(for: 0.5) == ultra)
        #expect(setup.lens(for: ultra, at: 0.5) == ultra)
        // Even a constituent's native crop may exceed the virtual format's zoom limit.
        #expect(setup.magnification(10) == 10 && setup.lens(for: 10) == tele)
        #expect(setup.lens(for: tele, at: 10) == tele)
    }

    @Test func stillSettingsRequestLargestNativePhotoAndRespectExposure() throws {
        let bayer = kCVPixelFormatType_14Bayer_BGGR
        let linear = kCVPixelFormatType_64RGBALE
        let available = StillPhotoFormats(rawTypes: [bayer, linear], jpeg: true)
        #expect(available.signals == [.proRAW, .bayerRAW, .photo])
        let basic = StillPhotoFormats(rawTypes: [bayer], jpeg: true)
        #expect(basic.signals == [.bayerRAW, .photo])
        let initial = StillPhotoRequest(signals: CameraSignal.automatic, supportsProRAW: true)
        #expect(initial.enablesProRAW)
        #expect(try initial.resolve(available, baseZoom: 1).signal == .proRAW)
        #expect(throws: CameraPhotoError.unavailable) { try initial.resolve(basic, baseZoom: 1) }
        let fallback = StillPhotoRequest(signals: [.bayerRAW, .photo], supportsProRAW: true)
        #expect(!fallback.enablesProRAW)
        let choice = try fallback.resolve(basic, baseZoom: 1)
        #expect(choice.signal == .bayerRAW && choice.menu == [.proRAW, .bayerRAW, .photo])
        #expect(try fallback.resolve(basic, baseZoom: 2).signal == .photo)
        let explicit = StillPhotoRequest(signals: [.photo], supportsProRAW: true)
        #expect(!explicit.enablesProRAW)
        #expect(try explicit.resolve(basic, baseZoom: 1).signal == .photo)
        let jpegOnly = StillPhotoFormats(rawTypes: [], jpeg: true)
        #expect(jpegOnly.signals == [.photo])
        let largest = try #require(StillPhotoFormats.largest([
            .init(width: 4032, height: 3024), .init(width: 8064, height: 6048),
            .init(width: 8192, height: 4320), .init(width: 5712, height: 4284)
        ]))
        #expect(largest.width == 8064 && largest.height == 6048)
        // Coming back from a one-second exposure must restore intermediate
        // slow stops too. Never request an unsupported interval from the device.
        let second = CMTime(value: 1, timescale: 1)
        let normal = CMTime(value: 1, timescale: 30)
        let slow = CMTime(value: 1, timescale: 15)
        let fast = CMTime(value: 1, timescale: 250)
        let range = [normal...second]
        #expect(StillCamera.shorterFrameDuration(exposure: slow, current: second, supported: range) == slow)
        #expect(StillCamera.shorterFrameDuration(exposure: fast, current: slow, supported: range) == normal)
        #expect(StillCamera.shorterFrameDuration(exposure: slow, current: second, supported: [normal...normal]) == normal)
        #expect(StillCamera.shorterFrameDuration(exposure: slow, current: normal, supported: range) == nil)
        #expect(StillCamera.shorterFrameDuration(exposure: fast, current: second, supported: []) == nil)
        #expect(jpegOnly.settings(for: .proRAW, dimensions: largest, preserveExposure: false) == nil)
        #expect(available.settings(for: .appleLog2, dimensions: largest, preserveExposure: false) == nil)
        for locked in [false, true] {
            let pro = try #require(available.settings(for: .proRAW, dimensions: largest, preserveExposure: locked))
            #expect(pro.rawPhotoPixelFormatType == linear && pro.format == nil)
            #expect(pro.maxPhotoDimensions.width == 8064 && pro.maxPhotoDimensions.height == 6048)
            #expect(pro.photoQualityPrioritization == (locked ? .speed : .quality))
            let raw = try #require(available.settings(for: .bayerRAW, dimensions: largest, preserveExposure: locked))
            #expect(raw.rawPhotoPixelFormatType == bayer && raw.format == nil)
            #expect(raw.photoQualityPrioritization == .speed)
            let photo = try #require(jpegOnly.settings(for: .photo, dimensions: largest, preserveExposure: locked))
            #expect(photo.rawPhotoPixelFormatType == 0 && photo.format != nil)
            #expect(photo.photoQualityPrioritization == (locked ? .speed : .quality))
        }
    }

    @Test func equivalentSignalsConvergeOnOneAppleLog2Lookup() throws {
        var options = recipe()
        options.signal = .hlg
        for (code, light) in [(0.5, 0.31450984), (0.75, 1.0), (1.0, 3.77411822)] {
            let sample = CIImage(color: CIColor(red: code, green: code, blue: code, alpha: 1, colorSpace: CameraColor.working)!)
            let filmCode = rgb(logInput(sample, recipe: options), x: 0, y: 0)
            #expect(abs(Double(filmCode[0]) - CameraColor.encode(light)) < 0.002)
        }
        // Independently encoded by colour-science from one BT.2020 patch.
        let representations: [(CameraSignal, CGFloat, CGFloat, CGFloat)] = [
            (.photo, 0.37, 0.10, 0.04),
            (.bayerRAW, 0.37, 0.10, 0.04),
            (.proRAW, 0.37, 0.10, 0.04),
            (.hlg, 0.53942493, 0.28193753, 0.17831295),
            (.appleLog, 0.57389411, 0.42068210, 0.32293380),
            (.appleLog2, 0.56964737, 0.41130071, 0.34456469)
        ]
        let renderer = FilmPhotoRenderer()
        var reference: [Float]?
        for (input, r, g, b) in representations {
            options.signal = input
            let patch = CIImage(color: CIColor(red: r, green: g, blue: b, alpha: 1, colorSpace: CameraColor.working)!)
                .cropped(to: CGRect(x: 0, y: 0, width: 300, height: 200))
            let code = rgb(logInput(patch, recipe: options), x: 120, y: 70)
            let expected: [Float] = [0.56964737, 0.41130071, 0.34456469]
            for i in expected.indices { #expect(abs(code[i] - expected[i]) < 0.002) }
            let output = rgb(try renderer.image(patch, recipe: options, quality: .finalPhoto), x: 120, y: 70)
            if let reference {
                for i in reference.indices { #expect(abs(output[i] - reference[i]) < 0.003) }
            } else { reference = output }
        }
        // Conversely, equal codes tagged with different primaries are distinct.
        let signal = CIImage(color: CIColor(red: 0.48, green: 0.32, blue: 0.61, alpha: 1, colorSpace: CameraColor.working)!)
            .cropped(to: CGRect(x: 0, y: 0, width: 300, height: 200))
        func patch(_ input: CameraSignal) throws -> [Float] {
            var request = options
            request.signal = input
            return rgb(try renderer.image(signal, recipe: request, quality: .finalPhoto), x: 120, y: 70)
        }
        let original = try patch(.appleLog)
        let wide = try patch(.appleLog2)
        #expect(zip(original, wide).contains { abs($0.0 - $0.1) > 0.003 })
        #expect(try patch(.appleLog) == original)
    }

    @Test func signedLogComponentsSurviveConversionAndSilverProjection() throws {
        // The same emerald and cyan in both encodings. The first has negative
        // Apple Gamut red, the second has negative BT.2020 red. Reference
        // coordinates come from the D65 xy primaries and the Apple Log profile.
        let patches: [(SIMD3<Double>, SIMD3<Double>, SIMD3<Float>)] = [
            (SIMD3(0.03908902, 0.59259739, 0.30740646), SIMD3(0.20855532, 0.61022048, 0.20855532),
             SIMD3(-0.02765968, 0.43215338, 0.03412886)),
            (SIMD3(0.25137409, 0.40825365, 0.57516255), SIMD3(0.06269099, 0.32293380, 0.58327608),
             SIMD3(0.01815032, 0.08949179, 0.37392384))
        ]
        let renderer = FilmPhotoRenderer()
        for (wide, original, expected) in patches {
            var reference: [FilmStock: [Float]] = [:]
            for signal in [CameraSignal.appleLog2, .appleLog] {
                let code = signal == .appleLog2 ? wide : original
                let color = try #require(CIColor(red: code.x, green: code.y, blue: code.z,
                                                 alpha: 1, colorSpace: CameraColor.working))
                let image = CIImage(color: color).cropped(to: CGRect(x: 0, y: 0, width: 192, height: 128))
                var source = recipe()
                source.signal = signal
                for edge: CGFloat? in [nil, 96, 144] {
                    let light = try renderer.framedLight(image, recipe: source, longEdge: edge)
                    let measured = SIMD3<Float>(rgb(light, x: 46, y: 30)) * 12
                    for i in 0..<3 { #expect(abs(measured[i] - expected[i]) < 0.002) }
                    if edge == nil {
                        // Neutral attenuation must preserve out-of-gamut signs.
                        var filtered = recipe(.triX400)
                        filtered.pro = .init(filter: .clear, autoCorrectScan: false, nd: .nd64)
                        let dimmed = CameraColor.adaptedLight(light, recipe: filtered)
                        let restored = SIMD3<Float>(rgb(dimmed, x: 46, y: 30)) * (12 * 64)
                        for i in 0..<3 { #expect(abs(restored[i] - expected[i]) < 0.002) }
                    }
                }
                for stock in [FilmStock.triX400, .gold200, .portra400, .cine800t] {
                    var options = recipe(stock)
                    options.signal = signal
                    let output = try renderer.image(image, recipe: options, quality: .finalPhoto)
                    let sample = rgb(output, x: 80, y: 60)
                    if let first = reference[stock] {
                        #expect(zip(sample, first).allSatisfy { abs($0 - $1) < 0.003 }, "\(stock): \(sample) vs \(first)")
                    }
                    reference[stock] = sample
                }
            }
        }
    }

    @Test func finderAveragesLinearLightBeforeDeveloping() throws {
        let renderer = FilmPhotoRenderer()
        // A native 2x2 YUV tile with 1%, 18%, 100%, 1% grey. Its linear
        // average is 30%. Interpolating the encoded luma first darkens it.
        for signal in CameraSignal.allCases {
            let format = signal.isVideo ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
                                        : kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
            var storage: CVPixelBuffer?
            let status = CVPixelBufferCreate(nil, 192, 128, format,
                [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &storage)
            try #require(status == kCVReturnSuccess)
            let buffer = try #require(storage)
            let luma: [UInt16] = switch signal {
            case .appleLog, .appleLog2: [247, 492, 672, 247]
            case .hlg: [142, 395, 721, 142]
            case .photo, .bayerRAW, .proRAW: [26, 118, 255, 26]
            }
            try #require(CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess)
            for plane in 0...1 {
                let base = CVPixelBufferGetBaseAddressOfPlane(buffer, plane)!
                let stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, plane)
                for y in 0..<CVPixelBufferGetHeightOfPlane(buffer, plane) {
                    let row = base.advanced(by: y * stride)
                    for x in 0..<192 {
                        let value = luma[2 * (y % 2) + x % 2]
                        if signal.isVideo {
                            row.assumingMemoryBound(to: UInt16.self)[x] = (plane == 0 ? value : 512) << 6
                        } else {
                            row.assumingMemoryBound(to: UInt8.self)[x] = plane == 0 ? UInt8(value) : 128
                        }
                    }
                }
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey,
                signal.isVideo ? kCVImageBufferYCbCrMatrix_ITU_R_2020 : kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
            if !signal.isVideo {
                CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_P3_D65, .shouldPropagate)
                CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_sRGB, .shouldPropagate)
            }
            let image = CameraColor.source(buffer, signal: signal)
            var options = recipe()
            options.signal = signal
            options.mirror = true
            for edge: CGFloat in [100, 96, 64, 40] {
                let light = try renderer.framedLight(image, recipe: options, longEdge: edge)
                for value in rgb(light, x: 18, y: 12) {
                    #expect(abs(12 * value - 0.30) < 0.008, "\(signal), edge \(edge): \(12 * value)")
                }
            }
            let original = try renderer.framedLight(image, recipe: options, longEdge: nil)
            #expect(original.extent == image.extent)
            // Core Image's y origin is at the bottom. Mirroring the top-first
            // buffer puts the 18% and 100% samples at opposite corners.
            #expect(abs(12 * rgb(original, x: 18, y: 13)[1] - 0.18) < 0.005)
            #expect(abs(12 * rgb(original, x: 19, y: 12)[1] - 1) < 0.015)
        }
    }

    @Test func meteringRegionsFitThePictureAndRespectDeviceLimits() throws {
        let field = CGRect(x: 0.25, y: 0.125, width: 0.5, height: 0.75)
        let edge = CGPoint(x: field.minX, y: field.maxY)
        let spot = try #require(CameraMeteringMode.spot.region(in: field, at: edge))
        let partial = try #require(CameraMeteringMode.partial.region(in: field, at: edge))
        let wide = try #require(CameraMeteringMode.wide.region(in: field, at: edge))
        #expect(spot.width < partial.width && partial.width < wide.width && wide.width < field.width)
        for rect in [spot, partial, wide] {
            #expect(rect.minX == field.minX && abs(rect.maxY - field.maxY) < 1e-9)
        }
        #expect(CameraMeteringMode.average.region(in: field, at: edge) == field)
        #expect(CameraMeteringMode.smart.region(in: field, at: edge) == nil)
        let target = CameraMeteringTarget.region(spot)
        #expect(target.nativeRegion(minimum: spot.size) == spot)
        #expect(target.nativeRegion(minimum: CGSize(width: spot.width, height: partial.height)) == nil)
        #expect(target.nativeRegion(minimum: CGSize(width: partial.width, height: spot.height)) == nil)
        for mode in CameraMeteringMode.allCases {
            #expect(UIImage(systemName: mode.symbol) != nil)
        }
    }

    @Test(arguments: [kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
                      kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, kCVPixelFormatType_32BGRA])
    func meterReadsDarkGreyAndBrightAreasBeforeFilmProcessing(format: OSType) throws {
        var storage: CVPixelBuffer?
        let status = CVPixelBufferCreate(nil, 98, 64, format, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &storage)
        try #require(status == kCVReturnSuccess)
        let buffer = try #require(storage)
        let bgra = format == kCVPixelFormatType_32BGRA
        // Three vertical patches with equal R, G and B. The centre is 18%
        // grey in SDR. Leave the row padding outside the active samples.
        let codes: [UInt8] = format == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
            ? [43, 117, 214] : [32, 118, 230]
        try #require(CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess)
        let base = bgra ? CVPixelBufferGetBaseAddress(buffer)! : CVPixelBufferGetBaseAddressOfPlane(buffer, 0)!
        let stride = bgra ? CVPixelBufferGetBytesPerRow(buffer) : CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        for y in 0..<64 {
            let row = base.advanced(by: y * stride).assumingMemoryBound(to: UInt8.self)
            for x in 0..<98 {
                let gray = codes[x * 3 / 98]
                if bgra {
                    row[4 * x] = gray
                    row[4 * x + 1] = gray
                    row[4 * x + 2] = gray
                    row[4 * x + 3] = 255
                } else { row[x] = gray }
            }
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        var dark = CameraSampleMeter(region: CGRect(x: 0, y: 0, width: 0.25, height: 1))
        var gray = CameraSampleMeter(region: CGRect(x: 0.45, y: 0.4, width: 0.1, height: 0.2))
        var light = CameraSampleMeter(region: CGRect(x: 0.75, y: 0, width: 0.25, height: 1))
        var all = CameraSampleMeter(region: CGRect(x: 0, y: 0, width: 1, height: 1))
        #expect(dark.update(buffer, time: 1, bias: 0, range: -1...1) == 1)
        #expect(dark.needsSample && dark.correction == 1)
        #expect(dark.update(buffer, time: 1.1, bias: 0, range: -3...3) == nil)
        #expect(dark.needsSample)
        // No further correction is possible at the device limit. Only
        // this confirmed frame can release a pending shutter or AE lock.
        #expect(dark.update(buffer, time: 1.3, bias: 0, range: -1...1) == nil)
        #expect(!dark.needsSample)
        #expect(light.update(buffer, time: 1, bias: 0, range: -1...1) == -1)
        #expect(gray.update(buffer, time: 1, bias: 0, range: -3...3) == nil)
        #expect(!gray.needsSample && gray.correction == 0)
        #expect(gray.update(buffer, time: 1.4, bias: 0, range: -3...3, previewCorrection: 0.06) == nil)
        #expect(!gray.needsSample)
        // An average of linear light is brighter than the central patch.
        let averageReading = all.update(buffer, time: 1, bias: 0, range: -3...3)
        let full = try #require(averageReading)
        #expect(full < -0.3 && full > -1)
        // Deliberately brighter compensation must not be neutralized.
        let compensatedReading = gray.update(buffer, time: 2, bias: 1, range: -3...3)
        let raised = try #require(compensatedReading)
        #expect(raised > 1 && raised < 2)

        // Alternating light cannot keep the shutter waiting forever. A
        // subsequent normal reading must still respond to the new scene.
        var moving = CameraSampleMeter(region: gray.region)
        for step in 0..<5 {
            let target = moving.update(buffer, time: Double(step), bias: 0, range: -3...3,
                                       previewCorrection: step.isMultiple(of: 2) ? 1 : -1, settling: true)
            #expect(target != nil && moving.needsSample)
        }
        #expect(moving.update(buffer, time: 5, bias: 0, range: -3...3, previewCorrection: -1, settling: true) == nil)
        #expect(!moving.needsSample)
        #expect(moving.update(buffer, time: 6, bias: 0, range: -3...3, previewCorrection: -1) != nil)

        // Full red has low encoded Y' but substantial linear luminance.
        // Independent Rec.709 red codes in full and video range.
        try #require(CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess)
        if bgra {
            let pixel = try #require(CVPixelBufferGetBaseAddress(buffer)).assumingMemoryBound(to: UInt8.self)
            pixel[0] = 0
            pixel[1] = 0
            pixel[2] = 255
        } else {
            let video = format == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
            let y = try #require(CVPixelBufferGetBaseAddressOfPlane(buffer, 0)).assumingMemoryBound(to: UInt8.self)
            let uv = try #require(CVPixelBufferGetBaseAddressOfPlane(buffer, 1)).assumingMemoryBound(to: UInt8.self)
            memset(uv, 128, CVPixelBufferGetBytesPerRowOfPlane(buffer, 1) * CVPixelBufferGetHeightOfPlane(buffer, 1))
            y[0] = video ? 63 : 54
            uv[0] = video ? 102 : 99
            uv[1] = video ? 240 : 255
            CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        let corner = CGRect(x: 0, y: 0, width: 0.01, height: 0.01)
        let red = try #require(CameraSampleMeter.linearSamples(buffer, region: corner, count: 1)?.first)
        #expect(abs(red - 0.2126) < 0.005)
        CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_P3_D65, .shouldPropagate)
        let p3 = try #require(CameraSampleMeter.linearSamples(buffer, region: corner, count: 1)?.first)
        #expect(abs(p3 - 0.229) < 0.005)
        if !bgra {
            // The same transfer tag can resolve to different system profiles.
            // Compare with the actual linear input to the film renderer.
            CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
            for primaries in [kCVImageBufferColorPrimaries_P3_D65, kCVImageBufferColorPrimaries_ITU_R_709_2] {
                CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey, primaries, .shouldPropagate)
                let patch = rgb(CIImage(cvPixelBuffer: buffer), x: 48, y: 32)
                let measured = try #require(CameraSampleMeter.linearSamples(buffer, region: gray.region, count: 1)?.first)
                #expect(abs(measured - patch[1]) < 0.001, "Meter (measured), finder (patch)")
            }
        }
    }

    @Test func filmBiasFollowsLightAndDialButRespectsExposureLock() throws {
        let renderer = FilmPhotoRenderer()
        let tungsten = try CameraFilmReference(stock: .cine800t, renderer: renderer)
        let silver = try CameraFilmReference(stock: .triX400, renderer: renderer)
        var exposure = CameraExposureMeter()
        var previous = CameraControls()
        var controls = CameraControls(film: tungsten, bias: 0.5)
        func apply() -> Float {
            defer { previous = controls }
            return exposure.configure(controls, previous: previous, kelvin: 3200, customExposure: true,
                                      supportsAE: true, range: -3...3)
        }
        let warm = apply()
        #expect(warm > 0.5 && warm < 0.6)
        var storage: CVPixelBuffer?
        try #require(CVPixelBufferCreate(nil, 16, 16, kCVPixelFormatType_32BGRA, nil, &storage) == kCVReturnSuccess)
        let buffer = try #require(storage)
        // Smart AE doesn't inspect pixels or replace the system's face weighting.
        let reading = exposure.update(buffer, time: 1, controls: controls, kelvin: 5550,
                                      range: -3...3, waiting: false)
        let daylight = try #require(reading)
        #expect(daylight < warm - 0.1 && controls.bias == 0.5)
        controls.lock = UUID()
        let held = apply()
        exposure.didLock(.exposure)
        controls.film = silver
        #expect(apply() == held)
        #expect(exposure.update(buffer, time: 3, controls: controls, kelvin: 9000,
                                range: -3...3, waiting: false) == nil)
        controls.bias = 1
        #expect(abs(apply() - held - 0.5) < 0.001)
        controls.lock = nil
        #expect(apply() < 0.9)
        controls.lock = UUID()
        _ = apply()
        exposure.didLock(.focus)
        controls.film = tungsten
        #expect(apply() > 1)
        controls.bias = 3
        #expect(apply() == 3)
        controls.manual = CameraManual(iso: 125, seconds: 1 / 100)
        #expect(apply() == 0 && !exposure.needsSample)
        controls.manual = nil
        controls.lock = nil
        controls.bias = 0.5
        #expect(apply() == warm)
    }

    @Test func shutterWaitsForTheLastAppliedSettingAndAQualifiedFrame() {
        var adjustments = CameraAdjustments()
        let old = adjustments.begin(.focus)
        let focus = adjustments.begin(.focus)
        let exposure = adjustments.begin(.exposure)
        let bias = adjustments.begin(.bias)
        let t1 = CMTime(value: 100, timescale: 30)
        let t2 = CMTime(value: 101, timescale: 30)
        adjustments.applied(.focus, id: old, time: t1)
        adjustments.applied(.exposure, id: exposure, time: t2)
        adjustments.applied(.bias, id: bias, time: t1)
        adjustments.observe(deviceTime: t2)
        #expect(adjustments.needsFrame)
        adjustments.applied(.focus, id: focus, time: t1)
        adjustments.observe(deviceTime: t1)
        #expect(adjustments.needsFrame)
        adjustments.observe(deviceTime: t2)
        #expect(!adjustments.needsFrame)
    }

    @Test func manualShutterRestoresOnlyTheMissingPreviewExposure() throws {
        let slow = CameraMeter(iso: 73, seconds: 1 / 503)
        let fast = CameraMeter(iso: 73, seconds: 1 / 1010)
        let gray = [Float](repeating: 0.18, count: 256)
        let half = [Float](repeating: 0.09, count: 256)
        let patch = CIImage(color: CIColor(red: 0.18, green: 0.18, blue: 0.18, alpha: 1,
                                           colorSpace: CameraColor.working)!)
            .cropped(to: CGRect(x: 0, y: 0, width: 96, height: 64))
        var exposure = CameraPreviewExposure()
        exposure.observe(light: gray, meter: slow, time: 1)
        // Already one stop darker. The finder must not lose a second stop.
        exposure.observe(light: half, meter: fast, time: 1.1)
        #expect(exposure.correction == 0)
        // The ISP then restores the original midtones. Partial compensation
        // and full compensation must both yield a one-stop change.
        exposure.observe(light: Array(repeating: 0.1273, count: 256), meter: fast, time: 1.2)
        #expect(abs(exposure.correction + 0.5) < 0.02)
        exposure.observe(light: gray, meter: fast, time: 1.3)
        let corrected = exposure.applying(to: patch)
        #expect(abs(rgb(corrected, x: 40, y: 30)[1] - 0.09) < 0.001)
        let renderer = FilmPhotoRenderer()
        var gold = recipe()
        gold.pro = .init(filter: .clear, autoCorrectScan: false)
        let before = try renderer.finderImage(patch, recipe: gold, quality: .normal)
        let after = try renderer.finderImage(corrected, recipe: gold, quality: .normal)
        #expect(rgb(before, x: 40, y: 30)[1] > rgb(after, x: 40, y: 30)[1] + 0.02)
        let held = exposure.correction
        exposure.observe(light: half, meter: fast, time: 2)
        #expect(exposure.correction == held)
        // Cross the initial setting without a usable frame. The old negative
        // correction must be gone before a new reference can be taken.
        var longer = slow
        longer.seconds *= 2
        for rejected in [Array(repeating: Float(1), count: 256), Array(half.prefix(128) + gray.suffix(128))] {
            var reversed = exposure
            reversed.observe(light: rejected, meter: longer, time: 2.1)
            #expect(reversed.correction == 0)
            reversed.observe(light: rejected, meter: longer, time: 2.6)
            reversed.observe(light: gray, meter: longer, time: 3)
            #expect(reversed.correction == 0)
        }
        exposure.observe(light: half, meter: slow, time: 2.1)
        #expect(exposure.correction == 0)

        // A pan across dissimilar areas cannot calibrate an exposure change.
        exposure.observe(light: gray, meter: slow, time: 3)
        exposure.observe(light: Array(half.prefix(128) + gray.suffix(128)), meter: fast, time: 3.1)
        #expect(exposure.correction == 0)
        exposure.observe(light: [Float](repeating: 1, count: 256), meter: fast, time: 3.2)
        #expect(exposure.correction == 0)
    }

    @Test func exposureBridgePreservesManualChangesHighlightsAndRejectsAnUnrelatedScene() throws {
        let request = recipe(.cine50d)
        func strip(_ levels: [CGFloat]) -> CIImage {
            var result = CIImage.empty()
            for (i, level) in levels.enumerated() {
                let colour = CIColor(red: level, green: level, blue: level, alpha: 1, colorSpace: CameraColor.working)!
                let patch = CIImage(color: colour).cropped(to: CGRect(x: i * 96, y: 0, width: 96, height: 256))
                result = patch.composited(over: result)
            }
            return result
        }
        let light = strip([0.045, 0.18, 0.36, 1])
        let still = strip([0.0028125, 0.0225, 0.09, 4])
        let target = try CameraExposureReference(image: light, recipe: request, context: context)
        let observed = try CameraExposureReference(image: still, recipe: request, context: context)
        let matched = try target.matching(observed, to: still)
        for (x, expected) in [(48.0, Float(0.045)), (144.0, 0.18), (240.0, 0.36)] {
            #expect(abs(rgb(matched, x: x, y: 120)[1] - expected) < 0.03)
        }
        let lamp = rgb(matched, x: 336, y: 120)[1]
        #expect(lamp > 3.9 && lamp < 5.1)

        // Neither the print response nor a fixed grey-card target may
        // normalize away a stop intentionally lost at the shutter.
        let dimmed = strip([0.0225, 0.09, 0.18, 1])
        let dimReference = try CameraExposureReference(image: dimmed, recipe: request, context: context)
        let darker = try dimReference.matching(observed, to: still)
        #expect(abs(rgb(darker, x: 144, y: 120)[1] - 0.09) < 0.018)
        for invalid in [strip([1, 1, 1, 1]), strip([0, 0, 0, 0]), strip([0.36, 0.18, 0.02, 0.01])] {
            let changed = try CameraExposureReference(image: invalid, recipe: request, context: context)
            let unchanged = try changed.matching(observed, to: still)
            #expect(rgb(unchanged, x: 144, y: 120) == rgb(still, x: 144, y: 120))
        }
    }

    @Test(arguments: [CameraSignal.appleLog, .appleLog2, .hlg])
    func videoFrameRoundTripPreservesCodesAndSourceOrientation(signal: CameraSignal) throws {
        let url = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".tiff")
        defer { try? FileManager.default.removeItem(at: url) }
        let values = CIImage(color: CIColor(red: 0.48827, green: 0.69455, blue: 0.95))
            .cropped(to: CGRect(x: 0, y: 0, width: 360, height: 240))
        let image = CIImage(color: CIColor(red: 0.16, green: 0.18, blue: 0.2))
            .cropped(to: CGRect(x: 0, y: 0, width: 360, height: 60)).composited(over: values)
        try CameraColor.videoOriginal(image, signal: signal, meter: CameraMeter(iso: 320, seconds: 1.0 / 125)).write(to: url)
        let source = try #require(CameraColor.source(url, signal: signal))
        let metadata = try #require(source.properties[kCGImagePropertyExifDictionary as String] as? [String: Any])
        let exposure = try #require(metadata[kCGImagePropertyExifExposureTime as String] as? NSNumber)
        #expect(abs(exposure.doubleValue - 0.008) < 0.00001)
        let description = try #require(source.properties[kCGImagePropertyTIFFDictionary as String] as? [String: Any])
        let text = try #require(description[kCGImagePropertyTIFFImageDescription as String] as? String)
        #expect(text.contains(signal.profile))
        #expect(source.extent == image.extent)
        let high = rgb(source, x: 50, y: 120)
        #expect(abs(high[0] - 0.48827) < 0.003 && abs(high[2] - 0.95) < 0.003)
        #expect(abs(rgb(source, x: 20, y: 20)[0] - 0.16) < 0.003)
    }

    @Test(arguments: [CameraSignal.appleLog2, .appleLog, .hlg])
    func taggedOriginalReopensInTheWorkbenchWithoutAnSRGBCurve(signal: CameraSignal) async throws {
        let url = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".tiff")
        defer { try? FileManager.default.removeItem(at: url) }
        let code: CGFloat = signal == .hlg ? 0.37825888 : 0.48827246
        let gray = CIImage(color: CIColor(red: code, green: code, blue: code))
            .cropped(to: CGRect(x: 0, y: 0, width: 96, height: 64))
        try CameraColor.videoOriginal(gray, signal: signal).write(to: url)
        let asset = try await NegativeRenderer().load(url)
        #expect(!asset.assumesSRGB)
        #expect(asset.filePixels?.isSceneReferred == true)
        let center = CGRect(x: 24, y: 16, width: 32, height: 32)
        for image in [asset.image, asset.region(center), CIImage(cgImage: try #require(asset.preview))] {
            var value = [Float](repeating: 0, count: 4)
            NegativePixels.context().render(image, toBitmap: &value, rowBytes: 16,
                bounds: CGRect(x: 32, y: 24, width: 1, height: 1), format: .RGBAf, colorSpace: NegativePixels.linear)
            #expect(value.prefix(3).allSatisfy { abs($0 - 0.18) < 0.003 })
        }
    }

    @Test(arguments: [FilmStock.cine800t, .gold200])
    func reopenedLogHighlightsMatchTheCameraInPreviewAndExport(stock: FilmStock) async throws {
        let url = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".tiff")
        defer { try? FileManager.default.removeItem(at: url) }
        let extent = CGRect(x: 0, y: 0, width: 480, height: 320)
        // The lamp is four times diffuse white. Boosting it again as an
        // SDR light source makes the unlit side of the edge much too red.
        let dark = CIColor(red: 0.3229338, green: 0.3229338, blue: 0.3229338)
        let lamp = CIColor(red: 0.86467598, green: 0.86467598, blue: 0.86467598)
        let codes = CIImage(color: lamp).cropped(to: CGRect(x: 0, y: 0, width: 240, height: 320))
            .composited(over: CIImage(color: dark).cropped(to: extent))
        try CameraColor.videoOriginal(codes, signal: .appleLog2).write(to: url)
        let renderer = NegativeRenderer()
        let asset = try await renderer.load(url)
        let film = FilmPhotoRenderer()
        var capture = recipe(stock)
        capture.signal = .appleLog2
        capture.whiteBalanceKelvin = 3200
        capture.seed = 0x464646
        let camera = try film.image(#require(CameraColor.source(url, signal: .appleLog2)), recipe: capture, quality: .finalPhoto)
        let look = CameraFilmLook.film(stock)
        let file = FileFilmPreview(image: try #require(asset.preview), sceneReferred: asset.filePixels?.isSceneReferred == true)
        let preview = try NegativeMetalRenderer.displayImage(.file(file), appearance: .init(look: look),
                                                             size: extent.size, film: film)
        let exported = try await renderer.export(asset, content: .original, format: .png, style: .film(look, strength: 1))
        defer { try? FileManager.default.removeItem(at: exported) }
        let reopened = try #require(CIImage(contentsOf: exported))
        let tool = NegativePixels.context()
        func edge(_ image: CIImage, _ context: CIContext) -> [UInt8] {
            var pixels = [UInt8](repeating: 0, count: 24 * 16 * 4)
            context.render(image, toBitmap: &pixels, rowBytes: 24 * 4, bounds: CGRect(x: 236, y: 152, width: 24, height: 16),
                           format: .RGBA8, colorSpace: NegativePixels.display)
            return pixels
        }
        let reference = edge(camera, context)
        for result in [preview, reopened] {
            let actual = edge(result, tool)
            let maximum = zip(actual, reference).map { abs(Int($0) - Int($1)) }.max()
            #expect(try #require(maximum) <= 3)
        }
        let boosted = try film.applyLook(look, to: asset.image, strength: 1, frameSize: extent.size)
        #expect(zip(edge(boosted, tool), reference).contains { abs(Int($0) - Int($1)) > 10 })
    }

    @Test func highlightMaskFollowsTheLightOfEachLayer() {
        // A green light at 70% of diffuse white is halfway up the ramp from 40%.
        // It must not expose the red layer, whose reflection is the visible halo.
        let dark = CameraColor.encode(0), bright = CameraColor.encode(0.7)
        let code = CIColor(red: dark, green: bright, blue: dark, alpha: 1, colorSpace: CameraColor.working)!
        let light = CameraColor.normalizedLight(CIImage(color: code), signal: .appleLog)
        let mask = rgb(CameraColor.highlightMask(normalizedLight: light), x: 0, y: 0)
        #expect(mask[0] < 0.001 && mask[2] < 0.001)
        #expect(abs(mask[1] - 0.5) < 0.012)
    }

    @Test func uniformHighlightsDoNotCreateTheirOwnHalo() throws {
        let renderer = FilmPhotoRenderer()
        let size = CGRect(x: 0, y: 0, width: 483, height: 322)
        var request = recipe(.cine800t)
        request.whiteBalanceKelvin = 3200
        // The two signals encode the same uniform exposure. Only the PHOTO
        // path estimates hidden lamp energy, which must stay outside the lamp.
        for light in [0.50, 0.70, 0.90, 1.0] {
            func exposure(_ signal: CameraSignal) throws -> CIImage {
                var options = request
                options.signal = signal
                let value = signal == .photo ? light : CameraColor.encode(light)
                let color = try #require(CIColor(red: value, green: value, blue: value, alpha: 1,
                                                colorSpace: CameraColor.working))
                return try renderer.image(CIImage(color: color).cropped(to: size), recipe: options, quality: .finalPhoto)
            }
            let photo = try exposure(.photo), native = try exposure(.appleLog2)
            for x in [0.0, 240.0, 482.0] {
                let measured = rgb(photo, x: x, y: 160)
                let reference = rgb(native, x: x, y: 160)
                let deviation = zip(measured, reference).map { abs($0 - $1) }.max() ?? 0
                #expect(deviation < 0.003)
            }
        }
    }

    @Test func brightRedEdgeSpreadsLocallyAndPreviewPressureCannotReduceAnExport() throws {
        var motion = FinderMotion()
        var cadence = NegativeFrameCadence()
        let shadows = [Float](repeating: 0.1, count: 128)
        let highlights = [Float](repeating: 0.5, count: 128)
        // Simulate a 30 Hz pan. Lower the spatial load, keeping every source
        // timestamp instead of introducing alternating 33/67 ms intervals.
        for i in 0..<60 {
            let grid = i.isMultiple(of: 2) ? shadows + highlights : highlights + shadows
            let time = CMTime(value: CMTimeValue(i), timescale: 30)
            let tier = motion.limit(light: grid, now: time.seconds)
            #expect(tier == (i == 0 ? .normal : .reduced))
            let delivered = cadence.shouldDeliver(time, fps: tier.captureFPS)
            #expect(delivered)
        }
        #expect(motion.limit(light: highlights + shadows, now: 2.1) == .reduced)
        #expect(motion.limit(light: highlights + shadows, now: 2.5) == .normal)
        #expect(FinderQuality.minimum.captureFPS == 10)
        var pressure = FinderLoad()
        for _ in 0..<3 { pressure.observe(duration: 0.1, now: 10) }
        #expect(pressure.limit(now: 10) == .normal)
        pressure.observe(duration: 0.055, now: 10)
        #expect(pressure.limit(now: 11) == .reduced)
        for _ in 0..<4 { pressure.observe(duration: 0.1, now: 12) }
        #expect(pressure.limit(now: 14.99) == .minimum)
        #expect(pressure.limit(now: 15) == .normal)
        let feed = CameraFeed()
        #expect(feed.limit(busy: false, queued: 0) == .normal)
        #expect(feed.limit(busy: true, queued: 1) == .reduced)
        #expect(feed.limit(busy: true, queued: 3) == .minimum)
        for _ in 0..<4 { feed.rendered(in: 0.11) }
        let limit = feed.limit(busy: false, queued: 0)
        #expect(limit == .minimum)

        let size = CGRect(x: 0, y: 0, width: 1800, height: 1200)
        let background = CIImage(color: CIColor(red: 0.06, green: 0.06, blue: 0.06, alpha: 1,
                                                colorSpace: CameraColor.working)!).cropped(to: size)
        let red = CIImage(color: CIColor(red: 3, green: 0.06, blue: 0.06, alpha: 1,
                                        colorSpace: CameraColor.working)!)
            .cropped(to: CGRect(x: 0, y: 0, width: 900, height: 1200)).composited(over: background)
        var request = recipe(.cine800t)
        request.whiteBalanceKelvin = 3200
        let renderer = FilmPhotoRenderer()
        let preview = try renderer.finderImage(red, recipe: request, quality: FinderQuality.normal.limited(by: limit))
        let final = try renderer.image(red, recipe: request, quality: FinderQuality.finalPhoto.limited(by: limit))
        let plain = try renderer.image(background, recipe: request, quality: .finalPhoto)
        #expect(preview.extent.width == 800 && final.extent == size)
        let near = rgb(final, x: 902, y: 600)
        let dark = rgb(plain, x: 902, y: 600)
        #expect(near[0] > dark[0] + 0.005)
        let far = rgb(final, x: 1190, y: 600)
        let reference = rgb(plain, x: 1190, y: 600)
        for i in far.indices { #expect(abs(far[i] - reference[i]) < 0.001) }

        // The square starts at x = 300. A lamp ending there must not light
        // the first visible pixels, even on film without anti-halation backing.
        let lamp = CIImage(color: .white).cropped(to: CGRect(x: 264, y: 0, width: 36, height: 1200))
            .composited(over: background)
        for stock in [FilmStock.gold200, .cine800t] {
            var square = recipe(stock)
            square.aspect = .square
            square.sharedAspect = 1.5
            square.whiteBalanceKelvin = stock == .cine800t ? 3200 : 5500
            let on = try renderer.finderImage(lamp, recipe: square, quality: .normal)
            let off = try renderer.finderImage(background, recipe: square, quality: .normal)
            #expect(on.extent.size == CGSize(width: 1200, height: 1200))
            let edge = rgb(on, x: 2, y: 600)
            let unlit = rgb(off, x: 2, y: 600)
            #expect(zip(edge, unlit).allSatisfy { abs($0 - $1) < 0.001 }, "\(stock)")
        }
    }

    @Test func goldNegativeKeepsDyesSeparateFromThePaper() throws {
        let request = recipe()
        let response = try FilmStockResponse.response(for: request)
        guard case .negative(let film) = response.development else {
            Issue.record("New GOLD 200 shots must use the negative before printing")
            return
        }
        let rect = CGRect(x: 0, y: 0, width: 16, height: 16)
        func flat(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> CIImage {
            CIImage(color: CIColor(red: r, green: g, blue: b, alpha: 1, colorSpace: CameraColor.working)!)
                .cropped(to: rect)
        }
        func center(_ image: CIImage) -> SIMD3<Float> { SIMD3(rgb(image, x: 8, y: 8)) }
        // Independent pre-print tap in the pinned model for linear BT.2020
        // 18% gray. These are dye coefficients, not Status M or P3 values.
        let gray = flat(0.18, 0.18, 0.18)
        let light = CameraColor.appleLight(gray, signal: request.signal)
        let layers = try film.layerExposure(light, contextSpace: CameraColor.working)
        let maximum = try center(film.layerExposure(flat(1, 1, 1), contextSpace: CameraColor.working))
        for i in 0..<3 { #expect(abs(maximum[i] - 12 * film.diffuseWhite[i]) < 0.001) }
        // The central paper node is a known RGB16 triplet. Rounding the
        // encoded cube to one byte before interpolation loses two 10-bit
        // steps of blue, even when the destination is floating point.
        let paperNode = try center(response.encodedPrint(flat(0.5, 0.5, 0.5)).applyingFilter("CISRGBToneCurveToLinear"))
        let paperReference = SIMD3<Float>(17702, 15355, 15250) / 65535
        for i in 0..<3 { #expect(abs(paperNode[i] - paperReference[i]) < 0.0005, "Paper node \(paperNode)") }
        let dyes = film.develop(layers, shortSide: rect.height, quality: .finalPhoto, contextSpace: CameraColor.working)
        let p = center(dyes)
        let actual = p * film.maximumDensity
        let reference = SIMD3<Float>(0.71879749, 0.72088821, 0.79094575)
        for i in 0..<3 { #expect(abs(actual[i] - reference[i]) < 0.004) }

        // Unequal dye records also catch a transposed inhibition matrix
        // or a red/blue swap in the layer exposure table.
        let shadow = CameraColor.appleLight(flat(0.02, 0.04, 0.05), signal: request.signal)
        let shadowExposure = try film.layerExposure(shadow, contextSpace: CameraColor.working)
        let measuredExposure = center(shadowExposure)
        // Float64 interpolation of the packaged exposure cube at this patch.
        let expectedExposure = SIMD3<Float>(0.00069023, 0.00316702, 0.00366502)
        for i in 0..<3 {
            #expect(abs(measuredExposure[i] - expectedExposure[i]) < 0.00002,
                    "Layer \(i): \(measuredExposure), light \(center(shadow))")
        }
        let shadowDyes = film.develop(shadowExposure, shortSide: rect.height,
                                      quality: .finalPhoto, contextSpace: CameraColor.working)
        let shadowCMY = center(shadowDyes) * film.maximumDensity
        let shadowReference = SIMD3<Float>(0.14318778, 0.47832795, 0.56546127)
        // The real finder and still-image contexts use half-precision
        // intermediates. Read back as Float to check actual layer values.
        let half = CIContext(options: [.workingColorSpace: CameraColor.working, .workingFormat: CIFormat.RGBAh])
        var halfDyes = SIMD4<Float>()
        half.render(shadowDyes, toBitmap: &halfDyes, rowBytes: 16, bounds: CGRect(x: 8, y: 8, width: 1, height: 1),
                    format: .RGBAf, colorSpace: CameraColor.working)
        for i in 0..<3 {
            #expect(abs(shadowCMY[i] - shadowReference[i]) < 0.005, "Layer \(i): \(shadowCMY)")
            #expect(abs(halfDyes[i] * film.maximumDensity[i] - shadowReference[i]) < 0.005)
        }

        // Sample the archived spectral basis independently of both cubes.
        let base = film.spectrum(normalizedDyes: .zero)
        #expect(base.count == 61 && base.first?.nm == 400 && base.last?.nm == 700)
        #expect(abs(base[10].density - 0.9707749) < 0.00001)
        #expect(abs(base[30].density - 0.6377014) < 0.00001)
        #expect(abs(base[50].density - 0.2490976) < 0.00001)
        let yellow = film.spectrum(normalizedDyes: SIMD3(0, 0, 1) / film.maximumDensity)
        #expect(abs(yellow[10].density - 2.1932277) < 0.00001)
        #expect(yellow[10].transmission < 0.007 && yellow[10].transmission > 0.006)
        #expect(yellow[30].density < base[30].density)

        let neutral = film.grained(dyes, field: flat(0.5, 0.5, 0.5), contextSpace: CameraColor.working)
        let unchanged = center(neutral)
        let changed = film.grained(dyes, field: flat(0.75, 0.5, 0.25), contextSpace: CameraColor.working)
        let altered = center(changed)
        for i in 0..<3 { #expect(abs(unchanged[i] - p[i]) < 0.001) }
        #expect(altered.x > p.x && abs(altered.y - p.y) < 0.001 && altered.z < p.z)
        #expect(try center(response.encodedPrint(changed)) != center(response.encodedPrint(neutral)))

        // A historical shot may be retried between two current finder frames.
        // Changing the cache entry must not swap the axes or transfer function.
        var saved = request
        saved.process = .original
        let old = try FilmStockResponse.response(for: saved)
        guard case .combined = old.development else {
            Issue.record("A historical shot lost its combined print response")
            return
        }
        let oldGray = try center(old.encodedPrint(logInput(gray, recipe: saved)))
        let newGray = center(try FilmStockResponse.response(for: request).encodedPrint(neutral))
        for i in 0..<3 { #expect(abs(oldGray[i] - newGray[i]) < 0.01) }

        // The seeded v3 field is signed. A zero draw must be transparent
        // and an extreme draw must stay in range on either side of a dye.
        let grain = try GrainField.shared.get()
        let sigma = try #require(response.deviation)
        func draw(_ image: CIImage, _ value: CGFloat) throws -> SIMD3<Float> {
            center(try grain.apply(to: image, noise: flat(value, value, value),
                                   deviation: sigma, contextSpace: CameraColor.working))
        }
        let toe = flat(0.002, 0.5, 0.998)
        let below = try draw(toe, -4), above = try draw(toe, 4)
        let unchangedDyes = try draw(dyes, 0)
        let atToe = center(toe)
        // Independent uniform-patch simulation at 8.93 µm sampling in
        // spektrafilm. A one-sigma draw tests the lookup's physical units
        // and channel order separately from the spatial texture.
        let patch = SIMD3<Float>(0.71247056, 0.72424737, 0.80752892) / film.maximumDensity
        let patchDyes = flat(CGFloat(patch.x), CGFloat(patch.y), CGFloat(patch.z))
        let oneSigma = try (draw(patchDyes, 1) - center(patchDyes)) * film.maximumDensity
        let referenceSigma = SIMD3<Float>(0.01756, 0.01561, 0.02614)
        for i in 0..<3 {
            #expect(abs(unchangedDyes[i] - p[i]) < 0.001)
            #expect(below[i] >= 0 && above[i] <= 1 && below[i] < above[i])
            #expect(abs((below[i] + above[i]) / 2 - atToe[i]) < 0.001)
            #expect(abs(oneSigma[i] - referenceSigma[i]) < 0.001, "CMY deviation \(oneSigma)")
        }
    }

    @Test func goldLayerReflectionAndDevelopmentHaveDifferentSpatialEffects() throws {
        let request = recipe()
        let response = try FilmStockResponse.response(for: request)
        guard case .negative(let film) = response.development else {
            Issue.record("Missing GOLD 200 layers")
            return
        }
        // Step only the red-sensitive record. Both sides are below the
        // clipped-lamp reconstruction threshold, even for PHOTO inputs.
        let rect = CGRect(x: 0, y: 0, width: 96, height: 64)
        let white = film.diffuseWhite
        func uniform(_ red: Float) -> CIImage {
            let level = white * SIMD3<Float>(red, 0.18, 0.18)
            let color = CIColor(red: CGFloat(level.x), green: CGFloat(level.y), blue: CGFloat(level.z),
                                alpha: 1, colorSpace: CameraColor.working)!
            return CIImage(color: color)
        }
        let dark = uniform(0.02).cropped(to: rect)
        let edge = uniform(0.3).cropped(to: CGRect(x: 0, y: 0, width: 48, height: 64)).composited(over: dark)
        let field = FilmHalation(light: edge, profile: .init(request), shortSide: 1200, quality: .finalPhoto,
                                 clippedHighlights: false, diffuseWhite: white)
        let neighbor = rgb(field.exposure(for: .gold200), x: 48, y: 32)
        let unlit = rgb(dark, x: 48, y: 32)
        #expect(neighbor[0] > unlit[0] + 0.0001)
        #expect(abs(neighbor[1] - unlit[1]) < 0.00002)
        #expect(abs(neighbor[2] - unlit[2]) < 0.00002)
        // Now bypass the optical stage. The bright neighbour releases more
        // inhibitor into the otherwise uniform green-sensitive layer.
        let spatial = film.develop(edge, shortSide: 1200, quality: .finalPhoto, contextSpace: CameraColor.working)
        let local = film.develop(edge, shortSide: 1200, quality: .minimum, contextSpace: CameraColor.working)
        #expect(rgb(spatial, x: 48, y: 32)[1] < rgb(local, x: 48, y: 32)[1] - 0.001)
        let flat = film.develop(dark, shortSide: 1200, quality: .finalPhoto, contextSpace: CameraColor.working)
        #expect(abs(rgb(flat, x: 48, y: 32)[1] - rgb(local, x: 48, y: 32)[1]) < 0.001)
    }

    @Test(arguments: [FilmStock.cine50d, .gold200])
    func deepShadowsKeepTheirGradation(stock: FilmStock) throws {
        // Sampled in linear light, an 8-bit cube leaves about four levels here.
        let ramp = try #require(CIFilter(name: "CILinearGradient", parameters: [
            "inputPoint0": CIVector(x: 0, y: 0), "inputPoint1": CIVector(x: 400, y: 0),
            "inputColor0": CIColor(red: 0.004, green: 0.004, blue: 0.004, alpha: 1, colorSpace: CameraColor.working)!,
            "inputColor1": CIColor(red: 0.03, green: 0.03, blue: 0.03, alpha: 1, colorSpace: CameraColor.working)!
        ])?.outputImage).cropped(to: CGRect(x: 0, y: 0, width: 480, height: 320))
        let photo = try FilmPhotoRenderer().image(ramp, recipe: recipe(stock), quality: .finalPhoto)
        // Averaged over the grain, brightness rises all the way up.
        let columns = stride(from: 20, to: 380, by: 40).map { x in
            rgb(photo.applyingFilter("CIAreaAverage", parameters: [
                kCIInputExtentKey: CIVector(x: CGFloat(x), y: 0, z: 40, w: 320)]), x: 0, y: 0)[1]
        }
        #expect(zip(columns, columns.dropFirst()).allSatisfy { $0 < $1 })
    }

    @Test func stocksProduceDistinctRepeatableFilmColoursAndBorders() throws {
        let renderer = FilmPhotoRenderer()
        var colors = Set<[Int]>()
        let raw = input()
        let gray = CIImage(color: CIColor(red: 0.18, green: 0.18, blue: 0.18, alpha: 1,
                                           colorSpace: CameraColor.working)!).cropped(to: raw.extent)
        let logGray = CameraColor.logCoordinates(CameraColor.appleLight(gray, signal: .photo))
        #expect(FilmStock.allCases.count == 13)
        #expect(Set(FilmStock.allCases.map { FilmEdgeStyle.words(for: $0, slot: 4).map(\.text) }).count == FilmStock.allCases.count)
        for stock in FilmStock.allCases {
            // An archived print is an independent reference for the split
            // lookup. This also catches reversed slices and a stale v2 cache.
            if stock != .gold200 {
                var saved = recipe(stock)
                saved.process = .layered
                let old = try FilmStockResponse.response(for: saved)
                let current = try FilmStockResponse.response(for: recipe(stock))
                guard case .combined = old.development, case .density(let develop) = current.development else {
                    Issue.record("Wrong development version for \(stock)")
                    continue
                }
                let dyes = try develop.apply(logGray, contextSpace: CameraColor.working)
                let previous = try rgb(old.encodedPrint(logGray), x: 40, y: 40)
                let split = try rgb(current.encodedPrint(dyes), x: 40, y: 40)
                #expect(zip(previous, split).allSatisfy { abs($0 - $1) < 0.01 }, "\(stock) \(previous) vs \(split)")
            }
            let photo = try renderer.image(raw, recipe: recipe(stock), quality: .finalPhoto)
            let c = rgb(photo, x: 80, y: 90)
            if stock == .triX400 {
                #expect(abs(c[0] - c[1]) < 0.002 && abs(c[1] - c[2]) < 0.002)
            } else { #expect(c[0] > c[2]) }
            colors.insert(c.map { Int($0 * 4096) })
            let border = try renderer.frame(photo, stock: stock, position: RollPosition(exposures: 12), portrait: false)
            #expect(border.extent.size == CGSize(width: 498, height: 426))
            let center = rgb(border, x: 89, y: 143)
            for i in 0..<3 { #expect(abs(center[i] - c[i]) < 0.002) }
            let first = try #require(context.jpegRepresentation(of: border, colorSpace: CameraColor.display))
            let next = try renderer.frame(photo, stock: stock, position: RollPosition(exposures: 13), portrait: false)
            #expect(first != context.jpegRepresentation(of: next, colorSpace: CameraColor.display))
        }
        #expect(colors.count == FilmStock.allCases.count)

        // Equal BT.2020 luminance below the halation threshold must give
        // the same silver exposure and grain, even on very different hues.
        func silver(_ red: CGFloat, _ green: CGFloat) throws -> [Float] {
            let patch = CIImage(color: CIColor(red: red, green: green, blue: 0, alpha: 1,
                                               colorSpace: CameraColor.working)!).cropped(to: raw.extent)
            let print = try renderer.image(patch, recipe: recipe(.triX400), quality: .finalPhoto)
            return rgb(print, x: 80, y: 90)
        }
        let redSilver = try silver(0.3, 0)
        let greenSilver = try silver(0, 0.3 * 0.262700212 / 0.677998072)
        #expect(zip(redSilver, greenSilver).allSatisfy { abs($0 - $1) < 0.0005 }, "\(redSilver) vs \(greenSilver)")

        // Keep the gate below every preview limit. The same field at the
        // same resolution survives load shedding and slider adjustments.
        let request = recipe(.gold200)
        func patch(_ renderer: FilmPhotoRenderer, _ settings: PhotoRecipe, _ quality: FinderQuality,
                   light: CGFloat = 0.18) throws -> [Float] {
            let gray = CIColor(red: light, green: light, blue: light, alpha: 1, colorSpace: CameraColor.working)!
            let source = CIImage(color: gray).cropped(to: CGRect(x: 0, y: 0, width: 96, height: 64))
            let output = try renderer.image(source, recipe: settings, quality: quality)
            var rgba = [Float](repeating: 0, count: 16 * 16 * 4)
            context.render(output, toBitmap: &rgba, rowBytes: 16 * 16, bounds: CGRect(x: 40, y: 24, width: 16, height: 16),
                           format: .RGBAf, colorSpace: CameraColor.working)
            return stride(from: 1, to: rgba.count, by: 4).map { rgba[$0] }
        }
        let first = try patch(renderer, request, .normal)
        var next = request
        next.seed &+= 71
        let changed = try patch(renderer, next, .normal)
        #expect(zip(first, changed).filter { abs($0 - $1) > 0.0001 }.count > first.count / 2)
        let restored = try patch(renderer, request, .normal)
        #expect(zip(first, restored).allSatisfy { abs($0 - $1) < 0.0001 })
        let reduced = try patch(renderer, request, .minimum)
        let fresh = try patch(FilmPhotoRenderer(), request, .minimum)
        #expect(zip(reduced, fresh).allSatisfy { abs($0 - $1) < 0.0001 })
        #expect(zip(first, reduced).allSatisfy { abs($0 - $1) < 0.0001 })
        let resumed = try patch(renderer, request, .normal)
        #expect(zip(first, resumed).allSatisfy { abs($0 - $1) < 0.0001 })
        let brighter = try patch(renderer, request, .normal, light: 0.75)
        let freshBright = try patch(FilmPhotoRenderer(), request, .normal, light: 0.75)
        #expect(brighter.reduce(0, +) > resumed.reduce(0, +) + Float(first.count) * 0.02)
        #expect(zip(brighter, freshBright).allSatisfy { abs($0 - $1) < 0.0001 })

        // A one-pixel grain pitch makes the old repeat exactly 768 pixels.
        // Sampling overlapping strips must preserve phase but not that repeat.
        let edge = 2000 / FilmStock.gold200.texture.size
        let area = CGRect(x: 0, y: 0, width: 900, height: 900)
        func field(_ bounds: CGRect) -> CIImage {
            FilmGrain.densityField(stock: .gold200, shortSide: edge, extent: bounds, offset: .zero)
        }
        let whole = field(area)
        let strip = field(CGRect(x: 0, y: 16, width: 900, height: 64))
        let sample = rgb(whole, x: 32, y: 32)
        #expect(sample == rgb(strip, x: 32, y: 32))
        for point in [CGPoint(x: 800, y: 32), CGPoint(x: 32, y: 800)] {
            let repeated = rgb(whole, x: point.x, y: point.y)
            #expect(zip(sample, repeated).contains { abs($0 - $1) > 0.001 })
        }

        // At 4000 samples per 24 mm the v3 GOLD tile is 512 pixels across.
        // The strip must agree with the full gate without a 512-pixel repeat.
        let gate = CGRect(x: 0, y: 0, width: 6000, height: 4000)
        let grain = try GrainField.shared.get()
        let full = try grain.noise(stock: .gold200, seed: request.seed, gate: gate, aspect: 1.5, extent: gate)
        let slice = try grain.noise(stock: .gold200, seed: request.seed, gate: gate, aspect: 1.5,
                                    extent: CGRect(x: 0, y: 384, width: gate.width, height: 64))
        let origin = rgb(full, x: 247, y: 420)
        #expect(origin == rgb(slice, x: 247, y: 420))
        #expect(origin != rgb(full, x: 759, y: 420))
        #expect(origin != rgb(full, x: 247, y: 932))
    }

    @Test(arguments: [FilmStock.gold200, .cine800t, .e100, .triX400])
    func finderGrainMatchesAnAreaAverageOfTheSameExposure(stock: FilmStock) throws {
        let renderer = FilmPhotoRenderer()
        let half = CIContext(options: [.workingColorSpace: CameraColor.working, .workingFormat: CIFormat.RGBAh,
                                       .cacheIntermediates: false])
        var request = recipe(stock)
        request.aspect = .square
        request.whiteBalanceKelvin = Float(stock.balanceKelvin ?? 5500)
        for (quality, bin) in [(FinderQuality.normal, 2), (.reduced, 3), (.minimum, 4)] {
            let width = Int(try #require(quality.longEdge)) * bin
            let flat = CIImage(color: CIColor(red: 0.18, green: 0.18, blue: 0.18, alpha: 1,
                                               colorSpace: CameraColor.working)!)
                .cropped(to: CGRect(x: 0, y: 0, width: width, height: width))
            let preview = try renderer.finderImage(flat, recipe: request, quality: quality)
            let photo = try renderer.image(flat, recipe: request, quality: .finalPhoto)
            expectMatchingGrain(preview, photo, x: 48, bin: bin, context: half,
                                space: CameraColor.working, label: String(describing: quality))
        }
    }

    @Test func wideFileKeepsOriginalGrainCoordinatesAcrossRoundedDisplayTiers() throws {
        // Rounding the short side to 504 would move the ends of this scan
        // by more than half a preview pixel if it defined the film aspect.
        let rect = CGRect(x: 0, y: 0, width: 16000, height: 5044)
        let display = CGSize(width: 1600, height: 504)
        let flat = CIImage(color: CIColor(red: 0.18, green: 0.18, blue: 0.18, alpha: 1,
                                          colorSpace: NegativePixels.linear)!).cropped(to: rect)
        let ctx = NegativePixels.context()
        let tier = try #require(ctx.createCGImage(flat, from: CGRect(x: 0, y: 0, width: 2000, height: 631),
                                                format: .RGBAh, colorSpace: NegativePixels.linear))
        let file = FileFilmPreview(image: tier, sceneReferred: false, sourceAspect: rect.width / rect.height)
        let look = CameraFilmLook.film(.ektar100)
        let preview = try NegativeMetalRenderer.displayImage(.file(file), appearance: .init(look: look), size: display)
        let export = try FilmPhotoRenderer().applyLook(look, to: flat, strength: 1, frameSize: rect.size, quality: .finalPhoto)
        expectMatchingGrain(preview, export, x: 48, bin: 10, context: ctx, space: NegativePixels.linear, label: "wide scan")
    }

    private func expectMatchingGrain(_ small: CIImage, _ large: CIImage, x: Int, bin: Int,
                                     context: CIContext, space: CGColorSpace, label: String) {
        let side = 80
        func samples(_ image: CIImage, bin: Int) -> [Double] {
            let width = side * bin
            let origin = (Int(image.extent.height) - width) / 2
            let area = CGRect(x: x * bin, y: origin, width: width, height: width)
            var pixels = [SIMD4<Float>](repeating: .zero, count: width * width)
            context.render(image, toBitmap: &pixels, rowBytes: width * 16, bounds: area, format: .RGBAf,
                           colorSpace: space)
            // Direct box integration of actual linear-light output pixels,
            // independent of the renderer's texture and footprint choices.
            var mean = [Double](repeating: 0, count: side * side)
            for y in 0..<width {
                for x in 0..<width {
                    mean[(y / bin) * side + x / bin] += Double(pixels[y * width + x].y) / Double(bin * bin)
                }
            }
            return mean
        }
        let preview = samples(small, bin: 1)
        let photo = samples(large, bin: bin)
        let a = preview.reduce(0, +) / Double(preview.count)
        let b = photo.reduce(0, +) / Double(photo.count)
        var xx = 0.0, yy = 0.0, xy = 0.0
        for (x, y) in zip(preview, photo) {
            xx += (x - a) * (x - a)
            yy += (y - b) * (y - b)
            xy += (x - a) * (y - b)
        }
        #expect(abs(a - b) < 0.003, "\(label), mean \(a) vs \(b)")
        #expect(yy > 0.001, "\(label), missing grain")
        #expect(abs(sqrt(xx / yy) - 1) < 0.12, "\(label), RMS ratio \(sqrt(xx / yy))")
        #expect(xy / sqrt(xx * yy) > 0.95, "\(label), correlation \(xy / sqrt(xx * yy))")
    }

    @Test func cropMirrorAndPortraitRails() throws {
        let renderer = FilmPhotoRenderer()
        let dimensions: [(PhotoAspect, Int, Int)] = [(.classic, 480, 320), (.standard, 480, 360),
            (.square, 360, 360), (.wide, 480, 270), (.panorama, 480, 177)]
        for (aspect, width, height) in dimensions {
            var options = recipe(.provia100f)
            options.aspect = aspect
            options.mirror = true
            // During a transition all five choices share one field. Its visible
            // portion must map to the same sensor pixels as the settled crop.
            let finder = try renderer.finderImage(input(), recipe: options, quality: .normal, fullField: true)
            #expect(finder.extent.size == CGSize(width: 480, height: 360))
            let preview = CameraGate(in: CGSize(width: 640, height: 480), aspect: aspect, portrait: false,
                                     edges: nil, sharedAspect: 4.0 / 3)
            #expect(preview.surface == CGSize(width: 640, height: 480))
            let pixels = finder.extent.width / (preview.surface.width * preview.scale)
            #expect(abs(preview.image.width * pixels - CGFloat(width)) < 0.51)
            #expect(abs(preview.image.height * pixels - CGFloat(height)) < 0.51)
            let settled = try renderer.finderImage(input(), recipe: options, quality: .normal)
            #expect(settled.extent.size == CGSize(width: width, height: height))
            // The first settled frame can land in the previous full-field
            // drawable. Its aperture must remain centered and undistorted.
            let frame = CameraFeed.Frame(image: settled, transition: nil, histogram: nil, sharedAspect: 4.0 / 3)
            let canvas = frame.displayImage
            let opening = aspect.crop(in: finder.extent.size, portrait: false)
            #expect(canvas.extent.size == finder.extent.size)
            #expect(canvas.extent.minX == -opening.minX && canvas.extent.minY == -opening.minY)
            let display = try NegativeMetalRenderer.displayImage(.finder(canvas, sessionID: UUID()),
                                                                 appearance: .init(), size: finder.extent.size)
            #expect(display.extent == finder.extent)
            if aspect != .standard {
                let margin = rgb(display, x: 4, y: 4)
                #expect(margin.allSatisfy { $0 == 0 })
            }
            let photo = try renderer.image(input(), recipe: options, quality: .finalPhoto)
            #expect(photo.extent.size == CGSize(width: width, height: height))
            let pixel = rgb(photo, x: 42, y: 56)
            #expect(pixel[2] > pixel[0])
            let transition = rgb(finder, x: opening.minX + 42, y: opening.minY + 56)
            let projected = rgb(display, x: opening.minX + 42, y: opening.minY + 56)
            #expect(zip(projected, transition).allSatisfy { abs($0 - $1) < 0.0005 }, "\(aspect)")
            #expect(zip(pixel, transition).allSatisfy { abs($0 - $1) < 0.0005 }, "\(aspect)")
            options.portrait = true
            let vertical = try renderer.image(input(width: 360, height: 480), recipe: options, quality: .finalPhoto)
            #expect(vertical.extent.size == CGSize(width: height, height: width))
            let framed = try renderer.frame(vertical, stock: options.stock, position: RollPosition(), portrait: true)
            #expect(framed.extent.width > vertical.extent.width && framed.extent.height > vertical.extent.height)
            let gate = CameraGate(in: framed.extent.size, aspect: aspect, portrait: true, edges: .automatic,
                                  sharedAspect: 4.0 / 3)
            #expect(abs(framed.extent.width / framed.extent.height - gate.outer.width / gate.outer.height) < 0.01)
            let portraitPixels = 480 / (gate.surface.height * gate.scale)
            #expect(abs(gate.image.width * portraitPixels - CGFloat(height)) < 0.51)
            #expect(abs(gate.image.height * portraitPixels - CGFloat(width)) < 0.51)
            let across = try renderer.frame(vertical, stock: options.stock, position: RollPosition(), portrait: true,
                                            edgePosition: .topBottom)
            let rotatedGate = CameraGate(in: across.extent.size, aspect: aspect, portrait: true, edges: .topBottom)
            #expect(abs(rotatedGate.image.width - vertical.extent.width) < 2)
            #expect(abs(rotatedGate.image.height - vertical.extent.height) < 3)
            let right = rgb(across, x: across.extent.midX + 36, y: across.extent.midY)
            let left = rgb(across, x: across.extent.midX - 36, y: across.extent.midY)
            #expect(left[2] > left[0] && right[0] > right[2])
        }
        let source = CGSize(width: 480, height: 360)
        let crop = CGRect(x: 60, y: 0, width: 360, height: 360)
        let corner = FilmCameraModel.focusCoordinates(.zero, front: true, crop: crop, size: source, angle: 90)
        #expect(corner == CGPoint(x: 0, y: 0.125))
        var zoomed = recipe()
        zoomed.sharedAspect = 16.0 / 9
        zoomed.cropZoom = 2
        zoomed.portrait = true
        zoomed.aspect = .square
        let field = try renderer.finderImage(input(width: 360, height: 480), recipe: zoomed, quality: .normal,
                                             fullField: true)
        #expect(field.extent.size == CGSize(width: 135, height: 240))

        // Reserve the entire quality budget for the square once the switch
        // settles. Scaling the 16:9 field first leaves just 900 or 450 pixels.
        var square = recipe()
        square.sharedAspect = 16.0 / 9
        square.aspect = .square
        let uhd = input(width: 3840, height: 2160)
        let normal = try renderer.finderImage(uhd, recipe: square, quality: .normal)
        let minimum = try renderer.finderImage(uhd, recipe: square, quality: .minimum)
        #expect(normal.extent.size == CGSize(width: 1600, height: 1600))
        #expect(minimum.extent.size == CGSize(width: 800, height: 800))
    }

    @Test func comparisonThumbnailsUseOneNativeGateAndPreserveSignalCodes() async throws {
        let extent = CGRect(x: 13, y: 17, width: 1201, height: 801)
        // The chooser has already delivered the selected film before this slice.
        let stocks: ArraySlice<FilmStock> = [.c200, .gold200, .cine50d, .cine800t, .triX400].dropFirst()
        func scanline(_ image: CGImage) -> [UInt8] {
            var bytes = [UInt8](repeating: 0, count: 420 * 4)
            context.render(CIImage(cgImage: image), toBitmap: &bytes, rowBytes: 420 * 4,
                           bounds: CGRect(x: 0, y: 110, width: 420, height: 1), format: .RGBA8, colorSpace: CameraColor.display)
            return bytes
        }
        let cases = CameraSignal.allCases.map { ($0, false) } + [(.appleLog2, true), (.hlg, true)]
        for (signal, pro) in cases {
            var selected = recipe()
            selected.signal = signal
            selected.mirror = true
            selected.sharedAspect = 16.0 / 9
            if pro && signal == .appleLog2 {
                // At 3200 K, 800T must not reuse 50D's adapted reflection.
                selected.whiteBalanceKelvin = 3200
                selected.pro = .init(filter: .clear, autoCorrectScan: false)
            } else if pro {
                selected.pro = .init(filter: .amber85, autoCorrectScan: true, nd: .nd2)
            }
            let code: CGFloat
            switch signal {
            case .photo, .bayerRAW, .proRAW: code = 0.18
            case .hlg: code = 0.37825888
            case .appleLog, .appleLog2: code = 0.48827246
            }
            let gray = CIColor(red: code, green: code, blue: code, alpha: 1, colorSpace: CameraColor.working)!
            // The bright left strip moves to the right after mirroring. A
            // neighbouring cell's halo must not spill into the dark left edge.
            let strip = CIImage(color: .white).cropped(to: CGRect(x: 13, y: 240, width: 141, height: 578))
            let source = strip.composited(over: CIImage(color: gray).cropped(to: extent))
            let worker = StockThumbnails(source: source, recipe: selected)
            let row = try await worker.thumbnails(stocks)
            #expect(row.count == stocks.count)
            for stock in stocks {
                let thumbnail = try #require(row[stock])
                #expect(thumbnail.width == 420 && thumbnail.height == 280)
                let single = try await worker.thumbnails([stock])
                let individual = try #require(single[stock])
                let pixels = scanline(thumbnail)
                #expect(pixels[419 * 4] > pixels[0])
                let view = CIImage(cgImage: thumbnail)
                #expect(rgb(view, x: 410, y: 240)[0] > rgb(view, x: 410, y: 20)[0])
                let individualPixels = scanline(individual)
                let differences = pixels.indices.map { abs(Int(pixels[$0]) - Int(individualPixels[$0])) }
                let worst = try #require(differences.indices.max { differences[$0] < differences[$1] })
                #expect(differences[worst] <= 1, "\(signal.rawValue) \(stock.rawValue) x=\(worst / 4) channel=\(worst % 4), \(pixels[worst]) vs \(individualPixels[worst])")
                let patch = rgb(view, x: 180, y: 110)
                #expect(patch == rgb(CIImage(cgImage: individual), x: 180, y: 110))
                var standard = recipe(stock)
                standard.whiteBalanceKelvin = selected.whiteBalanceKelvin
                standard.pro = selected.pro
                standard.signal = .photo
                let reference = CIImage(color: CIColor(red: 0.18, green: 0.18, blue: 0.18,
                                                       alpha: 1, colorSpace: CameraColor.working)!)
                    .cropped(to: CGRect(x: 0, y: 0, width: 420, height: 280))
                let photo = try FilmPhotoRenderer().image(reference, recipe: standard, quality: .finalPhoto)
                #expect(zip(patch, rgb(photo, x: 180, y: 110)).allSatisfy { abs($0 - $1) < 0.006 })
            }
        }
    }

    @Test func focusGateExcludesLeaderAndRailsInBothOrientations() {
        #expect(StillCamera.captureAngle(89.9) == 90)
        #expect(StillCamera.captureAngle(359.9) == 0)
        #expect(StillCamera.captureAngle(-90) == 270)
        // AVMakeRect's centred fit can place an edge a few ULPs from zero.
        func expectRect(_ actual: CGRect, _ expected: CGRect) {
            #expect(abs(actual.minX - expected.minX) < 1e-9)
            #expect(abs(actual.minY - expected.minY) < 1e-9)
            #expect(abs(actual.maxX - expected.maxX) < 1e-9)
            #expect(abs(actual.maxY - expected.maxY) < 1e-9)
        }
        let size = CGSize(width: 374, height: 320)
        let landscape = CameraGate(in: size, aspect: .classic, portrait: false, edges: .automatic)
        expectRect(landscape.outer, CGRect(origin: .zero, size: size))
        expectRect(landscape.image, CGRect(x: 7, y: 40, width: 360, height: 240))
        let portrait = CameraGate(in: CGSize(width: 320, height: 374), aspect: .classic, portrait: true, edges: .automatic)
        expectRect(portrait.image, CGRect(x: 40, y: 7, width: 240, height: 360))
        let across = CameraGate(in: CGSize(width: 254, height: 440), aspect: .classic, portrait: true, edges: .topBottom)
        expectRect(across.image, CGRect(x: 7, y: 40, width: 240, height: 360))
        let sides = CameraGate(in: CGSize(width: 440, height: 254), aspect: .classic, portrait: false, edges: .leftRight)
        expectRect(sides.image, CGRect(x: 40, y: 7, width: 360, height: 240))
        let clean = CameraGate(in: size, aspect: .square, portrait: true, edges: nil)
        #expect(clean.image == clean.outer && clean.image.width == 320)
        // Docked to the side of the screen: on a phone over the left rail and
        // never over the picture beside it, otherwise over the picture.
        for edges in [FilmEdgePosition.leftRight, .topBottom, nil] {
            let space = CGSize(width: 402, height: 662)
            let gate = CameraGate(in: space, aspect: .classic, portrait: true, edges: edges)
            let place = CameraPlacement(picture: gate.outer.height, in: space.height, shutterBelow: true)
            let histogram = CameraHistogramPlacement(gate: gate, top: place.top, in: space, shutterBelow: true,
                                                      dialsHeight: place.dialsHeight)
            #expect(histogram.frame.minX == 0 && histogram.frame.height > 200)
            #expect(histogram.coversEdge == (edges == .leftRight))
            #expect(histogram.frame.maxX <= (edges == .leftRight ? gate.image.minX : 54))
            #expect(histogram.frame.maxY <= space.height - place.dialsHeight)
        }
        // A square with horizontal perforations used to hide the bottom of
        // the picture behind the Pro panel despite unused space at the top.
        let phone = CGSize(width: 402, height: 662)
        let reserve = CameraPlacement.controlsHeight(largeText: false)
        let square = CameraGate(in: phone, aspect: .square, portrait: true, edges: .topBottom, controlsHeight: reserve)
        let layout = CameraPlacement(picture: square.outer.height, in: phone.height, shutterBelow: true)
        #expect(layout.top + square.outer.height <= phone.height - layout.dialsHeight + 0.01)
        // The frame selector shares the header, so the strip takes the full
        // width: the 24 mm square inside 25.4 mm of film is 380 pt here.
        #expect(square.outer.width == phone.width)
        #expect(abs(square.image.width - phone.width * 24 / 25.4) < 1e-9)
        #expect(abs(square.image.height - square.image.width) < 1e-9)
        // The lens stops lie on the picture or below it, and never across its edge.
        // Above the shutter they rest next to it instead of floating between.
        for height in stride(from: 150.0, through: 700, by: 10) {
            for shutterBelow in [true, false] {
                let place = CameraPlacement(picture: height, in: 658, shutterBelow: shutterBelow)
                #expect(place.top >= 0 && place.top + place.bottom == max(0, 658 - height))
                #expect(place.stops >= place.bottom + 8 || place.stops + CameraPlacement.stopsHeight + 8 <= place.bottom)
                if shutterBelow && place.stops < place.bottom { #expect(place.stops == 8) }
            }
        }
        // Beside the shutter a wide frame moves up to keep the stops off it.
        let panorama = CameraPlacement(picture: 300, in: 380, shutterBelow: false)
        #expect(panorama.stops + CameraPlacement.stopsHeight + 8 <= panorama.bottom)
        #expect(panorama.top < panorama.bottom)
        // A 16:9 finder and a 4:3 photo agree on a common sensor area.
        let landscapeCrop = PhotoAspect.square.crop(in: CGSize(width: 4000, height: 3000),
                                                    portrait: false, sharedAspect: 16.0 / 9)
        expectRect(landscapeCrop, CGRect(x: 875, y: 375, width: 2250, height: 2250))
        let portraitCrop = PhotoAspect.square.crop(in: CGSize(width: 3000, height: 4000),
                                                   portrait: true, sharedAspect: 16.0 / 9)
        expectRect(portraitCrop, CGRect(x: 375, y: 875, width: 2250, height: 2250))
    }

    @Test func printedTracksUseTheStockAndFrameRatherThanTheVirtualRoll() throws {
        let gold = try #require(FilmEdgeCode(.gold200))
        // GOLD 200 (96-12), full frame 13. Half-frame and check bits change together.
        let whole = gold.tracks(frame: 13, half: false)
        let half = gold.tracks(frame: 13, half: true)
        #expect(whole.data == 0x55818695)
        #expect(whole.clock == half.clock && (whole.data ^ half.data) == 0x50)
        // Data tracks decoded from photographs of processed film.
        let read: [(FilmStock, Int, Int)] = [(.ultramax400, 3, 0b1010101011111001110000110010101),
                                             (.fuji400, 5, 0b1010101011111001110001010010101),
                                             (.xtra400, 4, 0b1010100100111001000001000000101)]
        for (stock, frame, bits) in read {
            #expect(FilmEdgeCode(stock)?.tracks(frame: frame, half: false).data == bits)
        }
        #expect(FilmEdgeCode(.provia100f) == nil)
        #expect(FilmEdgeCode(.cine800t) == nil)
        // Beyond the last frame Fujifilm prints its end mark once. Others keep counting.
        #expect([36, 37, 38].map { FilmEdgeStyle.number(for: .c200, slot: $0) } == ["36", "E", nil])
        #expect(FilmEdgeStyle.number(for: .gold200, slot: 37) == "37")

        // The measured strip, 20 px/mm on 760 × 700. Between the first two holes,
        // C200 has a red stripe on top only, X-TRA a green one on both rails.
        let border = FilmBorder()
        let photo = input(width: 720, height: 480)
        let c200 = try border.adding(to: photo, stock: .c200, frame: 13, portrait: false, edgeWidth: .full)
        #expect(rgb(c200, x: 95, y: 631)[0] > 0.35)
        #expect(rgb(c200, x: 95, y: 68)[0] < 0.05)
        let xtra = try border.adding(to: photo, stock: .xtra400, frame: 13, portrait: false, edgeWidth: .full)
        for y in [57, 642] { #expect(rgb(xtra, x: 95, y: CGFloat(y))[1] > 0.15) }

        // Probe the inner tip of the white slide holes, outside the overlap
        // of an upright and a mirrored cut. Reusing an unflipped mask fails.
        let slide = try border.adding(to: photo, stock: .provia100f, frame: 13, portrait: false, edgeWidth: .full)
        for y in [84, 615] {
            #expect(rgb(slide, x: 47, y: CGFloat(y)).allSatisfy { $0 > 0.7 })
            #expect(rgb(slide, x: 95, y: CGFloat(y)).allSatisfy { $0 < 0.05 })
        }
        // Slim rails show the same film smaller. The first hole keeps its proportions.
        let slim = try border.adding(to: photo, stock: .provia100f, frame: 13, portrait: false)
        #expect(slim.extent.size == CGSize(width: 748, height: 640))
        for y in [64, 575] { #expect(rgb(slim, x: 28, y: CGFloat(y)).allSatisfy { $0 > 0.7 }) }
    }

    @Test func independentFinderOverlayLeavesTheLivePictureVisible() async throws {
        for position in [FilmEdgePosition.leftRight, .topBottom] {
            let art = FilmBorder.Preview(stock: .cine800t, frame: 1, aspect: .classic, portrait: true, position: position)
            let overlay = CIImage(cgImage: try await art.render())
            let gate = CameraGate(in: overlay.extent.size, aspect: .classic, portrait: true, edges: position)
            #expect(abs(gate.outer.width - overlay.extent.width) < 1)
            #expect(abs(gate.outer.height - overlay.extent.height) < 1)
            let white = CIImage(color: .white).cropped(to: overlay.extent)
            let picture = overlay.composited(over: white)
            let center = rgb(picture, x: gate.image.midX, y: gate.image.midY)
            #expect(center.allSatisfy { $0 > 0.99 })
            let rail = rgb(picture, x: gate.image.minX / 2, y: gate.image.midY)
            #expect(rail[2] < 0.5)
        }
    }

    @Test func togglesAreIndependentAndPersist() throws {
        let suite = "camera.prefs." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let initial = CameraPreferences(defaults: defaults)
        #expect(initial.home == nil)
        #expect(initial.metering == .smart)
        #expect(!initial.autoCorrectScan)
        #expect(initial.edgePosition == .automatic)
        #expect(!initial.plain && !initial.original && !initial.mirror && !initial.framePreview)
        #expect(initial.showHistogram && initial.highlightEV == 3 && initial.shadowEV == -6)
        #expect(initial.format == .proRAW && initial.format.fallbacks == CameraSignal.automatic)
        #expect(CameraSignal.bayerRAW.fallbacks == [.bayerRAW, .photo] && CameraSignal.photo.fallbacks == [.photo])
        let original = initial.recipe(portrait: true, front: false, signal: .photo, kelvin: 5200, seed: 1)
        #expect(original.tint == 0)
        initial.showHistogram = false
        initial.highlightEV = 8.0 / 3
        initial.shadowEV = -10.0 / 3
        #expect(initial.recipe(portrait: true, front: false, signal: .photo, kelvin: 5200, seed: 1) == original)
        initial.home = .camera
        initial.mirror = true
        initial.original = true
        initial.aspect = .panorama
        initial.metering = .partial
        initial.stock = .cine800t
        initial.autoCorrectScan = true
        initial.tint = -27
        initial.edgePosition = .leftRight
        initial.format = .bayerRAW
        let again = CameraPreferences(defaults: defaults)
        #expect(again.home == .camera && again.aspect == .panorama && again.stock == .cine800t)
        #expect(again.metering == .partial && again.format == .bayerRAW)
        defaults.set("unknown", forKey: CameraPreference.metering)
        #expect(CameraPreferences(defaults: defaults).metering == .smart)
        // Video signals only decode old journals. They are never a capture choice.
        defaults.set(CameraSignal.appleLog.rawValue, forKey: CameraPreference.format)
        #expect(CameraPreferences(defaults: defaults).format == .proRAW)
        #expect(again.original && !again.plain && again.mirror)
        #expect(again.autoCorrectScan)
        #expect(again.tint == -27 && again.recipe(portrait: true, front: true, signal: .proRAW, kelvin: 4100, seed: 2).tint == -27)
        #expect(!again.showHistogram && again.highlightEV == 8.0 / 3 && again.shadowEV == -10.0 / 3)
        defaults.set(-2, forKey: CameraPreference.highlightEV)
        defaults.set(0, forKey: CameraPreference.shadowEV)
        defaults.set(-101, forKey: CameraPreference.tint)
        let repaired = CameraPreferences(defaults: defaults)
        #expect(repaired.highlightEV == 3 && repaired.shadowEV == -6)
        #expect(repaired.tint == 0)
        #expect(!again.framePreview && again.edgePosition == .leftRight)
        #expect(again.recipe(portrait: false, front: false, signal: .photo, kelvin: 4000, seed: 2).edgePosition == .leftRight)
        #expect(!again.recipe(portrait: false, front: false, signal: .photo, kelvin: 4000, seed: 2).mirror)
        #expect(again.recipe(portrait: false, front: true, signal: .photo, kelvin: 4000, seed: 2).mirror)
    }

    @Test func rollsArePerStockAndRestoreAcrossPendingAndCommittedPhotos() async throws {
        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let archive = CameraPhotoArchive(root: folder)
        let original = try jpeg()
        _ = try await archive.open()
        do {
            _ = try await archive.enqueue(Data(), recipe: recipe(), date: Date())
            Issue.record("An empty capture must not reserve a frame")
        } catch CameraPhotoError.capture {}
        for _ in 1...35 {
            let shot = try await archive.enqueue(original, recipe: recipe(), date: Date())
            try await archive.finish(shot)
        }
        let last = try await archive.enqueue(original, recipe: recipe(), date: Date())
        let alternate = try await archive.enqueue(original, recipe: recipe(.cine400d), date: Date())
        let next = try await archive.enqueue(original, recipe: recipe(), date: Date())
        #expect(last.position.frame == 36 && last.position.roll == 1)
        #expect(alternate.position.frame == 1 && alternate.position.roll == 1)
        #expect(next.position.frame == 1 && next.position.roll == 2)
        try await archive.submitting(last.id, true)
        try await archive.finish(next)
        let library = CameraAlbumProbe()
        let resumed = CameraDelivery(root: folder, library: library)
        await resumed.activate()
        try await waitFor { resumed.pending.count == 1 && !resumed.busy }
        #expect(resumed.firstIssue?.issue == .uncertain)
        #expect(library.batches.count == 1 && library.batches[0].count == 1)
        #expect(resumed.position(.gold200).label == "002 · 02/36")
        // Stale recovery buttons and timed retries must not resolve an
        // unacknowledged Photos transaction on the user's behalf.
        await resumed.resolve(last.id, action: .discard)
        await resumed.resolve(last.id, action: .originalOnly)
        await resumed.resolve(last.id)
        #expect(resumed.firstIssue?.issue == .uncertain && library.attempts == 1)
        #expect(try await resumed.exportOriginal(last) == original)
        await resumed.resolve(last.id, action: .alreadySaved)
        #expect(resumed.pending.isEmpty && library.batches.count == 1)
        #expect(!FileManager.default.fileExists(atPath: archive.original(last).path))
    }

    @Test func interruptionAtAtomicSourceWriteKeepsOnlyCompleteShots() async throws {
        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let archive = CameraPhotoArchive(root: folder)
        _ = try await archive.open()
        let original = try jpeg()
        let first = try await archive.enqueue(original, recipe: recipe(), date: Date())
        let next = try await archive.enqueue(original, recipe: recipe(), date: Date())
        // Simulate interruption after the second reservation but before the
        // filesystem makes the atomic image write visible.
        try FileManager.default.removeItem(at: archive.original(next))
        let recovered = CameraPhotoArchive(root: folder)
        let state = try await recovered.open()
        #expect(state.pending.map(\.id) == [first.id])
        let replacement = try await recovered.enqueue(original, recipe: recipe(), date: Date())
        #expect(replacement.position == next.position)
        let relaunched = try await CameraPhotoArchive(root: folder).open()
        #expect(relaunched.pending.map(\.id) == [first.id, replacement.id])
        #expect(relaunched.exposures["gold200"] == 2)
    }

    @Test func projectSwitchIsolatesCountersAndKeepsQueuedShotsInTheirOriginalAlbum() async throws {
        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let files = FileManager.default
        defer { try? files.removeItem(at: folder) }
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        // A real v1 journal has no projects, album or selected-project key.
        try Data(#"{"exposures":{"gold200":35,"cine50d":38},"pending":[],"submitted":[]}"#.utf8)
            .write(to: folder.appending(path: "rolls.json"))
        let library = CameraAlbumProbe()
        let suite = "camera.widget.project." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = CameraWidgetStore(directory: folder)
        let preferences = CameraPreferences(defaults: defaults)
        preferences.stock = .gold200
        var refreshes: [Bool] = []
        let publisher = CameraWidgetPublisher(preferences: preferences, store: store) { refreshes.append($0) }
        let queue = CameraDelivery(root: folder, library: library, widgets: publisher)
        await queue.loadAlbum()
        await queue.activate()
        await publisher.lastWrite?.value
        #expect(store.read()?.position.label == "001 · 36/36")
        preferences.stock = .cine50d
        await publisher.lastWrite?.value
        #expect(store.read()?.position.label == "002 · 03/36")
        preferences.stock = .triX400
        preferences.stock = .gold200
        await publisher.lastWrite?.value
        #expect(store.read()?.stock == .gold200)
        let previous = queue.currentProject
        #expect(previous.name == nil && queue.albumReady && queue.album.isEmpty)
        #expect(queue.position(.gold200).label == "001 · 36/36" && queue.position(.cine50d).label == "002 · 03/36")
        let data = try jpeg()
        let date = Date(timeIntervalSinceReferenceDate: 818_000_000.125)
        queue.suspend()
        #expect(refreshes.last == true)
        try #require(queue.beginCapture())
        await #expect(throws: CameraPhotoError.unavailable) { try await queue.createProject(named: "Busy") }
        await #expect(throws: CameraPhotoError.unavailable) { try await queue.deleteProject(previous.id) }
        let old = try await queue.accept(data, recipe: recipe(), date: date)
        #expect(old.position.frame == 36 && old.projectID == previous.id)
        await publisher.lastWrite?.value
        #expect(store.read()?.position.label == "002 · 01/36" && store.read()?.position.completedFraction == 0)
        #expect(refreshes.last == false)
        await #expect(throws: CameraPhotoError.unavailable) { try await queue.createProject(named: "  ") }
        await #expect(throws: CameraPhotoError.unavailable) { try await queue.selectProject(UUID()) }
        try await queue.createProject(named: "  Night Walk  ")
        let night = queue.currentProject
        await publisher.lastWrite?.value
        let empty = try #require(store.read())
        #expect(empty.stock == .gold200 && empty.position.label == "001 · 01/36")
        let refreshCount = refreshes.count
        await #expect(throws: CameraPhotoError.projectHasPendingPhotos) { try await queue.deleteProject(previous.id) }
        #expect(night.name == "Night Walk" && queue.projects == [previous, night])
        #expect(old.projectLabel(in: queue.projects).contains(previous.albumTitle))
        #expect(FilmStock.allCases.allSatisfy { queue.position($0) == RollPosition() })
        try #require(queue.beginCapture())
        let first = try await queue.accept(data, recipe: recipe(.cine50d), date: date.addingTimeInterval(30))
        await publisher.lastWrite?.value
        #expect(store.read() == empty && refreshes.count == refreshCount)
        try #require(queue.beginCapture())
        let second = try await queue.accept(data, recipe: recipe(), date: date.addingTimeInterval(10))
        #expect(first.position.frame == 1 && second.position.frame == 1 && queue.album.isEmpty)
        #expect(first.projectLabel(in: queue.projects).contains("Night Walk"))
        // Both projects drain after relaunch. The dates differ from save
        // order, so prepending the last completed image would be wrong.
        let restored = CameraDelivery(root: folder, library: library)
        await restored.activate()
        await restored.loadAlbum()
        try await waitFor { restored.pending.isEmpty && !restored.busy }
        #expect(restored.currentProject == night && restored.projects == [previous, night])
        #expect(restored.album.map(\.id) == [first.id, second.id])
        #expect(restored.album.map(\.stock) == [.cine50d, .gold200])
        #expect(restored.position(.gold200).frame == 2 && restored.position(.cine50d).frame == 2)
        try await restored.selectProject(previous.id)
        #expect(restored.position(.gold200).label == "002 · 01/36" && restored.position(.cine50d).label == "002 · 03/36")
        #expect(restored.album == [CameraAlbumPhoto(old)])
        let photo = try #require(restored.album.first)
        let review = try #require(await restored.albumImage(photo, longEdge: 2048))
        #expect(review.width == 498 && review.height == 426)
        #expect(rgb(CIImage(cgImage: review), x: 100, y: 210)[0] > rgb(CIImage(cgImage: review), x: 380, y: 210)[0])
        try await restored.selectProject(night.id)
        #expect(restored.album == [CameraAlbumPhoto(first), CameraAlbumPhoto(second)])
        let reopened = CameraDelivery(root: folder, library: library)
        await reopened.activate()
        await reopened.loadAlbum()
        #expect(reopened.album == restored.album && library.batches.count == 3)
        try await reopened.removeReview(CameraAlbumPhoto(first))
        #expect(reopened.album == [CameraAlbumPhoto(second)])
        #expect(reopened.position(.cine50d).frame == 2 && library.batches.count == 3)
        let onDisk = try await CameraAlbumReader(root: folder).list(projectID: night.id)
        #expect(onDisk == reopened.album)
        try await reopened.createProject(named: "Spare")
        let spare = reopened.currentProject
        try await reopened.selectProject(night.id)
        try await reopened.deleteProject(spare.id)
        #expect(reopened.currentProject == night && reopened.album == [CameraAlbumPhoto(second)])
        // Make the journal write fail while the album directory is writable.
        let recovery = folder.appending(path: "rolls-recovery.json")
        let backup = folder.appending(path: "recovery-fixture.json")
        try files.moveItem(at: recovery, to: backup)
        try files.createDirectory(at: recovery, withIntermediateDirectories: false)
        await #expect(throws: (any Error).self) { try await reopened.deleteProject(night.id) }
        #expect(reopened.currentProject == night && reopened.canChangeProject)
        #expect(files.fileExists(atPath: CameraAlbumPhoto(second).url(in: folder).path))
        try files.removeItem(at: recovery)
        try files.moveItem(at: backup, to: recovery)
        try await reopened.deleteProject(night.id)
        #expect(reopened.projects == [previous] && reopened.currentProject == previous)
        #expect(!files.fileExists(atPath: CameraAlbumPhoto(second).url(in: folder).path))
        #expect(reopened.album == [CameraAlbumPhoto(old)])
        #expect(reopened.position(.gold200).label == "002 · 01/36")
        try await reopened.deleteProject(previous.id)
        let fresh = reopened.currentProject
        #expect(fresh.name == nil && fresh.id != previous.id && reopened.projects == [fresh])
        #expect(reopened.albumReady && reopened.album.isEmpty && reopened.position(.gold200) == RollPosition())
        let removedCopy = CameraAlbumPhoto(old).url(in: folder)
        #expect(!files.fileExists(atPath: removedCopy.path))
        // Relaunch with the deletion committed and the old album still on disk.
        try files.createDirectory(at: removedCopy.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: removedCopy)
        let afterDeletion = CameraDelivery(root: folder, library: library)
        await afterDeletion.activate()
        await afterDeletion.loadAlbum()
        #expect(afterDeletion.projects == [fresh] && afterDeletion.currentProject == fresh)
        #expect(afterDeletion.album.isEmpty && afterDeletion.canAccept && library.batches.count == 3)
        #expect(!files.fileExists(atPath: removedCopy.path))
        afterDeletion.suspend()
        try #require(afterDeletion.beginCapture())
        let next = try await afterDeletion.accept(data, recipe: recipe(), date: date)
        #expect(next.albumProjectID == fresh.id && next.position == RollPosition())
    }

    @Test func failedPlainEncodeDiscardsOnlyNewRenditionsAndCanRetry() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let files = FileManager.default
        defer { try? files.removeItem(at: root) }
        let archive = CameraPhotoArchive(root: root)
        _ = try await archive.open()
        var request = recipe()
        request.edgePosition = .leftRight
        request.pro = .init(filter: .clear, autoCorrectScan: false, nd: .nd4)
        request.savePlain = true
        request.saveOriginal = true
        let original = try jpeg()
        let shot = try await archive.enqueue(original, recipe: request, date: Date())
        let source = archive.original(shot)
        let folder = source.deletingLastPathComponent()
        let processor = CameraPhotoProcessor()

        // Leave the framed path writable, but block both the HEIF encoder
        // and its JPEG fallback for the second copy. Neither marker is ours.
        let blockers = ["gold200-1-1-plain.heic", "gold200-1-1-plain.jpg"].map { folder.appendingPathComponent($0) }
        let marker = Data("pre-existing".utf8)
        for directory in blockers {
            try files.createDirectory(at: directory, withIntermediateDirectories: false)
            try marker.write(to: directory.appendingPathComponent("keep"))
        }
        let before = try Set(files.contentsOfDirectory(atPath: folder.path))
        await #expect(throws: (any Error).self) { try await processor.render(shot, source: source) }
        #expect(try Set(files.contentsOfDirectory(atPath: folder.path)) == before)
        #expect(try Data(contentsOf: source) == original)
        for directory in blockers {
            #expect(try Data(contentsOf: directory.appendingPathComponent("keep")) == marker)
            try files.removeItem(at: directory)
        }
        let retry = try await processor.render(shot, source: source)
        #expect(retry.count == 3 && retry.last == source)
        let framed = try #require(CIImage(contentsOf: retry[0]))
        let plain = try #require(CIImage(contentsOf: retry[1]))
        #expect(framed.extent.size == CGSize(width: 586, height: 338))
        #expect(plain.extent.size == CGSize(width: 480, height: 320))
        let preview = try FilmPhotoRenderer().preview(shot: shot, source: source, longEdge: 720)
        #expect(preview.width == 586 && preview.height == 338)
        #expect(try Data(contentsOf: source) == original)
        #expect(try Set(files.contentsOfDirectory(atPath: folder.path)) == Set(retry.map(\.lastPathComponent)))
    }

    @Test func fourSaveCombinationsCommitOnlyOnceEachAndKeepOriginalBytes() async throws {
        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = CameraAlbumProbe()
        let background = CameraBackgroundProbe()
        let queue = CameraDelivery(root: folder, library: library, background: background)
        await queue.activate()
        let data = try jpeg()
        let base = queue.requiredBytes(width: 480, height: 360, recipe: recipe())
        var raw = recipe()
        raw.signal = .proRAW
        #expect(queue.requiredBytes(width: 480, height: 360, recipe: raw) > base)
        var log = recipe()
        log.signal = .appleLog
        #expect(queue.requiredBytes(width: 480, height: 360, recipe: log) > base)
        for (plain, original) in [(false,false), (true,false), (false,true), (true,true)] {
            var request = recipe()
            request.savePlain = plain
            request.saveOriginal = original
            try #require(queue.beginCapture())
            if !plain && !original {
                queue.suspend()
                let expire = try #require(background.expirations.first)
                expire()
                // There must be no intervening suspension point before end.
                #expect(background.ended == [UIBackgroundTaskIdentifier(rawValue: 1)])
            }
            try await queue.accept(data, recipe: request, date: Date())
            if !plain && !original {
                #expect(queue.requiredBytes(width: 480, height: 360, recipe: recipe()) > base)
                #expect(library.attempts == 0)
                await queue.activate()
                try #require(background.expirations.count == 2)
                background.expirations[0]()
                #expect(background.ended.count == 1)
            }
        }
        try await waitFor { queue.pending.isEmpty && !queue.busy }
        #expect(queue.requiredBytes(width: 480, height: 360, recipe: recipe()) == base)
        #expect(library.batches.map(\.count) == [1, 2, 2, 3])
        #expect(background.ended.count == background.expirations.count)
        #expect(Set(background.ended).count == background.ended.count)
        #expect(library.batches.last?.last == data)
        #expect(queue.position(.gold200).frame == 5)
        let framed = try #require(library.batches.last?.first)
        let image = try #require(CIImage(data: framed))
        #expect(image.extent.size == CGSize(width: 498, height: 426))
        #expect(image.colorSpace?.name == CGColorSpace.displayP3)
        let plain = try #require(CIImage(data: library.batches[3][1]))
        #expect(plain.extent.size == CGSize(width: 480, height: 320))
        #expect(plain.colorSpace?.name == CGColorSpace.displayP3)
        // Sample both halves away from the soft gate. Separate HEIF/JPEG
        // encodes may quantize individual grain differently.
        for x in [100.0, 380.0] {
            let unframed = rgb(plain, x: x, y: 160)
            let framed = rgb(image, x: x + 13, y: 233)
            #expect(zip(unframed, framed).allSatisfy { abs($0 - $1) < 0.025 })
        }
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        #expect(Set(files) == ["rolls.json", "rolls-recovery.json", "Album"])
        await queue.loadAlbum()
        #expect(queue.album.count == 4 && Set(queue.album.map(\.id)).count == 4)
        #expect(queue.album.map(\.position.frame) == [4, 3, 2, 1])
    }

    @Test func denialAndFailedWritesPreservePendingShotForAutomaticRecovery() async throws {
        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = CameraAlbumProbe()
        let queue = CameraDelivery(root: folder, library: library)
        await queue.activate()
        library.allowed = false
        try #require(queue.beginCapture())
        let original = try jpeg()
        let shot = try await queue.accept(original, recipe: recipe(), date: Date())
        try await waitFor { queue.firstIssue?.issue == .permission }
        #expect(queue.canReview)
        #expect(try await queue.exportOriginal(shot) == original)
        #expect(!queue.canAccept && library.attempts == 0)
        library.allowed = true
        library.failure = .denied
        await queue.activate()
        // The user can withdraw add-only permission between checking access
        // and the actual import of the rendered files.
        try await waitFor { library.attempts == 1 && queue.firstIssue?.issue == .permission }
        #expect(!queue.canAccept)
        library.failure = .storage
        await queue.activate()
        try await waitFor { queue.firstIssue?.issue == .failed }
        await queue.loadAlbum()
        #expect(queue.album.isEmpty)
        #expect(queue.position(.gold200).frame == 2)
        #expect(library.batches.isEmpty)
        #expect(queue.failureCauses[shot.id] == .storage)
        #expect(!queue.canAccept)
        queue.suspend()
        library.failure = nil
        let restored = CameraDelivery(root: folder, library: library)
        await restored.activate()
        try await waitFor { restored.pending.isEmpty && !restored.busy }
        #expect(library.batches.count == 1)
        #expect(restored.position(.gold200).frame == 2)
        await restored.loadAlbum()
        #expect(restored.album == [CameraAlbumPhoto(shot)])
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent(shot.id.uuidString).path))
    }

    @Test func fullQueueCanReleaseFailedShotsWithoutLosingOtherOriginalsOrReusingNumbers() async throws {
        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let archive = CameraPhotoArchive(root: folder)
        _ = try await archive.open()
        let data = try jpeg()
        var request = recipe(.portra400)
        request.savePlain = true
        var jobs = [CameraShot]()
        for _ in 1...12 {
            jobs.append(try await archive.enqueue(data, recipe: request, date: Date()))
        }
        try FileManager.default.removeItem(at: archive.original(jobs[0]))
        let library = CameraAlbumProbe()
        library.failure = .processing
        let queue = CameraDelivery(root: folder, library: library, retryDelays: [])
        await queue.activate()
        try await waitFor { queue.unresolved.count == 12 && !queue.busy }
        #expect(queue.full && !queue.canAccept)
        #expect(queue.failureCauses[jobs[0].id] == .original)
        #expect(queue.failureCauses[jobs[1].id] == .photos)
        await #expect(throws: (any Error).self) { try await queue.exportOriginal(jobs[0]) }
        await queue.resolve(jobs[0].id, action: .originalOnly)
        #expect(queue.full && queue.pending.first == jobs[0])
        await queue.resolve(jobs[0].id, action: .discard)
        #expect(queue.canAccept && !queue.full && queue.pending == Array(jobs.dropFirst()))

        // Reuse neither the two cached prints nor their URL list when the
        // user elects to save just the original after an album failure.
        let exported = try await queue.exportOriginal(jobs[1])
        #expect(queue.pending.count == 11 && exported == data)
        library.failure = nil
        let recovery = folder.appendingPathComponent("rolls-recovery.json")
        try FileManager.default.removeItem(at: recovery)
        try FileManager.default.createDirectory(at: recovery, withIntermediateDirectories: false)
        let attempts = library.attempts
        await queue.resolve(jobs[1].id, action: .originalOnly)
        #expect(queue.failureCauses[jobs[1].id] == .journal && queue.pending.first == jobs[1])
        #expect(library.attempts == attempts && library.batches.isEmpty)
        try FileManager.default.removeItem(at: recovery)
        await queue.resolve(jobs[1].id, action: .originalOnly)
        try await waitFor { queue.pending.count == 10 && !queue.busy }
        #expect(library.batches == [[data]] && exported == data)
        await queue.loadAlbum()
        #expect(queue.album.map(\.id) == [jobs[1].id])
        let originalOnly = try #require(queue.album.first)
        let savedPreview = try #require(await queue.albumImage(originalOnly, longEdge: 2048))
        #expect(savedPreview.width == 480 && savedPreview.height == 360)
        #expect(!FileManager.default.fileExists(atPath: archive.original(jobs[1]).path))
        #expect(queue.position(.portra400).frame == 13)

        // A second failure must not lose the user's choice on relaunch.
        library.failure = .processing
        await queue.resolve(jobs[2].id, action: .originalOnly)
        try await waitFor { queue.failureCauses[jobs[2].id] == .photos && !queue.busy }
        let selected = try #require(queue.pending.first)
        #expect(selected.originalOnly == true && selected.estimatedAlbumBytes == Int64(data.count))
        #expect(selected.versions == AppText.key("camera.version.original"))
        let thumbnail = try #require(await queue.preview(selected))
        #expect(thumbnail.width == 480 && thumbnail.height == 360)
        queue.suspend()
        let restored = CameraDelivery(root: folder, library: library, retryDelays: [])
        library.failure = nil
        await restored.activate()
        try await waitFor { restored.pending.isEmpty && !restored.busy }
        try #require(library.batches.count == 11)
        #expect(library.batches[1] == [data] && library.batches.dropFirst(2).allSatisfy { $0.count == 2 })
        #expect(restored.position(.portra400).frame == 13 && restored.canAccept)
    }

    @Test func missingAndCorruptJournalsNeverPurgeAnUnacknowledgedOriginal() async throws {
        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let files = FileManager.default
        defer { try? files.removeItem(at: folder) }
        let archive = CameraPhotoArchive(root: folder)
        _ = try await archive.open()
        let data = try jpeg()
        let shot = try await archive.enqueue(data, recipe: recipe(), date: Date())
        try await archive.submitting(shot.id, true)
        let main = folder.appendingPathComponent("rolls.json")
        // The previous journal version did not store per-shot estimates.
        var legacy = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: main)) as? [String: Any])
        var jobs = try #require(legacy["pending"] as? [[String: Any]])
        jobs[0].removeValue(forKey: "estimatedAlbumBytes")
        var legacyRecipe = try #require(jobs[0]["recipe"] as? [String: Any])
        #expect(shot.recipe.process == .densityGrain)
        legacyRecipe["process"] = 2
        legacyRecipe.removeValue(forKey: "edgePosition")
        legacyRecipe.removeValue(forKey: "edgeWidth")
        legacyRecipe.removeValue(forKey: "tint")
        legacyRecipe["pro"] = ["filter": "80A", "autoCorrectScan": true]
        let oldPro = try JSONDecoder().decode(PhotoRecipe.self, from: JSONSerialization.data(withJSONObject: legacyRecipe))
        #expect(oldPro.process == .layered)
        #expect(oldPro.tint == 0)
        // Its edges stay as wide as they were when the photo was taken.
        #expect(oldPro.edgePosition == .automatic && oldPro.edgeWidth == .full)
        #expect(oldPro.pro == .init(filter: .blue80A, autoCorrectScan: true, nd: .clear))
        legacyRecipe.removeValue(forKey: "pro")
        legacyRecipe.removeValue(forKey: "process")
        legacyRecipe.removeValue(forKey: "signal")
        legacyRecipe["appleLog"] = true
        let oldLog = try JSONDecoder().decode(PhotoRecipe.self, from: JSONSerialization.data(withJSONObject: legacyRecipe))
        #expect(oldLog.signal == .appleLog && oldLog.process == .original && oldLog.pro == nil)
        legacyRecipe["appleLog"] = false
        jobs[0]["recipe"] = legacyRecipe
        legacy["pending"] = jobs
        try JSONSerialization.data(withJSONObject: legacy).write(to: main)
        let old = try await CameraPhotoArchive(root: folder).open()
        #expect(old.pending.first?.recipe.signal == .photo)
        #expect(old.pending.first?.recipe.process == .original)
        #expect(old.pending.first?.id == shot.id && old.pending.first?.estimatedAlbumBytes == nil)
        try files.removeItem(at: main)
        let recovered = try await CameraPhotoArchive(root: folder).open()
        #expect(recovered.submitted == [shot.id] && recovered.pending == [shot])
        try Data("incomplete".utf8).write(to: main)
        let repaired = try await CameraPhotoArchive(root: folder).open()
        #expect(repaired.exposures["gold200"] == 1 && repaired.submitted == [shot.id])
        try files.removeItem(at: main)
        try files.removeItem(at: folder.appendingPathComponent("rolls-recovery.json"))
        let store = CameraWidgetStore(directory: folder)
        try store.write(.gallery)
        let publisher = CameraWidgetPublisher(preferences: CameraPreferences(), store: store) { _ in
            Issue.record("An unavailable ledger must not refresh the widget")
        }
        let queue = CameraDelivery(root: folder, library: CameraAlbumProbe(), widgets: publisher)
        await queue.activate()
        await publisher.lastWrite?.value
        #expect(queue.archiveUnavailable && !queue.canAccept)
        #expect(store.read() == .gallery)
        #expect(try Data(contentsOf: archive.original(shot)) == data)
    }

    @Test func interruptedLocalCleanupDoesNotResubmitAnImportedPhoto() async throws {
        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let files = FileManager.default
        defer { try? files.removeItem(at: folder) }
        let archive = CameraPhotoArchive(root: folder)
        _ = try await archive.open()
        let shot = try await archive.enqueue(try jpeg(), recipe: recipe(), date: Date())
        try await archive.submitting(shot.id, true)
        // Block only the ledger rewrite, after the receipt rename has succeeded.
        let recovery = folder.appendingPathComponent("rolls-recovery.json")
        try files.removeItem(at: recovery)
        try files.createDirectory(at: recovery, withIntermediateDirectories: false)
        await #expect(throws: (any Error).self) { try await archive.finish(shot) }
        try files.removeItem(at: recovery)
        let library = CameraAlbumProbe()
        let resumed = CameraDelivery(root: folder, library: library)
        await resumed.activate()
        #expect(resumed.ready && resumed.pending.isEmpty && resumed.firstIssue == nil)
        #expect(resumed.position(.gold200).frame == 2 && library.batches.isEmpty)
    }

    @Test(arguments: [false, true])
    func failedInitialWriteHoldsOneOriginalAndReservesNoNumberUntilDurable(manualRetry: Bool) async throws {
        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let files = FileManager.default
        defer { try? files.removeItem(at: folder) }
        let library = CameraAlbumProbe()
        let suite = "camera.widget.staging." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let store = CameraWidgetStore(directory: folder)
        try store.write(.gallery)
        let preferences = CameraPreferences(defaults: defaults)
        let publisher = CameraWidgetPublisher(preferences: preferences, store: store) { _ in }
        let queue = CameraDelivery(root: folder, library: library, retryDelays: [.seconds(30)], widgets: publisher)
        preferences.stock = .cine800t
        await publisher.lastWrite?.value
        #expect(store.read() == .gallery)
        await queue.activate()
        await publisher.lastWrite?.value
        let initial = try #require(store.read())
        #expect(initial.stock == .cine800t && initial.position.frame == 1)
        let blocker = folder.appendingPathComponent("rolls-recovery.json")
        try files.createDirectory(at: blocker, withIntermediateDirectories: false)
        let data = try jpeg()
        var request = recipe(.cine800t)
        request.saveOriginal = true
        try #require(queue.beginCapture())
        await #expect(throws: CameraPhotoError.storage) {
            try await queue.accept(data, recipe: request, date: Date())
        }
        #expect(queue.waitingForStorage && !queue.archiveUnavailable && !queue.beginCapture())
        #expect(queue.position(.cine800t).frame == 1 && queue.pending.isEmpty)
        await publisher.lastWrite?.value
        #expect(store.read() == initial)
        try files.removeItem(at: blocker)
        if manualRetry {
            await queue.retryStaging()
            await queue.retryStaging()
        } else {
            await queue.activate()
        }
        try await waitFor { !queue.busy && queue.pending.isEmpty }
        #expect(queue.canAccept && !queue.waitingForStorage && queue.position(.cine800t).frame == 2)
        await publisher.lastWrite?.value
        #expect(store.read()?.position.frame == 2)
        #expect(library.batches.count == 1 && library.batches.first?.last == data)
    }

    @Test(arguments: [false, true])
    func localRetryAfterAnAlbumSuccessNeverWritesAnotherBatch(afterCommit: Bool) async throws {
        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let files = FileManager.default
        var lockedDirectory: URL?
        defer {
            if let lockedDirectory { try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: lockedDirectory.path) }
            try? files.removeItem(at: folder)
        }
        let recovery = folder.appendingPathComponent("rolls-recovery.json")
        let library = CameraAlbumProbe()
        library.beforeAcknowledgement = {
            if afterCommit {
                // A non-writable child blocks only the final recursive unlink.
                // Moving the job, publishing its review and committing still succeed.
                let entries = try files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
                let job = try #require(entries.first { UUID(uuidString: $0.lastPathComponent) != nil })
                let child = job.appending(path: "locked")
                try files.createDirectory(at: child, withIntermediateDirectories: false)
                try Data([1]).write(to: child.appending(path: "file"))
                try files.setAttributes([.posixPermissions: 0o500], ofItemAtPath: child.path)
                lockedDirectory = folder.appending(path: "delivered-" + job.lastPathComponent).appending(path: "locked")
            } else {
                try files.removeItem(at: recovery)
                try files.createDirectory(at: recovery, withIntermediateDirectories: false)
            }
        }
        // Foreground recovery is deterministic even on a cold GPU. The
        // separate foreground retry test exercises the timed scheduler.
        let queue = CameraDelivery(root: folder, library: library, retryDelays: [])
        await queue.activate()
        await queue.loadAlbum()
        try #require(queue.beginCapture())
        let shot = try await queue.accept(try jpeg(), recipe: recipe(), date: Date())
        try await waitFor { queue.failureCauses[shot.id] == .journal }
        if afterCommit {
            let manifest = try Data(contentsOf: folder.appending(path: "rolls.json"))
            let committed = try JSONDecoder().decode(CameraPhotoArchive.Journal.self, from: manifest)
            #expect(committed.pending.isEmpty && committed.submitted.isEmpty)
            let child = try #require(lockedDirectory)
            try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: child.path)
        } else {
            let original = await queue.preview(shot)
            #expect(original != nil)
            try files.removeItem(at: recovery)
        }
        await queue.activate()
        try await waitFor { queue.pending.isEmpty && !queue.busy }
        #expect(queue.firstIssue == nil && library.attempts == 1 && library.batches.count == 1)
        #expect(queue.album == [CameraAlbumPhoto(shot)])
        #expect(queue.position(.gold200).frame == 2)
    }

    @Test func blockedReviewFolderRecoversAfterRestartWithoutResubmittingToPhotos() async throws {
        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let files = FileManager.default
        defer { try? files.removeItem(at: folder) }
        let library = CameraAlbumProbe()
        let queue = CameraDelivery(root: folder, library: library, retryDelays: [])
        await queue.activate()
        let obstacle = folder.appending(path: "Album")
        try Data([1]).write(to: obstacle)
        try #require(queue.beginCapture())
        let shot = try await queue.accept(try jpeg(), recipe: recipe(), date: Date())
        try await waitFor { !queue.busy && queue.firstIssue?.issue == .cleanup }
        queue.suspend()

        let restored = CameraDelivery(root: folder, library: library, retryDelays: [])
        await restored.activate()
        #expect(restored.canAccept && restored.issue(for: shot) == .cleanup)
        #expect(restored.position(.gold200).frame == 2 && library.attempts == 1)
        try files.removeItem(at: obstacle)
        await restored.resolve(shot.id)
        await restored.loadAlbum()
        #expect(restored.pending.isEmpty && restored.album == [CameraAlbumPhoto(shot)])
        #expect(library.attempts == 1)
    }

    @Test(arguments: [false, true])
    func discardingAfterAFailedSubmissionRollbackNeverPublishesTheReview(relaunch: Bool) async throws {
        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let files = FileManager.default
        defer { try? files.removeItem(at: folder) }
        let recovery = folder.appending(path: "rolls-recovery.json")
        let library = CameraAlbumProbe()
        library.beforeAcknowledgement = {
            // The submission marker made it to disk but the failure response
            // arrives just as the recovery journal becomes unwritable.
            try files.removeItem(at: recovery)
            try files.createDirectory(at: recovery, withIntermediateDirectories: false)
            throw CameraPhotoError.storage
        }
        let queue = CameraDelivery(root: folder, library: library, retryDelays: [])
        await queue.activate()
        try #require(queue.beginCapture())
        let shot = try await queue.accept(try jpeg(), recipe: recipe(), date: Date())
        try await waitFor { !queue.busy && queue.failureCauses[shot.id] == .journal }
        // The journal is still unwritable. Reclaim the payload first, leaving
        // a durable discard decision that supersedes the old submission marker.
        await queue.resolve(shot.id, action: .discard)
        let receipt = folder.appending(path: "discarded-" + shot.id.uuidString)
        #expect(try files.contentsOfDirectory(atPath: receipt.path).isEmpty)
        #expect(queue.issue(for: shot) == .cleanup)
        #expect(!files.fileExists(atPath: CameraAlbumPhoto(shot).url(in: folder).path))
        try files.removeItem(at: recovery)
        let resumed = relaunch ? CameraDelivery(root: folder, library: library) : queue
        await resumed.activate()
        await resumed.loadAlbum()
        #expect(resumed.albumReady && resumed.album.isEmpty && resumed.pending.isEmpty)
        #expect(!files.fileExists(atPath: receipt.path))
        #expect(resumed.position(.gold200).frame == 2 && library.attempts == 1)
    }

    @Test(arguments: [false, true])
    func knownFailureRetriesInForegroundWhileUnknownSubmissionStaysProtected(permissionFirst: Bool) async throws {
        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let archive = CameraPhotoArchive(root: folder)
        _ = try await archive.open()
        let data = try jpeg()
        let first = try await archive.enqueue(data, recipe: recipe(), date: Date())
        let second = try await archive.enqueue(data, recipe: recipe(), date: Date())
        let unknown = permissionFirst ? second : first
        try await archive.submitting(unknown.id, true)
        let retry = try await archive.enqueue(data, recipe: recipe(.portra400), date: Date())
        try await archive.submitting(retry.id, true)
        let library = CameraAlbumProbe()
        library.allowed = false
        let queue = CameraDelivery(root: folder, library: library, retryDelays: [.milliseconds(10)])
        await queue.activate()
        try await waitFor { queue.unresolved.count == 3 }
        #expect(queue.firstIssue?.issue == (permissionFirst ? .permission : .uncertain))
        #expect(queue.canReview && !queue.canAccept)
        // Resubmission is confirmed but Photos is still blocked by another
        // row. The original must remain available for export or discard.
        await queue.resolve(retry.id, action: .resubmit)
        #expect(queue.issue(for: retry) == .permission)
        #expect(try await queue.exportOriginal(retry) == data)
        #expect(!queue.busy && library.attempts == 0)
        await queue.resolve(retry.id, action: .discard)
        #expect(queue.pending == [first, second])
        if permissionFirst {
            // Confirming a previous save only needs the local journal. It
            // must stay possible while the first row still lacks permission.
            await queue.resolve(unknown.id, action: .alreadySaved)
            #expect(queue.pending.map(\.id) == [first.id] && queue.firstIssue?.issue == .permission)
            #expect(queue.canReview && !queue.canAccept && library.attempts == 0)
        }
        library.allowed = true
        library.failOnce = true
        await queue.activate()
        try await waitFor { !queue.busy && queue.pending.count == (permissionFirst ? 0 : 1) }
        #expect(library.attempts == 2 && library.batches.count == 1)
        #expect(queue.position(.gold200).frame == 3)
        if !permissionFirst {
            #expect(queue.pending.first?.id == unknown.id && queue.firstIssue?.issue == .uncertain)
            await queue.resolve(unknown.id, action: .alreadySaved)
        }
        #expect(queue.pending.isEmpty && library.attempts == 2)
    }

    #if DEBUG && targetEnvironment(simulator)
    @Test(arguments: [CameraSignal.proRAW, .bayerRAW, .photo])
    func darkStillMatchesCineStillFinderAfterRelaunch(signal: CameraSignal) async throws {
        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let archive = CameraPhotoArchive(root: folder)
        _ = try await archive.open()
        let size = CGRect(x: 0, y: 0, width: 768, height: 576)
        // The left and right walls surround a lamp that clips in the SDR
        // finder. A full-sensor average would over-weight the white margins
        // deliberately placed outside the square zoom crop.
        func patch(_ value: CGFloat, _ rect: CGRect) -> CIImage {
            let colour = CIColor(red: value, green: value, blue: value, alpha: 1, colorSpace: CameraColor.working)!
            return CIImage(color: colour).cropped(to: rect)
        }
        let walls = patch(0.11, CGRect(x: 240, y: 144, width: 144, height: 288))
            .composited(over: patch(0.34, CGRect(x: 240, y: 144, width: 288, height: 288)))
        let lamp = CGRect(x: 366, y: 350, width: 36, height: 36)
        let preview = patch(1, lamp).composited(over: walls).composited(over: patch(1, size))
        let underexposed = walls.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: -3.5])
        let sensor = patch(1, lamp).composited(over: underexposed).composited(over: patch(1, size))
        let raw: Data
        if signal.isRAW {
            raw = CameraFixture.dng(sensor, bayer: signal == .bayerRAW, portrait: false)
        } else {
            raw = try #require(context.jpegRepresentation(of: sensor, colorSpace: CameraColor.display))
        }
        var request = recipe(.cine50d)
        request.pro = .init(filter: .clear, autoCorrectScan: false)
        request.whiteBalanceKelvin = 3850
        request.aspect = .square
        request.cropZoom = 2
        request.savePlain = true
        request.saveOriginal = true
        let renderer = FilmPhotoRenderer()
        let finder = try renderer.finderImage(preview, recipe: request, quality: .normal)
        request.signal = signal
        request.finderLight = await FilmPhotoRenderer.finderReference(preview, recipe: request)
        try #require(request.finderLight != nil)
        let shot = try await archive.enqueue(raw, recipe: request, date: Date())
        let journal = try await CameraPhotoArchive(root: folder).open()
        let replay = try #require(journal.pending.first)
        #expect(replay.recipe == request)
        let url = archive.original(shot)
        let source = try #require(CameraColor.source(url, signal: signal))
        let uncorrected = try renderer.image(source, recipe: request, quality: .finalPhoto)
        let files = try renderer.render(shot: replay, source: url)
        try #require(files.count == 3 && files.last == url)
        #expect(try Data(contentsOf: url) == raw)
        let plain = try #require(CIImage(contentsOf: files[1]))
        let framed = try #require(CIImage(contentsOf: files[0]))
        let reviewed = CIImage(cgImage: try renderer.preview(shot: replay, source: url, longEdge: 400))
        #expect(plain.extent == finder.extent && plain.extent.width == 288)
        func read(_ image: CIImage, x: CGFloat) -> [Float] {
            let region = CGRect(x: image.extent.midX + x - 24, y: image.extent.midY - 24, width: 48, height: 48)
            let mean = image.applyingFilter("CIAreaAverage", parameters: [kCIInputExtentKey: CIVector(cgRect: region)])
            return rgb(mean, x: 0, y: 0)
        }
        for x in [CGFloat(-72), 72] {
            let expected = read(finder, x: x)
            let dark = read(uncorrected, x: x)
            #expect(expected[1] - dark[1] > 0.035)
            for output in [plain, framed, reviewed] {
                let saved = read(output, x: x)
                #expect(zip(saved, expected).allSatisfy { abs($0 - $1) < 0.035 },
                        "\(signal) wall at \(x): finder \(expected), native \(dark), saved \(saved)")
            }
        }
    }

    @Test func filmMeteringExposesTheOriginalForTheSelectedPatch() async throws {
        // Two neutral subjects three stops apart. The fixture can only
        // change exposure via the camera controls, never through the UI.
        func half(_ level: CGFloat, x: CGFloat) -> CIImage {
            let color = CIColor(red: level, green: level, blue: level, alpha: 1, colorSpace: CameraColor.working)!
            return CIImage(color: color).cropped(to: CGRect(x: x, y: 0, width: 96, height: 288))
        }
        let scene = half(0.045, x: 0).composited(over: half(0.36, x: 96))
        let camera = CameraFixture(scene: scene)
        camera.start(lensID: "wide", signals: [.photo]) { _ in }
        defer { camera.stop() }
        let renderer = FilmPhotoRenderer()
        func shoot(_ stock: FilmStock, dark: Bool, bias: Float = 0) async throws -> (seconds: Double, raw: Float, y: Float) {
            // A portrait image is delivered as an unrotated landscape buffer.
            let area = CGRect(x: 0.45, y: dark ? 0.7 : 0.2, width: 0.1, height: 0.1)
            let reference = try CameraFilmReference(stock: stock, renderer: renderer)
            camera.adjust(CameraControls(film: reference, bias: bias, metering: .region(area)), at: nil)
            let result: Result<CameraCapture, CameraPhotoError> = await withCheckedContinuation { continuation in
                camera.capture(rotation: 90) { continuation.resume(returning: $0) }
            }
            let capture = try result.get()
            let original = try #require(CIImage(data: capture.data))
            var request = recipe(stock)
            request.portrait = true
            let image = try renderer.image(original, recipe: request, quality: .finalPhoto)
            let x = image.extent.width * (dark ? 0.25 : 0.75)
            let y = image.extent.midY
            let mean = image.applyingFilter("CIAreaAverage", parameters: [
                kCIInputExtentKey: CIVector(cgRect: CGRect(x: x - 32, y: y - 32, width: 64, height: 64))
            ])
            let rgbMean = rgb(mean, x: 0, y: 0)
            let light = 0.2627 * rgbMean[0] + 0.6780 * rgbMean[1] + 0.0593 * rgbMean[2]
            return (capture.meter.seconds, rgb(original, x: x, y: y)[1], light)
        }
        let dark = try await shoot(.gold200, dark: true)
        let bright = try await shoot(.gold200, dark: false)
        let silver = try await shoot(.triX400, dark: false)
        let raised = try await shoot(.triX400, dark: false, bias: 1)
        #expect(dark.seconds > bright.seconds * 7)
        #expect(silver.seconds < bright.seconds * 0.93 && silver.raw < bright.raw * 0.93)
        for print in [dark, bright, silver] {
            #expect(abs(print.y - 0.18) < 0.025, "Neutral subject developed to \(print)")
        }
        #expect(abs(raised.raw / silver.raw - 2) < 0.15 && raised.y > silver.y)
    }

    /// The uncompressed fixture alone is about 279 MiB. Keep the full-size
    /// decode, two encodes and pixel checks out of routine simulator runs.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["FFFILM_LARGE_DNG_TEST"] == "1"))
    func fullResolutionLinearDNG() async throws {
        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let archive = CameraPhotoArchive(root: folder)
        _ = try await archive.open()
        var request = recipe()
        request.aspect = .standard
        request.signal = .proRAW
        request.savePlain = true
        request.finderLight = try CameraExposureReference(image: input(), recipe: request, context: context)
        let shot = try await archive.enqueue(
            CameraFixture.dng(input(width: 8064, height: 6048)
                .applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: -2]), bayer: false, portrait: false),
            recipe: request, date: Date())
        let processor = CameraPhotoProcessor()
        let files = try await processor.render(shot, source: archive.original(shot))
        try #require(files.count == 2)
        let framed = try #require(CIImage(contentsOf: files[0]))
        let plain = try #require(CIImage(contentsOf: files[1]))
        #expect(plain.extent.size == CGSize(width: 8064, height: 6048))
        #expect(framed.extent.width > 8064 && framed.extent.height > 6048)
        for image in [plain, framed] {
            let left = rgb(image, x: image.extent.midX - 2000, y: image.extent.midY)
            let right = rgb(image, x: image.extent.midX + 2000, y: image.extent.midY)
            #expect(left[0] > left[2] && right[2] > right[0])
        }
        try await processor.stageReview(shot, photo: files[0])
        try await archive.submitting(shot.id, true)
        let published = try #require(try await archive.finish(shot))
        let reader = CameraAlbumReader(root: folder)
        let review = try #require(await reader.image(published, longEdge: 2048))
        #expect(max(review.width, review.height) == 2048)
        let small = try #require(await reader.image(published, longEdge: 400))
        #expect(max(small.width, small.height) == 400)
        #expect(review.colorSpace?.name == CGColorSpace.displayP3)
    }

    @Test(arguments: [CameraSignal.bayerRAW, .proRAW])
    func rawExposureKeepsFullDNGAndReplaysTheZoomedPrint(signal: CameraSignal) async throws {
        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let archive = CameraPhotoArchive(root: folder)
        _ = try await archive.open()
        var request = recipe(.portra400)
        request.signal = signal
        request.portrait = true
        request.aspect = .standard
        request.cropZoom = 2
        request.saveOriginal = true
        request.savePlain = true
        await #expect(throws: CameraPhotoError.capture) {
            try await archive.enqueue(try jpeg(), recipe: request, date: Date())
        }
        let camera = CameraFixture()
        camera.start(lensID: "wide", signals: [signal]) { _ in }
        defer { camera.stop() }
        let captured: Result<CameraCapture, CameraPhotoError> = await withCheckedContinuation { continuation in
            camera.capture(rotation: 90) { continuation.resume(returning: $0) }
        }
        let bytes = try captured.get().data
        let shot = try await archive.enqueue(bytes, recipe: request, date: Date())
        #expect(shot.position.frame == 1)
        let restored = try await CameraPhotoArchive(root: folder).open()
        let pending = try #require(restored.pending.first)
        #expect(pending.recipe == request)
        let url = archive.original(pending)
        #expect(url.pathExtension == "dng")
        let document = CameraOriginalDocument(shot: pending, bytes: try await archive.originalData(pending))
        #expect(document.name.hasSuffix(".dng") && document.contentType.preferredFilenameExtension == "dng")
        #expect(document.bytes == bytes)
        let source = try #require(CameraColor.source(url, signal: signal))
        let full = signal == .proRAW ? CGSize(width: 1440, height: 1920) : CGSize(width: 720, height: 960)
        #expect(source.extent.size == full)
        let light = rgb(source, x: full.width * 0.33, y: full.height * 0.63)
        let dark = rgb(source, x: full.width * 0.33, y: full.height * 0.08)
        #expect(light[0] > dark[0] + 0.3)
        let processor = CameraPhotoProcessor()
        let preview = try await processor.preview(pending, source: url)
        let files = try await processor.render(pending, source: url)
        try #require(files.count == 3 && files.last == url)
        #expect(try Data(contentsOf: url) == bytes)
        // Side rails can make a portrait 4:3 print wider than it is tall.
        let framed = try #require(CIImage(contentsOf: files[0]))
        let previewRatio = CGFloat(preview.width) / CGFloat(preview.height)
        #expect(abs(previewRatio - framed.extent.width / framed.extent.height) < 0.005)
        let plain = try #require(CIImage(contentsOf: files[1]))
        #expect(plain.extent.size == CGSize(width: full.width / 2, height: full.height / 2))
    }

    @Test func automaticPrioritySurvivesRejectedFormatsAndLensChanges() async throws {
        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "camera.modes." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        let queue = CameraDelivery(root: folder, library: CameraAlbumProbe())
        await queue.activate()
        let preferences = CameraPreferences(defaults: defaults)
        let fallbackCases: [(Set<CameraSignal>, CameraSignal)] = [
            ([.proRAW], .bayerRAW),
            ([.proRAW, .bayerRAW], .photo)
        ]
        for (rejected, expected) in fallbackCases {
            let model = FilmCameraModel(preferences: preferences, delivery: queue,
                                        hardware: CameraFixture(rejectedSignals: rejected))
            model.start()
            try await waitFor { model.canShoot }
            #expect(model.setup?.signal == expected)
            #expect(model.comparisonSample()?.recipe.signal == .photo)
            model.stop()
        }
        // A failure before .configured on the ultra-wide must not reconnect
        // the old wide lens. Its remaining JPEG format is still usable.
        let early = FilmCameraModel(preferences: preferences, delivery: queue,
                                    hardware: CameraFixture(rejectOnceBeforeSetup: .bayerRAW))
        early.start()
        try await waitFor { early.canShoot }
        early.select(try #require(early.setup?.lenses.first { $0.id == "ultra" }), zoom: 1.5)
        try await waitFor { early.canShoot }
        #expect(early.setup?.lens.id == "ultra" && early.setup?.signal == .photo && early.controls.zoom == 1.5)
        early.stop()
        // The previous rejection was transient. Foreground activation starts
        // from the preferred format on this same lens and keeps its zoom.
        early.start()
        try await waitFor { early.canShoot }
        #expect(early.setup?.signal == .bayerRAW && early.controls.zoom == 1.5 && preferences.format == .proRAW)
        early.stop()
        let model = FilmCameraModel(preferences: preferences, delivery: queue, hardware: CameraFixture())
        model.finderCovered = true
        model.start()
        defer { model.stop() }
        try await waitFor { model.canShoot && model.hasSample }
        #expect(model.comparisonSample() != nil && model.feed.image == nil)
        let frozen = model.comparison
        let previews = StockPreviews()
        // At 1× this point is on the red patch. At 2× it sees blue
        // background above the chart. Compare the actual developed pixels.
        func patch() async throws -> [Float] {
            await previews.render(model.comparison, of: model)
            let image = try #require(previews.images[preferences.stock])
            return rgb(CIImage(cgImage: image), x: CGFloat(image.width) * 0.175, y: CGFloat(image.height) * 0.4)
        }
        let before = try await patch()
        model.setZoom(2)
        #expect(model.comparison != frozen && model.comparisonSample()?.recipe.cropZoom == 2)
        let after = try await patch()
        #expect(before[0] > before[2] && after[2] > after[0])
        model.setZoom(1)
        let rotation = try #require(model.sample?.rotation)
        #expect(frozen.rotation == rotation)
        // A half turn preserves the layout but invalidates the frozen comparison.
        let opposite = FilmCameraModel.Comparison(lens: frozen.lens, signal: frozen.signal, ready: frozen.ready,
            aspect: frozen.aspect, portrait: frozen.portrait, rotation: StillCamera.captureAngle(rotation + 180))
        #expect(frozen != opposite)
        model.finderCovered = false
        try await waitFor { model.feed.image != nil }
        try await waitFor { model.feed.frame?.histogram != nil }
        let gold = try #require(model.feed.frame?.histogram)
        let goldTime = try #require(model.sample?.meter.seconds)
        preferences.showHistogram = false
        try await waitFor { model.feed.frame?.histogram == nil }
        model.finderCovered = true
        model.selectStock(.cine800t)
        model.selectStock(.triX400)
        #expect(!model.canShoot)
        try await waitFor { model.canShoot && (model.sample?.meter.seconds ?? goldTime) < goldTime * 0.93 }
        #expect(model.controls.film?.stock == .triX400 && model.controls.bias == 0)
        model.finderCovered = false
        preferences.showHistogram = true
        try await waitFor { (model.feed.frame?.histogram?.filmOffset ?? 0) < -0.1 }
        let silver = try #require(model.feed.frame?.histogram)
        // With AE settled the new shutter already accounts for the stock.
        // The same scene stays at the same EV, without a second shift.
        #expect(silver.bins == gold.bins && abs(silver.grayEV - gold.grayEV) < 0.01)
        preferences.stock = .gold200
        try await waitFor { model.feed.frame?.histogram == gold }
        #expect(model.comparison == frozen)
        let ultra = try #require(model.setup?.lenses.first { $0.id == "ultra" })
        let wide = try #require(model.setup?.lenses.first { $0.id == "wide" })
        // The lens switch reads like the system camera and keeps the crop with its lens.
        let setup = try #require(model.setup)
        #expect(setup.stops.map(\.magnification) == [0.5, 1, 2])
        #expect(setup.stop(at: 1.9)?.zoom == 1 && setup.stop(at: 2)?.zoom == 2)
        #expect(setup.scale == 0.5...4 && setup.magnification(9) == 4 && setup.magnification(1.01) == 1)
        #expect(setup.lens(for: 0.9) == ultra && setup.lens(for: 3) == wide)
        // The automatic camera keeps the session and reads on the same stops.
        let macro = try #require(setup.automatic)
        model.toggleMacro()
        try await waitFor { model.canShoot && model.macroActive }
        let automatic = try #require(model.setup)
        #expect(automatic.lens == macro && automatic.stops == setup.stops && automatic.iso == nil)
        #expect(automatic.stop(at: 2.4)?.magnification == 2 && automatic.scale == 0.5...8)
        #expect(automatic.lens(for: 5) == macro && automatic.coveringLens(5) == wide)
        // Entering Pro keeps close focus on the physical ultra-wide. Its
        // native 0.5× needs a 2× crop for the same field as the virtual 1×.
        model.setManual(true)
        try await waitFor { model.canShoot && model.setup?.lens == ultra && model.applied != nil }
        #expect(model.macroActive && model.controls.zoom == 2)
        model.setMeter { $0.seconds = 1 / 500; $0.iso = 73; $0.filter = .amber85B; $0.nd = .nd2 }
        try await waitFor { model.applied?.seconds == 1 / 500 }
        let first = try #require(model.comparisonSample()?.image)
        model.setMeter { $0.seconds = 1 / 1000 }
        try await waitFor { model.applied?.seconds == 1 / 1000 }
        let second = try #require(model.comparisonSample()?.image)
        let level = rgb(first, x: 235, y: 608)[1]
        #expect(level > 0.05 && abs(rgb(second, x: 235, y: 608)[1] / level - 0.5) < 0.005)
        let manual = try #require(model.controls.manual)
        model.toggleMacro()
        try await waitFor { model.canShoot && !model.macroActive && model.applied?.iso == 73 }
        #expect(model.controls.manual == manual && model.setup?.lens == wide && model.controls.zoom == 1)
        model.select(macro)
        try await waitFor { model.canShoot && model.macroActive && model.applied?.iso == 73 }
        #expect(model.controls.manual == manual && model.setup?.lens == ultra)
        model.setManual(false)
        try await waitFor { model.canShoot && model.setup?.lens == macro }
        #expect(model.controls.manual == nil && model.macroActive)
        model.toggleMacro()
        try await waitFor { model.canShoot && model.setup?.lens == wide }
        // Ultra offers Bayer RAW only. Its preview must use the same software crop.
        model.select(ultra, zoom: 1.5)
        try await waitFor { model.canShoot && model.setup?.signal == .bayerRAW }
        #expect(model.controls.zoom == 1.5)
        #expect(model.comparisonSample()?.recipe.cropZoom == 1.5)
        model.select(ultra)
        #expect(model.controls.zoom == 1 && model.canShoot)
        model.selectFormat(.photo)
        try await waitFor { model.canShoot && model.setup?.signal == .photo }
        // The format is a preference: the next lens keeps it.
        model.select(wide)
        try await waitFor { model.canShoot && model.setup?.lens == wide && model.setup?.signal == .photo }
        model.selectFormat(.proRAW)
        try await waitFor { model.canShoot && model.setup?.signal == .proRAW }
        // A lens without RAW falls back without forgetting it.
        model.switchSide()
        try await waitFor { model.canShoot && model.setup?.lens.front == true && model.setup?.signal == .photo }
        #expect(!model.canToggleMacro && !model.macroActive)
        // A format this lens lacks waits for one that has it, without a restart here.
        model.selectFormat(.bayerRAW)
        #expect(model.preferences.format == .bayerRAW && model.canShoot && model.setup?.signal == .photo)
        model.switchSide()
        try await waitFor { model.canShoot && model.setup?.lens.front == false && model.setup?.signal == .bayerRAW }
        // Two taps in the same turn supersede the first pending connection.
        model.selectFormat(.proRAW)
        model.selectFormat(.photo)
        try await waitFor { model.canShoot }
        #expect(model.setup?.signal == .photo)
        model.takePhoto()
        queue.suspend()
        model.selectFormat(.proRAW)
        model.selectFormat(.bayerRAW)
        try await waitFor { model.canShoot }
        #expect(queue.pending.first?.recipe.signal == .photo && model.setup?.signal == .bayerRAW)
        // A second window may change the shared preference during live capture.
        preferences.format = .proRAW
        try await waitFor { model.canShoot && model.setup?.signal == .proRAW }
    }

    @Test func configurationFailureAndInterruptionRestoreTheActiveCameraOnly() async throws {
        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "camera.session." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        let queue = CameraDelivery(root: folder, library: CameraAlbumProbe())
        await queue.activate()
        let source = CameraFixture(failingLens: "ultra")
        let model = FilmCameraModel(preferences: CameraPreferences(defaults: defaults),
                                    delivery: queue, hardware: source)
        // An external document can win the cold launch before authorization.
        // It must not leave a phantom session that prevents a later visit.
        var checkedRoute = false
        model.start { checkedRoute = true; return false }
        try await waitFor { checkedRoute }
        #expect(model.setup == nil && !model.live && model.error == nil)
        model.start()
        defer { model.stop() }
        try await waitFor { model.canShoot }
        let unsupported = try #require(model.setup?.lenses.first { $0.id == "ultra" })
        #expect(model.setup?.signal == .proRAW)
        model.selectFormat(.bayerRAW)
        try await waitFor { model.canShoot && model.setup?.signal == .bayerRAW }
        model.setManual(true)
        model.setMeter { $0.iso = 640; $0.filter = .amber85B }
        model.setZoom(1.6)
        model.select(unsupported)
        try await waitFor { model.canShoot && model.setup?.lens.id == "wide" && model.applied?.iso == 640 }
        #expect(model.setup?.signal == .bayerRAW && model.controls.zoom == 1.6)
        source.simulateInterruption(true)
        try await waitFor { !model.live && model.error == "camera.interrupted" }
        #expect(!model.canShoot && !model.hasSample)
        source.simulateInterruption(false)
        try await waitFor { model.canShoot && model.applied?.iso == 640 }
        #expect(model.setup?.signal == .bayerRAW && model.controls.zoom == 1.6)
        #expect(model.comparisonSample()?.recipe.pro?.filter == .amber85B)
        source.simulateInterruption(true)
        try await waitFor { !model.live }
        var returned = false
        model.requestReturn { returned = true }
        source.simulateInterruption(false)
        #expect(returned && !model.canShoot && !model.live)
    }

    @Test func locksAndManualValuesReportTheCameraNotTheRequest() async throws {
        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "camera.lock." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        let queue = CameraDelivery(root: folder, library: CameraAlbumProbe())
        await queue.activate()
        let source = CameraFixture()
        let model = FilmCameraModel(preferences: CameraPreferences(defaults: defaults), delivery: queue,
                                    hardware: source)
        model.start()
        defer { model.stop() }
        try await waitFor { model.canShoot && model.feed.image != nil }
        let point = CGPoint(x: 0.2, y: 0.7)
        func expectMark(_ expected: CGPoint) throws {
            let mark = try #require(model.focusPoint)
            #expect(abs(mark.x - expected.x) < 1e-9 && abs(mark.y - expected.y) < 1e-9)
        }
        func region() throws -> CGRect {
            guard case .region(let rect) = model.controls.metering else {
                throw CameraPhotoError.unavailable
            }
            return rect
        }
        model.setBias(0.5)
        model.selectMetering(.average)
        let average = try region()
        #expect(average.minX == 0 && average.width == 1 && abs(average.height - 640.0 / 720) < 1e-9)
        model.focus(point, lock: false)
        try expectMark(point)
        #expect(model.controls.metering == .region(average))
        model.selectMetering(.spot)
        let spot = try region()
        // A portrait 3:2 finder has a 40 px margin to either side of the
        // 640 px gate. The unrotated buffer is 960 × 720.
        #expect(abs(spot.midX - 0.7) < 1e-9 && abs(spot.midY - 552.0 / 720) < 1e-9)
        let guide = try #require(model.meteringGuide)
        #expect(abs(guide.midX - point.x) < 1e-9)
        model.setZoom(1.5)
        let zoomed = try region()
        #expect(zoomed.width < spot.width && zoomed.height < spot.height)
        model.setZoom(1)
        model.selectMetering(.partial)
        let partial = try region()
        #expect(partial.width > spot.width && model.controls.bias == 0.5)
        model.focus(point, lock: true)
        #expect(model.lock == .settling)
        model.selectMetering(.smart)
        #expect(model.preferences.metering == .partial && model.meteringGuide == nil)
        try expectMark(point)
        #expect(!model.canShoot)
        try await waitFor { model.lock == .held([.focus, .exposure]) }
        try expectMark(point)
        // The locked shutter stays put while the display changes stock.
        // This is the inverse of the unlocked Auto test above.
        let heldExposure = try #require(model.sample?.meter)
        let heldGray = try #require(model.feed.frame?.histogram?.grayEV)
        model.selectStock(.triX400)
        try await waitFor { (model.feed.frame?.histogram?.grayEV ?? heldGray) < heldGray - 0.1 }
        #expect(model.sample?.meter == heldExposure && model.controls.bias == 0.5)
        model.selectStock(.gold200)
        try await waitFor { model.feed.frame?.histogram?.grayEV == heldGray }
        model.setZoom(1.5)
        // The 640×960 classic aperture now has a 427×640 pixel gate.
        try expectMark(CGPoint(x: 22.0 / 427, y: 0.8))
        model.setZoom(2)
        #expect(model.focusPoint == nil && model.lock == .held([.focus, .exposure]))
        #expect(try region() == partial)
        model.setZoom(1)
        try expectMark(point)
        // Simulate a second tap before the first Metal submission finishes.
        // Keep the old focus projection until the matching field is ready.
        model.selectAspect(.panorama)
        let superseded = try #require(model.feed.transition)
        model.selectAspect(.square)
        let current = try #require(model.feed.transition)
        model.feed.fieldPresented(superseded, reduceMotion: true)
        #expect(model.finderAspect == .classic && model.preferences.aspect == .square)
        try expectMark(point)
        try await waitFor { model.feed.frame?.transition == current }
        #expect(model.feed.image?.extent.size == CGSize(width: 960, height: 720))
        model.feed.fieldPresented(current, reduceMotion: true)
        try expectMark(CGPoint(x: 168.0 / 720, y: 552.0 / 720))
        try await waitFor { model.feed.frame?.transition == nil }
        let square = try #require(model.feed.image)
        #expect(square.extent.size == CGSize(width: 720, height: 720))
        #expect(model.finderRotation == 90)

        // Rotation under a sheet updates the sensor before replacing the
        // displayed image. A square must stay square across that boundary.
        model.finderCovered = true
        source.simulateRotation(landscape: true)
        try await waitFor { !model.portrait }
        #expect(model.feed.image === square && model.finderRotation == 0)
        model.finderCovered = false
        try await waitFor { model.feed.image !== square }
        let rotated = try #require(model.feed.image)
        #expect(rotated.extent.size == square.extent.size)
        // The fixture's bright disk stays fixed in the texture. Only the
        // surface turns, so even a late redraw preserves the subject.
        for frame in [square, rotated] {
            let disk = rgb(frame, x: 232, y: 235)
            let background = rgb(frame, x: 600, y: 235)
            #expect(disk[0] > background[0] + 0.2)
        }
        model.preferences.aspect = .classic
        try expectMark(CGPoint(x: 0.7, y: 0.8))
        let classic = CGSize(width: 960, height: 640)
        try await waitFor { model.feed.image?.extent.size == classic }
        let landscape = model.feed.image
        source.simulateRotation(landscape: false)
        try await waitFor { model.portrait && model.feed.image !== landscape }
        #expect(model.feed.image?.extent.size == classic)
        try expectMark(point)
        #expect(model.lock == .held([.focus, .exposure]))
        // A tap elsewhere focuses there and gives up the lock.
        model.focus(CGPoint(x: 0.5, y: 0.5), lock: false)
        #expect(model.lock == .off)

        model.setManual(true)
        let fixed = model.controls.manual
        model.selectMetering(.wide)
        #expect(model.preferences.metering == .wide && model.meteringGuide == nil)
        #expect(model.controls.metering == .smart(CGPoint(x: 0.5, y: 0.5)))
        #expect(model.controls.manual?.filter == .clear)
        model.selectMetering(.spot)
        model.focus(point, lock: false)
        try expectMark(point)
        let spotGuide = try #require(model.meteringGuide)
        #expect(abs(spotGuide.midX - point.x) < 1e-9)
        #expect(model.controls.manual == fixed)
        model.setMeter { $0.focus = 0.25 }
        try await waitFor { model.applied?.focus == 0.25 }
        let manualFocus = model.controls.manual
        // Move just the meter from the fixture's dark foreground to the
        // bright disk, keeping both exposure and lens position fixed.
        model.focus(point, lock: false)
        let dark = try await model.manualMeterReading()
        model.focus(CGPoint(x: 0.305, y: 0.367), lock: false)
        let bright = try await model.manualMeterReading()
        let difference = try #require(bright) - #require(dark)
        #expect(difference > 1)
        #expect(model.focusPoint == nil)
        model.selectMetering(.average)
        #expect(model.meteringGuide == nil && !model.canAimMeter)
        model.selectMetering(.smart)
        #expect(try await model.manualMeterReading() == model.sample?.systemExposureOffset)
        model.selectMetering(.partial)
        #expect(model.controls.manual == manualFocus)
        model.setMeter { $0.focus = nil }
        let unfiltered = model.comparison
        model.setMeter { $0.filter = .blue80A }
        #expect(unfiltered != model.comparison)
        var meter = CameraExposureMeter()
        func deviceBias(custom: Bool) -> Float {
            meter.configure(model.controls, previous: CameraControls(), kelvin: 5200,
                            customExposure: custom, supportsAE: true, range: -3...3)
        }
        #expect(deviceBias(custom: true) == 0)
        #expect(deviceBias(custom: false) == 2)
        #expect(model.comparisonSample()?.recipe.pro == .init(filter: .blue80A, autoCorrectScan: false))
        let beforeND = model.comparison
        model.setMeter { $0.nd = .nd8 }
        #expect(beforeND != model.comparison)
        #expect(deviceBias(custom: false) == 2)
        #expect(model.comparisonSample()?.recipe.pro?.nd == .nd8)
        model.setMeter { $0.seconds = 1 }
        #expect(!model.canLock)
        try await waitFor { model.applied?.seconds == 0.5 }
        #expect(model.controls.manual?.seconds == 1)
        let manualExposure = model.applied
        let manualImage = model.feed.image
        model.selectStock(.cine800t)
        try await waitFor { model.canShoot && model.feed.image !== manualImage }
        #expect(model.applied == manualExposure && model.controls.manual?.seconds == 1)
        model.selectStock(.gold200)
        let iso = CameraReadout.isoStops(37...658)
        #expect(iso.first == 37 && iso.last == 658 && iso.contains(100) && iso.contains(640))
        let speeds = CameraReadout.shutterStops(0.0002...1)
        #expect(speeds.first == 0.0002 && speeds.last == 1 && speeds.contains(1.0 / 125))
        #expect(CameraReadout.isoStops(80...80) == [80])
        #expect([1.0 / 125, 1.0 / 24, 0.08, 0.4, 1, 2.5].map(CameraReadout.shutter)
            == ["1/125", "1/24", "1/12.5", "0.4 s", "1 s", "2.5 s"])
        model.setManual(false)
        #expect(model.comparisonSample()?.recipe.pro == nil)
        #expect(model.meteringGuide != nil && model.controls.bias == 0.5)

        // Leaving ProRAW for a lens without it is announced. A fixed-focus lens locks exposure only.
        #expect(model.setup?.signal == .proRAW)
        model.switchSide()
        try await waitFor { model.live && model.setup?.lens.front == true && model.feed.image != nil }
        #expect(model.finderRotation == -90)
        let selfie = try #require(model.feed.image)
        // The mirror reverses the turn as well as the horizontal position.
        #expect(rgb(selfie, x: 608, y: 195)[0] > rgb(selfie, x: 180, y: 195)[0] + 0.2)
        #expect(model.notice != nil && model.unavailableReason(for: .proRAW) != nil)
        #expect(model.setup?.signal == .photo)
        #expect(model.preferences.metering == .partial)
        model.focus(point, lock: false)
        let mirrored = try region()
        #expect(abs(mirrored.midX - 0.7) < 1e-9 && abs(mirrored.midY - 168.0 / 720) < 1e-9)
        model.selectMetering(.wide)
        #expect(try region().width > mirrored.width && model.meteringGuide == nil)
        model.selectMetering(.smart)
        guard case .smart(let autoPoint) = model.controls.metering else {
            Issue.record("Returning to smart metering should restore the camera's point of interest")
            return
        }
        #expect(abs(autoPoint.y - mirrored.midY) < 1e-9)
        model.toggleLock()
        try await waitFor { model.lock == .held(.exposure) }
        model.focus(point, lock: true)
        try await waitFor { model.lock == .held(.exposure) }
        try expectMark(point)
        model.setZoom(1.5)
        try expectMark(CGPoint(x: 0.05, y: 0.8))
    }

    @Test func cameraLinksAndIntentsChooseOneSceneAndBypassTheHomeChoice() throws {
        let link = try #require(URL(string: "fffilm://camera"))
        let configuration = try #require(URL(string: "fffilm://configuration?camera=alexa35"))
        let untrusted = try #require(URL(string: "fffilm://camera?stock=triX400"))
        let intent = OpenFilmCameraIntent(target: .portra400)
        #expect(intent.contentIdentifier == link.absoluteString)
        for home: CameraHome? in [nil, .camera, .tools] {
            let fromLink = CameraLaunchRouter(home: home)
            #expect(!fromLink.handleCameraURL(untrusted) && fromLink.request == nil)
            #expect(fromLink.handleCameraURL(link))
            #expect(fromLink.startPage == .camera && !fromLink.showsFilmCamera && !fromLink.awaitingLaunchURL)
            #expect(fromLink.request?.target == .current)
            let fromIntent = CameraLaunchRouter(home: home)
            fromIntent.open(intent.target)
            #expect(fromIntent.startPage == .camera && !fromIntent.showsFilmCamera)
            #expect(fromIntent.request?.target == .portra400)
            // A later document or configuration must win before the camera authorizes.
            #expect(!fromIntent.handleCameraURL(configuration))
            #expect(!fromIntent.handleCameraURL(URL(filePath: "/test.tiff")))
            fromIntent.show(.tools)
            #expect(!fromIntent.confirmCameraHome() && fromIntent.request == nil)
        }

        let first = CameraLaunchRouter(home: .tools)
        let second = CameraLaunchRouter(home: .tools)
        let handoff = CameraIntentHandoff()
        handoff.deliver(.gold200)
        handoff.deliver(intent.target)
        handoff.phaseChanged(.active, in: first)
        handoff.phaseChanged(.active, in: second)
        #expect(first.request?.target == .portra400 && second.request == nil)
        second.finishLaunch()
        handoff.deliver(.triX400)
        #expect(first.request?.target == .triX400 && !second.showingCamera)
        handoff.phaseChanged(.background, in: first)
        let sheet = UUID()
        let editor = UUID()
        second.setPresentation(sheet, visible: true, canDismiss: true)
        second.setPresentation(editor, visible: true)
        handoff.deliver(.current)
        #expect(second.request?.target == .current && second.dismissRequest == nil && !second.showsFilmCamera)
        second.setPresentation(editor, visible: false)
        #expect(second.dismissRequest != nil && !second.showsFilmCamera)
        second.setPresentation(sheet, visible: false)
        #expect(second.showsFilmCamera && first.request?.target == .triX400)
        handoff.phaseChanged(.inactive, in: second)
        handoff.deliver(.cine800t)
        handoff.cancelPending()
        second.cancelRequest()
        handoff.phaseChanged(.active, in: second)
        #expect(second.request == nil)
    }

    @Test func externalFilmChoiceWaitsOnlyForTheShutterAndHonorsTheLatestRequest() async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        let suite = "camera.launch." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        let preferences = CameraPreferences(defaults: defaults)
        let delivery = CameraDelivery(root: folder, library: CameraAlbumProbe())
        await delivery.activate()
        let model = FilmCameraModel(preferences: preferences, delivery: delivery, hardware: CameraFixture())
        let router = CameraLaunchRouter(home: preferences.home)
        router.open(.provia100f)
        router.applyRequest(to: model)
        #expect(preferences.stock == .provia100f && preferences.home == nil)
        model.start()
        defer { model.stop() }
        try await waitFor { model.canShoot }
        // A different window has reserved the active roll. "Current" supersedes a fixed film.
        try #require(delivery.beginCapture())
        router.open(.cine800t)
        router.applyRequest(to: model)
        #expect(preferences.stock == .provia100f && router.request != nil)
        router.open(.current)
        router.applyRequest(to: model)
        delivery.releaseCapture()
        router.applyRequest(to: model)
        #expect(preferences.stock == .provia100f && router.request == nil)

        delivery.suspend()
        model.takePhoto()
        try #require(model.shooting)
        router.open(.gold200)
        router.applyRequest(to: model)
        router.open(.triX400)
        router.applyRequest(to: model)
        #expect(preferences.stock == .provia100f)
        try await waitFor { !model.shooting && !delivery.reserving }
        router.applyRequest(to: model)
        #expect(delivery.pending.first?.recipe.stock == .provia100f)
        #expect(preferences.stock == .triX400 && router.request == nil)
        #expect(CameraPreferences(defaults: defaults).stock == .triX400)
        try await waitFor { model.canShoot }
    }

    @Test func returningDuringAcquisitionKeepsOriginalRecipeAndHandsOffOnce() async throws {
        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "camera.return." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        let preferences = CameraPreferences(defaults: defaults)
        preferences.stock = .provia100f
        preferences.edgePosition = .topBottom
        preferences.aspect = .square
        preferences.original = true
        preferences.autoCorrectScan = true
        preferences.tint = 32
        let library = CameraAlbumProbe()
        let queue = CameraDelivery(root: folder, library: library)
        await queue.activate()
        let model = FilmCameraModel(preferences: preferences, delivery: queue, hardware: CameraFixture(captureIlluminant: 4100))
        model.start()
        defer { model.stop() }
        try await waitFor { model.canShoot && model.feed.image != nil }
        #expect(model.comparisonSample()?.recipe.pro == nil)
        #expect(model.comparisonSample()?.recipe.tint == 32 && model.comparison.tint == 32)
        model.setManual(true)
        model.setMeter { $0.filter = .amber85; $0.nd = .nd4 }
        model.setZoom(2)
        #expect(model.comparisonSample()?.recipe.whiteBalanceKelvin == 5200)
        model.takePhoto()
        var returns = 0
        model.requestReturn { returns += 1 }
        model.requestReturn { returns += 1 }
        #expect(model.returning && returns == 0)
        // Another window can change the global preferences during capture.
        preferences.stock = .c200
        preferences.edgePosition = .leftRight
        preferences.aspect = .panorama
        preferences.original = false
        preferences.autoCorrectScan = false
        preferences.tint = -45
        queue.suspend()
        try await waitFor { returns == 1 && queue.pending.count == 1 }
        let captured = try #require(queue.pending.first)
        #expect(captured.recipe.stock == .provia100f)
        #expect(captured.recipe.aspect == .square && captured.recipe.saveOriginal)
        #expect(captured.recipe.signal == .proRAW && captured.recipe.cropZoom == 2)
        #expect(captured.recipe.whiteBalanceKelvin == 4100)
        #expect(captured.recipe.tint == 32)
        #expect(captured.recipe.finderLight != nil)
        #expect(captured.recipe.pro == .init(filter: .amber85, autoCorrectScan: true, nd: .nd4))
        #expect(captured.recipe.edgePosition == .topBottom)
        let replay = try await CameraPhotoArchive(root: folder).open()
        #expect(replay.pending.first?.recipe == captured.recipe)
        #expect(!model.live && !model.shooting)
        #expect(library.batches.isEmpty)
        await queue.activate()
        try await waitFor { queue.pending.isEmpty && !queue.busy }
        #expect(library.batches.map(\.count) == [2])
        #expect(queue.position(.provia100f).frame == 2)
        #expect(queue.position(.c200).frame == 1)
    }
    #endif
}

@MainActor
private final class CameraBackgroundProbe: CameraBackgroundTasks {
    var expirations: [@MainActor @Sendable () -> Void] = []
    var ended: [UIBackgroundTaskIdentifier] = []

    func beginBackgroundTask(withName: String?, expirationHandler: (@MainActor @Sendable () -> Void)?) -> UIBackgroundTaskIdentifier {
        guard let expirationHandler else { return .invalid }
        expirations.append(expirationHandler)
        return UIBackgroundTaskIdentifier(rawValue: expirations.count)
    }

    func endBackgroundTask(_ identifier: UIBackgroundTaskIdentifier) { ended.append(identifier) }
}

@MainActor
private final class CameraAlbumProbe: CameraPhotoSaving {
    var allowed = true
    var failure: CameraPhotoError?
    var beforeAcknowledgement: (() throws -> Void)?
    var failOnce = false
    var attempts = 0
    var batches: [[Data]] = []

    func requestAccess() async -> Bool { allowed }
    func save(_ files: [URL], takenAt: Date) async throws {
        attempts += 1
        if failOnce { failOnce = false; throw CocoaError(.fileWriteUnknown) }
        if let failure { throw failure }
        batches.append(try files.map { try Data(contentsOf: $0) })
        try beforeAcknowledgement?()
    }
}
#endif
