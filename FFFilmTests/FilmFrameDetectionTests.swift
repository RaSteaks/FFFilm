#if os(macOS)
import Testing
import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
@testable import FFFilm

struct FilmFrameDetectionTests {
    private typealias RGB = SIMD3<UInt8>
    private let orange = RGB(205, 137, 83)

    @Test func clearAndDarkBaseFindAccurateBoundariesInBothDirections() {
        for horizontal in [false, true] {
            for base in [RGB(repeating: 245), RGB(repeating: 8), orange] {
                let pixels = strip(horizontal: horizontal, gaps: [196..<204, 396..<404], base: base)
                expectBoundaries(detect(pixels, horizontal: horizontal), [200, 400], horizontal: horizontal)
            }
        }
    }

    @Test func isolatedExtremesDoNotSetTheBaseThreshold() {
        // A white highlight and a black shadow used to move the global extrema away from orange base.
        let pixels = strip(gaps: [196..<204, 396..<404]) { position, transverse, color in
            if (65..<88).contains(position), transverse < 70 { return RGB(repeating: 255) }
            if (465..<488).contains(position), transverse > 70 { return RGB(repeating: 0) }
            return color
        }
        expectBoundaries(detect(pixels), [200, 400])
    }

    @Test func colorDistinguishesBaseFromEqualBrightnessContent() {
        // Both colors average to 140: no scalar luminance threshold can separate these regions.
        let pixels = strip(gaps: [196..<204, 396..<404], base: RGB(210, 140, 70), textured: false) {
            position, _, color in
            [196..<204, 396..<404].contains(where: { $0.contains(position) }) ? color : RGB(100, 140, 180)
        }
        expectBoundaries(detect(pixels), [200, 400])
    }

    @Test func differentSceneHuesDoNotHideARealGap() {
        // Both sides have the same base polarity, but their channel changes can be orthogonal.
        let examples: [(base: RGB, before: RGB, after: RGB)] = [
            (RGB(repeating: 8), RGB(200, 8, 8), RGB(8, 8, 200)),
            (orange, RGB(50, 137, 83), RGB(205, 20, 83))
        ]
        for horizontal in [false, true] {
            for example in examples {
                let pixels = strip(horizontal: horizontal, gaps: [296..<304], base: example.base) { position, _, color in
                    if (296..<304).contains(position) { return color }
                    return position < 300 ? example.before : example.after
                }
                expectBoundaries(detect(pixels, horizontal: horizontal), [300], horizontal: horizontal)
            }
        }
    }

    @Test func intermediateColorTransitionsDoNotBecomeGaps() {
        // Relaxing the hue test must still reject a narrow intermediate step between two scenes.
        let examples: [(before: RGB, middle: RGB, after: RGB)] = [
            (RGB(repeating: 40), RGB(repeating: 120), RGB(repeating: 220)),
            (RGB(200, 8, 8), RGB(104, 8, 104), RGB(8, 8, 200))
        ]
        for horizontal in [false, true] {
            for example in examples {
                let pixels = strip(horizontal: horizontal, gaps: []) { position, _, _ in
                    if (296..<304).contains(position) { return example.middle }
                    return position < 300 ? example.before : example.after
                }
                #expect(detect(pixels, horizontal: horizontal).isEmpty)
            }
        }
    }

    @Test func consistentGapsOutrankAnIsolatedSceneStripe() {
        // Two matching gaps must survive a thinner, locally higher-scoring stripe inside a frame.
        let gaps = [194..<206, 394..<406]
        for horizontal in [false, true] {
            for bright in [false, true] {
                let base = RGB(repeating: bright ? 245 : 8)
                let pixels = strip(horizontal: horizontal, gaps: gaps, base: base) { position, _, color in
                    if gaps.contains(where: { $0.contains(position) }) { return color }
                    if (280..<282).contains(position) { return RGB(repeating: bright ? 180 : 40) }
                    return RGB(repeating: 100)
                }
                expectBoundaries(detect(pixels, horizontal: horizontal), [200, 400], horizontal: horizontal)
            }
        }
    }

