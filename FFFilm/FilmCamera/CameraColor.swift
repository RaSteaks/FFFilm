#if os(iOS)
import CoreImage
import CoreVideo
import ImageIO
import simd
import UniformTypeIdentifiers

/// Inputs keep their capture metadata but converge on linear Apple Gamut
/// before exposure, spatial effects and the stock-specific lookup.
nonisolated enum CameraColor {
    static let working = CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020)!
    static let display = CGColorSpace(name: CGColorSpace.displayP3)!
    static let drawable = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)!

    // Apple Log Profile transfer function. An 18% reference maps to 0.48827246.
    static func encode(_ light: Double) -> Double {
        if light >= 0.01 { return 0.08550479 * log2(light + 0.00964052) + 0.69336945 }
        let toe = max(0, light + 0.05641088)
        return 47.28711236 * toe * toe
    }

    static func decode(_ code: Double) -> Double {
        if code >= encode(0.01) { return exp2((code - 0.69336945) / 0.08550479) - 0.00964052 }
        return sqrt(max(0, code) / 47.28711236) - 0.05641088
    }

    // BT.2100 inverse HLG OETF. Anchor 75% signal at diffuse white
    // (BT.2408). No display OOTF is applied to a scene-referred film input.
    static func hlgLight(_ code: Double) -> Double {
        if code <= 0.5 { return code * code / 3 }
        return (exp((code - 0.559910729529562) / 0.17883277) + 0.28466892) / 12
    }

    static func curve(_ convert: (Double) -> Double) -> Data {
        rgbCurve { SIMD3(repeating: convert($0)) }
    }

    static func rgbCurve(_ convert: (Double) -> SIMD3<Double>) -> Data {
        var data = Data(count: 4096 * 3 * MemoryLayout<Float>.size)
        data.withUnsafeMutableBytes { bytes in
            let samples = bytes.bindMemory(to: Float.self)
            for i in 0..<4096 {
                let value = convert(Double(i) / 4095)
                samples[3 * i] = Float(value.x)
                samples[3 * i + 1] = Float(value.y)
                samples[3 * i + 2] = Float(value.z)
            }
        }
        return data
    }

    static let curvesDomain = CIVector(x: 0, y: 1)
    // Negative RGB components carry chromaticity outside a set of primaries.
    // Keep them through conversion, illuminant adaptation and silver projection.
    private static let sceneCurve = curve { decode($0) / 12 }
    private static let hlgWhite = 12 * hlgLight(0.75)
    private static let hlgCurve = curve { hlgLight($0) / hlgWhite }

    static func normalizedLight(_ image: CIImage, signal: CameraSignal, contextSpace: CGColorSpace = working) -> CIImage {
        image.applyingFilter("CIColorCurves", parameters: [
            "inputColorSpace": contextSpace, "inputCurvesDomain": curvesDomain,
            "inputCurvesData": signal == .hlg ? hlgCurve : sceneCurve
        ])
    }

    private static let highlightVectors: [String: CIVector] = {
        // Each layer responds to its own part of the light. From 40% of
        // diffuse white, ramp to full diffusion at white: (12 * light - 0.4) / 0.6.
        let gain: CGFloat = 12 / 0.6, bias: CGFloat = -0.4 / 0.6
        return [
            "inputRVector": CIVector(x: gain, y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: gain, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: gain, w: 0),
            "inputBiasVector": CIVector(x: bias, y: bias, z: bias, w: 0)
        ]
    }()

    static func highlightMask(normalizedLight scene: CIImage) -> CIImage {
        scene.applyingFilter("CIColorMatrix", parameters: highlightVectors).applyingFilter("CIColorClamp")
    }

    private static let logCurve = curve { encode(12 * $0) }

    // Scene-referred linear BT.2020 → XYZ D65 → Bradford cone responses.
    private static let cones = simd_double3x3(rows: [
        SIMD3(0.8951, 0.2664, -0.1614), SIMD3(-0.7502, 1.7135, 0.0367), SIMD3(0.0389, -0.0685, 1.0296)
    ])
    static let rec2020ToXYZ = simd_double3x3(rows: [
        SIMD3(0.636958048, 0.144616904, 0.168880975),
        SIMD3(0.262700212, 0.677998072, 0.059301716),
        SIMD3(0, 0.028072693, 1.060985058)
    ])
    // D65 Apple Gamut matrix derived from the same xy primaries as the
    // offline generator. Preserve its signed XYZ components through adaptation.
    static let appleToXYZ = simd_double3x3(rows: [
        SIMD3(0.651491480167, 0.221553113294, 0.077411333590),
        SIMD3(0.270481290387, 0.816037258920, -0.086518549307),
        SIMD3(-0.023363832392, -0.035087597128, 1.147509180280)
    ])
    private static let appleToCones = cones * appleToXYZ
    private static let conesToApple = appleToCones.inverse
    static let rec2020ToApple = appleToXYZ.inverse * rec2020ToXYZ

    // The offline 400TX approximation is a single exposure driven by Y.
    // Project before applying Log so both the silver curve and its grain
    // see the same light. Preserve the signed blue term of Apple Gamut.
    private static let silverWeights = CIVector(x: CGFloat(appleToXYZ[0][1]), y: CGFloat(appleToXYZ[1][1]),
                                               z: CGFloat(appleToXYZ[2][1]), w: 0)

    static func silverLight(_ light: CIImage) -> CIImage {
        light.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": silverWeights, "inputGVector": silverWeights, "inputBVector": silverWeights
        ])
    }

    /// Krystek's Planckian locus in CIE 1960 u,v, converted to XYZ with Y = 1.
    /// The camera's CCT approximates one illuminant, not a measured spectrum.
    private static func white(_ t: Double) -> SIMD3<Double> {
        let square = t * t
        let u = (0.860117757 + 1.54118254e-4 * t + 1.28641212e-7 * square)
            / (1 + 8.42420235e-4 * t + 7.08145163e-7 * square)
        let v = (0.317398726 + 4.22806245e-5 * t + 4.20481691e-8 * square)
            / (1 - 2.89741816e-5 * t + 1.61456053e-7 * square)
        return cones * SIMD3(1.5 * u / v, 1, (4 - u) / (2 * v) - 5)
    }

    /// Stock-independent, signed linear Apple Gamut in units of 1/12.
    /// Core Image converts decoded DNGs and tagged photos into linear BT.2020.
    static func appleLight(_ image: CIImage, signal: CameraSignal) -> CIImage {
        if !signal.isVideo { return transform(image, basis: rec2020ToApple, scale: 1 / 12) }
        let light = normalizedLight(image, signal: signal)
        return signal == .appleLog2 ? light : transform(light, basis: rec2020ToApple, scale: 1)
    }

    private static let kelvins: ClosedRange<Float> = 2000...10000
    private static let scanStep: Float = 100
    static let scanTemperatures = Array(stride(from: kelvins.lowerBound, through: kelvins.upperBound, by: scanStep))

    /// The device keeps AWB running. Restore its estimated cast relative to
    /// the film, then apply a fixed glass conversion even under other lights.
    /// Use the same locus for both so 80A at 3200 K cancels daylight mismatch.
    private static func exposureMatrix(_ recipe: PhotoRecipe) -> simd_double3x3? {
        let kelvin = Double(max(kelvins.lowerBound, min(kelvins.upperBound, recipe.whiteBalanceKelvin)))
        var response = SIMD3<Double>(repeating: 1)
        // Auto and archived recipes retain the original 800T-only adaptation.
        if recipe.variesWithIlluminant, let balance = recipe.stock.balanceKelvin,
           kelvin != Double(balance) {
            response = white(kelvin) / white(Double(balance))
        }
        if let filter = recipe.pro?.filter, let conversion = filter.conversion {
            response *= white(Double(conversion.to)) / white(Double(conversion.from))
            response *= exp2(-filter.stopLoss)
        }
        if response == SIMD3<Double>(repeating: 1) { return nil }
        return conesToApple * simd_double3x3(diagonal: response) * appleToCones
    }

    /// Half a stop of green relative to red and blue at either endpoint.
    /// Keep a neutral card's incident Y fixed before the glass and emulsion.
    private static func tintGains(_ tint: Int) -> SIMD3<Double> {
        let gains = SIMD3(1, exp2(-Double(tint) / 200), 1)
        return gains / simd_dot(appleToXYZ.transpose[1], gains)
    }

    static func adaptedLight(_ light: CIImage, recipe: PhotoRecipe) -> CIImage {
        var basis = exposureMatrix(recipe)
        if recipe.tint != 0 {
            let trim = simd_double3x3(diagonal: tintGains(recipe.tint))
            basis = basis.map { $0 * trim } ?? trim
        }
        let adapted = basis.map { transform(light, basis: $0, scale: 1) } ?? light
        guard let nd = recipe.pro?.nd, nd != .clear else { return adapted }
        // Core Image can fuse CIExposureAdjust into the gamut matrix and
        // discard small cross-channel terms at ND64. A linear polynomial
        // keeps neutral attenuation separate without a full-size intermediate.
        let scale = CIVector(x: 0, y: CGFloat(nd.transmission), z: 0, w: 0)
        return adapted.applyingFilter("CIColorPolynomial", parameters: [
            "inputRedCoefficients": scale, "inputGreenCoefficients": scale, "inputBlueCoefficients": scale
        ])
    }

    /// Column zero is the film's reference illuminant. The rest span the
    /// camera's CCT range. Scan calibration uses an untrimmed card so it
    /// cannot cancel the user's choice. The histogram measures the actual trim.
    static func scanReferences(_ recipe: PhotoRecipe, stops: [Float] = [0], tint: Int = 0) -> CIImage {
        let gains = tint == 0 ? SIMD3<Double>(repeating: 1) : tintGains(tint)
        let gray = gains * (0.18 / 12 * (recipe.pro?.nd.transmission ?? 1))
        let reference = gray * exp2(-(recipe.pro?.filter.stopLoss ?? 0))
        var row = [reference]
        var sample = recipe
        // For invariant Auto exposures column zero is already the entire
        // chart. Pro still needs its glass, including on monochrome film.
        if recipe.pro != nil || recipe.variesWithIlluminant {
            let illuminants = recipe.variesWithIlluminant ? scanTemperatures : [recipe.whiteBalanceKelvin]
            for kelvin in illuminants {
                sample.whiteBalanceKelvin = kelvin
                let basis = exposureMatrix(sample) ?? matrix_identity_double3x3
                row.append(basis * gray)
            }
        }
        let cards = stops.flatMap { ev in
            let scale = exp2(Double(ev))
            return row.map { SIMD4<Float>(SIMD3<Float>($0 * scale), 1) }
        }
        return CIImage(bitmapData: cards.withUnsafeBytes { Data($0) },
                       bytesPerRow: row.count * MemoryLayout<SIMD4<Float>>.stride,
                       size: CGSize(width: row.count, height: stops.count), format: .RGBAf, colorSpace: nil)
    }

    /// The scan chart has a reference patch in column zero. The compact
    /// auto-exposure table only contains the illuminant samples.
    static func scanPosition(_ kelvin: Float, columns: Int, firstColumn: Int = 1) -> (lower: Int, upper: Int, fraction: Float) {
        let position = Float(firstColumn) + (kelvin - kelvins.lowerBound) / scanStep
        let index = min(Float(columns - 1), max(Float(firstColumn), position))
        let lower = Int(index)
        return (lower, min(lower + 1, columns - 1), index - Float(lower))
    }

    static func scanGain(samples: [SIMD4<Float>], kelvin: Float) -> SIMD4<Float> {
        let position = scanPosition(kelvin, columns: samples.count)
        let start = samples[position.lower], end = samples[position.upper]
        let measured = start + (end - start) * position.fraction
        // Limit the correction to ±2 stops, especially near a slide's toe.
        let floor = SIMD4<Float>(repeating: 0.0001)
        return simd_clamp(simd_max(samples[0], floor) / simd_max(measured, floor),
                          SIMD4<Float>(repeating: 0.25), SIMD4<Float>(repeating: 4))
    }

    static func correctedScan(_ image: CIImage, samples: [SIMD4<Float>], kelvin: Float) -> CIImage {
        let gain = scanGain(samples: samples, kelvin: kelvin)
        let diagonal = SIMD3(Double(gain.x), Double(gain.y), Double(gain.z))
        return transform(image, basis: simd_double3x3(diagonal: diagonal), scale: 1)
    }

    /// The combined tables sample nonnegative exposure up to 12. The
    /// curve's bounded domain applies that limit only at the lookup boundary.
    static func logCoordinates(_ light: CIImage, contextSpace: CGColorSpace = working) -> CIImage {
        light.applyingFilter("CIColorCurves", parameters: [
            "inputColorSpace": contextSpace, "inputCurvesDomain": curvesDomain,
            "inputCurvesData": logCurve
        ])
    }

    private static func transform(_ image: CIImage, basis: simd_double3x3, scale: Double) -> CIImage {
        func row(_ index: Int) -> CIVector {
            CIVector(x: CGFloat(basis[0][index] * scale), y: CGFloat(basis[1][index] * scale),
                     z: CGFloat(basis[2][index] * scale), w: 0)
        }
        return image.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": row(0), "inputGVector": row(1), "inputBVector": row(2)
        ])
    }

    private static let xyzToSRGB = simd_double3x3(rows: [
        SIMD3(3.240969942, -1.537383178, -0.498610760),
        SIMD3(-0.969243636, 1.875967502, 0.041555057),
        SIMD3(0.055630080, -0.203976959, 1.056971514)
    ])

    private static func originalSignal(tiff: [String: Any]?) -> CameraSignal? {
        guard tiff?[kCGImagePropertyTIFFSoftware as String] as? String == "FFFilm",
              let tag = tiff?[kCGImagePropertyTIFFImageDescription as String] as? String else { return nil }
        return CameraSignal.allCases.first { $0.isVideo && $0.tiffDescription == tag }
    }

    /// A TIFF written by this app stores code values. Decode once into the
    /// workbench's extended linear sRGB basis, retaining light above white.
    static func originalDecoder(tiff: [String: Any]?) -> ((CGImage) -> CIImage)? {
        guard let signal = originalSignal(tiff: tiff) else { return nil }
        let basis = xyzToSRGB * (signal == .appleLog2 ? appleToXYZ : rec2020ToXYZ)
        return { image in
            let raw = CIImage(cgImage: image, options: [.colorSpace: NSNull()])
            let light = normalizedLight(raw, signal: signal, contextSpace: NegativePixels.linear)
            return transform(light, basis: basis, scale: 12)
        }
    }

    // SDR only. Use the same gain for all three colour records so bright
    // saturated pixels retain their ratios. The display shoulder has a
    // continuous slope of one at the knee and never flattens above white.
    // Extended sRGB can exceed 12 after transforming from camera primaries.
    private static let sdrGain = curve { coordinate in
        let peak = 32 * coordinate
        let knee = 0.65
        guard peak > knee else { return 1 }
        let headroom = 1 - knee
        return (1 - headroom / sqrt(1 + 2 * (peak - knee) / headroom)) / peak
    }

    static func sdrImage(_ image: CIImage) -> CIImage {
        let opaque = image.isOpaque ? image : image.unpremultiplyingAlpha().settingAlphaOne(in: image.extent)
        let gain = opaque.applyingFilter("CIMaximumComponent")
            .applyingFilter("CIColorCurves", parameters: [
                "inputColorSpace": NegativePixels.linear, "inputCurvesDomain": CIVector(x: 0, y: 32),
                "inputCurvesData": sdrGain
            ])
        let mapped = opaque.applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: gain])
            .applyingFilter("CIColorClamp").cropped(to: image.extent)
        if image.isOpaque { return mapped }
        return mapped.applyingFilter("CISourceInCompositing", parameters: [kCIInputBackgroundImageKey: image])
    }

    /// Export original, unconverted samples from the owned TIFF. Rebuild
    /// the short metadata allowlist so a file with extra GPS tags cannot
    /// silently pass them through to a shared copy.
    static func exportSignal(_ bitmap: CGImage, source url: URL, to destination: URL) throws {
        guard bitmap.bitsPerComponent == 16,
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let metadata = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any],
              let signal = originalSignal(tiff: metadata[kCGImagePropertyTIFFDictionary as String] as? [String: Any]),
              let writer = CGImageDestinationCreateWithURL(destination as CFURL, UTType.tiff.identifier as CFString, 1, nil)
        else { throw NegativeFailure(key: "negative.error.export") }
        let original = metadata[kCGImagePropertyExifDictionary as String] as? [String: Any] ?? [:]
        let exif = original.filter { key, _ in
            key == kCGImagePropertyExifExposureTime as String || key == kCGImagePropertyExifISOSpeedRatings as String
        }
        let orientation = metadata[kCGImagePropertyOrientation as String] as? Int ?? 1
        guard writeSignal(bitmap, to: writer, signal: signal, orientation: orientation, exif: exif) else {
            throw NegativeFailure(key: "negative.error.export")
        }
    }

    static func source(_ pixelBuffer: CVPixelBuffer, signal: CameraSignal) -> CIImage {
        if signal.isVideo {
            // AVFoundation's YCbCr range and matrix attachments describe the
            // signal. Disable the second ICC conversion of the encoded triplets.
            return CIImage(cvPixelBuffer: pixelBuffer, options: [.colorSpace: NSNull()])
        }
        return CIImage(cvPixelBuffer: pixelBuffer)
    }

    static func thumbnail(_ file: URL, longEdge: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: min(max(width, height), longEdge),
            kCGImageSourceShouldCacheImmediately: true
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    static func source(_ url: URL, signal: CameraSignal, sampleLongEdge: CGFloat? = nil) -> CIImage? {
        if signal.isRAW {
            // Decode the full DNG, never its embedded JPEG. Keep the camera's
            // as-shot white balance, baseline exposure and orientation. The
            // film model owns contrast and the highlight roll-off.
            guard let raw = CIRAWFilter(imageURL: url) else { return nil }
            if let sampleLongEdge {
                // The exposure probe uses the same decoder and baseline as
                // the full print, without materializing a second 48 MP image.
                raw.scaleFactor = Float(min(1, sampleLongEdge / max(raw.nativeSize.width, raw.nativeSize.height)))
            }
            raw.boostAmount = 0
            raw.isGamutMappingEnabled = false
            raw.extendedDynamicRangeAmount = 1
            if raw.isLocalToneMapSupported { raw.localToneMapAmount = 0 }
            if raw.isSharpnessSupported { raw.sharpnessAmount = 0 }
            if raw.isContrastSupported { raw.contrastAmount = 0 }
            if raw.isDetailSupported { raw.detailAmount = 0 }
            if raw.isLuminanceNoiseReductionSupported { raw.luminanceNoiseReductionAmount = 0 }
            if raw.isColorNoiseReductionSupported { raw.colorNoiseReductionAmount = 0 }
            return raw.outputImage?.settingProperties(raw.properties)
        }
        if let sampleLongEdge, signal == .photo {
            guard let bitmap = thumbnail(url, longEdge: Int(sampleLongEdge)) else { return nil }
            return CIImage(cgImage: bitmap)
        }
        var options: [CIImageOption: Any] = [.applyOrientationProperty: true]
        if signal.isVideo { options[.colorSpace] = NSNull() }
        return CIImage(contentsOf: url, options: options)
    }

    // Reproduce the legacy TIFF encoding for archived-signal round trips.
    private static let videoContext = CIContext(options: [.workingColorSpace: NSNull(), .outputColorSpace: NSNull(),
                                                        .workingFormat: CIFormat.RGBAh, .cacheIntermediates: false,
                                                        .memoryTarget: 64])

    static func videoOriginal(_ image: CIImage, signal: CameraSignal, meter: CameraMeter? = nil) throws -> Data {
        let bytes = NSMutableData()
        guard let bitmap = videoContext.createCGImage(image, from: image.extent, format: .RGBA16,
                                                     colorSpace: CGColorSpaceCreateDeviceRGB()),
              let writer = CGImageDestinationCreateWithData(bytes, UTType.tiff.identifier as CFString, 1, nil) else {
            throw CameraPhotoError.processing
        }
        var exif: [String: Any] = [:]
        if let meter, meter.seconds.isFinite, meter.seconds > 0, meter.iso.isFinite, meter.iso > 0 {
            exif[kCGImagePropertyExifExposureTime as String] = meter.seconds
            exif[kCGImagePropertyExifISOSpeedRatings as String] = [Int(meter.iso.rounded())]
        }
        guard writeSignal(bitmap, to: writer, signal: signal, orientation: 1, exif: exif) else {
            throw CameraPhotoError.processing
        }
        return bytes as Data
    }

    private static func writeSignal(_ bitmap: CGImage, to writer: CGImageDestination, signal: CameraSignal,
                                    orientation: Int, exif: [String: Any]) -> Bool {
        // Leave Exif uncalibrated and identify the camera encoding for grading.
        let description = signal.tiffDescription
        let tiff = [kCGImagePropertyTIFFImageDescription as String: description,
                    kCGImagePropertyTIFFSoftware as String: "FFFilm"]
        var tags = exif
        tags[kCGImagePropertyExifColorSpace as String] = 65535
        tags[kCGImagePropertyExifUserComment as String] = description
        let properties: [String: Any] = [kCGImagePropertyTIFFDictionary as String: tiff,
                                         kCGImagePropertyOrientation as String: orientation,
                                         kCGImagePropertyExifDictionary as String: tags]
        CGImageDestinationAddImage(writer, bitmap, properties as CFDictionary)
        return CGImageDestinationFinalize(writer)
    }
}
#endif
