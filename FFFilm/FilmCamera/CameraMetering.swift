#if os(iOS)
import CoreGraphics
import CoreImage
import CoreVideo
import Foundation

nonisolated enum CameraMeteringMode: String, CaseIterable, Sendable {
    case spot, wide, partial, average, smart

    var nameKey: String { "camera.metering." + rawValue }
    var hasMovableRegion: Bool { self == .spot || self == .partial || self == .wide }

    /// Fractions of the composed picture, including any software zoom. Keep
    /// the area constant at the edge by sliding the rectangle back inside.
    func region(in field: CGRect, at point: CGPoint) -> CGRect? {
        let fraction: CGFloat
        switch self {
        case .spot: fraction = 0.12
        case .wide: fraction = 0.8
        case .partial: fraction = 0.32
        case .average: return field
        case .smart: return nil
        }
        let width = field.width * fraction
        let height = field.height * fraction
        return CGRect(x: min(field.maxX - width, max(field.minX, point.x - width / 2)),
                      y: min(field.maxY - height, max(field.minY, point.y - height / 2)),
                      width: width, height: height)
    }
}

/// Normalized in the unrotated, unmirrored video buffer. Smart leaves the
/// extent of the metering area and face priority to the camera.
nonisolated enum CameraMeteringTarget: Equatable, Sendable {
    case smart(CGPoint)
    case region(CGRect)

    static let center = CGPoint(x: 0.5, y: 0.5)

    func nativeRegion(minimum: CGSize) -> CGRect? {
        guard case .region(let rect) = self, rect.width >= minimum.width,
              rect.height >= minimum.height else { return nil }
        return rect
    }
}

/// The finder prepares this table once per film. The capture queue only
/// interpolates stops, even with the histogram hidden or the finder covered.
nonisolated struct CameraFilmReference: Equatable, Sendable {
    let stock: FilmStock
    private let offsets: [Float]

    init(stock: FilmStock, renderer: FilmPhotoRenderer) throws {
        self.stock = stock
        // Auto has no glass or scan correction. A neutral, grainless card
        // needs the current development process but no capture geometry.
        var recipe = PhotoRecipe(stock: stock, aspect: .classic, portrait: false, mirror: false,
                                 savePlain: false, saveOriginal: false, seed: 0)
        if recipe.variesWithIlluminant {
            offsets = try CameraColor.scanTemperatures.map { kelvin in
                recipe.whiteBalanceKelvin = kelvin
                return try renderer.middleGrayOffset(recipe: recipe)
            }
        } else {
            offsets = [try renderer.middleGrayOffset(recipe: recipe)]
        }
    }

    func offset(at kelvin: Float) -> Float {
        if offsets.count == 1 { return offsets[0] }
        let position = CameraColor.scanPosition(kelvin, columns: offsets.count, firstColumn: 0)
        let start = offsets[position.lower]
        return start + (offsets[position.upper] - start) * position.fraction
    }
}