    @Test func visibleBaseMarginsKeepSingleGapEligible() {
        // A two-frame scan has only one gap: visible base rails corroborate it despite repeated scene bands.
        for horizontal in [false, true] {
            let pixels = strip(horizontal: horizontal, gaps: [294..<306], base: RGB(repeating: 245)) {
                position, transverse, color in
                if transverse < 25 || transverse >= 135 { return RGB(repeating: 245) }
                if (294..<306).contains(position) { return color }
                if (180..<182).contains(position) || (420..<422).contains(position) { return RGB(repeating: 180) }
                return RGB(repeating: 100)
            }
            expectBoundaries(detect(pixels, horizontal: horizontal), [300], horizontal: horizontal)
        }
    }

    @Test func brightTexturedBandsAreNotFilmBase() {
        // A constant mean hides large transverse variations; the detector must retain that texture.
        let pixels = strip(gaps: [196..<204, 396..<404], base: RGB(repeating: 220)) {
            position, transverse, color in
            if [85..<93, 285..<293, 485..<493].contains(where: { $0.contains(position) }) {
                return RGB(repeating: transverse % 20 < 10 ? 185 : 255)
            }
            return color
        }
        expectBoundaries(detect(pixels), [200, 400])
    }

    @Test func baseMarginsOutweighMoreNumerousUniformSceneBands() {
        let gaps = [196..<204, 396..<404]
        let pixels = strip(gaps: gaps, base: RGB(repeating: 18)) { position, transverse, color in
            if transverse < 25 || transverse >= 135 { return RGB(repeating: 18) }
            if [76..<84, 276..<284, 476..<484].contains(where: { $0.contains(position) }) {
                return RGB(repeating: 240)
            }
            return color
        }
        expectBoundaries(detect(pixels), [200, 400])
    }

    @Test func darkScannerHolderIsNotMistakenForNegativeBase() {
        // Both the black holder and orange film rails persist, but the rails are inside the holder.
        let pixels = strip(gaps: [196..<204, 396..<404]) { position, transverse, color in
            if transverse < 12 || transverse >= 148 { return RGB(repeating: 0) }
            if transverse < 25 || transverse >= 135 { return orange }
            if [76..<84, 276..<284, 476..<484].contains(where: { $0.contains(position) }) {
                return RGB(repeating: 0)
            }
            return color
        }
        expectBoundaries(detect(pixels), [200, 400])
    }

    @Test func dustGrainAndOneDamagedLineDoNotSplitTheGap() {
        let gaps = [196..<204, 396..<404]
        let pixels = strip(gaps: gaps) { position, transverse, color in
            guard gaps.contains(where: { $0.contains(position) }) else { return color }
            if position == 199 || (position * 17 + transverse * 13) % 29 == 0 { return RGB(repeating: 0) }
            let noise = (position * 17 + transverse * 7) % 5 - 2
            return RGB(UInt8(Int(color.x) + noise), UInt8(Int(color.y) + noise), UInt8(Int(color.z) + noise))
        }
        expectBoundaries(detect(pixels), [200, 400])
    }

    @Test func sprocketsAndEdgeLetteringDoNotCreateSlices() {
        let pixels = strip(gaps: [196..<204, 396..<404]) { position, transverse, color in
            if transverse < 28 || transverse > 132 {
                return RGB(repeating: position % 24 < 8 ? 255 : 0)
            }
            return color
        }
        expectBoundaries(detect(pixels), [200, 400])
    }

