#if os(macOS)
import Testing
import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
@testable import FFFilm

/// Fixtures describe an aperture in source coordinates, independent of detector implementation.
nonisolated enum FilmScanFixture {
    static func write(to url: URL, width: Int = 1200, height: Int = 240,
                      frames: Int = 6, gap: Int = 12, slope: Double = 0,
                      shading: Double = 0, sceneStripes: [Range<Int>] = [], scannerBorder: Bool = false,
                      borderPercent: Int = 13, railPercent: Int = 13,
                      darkEdgeFrame: Int? = nil, faintEdgeFrame: Int? = nil,
                      base: SIMD3<Double> = SIMD3(0.65, 0.3, 0.12)) throws {
        let horizontal = width >= height
        let length = horizontal ? width : height, cross = horizontal ? height : width
        var pixels = [UInt16](repeating: 65535, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let along = horizontal ? x : y, across = horizontal ? y : x
                let shifted = Double(along) - (Double(across) - Double(cross) / 2) * slope
                let within = shifted.truncatingRemainder(dividingBy: Double(length) / Double(frames))
                let isImage = shifted >= 0 && shifted < Double(length)
                    && within >= Double(gap) / 2 && within < Double(length) / Double(frames) - Double(gap) / 2
                    && across >= cross * railPercent / 100 && across < cross * (100 - railPercent) / 100
                let local = base * (1 - shading * Double(along) / Double(length))
                let frameIndex = Int(max(0, shifted) / (Double(length) / Double(frames)))
                let scene: SIMD3<Double>
                if frameIndex == faintEdgeFrame && across < cross * 18 / 100 {
                    scene = local * 0.9
                } else if sceneStripes.contains(where: { $0.contains(along) }) {
                    scene = .zero
                } else {
                    scene = local * 0.45 + SIMD3<Double>(repeating: Double((x * 3 + y * 7) % 13) / 2000)
                }
                let darkEdge = isImage && frameIndex == darkEdgeFrame && across < cross * 15 / 100
                let outside = scannerBorder && (across < cross * borderPercent / 100 || across >= cross * (100 - borderPercent) / 100
                    || along < gap / 2 || along >= length - gap / 2)
                let value = outside || darkEdge ? SIMD3<Double>.zero : (isImage ? scene : local)
                let offset = (y * width + x) * 4
                for channel in 0..<3 { pixels[offset + channel] = UInt16((value[channel] * 65535).rounded()) }
            }
        }
        let data = pixels.withUnsafeBytes { Data($0) }
        let provider = try #require(CGDataProvider(data: data as CFData))
        let image = try #require(CGImage(width: width, height: height, bitsPerComponent: 16, bitsPerPixel: 64,
            bytesPerRow: width * 8, space: CGColorSpace(name: CGColorSpace.linearSRGB)!,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue).union(.byteOrder16Little),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.tiff.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        try #require(CGImageDestinationFinalize(destination))
    }
}

@Suite(.serialized)
struct FilmRefinementTests {
    @Test func robustBaseRejectsClippingAndTextureAndInterpolatesShading() throws {
        let base = SIMD3<Double>(0.6, 0.3, 0.15)
        var colors = (0..<100).map { base + SIMD3(repeating: Double($0 % 5 - 2) * 0.0002) }
        colors[5] = .zero
        let first = try #require(FilmBaseSample.estimate(colors, position: 0.1))
        let second = FilmBaseSample(position: 0.9, color: base * 0.8, noise: first.noise)
        let middle = FilmBaseModel(samples: [first, second]).sample(at: 0.5, fallback: .zero)
        #expect(abs(middle.color.x - 0.54) < 0.001)
        let near = FilmBaseSample(position: 0.1, color: base * 0.5, noise: first.noise, crossPosition: 0.9)
        let far = FilmBaseSample(position: 0.9, color: base * 0.4, noise: first.noise, crossPosition: 0.9)
        let field = FilmBaseModel(samples: [far, first, second, near])
        #expect(abs(field.sample(at: 0.5, crossPosition: 0.7, fallback: .zero).color.x - 0.405) < 0.001)
        let click = FilmBaseSample(position: 0.1, color: base * 0.75, noise: first.noise,
                                   crossPosition: 0.9, isManual: true)
        let anchored = FilmBaseModel(samples: [near, far, click])
        #expect(abs(anchored.sample(at: 0.1, crossPosition: 0.9, fallback: .zero).color.x - 0.45) < 0.001)
        #expect(abs(anchored.sample(at: 0.9, crossPosition: 0.9, fallback: .zero).color.x - 0.24) < 0.001)
        #expect(FilmBaseModel(samples: [click]).sample(at: 0.5, fallback: .zero).color == click.color)
        let fallback = FilmBaseModel(samples: []).sample(at: 0.5, fallback: first.encoded)
        #expect(abs(fallback.color.x - first.color.x) < 0.000001)
        #expect(FilmBaseSample.estimate(Array(repeating: SIMD3(repeating: 1), count: 30), position: 0) == nil)
        let textured = (0..<100).map { $0 % 2 == 0 ? base : base * 0.5 }
        #expect(FilmBaseSample.estimate(textured, position: 0) == nil)
    }