/// Owns the film bias and regional trim separately from the photographer's
/// dial. Only this state, on the capture queue, decides the device bias.
nonisolated struct CameraExposureMeter {
    private enum Phase { case tracking, settling, locked }

    private var phase = Phase.tracking
    private var filmOffset: Float = 0
    private var area: CameraSampleMeter?
    private var nextIlluminant: TimeInterval = 0

    var needsSample: Bool { phase != .locked && area?.needsSample == true }

    mutating func configure(_ values: CameraControls, previous: CameraControls, kelvin: Float,
                            customExposure: Bool, supportsAE: Bool, range: ClosedRange<Float>) -> Float {
        let newLock = values.lock != previous.lock
        if newLock { phase = values.lock == nil ? .tracking : .settling }
        if let manual = values.manual {
            self = Self()
            // Only compensate the colour glass on AE-only lenses. Simulated
            // ND must still reduce exposure, and Pro never applies film AE.
            let bias = customExposure || !supportsAE ? 0 : Float(manual.filter.stopLoss)
            return min(range.upperBound, max(range.lowerBound, bias))
        }
        guard supportsAE else { self = Self(); return 0 }
        // AE lock freezes both automatic terms. A deliberate turn of the
        // user's dial can still change the locked exposure.
        guard phase != .locked else { return targetBias(values.bias, range: range) }
        let changedFilm = values.film?.stock != previous.film?.stock
        if changedFilm || newLock || previous.manual != nil {
            filmOffset = values.film?.offset(at: kelvin) ?? 0
        }
        switch values.metering {
        case .smart:
            // Preserve the system's weighting, including any faces.
            area = nil
        case .region(let rect):
            if area?.region != rect || values.zoom != previous.zoom {
                area = CameraSampleMeter(region: rect)
            } else if changedFilm || newLock || values.bias != previous.bias {
                area?.remeasure()
            }
        }
        return targetBias(values.bias, range: range)
    }

    mutating func didLock(_ held: CameraLock) {
        phase = held.contains(.exposure) ? .locked : .tracking
    }

    private func targetBias(_ dial: Float, range: ClosedRange<Float>) -> Float {
        min(range.upperBound, max(range.lowerBound, dial + filmOffset + (area?.correction ?? 0)))
    }

    /// Called only on a frame that reflects the preceding bias request.
    /// Colour temperature can move the base but must not keep restarting
    /// a pending exposure lock or shutter while the white balance settles.
    mutating func update(_ buffer: CVPixelBuffer, time: TimeInterval, controls: CameraControls,
                         kelvin: Float, range: ClosedRange<Float>, waiting: Bool,
                         previewCorrection: Float = 0) -> Float? {
        guard controls.manual == nil, phase != .locked else { return nil }
        let settling = waiting || phase == .settling
        if !settling, time >= nextIlluminant, let film = controls.film {
            nextIlluminant = time + 0.25
            let updated = film.offset(at: kelvin)
            // Don't chase AWB noise or reapply the same bias at the rail.
            if abs(updated - filmOffset) >= 0.02 {
                let old = targetBias(controls.bias, range: range)
                filmOffset = updated
                let target = targetBias(controls.bias, range: range)
                if target != old {
                    area?.remeasure()
                    return target
                }
            }
        }
        return area?.update(buffer, time: time, bias: controls.bias + filmOffset, range: range,
                            previewCorrection: previewCorrection, settling: settling)
    }
}