    @Test func singleGapAndUnequalFrameLengthsRemainSupported() {
        expectBoundaries(detect(strip(gaps: [276..<284])), [280])
        expectBoundaries(detect(strip(gaps: [166..<174, 386..<394])), [170, 390])

        // Two 6×4.5 exposures fill one 6×9 slot. A 6×4.5 and a 6×7
        // nearly fill two 6×6 slots, in either order.
        let examples: [(length: Int, bands: [Int], stripe: Int?)] = [
            (1440, [240, 480, 600, 720, 960, 1200], nil),
            (1440, [240, 480, 630, 720, 960, 1200], 630),
            (1112, [160, 320, 440, 632, 792, 952], nil),
            (1112, [160, 320, 512, 632, 792, 952], nil),
            (1112, [160, 320, 410, 632, 792, 952], 410)
        ]
        for horizontal in [false, true] {
            let layout = FilmLayout(horizontal: horizontal)
            for (length, bands, stripe) in examples {
                let width = horizontal ? length : 160, height = horizontal ? 160 : length
                let pitches = FilmScanAnalysis.preferredPitches(layout: layout, override: .film120,
                                                                length: Double(length), cross: 160)
                let pixels = strip(horizontal: horizontal, length: length, gaps: bands.map { ($0 - 4)..<($0 + 4) })
                var performance = FilmPerformance()
                let result = FilmFrameDetection.analyze(pixels: pixels, width: width, height: height,
                    performance: &performance, preferredPitches: pitches, format: .film120)
                let expected = bands.filter { $0 != stripe }
                expectBoundaries(result.splitFrames, expected, horizontal: horizontal, length: length)
                let merged = FilmFrameDetection.optimizedGaps(result.gaps, pixels: pixels, width: width,
                    height: height, preferredPitches: pitches, format: .film120)
                #expect(merged == result.gaps)
            }
        }
    }

    @Test func faintBaseIsNotLostToTextureElsewhereInTheScan() {
        // Low-density frames can sit only ten code values below a clean film base.
        let pixels = strip(gaps: [196..<204, 396..<404], base: RGB(repeating: 120), textured: false) {
            position, transverse, color in
            if [196..<204, 396..<404].contains(where: { $0.contains(position) }) { return color }
            if (184..<216).contains(position) || (384..<416).contains(position) { return RGB(repeating: 110) }
            return RGB(repeating: UInt8(40 + transverse % 50))
        }
        expectBoundaries(detect(pixels), [200, 400])
    }

    @Test func slightlySlantedGapsAndBaseShadingKeepTheirCenters() {
        // A small scan rotation and gradual base tint variation must not shift the cut into the image.
        let pixels = strip(gaps: []) { position, transverse, color in
            let offset = Int((Double(transverse) - 80) / 30)
            if [196..<204, 396..<404].contains(where: { $0.contains(position - offset) }) {
                let shade = transverse / 20 + (position > 300 ? 5 : 0)
                return RGB(UInt8(205 - shade), UInt8(137 - shade), UInt8(83 - shade))
            }
            return color
        }
        expectBoundaries(detect(pixels), [200, 400])
    }

    @Test func slantedSeamsNarrowerThanTheirSweepPreserveBothCorners() throws {
        for horizontal in [true, false] {
            for sign in [-1, 1] {
                let pixels = strip(horizontal: horizontal, gaps: []) { along, across, color in
                    let position = along - sign * Int((Double(across - 80) / 16).rounded())
                    return (198..<202).contains(position) || (398..<402).contains(position) ? orange : color
                }
                let result = FilmFrameDetection.analyze(pixels: pixels,
                    width: horizontal ? 600 : 160, height: horizontal ? 160 : 600)
                expectBoundaries(result.splitFrames, [200, 400], horizontal: horizontal)
                try #require(result.candidates.count == 3)
                #expect(result.gaps.allSatisfy { $0.slope * Double(sign) > 0.04 && $0.quality > 0 })
                let left = result.candidates[0].crop, right = result.candidates[1].crop
                #expect((horizontal ? left.x + left.width : left.y + left.height) * 600 >= 203)
                #expect((horizontal ? right.x : right.y) * 600 <= 197)
            }
        }
    }