    @Test func lineFitPreservesSlantedCornersAndRejectsAnUnsupportedEdge() throws {
        let base = FilmBaseSample(position: 0, color: SIMD3(0.6, 0.3, 0.15), noise: SIMD3(repeating: 0.0002))
        for edge in [FilmCropEdge.left, .right] {
            let colors = (0..<80).flatMap { y in
                (0..<100).map { x in
                    let inside = edge == .left ? Double(x) >= 20 + Double(y) * 0.1 : Double(x) < 60 - Double(y) * 0.1
                    return inside ? base.color * 0.5 : base.color
                }
            }
            let region = FilmPixelRegion(rect: FilmRect(), width: 100, height: 80, colors: colors,
                                         sourceSize: CGSize(width: 100, height: 800))
            let result = try #require(FilmEdgeRefinement.boundary(in: region, edge: edge, base: base))
            if edge == .left { #expect(result.position <= 0.2 && result.position > 0.17) }
            else { #expect(result.position >= 0.6 && result.position < 0.63) }
            let hint = edge == .left ? 0.01 : -0.01
            let aligned = try #require(FilmEdgeRefinement.boundary(in: region, edge: edge, base: base, expectedSlope: hint))
            let contrary = try #require(FilmEdgeRefinement.boundary(in: region, edge: edge, base: base, expectedSlope: -hint))
            let sourceSlope = try #require(result.slope)
            #expect(abs(sourceSlope - hint) < 0.002)
            #expect(aligned.quality > contrary.quality && aligned.quality <= 1)
            #expect(abs(aligned.position - contrary.position) < 0.01)
        }
        let uniform = FilmPixelRegion(rect: FilmRect(), width: 100, height: 80, colors: Array(repeating: base.color, count: 8000))
        #expect(FilmEdgeRefinement.boundary(in: uniform, edge: .left, base: base) == nil)
        #expect(FilmEdgeRefinement.boundary(in: uniform, edge: .left, base: base, expected: 0.2, expectedSlope: 0) == nil)
        // Four dark pixels separate the source border from a base-colored
        // stripe. Only the search that permits this offset may fit that stripe.
        let row = (0..<40).map { x -> SIMD3<Double> in
            if x < 4 { return .zero }
            return x < 11 ? base.color : base.color * 0.5
        }
        let stripe = FilmPixelRegion(rect: FilmRect(), width: 40, height: 20, colors: (0..<20).flatMap { _ in row })
        #expect(FilmEdgeRefinement.boundary(in: stripe, edge: .left, base: base, maximumBaseOffset: 3) == nil)
        #expect(FilmEdgeRefinement.boundary(in: stripe, edge: .left, base: base, maximumBaseOffset: 4) != nil)
        // The local plateau looks convincing by itself, but its color differs
        // from the independently measured film rail next to the holder.
        let faint = (0..<40).map { base.color * ($0 < 10 ? 0.9 : 0.5) }
        let exposure = FilmPixelRegion(rect: FilmRect(), width: 40, height: 20, colors: (0..<20).flatMap { _ in faint })
        #expect(FilmEdgeRefinement.boundary(in: exposure, edge: .left, base: base, requireRailMatch: true) == nil)
    }

    @Test func faintCoherentStepSurvivesOutliersButRemainsFlaggedForReview() throws {
        let base = FilmBaseSample(position: 0, color: SIMD3(0.6, 0.3, 0.15), noise: SIMD3(repeating: 0.0002))
        // Most rays see a 1.4% relative change. A narrow object obscures the
        // aperture in the middle, so its late transition must not pull the line inward.
        let colors = (0..<80).flatMap { y in
            let boundary = (36..<46).contains(y) ? 52 : 20
            return (0..<80).map { $0 < boundary ? base.color : base.color * 0.986 }
        }
        let region = FilmPixelRegion(rect: FilmRect(), width: 80, height: 80, colors: colors)
        let found = try #require(FilmEdgeRefinement.boundary(in: region, edge: .left, base: base))
        #expect((18.0...20.0).contains(found.position * 80))
        #expect(found.evidence == .needsRefinement && found.quality > 0)
        var noisy = base
        noisy.noise = SIMD3(repeating: 0.004)
        #expect(FilmEdgeRefinement.boundary(in: region, edge: .left, base: noisy) == nil)
    }

    @Test func scannerStepIgnoresHaloAndConfirmsSharpTransitionsAtSmallWindows() throws {
        let base = FilmBaseSample(position: 0, color: .zero, noise: SIMD3(repeating: 0.0001))
        for width in [80, 120] {
            let edge = width / 2
            let colors = (0..<40).flatMap { _ in
                (0..<width).map { x -> SIMD3<Double> in
                    if x >= edge { return SIMD3(0.3, 0.15, 0.08) }
                    return SIMD3(repeating: x < edge / 2 ? 0 : 0.003)
                }
            }
            let region = FilmPixelRegion(rect: FilmRect(), width: width, height: 40, colors: colors)
            let result = try #require(FilmEdgeRefinement.boundary(in: region, edge: .left, base: base, scannerBackground: true))
            #expect(result.position * Double(width) >= Double(edge - 2))
            #expect(result.position * Double(width) <= Double(edge))
        }
    }

    @Test func sourcePrecisionSamplingAndLongStripRefinementAreCached() async throws {
        for horizontal in [true, false] {
            let url = try FilmTestFiles.directory().appending(path: "FilmRefine-\(UUID()).tiff")
            defer { try? FileManager.default.removeItem(at: url) }
            try FilmScanFixture.write(to: url, width: horizontal ? 6000 : 240, height: horizontal ? 240 : 6000,
                                      frames: 6, gap: 12, shading: 0.02)
            let renderer = FilmRenderer()
            _ = try await renderer.load(url, inputSpace: "Linear sRGB")
            let point = horizontal ? CGPoint(x: 0.25, y: 0.04) : CGPoint(x: 0.04, y: 0.25)
            let sample = try await renderer.sampleFilmBase(at: point)
            #expect(abs(sample.color.x - 0.65 * 0.995) < 0.0001)
            #expect(sample.isManual && sample.crossPosition == 0.04)
            let result = try await renderer.refineFrames(options: FilmDetectionOptions()) { _ in }
            #expect(result.candidates.count == 6)
            for (index, candidate) in result.candidates.enumerated() {
                let lower = (horizontal ? candidate.crop.x : candidate.crop.y) * 6000
                let upper = (horizontal ? candidate.crop.x + candidate.crop.width : candidate.crop.y + candidate.crop.height) * 6000
                #expect(lower <= Double(index * 1000 + 6) + 0.01)
                #expect(upper >= Double((index + 1) * 1000 - 6) - 0.01)
                #expect(lower >= Double(index * 1000) - 4)
                #expect(upper <= Double((index + 1) * 1000) + 4)
            }
            let count = await renderer.performance.measurements.count
            let cached = try await renderer.refineFrames(options: FilmDetectionOptions()) { _ in }
            #expect(cached == result)
            #expect(await renderer.performance.measurements.count == count)
            let segments = await renderer.performance.measurements.count { $0.stage == .segmentConversion }
            let assisted = try await renderer.refineFrames(options: FilmDetectionOptions(base: sample)) { _ in }
            #expect(assisted.candidates.count == 6 && assisted.candidates.allSatisfy { $0.confidence != nil })
            #expect(await renderer.performance.measurements.count { $0.stage == .segmentConversion } == segments)
            await renderer.close()
        }
    }

    @Test func overlappingSegmentsRecoverTwoPixelGapsAndSlantedFramesKeepCorners() async throws {
        // Unequal-resolution observations of the same gap should not depend
        // on which overlapping segment was processed last.
        let coarse = FilmGapObservation(gap: FilmDetectedGap(start: 0.48, end: 0.52, color: .zero), pixel: 0.02)
        let precise = FilmGapObservation(gap: FilmDetectedGap(start: 0.499, end: 0.501, color: .zero,
                                                              corroborated: true), pixel: 0.001)
        let combined = FilmGapObservation.merge([coarse, precise])
        #expect(combined == FilmGapObservation.merge([precise, coarse]))
        #expect(combined.count == 1 && abs(combined[0].start - 0.499) < 0.00001)
        for (gap, slope) in [(2, 0.0), (12, 0.025)] {
            let url = try FilmTestFiles.directory().appending(path: "FilmThin-\(UUID()).tiff")
            defer { try? FileManager.default.removeItem(at: url) }
            try FilmScanFixture.write(to: url, width: 6000, height: 240, frames: 6, gap: gap, slope: slope)
            let renderer = FilmRenderer()
            _ = try await renderer.load(url, inputSpace: "Linear sRGB")
            let result = try await renderer.refineFrames(options: FilmDetectionOptions()) { _ in }
            try #require(result.candidates.count == 6)
            for (index, candidate) in result.candidates.enumerated() {
                let firstImagePixel = ceil(Double(index * 1000 + gap / 2) + (31 - 120) * slope)
                let lastImageBoundary = ceil(Double((index + 1) * 1000 - gap / 2) + (207 - 120) * slope)
                #expect(candidate.crop.x * 6000 <= firstImagePixel + 0.01)
                #expect((candidate.crop.x + candidate.crop.width) * 6000 >= lastImageBoundary - 0.01)
            }
            await renderer.close()
        }
    }

    @Test func wideScansDoNotDiscardAlternatingShortFrames() async throws {
        let url = try FilmTestFiles.directory().appending(path: "FilmWide-\(UUID()).tiff")
        defer { try? FileManager.default.removeItem(at: url) }
        try FilmScanFixture.write(to: url, width: 800, height: 300, frames: 6, gap: 6)
        let renderer = FilmRenderer()
        _ = try await renderer.load(url, inputSpace: "Linear sRGB")
        let result = try await renderer.refineFrames(options: FilmDetectionOptions()) { _ in }
        #expect(result.candidates.count == 6)
        await renderer.close()
    }

    @Test func scannerSurroundIsRemovedWithoutCroppingAnEdgeTouchingDarkObject() async throws {
        for horizontal in [true, false] {
            let url = try FilmTestFiles.directory().appending(path: "FilmScannerBorder-\(UUID()).tiff")
            defer { try? FileManager.default.removeItem(at: url) }
            let width = horizontal ? 6000 : 1000, height = horizontal ? 1000 : 6000
            try FilmScanFixture.write(to: url, width: width, height: height, frames: 6, gap: 30,
                                      scannerBorder: true, darkEdgeFrame: 2, faintEdgeFrame: 3)
            let renderer = FilmRenderer()
            _ = try await renderer.load(url, inputSpace: "Linear sRGB")
            let result = try await renderer.refineFrames(options: FilmDetectionOptions()) { _ in }
            try #require(result.candidates.count == 6)
            #expect(result.scannerBackground != nil)
            // Frame 3 starts at the holder edge with a faint, uniform exposure.
            // The stronger scene transition at 18% must not replace the 13% edge.
            for candidate in result.candidates {
                let lo = horizontal ? candidate.crop.y : candidate.crop.x
                let hi = horizontal ? candidate.crop.y + candidate.crop.height : candidate.crop.x + candidate.crop.width
                #expect(lo >= 0.125 && lo <= 0.131)
                #expect(hi >= 0.869 && hi <= 0.875)
            }
            let first = try #require(result.candidates.first), last = try #require(result.candidates.last)
            let head = (horizontal ? first.crop.x : first.crop.y) * 6000
            let tail = (horizontal ? last.crop.x + last.crop.width : last.crop.y + last.crop.height) * 6000
            #expect(head >= 12 && head <= 15.1)
            #expect(tail >= 5984.9 && tail <= 5988)
            await renderer.close()
        }
    }

    @Test func visibleFilmRailInsideBlackHolderHasASeparateImageBoundary() async throws {
        // The long strip has three times as many exposures as global rail samples.
        for (width, height, count, gap) in [(3000, 500, 6, 20), (200, 3600, 36, 8), (900, 500, 1, 20)] {
            let url = try FilmTestFiles.directory().appending(path: "FilmRail-\(UUID()).tiff")
            defer { try? FileManager.default.removeItem(at: url) }
            try FilmScanFixture.write(to: url, width: width, height: height, frames: count, gap: gap,
                                      scannerBorder: true, borderPercent: 6)
            let renderer = FilmRenderer()
            _ = try await renderer.load(url, inputSpace: "Linear sRGB")
            let result = try await renderer.refineFrames(options: FilmDetectionOptions()) { _ in }
            try #require(result.scannerBackground != nil && result.rails != nil && result.candidates.count == count)
            for frame in result.candidates {
                let start = width > height ? frame.crop.y : frame.crop.x
                let size = width > height ? frame.crop.height : frame.crop.width
                #expect((0.12...0.13).contains(start))
                #expect((0.87...0.88).contains(start + size))
            }
            if count == 1 {
                // With no gaps a click triggers a fresh analysis. The same base
                // must not make the already measured aperture grow back to 6%.
                let click = try await renderer.sampleFilmBase(at: CGPoint(x: 0.5, y: 0.09))
                let assisted = try await renderer.refineFrames(options: FilmDetectionOptions(base: click)) { _ in }
                #expect(assisted.rails == result.rails)
                #expect(assisted.candidates.map(\.crop) == result.candidates.map(\.crop))
            }
            await renderer.close()
        }
    }

    @Test @MainActor func retainedWholeScanLeavesSingleTrimmedExposureAvailable() async throws {
        let url = try FilmTestFiles.directory().appending(path: "FilmSingleSlot-\(UUID()).tiff")
        defer { try? FileManager.default.removeItem(at: url) }
        try FilmScanFixture.write(to: url, width: 900, height: 500, frames: 1, gap: 20,
                                  scannerBorder: true, borderPercent: 6)
        let store = FilmStore()
        store.loadSource(url, restoring: nil)
        try await finish(store)
        let whole = try #require(store.frame)
        store.setFrameChecked(whole.id, checked: true)
        store.detect(); try await finish(store)
        let frames = store.project.frames
        try #require(frames.count == 2)
        #expect(frames.first == whole && store.selection == [whole.id])
        let exposure = try #require(frames.first { $0.detection != nil })
        #expect(exposure.detection?.slot == whole.crop && exposure.crop != whole.crop)
        store.detect(); try await finish(store)
        #expect(store.project.frames == frames)
        await store.renderer.close()
    }

    @Test @MainActor func retainedWholeScanAndDetailLeaveBothExposureSlotsAvailable() async throws {
        let url = try FilmTestFiles.directory().appending(path: "FilmTwoSlots-\(UUID()).tiff")
        defer { try? FileManager.default.removeItem(at: url) }
        try FilmScanFixture.write(to: url, width: 600, height: 240, frames: 2)
        let store = FilmStore()
        store.loadSource(url, restoring: nil)
        try await finish(store)
        store.updateFrame { $0.name = "Whole scan" }
        let whole = try #require(store.frame)
        store.addFrame()
        #expect(store.project.frames.first == whole && store.project.frames.count == 2)
        #expect(store.frame?.crop == FilmRect(x: 0, width: 0.5))
        store.undo()
        store.setFrameChecked(whole.id, checked: true)
        store.drawFrame(FilmRect(x: 0.1, y: 0.2, width: 0.1, height: 0.1))
        let detail = try #require(store.frame)
        store.detect(); try await finish(store)
        let saved = store.project.frames
        #expect(saved.contains(whole) && saved.contains(detail) && store.selection == [whole.id])
        let slots = saved.compactMap { $0.detection?.slot }
        try #require(saved.count == 4 && slots.count == 2)
        #expect(slots[0].x == 0 && abs(slots[1].x - 0.5) < 0.002)
        store.detect(); try await finish(store)
        #expect(store.project.frames == saved)

        // Reopen a project whose old automatic boundary was displaced. A
        // separate hand crop exactly follows the new image but owns no slot.
        var restored = store.project
        let index = try #require(saved.firstIndex { $0.detection != nil })
        let automatic = saved[index]
        restored.frames[index].detection?.slot.width = 0.60
        let hand = FilmFrame(name: "Alternate crop", crop: automatic.crop)
        restored.frames.append(hand)
        // Exercise each independent protection, including a pre-generatedName
        // project whose operator named an exposure with a numeric slate.
        // Only the untouched suggestion with no operator intent may retire.
        let oldSlot = FilmRect(x: 0.45, width: 0.1)
        let stale = ["41", "42", "43", "44"].map { name in
            let evidence = FilmFrameCandidate(slot: oldSlot, crop: oldSlot, base: .zero, edges: [:], generatedName: name)
            return FilmFrame(name: name, crop: oldSlot, detection: evidence)
        }
        var renamed = stale[1]
        renamed.name = "Kept exposure"
        let legacy = FilmFrame(name: "2026", crop: oldSlot,
                               detection: FilmFrameCandidate(slot: oldSlot, crop: oldSlot, base: .zero, edges: [:]))
        restored.frames += [stale[0], renamed, stale[2], stale[3], legacy]
        store.loadSource(url, restoring: restored); try await finish(store)
        store.setFrameChecked(automatic.id, checked: true)
        store.setFrameChecked(stale[0].id, checked: true)
        store.select(stale[2].id)
        store.calibrateCurrentFrame(); try await finish(store)
        let updated = store.project.frames
        let refreshed = try #require(updated.first { $0.id == automatic.id })
        #expect(refreshed.detection?.slot == slots[0] && updated.contains(hand))
        #expect(updated.contains(stale[0]) && updated.contains(renamed) && updated.contains(stale[2]))
        #expect(updated.contains(legacy))
        #expect(!updated.contains { $0.id == stale[3].id })
        #expect(store.selection == [automatic.id, stale[0].id])
        store.undo()
        #expect(store.project.frames == restored.frames && store.selection == [automatic.id, stale[0].id])
        await store.renderer.close()
    }

    @Test func interiorBlackContentDoesNotSeedAScannerSurround() async throws {
        let url = try FilmTestFiles.directory().appending(path: "FilmInteriorBlack-\(UUID()).tiff")
        defer { try? FileManager.default.removeItem(at: url) }
        try FilmScanFixture.write(to: url, sceneStripes: [70..<100], darkEdgeFrame: 2)
        let renderer = FilmRenderer()
        _ = try await renderer.load(url, inputSpace: "Linear sRGB")
        let result = try await renderer.refineFrames(options: FilmDetectionOptions()) { _ in }
        #expect(result.scannerBackground == nil)
        #expect(result.candidates.allSatisfy { $0.scannerEdges.isEmpty })
        await renderer.close()
    }

    @Test func aTileContainingOnlyASceneStripeCannotInventAnExtraFrame() async throws {
        let url = try FilmTestFiles.directory().appending(path: "FilmTileStripe-\(UUID()).tiff")
        defer { try? FileManager.default.removeItem(at: url) }
        try FilmScanFixture.write(to: url, width: 6000, height: 240, frames: 3, gap: 16, sceneStripes: [900..<908])
        let renderer = FilmRenderer()
        _ = try await renderer.load(url, inputSpace: "Linear sRGB")
        let result = try await renderer.refineFrames(options: FilmDetectionOptions()) { _ in }
        #expect(result.candidates.count == 3)
        #expect(result.gaps.allSatisfy { abs($0.center - 0.15) > 0.01 })
        await renderer.close()

        // No visible film rails and only one real gap. Two narrow black
        // scene stripes can support each other inside the first 1800 px tile.
        let pair = try FilmTestFiles.directory().appending(path: "FilmTilePair-\(UUID()).tiff")
        defer { try? FileManager.default.removeItem(at: pair) }
        try FilmScanFixture.write(to: pair, width: 6000, height: 240, frames: 2, gap: 16,
                                  sceneStripes: [600..<602, 1200..<1202], railPercent: 0)
        _ = try await renderer.load(pair, inputSpace: "Linear sRGB")
        let overview = try await renderer.detectFrameCandidates()
        try #require(overview.rails == nil && overview.gaps.count == 1)
        #expect(!overview.gaps[0].corroborated && !overview.gaps[0].inferred)
        let refined = try await renderer.refineFrames(options: FilmDetectionOptions()) { _ in }
        try #require(refined.gaps.count == 1 && refined.candidates.count == 2)
        #expect(abs(refined.gaps[0].center - 0.5) < 0.002)
        await renderer.close()
    }

    @Test func manualBaseCorrectsRepeatedSceneStripesAndClearingRestoresAutomaticEvidence() async throws {
        // Narrow black bars in the three exposures also match the holder. A click
        // on the actual orange gap must change the split, including on tiled scans.
        for scale in [1, 5] {
            let url = try FilmTestFiles.directory().appending(path: "FilmWrongGaps-\(UUID()).tiff")
            defer { try? FileManager.default.removeItem(at: url) }
            let stripes = [150, 450, 750].map { (($0 - 2) * scale)..<(($0 + 2) * scale) }
            try FilmScanFixture.write(to: url, width: 900 * scale, height: 200 * scale, frames: 3,
                                      gap: 20 * scale, sceneStripes: stripes, scannerBorder: true)
            let renderer = FilmRenderer()
            _ = try await renderer.load(url, inputSpace: "Linear sRGB")
            let automatic = try await renderer.refineFrames(options: FilmDetectionOptions()) { _ in }
            try #require(automatic.gaps.count == 3 && automatic.gaps.allSatisfy(\.corroborated))
            let sample = try await renderer.sampleFilmBase(at: CGPoint(x: 1.0 / 3, y: 0.5))
            let corrected = try await renderer.refineFrames(options: FilmDetectionOptions(base: sample)) { _ in }
            #expect(corrected.candidates.count == 3)
            try #require(corrected.gaps.count == 2)
            #expect(abs(corrected.gaps[0].center - 1.0 / 3) < 0.003)
            #expect(abs(corrected.gaps[1].center - 2.0 / 3) < 0.003)
            let restored = try await renderer.refineFrames(options: FilmDetectionOptions()) { _ in }
            #expect(restored == automatic)
            await renderer.close()
        }

        // A single exposure reaching both scan ends has no complete aperture.
        // Rejecting its black bars must not resurrect the automatic split.
        let url = try FilmTestFiles.directory().appending(path: "FilmNoGaps-\(UUID()).tiff")
        defer { try? FileManager.default.removeItem(at: url) }
        try FilmScanFixture.write(to: url, width: 900, height: 200, frames: 1, gap: 0,
                                  sceneStripes: [148..<152, 448..<452, 748..<752])
        let renderer = FilmRenderer()
        _ = try await renderer.load(url, inputSpace: "Linear sRGB")
        let automatic = try await renderer.refineFrames(options: FilmDetectionOptions()) { _ in }
        try #require(automatic.gaps.count == 3 && automatic.candidates.count == 4)
        let sample = try await renderer.sampleFilmBase(at: CGPoint(x: 0.25, y: 0.06))
        let rejected = try await renderer.refineFrames(options: FilmDetectionOptions(base: sample)) { _ in }
        #expect(rejected.gaps.isEmpty && rejected.candidates.isEmpty)
        let restored = try await renderer.refineFrames(options: FilmDetectionOptions()) { _ in }
        #expect(restored == automatic)
        await renderer.close()
    }

    @Test @MainActor func samplingCalibrationCancellationAndManualGeometryRemainIndependent() async throws {
        let url = try FilmTestFiles.directory().appending(path: "FilmControls-\(UUID()).tiff")
        defer { try? FileManager.default.removeItem(at: url) }
        try FilmScanFixture.write(to: url)
        let store = FilmStore()
        store.loadSource(url, restoring: nil)
        try await finish(store)
        store.detect(); try await finish(store)
        try #require(store.project.frames.count == 6)
        let initial = store.project
        store.detect(); store.cancelDetection(); try await finish(store)
        #expect(store.project == initial && !store.detecting)
        store.sampleFilmBase(at: CGPoint(x: -1, y: 0.1)); try await finish(store)
        #expect(store.error != nil && store.detectionOptions.base == nil && store.project == initial)
        store.error = nil
        store.sampleFilmBase(at: CGPoint(x: 0.5, y: 0.04)); try await finish(store)
        #expect(store.detectionOptions.base != nil)
        #expect(store.project.frames.count == 6)
        store.updateFrame { $0.crop.y += 0.01; $0.crop.height -= 0.01; $0.name = "Protected" }
        let manual = try #require(store.frame)
        store.calibrateCurrentFrame(); try await finish(store)
        #expect(store.frame == manual && store.project.frames.count == 6)
        store.clearFilmBase(); try await finish(store)
        #expect(store.detectionOptions.base == nil && store.frame == manual)
        // A direct programmatic edit during analysis invalidates the whole old result.
        store.detect()
        store.updateFrame { $0.name = "New revision" }
        let revised = store.project
        try await finish(store)
        #expect(store.project == revised)
        let restored = store.project
        store.loadSource(url, restoring: restored); try await finish(store)
        #expect(store.detectionOptions == FilmDetectionOptions() && store.project == restored)
        store.detect(); try await finish(store)
        #expect(store.project.frames.count == restored.frames.count)
        #expect(Set(store.project.frames.map(\.id)) == Set(restored.frames.map(\.id)))
        #expect(store.project.frames.first(where: { $0.id == manual.id })?.crop == manual.crop)
        var legacy = restored
        for index in legacy.frames.indices { legacy.frames[index].detection = nil }
        store.loadSource(url, restoring: legacy); try await finish(store)
        store.detect(); try await finish(store)
        #expect(store.project.frames.map(\.id) == legacy.frames.map(\.id))
        await store.renderer.close()
    }

    @Test @MainActor func exportRecoveryWaitsForDetectionAndDocumentSheets() async throws {
        let directory = try FilmTestFiles.directory().appending(path: "FilmRecoveryGate-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let input = directory.appending(path: "scan.tiff")
        try FilmScanFixture.write(to: input)
        let store = FilmStore()
        store.loadSource(input, restoring: nil); try await finish(store)
        let controller = store.exportController
        store.openExportSettings(); controller.setDirectory(directory)
        let item = try #require(controller.preview?.items.first)
        controller.confirm(); controller.didDismiss(); controller.cancel()
        await controller.task?.value
        try #require(controller.canResume && controller.job?.pendingCount == 1)

        store.detect()
        #expect(store.detecting && !controller.canResume)
        controller.resume()
        #expect(!store.exporting && controller.job?.pendingCount == 1)
        try await finish(store)
        #expect(store.project.frames.count == 6 && controller.canResume)
        store.presentingSheet = true
        controller.resume()
        #expect(!controller.canResume && !store.exporting)
        store.presentingSheet = false

        // A real late collision creates a failed job without mocking the renderer.
        let destination = directory.appendingPathComponent(item.fileName)
        let sentinel = Data("existing file".utf8)
        try sentinel.write(to: destination)
        controller.resume(); await controller.task?.value
        try #require(controller.canRetry && controller.job?.failedCount == 1)
        store.sampleFilmBase(at: CGPoint(x: 0.5, y: 0.04))
        #expect(store.detecting && !controller.canRetry)
        controller.retryFailed()
        #expect(!store.exporting && controller.job?.failedCount == 1 && controller.job?.pendingCount == 0)
        try await finish(store)
        #expect(store.project.frames.count == 6 && store.detectionOptions.base != nil && controller.canRetry)
        store.presentingSheet = true
        controller.retryFailed()
        #expect(!controller.canRetry && !store.exporting && controller.job?.failedCount == 1)
        store.presentingSheet = false
        #expect(try Data(contentsOf: destination) == sentinel)
        try FileManager.default.removeItem(at: destination)
        controller.retryFailed(); await controller.task?.value
        #expect(controller.job?.completedCount == 1 && controller.job?.failedCount == 0)
        store.renderTask?.cancel(); await store.renderer.close()
    }

    @Test @MainActor func undoRedoRestoresRefinementProvenanceAndProtectsManualEdits() async throws {
        let input = try FilmTestFiles.directory().appending(path: "FilmRefinementHistory-\(UUID()).tiff")
        defer { try? FileManager.default.removeItem(at: input) }
        try FilmScanFixture.write(to: input)
        let store = FilmStore()
        store.loadSource(input, restoring: nil); try await finish(store)
        store.detect(); try await finish(store)
        let original = store.project
        let originalEdges = original.frames.map { store.unresolvedEdges(for: $0) }
        store.sampleFilmBase(at: CGPoint(x: 0.5, y: 0.04)); try await finish(store)
        let refined = store.project
        let refinedEdges = refined.frames.map { store.unresolvedEdges(for: $0) }
        try #require(refined != original)
        store.undo()
        #expect(store.project == original)
        #expect(store.project.frames.map { store.unresolvedEdges(for: $0) } == originalEdges)
        store.redo()
        #expect(store.project == refined)
        #expect(store.project.frames.map { store.unresolvedEdges(for: $0) } == refinedEdges)
        store.undo()
        // Sampling stays session-local; re-detect should apply that sample to the
        // restored automatic geometry, rather than treating undo as a manual crop.
        store.detect(); try await finish(store)
        #expect(store.project == refined && store.redoStack.isEmpty)
        store.updateFrame { $0.crop.width *= 0.9; $0.name = "Manual" }
        let manual = store.project
        store.undo(); store.redo()
        store.detect(); try await finish(store)
        #expect(store.project == manual)
        store.undo()
        store.clearFilmBase(); try await finish(store)
        #expect(store.project == original)
        store.renderTask?.cancel(); await store.renderer.close()
    }

    @Test @MainActor func addingAfterAutomaticTrimKeepsPitchButManualCropsOwnTheirBoundary() async throws {
        let url = try FilmTestFiles.directory().appending(path: "FilmPitch-\(UUID()).tiff")
        defer { try? FileManager.default.removeItem(at: url) }
        try FilmScanFixture.write(to: url)
        let store = FilmStore()
        store.loadSource(url, restoring: nil); try await finish(store)
        store.detect(); try await finish(store)
        store.change { $0.frames = Array($0.frames.prefix(3)) }
        let last = try #require(store.project.frames.last)
        #expect(last.crop.x + last.crop.width < 0.5)
        store.addFrame()
        let appended = try #require(store.frame)
        #expect(abs(appended.crop.x - 0.5) < 0.002)
        #expect(abs(appended.crop.width - 1.0 / 6) < 0.002)
        #expect(appended.crop.y == last.crop.y && appended.crop.height == last.crop.height)
        store.undo(); store.select(last.id)
        store.updateFrame { $0.crop.width *= 0.9 }
        let manual = try #require(store.frame)
        store.addFrame()
        #expect(store.frame?.crop.x == manual.crop.x + manual.crop.width)
        await store.renderer.close()
    }

    @Test func cancellationAfterPartialWorkAndSourceReplacementDoNotPublishStaleResults() async throws {
        let url = try FilmTestFiles.directory().appending(path: "FilmCancel-\(UUID()).tiff")
        let replacement = try FilmTestFiles.directory().appending(path: "FilmReplacement-\(UUID()).tiff")
        defer { try? FileManager.default.removeItem(at: url); try? FileManager.default.removeItem(at: replacement) }
        try FilmScanFixture.write(to: url)
        try FilmScanFixture.write(to: replacement, frames: 3)
        let renderer = FilmRenderer()
        _ = try await renderer.load(url, inputSpace: "Linear sRGB")
        let cancelled = Task {
            try await renderer.refineFrames(options: FilmDetectionOptions()) { update in
                if case .edges = update.phase, update.completed == 1 {
                    withUnsafeCurrentTask { $0?.cancel() }
                }
            }
        }
        do { _ = try await cancelled.value; Issue.record("Partial cancelled detection must not complete") }
        catch is CancellationError { }
        let afterCancellation = await renderer.performance.measurements.count
        let result = try await renderer.refineFrames(options: FilmDetectionOptions()) { _ in }
        #expect(result.candidates.count == 6)
        #expect(await renderer.performance.measurements.count > afterCancellation)
        let identity = await renderer.sourceIdentifier
        let replaced = Task {
            try await renderer.refineFrames(options: FilmDetectionOptions(calibration: result.candidates[0].crop)) { update in
                if case .edges = update.phase, update.completed == 1 {
                    do { _ = try await renderer.load(replacement, inputSpace: "Linear sRGB") }
                    catch { Issue.record(error) }
                }
            }
        }
        do { _ = try await replaced.value; Issue.record("Source replacement must invalidate in-flight geometry") }
        catch is CancellationError { }
        #expect(await renderer.sourceIdentifier != identity)
        #expect(try await renderer.detectFrames().count == 3)
        await renderer.close()
    }

    @MainActor private func finish(_ store: FilmStore) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(30))
        while (store.busy || store.exporting) && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        try #require(!store.busy && !store.exporting)
    }
}
#endif