/// The device ROI starts AE near its target. Only the remaining difference
/// between the measured light and the film's neutral input needs correcting.
nonisolated struct CameraSampleMeter {
    let region: CGRect
    private(set) var correction: Float = 0
    private(set) var needsSample = true
    private var nextSample: TimeInterval = 0
    private var settlingSteps = 0

    init(region: CGRect) {
        self.region = region
    }

    mutating func remeasure() {
        needsSample = true
        nextSample = 0
        settlingSteps = 0
    }

    /// Both Pro's readout and Auto's feedback loop sample exactly the same
    /// linear light. Only Auto is allowed to issue a new exposure request.
    func meanLight(_ buffer: CVPixelBuffer, previewCorrection: Float) -> Float? {
        guard let samples = Self.linearSamples(buffer, region: region, count: 32) else { return nil }
        return samples.reduce(0, +) / Float(samples.count) * exp2(previewCorrection)
    }

    mutating func update(_ buffer: CVPixelBuffer, time: TimeInterval, bias: Float, range: ClosedRange<Float>,
                         previewCorrection: Float = 0, settling: Bool = false) -> Float? {
        guard time >= nextSample else { return nil }
        nextSample = time + (settling ? 0.1 : 0.25)
        guard let level = meanLight(buffer, previewCorrection: previewCorrection) else { return nil }
        // Finish a new reading to about one SDR code around middle grey.
        // Once settled, leave small frame-to-frame variations alone.
        let tolerance: Float = needsSample ? 0.03 : 0.10
        needsSample = false
        // Bound the wait on a moving scene to five steps and one confirmed
        // sample. A failed buffer read never counts as confirmation.
        if !settling { settlingSteps = 0 }
        guard settlingSteps < 5 else { return nil }
        // Bias includes film and dial exactly once. The observed pixels
        // already include the last command and any previous regional trim.
        let error = log2(0.18 / max(level, 0.001)) + bias
        guard abs(error) > tolerance, !(level >= 0.99 && error > 0) else { return nil }
        let delta = min(1.5, max(-1.5, error * 0.8))
        let current = min(range.upperBound, max(range.lowerBound, bias + correction))
        let trim = min(3, max(-3, current - bias + delta))
        let target = min(range.upperBound, max(range.lowerBound, bias + trim))
        guard abs(target - current) > 0.02 else { return nil }
        correction = target - bias
        if settling { settlingSteps += 1 }
        needsSample = true
        return target
    }

    // For SDR video with 709 primaries and transfer, Core Image uses the
    // Core Media 709 power curve. Derive its exponent from the system profile
    // once. The inverse broadcast OETF differs, especially in the shadows.
    private static let coreMedia709Gamma: Float = {
        let space = CGColorSpace(name: CGColorSpace.coreMedia709)!
        let mid = CGColor(colorSpace: space, components: [0.5, 0.5, 0.5, 1])!
        let linear = mid.converted(to: CameraColor.working, intent: .relativeColorimetric, options: nil)
        return linear?.components.map { -log2(Float($0[1])) } ?? 1.9609375
    }()

    /// Equal-area samples before film simulation. Inverse transfer must
    /// precede the luminance sum. Decoding Y' as if it were a grey channel
    /// makes saturated subjects appear much too dark to the exposure loop.
    static func linearSamples(_ buffer: CVPixelBuffer, region: CGRect, count: Int) -> [Float]? {
        guard CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let format = CVPixelBufferGetPixelFormatType(buffer)
        let bgra = format == kCVPixelFormatType_32BGRA
        let video = format == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        guard bgra || video || format == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange else { return nil }
        let base = bgra ? CVPixelBufferGetBaseAddress(buffer) : CVPixelBufferGetBaseAddressOfPlane(buffer, 0)
        guard let base else { return nil }
        let stride = bgra ? CVPixelBufferGetBytesPerRow(buffer) : CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        let matrix = CVBufferCopyAttachment(buffer, kCVImageBufferYCbCrMatrixKey, nil)
        let bt601 = matrix.map { CFEqual($0, kCVImageBufferYCbCrMatrix_ITU_R_601_4) } == true
        let bt709 = matrix.map { CFEqual($0, kCVImageBufferYCbCrMatrix_ITU_R_709_2) } == true
        let chroma = !bgra && (bt601 || bt709) ? CVPixelBufferGetBaseAddressOfPlane(buffer, 1) : nil
        let chromaStride = chroma == nil ? 0 : CVPixelBufferGetBytesPerRowOfPlane(buffer, 1)
        let p3 = CVBufferCopyAttachment(buffer, kCVImageBufferColorPrimariesKey, nil)
            .map { CFEqual($0, kCVImageBufferColorPrimaries_P3_D65) } == true
        // Display P3 uses the sRGB curve even on a stream tagged with
        // 709 transfer. Match the actual CIImage used to develop the finder.
        let rec709 = !p3 && CVBufferCopyAttachment(buffer, kCVImageBufferTransferFunctionKey, nil)
            .map { CFEqual($0, kCVImageBufferTransferFunction_ITU_R_709_2) } == true

        func linear(_ code: Float) -> Float {
            let value = min(1, max(0, code))
            if rec709 { return pow(value, coreMedia709Gamma) }
            return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }

        func luminance(_ r: Float, _ g: Float, _ b: Float) -> Float {
            if p3 { return 0.2289746 * linear(r) + 0.6917385 * linear(g) + 0.0792869 * linear(b) }
            return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
        }

        var samples: [Float] = []
        samples.reserveCapacity(count * count)
        for row in 0..<count {
            let v = region.minY + (CGFloat(row) + 0.5) * region.height / CGFloat(count)
            let y = min(height - 1, Int(v * CGFloat(height)))
            let line = base.advanced(by: y * stride).assumingMemoryBound(to: UInt8.self)
            let uv = chroma?.advanced(by: (y / 2) * chromaStride).assumingMemoryBound(to: UInt8.self)
            for column in 0..<count {
                let u = region.minX + (CGFloat(column) + 0.5) * region.width / CGFloat(count)
                let x = min(width - 1, Int(u * CGFloat(width)))
                if bgra {
                    let pixel = line.advanced(by: x * 4)
                    samples.append(luminance(Float(pixel[2]) / 255, Float(pixel[1]) / 255, Float(pixel[0]) / 255))
                    continue
                }
                let luma = video ? (Float(line[x]) - 16) / 219 : Float(line[x]) / 255
                // An untagged YUV input has no known colour matrix. Keep
                // the neutral estimate without guessing the chroma encoding.
                guard let uv else { samples.append(linear(luma)); continue }
                let pair = (x / 2) * 2
                let cb = (Float(uv[pair]) - 128) / (video ? 224 : 255)
                let cr = (Float(uv[pair + 1]) - 128) / (video ? 224 : 255)
                if bt601 {
                    samples.append(luminance(luma + 1.402 * cr, luma - 0.344136 * cb - 0.714136 * cr, luma + 1.772 * cb))
                } else {
                    samples.append(luminance(luma + 1.5748 * cr, luma - 0.187324 * cb - 0.468124 * cr, luma + 1.8556 * cb))
                }
            }
        }
        return samples
    }
}

