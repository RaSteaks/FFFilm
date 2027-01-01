#if os(iOS)
import CoreImage
import ImageIO
import os
import simd
import UIKit

nonisolated enum FinderQuality: Sendable {
    case normal, reduced, minimum, finalPhoto

    /// The camera and GPU report independent limits. A submitted full-size
    /// photo never participates in preview load shedding.
    func limited(by load: FinderQuality) -> FinderQuality {
        if self == .finalPhoto { return self }
        if self == .minimum || load == .minimum { return .minimum }
        if self == .reduced || load == .reduced { return .reduced }
        return .normal
    }

    var longEdge: CGFloat? {
        switch self {
        case .normal: 1600
        case .reduced: 1100
        case .minimum: 800
        case .finalPhoto: nil
        }
    }

    /// A 20 Hz gate on a 30 Hz source alternates one- and two-frame gaps.
    /// Drop spatial detail first. Only thermal pressure or a covered finder
    /// should throttle acquisition, independently of GPU feedback.
    var captureFPS: Double { self == .minimum ? 10 : 30 }
}

/// Use the same sparse, pre-film samples as the exposure check. A brief
/// change in a small object shouldn't lower detail across the whole picture.
nonisolated struct FinderMotion {
    private var previous: [Float]?
    private var movingUntil: TimeInterval = 0

    mutating func limit(light: [Float], now: TimeInterval) -> FinderQuality {
        if let previous {
            var changed = 0
            for (a, b) in zip(previous, light) where abs(a - b) > 0.02 + 0.15 * min(a, b) {
                changed += 1
            }
            // Hold through short reversals during a pan so the Metal drawable
            // doesn't need to alternate sizes from one frame to the next.
            if changed * 5 >= light.count { movingUntil = now + 0.35 }
        }
        previous = light
        return now < movingUntil ? .reduced : .normal
    }
}

/// Feedback belongs to one live surface. A brief shader compilation or lens
/// switch should not lower quality, and a wall-clock change must not latch it.
nonisolated struct FinderLoad {
    private var expensiveFrames = 0
    private var reducedUntil: TimeInterval = 0
    private var minimumUntil: TimeInterval = 0

    mutating func observe(duration: TimeInterval, now: TimeInterval = CACurrentMediaTime(), finder: Bool = false) {
        let frameBudget = finder ? 1.0 / FinderQuality.normal.captureFPS : 1.0 / 24
        expensiveFrames = duration > frameBudget ? expensiveFrames + 1 : max(0, expensiveFrames - 1)
        guard expensiveFrames >= 4 else { return }
        let alreadyReduced = now < reducedUntil
        reducedUntil = now + 3
        if duration > 1.0 / 12 || (finder && alreadyReduced && duration > frameBudget * 1.25) {
            minimumUntil = reducedUntil
        }
        expensiveFrames = 0
    }

    func limit(now: TimeInterval = CACurrentMediaTime()) -> FinderQuality {
        if now < minimumUntil { return .minimum }
        return now < reducedUntil ? .reduced : .normal
    }
}

