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
        var archived = recipe
        archived.process = .densityGrain
        let light = CameraColor.filmInput(image, recipe: archived)
        return CameraColor.logCoordinates(CameraColor.adaptedLight(light, recipe: archived))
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
        let light = CameraColor.filmInput(source, recipe: recipe())
        func exposure(_ stock: FilmStock, _ kelvin: Float, _ filter: FilmFilter?, nd: FilmND = .clear) -> [Float] {
            var request = recipe(stock)
            request.whiteBalanceKelvin = kelvin
            request.pro = filter.map { PhotoRecipe.Pro(filter: $0, autoCorrectScan: false, nd: nd) }
            return rgb(CameraColor.adaptedLight(light, recipe: request), x: 10, y: 10)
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
        for channel in [pixel.x, pixel.y, pixel.z] { #expect(abs(channel - 0.0028125) < 0.00001) }
    }

    @Test func cubeImportRejectsIncompleteTablesAndRespectsOrderAndDomain() throws {
        let cube = """
        # Red varies first. Swap red and blue over a restricted code range.
        TITLE "Swap"
        LUT_3D_SIZE 2
        DOMAIN_MIN 0.1 0.1 0.1   # Apple Log codes
        DOMAIN_MAX 0.5 0.5 0.5\t\t
        0 0 0
        0 0 1
        0 1 0
        0 1 1
        1 0 0
        1 0 1
        1 1 0
        1 1 1   # white
        """
        let lut = try CameraLUT.parse(cube, name: "Swap", conversion: .appleLogToRec709)
        let space = try #require(CGColorSpace(name: CGColorSpace.itur_709))
        // Published Apple Log values at 18% grey, the toe join and black are
        // 0.48827246, 0.20855532 and 0.15047645 before domain scaling.
        let patch = CIImage(color: CIColor(red: 0.18, green: 0.01, blue: 0, alpha: 1, colorSpace: CameraColor.working)!)
            .cropped(to: CGRect(x: 0, y: 0, width: 16, height: 16))
        let output = try lut.apply(patch, cube: lut.cube())
        var pixel = SIMD4<Float>()
        context.render(output, toBitmap: &pixel, rowBytes: 16, bounds: CGRect(x: 4, y: 4, width: 1, height: 1),
                       format: .RGBAf, colorSpace: space)
        #expect(abs(pixel.x - 0.12619) < 0.002 && abs(pixel.y - 0.27139) < 0.002 && abs(pixel.z - 0.97068) < 0.002)
        let look = try archivedLook(cube)
        let linear = rgb(try look.apply(patch, cube: look.cube()), x: 4, y: 4)
        // The same table interpreted as Apple Log output should return
        // signed print light, including a blue channel well above white.
        #expect(abs(linear[0] + 0.00475) < 0.0005 && abs(linear[1] - 0.02305) < 0.0005 && abs(linear[2] - 9.45948) < 0.02,
                "Domain sample \(pixel) and decoded look \(linear)")
        for bad in ["", "LUT_3D_SIZE 2\n1 0 0", "LUT_1D_SIZE 2\n" + cube, cube + "\n0 0 0",
                    cube.replacingOccurrences(of: "SIZE 2", with: "SIZE 66"),
                    cube.replacingOccurrences(of: "0.5 0.5 0.5", with: "0.5 0 0.5"),
                    cube.replacingOccurrences(of: "0.5 0.5 0.5", with: "0.5 0.5 0.5 1"),
                    cube.replacingOccurrences(of: "0 1 1", with: "0 1 1 0"),
                    cube.replacingOccurrences(of: "0 1 1", with: "NaN 1 1")] {
            #expect(throws: CameraLUT.Failure.self) { try CameraLUT.parse(bad, name: "Invalid") }
        }
    }

    private let identityCube = """
    LUT_3D_SIZE 2
    0 0 0
    1 0 0
    0 1 0
    1 1 0
    0 0 1
    1 0 1
    0 1 1
    1 1 1
    """

    /// Build a real pre-migration snapshot. Production imports cannot select
    /// this former print stage, but unfinished photos still need to decode it.
    private func archivedLook(_ cube: String, profile: CameraLUT.Profile = .appleLogToAppleLog) throws -> CameraLUT {
        let table = try CameraLUT.parse(cube, name: "Archive")
        let data = try JSONEncoder().encode(table.descriptor)
        var record = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        record.removeValue(forKey: "conversion")
        record["profile"] = profile.rawValue
        let old = try JSONDecoder().decode(CameraLUT.self, from: JSONSerialization.data(withJSONObject: record))
        let file = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try #require(table.pixels).write(to: file)
        return try old.loaded(from: file)
    }

    @Test func standaloneLUTSkipsEveryStockAndMetersTheCameraScene() throws {
        let table = try CameraLUT.parse(identityCube, name: "Probe")
        let renderer = FilmPhotoRenderer()
        let card = CIImage(color: CIColor(red: 0.18, green: 0.01, blue: 2, alpha: 1, colorSpace: CameraColor.working)!)
            .cropped(to: CGRect(x: 0, y: 0, width: 192, height: 128))
        let rec709 = try #require(CGColorSpace(name: CGColorSpace.itur_709))
        func read(_ image: CIImage, x: CGFloat) -> SIMD4<Float> {
            var value = SIMD4<Float>()
            context.render(image, toBitmap: &value, rowBytes: 16, bounds: CGRect(x: x, y: 60, width: 1, height: 1),
                           format: .RGBAf, colorSpace: rec709)
            return value
        }
        for stock in FilmStock.allCases {
            var request = recipe(stock)
            request.lut = table
            request.whiteBalanceKelvin = 2900
            request.pro = .init(filter: .clear, autoCorrectScan: true)
            request.filmExposure = FilmExposure(seconds: 10, sensorSeconds: 10, aperture: 2, native: 2, stock: stock)
            #expect(try renderer.middleGrayOffset(recipe: request) == 0)
            let finder = try renderer.finderImage(card, recipe: request, quality: .normal)
            request.seed = 971
            let photo = try renderer.image(card, recipe: request, quality: .finalPhoto)
            for patch in [read(finder, x: 18), read(photo, x: 150)] {
                #expect(abs(patch.x - 0.48827246) < 0.001 && abs(patch.y - 0.20855532) < 0.001 &&
                        abs(patch.z - 0.77946743) < 0.001, "\(stock): \(patch)")
            }
            request.pro?.nd = .nd2
            #expect(try renderer.middleGrayOffset(recipe: request) == 1)
            let dimmed = read(try renderer.image(card, recipe: request, quality: .finalPhoto), x: 100)
            #expect(abs(dimmed.z - 0.69455298) < 0.001)
        }
    }

    @Test func lutInputMatchesTheDeclaredColourSpace() throws {
        let sample = CIImage(color: CIColor(red: 0.45, green: 0.18, blue: 0.12, alpha: 1,
                                            colorSpace: CameraColor.working)!)
            .cropped(to: CGRect(x: 0, y: 0, width: 8, height: 8))
        let rec709 = try #require(CGColorSpace(name: CGColorSpace.itur_709))
        let sRGB = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let area = CGRect(x: 4, y: 4, width: 1, height: 1)
        func read(_ image: CIImage, _ space: CGColorSpace) -> SIMD3<Float> {
            var value = SIMD4<Float>()
            context.render(image, toBitmap: &value, rowBytes: 16, bounds: area, format: .RGBAf, colorSpace: space)
            return SIMD3(value.x, value.y, value.z)
        }
        for input in CameraLUT.Input.allCases {
            let table = try CameraLUT.parse(identityCube, name: "Test", conversion: .init(input: input, output: .rec709))
            let actual = read(try table.apply(sample, cube: table.cube()), rec709)
            let expected: SIMD3<Float>
            switch input {
            case .appleLog, .appleLog2:
                let rgb = SIMD3(0.45, 0.18, 0.12)
                let linear = input == .appleLog ? rgb : CameraColor.rec2020ToApple * rgb
                expected = SIMD3(Float(CameraColor.encode(linear.x)), Float(CameraColor.encode(linear.y)), Float(CameraColor.encode(linear.z)))
            case .linearBT2020: expected = [0.45, 0.18, 0.12]
            case .rec709: expected = read(sample, rec709)
            case .displayP3: expected = read(sample, CameraColor.display)
            case .sRGB: expected = read(sample, sRGB)
            }
            for c in 0..<3 { #expect(abs(actual[c] - expected[c]) < 0.002, "\(input): \(actual) vs \(expected)") }
        }
    }

    @Test func logCubeInterpolatesTheLastCellAcrossAllThreeAxes() throws {
        // One lit corner in a maximum-size cube. Its contribution at the
        // centre of the final cell is 1/8 regardless of the working primaries.
        let text = "LUT_3D_SIZE 65\n" + String(repeating: "0 0 0\n", count: 65 * 65 * 65 - 1) + "1 0.5 0.25\n"
        let lut = try CameraLUT.parse(text, name: "Corner", conversion: .appleLogToRec709)
        let cube = try lut.cube()
        let rec709 = try #require(CGColorSpace(name: CGColorSpace.itur_709))
        let area = CGRect(x: 0, y: 0, width: 1, height: 1)
        for (code, weight) in [(63.0 / 64, 0.0), (63.5 / 64, 0.125), (1, 1)] {
            let white = CGFloat(CameraColor.decode(code))
            let print = CIImage(color: CIColor(red: white, green: white, blue: white, alpha: 1,
                                               colorSpace: CameraColor.working)!).cropped(to: area)
            let output = try lut.apply(print, cube: cube)
            var pixel = SIMD4<Float>()
            context.render(output, toBitmap: &pixel, rowBytes: 16, bounds: area, format: .RGBAf, colorSpace: rec709)
            let reference = SIMD3<Float>(1, 0.5, 0.25) * Float(weight)
            for c in 0..<3 { #expect(abs(pixel[c] - reference[c]) < 0.002, "\(pixel) vs \(reference)") }
        }
    }

    @Test func archivedIdentityLogLookPreservesTheDevelopedFilm() throws {
        let probe = try archivedLook(identityCube)
        let signed = CIImage(color: CIColor(red: -0.02, green: 0.18, blue: 4, alpha: 1, colorSpace: CameraColor.working)!)
            .cropped(to: CGRect(x: 0, y: 0, width: 8, height: 8))
        let linear = rgb(try probe.apply(signed, cube: probe.cube()), x: 4, y: 4)
        #expect(abs(linear[0] + 0.02) < 0.0001 && abs(linear[1] - 0.18) < 0.0005 && abs(linear[2] - 4) < 0.005)
        let renderer = FilmPhotoRenderer()
        let scene = input(width: 192, height: 128)
        for stock in [FilmStock.gold200, .triX400] {
            var request = recipe(stock)
            request.whiteBalanceKelvin = 4300
            request.pro = .init(filter: .amber85B, autoCorrectScan: true)
            let viewed = try renderer.image(scene, recipe: request, quality: .finalPhoto)
            request.lut = probe
            let filtered = try renderer.image(scene, recipe: request, quality: .finalPhoto)
            for x: CGFloat in [40, 150] {
                let reference = rgb(viewed, x: x, y: 64)
                let measured = rgb(filtered, x: x, y: 64)
                for c in 0..<3 {
                    #expect(abs(measured[c] - reference[c]) < 0.002, "\(stock) channel \(c): \(measured) vs \(reference)")
                }
            }
        }
    }

    @Test func onlyOneDisplayMappingFollowsTheLinearPrint() throws {
        // A pass-through table exposes exactly which values reach an output
        // LUT. The three white levels are also nodes of the shipped 65³ view.
        let conversion = try CameraLUT.parse(identityCube, name: "Codes", conversion: .appleLogToRec709)
        let creative = try archivedLook(identityCube)
        let rec709 = try #require(CGColorSpace(name: CGColorSpace.itur_709))
        let half = CIContext(options: [.workingColorSpace: CameraColor.working, .workingFormat: CIFormat.RGBAh])
        let renderer = FilmPhotoRenderer()
        let area = CGRect(x: 0, y: 0, width: 1, height: 1)
        var request = recipe()
        func green(_ white: CGFloat, _ filter: CameraLUT?, space: CGColorSpace) throws -> Float {
            let print = CIImage(color: CIColor(red: white, green: white, blue: white, alpha: 1,
                                               colorSpace: CameraColor.working)!).cropped(to: area)
            request.lut = filter
            let finished = try request.sceneLUT == nil
                ? renderer.finishPrint(print, recipe: request)
                : renderer.develop(filmLight: print, recipe: request, quality: .finalPhoto,
                                   frameSize: area.size, clippedHighlights: false)
            var sample = SIMD4<Float>()
            half.render(finished, toBitmap: &sample, rowBytes: 16, bounds: area, format: .RGBAf, colorSpace: space)
            return sample.y
        }
        let anchors: [(CGFloat, Float, Float)] = [(1, 0.694553, 0.77295), (2, 0.779467, 0.90186), (4, 0.864676, 0.95020)]
        for (white, code, viewed) in anchors {
            let output = try green(white, conversion, space: rec709)
            let look = try green(white, creative, space: CameraColor.working)
            let plain = try green(white, nil, space: CameraColor.working)
            let patch = CIImage(color: CIColor(red: white, green: white, blue: white, alpha: 1,
                                               colorSpace: CameraColor.working)!).cropped(to: area)
            let unviewed = rgb(try creative.apply(patch, cube: creative.cube()), x: 0, y: 0)
            #expect(unviewed.allSatisfy { abs($0 - Float(white)) < 0.001 }, "Unequal white channels: \(unviewed)")
            #expect(abs(output - code) < 0.002, "Output LUT at \(white): \(output)")
            #expect(abs(look - viewed) < 0.002 && abs(plain - viewed) < 0.002, "View at \(white): \(look), \(plain)")
        }
        // Only a look BEFORE the view can distinguish these two whites.
        // The selected toe and shoulder codes correspond to 18% and 100%.
        let shoulder = try archivedLook("LUT_3D_SIZE 2\nLUT_3D_INPUT_RANGE 0.69455298 0.86467598\n" +
            String(repeating: "0.48827246 0.48827246 0.48827246\n0.69455298 0.69455298 0.69455298\n", count: 4))
        #expect(abs(try green(1, shoulder, space: CameraColor.working) - 0.18) < 0.003)
        #expect(abs(try green(4, shoulder, space: CameraColor.working) - 0.773) < 0.003)

        // Once toned, the silver print needs the colour view, even when a
        // single channel alone exceeds white. The 1D neutral axis clips it.
        request.stock = .triX400
        let toned = try archivedLook("LUT_3D_SIZE 2\n" + String(repeating: "0.75 0.5 0.5\n", count: 8))
        #expect(abs(try green(0.18, toned, space: CameraColor.working) - 0.48339) < 0.004)
    }

    @Test func previousLogConversionsKeepTheirOriginalOrderOnlyOnReplay() throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        let suite = "camera.lut.log." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        let id = UUID().uuidString
        let descriptor = """
        {"id":"\(id)","name":"Old","side":2,"minimum":[0,0,0],"maximum":[1,1,1],"profile":"appleLogToRec709"}
        """
        defaults.set(Data("[\(descriptor)]".utf8), forKey: "fffilm.camera.luts.v1")
        defaults.set(id, forKey: "fffilm.camera.lut.selected")
        let file = folder.appending(path: id)
        let probe = try CameraLUT.parse(identityCube, name: "Codes")
        try #require(probe.pixels).write(to: file)
        let archived = try JSONDecoder().decode(CameraLUT.self, from: Data(descriptor.utf8)).loaded(from: file)
        let library = CameraLUTLibrary(defaults: defaults, root: folder)
        let current = try #require(library.selected)
        #expect(current.id == archived.id && current.conversion == .appleLogToRec709)
        let rec709 = try #require(CGColorSpace(name: CGColorSpace.itur_709))
        let area = CGRect(x: 0, y: 0, width: 1, height: 1)
        let print = CIImage(color: CIColor(red: 4, green: 4, blue: 4, alpha: 1, colorSpace: CameraColor.working)!)
            .cropped(to: area)
        let renderer = FilmPhotoRenderer()
        var request = recipe()
        // Reusing one renderer must also switch kernels for the same UUID.
        let replays: [(CameraLUT, Float)] = [(archived, 0.68831), (current, 0.86468), (archived, 0.68831)]
        for (filter, expected) in replays {
            request.lut = filter
            let result = try filter.isLegacy
                ? renderer.finishPrint(print, recipe: request)
                : renderer.develop(filmLight: print, recipe: request, quality: .normal,
                                   frameSize: area.size, clippedHighlights: false)
            var pixel = SIMD4<Float>()
            context.render(result, toBitmap: &pixel, rowBytes: 16, bounds: area, format: .RGBAf, colorSpace: rec709)
            #expect(abs(pixel.y - expected) < 0.002, "\(pixel) vs \(expected)")
        }
    }

    @Test func legacySRGBFilterRemainsAvailableOnlyForReplay() throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        let suite = "camera.lut.legacy." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        let id = UUID().uuidString
        let oldList = """
        [{"id":"\(id)","name":"Legacy","side":2,"minimum":[0,0,0],"maximum":[1,1,1]}]
        """
        defaults.set(Data(oldList.utf8), forKey: "fffilm.camera.luts.v1")
        defaults.set(id, forKey: "fffilm.camera.lut.selected")
        let file = folder.appending(path: id)
        let nodes = [SIMD4<Float16>](repeating: [0.2, 0.4, 0.8, 1], count: 8)
        try nodes.withUnsafeBytes { try Data($0).write(to: file) }
        let library = CameraLUTLibrary(defaults: defaults, root: folder)
        let item = try #require(library.items.first)
        #expect(item.isLegacy && library.selected == nil)
        #expect(throws: CameraLUT.Failure.self) { try library.select(item) }
        let replay = try item.loaded(from: file)
        let photo = try replay.apply(input(), cube: replay.cube())
        var patch = SIMD4<Float>()
        context.render(photo, toBitmap: &patch, rowBytes: 16, bounds: CGRect(x: 10, y: 10, width: 1, height: 1),
                       format: .RGBAf, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        #expect(abs(patch.x - 0.2) < 0.002 && abs(patch.y - 0.4) < 0.002 && abs(patch.z - 0.8) < 0.002)
        try library.remove(item)
        #expect(library.items.isEmpty)
    }

    @Test func customRollsFollowLUTIdentityAcrossRenamesAndProjects() async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        let suite = "camera.lut.rolls." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        let prefs = CameraPreferences(defaults: defaults, lutRoot: folder.appending(path: "luts"))
        let store = CameraWidgetStore(directory: folder)
        let publisher = CameraWidgetPublisher(preferences: prefs, store: store) { _ in }
        let root = folder.appending(path: "photos")
        let queue = CameraDelivery(root: root, library: CameraAlbumProbe(), widgets: publisher)
        await queue.activate()
        await queue.loadAlbum()
        let file = try jpeg()
        let first = try CameraLUT.parse(identityCube, name: "One")
        let second = try CameraLUT.parse(identityCube, name: "Two")
        func capture() async throws -> CameraShot {
            let request = prefs.recipe(portrait: false, front: false, signal: .photo, kelvin: 5000, seed: 3)
            try #require(queue.beginCapture())
            let shot = try await queue.accept(file, recipe: request, date: .now)
            try await waitFor { !queue.busy && queue.pending.isEmpty }
            return shot
        }
        try prefs.luts.save(first, name: "夜 / Blue_01", conversion: .appleLogToRec709)
        let a = try await capture()
        #expect(a.position.frame == 1 && queue.position(.gold200).frame == 1)
        await publisher.lastWrite?.value
        #expect(store.read()?.displayName == "夜 / Blue_01" && store.read()?.position.frame == 2)
        try prefs.luts.save(try #require(prefs.luts.items.first), name: "夜景")
        let b = try await capture()
        #expect(b.position.frame == 2 && b.recipe.look.id == a.recipe.look.id)
        #expect(a.recipe.look.name == "夜 / Blue_01" && b.recipe.look.name == "夜景")
        try prefs.luts.save(second, name: "另一卷", conversion: .init(input: .sRGB, output: .sRGB))
        try prefs.luts.select(first)
        #expect(prefs.look.name == "夜景" && queue.position(for: prefs.look).frame == 3)
        try prefs.luts.select(second)
        #expect(prefs.luts.selected?.conversion == .init(input: .sRGB, output: .sRGB))
        let c = try await capture()
        #expect(c.position.frame == 1 && queue.position(for: a.recipe.look).frame == 3)
        #expect(queue.position(for: c.recipe.look).frame == 2 && queue.position(.gold200).frame == 1)
        let standard = queue.currentProject.id
        try await queue.createProject(named: "Next")
        #expect(queue.position(for: a.recipe.look).frame == 1 && queue.position(for: c.recipe.look).frame == 1)
        try await queue.selectProject(standard)
        try prefs.luts.remove(first)
        let reopened = CameraDelivery(root: root, library: CameraAlbumProbe())
        await reopened.activate()
        await reopened.loadAlbum()
        #expect(reopened.album == [CameraAlbumPhoto(c), CameraAlbumPhoto(b), CameraAlbumPhoto(a)])
        #expect(reopened.position(for: a.recipe.look).frame == 3)
        let old = try #require(reopened.album.last)
        #expect(await reopened.albumImage(old, longEdge: 100) != nil)
        // Only the damaged sidecar loses its title. Other shots of the same
        // LUT keep their original titles, project and roll identity.
        let title = CameraAlbumPhoto.labelFile(old.url(in: root))
        let reader = CameraAlbumReader(root: root)
        for bytes in [Data([0xff, 0xfe, 0x8a, 0xb0]), Data()] {
            try bytes.write(to: title)
            let recovered = try await reader.list(projectID: standard)
            #expect(recovered.map(\.id) == [c.id, b.id, a.id])
            #expect(recovered.last?.look.id == old.look.id)
            #expect(recovered.last?.look.name == "3D LUT " + first.id.uuidString.prefix(8))
            #expect(recovered.first(where: { $0.id == b.id })?.look.name == "夜景")
        }
        try await reopened.removeReview(old)
        #expect(!FileManager.default.fileExists(atPath: CameraAlbumPhoto.labelFile(old.url(in: root)).path))
        #expect(reopened.position(for: a.recipe.look).frame == 3)
    }

    @Test func neutralLUTBorderUsesTheFrozenUnicodeNameAndRoll() async throws {
        var lut = try CameraLUT.parse(identityCube, name: "夜航 · Blue Hour")
        let position = RollPosition(exposures: 47)
        for edges in [FilmEdgePosition.topBottom, .leftRight] {
            lut.name = "夜航 · Blue Hour"
            var art = FilmBorder.Preview(stock: .gold200, frame: position.frame, aspect: .classic,
                                         portrait: edges == .leftRight, position: edges,
                                         lut: FilmBorder.LUTMark(lut, position: position))
            let image = try await art.render()
            let original = try #require(UIImage(cgImage: image).pngData())
            Attachment.record(original, named: "LUT-\(edges.rawValue).png")
            art = FilmBorder.Preview(stock: .triX400, frame: position.frame, aspect: .classic,
                                     portrait: edges == .leftRight, position: edges, lut: art.lut)
            let alternate = try await art.render()
            #expect(UIImage(cgImage: alternate).pngData() == original)
            lut.name = "日光 · Blue Hour"
            art.lut = FilmBorder.LUTMark(lut, position: position)
            let renamed = try await art.render()
            #expect(UIImage(cgImage: renamed).pngData() != original)
            art.lut = FilmBorder.LUTMark(lut, position: RollPosition(exposures: 11))
            let previous = try await art.render()
            #expect(UIImage(cgImage: previous).pngData() != UIImage(cgImage: renamed).pngData())
            let overlay = CIImage(cgImage: image)
            // Read both orientations along the strip. Bright lettering starts
            // at the opening's left edge, independent of the two label widths.
            let strip = edges == .leftRight ? overlay.oriented(.right) : overlay
            let gate = CameraGate(in: strip.extent.size, aspect: .classic, portrait: false, edges: .topBottom)
            let rows = Int(gate.image.minY.rounded())
            let width = Int(strip.extent.width)
            for y in [0, Int(strip.extent.height) - rows] {
                var pixels = [UInt8](repeating: 0, count: width * rows * 4)
                context.render(strip, toBitmap: &pixels, rowBytes: width * 4,
                               bounds: CGRect(x: 0, y: y, width: width, height: rows), format: .RGBA8, colorSpace: CameraColor.display)
                let first = try #require((0..<width).first { x in
                    stride(from: x * 4, to: pixels.count, by: width * 4).contains { pixels[$0] > 180 }
                })
                #expect(abs(CGFloat(first) - gate.image.minX) < 3)
            }
            let white = CIImage(color: .white).cropped(to: overlay.extent)
            let framed = overlay.composited(over: white)
            let center = rgb(framed, x: overlay.extent.midX, y: overlay.extent.midY)
            #expect(center.allSatisfy { $0 > 0.99 })
            // Keep the final character visible even at the display-name
            // limit. A fixed-width clipped label would lose this change.
            let prefix = String(repeating: "夜", count: 39)
            lut.name = prefix + "东"
            art.lut = FilmBorder.LUTMark(lut, position: position)
            let east = try await art.render()
            lut.name = prefix + "西"
            art.lut = FilmBorder.LUTMark(lut, position: position)
            let west = try await art.render()
            #expect(UIImage(cgImage: east).pngData() != UIImage(cgImage: west).pngData())
        }
    }

    @Test func shutterWaitsForTheSelectedLUTToReachTheFinder() async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        let suite = "camera.lut.finder." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        let prefs = CameraPreferences(defaults: defaults, lutRoot: folder.appending(path: "library"))
        let delivery = CameraDelivery(root: folder.appending(path: "jobs"), library: CameraAlbumProbe())
        await delivery.activate()
        let model = FilmCameraModel(preferences: prefs, delivery: delivery, hardware: CameraFixture())
        let feed = model.feed
        // Control only the drawable acknowledgements. Actual finder frames
        // and the shutter recipe still come from the running camera model.
        feed.present = { _, _ in }
        model.start()
        defer { model.stop() }
        try await waitFor { model.canShoot && feed.image != nil }
        let lut = try CameraLUT.parse("LUT_3D_SIZE 2\n" + String(repeating: "0.9 0.2 0.1\n", count: 8), name: "Red")
        model.finderCovered = true
        try prefs.luts.save(lut, name: lut.name, conversion: .appleLogToRec709)
        #expect(!model.canShoot)
        model.finderCovered = false
        try await waitFor { feed.frame?.lutID == lut.id }
        #expect(model.controls.film == nil && prefs.simulatedStock == nil)
        let stale = try #require(feed.presentation(for: feed.sessionID))
        model.takePhoto()
        #expect(!model.shooting && !delivery.reserving)
        model.selectStock(.gold200)
        #expect(prefs.luts.selected == nil)
        model.refreshLUT()
        try await waitFor { feed.frame?.lutID == nil }
        let unfiltered = try #require(feed.presentation(for: feed.sessionID))
        stale()
        await Task.yield()
        #expect(!model.canShoot)
        unfiltered()
        try await waitFor { model.canShoot }
        try prefs.luts.select(lut)
        model.refreshLUT()
        try await waitFor { feed.frame?.lutID == lut.id }
        let displayed = try #require(feed.presentation(for: feed.sessionID))
        displayed()
        try await waitFor { model.canShoot }
        let image = try #require(feed.image)
        let center = rgb(image, x: image.extent.midX, y: image.extent.midY)
        #expect(center[0] > center[1] * 3)
        delivery.suspend()
        model.takePhoto()
        try await waitFor { !model.shooting && !delivery.busy && delivery.pending.count == 1 }
        #expect(delivery.pending.first?.recipe.lut?.id == lut.id)
        #expect(delivery.pending.first?.recipe.lightField == nil && delivery.pending.first?.recipe.spectralLight == nil)
    }

    @Test(arguments: CameraLUT.Output.allCases)
    func namedLUTSurvivesDeletionForPendingPrintsAndNeverChangesTheOriginal(output: CameraLUT.Output) async throws {
        let conversion = CameraLUT.Conversion(input: .appleLog, output: output)
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        let suite = "camera.lut." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        let url = folder.appending(path: "tone.CUBE")
        let style = "LUT_3D_SIZE 2\r\nLUT_3D_INPUT_RANGE 0 1\r\n" + String(repeating: "0.8 0.4 0.2\r\n", count: 8)
        try Data(style.utf8).write(to: url)
        let root = folder.appending(path: "library")
        let library = CameraLUTLibrary(defaults: defaults, root: root)
        let imported = try await CameraLUT.read(url)
        try FileManager.default.removeItem(at: url)
        for invalid in ["  ", "Blue\nHour", String(repeating: "夜", count: 41)] {
            #expect(throws: CameraLUT.Failure.self) { try library.save(imported, name: invalid, conversion: conversion) }
        }
        #expect(throws: CameraLUT.Failure.self) { try library.save(imported, name: "Sunset") }
        try library.save(imported, name: "  Sunset ", conversion: conversion)
        #expect(library.items.count == 1 && library.selected?.name == "Sunset")
        let duplicate = try CameraLUT.parse(style, name: "copy")
        #expect(throws: CameraLUT.Failure.self) { try library.save(duplicate, name: "sunset", conversion: conversion) }
        try library.save(try #require(library.items.first), name: "暖色")
        let prefs = CameraPreferences(defaults: defaults, lutRoot: root)
        #expect(prefs.luts.selected?.name == "暖色")
        prefs.plain = true
        prefs.original = true
        var request = prefs.recipe(portrait: false, front: false, signal: .photo, kelvin: 4300, seed: 10)
        request.whitePoint = CameraWhitePoint(gains: SIMD3(2, 1, 1.4), tint: 12, duv: 0.007)
        request.pro = .init(filter: .amber85B, autoCorrectScan: true)
        let original = try jpeg()
        let image = try #require(CIImage(data: original))
        let renderer = FilmPhotoRenderer()
        let finder = try renderer.finderImage(image, recipe: request, quality: .normal)
        let worker = StockThumbnails(source: image, recipe: request)
        let item = try #require(prefs.luts.items.first)
        let thumb = CIImage(cgImage: try await worker.thumbnail(for: item, file: prefs.luts.source(for: item)))
        let stocks = try await worker.thumbnails([.gold200, .triX400])
        let silver = CIImage(cgImage: try #require(stocks[.triX400]))
        let mono = rgb(silver, x: 40, y: 40)
        #expect(abs(mono[0] - mono[1]) < 0.005 && abs(mono[1] - mono[2]) < 0.005)
        let archiveRoot = folder.appending(path: "photos")
        let archive = CameraPhotoArchive(root: archiveRoot)
        _ = try await archive.open()
        _ = try await archive.enqueue(original, recipe: request, date: .now)
        try prefs.luts.remove(try #require(prefs.luts.items.first))
        #expect(prefs.luts.selected == nil && CameraLUTLibrary(defaults: defaults, root: root).items.isEmpty)
        let reopened = CameraPhotoArchive(root: archiveRoot)
        let journal = try await reopened.open()
        let shot = try #require(journal.pending.first)
        #expect(shot.recipe.process == .spectral && shot.recipe.whitePoint == request.whitePoint)
        #expect(shot.recipe.lut?.name == "暖色" && shot.recipe.lut?.pixels == nil)
        #expect(shot.recipe.sceneLUT?.conversion == conversion)
        let file = reopened.original(shot)
        let retry = FilmPhotoRenderer()
        let files = try retry.render(shot: shot, source: file)
        #expect(files.count == 3 && files.last == file)
        #expect(try Data(contentsOf: file) == original)
        let review = CIImage(cgImage: try retry.preview(shot: shot, source: file, longEdge: 240))
        let copies = try files.prefix(2).map { try #require(CIImage(contentsOf: $0)) }
        let spaceName: CFString = switch output {
        case .rec709: CGColorSpace.itur_709
        case .displayP3: CGColorSpace.displayP3
        case .sRGB: CGColorSpace.sRGB
        }
        let space = try #require(CGColorSpace(name: spaceName))
        let expected = SIMD3<Float>(0.8, 0.4, 0.2)
        for picture in [finder, thumb, review] + copies {
            var patch = SIMD4<Float>()
            let area = CGRect(x: picture.extent.midX, y: picture.extent.midY, width: 1, height: 1)
            context.render(picture, toBitmap: &patch, rowBytes: 16, bounds: area, format: .RGBAf, colorSpace: space)
            for c in 0..<3 { #expect(abs(patch[c] - expected[c]) < 0.03, "\(patch) vs \(expected)") }
        }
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
        let duv = try #require(CameraColor.duv(x: 0.3127, y: 0.3290, kelvin: 6504))
        #expect(abs(duv - 0.0032) < 0.0004)
        #expect(CameraColor.duv(x: 0, y: 0, kelvin: 5200) == nil)
        var scene = recipe(.portra400)
        let auto = try check(scene)
        scene.whitePoint = .init(gains: SIMD3(1.9, 1, 1.4), tint: 17, duv: 0.012)
        #expect(try check(scene) == auto)
        scene.pro = .init(filter: .clear, autoCorrectScan: false)
        let green = try check(scene)
        scene.whitePoint = .init(gains: SIMD3(1.4, 1, 1.1), tint: -17, duv: -0.012)
        #expect(abs(try check(scene) - green) > 0.01)
        scene.pro = .init(filter: .clear, autoCorrectScan: true)
        try check(scene)
        let reference = try CameraFilmReference(stock: .cine800t, renderer: renderer)
        var cinema = recipe(.cine800t)
        cinema.whiteBalanceKelvin = 5150
        cinema.whitePoint = scene.whitePoint
        #expect(abs(try check(cinema) - reference.offset(at: 5150, duv: -0.012)) < 0.015)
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

    @Test func equivalentSignalsConvergeOnOneLinearFilmInput() throws {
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
            let linear = rgb(CameraColor.filmInput(patch, recipe: options), x: 120, y: 70)
            for (actual, value) in zip(linear, [Float(0.37), 0.10, 0.04]) { #expect(abs(actual - value) < 0.002) }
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
                source.process = .densityGrain
                for edge: CGFloat? in [nil, 96, 144] {
                    let light = try renderer.framedLight(image, recipe: source, longEdge: edge)
                    let measured = SIMD3<Float>(rgb(light, x: 46, y: 30)) * 12
                    for i in 0..<3 { #expect(abs(measured[i] - expected[i]) < 0.002) }
                    if edge == nil {
                        // Neutral attenuation must preserve out-of-gamut signs.
                        var filtered = recipe(.triX400)
                        filtered.process = .densityGrain
                        filtered.pro = .init(filter: .clear, autoCorrectScan: false, nd: .nd64)
                        let dimmed = CameraColor.adaptedLight(light, recipe: filtered)
                        let restored = SIMD3<Float>(rgb(dimmed, x: 46, y: 30)) * (12 * 64)
                        for i in 0..<3 { #expect(abs(restored[i] - expected[i]) < 0.002) }
                    }
                }
                source.process = .spectral
                let working = try renderer.framedLight(image, recipe: source, longEdge: 96)
                let target: [Float] = expected.x < 0 ? [0.01, 0.5, 0.01] : [-0.02, 0.04, 0.4]
                for (point, reference) in zip(rgb(working, x: 46, y: 30), target) {
                    #expect(abs(point - reference) < 0.002)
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
                    #expect(abs(value - 0.30) < 0.008, "\(signal), edge \(edge): \(value)")
                }
            }
            let original = try renderer.framedLight(image, recipe: options, longEdge: nil)
            #expect(original.extent == image.extent)
            // Core Image's y origin is at the bottom. Mirroring the top-first
            // buffer puts the 18% and 100% samples at opposite corners.
            #expect(abs(rgb(original, x: 18, y: 13)[1] - 0.18) < 0.005)
            #expect(abs(rgb(original, x: 19, y: 12)[1] - 1) < 0.015)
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
        let sRGB = try #require(CameraSampleMeter.sceneSamples(buffer, count: 64)?.first)
        #expect(abs(sRGB.x - 0.6274) < 0.01 && abs(sRGB.y - 0.0691) < 0.005)
        CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_P3_D65, .shouldPropagate)
        let p3 = try #require(CameraSampleMeter.linearSamples(buffer, region: corner, count: 1)?.first)
        #expect(abs(p3 - 0.229) < 0.005)
        let wide = try #require(CameraSampleMeter.sceneSamples(buffer, count: 64)?.first)
        #expect(abs(wide.x - 0.7538) < 0.01 && abs(wide.y - 0.0457) < 0.005)
        // The red channel is at the video ceiling even though its new
        // working-space red component is far below 1.
        #expect(wide.w > 0.98 && sRGB.w > 0.98)
        let redMeter = CameraSampleMeter(region: corner)
        let redReading = try #require(redMeter.reading(buffer, previewCorrection: 0, response: .identity))
        #expect(redReading.saturated && redReading.level < 0.25)
        let mixed = try #require(all.reading(buffer, previewCorrection: 0, response: .identity))
        #expect(!mixed.saturated)
        let clipped = Array(repeating: SIMD3(wide.x, wide.y, wide.z), count: 256)
        let unexposed = Array(repeating: SIMD3<Float>(repeating: 0.045), count: 256)
        let match = CameraPreviewResponse.fit(video: clipped, raw: unexposed, previous: .identity,
                                              workingToVideo: CameraSampleMeter.workingToVideo(buffer))
        #expect(match == nil)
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

    @Test func saturatedBlueBlocksOnlyAnUnreliableExposureIncrease() throws {
        var storage: CVPixelBuffer?
        try #require(CVPixelBufferCreate(nil, 64, 64, kCVPixelFormatType_32BGRA, nil, &storage) == kCVReturnSuccess)
        let buffer = try #require(storage)
        CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_P3_D65, .shouldPropagate)
        try #require(CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess)
        let pixels = CVPixelBufferGetBaseAddress(buffer)!
        for y in 0..<64 {
            let row = pixels.advanced(by: y * CVPixelBufferGetBytesPerRow(buffer)).assumingMemoryBound(to: UInt32.self)
            for x in 0..<64 { row[x] = x < 32 ? 0xFF0000FF : 0xFF404040 }
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        // A small background patch cannot rescue a region dominated by a
        // clipped blue lamp. A wider gate with usable samples can still lift.
        var lamp = CameraSampleMeter(region: CGRect(x: 0, y: 0, width: 0.56, height: 1))
        var wider = CameraSampleMeter(region: CGRect(x: 0, y: 0, width: 1, height: 1))
        #expect(lamp.update(buffer, time: 0, bias: 0, range: -3...3) == nil)
        #expect(!lamp.needsSample)
        #expect((lamp.update(buffer, time: 1, bias: 0, range: -3...3, previewCorrection: 2) ?? 0) < 0)
        #expect((wider.update(buffer, time: 0, bias: 0, range: -3...3) ?? 0) > 0)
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

    @Test func rawExposureAndToneLimitsAreIndependentOfPreviewHistory() throws {
        func samples(_ low: Float, _ high: Float) -> [SIMD3<Float>] {
            (0..<256).map { SIMD3(repeating: 0.18 * exp2($0.isMultiple(of: 2) ? low : high)) }
        }
        for (low, high) in [(Float(-3), Float(-1)), (0.55, 1.8)] {
            let finder = samples(low, high)
            let raw = samples(1.5 * low - 1, 1.5 * high - 1)
            let first = try #require(CameraPreviewResponse.fit(video: finder, raw: raw, previous: .identity))
            let calibrated = try #require(first.response)
            let second = try #require(CameraPreviewResponse.fit(video: finder, raw: raw, previous: calibrated))
            #expect(abs(first.ev - 1) < 0.001 && abs(second.ev - first.ev) < 0.001)
            let flat = try #require(CameraPreviewResponse.fit(video: samples(-1, -1), raw: samples(-2, -2),
                                                             previous: calibrated))
            #expect(abs(flat.ev - 1) < 0.001 && flat.response == nil)
        }

        // The first source has broad support, the second has steep contrast.
        // Their interpolated curve must be bounded in both CPU and Metal.
        let broad = CameraPreviewResponse.fit(video: samples(-4.3, -1), raw: samples(-4.515, -1.05), previous: .identity)
        let steep = CameraPreviewResponse.fit(video: samples(-1.25, 0.75), raw: samples(-2.75, 1.65), previous: .identity)
        var bank = CameraPreviewResponse.Calibration()
        bank.record(try #require(broad?.response), kelvin: 6400)
        bank.record(try #require(steep?.response), kelvin: 3200)
        let patch = CIImage(color: CIColor(red: 0.01, green: 0.01, blue: 0.01, alpha: 1, colorSpace: CameraColor.working)!)
            .cropped(to: CGRect(x: 0, y: 0, width: 8, height: 8))
        for k in stride(from: 3200, through: 6400, by: 200) {
            let response = bank.response(at: Float(k))
            for y: Float in [0.001, 0.01, 0.18, 0.9, 1] {
                #expect(abs(log2(response.luminance(y) / y)) <= 1.5001)
            }
            let gpu = rgb(try response.applying(to: patch), x: 4, y: 4)[1]
            #expect(abs(log2(gpu / response.luminance(0.01))) < 0.003)
        }
    }

    @Test func multipleSettledDialTurnsReconcileWithTheSameRAWResponse() throws {
        func ramp(_ span: Float) -> [SIMD3<Float>] {
            (0..<256).map { SIMD3(repeating: 0.18 * exp2($0.isMultiple(of: 2) ? span : -span)) }
        }
        let match = CameraPreviewResponse.fit(video: ramp(1.4), raw: ramp(2), previous: .identity)
        let inverse = try #require(match?.response)
        for path: [Float] in [[0, 2], [0, 1, 2], [0, -1, -2], [0, 1, 2, 1], [0, -1, 0, 1],
                              [0, 0.2, 0.4, 0.6, 0.8, 1]] {
            var exposure = CameraPreviewExposure()
            for (i, stops) in path.enumerated() {
                let level = Float(0.18) * exp2(0.7 * stops)
                let meter = CameraMeter(seconds: exp2(Double(stops)) / 250)
                let light = Array(repeating: level, count: 256)
                // Multiple video frames during a single turn, then a settled frame.
                for time in [0.0, 0.1, 0.6] {
                    exposure.observe(light: light, meter: meter, time: Double(i) + time)
                }
            }
            let expected = try #require(path.last)
            #expect(abs(exposure.correction - 0.3 * expected) < 0.002)
            let turn = try #require(exposure.turn)
            #expect(abs(turn.remaining(exposure.correction, with: inverse)) < 0.002)
            exposure.adopt(inverse)
            #expect(abs(exposure.correction) < 0.002)
        }

        // The second turn is entirely beyond the inverse's upper endpoint.
        // Only the first 0.3 EV is restored by the curve after reframing.
        var moved = CameraPreviewExposure()
        func sample(time: Double, dial: Float, light: Float) {
            let levels = Array(repeating: Float(0.18) * exp2(light), count: 256)
            moved.observe(light: levels, meter: CameraMeter(seconds: exp2(Double(dial)) / 250), time: time)
        }
        sample(time: 0, dial: 0, light: -1)
        sample(time: 0.1, dial: 1, light: -0.3)
        sample(time: 0.8, dial: 1, light: 1.5)
        sample(time: 0.9, dial: 2, light: 2.2)
        let still = try #require(moved.turn?.remaining(moved.correction, with: inverse))
        #expect(abs(still - 0.3) < 0.002)
        moved.adopt(inverse)
        moved.adopt(inverse)
        #expect(abs(moved.correction - still) < 0.002)
    }

    @Test func finderResponseRecoversContrastWithoutChangingGrayOrLearningClipping() throws {
        var video = [SIMD3<Float>](), linear = [SIMD3<Float>]()
        for i in 0..<256 {
            let level = Float(0.18) * exp2(Float(i % 16 - 8) / 4)
            let c: SIMD3<Float> = switch (i / 16) % 4 {
            case 0: SIMD3(1.2, 1, 0.7)
            case 1: SIMD3(0.8, 1, 0.8)
            case 2: SIMD3(0.7, 1, 1.25)
            default: SIMD3(repeating: 1)
            }
            let normalized = c / simd_dot(c, SIMD3(0.2627002, 0.6779981, 0.0593017))
            video.append((normalized * 0.85 + 0.15) * (0.18 * pow(level / 0.18, 0.7)))
            linear.append(normalized * (level / 4))
        }
        let estimate = try #require(CameraPreviewResponse.fit(video: video, raw: linear, previous: .identity))
        let response = try #require(estimate.response)
        #expect(abs(estimate.ev - 2) < 0.01)
        #expect(abs(response.luminance(0.18) - 0.18) < 0.0001)
        let accurate = try #require(CameraPreviewResponse.fit(video: linear, raw: linear, previous: response)?.response)
        #expect(simd_distance(accurate.applying(to: linear[12]), linear[12]) < 0.0001)
        // A grey wedge has no evidence about chroma. It must not erase the
        // learned correction just because it can validate contrast.
        let wedge = (0..<256).map { SIMD3<Float>(repeating: $0.isMultiple(of: 2) ? 0.09 : 0.36) }
        let neutral = try #require(CameraPreviewResponse.fit(video: wedge, raw: wedge, previous: response)?.response)
        #expect(simd_distance(neutral.applying(to: video[8]), response.applying(to: video[8])) < 0.0001)
        for i in [4, 8, 12, 24, 44, 56] {
            let f = video[i], expected = linear[i] * 4
            let result = response.applying(to: f)
            #expect(simd_distance(result, expected) < 0.012)
            let colour = CIColor(red: CGFloat(f.x), green: CGFloat(f.y), blue: CGFloat(f.z), alpha: 1,
                                 colorSpace: CameraColor.working)!
            let image = CIImage(color: colour).cropped(to: CGRect(x: 0, y: 0, width: 8, height: 8))
            let pixel = rgb(try response.applying(to: image), x: 4, y: 4)
            #expect(simd_distance(SIMD3(pixel[0], pixel[1], pixel[2]), result) < 0.002)
        }
        let white = Array(repeating: SIMD3<Float>(repeating: 1), count: 256)
        #expect(CameraPreviewResponse.fit(video: white, raw: linear, previous: .identity) == nil)
        #expect(CameraPreviewResponse.fit(video: video, raw: linear.reversed(), previous: .identity) == nil)
        var calibration = CameraPreviewResponse.Calibration()
        calibration.record(response, kelvin: 3200)
        #expect(calibration.response(at: 3200) == response)
        #expect(calibration.response(at: 6500) == .identity)
        calibration.record(.identity, kelvin: 6400)
        let between = calibration.response(at: 4500).luminance(0.36)
        #expect(between > 0.36 && between < response.luminance(0.36))

        // A full stop at the shutter appears as 0.7 stops in video. The
        // inverse curve and the temporary manual gain must not both restore it.
        var manual = CameraPreviewExposure()
        let short = CameraMeter(seconds: 1 / 250)
        let long = CameraMeter(seconds: 1 / 125)
        let gray = Array(repeating: Float(0.18), count: 256)
        manual.observe(light: gray, meter: short, time: 0)
        manual.observe(light: Array(repeating: 0.292411, count: 256), meter: long, time: 0.1)
        #expect(abs(manual.correction - 0.3) < 0.002)
        var held = manual
        held.observe(light: gray, meter: long, time: 0.2)
        held.adopt(response)
        #expect(abs(held.correction - 1) < 0.002)
        manual.adopt(response)
        #expect(abs(manual.correction) < 0.002)
        #expect(abs(response.luminance(0.292411) * exp2(manual.correction) - 0.36) < 0.001)
    }

    @Test func calibratedFinderSharesItsLightWithMeterHistogramAndIlluminantMap() throws {
        // A one-stop change in the encoded preview corresponds to two
        // scene stops. Sample the two halves independently before averaging.
        let preview = (0..<256).map { SIMD3<Float>(repeating: $0 % 2 == 0 ? 0.09 : 0.36) }
        let linear = (0..<256).map { SIMD3<Float>(repeating: $0 % 2 == 0 ? 0.045 : 0.72) }
        let response = try #require(CameraPreviewResponse.fit(video: preview, raw: linear, previous: .identity)?.response)
        var storage: CVPixelBuffer?
        try #require(CVPixelBufferCreate(nil, 96, 96, kCVPixelFormatType_32BGRA,
            [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &storage) == kCVReturnSuccess)
        let buffer = try #require(storage)
        CVBufferSetAttachment(buffer, kCVImageBufferCGColorSpaceKey, CameraColor.display, .shouldPropagate)
        CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_P3_D65, .shouldPropagate)
        try #require(CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess)
        let pixels = CVPixelBufferGetBaseAddress(buffer)!
        for y in 0..<96 {
            let row = pixels.advanced(by: y * CVPixelBufferGetBytesPerRow(buffer)).assumingMemoryBound(to: UInt32.self)
            for x in 0..<96 { row[x] = x < 48 ? 0xFF555555 : 0xFFA2A2A2 }
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        let input = CIImage(cvPixelBuffer: buffer)
        let calibrated = try response.applying(to: input)
        let a = rgb(calibrated, x: 12, y: 12)[1]
        let b = rgb(calibrated, x: 72, y: 12)[1]
        let area = CameraSampleMeter(region: CGRect(x: 0, y: 0, width: 1, height: 1))
        let reading = try #require(area.reading(buffer, previewCorrection: -1, response: response))
        #expect(abs(reading.level - (a + b) / 4) < 0.002 && !reading.saturated)
        let survey = try #require(CameraSampleMeter.sceneSamples(buffer, count: 2, response: response))
        #expect(abs(survey[0].y - a) < 0.002 && abs(survey[1].y - b) < 0.002)
        #expect(survey[1].w < 0.4 && b > 0.7)
        let frame = CameraFrame(image: calibrated, rotation: 0, meter: CameraMeter(), quality: .normal, sensor: buffer,
                                previewCorrection: 0, systemExposureOffset: 0, response: response)
        let histogram = try #require(CameraHistogram(frame: frame, recipe: recipe(), filmOffset: 0))
        let peaks = histogram.bins.indices.filter { histogram.bins[$0] == 1 }
        try #require(peaks.count == 2)
        #expect(peaks[1] - peaks[0] == 8)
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

    @Test func singlePixelLampPreservesEnergyAcrossReflectionGridPhases() throws {
        var settings = recipe(.cine800t)
        settings.whiteBalanceKelvin = 3200
        guard case .spectral(let film) = try FilmStockResponse.response(for: settings).development else {
            Issue.record("Missing spectral model")
            return
        }
        // A constant vertical line allows us to sum one row. Include the
        // two-stage grid used by large stills as well as the finder grid.
        let strip = CGRect(x: 0, y: 0, width: 512, height: 128)
        let black = CIImage(color: .black).cropped(to: strip)
        let row = CGRect(x: 0, y: 64, width: 512, height: 1)
        let cases: [(CGFloat, FinderQuality)] = [
            (800, .minimum), (1100, .reduced), (1280, .normal), (2048, .finalPhoto), (4096, .finalPhoto)
        ]
        for (shortSide, quality) in cases {
            var native: [Float] = [], boosted: [Float] = []
            for phase in 0..<8 {
                let x = 256 + phase
                let line = CIImage(color: .white).cropped(to: CGRect(x: x, y: 0, width: 1, height: 128))
                let layers = try film.exposeScene(line.composited(over: black), recipe: settings)
                let incident = rgb(layers, x: CGFloat(x), y: 64)[0]
                for clipped in [false, true] {
                    let result = try film.reflected(layers, stock: settings.stock, shortSide: shortSide,
                                                    quality: quality, clipped: clipped)
                    var pixels = [SIMD4<Float>](repeating: .zero, count: 512)
                    context.render(result, toBitmap: &pixels, rowBytes: 512 * MemoryLayout<SIMD4<Float>>.stride,
                                   bounds: row, format: .RGBAf, colorSpace: CameraColor.working)
                    let energy = pixels.reduce(Float(0)) { $0 + $1.x }
                    #expect(energy - pixels[x].x > 0.001)
                    if clipped {
                        boosted.append(energy)
                    } else {
                        #expect(abs(energy - incident) < 0.002)
                        native.append(energy)
                    }
                }
            }
            for values in [native, boosted] {
                let low = try #require(values.min())
                let high = try #require(values.max())
                #expect(high < low * 1.02)
            }
            #expect(boosted[0] > native[0] * 1.1)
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

    @Test func spectralLayersPreserveSceneLightThroughDevelopment() throws {
        // Independent spektrafilm taps at linear BT.2020 (0.35, 0.12, 0.05).
        // First triplet is layer exposure relative to white. The second is
        // the fully rendered result with spatial effects and grain disabled.
        let patches: [(FilmStock, SIMD3<Float>, SIMD3<Float>)] = [
            (.gold200, [0.42556, 0.09523, 0.05279], [0.29117, 0.06414, 0.01347]),
            (.ultramax400, [0.43171, 0.10117, 0.05295], [0.29361, 0.07842, 0.01913]),
            (.e100, [0.43189, 0.11397, 0.05294], [0.28382, 0.11203, 0.02803]),
            (.portra400, [0.40326, 0.09325, 0.05303], [0.28077, 0.06937, 0.01708]),
            (.ektar100, [0.42140, 0.09617, 0.05273], [0.27023, 0.05480, 0.01211]),
            (.c200, [0.39660, 0.10701, 0.05325], [0.32447, 0.06612, 0.01673]),
            (.fuji400, [0.43171, 0.10117, 0.05295], [0.30099, 0.06859, 0.01751]),
            (.xtra400, [0.38426, 0.10556, 0.05284], [0.32200, 0.05932, 0.01568]),
            (.provia100f, [0.43273, 0.12013, 0.05250], [0.32023, 0.12516, 0.03735]),
            (.cine50d, [0.42439, 0.10263, 0.05272], [0.25863, 0.08505, 0.01285]),
            (.cine400d, [0.43222, 0.10174, 0.05303], [0.25346, 0.07979, 0.01224]),
            (.cine800t, [0.35058, 0.09275, 0.04671], [0.22157, 0.07129, 0.01044])
        ]
        let rect = CGRect(x: 0, y: 0, width: 48, height: 32)
        func flat(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> CIImage {
            CIImage(color: CIColor(red: r, green: g, blue: b, alpha: 1, colorSpace: CameraColor.working)!).cropped(to: rect)
        }
        func read(_ image: CIImage) -> SIMD3<Float> { SIMD3(rgb(image, x: 20, y: 12)) }
        // The same direct pipeline taps after applying the published
        // neutral strips and the FUJIFILM 400 sensitivity and base.
        let registered: [(FilmStock, SIMD3<Float>, SIMD3<Float>)] = [
            (.gold200, [0.42556, 0.09523, 0.05279], [0.28867, 0.06199, 0.01343]),
            (.portra400, [0.40326, 0.09325, 0.05303], [0.28031, 0.06737, 0.01699]),
            (.fuji400, [0.54200, 0.10399, 0.05459], [0.32559, 0.05501, 0.01643]),
            (.c200, [0.39660, 0.10701, 0.05325], [0.32294, 0.06309, 0.01575]),
            (.xtra400, [0.38426, 0.10556, 0.05284], [0.31289, 0.05961, 0.01476])
        ]
        for (i, patch) in (patches + registered).enumerated() {
            let (stock, exposure, expected) = patch
            var request = recipe(stock)
            if i < patches.count { request.registration = nil }
            let response = try FilmStockResponse.response(for: request)
            guard case .spectral(let film) = response.development else {
                Issue.record("Missing V4 emulsion for \(stock)")
                continue
            }
            let light = try film.layerExposure(flat(0.35, 0.12, 0.05))
            let low = read(light) * 12
            let high = try read(film.layerExposure(flat(5.6, 1.92, 0.8))) * (12.0 / 16)
            let dyes = try film.develop(light, shortSide: 1, quality: .minimum, contextSpace: CameraColor.working)
            let print = try response.linearPrint(dyes, contextSpace: CameraColor.working)
            let rendered = try read(FilmLayers.displayLight(print, silver: false))
            for c in 0..<3 {
                #expect(abs(low[c] - exposure[c]) < 0.001, "\(stock): \(low) vs \(exposure)")
                #expect(abs(high[c] - low[c]) < 0.001, "Super-white \(stock): \(high) vs \(low)")
                #expect(abs(rendered[c] - expected[c]) < 0.004, "\(stock): \(rendered) vs \(expected)")
            }
            // A red record changes the neighbouring green record by
            // inhibition even with no optical halo. Slides invert the sign.
            let dark = flat(0.002, 0.015, 0.015)
            let edge = flat(0.05, 0.015, 0.015).cropped(to: CGRect(x: 0, y: 0, width: 20, height: 32))
                .composited(over: dark)
            let spatial = try read(film.develop(edge, shortSide: 1200, quality: .normal, contextSpace: CameraColor.working))
            let local = try read(film.develop(edge, shortSide: 1200, quality: .minimum, contextSpace: CameraColor.working))
            let slide = stock == .e100 || stock == .provia100f
            #expect(slide ? spatial.y > local.y + 0.0005 : spatial.y < local.y - 0.0005, "\(stock): \(spatial) \(local)")
        }
        let bright = try read(FilmLayers.displayLight(flat(2, 2, 2), silver: false))
        let white = try read(FilmLayers.displayLight(flat(1, 1, 1), silver: false))
        #expect(bright.y > white.y && bright.y <= 1)
        // Check the neutral-axis shortcut against the complete viewing
        // transform, including the toe and the bright end of silver paper.
        let luminance = SIMD3<Float>(CameraColor.rec2020ToXYZ.transpose[1])
        for value in [CGFloat(0.004), 0.018, 0.18, 0.56, 0.813] {
            let gray = flat(value, value, value)
            let full = try read(FilmLayers.displayLight(gray, silver: false))
            let silver = try read(FilmLayers.displayLight(gray, silver: true))
            #expect(silver.x == silver.y && silver.y == silver.z)
            #expect(abs(silver.x - (full * luminance).sum()) < 0.001)
        }
    }

    @Test func metamerProjectionFollowsLightWithoutMovingGrayOrApplyingGlassTwice() throws {
        let rect = CGRect(x: 0, y: 0, width: 48, height: 32)
        func flat(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> CIImage {
            CIImage(color: CIColor(red: r, green: g, blue: b, alpha: 1, colorSpace: CameraColor.working)!).cropped(to: rect)
        }
        func read(_ image: CIImage) -> SIMD3<Float> { SIMD3(rgb(image, x: 20, y: 12)) * 12 }
        var request = recipe(.gold200)
        // Archived V4 jobs have only the global metamer atlas.
        request.lightField = nil
        let response = try FilmStockResponse.response(for: request)
        guard case .spectral(let film) = response.development else {
            Issue.record("Missing spectral exposure")
            return
        }
        let patch = flat(0.35, 0.12, 0.05)
        // Offline float64 reference at opposite ends of the temperature
        // axis and on the two sides of the 4000 K banded-source mixture.
        let anchors: [(Float, Float, SIMD3<Float>)] = [
            (2856, 0, [0.41486, 0.08581, 0.04996]),
            (4000, 0, [0.42196, 0.08959, 0.05317]),
            (4000, 0.01, [0.41869, 0.08539, 0.05160]),
            (7500, 0.0032, [0.43454, 0.09593, 0.05522])
        ]
        for (kelvin, duv, expected) in anchors {
            request.spectralLight = FilmIllumination(kelvin: kelvin, duv: duv)
            let value = try read(film.exposeScene(patch, recipe: request))
            let high = try read(film.exposeScene(flat(5.6, 1.92, 0.8), recipe: request))
            let gray = try read(film.exposeScene(flat(0.18, 0.18, 0.18), recipe: request))
            for c in 0..<3 {
                #expect(abs(value[c] - expected[c]) < 0.0015, "\(kelvin) \(duv) \(value) vs \(expected)")
                #expect(abs(high[c] / 16 - value[c]) < 0.0005)
                #expect(abs(gray[c] - 0.18) < 0.0005)
            }
        }
        request.lightField = .uniform
        let target = FilmIllumination(kelvin: 2856, duv: 0)
        var two = FilmIllumination.daylight
        var one = two
        one.follow(target, elapsed: 0.1)
        two.follow(target, elapsed: 0.05)
        two.follow(target, elapsed: 0.05)
        #expect(two.position < FilmIllumination.daylight.position && two.position > target.position)
        #expect(abs(two.position - one.position) < 0.00001)
        request.spectralLight = two
        request.tint = 65
        request.pro = .init(filter: .blue80A, autoCorrectScan: true)
        let unattenuated = try read(film.exposeScene(patch, recipe: request))
        request.pro?.nd = .nd64
        let dimmed = try read(film.exposeScene(patch, recipe: request))
        let card = flat(0.18, 0.18, 0.18)
        let metered = try read(film.layerExposure(CameraColor.adaptedLight(card, recipe: request)))
        let real = try read(film.exposeScene(card, recipe: request))
        for c in 0..<3 {
            #expect(abs(unattenuated[c] - 64 * dimmed[c]) < 0.0005)
            #expect(abs(real[c] - metered[c]) < 0.00001)
        }
    }

    @Test func narrowLampResponseMovesWeakRecordsTowardSpectralIntegration() throws {
        // N Ohta cyan/yellow under LED-RGB1 and blue under D65. The target
        // is a direct spectral integral. The broad source needs a much
        // smaller red-record correction than the narrow emitter.
        let led = FilmIllumination(kelvin: 2840, duv: 0.004267)
        let day = FilmIllumination(kelvin: 6503, duv: 0.003212)
        let cases: [(FilmStock, FilmIllumination, SIMD3<Float>, Int, Float, Float)] = [
            (.e100, led, [0.026239, 0.230691, 0.356682], 0, 0.073746, 0.25),
            (.ektar100, led, [0.806622, 0.599144, 0.179218], 2, 0.066791, 0.25),
            (.e100, day, [0.046220, 0.049355, 0.281571], 0, 0.041404, 0.05)
        ]
        for (stock, lamp, colour, channel, target, improvement) in cases {
            var options = recipe(stock)
            options.spectralLight = lamp
            let response = try FilmStockResponse.response(for: options)
            guard case .spectral(let film) = response.development else {
                Issue.record("Missing spectral model")
                continue
            }
            func sample(_ gain: Float) throws -> Float {
                let v = colour * gain
                let source = CIImage(color: CIColor(red: CGFloat(v.x), green: CGFloat(v.y), blue: CGFloat(v.z),
                                                    alpha: 1, colorSpace: CameraColor.working)!)
                    .cropped(to: CGRect(x: 0, y: 0, width: 16, height: 16))
                return try rgb(film.exposeScene(source, recipe: options), x: 7, y: 7)[channel] * 12
            }
            let mixed = try sample(1)
            #expect(abs(try sample(8) / 8 - mixed) < 0.001)
            options.lightField = nil
            let previous = try sample(1)
            #expect(abs(log2(mixed / target)) < abs(log2(previous / target)) - improvement)
        }
    }

    @Test func mixedWhiteRetainsTheIncidentPowerOfBothLamps() throws {
        // The same 38% diffuser lit separately by LED-RGB1 and D65.
        // Both lights contribute equal Y to the global camera white.
        let warm = SIMD3<Float>(0.460251, 0.368212, 0.160784)
        let cool = SIMD3<Float>(0.299749, 0.391788, 0.599216)
        let n = FilmLightField.side * 2
        var values = (0..<(n * n)).map { $0 % n < n / 2 ? warm : cool }
        // A small white patch has the same illuminant as the right panel.
        // Its blue value exceeds diffuse white without being a blue lamp.
        for y in 14..<18 {
            for x in 44..<48 { values[y * n + x] = cool * 2.4 }
        }
        var tracker = FilmLightTracker()
        let map = tracker.measure(values, rotation: 0, kelvin: 4086, duv: -0.001985, now: 0)
        var options = recipe(.e100)
        options.spectralLight = FilmIllumination(kelvin: 4086, duv: -0.001985)
        options.lightField = map
        let restored = try JSONDecoder().decode(PhotoRecipe.self, from: JSONEncoder().encode(options))
        #expect(restored == options)
        let response = try FilmStockResponse.response(for: restored)
        guard case .spectral(let film) = response.development else {
            Issue.record("Missing spectral model")
            return
        }
        let pixels = values.map { SIMD4<Float>($0, 1) }
        let source = CIImage(bitmapData: pixels.withUnsafeBytes { Data($0) }, bytesPerRow: n * 16,
                             size: CGSize(width: n, height: n), format: .RGBAf, colorSpace: nil)
        let layers = try film.exposeScene(source, recipe: restored)
        let left = SIMD3<Float>(rgb(layers, x: 12, y: 30)) * 12
        let right = SIMD3<Float>(rgb(layers, x: 52, y: 30)) * 12
        let bright = SIMD3<Float>(rgb(layers, x: 45, y: 48)) * 12
        // E100 layer integrals with the common incident white as reference.
        let expected = SIMD3<Float>(0.537382, 0.337433, 0.116222)
        for c in 0..<3 {
            #expect(abs(left[c] - expected[c]) < 0.04)
            #expect(abs(left[c] + right[c] - 0.76) < 0.01)
            #expect(abs(bright[c] / 2.4 - right[c]) < 0.005)
        }
        // Average a fixed area of each side after the complete film and
        // print path. Grain has different pixel coverage at each tier.
        let frame = source.transformed(by: .init(scaleX: 30, y: 20))
        let renderer = FilmPhotoRenderer()
        let photo = try renderer.image(frame, recipe: restored, quality: .finalPhoto)
        func patch(_ image: CIImage, at x: CGFloat) -> [Float] {
            let region = CGRect(x: (x - 0.06) * image.extent.width, y: 0.44 * image.extent.height,
                                width: 0.12 * image.extent.width, height: 0.12 * image.extent.height)
            let average = image.applyingFilter("CIAreaAverage", parameters: [kCIInputExtentKey: CIVector(cgRect: region)])
            return rgb(average, x: 0, y: 0)
        }
        for tier in [FinderQuality.normal, .reduced, .minimum] {
            let finder = try renderer.finderImage(frame, recipe: options, quality: tier)
            for x in [CGFloat(0.25), 0.75] {
                #expect(zip(patch(finder, at: x), patch(photo, at: x)).allSatisfy { abs($0 - $1) < 0.01 })
            }
        }
        let wall = [SIMD3<Float>](repeating: [0.65, 0.08, 0.04], count: n * n)
        let flat = tracker.measure(wall, rotation: 0, kelvin: 4086, duv: -0.001985, now: 0.2)
        #expect(flat == .uniform)
    }

    @Test func spatialLightFollowsTheUnmirroredGateAndRejectsDisplacedSources() throws {
        let n = FilmLightField.side
        let lamp = SIMD3<Float>(0.96, 0.16, 0.10)
        var values = [SIMD3<Float>]()
        for y in 0..<(2 * n) {
            for x in 0..<(2 * n) {
                let wall: SIMD3<Float> = x < n ? [0.40, 0.26, 0.12] : [0.17, 0.26, 0.39]
                values.append(x / 2 == 10 && y / 2 == 12 ? lamp : wall)
            }
        }
        var tracker = FilmLightTracker()
        let field = tracker.measure(values, rotation: 0, kelvin: 4800, duv: 0, now: 1)
        let vertical = tracker.measure(values, rotation: 90, kelvin: 4800, duv: 0, now: 2)
        let controls = [UInt8](field.pixels)
        try #require(controls.count == n * n * 8)
        #expect(controls[4 * (12 * n + 10) + 3] > 120)
        #expect(controls[4 * (12 * n + 5) + 3] == 0)
        #expect(controls[4 * (15 * n + 5)] < controls[4 * (15 * n + 26)])
        #expect(vertical.pixels[4 * (10 * n + 19) + 3] > 120)
        var options = recipe(.gold200)
        options.aspect = .square
        options.cropZoom = 2
        options.lightField = field.framed(size: CGSize(width: 640, height: 640), recipe: options)
        let restored = try JSONDecoder().decode(PhotoRecipe.self, from: JSONEncoder().encode(options))
        #expect(restored.lightField == options.lightField)
        let response = try FilmStockResponse.response(for: restored)
        guard case .spectral(let film) = response.development else {
            Issue.record("Missing spectral model")
            return
        }
        let gate = CGRect(x: 7, y: 5, width: 16, height: 16)
        let source = CIImage(color: CIColor(red: CGFloat(lamp.x), green: CGFloat(lamp.y), blue: CGFloat(lamp.z),
                                            alpha: 1, colorSpace: CameraColor.working)!).cropped(to: gate)
        let light = try film.exposeScene(source, recipe: restored, gate: gate)
        let lit = rgb(light, x: 9, y: 16)
        let other = rgb(light, x: 20, y: 16)
        #expect(zip(lit, other).contains { abs($0 - $1) > 0.0001 })
        // A manual exposure correction changes the finder, but the guide
        // was sampled before it. Do not mistake this for a displaced lamp.
        var brighter = options
        brighter.lightField = field.framed(size: CGSize(width: 640, height: 640), recipe: options, previewCorrection: 4)
        let adjusted = source.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: 4])
        let high = try film.exposeScene(adjusted, recipe: brighter, gate: gate)
        #expect(zip(lit, rgb(high, x: 9, y: 16)).allSatisfy { abs($0 - $1 / 16) < 0.00005 })
        // A stationary lamp may be several stops brighter in the RAW even
        // after the midtones have been matched. The saved guide is SDR.
        var raw = restored
        raw.signal = .proRAW
        let highlight = try film.exposeScene(adjusted, recipe: raw, gate: gate)
        #expect(zip(lit, rgb(highlight, x: 9, y: 16)).allSatisfy { abs($0 - $1 / 16) < 0.00005 })
        let dark = source.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: -4])
        let dimmed = try film.exposeScene(dark, recipe: raw, gate: gate)
        raw.lightField = .uniform
        let unlit = try film.exposeScene(dark, recipe: raw, gate: gate)
        #expect(zip(rgb(dimmed, x: 9, y: 16), rgb(unlit, x: 9, y: 16)).allSatisfy { abs($0 - $1) < 0.00001 })
        options.mirror = true
        let flip = try film.exposeScene(source, recipe: options, gate: gate)
        #expect(zip(lit, rgb(flip, x: 20, y: 16)).allSatisfy { abs($0 - $1) < 0.00005 })
        let changed = CIImage(color: CIColor(red: 0.02, green: 0.16, blue: 0.9, alpha: 1,
                                             colorSpace: CameraColor.working)!).cropped(to: gate)
        let displaced = try rgb(film.exposeScene(changed, recipe: restored, gate: gate), x: 9, y: 16)
        options.lightField = .uniform
        let plain = try rgb(film.exposeScene(changed, recipe: options, gate: gate), x: 9, y: 16)
        #expect(zip(displaced, plain).allSatisfy { abs($0 - $1) < 0.00005 })
    }

    @Test func goldNegativeKeepsDyesSeparateFromThePaper() throws {
        var request = recipe()
        request.process = .densityGrain
        let response = try FilmStockResponse.response(for: request)
        guard case .negative(let film) = response.development else {
            Issue.record("V3 GOLD 200 must retain the archived layer and print tables")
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
        var request = recipe()
        request.process = .densityGrain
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
                saved.process = .densityGrain
                let current = try FilmStockResponse.response(for: saved)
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

        // V3 projects Y. V4 exposes the panchromatic record using the
        // spectral sensitivity, so these equal-Y stimuli must separate.
        func silver(_ red: CGFloat, _ green: CGFloat, process: PhotoRecipe.Process = .densityGrain) throws -> [Float] {
            let patch = CIImage(color: CIColor(red: red, green: green, blue: 0, alpha: 1,
                                               colorSpace: CameraColor.working)!).cropped(to: raw.extent)
            var options = recipe(.triX400)
            options.process = process
            let print = try renderer.image(patch, recipe: options, quality: .finalPhoto)
            return rgb(print, x: 80, y: 90)
        }
        let redSilver = try silver(0.3, 0)
        let greenSilver = try silver(0, 0.3 * 0.262700212 / 0.677998072)
        #expect(zip(redSilver, greenSilver).allSatisfy { abs($0 - $1) < 0.0005 }, "\(redSilver) vs \(greenSilver)")
        let redV4 = try silver(0.3, 0, process: .spectral)
        let greenV4 = try silver(0, 0.3 * 0.262700212 / 0.677998072, process: .spectral)
        #expect(redV4[0] > greenV4[0] + 0.01)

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
            // Neutral cards bypass the metamer correction. Exercise a coloured
            // surface between temperature planes with the same frozen prior.
            var lit = request
            lit.spectralLight = FilmIllumination(kelvin: 4480, duv: 0.005)
            let colour = CIImage(color: CIColor(red: 0.28, green: 0.16, blue: 0.12, alpha: 1,
                                                 colorSpace: CameraColor.working)!).cropped(to: flat.extent)
            let litFinder = try renderer.finderImage(colour, recipe: lit, quality: quality)
            let litPrint = try renderer.image(colour, recipe: lit, quality: .finalPhoto)
            expectMatchingGrain(litFinder, litPrint, x: 48, bin: bin, context: half,
                                space: CameraColor.working, label: "\(stock) \(quality) coloured surface")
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
        // On its side the phone keeps the picture in place, and the histogram
        // on the same film edge, which now runs below the photo.
        for screen in [CGSize(width: 375, height: 612), phone, CGSize(width: 440, height: 744)] {
            for aspect in PhotoAspect.allCases {
                for edges in [FilmEdgePosition.automatic, .leftRight, nil] {
                    let fitted = CameraGate(in: CGSize(width: screen.height - reserve, height: screen.width),
                                            aspect: aspect, portrait: false, edges: edges)
                    let place = CameraPlacement(picture: fitted.outer.width, in: screen.height, shutterBelow: true)
                    let space = CGSize(width: screen.height - place.top - place.bottom, height: screen.width)
                    let gate = CameraGate(in: space, aspect: aspect, portrait: false, edges: edges)
                    let histogram = CameraHistogramPlacement(sideways: gate, outside: place.top, in: space)
                    let photo = gate.image.insetBy(dx: 0.01, dy: 0.01)
                    // Only an unframed 3:2 or 4:3 photo leaves no room below or beside it.
                    // The histogram then takes a slim strip of its lower edge.
                    let clear = edges != nil || (aspect != .classic && aspect != .standard)
                    #expect(histogram.coversEdge == clear && histogram.frame.intersects(photo) != clear)
                    #expect(clear || (histogram.axis == .horizontal && histogram.frame.height == 44))
                    #expect(histogram.frame.minX >= -place.top && max(histogram.frame.width, histogram.frame.height) > 200)
                    if histogram.axis == .horizontal { #expect(histogram.frame.maxY == screen.width) }
                    guard edges == .automatic else { continue }
                    let upright = CameraGate(in: screen, aspect: aspect, portrait: true, edges: edges, controlsHeight: reserve)
                    let top = CameraPlacement(picture: upright.outer.height, in: screen.height, shutterBelow: true).top
                    let portrait = CameraHistogramPlacement(gate: upright, top: top, in: screen, shutterBelow: true,
                                                            dialsHeight: reserve).frame
                    #expect(histogram.axis == .horizontal && histogram.frame.width == portrait.height)
                    #expect(abs(place.top + histogram.frame.midX - portrait.midY) < 1)
                    #expect(abs(histogram.frame.height - portrait.width) < 8)
                }
            }
        }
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
        #expect(initial.compensateReciprocity)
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
        initial.compensateReciprocity = false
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
        #expect(!again.compensateReciprocity)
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

    @Test(arguments: [false, true])
    func originalIsDurableWhileTheExposureMatchIsStillRunning(blockUpdate: Bool) async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        let files = FileManager.default
        defer { try? files.removeItem(at: folder) }
        let library = CameraAlbumProbe()
        let queue = CameraDelivery(root: folder, library: library)
        await queue.activate()
        queue.suspend()
        let data = try jpeg()
        let request = recipe()
        let measured = try CameraExposureReference(image: input(), recipe: request, context: context)
        let archive = CameraPhotoArchive(root: folder)
        let manifest = folder.appending(path: "rolls.json")
        let recovery = folder.appending(path: "rolls-recovery.json")
        let gate = AsyncStream.makeStream(of: Void.self)
        defer { gate.continuation.finish() }
        try #require(queue.beginCapture())
        let capture = Task {
            try await queue.accept(data, recipe: request, date: Date()) {
                var probe = gate.stream.makeAsyncIterator()
                _ = await probe.next()
                return (measured, nil)
            }
        }
        // Hold the optional probe open. The next shutter must already be
        // usable, but the print worker cannot consume an unfinished recipe.
        try await waitFor { !queue.reserving }
        try #require(queue.canAccept && queue.busy && queue.pending.count == 1)
        let accepted = try await capture.value
        let snapshot = try JSONDecoder().decode(CameraPhotoArchive.Journal.self, from: Data(contentsOf: manifest))
        let staged = try #require(snapshot.pending.first)
        #expect(accepted == staged && queue.pending == [staged])
        #expect(try await archive.originalData(staged) == data)
        await queue.activate()
        #expect(queue.activeJob == nil && library.attempts == 0)
        queue.suspend()
        if blockUpdate {
            // A full volume after the original write must not create a second
            // pending job or an in-memory copy waiting for another number.
            try files.removeItem(at: recovery)
            try files.createDirectory(at: recovery, withIntermediateDirectories: false)
        }
        gate.continuation.finish()
        try await waitFor { !queue.busy }
        let shot = try #require(queue.pending.first)
        if blockUpdate { try files.removeItem(at: recovery) }
        let recovered = try await archive.open()
        #expect(recovered.pending == [shot] && shot.id == staged.id && queue.pending == [shot])
        #expect(shot.recipe.finderLight == (blockUpdate ? nil : measured))
        #expect(try await archive.originalData(shot) == data)
        #expect(queue.position(.gold200).frame == 2 && queue.canAccept && !queue.waitingForStorage)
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
        #expect(restored.album.map(\.look) == [.stock(.cine50d), .stock(.gold200)])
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
        let inventory = folder.appending(path: "prints-v1.json")
        #expect(try Set(files.contentsOfDirectory(atPath: folder.path)) == Set(retry.map(\.lastPathComponent) + [inventory.lastPathComponent]))

        // Simulate an interrupted retry. One valid member cannot vouch for
        // a truncated pair, and a partial inventory cannot authorize reuse.
        let damaged = Data([0x01, 0x02])
        try damaged.write(to: retry[1])
        let rebuilt = try await CameraPhotoProcessor().render(shot, source: source)
        #expect(rebuilt.count == 3 && rebuilt.last == source)
        #expect(CIImage(contentsOf: rebuilt[1])?.extent == plain.extent)
        try damaged.write(to: inventory)
        try files.removeItem(at: rebuilt[0])
        let recovered = try await CameraPhotoProcessor().render(shot, source: source)
        #expect(CIImage(contentsOf: recovered[0])?.extent == framed.extent)
        #expect(try Data(contentsOf: source) == original)
    }

    @Test func fourSaveCombinationsCommitOnlyOnceEachAndKeepOriginalBytes() async throws {
        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = CameraAlbumProbe()
        library.beforeAcknowledgement = {
            // ImageIO review work must not delay the Photos request or leave a
            // visible review while the transaction is still unconfirmed.
            let bytes = try Data(contentsOf: folder.appending(path: "rolls.json"))
            let journal = try JSONDecoder().decode(CameraPhotoArchive.Journal.self, from: bytes)
            let id = try #require(journal.submitted.first)
            let shot = try #require(journal.pending.first { $0.id == id })
            #expect(shot.recipe.finderLight != nil)
            let directory = folder.appending(path: id.uuidString)
            #expect(!FileManager.default.fileExists(atPath: CameraAlbumPhoto.staged(in: directory, originalOnly: false).path))
        }
        let background = CameraBackgroundProbe()
        let queue = CameraDelivery(root: folder, library: library, background: background)
        await queue.activate()
        let data = try jpeg()
        let capture = CameraCapture(data: data, meter: CameraMeter(), finder: input())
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
            try await queue.accept(data, recipe: request, date: Date()) { [request] in
                await FilmPhotoRenderer.captureReference(capture, recipe: request)
            }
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
        // Backdate the actual complete output. A new processor must submit
        // the same file, not re-encode identical content under the same name.
        let directory = folder.appending(path: shot.id.uuidString)
        let output = try #require(FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .first { $0.deletingPathExtension().lastPathComponent == shot.printName })
        let timestamp = Date(timeIntervalSince1970: 1_600_000_000)
        try FileManager.default.setAttributes([.modificationDate: timestamp], ofItemAtPath: output.path)
        library.beforeAcknowledgement = {
            let attributes = try FileManager.default.attributesOfItem(atPath: output.path)
            #expect(attributes[.modificationDate] as? Date == timestamp)
        }
        library.failure = nil
        let restored = CameraDelivery(root: folder, library: library)
        await restored.loadAlbum()
        await restored.activate()
        // As soon as saving progress disappears, an open album must already
        // show the photo. Don't wait for the processor's cache cleanup first.
        try await waitFor { restored.pending.isEmpty }
        #expect(restored.album == [CameraAlbumPhoto(shot)])
        try await waitFor { !restored.busy }
        #expect(library.batches.count == 1)
        #expect(restored.position(.gold200).frame == 2)
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent(shot.id.uuidString).path))
    }

    @Test func permissionChangeDuringABurstDoesNotReopenAnAcknowledgedShot() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = CameraPhotoArchive(root: root)
        _ = try await archive.open()
        let bytes = try jpeg()
        let first = try await archive.enqueue(bytes, recipe: recipe(), date: Date())
        let second = try await archive.enqueue(bytes, recipe: recipe(), date: first.date.addingTimeInterval(1))
        let library = CameraAlbumProbe()
        library.beforeAcknowledgement = { [weak library] in library?.allowed = false }
        let queue = CameraDelivery(root: root, library: library)
        await queue.loadAlbum()
        await queue.activate()
        try await waitFor { !queue.busy && queue.firstIssue?.issue == .permission }
        #expect(queue.album == [CameraAlbumPhoto(first)])
        #expect(queue.pending == [second] && library.attempts == 1)
        library.beforeAcknowledgement = nil
        library.allowed = true
        await queue.activate()
        try await waitFor { !queue.busy && queue.pending.isEmpty }
        #expect(library.attempts == 2 && queue.album == [CameraAlbumPhoto(second), CameraAlbumPhoto(first)])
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
        #expect(shot.recipe.process == .spectral)
        #expect(shot.recipe.usesDataSheet)
        legacyRecipe.removeValue(forKey: "registration")
        let previous = try JSONDecoder().decode(PhotoRecipe.self, from: JSONSerialization.data(withJSONObject: legacyRecipe))
        #expect(!previous.usesDataSheet)
        let registered = try FilmStockResponse.response(for: shot.recipe)
        let archived = try FilmStockResponse.response(for: previous)
        #expect(registered !== archived)
        legacyRecipe.removeValue(forKey: "lightField")
        let global = try JSONDecoder().decode(PhotoRecipe.self, from: JSONSerialization.data(withJSONObject: legacyRecipe))
        #expect(global.lightField == nil && global.spectralLight == .daylight)
        legacyRecipe.removeValue(forKey: "spectralLight")
        let originalV4 = try JSONDecoder().decode(PhotoRecipe.self, from: JSONSerialization.data(withJSONObject: legacyRecipe))
        #expect(originalV4.process == .spectral && originalV4.spectralLight == nil)
        let response = try FilmStockResponse.response(for: originalV4)
        if case .spectral(let film) = response.development {
            let patch = input()
            let previous = try rgb(film.layerExposure(patch), x: 80, y: 90)
            let replay = try rgb(film.exposeScene(patch, recipe: originalV4), x: 80, y: 90)
            #expect(previous == replay)
        } else {
            Issue.record("Original V4 recipe lost its layer response")
        }
        legacyRecipe["process"] = 3
        let v3 = try JSONDecoder().decode(PhotoRecipe.self, from: JSONSerialization.data(withJSONObject: legacyRecipe))
        #expect(v3.process == .densityGrain && v3.whitePoint == nil)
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
        let other = try await archive.enqueue(try jpeg(), recipe: recipe(), date: Date())
        let source = archive.original(other)
        _ = try await CameraPhotoProcessor().render(other, source: source)
        try await archive.submitting(other.id, true)
        // The app stopped after recording the Photos success, before ImageIO
        // could create its local copy. Only the complete encoded print remains.
        try files.moveItem(at: source.deletingLastPathComponent(), to: folder.appending(path: "delivered-" + other.id.uuidString))
        // Block only the ledger rewrite, after the receipt rename has succeeded.
        let recovery = folder.appendingPathComponent("rolls-recovery.json")
        try files.removeItem(at: recovery)
        try files.createDirectory(at: recovery, withIntermediateDirectories: false)
        await #expect(throws: (any Error).self) { try await archive.finish(shot) }
        try files.removeItem(at: recovery)
        let library = CameraAlbumProbe()
        let resumed = CameraDelivery(root: folder, library: library)
        await resumed.activate()
        await resumed.loadAlbum()
        #expect(resumed.ready && resumed.pending.isEmpty && resumed.firstIssue == nil)
        #expect(resumed.position(.gold200).frame == 3 && library.batches.isEmpty)
        #expect(resumed.album == [CameraAlbumPhoto(other)])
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

    @Test(arguments: [false, true])
    func removedReviewStaysRemovedDuringCleanup(relaunch: Bool) async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        let files = FileManager.default
        defer { try? files.removeItem(at: folder) }
        let recovery = folder.appending(path: "rolls-recovery.json")
        let library = CameraAlbumProbe()
        library.beforeAcknowledgement = {
            try files.removeItem(at: recovery)
            try files.createDirectory(at: recovery, withIntermediateDirectories: false)
        }
        let queue = CameraDelivery(root: folder, library: library, retryDelays: [])
        await queue.activate()
        try #require(queue.beginCapture())
        let shot = try await queue.accept(try jpeg(), recipe: recipe(), date: .now)
        try await waitFor { !queue.busy && queue.issue(for: shot) == .cleanup }
        // Opening the album now sees the published JPEG even though the
        // failed index write left its full-size print in the receipt.
        await queue.loadAlbum()
        let photo = try #require(queue.album.first)
        try await queue.removeReview(photo)
        try #require(!files.fileExists(atPath: photo.url(in: folder).path))
        try files.removeItem(at: recovery)
        let resumed: CameraDelivery
        if relaunch {
            queue.suspend()
            resumed = CameraDelivery(root: folder, library: library, retryDelays: [])
            await resumed.activate()
            await resumed.loadAlbum()
        } else {
            resumed = queue
            await resumed.resolve(shot.id)
        }
        #expect(resumed.ready && resumed.pending.isEmpty && resumed.album.isEmpty)
        #expect(!files.fileExists(atPath: photo.url(in: folder).path))
        #expect(library.attempts == 1 && resumed.position(.gold200).frame == 2)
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
            queue.beginReview(first.id)
            queue.beginReview(first.id)
        }
        library.allowed = true
        library.failOnce = true
        await queue.activate()
        if permissionFirst {
            // Transient failures are hidden until the retry timer fires.
            // Keep the controls stable until both windows leave this row.
            try await waitFor { queue.issue(for: first) == .failed && !queue.busy }
            queue.endReview(first.id)
            #expect(queue.issue(for: first) == .failed && library.attempts == 1)
            queue.endReview(first.id)
        }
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
    @Test(arguments: [CameraSignal.proRAW, .bayerRAW])
    func rawSceneGainKeepsStopSpacingAndSuperWhitesAfterReplay(signal: CameraSignal) async throws {
        func strip(_ levels: [CGFloat]) -> CIImage {
            var image = CIImage.empty()
            for (i, y) in levels.enumerated() {
                let color = CIColor(red: y, green: y, blue: y, alpha: 1, colorSpace: CameraColor.working)!
                let rect = CGRect(x: i * 128, y: 0, width: 128, height: 512)
                image = CIImage(color: color).cropped(to: rect).composited(over: image)
            }
            return image
        }
        // Two stops of exposure difference, compressed video contrast, and
        // a blown-out video lamp. The last RAW patch is still well below clip.
        let still = strip([0.0225, 0.045, 0.09, 0.54])
        let preview = strip([0.110803, 0.18, 0.292411, 1])
        let data = CameraFixture.dng(still, bayer: signal == .bayerRAW, portrait: false)
        var request = recipe()
        request.aspect = .square
        request.signal = signal
        var capture = CameraCapture(data: data, meter: CameraMeter(), finder: preview)
        request.finderLight = await FilmPhotoRenderer.captureReference(capture, recipe: request).exposure
        let replay = try JSONDecoder().decode(PhotoRecipe.self, from: JSONEncoder().encode(request))
        let ev = try #require(replay.finderLight?.linearEV)
        #expect(abs(ev - 2) < 0.12)
        let file = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".dng")
        try data.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let image = try #require(CameraColor.source(file, signal: signal, linearEV: ev))
        let values = [64, 192, 320, 448].map { rgb(image, x: CGFloat($0), y: 256)[1] }
        #expect(abs(log2(values[2] / values[0]) - 2) < 0.07)
        #expect(abs(values[1] - 0.18) < 0.012)
        #expect(values[3] > 2)
        capture.previewCorrection = -1
        let dim = await FilmPhotoRenderer.captureReference(capture, recipe: request).exposure
        #expect(abs(try #require(dim?.linearEV) - ev + 1) < 0.001)
        capture.turn = .init(before: 0.18, after: 0.292411, observed: 0.7)
        capture.previewCorrection = 0.3
        let settled = await FilmPhotoRenderer.captureReference(capture, recipe: request).exposure
        #expect(abs(try #require(settled?.linearEV) - ev) < 0.01)
        // A missed or clipped finder still uses the DNG's native exposure,
        // with the new zero-shadow-bias decode. Never reuse a previous EV.
        capture.finder = nil
        let native = await FilmPhotoRenderer.captureReference(capture, recipe: request)
        #expect(native.exposure?.linearEV == 0 && native.observer == nil)
        let filter = try #require(CIRAWFilter(imageData: data, identifierHint: nil))
        let correct = CameraObserver.Context(model: "fixture", lens: "wide", system: "test",
                                             decoder: filter.decoderVersion.rawValue, front: false, speed: true,
                                             signal: signal, width: 512, height: 512)
        let entry = CameraObserver.Entry(capture: correct, id: UUID(), stocks: [.gold200])
        let incompatible = await FilmPhotoRenderer.captureReference(capture, recipe: request, observers: [entry])
        #expect(incompatible.observer == nil)
        capture.speedPriority = true
        let qualified = await FilmPhotoRenderer.captureReference(capture, recipe: request, observers: [entry])
        request.observer = qualified.observer
        #expect(request.observerID == entry.id)
        request.stock = .e100
        #expect(request.observerID == nil)
    }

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
        let shot: CameraShot
        do {
            let sensor = input(width: 8064, height: 6048)
                .applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: -2])
            let capture = CameraCapture(data: CameraFixture.dng(sensor, bayer: false, portrait: false),
                                        meter: CameraMeter(), finder: input())
            request.finderLight = await FilmPhotoRenderer.captureReference(capture, recipe: request).exposure
            let ev = try #require(request.finderLight?.linearEV)
            #expect(abs(ev - 2) < 0.12)
            shot = try await archive.enqueue(capture.data, recipe: request, date: Date())
        }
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
        try await archive.submitting(shot.id, true)
        let published = try #require(try await archive.finish(shot))
        let reader = CameraAlbumReader(root: folder)
        let review = try #require(await reader.image(published, longEdge: 2048))
        #expect(max(review.width, review.height) == 2048)
        let proof = CIImage(cgImage: review)
        let left = rgb(proof, x: proof.extent.width * 0.25, y: proof.extent.midY)
        let right = rgb(proof, x: proof.extent.width * 0.75, y: proof.extent.midY)
        #expect(left[0] > left[2] && right[2] > right[0])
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
            let image = try #require(previews.images[preferences.look])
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
        try await waitFor { model.canShoot && model.setup?.signal == .proRAW && !queue.busy }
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

    @Test func filmReciprocityUsesTheSameCurveForExposureAndCompensation() throws {
        let triX = FilmReciprocity(stock: .triX400)
        #expect(abs(log2(0.0001 / triX.effective(0.0001)) - 0.5) < 1e-9)
        #expect(triX.effective(0.001) == 0.001)
        #expect(abs(triX.corrected(1) - 2) < 1e-9)
        #expect(abs(triX.effective(50) - 10) < 1e-9)
        #expect(triX.effective(0.1) == 0.1)
        let c200 = FilmReciprocity(stock: .c200)
        #expect(abs(log2(4 / c200.effective(4)) - 1.0 / 3) < 1e-9)
        let fuji = FilmReciprocity(stock: .fuji400)
        #expect(fuji.effective(2) == 2)
        #expect(abs(log2(16 / fuji.effective(16)) - 2.0 / 3) < 1e-9)
        #expect(FilmReciprocity(stock: .provia100f).effective(30) == 30)
        #expect(FilmReciprocity(stock: .e100).effective(10) == 10)
        for stock in FilmStock.allCases {
            let curve = FilmReciprocity(stock: stock)
            for time in [0.00001, 0.0001, 0.0005, 0.01, 0.5, 1, 2, 5, 12, 30.0] {
                #expect(abs(curve.corrected(curve.effective(time)) - time) < 1e-7)
            }
        }

        // Two stops of simulated iris loss cancel a fourfold extension of
        // sensor time. TRI-X still loses one stop at two seconds.
        var request = recipe(.triX400)
        request.pro = .init(filter: .clear, autoCorrectScan: false)
        let renderer = FilmPhotoRenderer()
        let gray = try renderer.middleGrayOffset(recipe: request)
        let light = CameraColor.filmInput(input(), recipe: request)
        let before = rgb(CameraColor.adaptedLight(light, recipe: request), x: 40, y: 40)
        request.filmExposure = FilmExposure(seconds: 2, sensorSeconds: 0.5, aperture: 4, native: 2, stock: .triX400)
        let replay = try JSONDecoder().decode(PhotoRecipe.self, from: JSONEncoder().encode(request))
        let after = rgb(CameraColor.adaptedLight(light, recipe: replay), x: 40, y: 40)
        #expect(abs(before[0] / after[0] - 2) < 0.001)
        #expect(abs(try renderer.middleGrayOffset(recipe: replay) - gray - 1) < 0.001)
    }

    @Test func clippedRegionalMeterDoesNotChaseAnUnreachableGray() async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        let suite = "camera.priority.clip." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        let delivery = CameraDelivery(root: folder, library: CameraAlbumProbe())
        await delivery.activate()
        let prefs = CameraPreferences(defaults: defaults)
        prefs.stock = .provia100f
        prefs.metering = .average
        let white = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 160, height: 240))
        let camera = FilmCameraModel(preferences: prefs, delivery: delivery,
                                     hardware: CameraFixture(scene: white, supportsExposurePoint: false))
        camera.start()
        defer { camera.stop() }
        try await waitFor { camera.canShoot }
        let native = try #require(camera.setup?.lensAperture)
        camera.setManual(true)
        // The fixture has a white 8-bit patch even when its separate finder
        // correction is negative. Neither priority may keep increasing exposure.
        camera.setMeter { $0.iso = 100; $0.seconds = 0.004; $0.nd = .nd16; $0.program = .aperture }
        try await waitFor { camera.canShoot }
        #expect(camera.controls.manual?.seconds == 0.004 && (camera.exposureLimit ?? 0) < -2)
        camera.setMeter { $0.program = .shutter; $0.aperture = native * 2; $0.seconds = 0.032 }
        try await waitFor { camera.canShoot }
        #expect(camera.controls.manual?.aperture == native * 2 && (camera.exposureLimit ?? 0) < -1)
        // A positive error still admits a useful correction away from white.
        camera.setMeter { $0.program = .aperture; $0.nd = .clear; $0.aperture = native; $0.seconds = 0.008 }
        try await waitFor { camera.canShoot }
        #expect((camera.applied?.seconds ?? 1) < 0.004 && camera.exposureLimit == nil)
        // Without a native point, a Smart tap must still use the white
        // patch instead of the fixture's scene-wide system reading.
        camera.selectMetering(.smart)
        try await waitFor { camera.canShoot && (camera.applied?.seconds ?? 0) > 0.004 }
        camera.setMeter { $0.focus = 0.5 }
        camera.focus(CGPoint(x: 0.25, y: 0.7), lock: false)
        try await waitFor { camera.canShoot && (camera.applied?.seconds ?? 1) < 0.004 }
        #expect(camera.controls.manual?.focus == 0.5)
    }

    @Test func hardwareZoomNeverFreezesAnOldLightingField() async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        let suite = "camera.field.zoom." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        let delivery = CameraDelivery(root: folder, library: CameraAlbumProbe())
        await delivery.activate()
        let prefs = CameraPreferences(defaults: defaults)
        prefs.format = .photo
        prefs.aspect = .square
        let dark = CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: 320, height: 480))
        let red = CIColor(red: 1, green: 0, blue: 0, alpha: 1, colorSpace: CameraColor.display)!
        let lamp = CIImage(color: red).cropped(to: CGRect(x: 100, y: 180, width: 20, height: 30))
        let hardware = CameraFixture(scene: lamp.composited(over: dark))
        let camera = FilmCameraModel(preferences: prefs, delivery: delivery, hardware: hardware)
        camera.start()
        defer { camera.stop() }
        try await waitFor { camera.canShoot && camera.feed.frame?.lightField?.pixels.isEmpty == false }
        try #require(camera.setup?.cropsInRenderer == false)
        delivery.suspend()
        // Take the shot in the same main-actor turn as the zoom command.
        camera.setZoom(2)
        #expect(camera.canShoot && camera.comparisonSample() == nil)
        camera.takePhoto()
        try await waitFor { !camera.shooting && delivery.pending.count == 1 }
        #expect(delivery.pending[0].recipe.lightField == .uniform)
        try await waitFor { camera.feed.frame?.hardwareZoom == 2 && camera.canShoot }
        let field = try #require(camera.feed.frame?.lightField)
        #expect(!field.pixels.isEmpty)
        camera.takePhoto()
        try await waitFor { !camera.shooting && !delivery.busy && delivery.pending.count == 2 }
        #expect(delivery.pending[1].recipe.lightField == field)
    }

    @Test func priorityModesHoldTheChosenAxisAndReportLimits() async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        let suite = "camera.priority." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        let delivery = CameraDelivery(root: folder, library: CameraAlbumProbe())
        await delivery.activate()
        let prefs = CameraPreferences(defaults: defaults)
        prefs.showHistogram = false
        let camera = FilmCameraModel(preferences: prefs, delivery: delivery, hardware: CameraFixture())
        camera.start()
        defer { camera.stop() }
        try await waitFor { camera.canShoot && camera.feed.image != nil }
        camera.setManual(true)
        camera.setMeter { $0.iso = 100; $0.seconds = 1 / 4000 }
        try await waitFor { camera.sample?.confirmedManual == camera.controls.manual }
        camera.setMeter { $0.program = .aperture }
        #expect(!camera.canShoot)
        camera.takePhoto()
        #expect(!camera.shooting && !delivery.reserving)
        try await waitFor { camera.canShoot }
        #expect(camera.sample?.confirmedManual == camera.controls.manual)
        #expect((camera.applied?.seconds ?? 0) > 1.0 / 500)
        let target = CGPoint(x: 0.2, y: 0.7)
        camera.focus(target, lock: false)
        let av = camera.controls.metering
        #expect(av != .smart(CameraMeteringTarget.center) && !camera.canShoot)
        try await waitFor { camera.canShoot && camera.sample?.metering == av }
        camera.setMeter { $0.program = .manual }
        camera.focus(target, lock: false)
        #expect(camera.controls.metering == .smart(CameraMeteringTarget.center))
        camera.setMeter { $0.iso = 100; $0.seconds = 1 / 125 }
        camera.setMeter { $0.program = .aperture }
        let native = try #require(camera.setup?.lensAperture)
        #expect(camera.controls.manual?.aperture == native)
        camera.setMeter { $0.iso = 200 }
        #expect(abs((camera.controls.manual?.seconds ?? 0) - 1.0 / 250) < 1e-9)
        camera.setMeter { $0.nd = .nd2 }
        #expect(abs((camera.controls.manual?.seconds ?? 0) - 1.0 / 125) < 1e-9)
        camera.setMeter { $0.nd = .clear }
        camera.setBias(1)
        #expect(abs((camera.controls.manual?.seconds ?? 0) - 1.0 / 125) < 1e-9)
        camera.setBias(0)
        camera.setMeter { $0.aperture = native * 2 }
        #expect(abs((camera.controls.manual?.seconds ?? 0) - 0.016) < 1e-9)
        camera.setMeter { $0.program = .shutter }
        camera.setMeter { $0.seconds = 0.064 }
        #expect(abs((camera.controls.manual?.aperture ?? 0) - native * 4) < 1e-9)
        #expect(camera.controls.manual?.iso == 200)
        camera.focus(CGPoint(x: 0.8, y: 0.3), lock: false)
        let tv = camera.controls.metering
        #expect(tv != av && tv != .smart(CameraMeteringTarget.center))
        try await waitFor { camera.canShoot && camera.sample?.metering == tv }
        camera.selectMetering(.spot)
        camera.focus(CGPoint(x: 0.2, y: 0.7), lock: false)
        try await waitFor { (camera.controls.manual?.aperture ?? 22) < native * 3.5 }
        let dim = try #require(camera.controls.manual?.aperture)
        camera.focus(CGPoint(x: 0.305, y: 0.367), lock: false)
        try await waitFor { (camera.controls.manual?.aperture ?? dim) > dim * 1.5 }
        #expect(camera.controls.manual?.seconds == 0.064 && camera.applied?.iso == 200)
        camera.setMeter { $0.seconds = 30 }
        try await waitFor { camera.exposureLimit != nil && camera.controls.manual?.aperture == 22 }
        #expect(camera.controls.manual?.seconds == 30)
        #expect(abs((camera.applied?.seconds ?? 0) - 0.201) < 0.001)
        #expect(camera.comparisonSample()?.recipe.filmExposure?.seconds == 30)
        camera.setMeter { $0.program = .aperture }
        camera.selectMetering(.smart)
        camera.setMeter { $0.aperture = native }
        try await waitFor { (camera.applied?.seconds ?? 1) < 0.01 && camera.exposureLimit == nil }
        #expect(camera.applied?.iso == 200)
        // With TRI-X the same 1 s indicated exposure needs 2 s at the
        // original aperture. Tv holds that 2 s and opens one stop instead.
        camera.selectStock(.triX400)
        camera.setMeter { $0.program = .manual }
        camera.setMeter { $0.seconds = 0.0625 }
        camera.setMeter { $0.program = .aperture }
        camera.setMeter { $0.aperture = native * 4 }
        #expect(abs((camera.controls.manual?.seconds ?? 0) - 2) < 1e-8)
        camera.setMeter { $0.program = .shutter }
        camera.setMeter { $0.seconds = 0.0625 }
        prefs.compensateReciprocity = false
        camera.setMeter { $0.seconds = 2 }
        let uncompensated = try #require(camera.controls.manual?.aperture)
        camera.setMeter { $0.seconds = 0.0625 }
        prefs.compensateReciprocity = true
        camera.setMeter { $0.seconds = 2 }
        let compensated = try #require(camera.controls.manual?.aperture)
        #expect(abs(uncompensated / compensated - sqrt(2.0)) < 1e-8)
        camera.setMeter { $0.program = .manual }
        #expect(camera.comparisonSample()?.recipe.filmExposure == nil)
        let fixed = camera.controls.manual
        camera.setBias(-2)
        #expect(camera.controls.manual == fixed && camera.controls.bias == 0)

        // At full aperture the fixture caps the sensor at 0.5 s despite
        // advertising 1 s. Keep the 0.8 s Tv setting through capture.
        camera.setMeter { $0.program = .shutter; $0.iso = 100; $0.seconds = 0.8; $0.nd = .nd64 }
        camera.setBias(3)
        #expect(!camera.canShoot)
        try await waitFor { camera.canShoot }
        #expect(camera.controls.manual?.aperture == native && camera.applied?.seconds == 0.5)
        let finder = try #require(camera.comparisonSample()?.recipe.filmExposure)
        #expect(finder.seconds == 0.8 && abs(finder.opticalLoss + 0.678072) < 0.00001)
        #expect(abs(finder.reciprocityLoss - 0.694135) < 0.00001)
        delivery.suspend()
        camera.takePhoto()
        try await waitFor { !camera.shooting && !delivery.busy && delivery.pending.count == 1 }
        #expect(delivery.pending.first?.recipe.filmExposure == finder)
    }

    @Test func simulatedIrisProtectsTheRawSourceBeforeDevelopment() async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        let suite = "camera.iris." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        let album = CameraAlbumProbe()
        let delivery = CameraDelivery(root: folder, library: album)
        await delivery.activate()
        let prefs = CameraPreferences(defaults: defaults)
        prefs.plain = true
        let model = FilmCameraModel(preferences: prefs, delivery: delivery, hardware: CameraFixture())
        model.start()
        defer { model.stop() }
        try await waitFor { model.canShoot && model.hasSample }
        model.setManual(true)
        model.setMeter { $0.iso = 100; $0.program = .shutter }
        model.setMeter { $0.seconds = 2.5 }
        try await waitFor {
            model.canShoot && model.controls.manual?.aperture == 22 && model.sample?.confirmedManual == model.controls.manual
        }
        // At f/1.8 the same incident light needs about 1/60 s. Recording
        // at the hardware maximum first would erase the patch contrast.
        #expect(abs((model.applied?.seconds ?? 0) - 1.0 / 60) < 0.0002)
        let sample = try #require(model.comparisonSample())
        let finder = try FilmPhotoRenderer().finderImage(sample.image, recipe: sample.recipe, quality: .normal)
        model.takePhoto()
        try await waitFor { !album.batches.isEmpty && delivery.pending.isEmpty }
        let files = try #require(album.batches.first)
        let plain = try #require(files.last)
        let saved = try #require(CIImage(data: plain))
        func patch(_ image: CIImage, height: CGFloat) -> Float {
            let area = CGRect(x: image.extent.width * 0.8 - 10, y: image.extent.height * height - 10, width: 20, height: 20)
            let mean = image.applyingFilter("CIAreaAverage", parameters: [kCIInputExtentKey: CIVector(cgRect: area)])
            return rgb(mean, x: 0, y: 0)[1]
        }
        #expect(patch(saved, height: 0.75) - patch(saved, height: 0.2) > 0.1)
        for height in [CGFloat(0.2), 0.75] {
            #expect(abs(patch(finder, height: height) - patch(saved, height: height)) < 0.04)
        }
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

    @Test func choosingFilmWhileLUTIsUnavailableSurvivesRelaunch() throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        let suite = "camera.lut.recovery." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        let files = FileManager.default
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? files.removeItem(at: root)
        }
        let library = CameraLUTLibrary(defaults: defaults, root: root)
        let lut = try CameraLUT.parse(identityCube, name: "Blue")
        try library.save(lut, name: lut.name, conversion: .appleLogToRec709)
        let file = library.source(for: lut)
        let unavailable = root.appending(path: "unavailable")
        let delivery = CameraDelivery(root: root.appending(path: "jobs"), library: CameraAlbumProbe())
        // Selecting the fallback itself must be just as explicit as changing stocks.
        for stock in [FilmStock.gold200, .cine50d] {
            try library.select(lut)
            try files.moveItem(at: file, to: unavailable)
            let prefs = CameraPreferences(defaults: defaults, lutRoot: root)
            try #require(prefs.simulatedStock == .gold200)
            let camera = FilmCameraModel(preferences: prefs, delivery: delivery, hardware: CameraFixture())
            try camera.selectLook(.stock(stock))
            try files.moveItem(at: unavailable, to: file)
            let reopened = CameraPreferences(defaults: defaults, lutRoot: root)
            #expect(reopened.simulatedStock == stock)
            #expect(reopened.luts.available.map(\.id) == [lut.id])
        }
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
        try await waitFor { model.canShoot && !delivery.busy }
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
        let finderLight = try #require(model.feed.frame?.spectralLight)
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
        try await waitFor { returns == 1 && !queue.busy && queue.pending.count == 1 }
        let captured = try #require(queue.pending.first)
        #expect(captured.recipe.stock == .provia100f)
        #expect(captured.recipe.aspect == .square && captured.recipe.saveOriginal)
        #expect(captured.recipe.signal == .proRAW && captured.recipe.cropZoom == 2)
        #expect(captured.recipe.whiteBalanceKelvin == 4100)
        #expect(captured.recipe.spectralLight == finderLight)
        #expect(captured.recipe.lightField != nil)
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