/// A processed SDR preview can tone-map away part of a manual exposure
/// change. Estimate only the missing stops, never apply shutter × ISO a
/// second time to a signal that already followed the sensor.
nonisolated struct CameraPreviewExposure {
    private struct Reading {
        let stops: Float
        let light: [Float]
        let correction: Float
    }

    private var reference: Reading?
    private var initialStops: Float?
    private var lastStops: Float?
    private var settlingUntil: TimeInterval = 0
    private(set) var correction: Float = 0

    /// The capture queue calls this only for confirmed custom exposures.
    /// Refresh the small reference grid while composing. During a dial turn,
    /// hold the pre-change grid through the ISP's first few frames.
    mutating func observe(light: [Float], meter: CameraMeter, time: TimeInterval) {
        guard let ev = meter.ev100 else { return }
        let stops = -ev
        let changed = lastStops.map { abs(stops - $0) > 0.03 } ?? false
        let total = stops - (initialStops ?? stops)
        if initialStops == nil { initialStops = stops }
        if changed { settlingUntil = time + 0.4 }
        lastStops = stops
        func bounded(_ value: Float, by change: Float) -> Float {
            change > 0 ? min(change, max(0, value)) : max(change, min(0, value))
        }
        // A clipped frame or a pan can prevent a new estimate throughout
        // the settling window. Never carry a correction from the opposite
        // direction (or a larger previous turn) into the next reference.
        correction = abs(total) < 0.03 ? 0 : bounded(correction, by: total)
        guard let reference, time < settlingUntil else {
            // Constant settings must leave changes in the scene alone.
            reference = Reading(stops: stops, light: light, correction: correction)
            return
        }

        guard abs(total) >= 0.03 else { return }
        let expected = stops - reference.stops
        // Reject clipped and near-black patches. The median tolerates a hand
        // entering the frame, while a wide spread indicates a changed scene.
        var deltas: [Float] = []
        for (before, after) in zip(reference.light, light)
            where before > 0.004 && before < 0.95 && after > 0.004 && after < 0.95 {
            deltas.append(log2(after / before))
        }
        guard deltas.count >= max(1, light.count / 4) else { return }
        deltas.sort()
        guard deltas[3 * deltas.count / 4] - deltas[deltas.count / 4] < 0.45 else { return }
        let residual = expected - deltas[deltas.count / 2]
        // Both this turn and the cumulative adjustment must follow the
        // direction and magnitude of the corresponding exposure change.
        let missing = abs(residual) < 0.08 ? 0 : bounded(residual, by: expected)
        correction = bounded(reference.correction + missing, by: total)
    }

    func applying(to image: CIImage) -> CIImage {
        guard correction != 0 else { return image }
        return image.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: correction])
    }
}
#endif
