#if os(iOS)
import CoreImage
import UIKit

/// Archived v1 and v2 processing. Keep both sets of samples, scaling limits
/// and phase rules intact for pending photos. New shots use GrainField.
nonisolated enum FilmGrain {
    private static let side = 768

    static func replay(recipe: PhotoRecipe, shortSide: CGFloat, extent: CGRect, minimum: Bool) -> CIImage {
        let period = UInt32(side)
        let offset = CGPoint(x: Int((recipe.seed & 65535) % period), y: Int((recipe.seed >> 16) % period))
        let gain: CGFloat = minimum ? 0.42 : 1
        if recipe.process == .original {
            return legacyField(stock: recipe.stock, shortSide: shortSide, extent: extent, offset: offset, gain: gain)
        }
        if recipe.hasLegacyGoldLayers {
            return densityField(stock: recipe.stock, shortSide: shortSide, extent: extent, offset: offset, minimum: minimum)
        }
        return field(stock: recipe.stock, shortSide: shortSide, extent: extent, offset: offset, gain: gain, minimum: minimum)
    }

    // One deterministic RGBA8 tile (2.25 MiB). Keep three independent byte
    // channels so print grain and dye density can use the same texture.
    private static let source: (image: CIImage, red: CGFloat, green: CGFloat, blue: CGFloat) = {
        var state: UInt32 = 0x369D4B1
        var red = 0, green = 0, blue = 0
        var pixels = Data(count: side * side * 4)
        pixels.withUnsafeMutableBytes { bytes in
            let rgba = bytes.bindMemory(to: UInt32.self)
            for i in rgba.indices {
                state ^= state << 13
                state ^= state >> 17
                state ^= state << 5
                // The same high 24 bits form R, G, B in memory order. Write
                // one opaque pixel and accumulate its means without rereading it.
                let rgb = state >> 8
                rgba[i] = (rgb | 0xff00_0000).littleEndian
                red += Int(rgb & 255)
                green += Int((rgb >> 8) & 255)
                blue += Int(rgb >> 16)
            }
        }
        let image = CIImage(bitmapData: pixels, bytesPerRow: side * 4, size: CGSize(width: side, height: side),
                            format: .RGBA8, colorSpace: nil)
        let divisor = CGFloat(side * side * 255)
        return (image, CGFloat(red) / divisor, CGFloat(green) / divisor, CGFloat(blue) / divisor)
    }()

    // The original print texture shared 18/19 of its variance across RGB.
    // For independent unit channels, a * channel + b * sum(RGB) has the
    // same covariance when a = 1/√19 and a + 3b = √(55/19).
    private static let individual = 1 / CGFloat(19).squareRoot()
    private static let shared = (CGFloat(55).squareRoot() - 1) / 3 * individual

    static func field(stock: FilmStock, shortSide: CGFloat, extent: CGRect, offset: CGPoint,
                      gain: CGFloat, minimum: Bool = false) -> CIImage {
        let amount = stock.texture.grain * gain
        return pattern(stock: stock, shortSide: shortSide, extent: extent, offset: offset,
                       minimum: minimum, own: amount * individual, common: amount * shared)
    }

    /// A coarser pixel covers more dye clouds. The upstream flat-patch model
    /// scales roughly with short edge between 533 and 2688 samples per 24 mm.
    /// Keep the endpoint gains outside that interval, including thumbnails.
    static func densityField(stock: FilmStock, shortSide: CGFloat, extent: CGRect, offset: CGPoint,
                             minimum: Bool = false) -> CIImage {
        let gain = min(2688, max(533, shortSide)) / 2688
        return pattern(stock: stock, shortSide: shortSide, extent: extent, offset: offset,
                       minimum: minimum, own: gain, common: 0)
    }

    // Neither lattice repeats along the old horizontal/vertical tile step.
    // Their relative rotation avoids a shared short repeat in the full field.
    private static let first = CGAffineTransform(rotationAngle: .pi / 13)
    private static let second = CGAffineTransform(rotationAngle: -.pi / 6)
    // Uniform n/255 has variance 257/(12*255). Averaging two uncorrelated
    // samples halves it, so the full pattern needs √2 times the gain.
    private static let singleGain = 0.18 * (CGFloat(12 * 255) / 257).squareRoot()
    private static let pairedGain = singleGain * CGFloat(2).squareRoot()

    private static func pattern(stock: FilmStock, shortSide: CGFloat, extent: CGRect, offset: CGPoint,
                                minimum: Bool, own: CGFloat, common: CGFloat) -> CIImage {
        let scale = max(0.72, shortSide / 2000 * stock.texture.size)
        func sample(_ rotation: CGAffineTransform, phase: CGPoint) -> CIImage {
            let matrix = rotation.scaledBy(x: scale, y: scale)
                .translatedBy(x: -offset.x - phase.x, y: -offset.y - phase.y)
            return source.image.applyingFilter("CIAffineTile", parameters: [kCIInputTransformKey: NSValue(cgAffineTransform: matrix)])
                .cropped(to: extent)
        }
        var noise = sample(first, phase: .zero)
        if !minimum {
            // Separate the two samples even at the gate origin. A dissolve
            // averages their RGB while keeping the opaque tile alpha at 1.
            let rotated = sample(second, phase: CGPoint(x: 317, y: 109))
            noise = noise.applyingFilter("CIDissolveTransition", parameters: [
                kCIInputTargetImageKey: rotated, kCIInputTimeKey: 0.5
            ])
        }
        // Cancel the finite tile's actual mean in the same matrix as the
        // gain and channel mix, without an extra image pass.
        let amplitude = minimum ? singleGain : pairedGain
        let a = own * amplitude, b = common * amplitude
        let bias = 0.5 - b * (source.red + source.green + source.blue)
        return noise.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: a + b, y: b, z: b, w: 0),
            "inputGVector": CIVector(x: b, y: a + b, z: b, w: 0),
            "inputBVector": CIVector(x: b, y: b, z: a + b, w: 0),
            "inputBiasVector": CIVector(x: bias - a * source.red, y: bias - a * source.green,
                                         z: bias - a * source.blue, w: 0)
        ])
    }

    // Pending photos retain the original draw order, byte truncation and
    // affine phase. This second allocation is lazy and only used on replay.
    private static let legacyTile: CIImage = {
        var state: UInt32 = 0x369D4B1
        func sample() -> Int {
            state ^= state << 13
            state ^= state >> 17
            state ^= state << 5
            return Int(state & 255)
        }
        var pixels = Data(count: side * side * 4)
        pixels.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
            for i in stride(from: 0, to: bytes.count, by: 4) {
                let silver = 3 * (sample() + sample())
                bytes[i] = UInt8((silver + sample()) / 7)
                bytes[i + 1] = UInt8((silver + sample()) / 7)
                bytes[i + 2] = UInt8((silver + sample()) / 7)
                bytes[i + 3] = 255
            }
        }
        return CIImage(bitmapData: pixels, bytesPerRow: side * 4, size: CGSize(width: side, height: side),
                       format: .RGBA8, colorSpace: nil)
    }()

    static func legacyField(stock: FilmStock, shortSide: CGFloat, extent: CGRect,
                            offset: CGPoint, gain: CGFloat) -> CIImage {
        let scale = max(0.72, shortSide / 2000 * stock.texture.size)
        let amount = stock.texture.grain * gain
        let matrix = CGAffineTransform(scaleX: scale, y: scale).translatedBy(x: -offset.x, y: -offset.y)
        return legacyTile.applyingFilter("CIAffineTile", parameters: [kCIInputTransformKey: NSValue(cgAffineTransform: matrix)])
            .cropped(to: extent)
            .applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: amount, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: amount, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: amount, w: 0),
                "inputBiasVector": CIVector(x: (1 - amount) / 2, y: (1 - amount) / 2, z: (1 - amount) / 2, w: 0)
            ])
    }
}
#endif
