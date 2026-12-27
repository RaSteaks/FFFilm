#if os(iOS)
import CoreImage

/// A reflection field in linear light or, for layered GOLD, film exposure.
/// The chooser can reuse the field across stocks with the same film base and
/// illuminant. Single images and export stripes never retain it between draws.
nonisolated struct FilmHalation {
    enum Profile: Hashable {
        case standard, cinema, tungsten, gold200

        init(_ recipe: PhotoRecipe) {
            if recipe.hasLayerExposure {
                self = .gold200
            } else if recipe.stock == .cine800t {
                // At 3200 K the daylight films adapt in Pro and 800T does
                // not. Never borrow their field just because 800T is neutral.
                self = .tungsten
            } else {
                self = recipe.stock.isCinema ? .cinema : .standard
            }
        }

        /// First-bounce sigma on a 24 mm gate. Without an anti-halation
        /// backing, light reflects from the far side of the film base.
        func firstBounce(shortSide: CGFloat) -> CGFloat {
            shortSide * (self == .standard || self == .gold200 ? 65 : 150) / 24_000
        }
    }

    static func padding(stock: FilmStock, frameSize: CGSize) -> CGFloat {
        // Six sigma of the widest reflection plus resampling support.
        // Tungsten and daylight cinema stocks have the same physical base.
        let profile: Profile = stock.isCinema ? .cinema : .standard
        let sigma = profile.firstBounce(shortSide: min(frameSize.width, frameSize.height))
        return 2 * ceil(3 * sqrt(CGFloat(3)) * sigma + 4)
    }

    private let light: CIImage
    private let fullExposure: Bool
    private let mask: CIImage?
    private let reflected: CIImage
    private let glow: CIImage?

    private static let zero = CIVector(x: 0, y: 0, z: 0, w: 0)
    private static let lamp = CIVector(x: 0, y: 0, z: 0, w: 8 * 144)

    init(light: CIImage, profile: Profile, shortSide: CGFloat, quality: FinderQuality,
         clippedHighlights: Bool, reusable: Bool = false,
         diffuseWhite: SIMD3<Float> = .init(repeating: 1.0 / 12)) {
        self.light = light
        fullExposure = profile == .gold200
        let scale: CGFloat
        let bounces: Int
        switch quality {
        case .normal, .finalPhoto: scale = 0.5; bounces = 3
        case .reduced: scale = 0.25; bounces = 2
        case .minimum: scale = 0.125; bounces = 1
        }
        let sigma = profile.firstBounce(shortSide: shortSide) * scale
        // Extend first. Reducing a finite image samples transparent pixels
        // outside odd-sized frames and loses reflected light along the edge.
        func reduced(_ image: CIImage) -> CIImage {
            image.clampedToExtent().transformed(by: .init(scaleX: scale, y: scale))
        }
        let incident: CIImage
        if fullExposure {
            // All light reaches the backing. Only clipped PHOTO needs a
            // separate lamp estimate, in units of each layer's diffuse white.
            incident = reduced(light)
            if clippedHighlights {
                let gain = SIMD3<Float>(repeating: 1) / (diffuseWhite * 12)
                let normalized = light.applyingFilter("CIColorMatrix", parameters: Self.diagonal(
                    CGFloat(gain.x), CGFloat(gain.y), CGFloat(gain.z)
                ))
                mask = CameraColor.highlightMask(normalizedLight: normalized)
            } else {
                mask = nil
            }
        } else {
            let highlights = CameraColor.highlightMask(normalizedLight: light)
            mask = highlights
            incident = reduced(light.applyingFilter("CIMultiplyCompositing", parameters: [
                kCIInputBackgroundImageKey: highlights
            ]))
        }
        // Mixing in 1/3 of bounce 2, then 1/7 of bounce 3 gives 4:2:1.
        // Resolve these linear weights before a single upsampling step.
        var reflection = incident.applyingGaussianBlur(sigma: max(0.25, sigma))
        for index in 1..<bounces {
            let next = incident.applyingGaussianBlur(sigma: max(0.25, sigma * sqrt(CGFloat(index + 1))))
            reflection = reflection.applyingFilter("CIDissolveTransition", parameters: [
                kCIInputTargetImageKey: next, kCIInputTimeKey: index == 1 ? 1.0 / 3 : 1.0 / 7
            ])
        }
        func expanded(_ field: CIImage) -> CIImage {
            let output = field.transformed(by: .init(scaleX: 1 / scale, y: 1 / scale)).cropped(to: light.extent)
            return reusable ? output.insertingIntermediate(cache: true) : output
        }
        reflected = expanded(reflection)
        guard clippedHighlights, let mask else { glow = nil; return }
        // Eight times diffuse white W with cubic falloff: 8 W (x/W)^3.
        // The legacy input has W = 1/12 and already includes its mask.
        let lampInput: CIImage
        let red: CIVector, green: CIVector
        if fullExposure {
            lampInput = reduced(light.applyingFilter("CIMultiplyCompositing", parameters: [
                kCIInputBackgroundImageKey: mask
            ]))
            let coefficient = SIMD3<Float>(repeating: 8) / (diffuseWhite * diffuseWhite)
            red = CIVector(x: 0, y: 0, z: 0, w: CGFloat(coefficient.x))
            green = CIVector(x: 0, y: 0, z: 0, w: CGFloat(coefficient.y))
        } else {
            lampInput = incident
            red = Self.lamp
            green = Self.lamp
        }
        let lamps = lampInput.applyingFilter("CIColorPolynomial", parameters: [
            "inputRedCoefficients": red, "inputGreenCoefficients": green,
            "inputBlueCoefficients": Self.zero
        ])
        // Only excess light arriving from neighbours contributes. The mask
        // alone is fractional on bright skin and skies, so using the entire
        // blurred field would tint even a uniformly illuminated grey chart.
        // Subtract uses background minus foreground. Clamp the positive
        // residual before expansion so a bright centre cannot darken a halo.
        let diffuse = lamps.applyingGaussianBlur(sigma: max(0.25, sigma * 1.4))
        glow = expanded(lamps.applyingFilter("CISubtractBlendMode", parameters: [kCIInputBackgroundImageKey: diffuse])
            .applyingFilter("CIColorClamp"))
    }

    // These tiny immutable matrices depend only on emulsion, not on a
    // particular highlight mask. Share them even when the light changes.
    private struct LayerMatrices {
        let retained: [String: CIVector]
        let scattered: [String: CIVector]
        let surroundings: [String: CIVector]
    }

    private static func diagonal(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat) -> [String: CIVector] {
        [
            "inputRVector": CIVector(x: red, y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: green, z: 0, w: 0),
            "inputBVector": blue == 0 ? zero : CIVector(x: 0, y: 0, z: blue, w: 0)
        ]
    }

    private static func layers(redStrength: CGFloat, greenStrength: CGFloat, fullExposure: Bool) -> LayerMatrices {
        let red = redStrength / (1 + redStrength)
        let green = greenStrength / (1 + greenStrength)
        var surroundings = diagonal(-red, -green, 0)
        surroundings["inputBiasVector"] = CIVector(x: red, y: green, z: 0, w: 0)
        var retained: [String: CIVector]
        if fullExposure {
            // (E + a·blur(E)) / (1 + a) preserves uniform exposures, with
            // zero back-reflection in the blue-sensitive record.
            retained = diagonal(1 - red, 1 - green, 1)
        } else {
            retained = surroundings
            retained["inputBiasVector"] = CIVector(x: 1, y: 1, z: 1, w: 0)
        }
        return LayerMatrices(retained: retained, scattered: diagonal(red, green, 0), surroundings: surroundings)
    }

    // Weak anti-halation backing in the GOLD 200 layer model. Older GOLD
    // recipes still use the stock-specific highlight approximation below.
    private static let gold = layers(redStrength: 0.08, greenStrength: 0.02, fullExposure: true)
    private static let matrices = Dictionary(uniqueKeysWithValues: FilmStock.allCases.map { stock in
        let strength = stock.texture.halation
        return (stock, layers(redStrength: strength, greenStrength: 0.08 * strength, fullExposure: false))
    })

    func exposure(for stock: FilmStock) -> CIImage {
        // The table is constructed from every case of the closed enum.
        let layers = fullExposure ? Self.gold : Self.matrices[stock]!
        let direct: CIImage
        if !fullExposure, let mask {
            let retained = mask.applyingFilter("CIColorMatrix", parameters: layers.retained)
            direct = light.applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: retained])
        } else {
            direct = light.applyingFilter("CIColorMatrix", parameters: layers.retained)
        }
        let scattered = reflected.applyingFilter("CIColorMatrix", parameters: layers.scattered)
        let result = scattered.applyingFilter("CILinearDodgeBlendMode", parameters: [kCIInputBackgroundImageKey: direct])
        guard let glow, let mask else { return result.cropped(to: light.extent) }
        let surroundings = mask.applyingFilter("CIColorMatrix", parameters: layers.surroundings)
        return glow.applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: surroundings])
            .applyingFilter("CILinearDodgeBlendMode", parameters: [kCIInputBackgroundImageKey: result])
            .cropped(to: light.extent)
    }
}
#endif