    @Test func unevenIlluminationAcrossTwoRailsDoesNotHideTheGaps() throws {
        for horizontal in [true, false] {
            let pixels = strip(horizontal: horizontal, gaps: [196..<204, 396..<404]) { _, across, color in
                let sample = across < 25 || across >= 135 ? orange : color
                let gain = 0.68 + Double(across) * 0.002
                return RGB(UInt8(Double(sample.x) * gain), UInt8(Double(sample.y) * gain), UInt8(Double(sample.z) * gain))
            }
            let result = FilmFrameDetection.analyze(pixels: pixels,
                width: horizontal ? 600 : 160, height: horizontal ? 160 : 600)
            expectBoundaries(result.splitFrames, [200, 400], horizontal: horizontal)
            let rails = try #require(result.rails)
            #expect(rails.gradient.x > 50)
            // The dim-side click is intentionally far from the uncorrected
            // center color. Both orientations should retain the physical rails.
            var performance = FilmPerformance()
            let sampled = FilmFrameDetection.analyze(pixels: pixels,
                width: horizontal ? 600 : 160, height: horizontal ? 160 : 600,
                performance: &performance, baseColor: rails.first, baseCrossPosition: rails.fraction)
            #expect(sampled.rails == rails)
            expectBoundaries(sampled.splitFrames, [200, 400], horizontal: horizontal)
        }
        #expect(FilmRailEvidence(fraction: 0.09, first: .zero, last: SIMD3(205, 137, 83), tolerance: 10) == nil)
    }

    @Test func thinGapsSurviveLongStripPreview() {
        let pixels = strip(length: 1800, gaps: [599..<601, 1199..<1201])
        expectBoundaries(detect(pixels, length: 1800), [600, 1200], length: 1800)
    }

    @Test func uniformGradientsBroadSkyAndSceneEdgesDoNotInventGaps() {
        let uniform = strip(gaps: [], textured: false)
        #expect(detect(uniform).isEmpty)
        let gradient = strip(gaps: [], textured: false) { position, _, _ in
            RGB(repeating: UInt8(30 + position / 3))
        }
        #expect(detect(gradient).isEmpty)
        let sky = strip(gaps: []) { position, _, color in
            (220..<320).contains(position) ? RGB(repeating: 240) : color
        }
        #expect(detect(sky).isEmpty)
        let edge = strip(gaps: [], textured: false) { position, _, _ in
            RGB(repeating: position < 300 ? 60 : 220)
        }
        #expect(detect(edge).isEmpty)
        #expect(FilmFrameDetection.frames(pixels: [], width: 600, height: 160).isEmpty)
        #expect(FilmFrameDetection.frames(pixels: [], width: Int.max, height: 160).isEmpty)
    }

    @Test func effectiveFramesTrimFourSidesWithoutChangingTransportIntervals() throws {
        for horizontal in [true, false] {
            let pixels = strip(horizontal: horizontal, gaps: [196..<204, 396..<404]) { position, cross, color in
                position < 12 || position >= 588 || cross < 20 || cross >= 140 ? orange : color
            }
            let result = FilmFrameDetection.analyze(pixels: pixels,
                width: horizontal ? 600 : 160, height: horizontal ? 160 : 600)
            expectBoundaries(result.splitFrames, [200, 400], horizontal: horizontal)
            #expect(result.gaps.map(\.start) == [196.0 / 600, 396.0 / 600])
            #expect(result.candidates.count == 3)
            for (candidate, interval) in zip(result.candidates, [12..<196, 204..<396, 404..<588]) {
                let crop = candidate.crop
                #expect(abs((horizontal ? crop.x : crop.y) * 600 - Double(interval.lowerBound)) < 0.001)
                #expect(abs((horizontal ? crop.width : crop.height) * 600 - Double(interval.count)) < 0.001)
                #expect(abs((horizontal ? crop.y : crop.x) * 160 - 20) < 0.001)
                #expect(abs((horizontal ? crop.height : crop.width) * 160 - 120) < 0.001)
                #expect(candidate.edges.values.allSatisfy { $0 == .reliable })
            }
        }
    }

    @Test func singleFrameRequiresFourSupportedBordersAndKeepsAmbiguousScans() throws {
        let pixels = strip(gaps: []) { position, cross, color in
            position < 18 || position >= 582 || cross < 24 || cross >= 136 ? orange : color
        }
        let result = FilmFrameDetection.analyze(pixels: pixels, width: 600, height: 160)
        #expect(result.splitFrames.isEmpty)
        let candidate = try #require(result.candidates.first)
        #expect(result.candidates.count == 1)
        #expect(abs(candidate.crop.x - 18.0 / 600) < 0.00001)
        #expect(abs(candidate.crop.y - 24.0 / 160) < 0.00001)
        let noBorders = FilmFrameDetection.analyze(pixels: strip(gaps: [], textured: false), width: 600, height: 160)
        #expect(noBorders.candidates.isEmpty)
    }