/// Confined to one preview or still-render queue. Both use the same colour transform.
/// Preview backpressure and reduced resolution must never affect a committed photo.
nonisolated final class FilmPhotoRenderer {
    private let border = FilmBorder()
    // An archived shot can share the library's table ID but require the
    // pre-migration lookup kernel. Keep that distinction on queue reuse.
    private var filterCube: (id: UUID, input: CameraLUT.Input?, profile: CameraLUT.Profile?, cube: FilmCube)?
    // CIFilter is mutable. Keep only the last scale pair on this renderer's
    // serial queue, never in the shared stock library.
    private var bicubic: (sx: CGFloat, sy: CGFloat, filter: CIFilter)?

    // Only the finder needs the bracketed chart. Both charts cover the
    // whole illuminant range so moving AWB doesn't cause GPU readbacks.
    private var scanChart: (stock: FilmStock, process: PhotoRecipe.Process, registered: Bool,
                            pro: PhotoRecipe.Pro, samples: [SIMD4<Float>])?
    private var grayChart: (stock: FilmStock, process: PhotoRecipe.Process, registered: Bool, filter: FilmFilter?, tint: Int,
                            columns: Int, samples: [SIMD4<Float>])?

    private struct GrainKey: Equatable {
        let stock: FilmStock
        let process: PhotoRecipe.Process
        let seed: UInt32
        let gate: CGRect
        let aspect: CGFloat
        let extent: CGRect
        let minimum: Bool
    }

    // Only the tile, transform and gain are independent of scene content.
    // Keep one lazy graph per renderer, never a frame, envelope or full-size bitmap.
    private var grainPattern: (key: GrainKey, field: CIImage)?
    private static let neutralVectors = [
        "inputRVector": CIVector(x: -0.5, y: 0, z: 0, w: 0),
        "inputGVector": CIVector(x: 0, y: -0.5, z: 0, w: 0),
        "inputBVector": CIVector(x: 0, y: 0, z: -0.5, w: 0),
        "inputBiasVector": CIVector(x: 0.5, y: 0.5, z: 0.5, w: 0)
    ]

    private func grainField(recipe: PhotoRecipe, quality: FinderQuality, gate: CGRect, aspect: CGFloat,
                            extent: CGRect) throws -> CIImage {
        let key = GrainKey(stock: recipe.stock, process: recipe.process, seed: recipe.seed, gate: gate,
                           aspect: aspect, extent: extent, minimum: !recipe.process.usesDensityGrain && quality == .minimum)
        if let grainPattern, grainPattern.key == key { return grainPattern.field }
        let field: CIImage
        if recipe.process.usesDensityGrain {
            field = try GrainField.shared.get().noise(stock: recipe.stock, seed: recipe.seed,
                                                      gate: gate, aspect: aspect, extent: extent)
        } else {
            field = FilmGrain.replay(recipe: recipe, shortSide: min(gate.width, gate.height),
                                     extent: extent, minimum: key.minimum)
        }
        grainPattern = (key, field)
        return field
    }

    private func addPrintGrain(_ encoded: CIImage, field: CIImage, exposure: CIImage, stock: FilmStock,
                               quality: FinderQuality, curve: Data, contextSpace: CGColorSpace) -> CIImage {
        var field = field
        if quality != .minimum {
            // Modulate the noise around the neutral 0.5 overlay value using
            // the three film-layer density curves. Keep all intermediate
            // components nonnegative, including on fixed-range renderers.
            let envelope = exposure.applyingFilter("CIColorCurves", parameters: [
                "inputColorSpace": contextSpace, "inputCurvesDomain": CameraColor.curvesDomain,
                "inputCurvesData": curve
            ])
            let neutral = envelope.applyingFilter("CIColorMatrix", parameters: Self.neutralVectors)
            field = field.applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: envelope])
                // Not CIAdditionCompositing: that sums the opacities as well, and
                // every later blend then divides by 2 and overflows.
                .applyingFilter("CILinearDodgeBlendMode", parameters: [kCIInputBackgroundImageKey: neutral])
        }
        // A silver image has a single density layer. Reuse the same grain
        // deviation for every channel to keep neutral output achromatic.
        if stock == .triX400 {
            let silver = CIVector(x: 0, y: 1, z: 0, w: 0)
            field = field.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": silver, "inputGVector": silver, "inputBVector": silver
            ])
        }
        return field.applyingFilter("CIOverlayBlendMode", parameters: [kCIInputBackgroundImageKey: encoded])
            .applyingFilter("CISRGBToneCurveToLinear").cropped(to: encoded.extent)
    }

    func image(_ input: CIImage, recipe: PhotoRecipe, quality: FinderQuality) throws -> CIImage {
        let source = try framedLight(input, recipe: recipe, longEdge: quality.longEdge)
        return try develop(filmLight: source, recipe: recipe, quality: quality, frameSize: source.extent.size,
                           clippedHighlights: recipe.signal == .photo)
    }

    /// Only an aspect transition needs pixels outside the selected aperture.
    /// At rest, crop before reduction and development so the visible picture
    /// gets the entire resolution budget and off-frame lights cannot bleed in.
    func finderImage(_ input: CIImage, recipe: PhotoRecipe, quality: FinderQuality,
                     fullField: Bool = false) throws -> CIImage {
        guard fullField else { return try image(input, recipe: recipe, quality: quality) }
        let field = PhotoAspect.sharedCrop(in: input.extent.size, portrait: recipe.portrait,
                                           sharedAspect: recipe.sharedAspect, zoom: recipe.cropZoom)
        let source = try framedLight(input, recipe: recipe, longEdge: quality.longEdge, crop: field)
        // Grain and halation are measured against the visible film aperture.
        let aperture = recipe.aspect.crop(in: source.extent.size, portrait: recipe.portrait)
        return try develop(filmLight: source, recipe: recipe, quality: quality, frameSize: aperture.size,
                           clippedHighlights: recipe.signal == .photo, gateOrigin: aperture.origin)
    }

    /// Determine the gate on the original pixel grid for every rendition.
    /// Scaling before the crop changes the shared aperture and can leave
    /// fractional pixels along the short side of the thumbnail.
    func framedLight(_ input: CIImage, recipe: PhotoRecipe, longEdge: CGFloat?, crop: CGRect? = nil) throws -> CIImage {
        let extent = input.extent
        guard !extent.isEmpty, !extent.isInfinite else { throw CameraPhotoError.processing }
        let crop = crop ?? recipe.aspect.crop(in: extent.size, portrait: recipe.portrait,
                                              sharedAspect: recipe.sharedAspect, zoom: recipe.cropZoom)
        guard !crop.isEmpty else { throw CameraPhotoError.processing }
        let gate = crop.offsetBy(dx: extent.minX, dy: extent.minY)
        var source = gate == extent ? input : input.cropped(to: gate)
        if gate.origin != .zero {
            source = source.transformed(by: .init(translationX: -gate.minX, y: -gate.minY))
        }
        if recipe.mirror { source = source.oriented(.upMirrored) }
        let light = CameraColor.filmInput(source, recipe: recipe)
        guard let longEdge, max(crop.width, crop.height) > longEdge else { return light }
        let scale = longEdge / max(crop.width, crop.height)
        let target = CGRect(x: 0, y: 0, width: max(1, (crop.width * scale).rounded()),
                            height: max(1, (crop.height * scale).rounded()))
        return try reduce(light, scale: scale, target: target)
    }

    /// CI can fuse an affine transform into the camera sampler, interpolating
    /// Log, HLG or ICC-encoded values before decoding. Sample pixel centres
    /// independently for the first 2x reduction so only a quarter-sized
    /// intermediate is needed for a typical 4K finder frame.
    private func reduce(_ light: CIImage, scale: CGFloat, target: CGRect) throws -> CIImage {
        let sx = target.width / light.extent.width
        let sy = target.height / light.extent.height
        if scale > 0.5 {
            // Rounding to whole pixels can change one axis independently.
            // Preserve the bicubic neighbourhood even just above half size.
            let filter: CIFilter
            if let bicubic, bicubic.sx == sx, bicubic.sy == sy {
                filter = bicubic.filter
            } else {
                guard let created = CIFilter(name: "CIBicubicScaleTransform", parameters: [
                    "inputScale": sy, "inputAspectRatio": sx / sy, "inputB": 1.0 / 3, "inputC": 1.0 / 3
                ]) else { throw CameraPhotoError.processing }
                bicubic = (sx, sy, created)
                filter = created
            }
            filter.setValue(light.clampedToExtent(), forKey: kCIInputImageKey)
            // The immutable output owns its input. The reusable filter must
            // release the capture buffer even when rendering is abandoned.
            defer { filter.setValue(nil, forKey: kCIInputImageKey) }
            guard let output = filter.outputImage else { throw CameraPhotoError.processing }
            return output.cropped(to: target)
        }
        let pixels = light.clampedToExtent().samplingNearest()
        func tap(_ x: CGFloat, _ y: CGFloat) -> CIImage {
            pixels.transformed(by: CGAffineTransform(a: 0.5, b: 0, c: 0, d: 0.5, tx: x, ty: y),
                               highQualityDownsample: false)
        }
        func average(_ a: CIImage, _ b: CIImage) -> CIImage {
            a.applyingFilter("CIDissolveTransition", parameters: [kCIInputTargetImageKey: b, kCIInputTimeKey: 0.5])
        }
        // A quarter output pixel offsets each tap by half an input pixel.
        // Extend the last row/column for odd crops without shifting the gate.
        let bounds = light.extent.applying(.init(scaleX: 0.5, y: 0.5)).integral
        let half = average(average(tap(-0.25, -0.25), tap(0.25, -0.25)),
                           average(tap(-0.25, 0.25), tap(0.25, 0.25))).cropped(to: bounds)
        // Prevent CI from folding the remaining resize back into the source reads.
        return half.insertingIntermediate(cache: false).clampedToExtent()
            .transformed(by: .init(scaleX: 2 * sx, y: 2 * sy), highQualityDownsample: true).cropped(to: target)
    }

    /// Input is CameraColor.filmInput, resolved once before downsampling.
    /// Full frame size keeps the optical scale stable for striped file exports.
    func develop(filmLight source: CIImage, recipe: PhotoRecipe, quality: FinderQuality, frameSize: CGSize,
                 clippedHighlights: Bool, contextSpace: CGColorSpace = CameraColor.working,
                 gateOrigin: CGPoint = .zero, sourceAspect: CGFloat? = nil,
                 comparison: ((CIImage) -> FilmHalation)? = nil) throws -> CIImage {
        // Crop, camera colour management, tint and lens filters are shared.
        // A user LUT owns the entire look, including the display transform.
        // Branch before touching the emulsion, grain or viewing resources.
        if let lut = recipe.sceneLUT {
            return try filtered(CameraColor.adaptedLight(source, recipe: recipe), with: lut)
        }
        let response = try FilmStockResponse.response(for: recipe)
        let shortSide = min(frameSize.width, frameSize.height)
        let noise = try grainField(recipe: recipe, quality: quality,
                                   gate: CGRect(origin: gateOrigin, size: frameSize),
                                   aspect: sourceAspect ?? recipe.aspect.ratio(portrait: recipe.portrait),
                                   extent: source.extent)
        func logExposure() -> CIImage {
            let light = CameraColor.adaptedLight(source, recipe: recipe)
            // Project signed RGB onto Y before the bounded highlight blends.
            let silver = recipe.stock == .triX400 && recipe.process != .original
            let incident = silver ? CameraColor.silverLight(light) : light
            let shared = silver ? nil : comparison?(light)
            let field = shared ?? FilmHalation(light: incident, profile: .init(recipe), shortSide: shortSide,
                                              quality: quality, clippedHighlights: clippedHighlights)
            let exposed = field.exposure(for: recipe.stock)
            return CameraColor.logCoordinates(silver ? CameraColor.silverLight(exposed) : exposed,
                                              contextSpace: contextSpace)
        }
        func legacyReflection(_ layers: CIImage, white: SIMD3<Float>) -> CIImage {
            let profile = FilmHalation.Profile(recipe)
            // Even the widest bounce is too small to reach another pixel.
            // Downsampling a tiny image would instead invent a broad halo.
            guard profile.firstBounce(shortSide: shortSide) * sqrt(3) >= 0.25 else { return layers }
            return FilmHalation(light: layers, profile: profile, shortSide: shortSide,
                                quality: quality, clippedHighlights: clippedHighlights,
                                diffuseWhite: white).exposure(for: recipe.stock)
        }
        let coordinates: CIImage
        switch response.development {
        case .spectral(let film):
            let layers = try film.exposeScene(source, recipe: recipe, gate: CGRect(origin: gateOrigin, size: frameSize))
            let exposure = try film.reflected(layers, stock: recipe.stock, shortSide: shortSide,
                                                quality: quality, clipped: clippedHighlights)
            coordinates = try film.develop(exposure, shortSide: shortSide, quality: quality, contextSpace: contextSpace)
        case .negative(let film):
            let light = CameraColor.adaptedLight(source, recipe: recipe)
            let layers = try film.layerExposure(light, contextSpace: contextSpace)
            let exposure = legacyReflection(layers, white: film.diffuseWhite)
            let dyes = film.develop(exposure, shortSide: shortSide, quality: quality, contextSpace: contextSpace)
            coordinates = recipe.process == .layered ? film.grained(dyes, field: noise, contextSpace: contextSpace) : dyes
        case .density(let transform):
            coordinates = try transform.apply(logExposure(), contextSpace: contextSpace)
        case .combined:
            coordinates = logExposure()
        }
        let printImage: CIImage
        if case .combined(let curve) = response.development {
            let encoded = try response.encodedPrint(coordinates)
            printImage = addPrintGrain(encoded, field: noise, exposure: coordinates, stock: recipe.stock,
                                       quality: quality, curve: curve, contextSpace: contextSpace)
        } else {
            let dyes: CIImage
            if let deviation = response.deviation {
                dyes = try GrainField.shared.get().apply(to: coordinates, noise: noise, deviation: deviation,
                                                         contextSpace: contextSpace)
            } else {
                dyes = coordinates
            }
            printImage = try response.linearPrint(dyes, contextSpace: contextSpace).cropped(to: source.extent)
        }
        var result = printImage
        if let pro = recipe.pro, pro.autoCorrectScan, recipe.stock.balanceKelvin != nil {
            let samples = try scanSamples(recipe: recipe, pro: pro, response: response)
            result = CameraColor.correctedScan(printImage, samples: samples, recipe: recipe)
        }
        return try finishPrint(result, recipe: recipe, contextSpace: contextSpace)
    }

    /// Only simulated stocks reach this stage. The LUT branches below are
    /// strictly for reproducing shots made with older print-filter recipes.
    func finishPrint(_ print: CIImage, recipe: PhotoRecipe, contextSpace: CGColorSpace = CameraColor.working) throws -> CIImage {
        if let lut = recipe.lut, lut.profile == .printLogToRec709 || lut.profile == .appleLogToAppleLog {
            let graded = try filtered(print, with: lut)
            if lut.profile == .printLogToRec709 { return graded }
            // A creative look can tone a silver print or raise it above white.
            // Only the ungraded silver axis qualifies for the 1D shortcut.
            return try FilmLayers.displayLight(graded, silver: false, contextSpace: contextSpace)
        }
        var viewed = print
        if recipe.process == .spectral {
            viewed = try FilmLayers.displayLight(print, silver: recipe.stock == .triX400, contextSpace: contextSpace)
        }
        guard let archived = recipe.lut else { return viewed }
        return try filtered(viewed, with: archived)
    }

    private func filtered(_ image: CIImage, with lut: CameraLUT) throws -> CIImage {
        if filterCube?.id != lut.id || filterCube?.input != lut.conversion?.input || filterCube?.profile != lut.profile {
            filterCube = (lut.id, lut.conversion?.input, lut.profile, try lut.cube())
        }
        guard let filterCube else { throw CameraPhotoError.processing }
        return try lut.apply(image, cube: filterCube.cube)
    }

    private func scanSamples(recipe: PhotoRecipe, pro: PhotoRecipe.Pro, response: FilmStockResponse) throws -> [SIMD4<Float>] {
        if let scanChart, scanChart.stock == recipe.stock, scanChart.process == recipe.process,
           scanChart.registered == recipe.usesDataSheet, scanChart.pro == pro { return scanChart.samples }
        let samples = try printReferences(CameraColor.scanReferences(recipe), recipe: recipe, response: response)
        scanChart = (recipe.stock, recipe.process, recipe.usesDataSheet, pro, samples)
        return samples
    }

    /// Scene stops above a neutral card required for 18% linear print Y.
    /// Invert the curve because print brightness varies nonlinearly with
    /// exposure. The stock's box speed doesn't set the sensor gain.
    func middleGrayOffset(recipe: PhotoRecipe, duv: Float? = nil) throws -> Float {
        let loss = Float(recipe.pro?.filter.stopLoss ?? 0) + Float(recipe.pro?.nd.rawValue ?? 0)
        // An arbitrary output LUT cannot define the camera exposure target.
        // Meter the scene at 18% with only the photographer's optical losses.
        if recipe.sceneLUT != nil { return loss + Float(recipe.filmExposure?.opticalLoss ?? 0) }
        // Bracket as far as the old tables' exposure ceiling (11.52 at +6).
        // A strong colour cast plus scan correction can need more than +3.
        let steps = -24...48
        let filter = recipe.pro?.filter
        if grayChart?.stock != recipe.stock || grayChart?.process != recipe.process ||
            grayChart?.registered != recipe.usesDataSheet || grayChart?.filter != filter || grayChart?.tint != recipe.tint {
            // Shift the bracket by the glass loss. This cancels ND
            // in the chart, so ND does not need its own cache entry.
            // A nil filter (Auto) and clear glass (Pro) differ in colour balance.
            let stops = steps.map { loss + Float($0) / 8 }
            let cards = CameraColor.scanReferences(recipe, stops: stops, tint: recipe.tint)
            let samples = try printReferences(cards, recipe: recipe, response: FilmStockResponse.response(for: recipe))
            grayChart = (recipe.stock, recipe.process, recipe.usesDataSheet, filter, recipe.tint, Int(cards.extent.width), samples)
        }
        // Apply the independent optical and reciprocity losses after chart
        // calibration. Reusing the chart avoids a readback on every Av/Tv step.
        let totalLoss = loss + Float(recipe.filmExposure?.loss ?? 0)
        guard let grayChart else { return totalLoss }
        let kelvin = recipe.whiteBalanceKelvin
        let position = CameraColor.ScanPosition(kelvin, duv: duv ?? recipe.illuminantOffset,
                                                columns: grayChart.columns, first: grayChart.columns == 1 ? 0 : 1)
        var gain = SIMD4<Float>(repeating: 1)
        if let pro = recipe.pro, pro.autoCorrectScan, recipe.stock.balanceKelvin != nil {
            let samples = try scanSamples(recipe: recipe, pro: pro, response: FilmStockResponse.response(for: recipe))
            gain = CameraColor.scanGain(samples: samples, recipe: recipe)
        }
        let luminance = SIMD4(SIMD3<Float>(CameraColor.rec2020ToXYZ.transpose[1]), 0) * gain
        var previous: Float = 0
        for (row, step) in steps.enumerated() {
            let base = row * grayChart.columns
            let y = simd_dot(position.sample(grayChart.samples, base: base), luminance)
            if row > 0, previous < 0.18, y >= 0.18 {
                let fraction = (0.18 - previous) / (y - previous)
                return totalLoss + (Float(step - 1) + fraction) / 8
            }
            previous = y
        }
        // Never extrapolate a flat or clipped print beyond the bracket.
        return totalLoss
    }

    /// Print uniform patches without grain or spatial effects. Resolve the
    /// small chart separately so a crop of the photo cannot clip its reference.
    private func printReferences(_ cards: CIImage, recipe: PhotoRecipe, response: FilmStockResponse) throws -> [SIMD4<Float>] {
        let coordinates: CIImage
        switch response.development {
        case .spectral(let film):
            let layers = try film.layerExposure(cards)
            coordinates = try film.develop(layers, shortSide: 1, quality: .minimum, contextSpace: CameraColor.working)
        case .negative(let film):
            let layers = try film.layerExposure(cards, contextSpace: CameraColor.working)
            coordinates = film.develop(layers, shortSide: 1, quality: .minimum, contextSpace: CameraColor.working)
        case .density(let transform):
            let incident = recipe.stock == .triX400 ? CameraColor.silverLight(cards) : cards
            coordinates = try transform.apply(CameraColor.logCoordinates(incident), contextSpace: CameraColor.working)
        case .combined:
            coordinates = CameraColor.logCoordinates(cards)
        }
        let image = try response.linearPrint(coordinates, contextSpace: CameraColor.working)
        let columns = Int(cards.extent.width)
        var samples = [SIMD4<Float>](repeating: .zero, count: columns * Int(cards.extent.height))
        // A failed warm-up must not cache a zero-filled chart for every
        // subsequent camera visit. Checked submission lets the finder retry.
        try samples.withUnsafeMutableBytes { bytes in
            try NegativePixels.renderBitmap(image, context: Self.photoContext, toBitmap: bytes.baseAddress!,
                                            rowBytes: columns * MemoryLayout<SIMD4<Float>>.stride,
                                            bounds: cards.extent, format: .RGBAf, colorSpace: CameraColor.working)
        }
        return samples
    }

    func frame(_ photo: CIImage, stock: FilmStock, position: RollPosition, portrait: Bool,
               edgePosition: FilmEdgePosition = .automatic, edgeWidth: FilmEdgeWidth = .slim,
               process: PhotoRecipe.Process = .spectral, lut: CameraLUT? = nil) throws -> CIImage {
        try border.adding(to: photo, stock: stock, frame: position.frame, portrait: portrait,
                          edgePosition: edgePosition, edgeWidth: edgeWidth, process: process,
                          lut: FilmBorder.LUTMark(lut, position: position))
    }

    private static let log = Logger(subsystem: "com.rasteaks.FFFilm", category: "CameraExposure")

    // A failed optional measurement must never prevent staging a captured
    // original, or cause the save queue to retry a valid exposure forever.
    @concurrent static func finderReference(_ image: CIImage, recipe: PhotoRecipe) async -> CameraExposureReference? {
        do {
            return try CameraExposureReference(image: image, recipe: recipe, context: photoContext)
        } catch {
            log.warning("Finder measurement unavailable. Preserving native exposure.")
            return nil
        }
    }

    @concurrent static func captureReference(_ capture: CameraCapture, recipe: PhotoRecipe,
                                              observers: [CameraObserver.Entry] = []) async
        -> CameraCapture.Reference {
        guard recipe.signal.isRAW else {
            guard let finder = capture.finder else { return (nil, nil) }
            return (await finderReference(finder, recipe: recipe), nil)
        }
        guard let filter = CIRAWFilter(imageData: capture.data, identifierHint: nil) else { return (nil, nil) }
        let observer = observers.first {
            $0.capture.speed == capture.speedPriority && $0.capture.matches(filter)
        }.map { CameraObserver(id: $0.id, stocks: $0.stocks) }
        // Even without a qualified video frame, keep the native file scale
        // on a linear decode. A failed match cannot re-enable shadow bias.
        let native = CameraExposureReference(linearEV: filter.baselineExposure + filter.exposure)
        // Resolve a RAW pair once, off the camera and main queues. The
        // journal then replays the same scale for review, retries and export,
        // even if the next shot has refined the live preview response.
        do {
            guard let finder = capture.finder,
                  let raw = CameraColor.rawLight(filter, sampleLongEdge: 512, linearEV: 0),
                  let match = try CameraExposureReference.measure(finder: finder, raw: raw, recipe: recipe,
                      context: photoContext, capture: capture)
            else { return (native, observer) }
            if let response = match.response { capture.calibrated?(response) }
            return (match.exposure, observer)
        } catch {
            log.warning("RAW registration unavailable. Preserving native exposure.")
            return (native, observer)
        }
    }

    private func stillSource(_ url: URL, recipe: PhotoRecipe) throws -> CIImage {
        let ev = recipe.finderLight?.linearEV
        guard let input = CameraColor.source(url, signal: recipe.signal, linearEV: ev) else { throw CameraPhotoError.original }
        guard ev == nil, let finder = recipe.finderLight, !recipe.signal.isVideo,
              let probe = CameraColor.source(url, signal: recipe.signal, sampleLongEdge: 512) else { return input }
        do {
            let still = try CameraExposureReference(image: probe, recipe: recipe, context: Self.photoContext)
            return try finder.matching(still, to: input)
        } catch {
            Self.log.warning("Still measurement unavailable. Preserving native exposure.")
            return input
        }
    }

    private func stagedRecipe(_ shot: CameraShot, source: URL) throws -> PhotoRecipe {
        var recipe = shot.recipe
        if let lut = recipe.lut, lut.pixels == nil {
            recipe.lut = try lut.loaded(from: source.deletingLastPathComponent().appending(path: CameraLUT.snapshot))
        }
        return recipe
    }

    /// Identifies a stored photo. Same crop, look and edge as its final version.
    func preview(shot: CameraShot, source url: URL, longEdge: CGFloat) throws -> CGImage {
        let recipe = try stagedRecipe(shot, source: url)
        let input = try stillSource(url, recipe: recipe)
        let source = try framedLight(input, recipe: recipe, longEdge: longEdge)
        let photo = try develop(filmLight: source, recipe: recipe, quality: .reduced, frameSize: source.extent.size,
                                clippedHighlights: recipe.signal == .photo)
        // Decoding and LUT setup can outlive the review row. Avoid drawing
        // and reading back its rails once the row has disappeared.
        try Task.checkCancellation()
        let framed = try frame(photo, stock: shot.recipe.stock, position: shot.position,
                               portrait: shot.recipe.portrait, edgePosition: shot.recipe.edgePosition,
                               edgeWidth: shot.recipe.edgeWidth, process: shot.recipe.process, lut: recipe.sceneLUT)
        try Task.checkCancellation()
        guard let bitmap = Self.photoContext.createCGImage(framed, from: framed.extent, format: .RGBA8,
                                                           colorSpace: CameraColor.display) else {
            throw CameraPhotoError.processing
        }
        return bitmap
    }

    private static func makePhotoContext(memoryMB: Int) -> CIContext {
        CIContext(options: [.workingColorSpace: CameraColor.working, .workingFormat: CIFormat.RGBAh,
                            .cacheIntermediates: false, .memoryTarget: memoryMB])
    }

    private static let photoContext = makePhotoContext(memoryMB: 128)
    private static let largePrintContext = makePhotoContext(memoryMB: 448)

    private static func encodingContext(for size: CGSize) -> CIContext {
        // At 48 MP the rails can take an 8064-pixel sensor past 8192.
        // Larger tiles avoid re-evaluating the RAW and diffusion graph for
        // overlapping regions. Keep the small budget on constrained devices.
        guard max(size.width, size.height) > 8192 else { return photoContext }
        #if !targetEnvironment(simulator)
        guard os_proc_available_memory() >= 2 * 1024 * 1024 * 1024 else { return photoContext }
        #endif
        return largePrintContext
    }

    /// Only rendered copies get the crop, look and upright orientation. Hand the
    /// original file to PhotoKit unchanged, including its capture metadata.
    func render(shot: CameraShot, source url: URL) throws -> [URL] {
        let folder = url.deletingLastPathComponent()
        let recipe = try stagedRecipe(shot, source: url)
        let input = try stillSource(url, recipe: recipe)
        let photo = try image(input, recipe: recipe, quality: .finalPhoto)
        // Reuse the developed pixels across both encoders without a CGImage
        // readback and re-upload. CI may evict this intermediate, in which case
        // the same seed and gate reproduce the same image. Don't ask for a
        // full-frame cache above 64 MB (a 48 MP RGBAh surface alone is 384 MB).
        let cachePair = recipe.savePlain && photo.extent.width * photo.extent.height <= 8_000_000
        let plain = cachePair ? photo.insertingIntermediate(cache: true) : photo
        // Carry measured exposure through to the processed copies. Never
        // copy the sensor orientation, dimensions, embedded preview or GPS.
        let sourceExif = input.properties[kCGImagePropertyExifDictionary as String] as? [String: Any] ?? [:]
        let keys = [kCGImagePropertyExifExposureTime as String, kCGImagePropertyExifFNumber as String,
                    kCGImagePropertyExifISOSpeedRatings as String, kCGImagePropertyExifFocalLength as String,
                    kCGImagePropertyExifFocalLenIn35mmFilm as String, kCGImagePropertyExifDateTimeOriginal as String,
                    kCGImagePropertyExifExposureBiasValue as String, kCGImagePropertyExifLensModel as String]
        let exif = sourceExif.filter { keys.contains($0.key) }
        let name = shot.printName
        var files: [URL] = []
        // A retry starts from the immutable source. Keep only complete
        // renditions, including when HEIF failed or the second encode ran
        // out of space. Never register the original or a pre-existing path.
        var unfinished: [URL] = []
        defer {
            for file in unfinished { try? FileManager.default.removeItem(at: file) }
        }
        let compression = CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String)
        func write(_ pixels: CIImage, suffix: String) throws {
            let context = Self.encodingContext(for: pixels.extent.size)
            let image = pixels.settingProperties([kCGImagePropertyExifDictionary as String: exif])
            let file = folder.appendingPathComponent(name + suffix)
            let heic = file.appendingPathExtension("heic")
            if !FileManager.default.fileExists(atPath: heic.path) { unfinished.append(heic) }
            do {
                try context.writeHEIF10Representation(of: image, to: heic, colorSpace: CameraColor.display,
                                                      options: [compression: 0.97])
                files.append(heic)
            } catch let error as CocoaError where error.code == .fileWriteOutOfSpace {
                // A full disk cannot be fixed by silently reducing fidelity.
                throw error
            } catch {
                // The 10-bit encoder isn't available on every device or image size.
                let jpeg = file.appendingPathExtension("jpg")
                if !FileManager.default.fileExists(atPath: jpeg.path) { unfinished.append(jpeg) }
                try context.writeJPEGRepresentation(of: image, to: jpeg, colorSpace: CameraColor.display,
                                                    options: [compression: 0.97])
                files.append(jpeg)
            }
        }
        try autoreleasepool {
            // A still advances the edge number. Do not pin full-size rails
            // in the long-lived preview cache or during the plain encode.
            let framed = try FilmBorder().adding(to: plain, stock: recipe.stock, frame: shot.position.frame,
                                                 portrait: recipe.portrait, edgePosition: recipe.edgePosition,
                                                 edgeWidth: recipe.edgeWidth, process: recipe.process,
                                                 lut: FilmBorder.LUTMark(recipe.sceneLUT, position: shot.position))
            try write(framed, suffix: "")
        }
        if recipe.savePlain { try autoreleasepool { try write(plain, suffix: "-plain") } }
        unfinished.removeAll { files.contains($0) }
        if recipe.saveOriginal { files.append(url) }
        return files
    }
}
#endif
