#if os(iOS)
import CoreImage
import simd

/// The V2/V3 GOLD archive between development and printing contains three normalized
/// dye coefficients. Keep it in the render graph, never colour-manage it
/// as a photograph or expand a full-resolution frame to 61 spectral planes.
nonisolated struct FilmNegativeResponse: Sendable {
    private struct Profile: Decodable {
        let version: Int
        let stock, film, paper: String
        let input, shaper, output: String
        let shaperScale, lightMax: Double
        let dimension: Int
        let dMax, layerCeiling, diffuseWhite, inhibition: [Double]
        let exposure, donor, receiver, print, spectral: Data
        let wavelengthStart, wavelengthStep, wavelengthCount: Int
    }

    private static let shaperScale = 4000.0
    private static let coordinates = CameraColor.curve { root in
        // Uniformly sampling log1p in linear light loses most of the first
        // shadow interval. Sampling in sqrt(light) keeps the same cube nodes.
        log1p(shaperScale * root * root) / log1p(shaperScale)
    }
    private let exposure: FilmCube
    private let logExposure: Data
    private let donor: Data
    private let receiver: Data
    private let inhibition: [String: CIVector]
    let diffuseWhite: SIMD3<Float>
    private let spectralBasis: [SIMD4<Float>]
    let maximumDensity: SIMD3<Float>
    private let grainFloor: Data
    private let grainWidth: Data

    private static let coreMicrons: CGFloat = 20
    // A 2D radial exponential with decay length L has per-axis variance
    // 3 L². A single broad Gaussian approximates its 6% contribution.
    private static let tailMicrons: CGFloat = 200 * sqrt(3)
    private static let tailScale: CGFloat = 0.25

    static func padding(frameSize: CGSize) -> CGFloat {
        let sigma = tailMicrons * min(frameSize.width, frameSize.height) / 24_000
        // Four sigma plus downsampling support. This neighbourhood is in
        // series with halation, so the exporter needs the sum of both pads.
        return (ceil(4 * sigma * tailScale) + 2) / tailScale
    }

    static func gold200(process: PhotoRecipe.Process) throws -> (negative: Self, paper: FilmCube) {
        guard let url = Bundle.main.url(forResource: "Gold200Response", withExtension: "plist"),
              let bytes = try? Data(contentsOf: url, options: .mappedIfSafe),
              let profile = try? PropertyListDecoder().decode(Profile.self, from: bytes),
              profile.version == 2, profile.stock == FilmStock.gold200.rawValue,
              profile.film == "kodak_gold_200", profile.paper == "kodak_supra_endura",
              profile.input == "Linear Apple Gamut", profile.output == "Linear BT.2020 / Display P3 gamut",
              profile.shaper == "log1p", profile.shaperScale == shaperScale, profile.lightMax == 12,
              profile.dimension == FilmCube.dimension,
              [profile.dMax, profile.layerCeiling, profile.diffuseWhite].allSatisfy({ vector in
                  vector.count == 3 && vector.allSatisfy { Float($0).isFinite && Float($0) > 0 }
              }),
              profile.inhibition.count == 9, profile.inhibition.allSatisfy({ $0.isFinite && $0 >= 0 }),
              profile.donor.count == 256 * 3 * MemoryLayout<Float>.size,
              profile.receiver.count == profile.donor.count,
              profile.wavelengthStart == 400, profile.wavelengthStep == 5, profile.wavelengthCount == 61,
              profile.spectral.count == profile.wavelengthCount * 4 * MemoryLayout<Float>.size
        else { throw CameraPhotoError.processing }
        return try (Self(profile, process: process), FilmCube(rgb16: profile.print, output: .encodedPrint, process: process))
    }

    private init(_ profile: Profile, process: PhotoRecipe.Process) throws {
        exposure = try FilmCube(rgb16: profile.exposure, output: .linear, process: process)
        diffuseWhite = SIMD3<Float>(profile.diffuseWhite.map(Float.init))
        maximumDensity = SIMD3<Float>(profile.dMax.map(Float.init))
        // Log E knots in the fixed reference are uniformly spaced from -3
        // to +4. A fourth-root address gives the toe enough samples even
        // though specular highlights can be well above diffuse white.
        let logCeiling = profile.layerCeiling.map { log10($0) }
        logExposure = CameraColor.rgbCurve { root in
            let logLight = 4 * log10(max(1e-12, root))
            func coordinate(_ c: Int) -> Double {
                min(1, max(0, (logLight + logCeiling[c] + 3) / 7))
            }
            return SIMD3(coordinate(0), coordinate(1), coordinate(2))
        }
        donor = profile.donor
        receiver = profile.receiver
        // The stored matrix is source-major. Convert normalized donor
        // densities into a displacement on the seven-decade exposure axis.
        func row(_ recipient: Int) -> CIVector {
            func weight(_ source: Int) -> CGFloat {
                CGFloat(profile.inhibition[3 * source + recipient] * profile.dMax[source] / 7)
            }
            return CIVector(x: weight(0), y: weight(1), z: weight(2), w: 0)
        }
        inhibition = ["inputRVector": row(0), "inputGVector": row(1), "inputBVector": row(2)]
        spectralBasis = try profile.spectral.withUnsafeBytes { bytes in
            try (0..<profile.wavelengthCount).map { row in
                var basis = SIMD4<Float>()
                for column in 0..<4 {
                    let bits = bytes.loadUnaligned(fromByteOffset: (4 * row + column) * 4, as: UInt32.self)
                    let value = Float(bitPattern: UInt32(littleEndian: bits))
                    guard value.isFinite else { throw CameraPhotoError.processing }
                    basis[column] = value
                }
                return basis
            }
        }

        // Pending v2 shots use the old approximation from the upstream 8.93 µm
        // uniform patch (not physical GOLD measurements). The grain field has
        // nominal sigma 0.18 before spatial filtering. Work in normalized CMY.
        let peak = SIMD3<Float>(0.01756, 0.01561, 0.02614) / (maximumDensity * 0.18)
        var lower = [Float](repeating: 0, count: 4096 * 3)
        var width = lower
        for i in 0..<4096 {
            let p = Float(i) / 4095
            let envelope = 2 * sqrt(p * (1 - p))
            for c in 0..<3 {
                // Limit the interval symmetrically at both density endpoints.
                // A 0.5 field must reproduce the original p even at the toe.
                let span = min(peak[c] * envelope, 2 * min(p, 1 - p))
                lower[3 * i + c] = p - 0.5 * span
                width[3 * i + c] = span
            }
        }
        grainFloor = lower.withUnsafeBytes { Data($0) }
        grainWidth = width.withUnsafeBytes { Data($0) }
    }

    func layerExposure(_ normalizedLight: CIImage, contextSpace: CGColorSpace) throws -> CIImage {
        // The GOLD exposure table starts at zero and ends at 12. Bound only
        // its lookup coordinates, after the signed Apple Gamut conversion.
        let coordinates = normalizedLight.applyingFilter("CIColorClamp")
            .applyingFilter("CIGammaAdjust", parameters: ["inputPower": 0.5])
            .applyingFilter("CIColorCurves", parameters: [
                "inputColorSpace": contextSpace, "inputCurvesDomain": CameraColor.curvesDomain,
                "inputCurvesData": Self.coordinates
            ])
        // Restore the stored roots to linear exposure before blurring light.
        return try exposure.apply(coordinates).applyingFilter("CIGammaAdjust", parameters: ["inputPower": 2.0])
    }

    func develop(_ layers: CIImage, shortSide: CGFloat, quality: FinderQuality, contextSpace: CGColorSpace) -> CIImage {
        let root = layers.applyingFilter("CIColorClamp").applyingFilter("CIGammaAdjust", parameters: ["inputPower": 0.25])
        let log = curve(logExposure, on: root, contextSpace: contextSpace)
        let inhibitor = curve(donor, on: log, contextSpace: contextSpace)
            .applyingFilter("CIColorMatrix", parameters: inhibition)
        let diffused = Self.diffuse(inhibitor, shortSide: shortSide, quality: quality)
        // Subtract decreases the receiving layer's log exposure. The local
        // chemical coupling remains active even in the lowest finder tier.
        let corrected = diffused.applyingFilter("CISubtractBlendMode", parameters: [kCIInputBackgroundImageKey: log])
            .applyingFilter("CIColorClamp")
        return curve(receiver, on: corrected, contextSpace: contextSpace).cropped(to: layers.extent)
    }

    static func diffuse(_ inhibitor: CIImage, shortSide: CGFloat, quality: FinderQuality,
                        retainReducedTail: Bool = false) -> CIImage {
        guard quality != .minimum else { return inhibitor }
        let pixelsPerMicron = shortSide / 24_000
        let sigma = Self.coreMicrons * pixelsPerMicron
        let extended = inhibitor.clampedToExtent()
        // Below a quarter pixel the adjacent Gaussian sample weighs less
        // than 0.04%. Avoid a blur that cannot be resolved in the thumbnail.
        let core = sigma < 0.25 ? inhibitor : extended.applyingGaussianBlur(sigma: sigma).cropped(to: inhibitor.extent)
        let tailSigma = Self.tailMicrons * pixelsPerMicron
        guard quality != .reduced || retainReducedTail, tailSigma >= 0.25 else { return core }
        // Keep the tail on the native grid when reducing it would put
        // the entire kernel inside a single low-resolution pixel.
        let preferred = quality == .reduced ? Self.tailScale / 2 : Self.tailScale
        let scale: CGFloat = tailSigma * preferred < 1 ? 1 : preferred
        let tail = extended.transformed(by: .init(scaleX: scale, y: scale))
            .applyingGaussianBlur(sigma: tailSigma * scale)
            .transformed(by: .init(scaleX: 1 / scale, y: 1 / scale)).cropped(to: inhibitor.extent)
        return core.applyingFilter("CIDissolveTransition", parameters: [
            kCIInputTargetImageKey: tail, kCIInputTimeKey: 0.06
        ])
    }

    private func curve(_ data: Data, on input: CIImage, contextSpace: CGColorSpace) -> CIImage {
        input.applyingFilter("CIColorCurves", parameters: [
            "inputColorSpace": contextSpace, "inputCurvesDomain": CameraColor.curvesDomain,
            "inputCurvesData": data
        ])
    }

    func grained(_ dyes: CIImage, field: CIImage, contextSpace: CGColorSpace) -> CIImage {
        // floor(p) + noise * width(p) avoids signed intermediary images and
        // summing the alphas. All three colour records share the same pixel.
        let width = curve(grainWidth, on: dyes, contextSpace: contextSpace)
        let floor = curve(grainFloor, on: dyes, contextSpace: contextSpace)
        return field.applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: width])
            .applyingFilter("CILinearDodgeBlendMode", parameters: [kCIInputBackgroundImageKey: floor])
            .cropped(to: dyes.extent)
    }

    /// Reconstruct a sampled negative independently of any paper or scanner.
    /// Signed differential spectra are intentional. Add base plus fog once.
    func spectrum(normalizedDyes: SIMD3<Float>) -> [(nm: Int, density: Float, transmission: Float)] {
        let coefficients = SIMD4<Float>(normalizedDyes * maximumDensity, 1)
        return spectralBasis.enumerated().map { index, basis in
            let density = simd_dot(basis, coefficients)
            return (400 + 5 * index, density, pow(10, -density))
        }
    }
}
#endif