    @Test func underexposedEdgesUseRepeatedPitchWithoutTrimmingIndistinguishableImage() throws {
        for horizontal in [true, false] {
            for base in [orange, RGB(repeating: 180)] {
                let gaps = [196..<204, 396..<404, 596..<604, 796..<804, 996..<1004]
                let pixels = strip(horizontal: horizontal, length: 1200, gaps: gaps, base: base) { position, cross, color in
                    // Two boundaries have visible content in only three of seven lanes.
                    if ((386..<414).contains(position) || (586..<614).contains(position)), cross < 85 { return base }
                    // The fifth frame is almost clear, with only a small subject in one sampling lane.
                    if (770..<1050).contains(position) {
                        return (870..<930).contains(position) && (72..<88).contains(cross) ? color : base
                    }
                    return color
                }
                let result = FilmFrameDetection.analyze(pixels: pixels,
                    width: horizontal ? 1200 : 160, height: horizontal ? 160 : 1200)
                try #require(result.candidates.count == 6)
                expectBoundaries(result.splitFrames, [200, 400, 600, 800, 1000], horizontal: horizontal, length: 1200)
                #expect(result.gaps.filter(\.inferred).count == 4)
                let before = result.candidates[3], after = result.candidates[4]
                #expect(before.edges[horizontal ? .right : .bottom] == .inferred)
                #expect(after.edges[horizontal ? .left : .top] == .inferred)
                // Both neighbors retain the uncertain band, rather than searching deep into faint content.
                #expect((horizontal ? before.crop.x + before.crop.width : before.crop.y + before.crop.height) * 1200 >= 804)
                #expect((horizontal ? after.crop.x : after.crop.y) * 1200 <= 796)
            }
        }
    }

    @Test func unexposedTrailerDoesNotBecomeExtraFrames() {
        let gaps = [196..<204, 396..<404, 596..<604]
        let pixels = strip(length: 1200, gaps: gaps) { position, cross, color in
            if ((386..<414).contains(position) || (586..<614).contains(position)), cross < 85 { return orange }
            return position >= 770 ? orange : color
        }
        let result = FilmFrameDetection.analyze(pixels: pixels, width: 1200, height: 160)
        #expect(result.gaps.count == 3)
        #expect(result.gaps.allSatisfy { $0.center < 0.6 })
    }

    @Test(arguments: [300, 500, 515]) func missingInteriorBandRequiresLocalEvidenceAndIgnoresOffGridStripes(stripe: Int) throws {
        // Move the same scene stripe from a fully observed interval into the
        // double interval around the missing 600 boundary. The trailer is off-grid.
        let measured = [196..<204, 396..<404, 796..<804, 996..<1004, (stripe - 4)..<(stripe + 4)]
        for horizontal in [false, true] {
            for hasBase in [true, false] {
                let pixels = strip(horizontal: horizontal, length: 1270, gaps: measured) { position, _, color in
                    hasBase && (570..<630).contains(position) ? orange : color
                }
                let result = FilmFrameDetection.analyze(pixels: pixels, width: horizontal ? 1270 : 160,
                                                       height: horizontal ? 160 : 1270)
                let expected = hasBase ? [200, 400, 600, 800, 1000] : [200, 400, 800, 1000]
                expectBoundaries(result.splitFrames, expected, horizontal: horizontal, length: 1270)
                if hasBase {
                    let predicted = result.gaps.first { $0.inferred }
                    let inferred = try #require(predicted)
                    #expect(inferred.quality == 0 && abs(inferred.center * 1270 - 600) <= 1)
                } else { #expect(result.gaps.allSatisfy { !$0.inferred }) }
            }
        }
    }

    @Test func pairedPerforationsDistinguishMixedHalfFramesFromSceneStripes() {
        // Four perforations span 84 pixels, just under 0.55 of the 160-pixel
        // strip. A second row of holes independently confirms this spacing.
        let length = 1008
        for horizontal in [true, false] {
            let width = horizontal ? length : 160, height = horizontal ? 160 : length
            for (paired, stripe) in [(true, 420), (false, 420), (true, 438)] {
                let positions = [168, 336, stripe, 504, 672, 840]
                let gaps = positions.map { ($0 - 4)..<($0 + 4) }
                let pixels = strip(horizontal: horizontal, length: length, gaps: gaps) { position, across, color in
                    guard across < 25 || across >= 135 else { return color }
                    if (7..<14).contains(position % 21), across < 25 || paired { return RGB(repeating: 255) }
                    return orange
                }
                let layout = FilmScanAnalysis.layout(width: width, height: height, properties: [:],
                    pixels: pixels, previewWidth: width, previewHeight: height, frames: [])
                let pitch = layout.perforationPitch.map { $0 * Double(length) }
                #expect((pitch != nil) == paired)
                // Identical nominal hints alone must not preserve a centered stripe.
                var performance = FilmPerformance()
                let result = FilmFrameDetection.analyze(pixels: pixels, width: width, height: height,
                    performance: &performance, preferredPitches: [84, 168], perforationPitch: pitch)
                let expected = paired && stripe == 420 ? positions : [168, 336, 504, 672, 840]
                expectBoundaries(result.splitFrames, expected, horizontal: horizontal, length: length)
                let merged = FilmFrameDetection.optimizedGaps(result.gaps, pixels: pixels, width: width, height: height,
                    preferredPitches: [84, 168], perforationPitch: pitch, rails: result.rails)
                #expect(merged == result.gaps)
            }

            // On a shorter roll the half-pitch itself is a viable grid.
            // One central stripe cannot establish it. Independent end frames
            // still support a half-frame roll even if the 480 gap is missing.
            for (length, bands) in [(1200, [240, 480, 600, 720, 960]), (720, [120, 240, 360, 480, 600]),
                                    (720, [120, 240, 360, 600])] {
                let width = horizontal ? length : 160, height = horizontal ? 160 : length
                let pixels = strip(horizontal: horizontal, length: length, gaps: bands.map { ($0 - 4)..<($0 + 4) })
                var performance = FilmPerformance()
                let result = FilmFrameDetection.analyze(pixels: pixels, width: width, height: height,
                    performance: &performance, preferredPitches: [120, 240], format: .film135)
                let expected = length == 1200 ? [240, 480, 720, 960] : bands
                expectBoundaries(result.splitFrames, expected, horizontal: horizontal, length: length)
                let merged = FilmFrameDetection.optimizedGaps(result.gaps, pixels: pixels, width: width,
                    height: height, preferredPitches: [120, 240], format: .film135)
                #expect(merged == result.gaps)
            }
        }
    }

    @Test func aSharperStripeInTheSameSlotLosesToBothNeighboringIntervals() {
        // The two-pixel scene stripe at 614 has stronger local quality than
        // the wider physical gap at 600. Both qualify for the same slot.
        let pixels = strip(length: 1200, gaps: [
            196..<204, 396..<404, 592..<608, 613..<615, 796..<804, 996..<1004
        ])
        var performance = FilmPerformance()
        let result = FilmFrameDetection.analyze(pixels: pixels, width: 1200, height: 160,
                                                performance: &performance, preferredPitches: [207])
        expectBoundaries(result.splitFrames, [200, 400, 600, 800, 1000], length: 1200)
        #expect(result.gaps.allSatisfy { !$0.inferred })
    }

    @Test func irregularWeakBandsDoNotEstablishAnExtrapolatedFrameGrid() {
        let gaps = [196..<204, 466..<474, 596..<604]
        let pixels = strip(length: 1200, gaps: gaps) { position, cross, color in
            if ((456..<484).contains(position) || (586..<614).contains(position)), cross < 85 { return orange }
            if (770..<850).contains(position) || (970..<1050).contains(position) { return orange }
            return color
        }
        let result = FilmFrameDetection.analyze(pixels: pixels, width: 1200, height: 160)
        #expect(result.gaps.count == 1)
        #expect(result.gaps.allSatisfy { !$0.inferred })
    }

    @Test func rendererUsesTopLeftCoordinatesAndTheSameDetectionOnImport() async throws {
        // An asymmetric vertical TIFF catches accidental bottom-up Core Image bitmap interpretation.
        let width = 160, height = 600
        let pixels = strip(horizontal: false, gaps: [166..<174, 386..<394])
        let provider = try #require(CGDataProvider(data: Data(pixels) as CFData))
        let image = try #require(CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
            bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let url = try FilmTestFiles.directory().appending(path: "FilmDetection-\(UUID()).tiff")
        defer { try? FileManager.default.removeItem(at: url) }
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.tiff.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        try #require(CGImageDestinationFinalize(destination))
        let renderer = FilmRenderer()
        let info = try await renderer.load(url, inputSpace: "sRGB")
        let frames = try await renderer.detectFrames()
        expectBoundaries(frames, [170, 390], horizontal: false)
        // Import uses the same interior interval to estimate the next-frame length.
        #expect(abs((info.layout.frameLength ?? 0) - 220.0 / 600) < 0.002)
        let before = await renderer.performance.measurements
        let first = try await renderer.detectFrameCandidates()
        let second = try await renderer.detectFrameCandidates()
        #expect(first == second)
        let after = await renderer.performance.measurements
        #expect(after.count == before.count)
        #expect(after.filter { $0.stage == .pixels }.count == 1)
        #expect(after.filter { $0.stage == .coarseDetection }.count == 1)
        #expect(after.allSatisfy { $0.milliseconds >= 0 })
        let identity = await renderer.sourceIdentifier
        _ = try await renderer.load(url, inputSpace: "sRGB")
        #expect(await renderer.sourceIdentifier != identity)
        #expect(await renderer.performance.measurements.filter { $0.stage == .pixels }.count == 1)
        await renderer.close()
        #expect(try await renderer.detectFrameCandidates().candidates.isEmpty)
    }

    private func detect(_ pixels: [UInt8], horizontal: Bool = true, length: Int = 600) -> [FilmRect] {
        FilmFrameDetection.frames(pixels: pixels, width: horizontal ? length : 160, height: horizontal ? 160 : length)
    }

    private func expectBoundaries(_ frames: [FilmRect], _ boundaries: [Int], horizontal: Bool = true, length: Int = 600,
                                  sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(frames.count == boundaries.count + 1, sourceLocation: sourceLocation)
        #expect(frames.allSatisfy { $0.valid }, sourceLocation: sourceLocation)
        guard frames.count == boundaries.count + 1 else { return }
        for (frame, boundary) in zip(frames.dropFirst(), boundaries) {
            #expect(abs((horizontal ? frame.x : frame.y) * Double(length) - Double(boundary)) <= 1,
                    sourceLocation: sourceLocation)
        }
        #expect(abs(frames.map { horizontal ? $0.width : $0.height }.reduce(0, +) - 1) < 0.000001,
                sourceLocation: sourceLocation)
    }

    /// Deterministic top-left fixtures vary scene texture while keeping ground-truth gaps explicit.
    private func strip(horizontal: Bool = true, length: Int = 600, gaps: [Range<Int>], base: RGB? = nil,
                       textured: Bool = true, edit: ((Int, Int, RGB) -> RGB)? = nil) -> [UInt8] {
        let cross = 160, width = horizontal ? length : cross, height = horizontal ? cross : length
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        for position in 0..<length {
            for transverse in 0..<cross {
                let detail = textured ? (position * 3 + transverse * 7) % 49 : 24
                var color = RGB(UInt8(70 + detail), UInt8(65 + detail), UInt8(60 + detail))
                if gaps.contains(where: { $0.contains(position) }) { color = base ?? orange }
                if let edit { color = edit(position, transverse, color) }
                let offset = horizontal ? (transverse * width + position) * 4 : (position * width + transverse) * 4
                pixels[offset] = color.x; pixels[offset + 1] = color.y; pixels[offset + 2] = color.z
            }
        }
        return pixels
    }
}
#endif
