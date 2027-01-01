#if os(iOS)
import CoreImage
import CoreText
import UIKit

/// Full-resolution photos use narrow edge bitmaps and a lazy surround. Only
/// the viewfinder needs a separate, resolution-limited transparent overlay.
nonisolated final class FilmBorder {
    struct LUTMark: Equatable, Sendable {
        let name: String
        let roll: Int

        init?(_ lut: CameraLUT?, position: RollPosition) {
            guard let lut else { return nil }
            name = lut.name
            roll = position.roll
        }
    }

    struct Preview: Equatable, Sendable {
        let stock: FilmStock
        let frame: Int
        let aspect: PhotoAspect
        let portrait: Bool
        let position: FilmEdgePosition
        var lut: LUTMark?

        /// A static overlay lets the live Metal view keep its identity and aspect
        /// through a transition. Never read back the camera image for animation.
        @concurrent func render() async throws -> CGImage {
            try Task.checkCancellation()
            return try autoreleasepool {
                let aperture = aspect.aperture(portrait: portrait)
                // An even number of pixels per mm keeps both margins within half a pixel.
                let scale = 2 * floor(720 / max(aperture.width, aperture.height))
                let opening = CGRect(x: 0, y: 0, width: (aperture.width * scale).rounded(),
                                     height: (aperture.height * scale).rounded())
                let edges = try FilmBorder().adding(to: CIImage.clear.cropped(to: opening), stock: stock,
                                                    frame: frame, portrait: portrait, edgePosition: position, lut: lut)
                try Task.checkCancellation()
                guard let image = FilmBorder.context.createCGImage(edges, from: edges.extent, format: .RGBA8,
                                                                   colorSpace: CameraColor.display) else {
                    throw CameraPhotoError.processing
                }
                return image
            }
        }
    }

    private struct Layout: Equatable {
        let stock: FilmStock
        let process: PhotoRecipe.Process
        let frame: Int
        let edges: FilmEdgeWidth
        let width: Int
        let height: Int
        let lut: LUTMark?

        /// Pixels per millimetre of film. A slim rail shows the film smaller than the picture.
        var unit: CGFloat { CGFloat(height) / FilmEdgeWidth.full.rail }
        /// The picture's short side, which sets the grain on both.
        var shortSide: CGFloat { CGFloat(height) / edges.rail * 24 }
        var widthMM: CGFloat { CGFloat(width) / unit }
        var count: Int { max(1, Int((widthMM / FilmBorder.pitch).rounded())) }
        /// Too short for the whole eight-perforation pattern.
        var isShort: Bool { widthMM < (edges == .full ? 32 : 36) }
        /// Perforations from one frame number to the next. More than eight pass
        /// under one slim picture, and the next number must stay outside it.
        /// A panorama spans several numbers in either width.
        var advance: Int { edges == .full || widthMM > 64 ? 8 : max(8, count) }
        var firstHole: CGFloat {
            (widthMM - CGFloat(count - 1) * FilmBorder.pitch - FilmBorder.holeSize.width) / 2
        }
    }

    // KS perforations, in millimetres.
    private static let pitch: CGFloat = 4.75
    private static let holeSize = CGSize(width: 1.98, height: 2.79)
    private static let holeInset: CGFloat = 2.01

    private static let context = CIContext(options: [.workingColorSpace: CameraColor.drawable, .cacheIntermediates: false])
    private var cached: (layout: Layout, size: CGSize, margins: CIImage)?
    private var gate: (size: CGSize, mask: CIImage)?

    func adding(to photo: CIImage, stock: FilmStock, frame: Int, portrait: Bool,
                edgePosition: FilmEdgePosition = .automatic, edgeWidth: FilmEdgeWidth = .slim,
                process: PhotoRecipe.Process = .spectral, lut: LUTMark? = nil) throws -> CIImage {
        // Compose in strip coordinates, then undo the turn without rotating
        // the subject or mirroring the writing along with a selfie.
        let onSides = edgePosition.onSides(portrait: portrait)
        let horizontal = onSides ? photo.oriented(.right) : photo
        let size = horizontal.extent.size
        let unit = min(size.width, size.height) / 24
        let side = max(1, (edgeWidth.end * unit).rounded())
        let rail = max(1, (edgeWidth.rail * unit).rounded())
        let width = size.width + 2 * side
        let height = size.height + 2 * rail
        let layout = Layout(stock: stock, process: process, frame: frame, edges: edgeWidth,
                            width: Int(width), height: Int(rail), lut: lut)
        let strip = CGRect(x: 0, y: 0, width: width, height: height)
        // Two short sides can round to the same rail height. Include the
        // actual gate size so the end strips always span the entire opening.
        if cached?.layout != layout || cached?.size != size {
            cached = nil
            let style = lut == nil ? FilmEdgeStyle.style(for: stock) : nil
            let base = CIImage(color: CIColor(cgColor: style?.base ?? Self.graphite))
            // Only the physical cut and perforations are mirror images.
            // Release the full-width ink and blur intermediates of each rail
            // before building the next. The cached result contains no subject.
            let holes = try perforations(layout, style: style)
            let top = try autoreleasepool {
                try draw(layout, top: true, style: style, base: base, holes: holes.oriented(.downMirrored))
            }
            let bottom = try autoreleasepool {
                try draw(layout, top: false, style: style, base: base, holes: holes)
            }
            let gapSize = CGSize(width: side, height: size.height)
            let end = try lut == nil ? gap(layout, base: base, size: gapSize, shortSide: unit * 24)
                : base.cropped(to: CGRect(origin: .zero, size: gapSize))
            // Only the narrow edges are bitmaps. The full surround remains
            // a lazy graph and never references the live picture.
            let margins = top.transformed(by: CGAffineTransform(translationX: 0, y: height - rail))
                .composited(over: bottom)
                .composited(over: end.transformed(by: CGAffineTransform(translationX: 0, y: rail)))
                .composited(over: end.transformed(by: CGAffineTransform(translationX: width - side, y: rail)))
                .composited(over: base.cropped(to: strip))
            cached = (layout, size, margins)
        }
        if gate?.size != size { gate = (size, try aperture(size, unit: unit)) }
        guard let cached, let gate else { throw CameraPhotoError.processing }
        let placed = horizontal.transformed(by: CGAffineTransform(translationX: side - horizontal.extent.minX,
                                                                  y: rail - horizontal.extent.minY))
        let output = placed.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: cached.margins,
            kCIInputMaskImageKey: gate.mask.transformed(by: CGAffineTransform(translationX: side, y: rail))
        ]).cropped(to: strip)
        return onSides ? output.oriented(.left) : output
    }

    /// The bare film between two pictures, with the same grain as the edges.
    private func gap(_ layout: Layout, base: CIImage, size: CGSize, shortSide: CGFloat) throws -> CIImage {
        let extent = CGRect(origin: .zero, size: size)
        let film = try grained(base.cropped(to: extent), layout: layout, shortSide: shortSide)
        // On short, narrow strips Core Image spends most of the readback
        // walking scanlines. Turn only the finished grain, so its coordinates
        // and the density gradient stay fixed. Larger strips already tile well.
        if size.height <= 4096 {
            let across = film.oriented(.right)
            return try Self.rasterize(across, from: across.extent, immediately: true).oriented(.left)
        }
        return try Self.rasterize(film, from: extent, immediately: false)
    }

    /// The camera's gate: slightly rounded corners and an edge a little softer
    /// than the punched holes. Only the outer 0.05 mm of the picture changes.
    /// Kept small and enlarged, which also gives the edge its softness.
    private func aperture(_ size: CGSize, unit: CGFloat) throws -> CIImage {
        let scale = min(unit, 40)
        let width = Int((size.width / unit * scale).rounded()), height = Int((size.height / unit * scale).rounded())
        guard width > 0, height > 0,
              let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.linearGray)!,
                                  bitmapInfo: CGImageAlphaInfo.none.rawValue) else { throw CameraPhotoError.processing }
        ctx.scaleBy(x: scale, y: scale)
        ctx.setFillColor(gray: 1, alpha: 1)
        let opening = CGRect(x: 0, y: 0, width: CGFloat(width) / scale, height: CGFloat(height) / scale)
            .insetBy(dx: 0.035, dy: 0.035)
        ctx.addPath(CGPath(roundedRect: opening, cornerWidth: 0.17, cornerHeight: 0.17, transform: nil))
        ctx.fillPath()
        guard let mask = ctx.makeImage() else { throw CameraPhotoError.processing }
        return CIImage(cgImage: mask).clampedToExtent()
            .transformed(by: CGAffineTransform(scaleX: size.width / CGFloat(width), y: size.height / CGFloat(height)))
            .cropped(to: CGRect(origin: .zero, size: size))
    }

    private func bitmap(_ layout: Layout) throws -> CGContext {
        guard let ctx = CGContext(data: nil, width: layout.width, height: layout.height,
                                  bitsPerComponent: 8, bytesPerRow: 0, space: CameraColor.display,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw CameraPhotoError.processing
        }
        ctx.scaleBy(x: layout.unit, y: layout.unit)
        return ctx
    }

    // Neutral rails keep the physical gate and perforations, with no stock
    // dye, DX barcode or grain. Core Text shapes the whole name so CJK and
    // combining characters survive, unlike the fixed Latin film lettering.
    private static let graphite = CGColor(colorSpace: CameraColor.display, components: [0.105, 0.105, 0.105, 1])!
    private static let labelFont = CTFontCreateWithName("HelveticaNeue-Medium" as CFString, 100, nil)
    private static let counterFont = CTFontCreateWithName("Menlo-Bold" as CFString, 100, nil)

    private func neutralRail(_ layout: Layout, mark: LUTMark, top: Bool, holes: CIImage) throws -> CIImage {
        let ctx = try bitmap(layout)
        let width = layout.widthMM
        let inset: CGFloat = 1
        let y = top ? FilmEdgeWidth.full.rail - inset : inset
        ctx.setFillColor(Self.graphite)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: FilmEdgeWidth.full.rail))
        ctx.setFillColor(red: 0.88, green: 0.88, blue: 0.88, alpha: 1)
        func label(_ string: String, font: CTFont, height: CGFloat) {
            let attributes = [kCTFontAttributeName: font, kCTForegroundColorFromContextAttributeName: true] as CFDictionary
            let line = CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, string as CFString, attributes))
            let bounds = CTLineGetBoundsWithOptions(line, [.useGlyphPathBounds])
            guard bounds.width > 0, bounds.height > 0 else { return }
            let scale = height / bounds.height
            let stretch = min(scale, (width - 5) / bounds.width)
            ctx.saveGState()
            ctx.translateBy(x: inset, y: y)
            ctx.scaleBy(x: stretch, y: scale)
            ctx.textMatrix = .identity
            // Align the visible ink across fonts, including CJK fallback glyphs.
            ctx.textPosition = CGPoint(x: -bounds.minX, y: -bounds.midY)
            CTLineDraw(line, ctx)
            ctx.restoreGState()
        }

        if top {
            label(mark.name, font: Self.labelFont, height: 1.26)
        } else {
            let counter = String(format: "%03d   /   %02d", mark.roll, layout.frame)
            label(counter, font: Self.counterFont, height: 0.95)
        }
        guard let rail = ctx.makeImage() else { throw CameraPhotoError.processing }
        return holes.composited(over: CIImage(cgImage: rail))
    }

    private func draw(_ layout: Layout, top: Bool, style: FilmEdgeStyle?, base: CIImage, holes: CIImage) throws -> CIImage {
        if let mark = layout.lut { return try neutralRail(layout, mark: mark, top: top, holes: holes) }
        guard let style else { throw CameraPhotoError.processing }
        let unit = layout.unit, width = layout.widthMM
        // The strip carries on past both ends of this frame, so its neighbours'
        // marks appear at the ends of long formats, as on uncut film.
        let anchor = layout.firstHole + Self.pitch * (layout.isShort ? style.shortPhase : 1 + style.phase)
        // Blurring an extended constant colour is an identity. Allocate a
        // second P3 bitmap only on rails with actual coloured stripes.
        let hasStripes = style.stripes.contains { top || $0.bothEdges }
        let film = hasStripes ? try bitmap(layout) : nil
        let marks = try bitmap(layout)
        film?.setFillColor(style.base)
        film?.fill(CGRect(x: 0, y: 0, width: width, height: FilmEdgeWidth.full.rail))
        for slot in layout.frame - 1...layout.frame + 2 {
            let origin = anchor + CGFloat((slot - layout.frame) * layout.advance) * Self.pitch
            if let film { EdgePrint(ctx: film, style: style, top: top, origin: origin).stripes(width: width) }
            EdgePrint(ctx: marks, style: style, top: top, origin: origin).marks(stock: layout.stock, slot: slot)
        }
        guard let print = marks.makeImage() else { throw CameraPhotoError.processing }
        let substrate: CIImage
        if let film {
            guard let stripes = film.makeImage() else { throw CameraPhotoError.processing }
            substrate = CIImage(cgImage: stripes).clampedToExtent().applyingGaussianBlur(sigma: Double(0.018 * unit))
        } else {
            substrate = base
        }
        let extent = CGRect(x: 0, y: 0, width: layout.width, height: layout.height)

        // Exposed through a lens at the factory, the print is softer than the punched holes.
        let ink = CIImage(cgImage: print)
        let tint = CIColor(cgColor: style.fringe.color)
        let skirt = ink.applyingGaussianBlur(sigma: Double(style.fringe.sigma * unit)).applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: 0, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: 0, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: 0, w: 0),
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: style.fringe.strength),
            "inputBiasVector": CIVector(x: tint.red, y: tint.green, z: tint.blue, w: 0)
        ])
        var strip = ink.applyingGaussianBlur(sigma: Double(0.016 * unit)).composited(over: skirt)
            .composited(over: substrate)
            .cropped(to: extent)
        strip = try grained(strip, layout: layout, shortSide: layout.shortSide)
        if style.isSlide {
            // On a light table the open holes spill a little light into the black film.
            strip = holes.applyingGaussianBlur(sigma: Double(0.20 * unit)).applyingFilter("CIColorMatrix", parameters: [
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0.065)
            ]).composited(over: strip).cropped(to: extent)
        }
        // A deferred wide rail can be redrawn for several adjacent HEIF
        // tiles. Bake each of those rails once, never the full-size picture.
        return try Self.rasterize(holes.composited(over: strip), from: extent, immediately: layout.width > 8192)
    }

    private static func rasterize(_ image: CIImage, from extent: CGRect, immediately: Bool) throws -> CIImage {
        if immediately, let bitmap = context.createCGImage(image, from: extent, format: .RGBA8,
                                                           colorSpace: CameraColor.display, deferred: false) {
            return CIImage(cgImage: bitmap)
        }
        // Retain the original rendering path when the eager allocation fails.
        guard let baked = context.createCGImage(image, from: extent, format: .RGBA8, colorSpace: CameraColor.display)
        else { throw CameraPhotoError.processing }
        return CIImage(cgImage: baked)
    }

    /// The edge is the same emulsion as the picture. Without its grain and slight
    /// drift in density, print and film look pasted on. The pattern moves with the
    /// frame number and is otherwise fixed, so previews and retries agree.
    private func grained(_ strip: CIImage, layout: Layout, shortSide: CGFloat) throws -> CIImage {
        // Unexposed film and dense print carry less grain than the midtones do.
        let offset = CGPoint(x: (layout.frame % RollPosition.length) * 211, y: 0)
        let noise: CIImage
        switch layout.process {
        case .densityGrain, .spectral:
            // Edge marks are already rendered print colours. Modulate their
            // luminance with the same physical field without a second print.
            let gate = CGRect(x: 0, y: 0, width: shortSide, height: shortSide)
            let field = try GrainField.shared.get().noise(stock: layout.stock, seed: UInt32(layout.frame),
                                                          gate: gate, aspect: 1, extent: strip.extent)
            // The three independent colour samples average down. TRI-X
            // repeats the same silver draw, so its sum scales by three.
            let divisor: CGFloat = layout.stock == .triX400 ? 3 : sqrt(3)
            let gain = 0.18 * 0.9 * FilmStock.gold200.texture.grain / divisor
            let mono = CIVector(x: gain, y: gain, z: gain, w: 0)
            noise = field.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": mono, "inputGVector": mono, "inputBVector": mono,
                "inputBiasVector": CIVector(x: 0.5, y: 0.5, z: 0.5, w: 0)
            ])
        case .original:
            noise = FilmGrain.legacyField(stock: layout.stock, shortSide: shortSide, extent: strip.extent,
                                          offset: offset, gain: 0.9)
        case .layered:
            noise = FilmGrain.field(stock: layout.stock, shortSide: shortSide, extent: strip.extent,
                                    offset: offset, gain: 0.9)
        }
        let rising = layout.frame.isMultiple(of: 2)
        let light = CIColor(red: 1, green: 1, blue: 1), less = CIColor(red: 0.95, green: 0.95, blue: 0.95)
        let drift = CIFilter(name: "CILinearGradient", parameters: [
            "inputPoint0": CIVector(x: strip.extent.minX, y: 0), "inputPoint1": CIVector(x: strip.extent.maxX, y: 0),
            "inputColor0": rising ? less : light, "inputColor1": rising ? light : less
        ])?.outputImage?.cropped(to: strip.extent)
        let encoded = strip.applyingFilter("CILinearToSRGBToneCurve")
        let textured = noise.applyingFilter("CIOverlayBlendMode", parameters: [kCIInputBackgroundImageKey: encoded])
            .applyingFilter("CISRGBToneCurveToLinear")
        guard let drift else { return textured.cropped(to: strip.extent) }
        return textured.applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: drift])
            .cropped(to: strip.extent)
    }

    /// Holes and the slit edge: everything cut into the film after the print.
    private func perforations(_ layout: Layout, style: FilmEdgeStyle?) throws -> CIImage {
        let ctx = try bitmap(layout)
        let cut = style?.cut ?? CGColor(gray: 0.45, alpha: 1)
        let rim = style?.rim ?? CGColor(gray: 0.6, alpha: 1)
        let opening = style?.hole ?? CGColor(gray: 0.01, alpha: 1)
        let slide = style?.isSlide == true
        if let fade = CGGradient(colorsSpace: CameraColor.display, colors: [
            cut.copy(alpha: 0.75)!, cut.copy(alpha: 0.30)!, cut.copy(alpha: 0)!
        ] as CFArray, locations: [0, 0.35, 1]) {
            ctx.drawLinearGradient(fade, start: .zero, end: CGPoint(x: 0, y: 0.12), options: [])
        }
        let firstHole = layout.firstHole
        for index in -1...layout.count {
            let hole = CGRect(origin: CGPoint(x: firstHole + CGFloat(index) * Self.pitch, y: Self.holeInset), size: Self.holeSize)
            let path = CGPath(roundedRect: hole, cornerWidth: 0.5, cornerHeight: 0.5, transform: nil)
            func wall(_ alpha: CGFloat) {
                ctx.addPath(path)
                ctx.setStrokeColor(rim.copy(alpha: alpha)!)
                ctx.setLineWidth(slide ? 0.05 : 0.07)
                ctx.strokePath()
            }
            if slide {
                ctx.addPath(path)
                ctx.setFillColor(opening)
                ctx.fillPath()
                wall(0.8)
                continue
            }
            // Scans show the wall mostly on the two sides, across the scanning
            // light. It fades towards the rounded corners.
            wall(0.28)
            for inset: CGFloat in [0.22, 0.36, 0.50, 0.64, 0.78] {
                ctx.saveGState()
                ctx.clip(to: hole.insetBy(dx: -0.2, dy: inset))
                wall(0.26)
                ctx.restoreGState()
            }
            ctx.addPath(path)
            ctx.setFillColor(opening)
            ctx.fillPath()
        }
        guard let image = ctx.makeImage() else { throw CameraPhotoError.processing }
        return CIImage(cgImage: image)
    }
}

/// Marks of one frame in millimetres along the film. Heights count from the film edge.
nonisolated private struct EdgePrint {
    let ctx: CGContext
    let style: FilmEdgeStyle
    let top: Bool
    let origin: CGFloat
    private var pitch: CGFloat { 4.75 }
    private var isMatrix: Bool { if case .matrix = style.face { true } else { false } }

    /// Lettering is upright on both edges, so its feet point to the picture on one of them.
    private func rect(_ band: ClosedRange<CGFloat>, x: CGFloat, width: CGFloat) -> CGRect {
        CGRect(x: x, y: top ? 5.5 - band.upperBound : band.lowerBound,
               width: width, height: band.upperBound - band.lowerBound)
    }

    private func at(_ perforations: CGFloat) -> CGFloat { origin + perforations * pitch }

    func stripes(width: CGFloat) {
        let holes: CGFloat = 2.01 + 2.79 / 2
        for stripe in style.stripes where top || stripe.bothEdges {
            let middle = holes - stripe.offset
            let band = middle - stripe.width / 2...middle + stripe.width / 2
            ctx.setFillColor(stripe.color)
            if let span = stripe.span {
                ctx.fill(rect(band, x: at(span.lowerBound), width: (span.upperBound - span.lowerBound) * pitch))
            } else { ctx.fill(rect(band, x: 0, width: width)) }
        }
    }

    func marks(stock: FilmStock, slot: Int) {
        guard let number = FilmEdgeStyle.number(for: stock, slot: slot) else { return }
        ctx.setFillColor(style.ink)
        let ends = number == "E"
        if top {
            if let band = style.topNumber { draw(number, center: at(0), band: band, role: .number) }
            if ends { return }
            if let half = style.topHalf { draw(number + "A", center: at(half.center), band: half.band, role: .half) }
            for word in FilmEdgeStyle.words(for: stock, slot: slot) { draw(word) }
            return
        }
        draw(number, center: at(0), band: style.bottomNumber, role: .number)
        if ends { return }
        draw(number + "A", center: at(style.bottomHalf.center), band: style.bottomHalf.band, role: .half)
        halfMark(slot: slot)
        if let code = style.code, let film = FilmEdgeCode(stock) {
            for half in [false, true] {
                let bits = film.tracks(frame: slot, half: half)
                let start = at(code.start + (half ? code.half : 0))
                // Overlap where the tracks meet, or a hairline shows through.
                bars(bits.data, from: start, module: code.module, band: 0...code.split + 0.06)
                bars(bits.clock, from: start, module: code.module, band: code.split...code.height)
            }
        }
    }

    /// Adjoining bars are drawn as one, for the same reason.
    private func bars(_ track: Int, from start: CGFloat, module: CGFloat, band: ClosedRange<CGFloat>) {
        var column = 0
        while column < 31 {
            guard track & (1 << (30 - column)) != 0 else { column += 1; continue }
            var end = column
            while end < 31, track & (1 << (30 - end)) != 0 { end += 1 }
            let x = start + CGFloat(column) * module, width = CGFloat(end - column) * module
            if isMatrix {
                // LED printers build the bars from rows of spots. The rows just show.
                var row = band.lowerBound
                while row < band.upperBound {
                    ctx.fill(rect(row...min(band.upperBound, row + EdgeMatrix.dot * EdgeMatrix.fill), x: x, width: width))
                    row += EdgeMatrix.dot
                }
            } else { ctx.fill(rect(band, x: x, width: width)) }
            column = end
        }
    }

    private func halfMark(slot: Int) {
        let band = style.bottomHalf.band
        let middle = (band.lowerBound + band.upperBound) / 2
        switch style.half {
        case .arrowBelow:
            // A long thin arrow under the half-frame number.
            let start = at(3.42), end = at(4.17), y: CGFloat = 0.52
            ctx.fill(rect(y - 0.065...y + 0.065, x: start, width: end - start - 0.4))
            triangle(from: end - 0.67, to: end, middle: y, height: 0.40)
        case .arrow:
            let start = at(3.58)
            ctx.fill(rect(middle - 0.13...middle + 0.13, x: start, width: 0.75))
            steps(from: start + 0.68, middle: middle, heights: [0.86, 0.68, 0.50, 0.32, 0.16], step: 0.125)
        case .pentagon:
            draw("36", center: at(2.86), band: 0.28...0.80, role: .small)
            ctx.saveGState()
            let box = rect(0.42...1.46, x: at(3.05), width: 2.5)
            ctx.setStrokeColor(style.ink)
            ctx.setLineWidth(0.19)
            ctx.addLines(between: [CGPoint(x: box.minX, y: box.minY), CGPoint(x: box.minX, y: box.maxY),
                                   CGPoint(x: box.minX + 1.35, y: box.maxY), CGPoint(x: box.maxX, y: box.midY),
                                   CGPoint(x: box.minX + 1.35, y: box.minY)])
            ctx.closePath()
            ctx.strokePath()
            ctx.restoreGState()
        case .wedge:
            // Falls away in blocks to a needle, pointing at the half-frame number.
            steps(from: at(3.62), middle: middle, heights: [0.94, 0.76, 0.58, 0.40, 0.20], step: 0.30)
        }
    }

    private func triangle(from start: CGFloat, to end: CGFloat, middle: CGFloat, height: CGFloat) {
        let box = rect(middle - height / 2...middle + height / 2, x: start, width: end - start)
        ctx.addLines(between: [CGPoint(x: box.minX, y: box.minY), CGPoint(x: box.minX, y: box.maxY),
                               CGPoint(x: box.maxX, y: box.midY)])
        ctx.closePath()
        ctx.fillPath()
    }

    private func steps(from start: CGFloat, middle: CGFloat, heights: [CGFloat], step: CGFloat) {
        for (index, height) in heights.enumerated() {
            ctx.fill(rect(middle - height / 2...middle + height / 2, x: start + CGFloat(index) * step, width: step + 0.01))
        }
    }

    private enum Role { case number, half, word, small }

    // The edge uses two fixed reference faces across every scale and stock.
    private static let medium = CTFontCreateWithName("HelveticaNeue-Medium" as CFString, 100, nil)
    private static let bold = CTFontCreateWithName("HelveticaNeue-Bold" as CFString, 100, nil)

    private func draw(_ word: FilmEdgeStyle.Word) {
        let x = at(word.start)
        if isMatrix {
            _ = matrix(word.text, x: x, band: word.band, role: word.band.upperBound - word.band.lowerBound < 0.7 ? .small : .word, paint: true)
            return
        }
        // The brand is set wider than the film code, with a gap between them.
        var cursor = x
        for part in word.text.split(separator: "|") {
            let brand = part == "KODAK"
            cursor += sans(String(part), x: cursor, band: word.band, stretch: brand ? 1.10 : 1, light: false, paint: true) + 1.28
        }
    }

    private func draw(_ text: String, center: CGFloat, band: ClosedRange<CGFloat>, role: Role) {
        switch style.face {
        case .matrix:
            let width = matrix(text, x: 0, band: band, role: role, paint: false)
            _ = matrix(text, x: center - width / 2, band: band, role: role, paint: true)
        case .kodak, .kodakLight:
            var light = false
            if case .kodakLight = style.face { light = true }
            let stretch: CGFloat = light ? 0.86 : 1.28
            let width = sans(text, x: 0, band: band, stretch: stretch, light: light, paint: false)
            _ = sans(text, x: center - width / 2, band: band, stretch: stretch, light: light, paint: true)
        }
    }

    /// Returns the drawn width. Letters are placed by their outlines, not by the
    /// font's own side bearings, to keep the measured gaps.
    private func sans(_ text: String, x: CGFloat, band: ClosedRange<CGFloat>, stretch: CGFloat,
                      light: Bool, paint: Bool) -> CGFloat {
        let reference = light ? Self.medium : Self.bold
        let cap = band.upperBound - band.lowerBound
        let scale = cap / CTFontGetCapHeight(reference)
        let box = rect(band, x: x, width: 0)
        var cursor: CGFloat = 0
        for (index, unit) in text.utf16.enumerated() {
            if unit == 32 { cursor += cap * 0.36; continue }
            var character = unit, glyph = CGGlyph()
            guard CTFontGetGlyphsForCharacters(reference, &character, &glyph, 1),
                  let outline = CTFontCreatePathForGlyph(reference, glyph, nil) else { continue }
            let bounds = outline.boundingBoxOfPath
            if index > 0 { cursor += cap * 0.16 }
            if paint {
                ctx.saveGState()
                ctx.translateBy(x: x + cursor - bounds.minX * scale * stretch, y: box.minY)
                ctx.scaleBy(x: scale * stretch, y: scale)
                ctx.addPath(outline)
                ctx.fillPath()
                ctx.restoreGState()
            }
            cursor += bounds.width * scale * stretch
        }
        return cursor
    }

    private func matrix(_ text: String, x: CGFloat, band: ClosedRange<CGFloat>, role: Role, paint: Bool) -> CGFloat {
        var footed = false
        if case .matrix(let feet) = style.face { footed = feet }
        // Sizes in dots, measured on the film: width, stroke across, stroke down, gap.
        let (columns, across, down, gap): (Int, Int, Int, Int) = switch role {
        case .number: footed ? (18, 6, 4, 3) : (20, 6, 4, 2)
        case .half: footed ? (12, 3, 2, 2) : (13, 4, 3, 1)
        case .word: footed ? (15, 3, 3, 4) : (11, 2, 2, 2)
        case .small: (7, 1, 1, 1)
        }
        let height = band.upperBound - band.lowerBound
        let rows = max(5, Int((height / EdgeMatrix.dot).rounded()))
        let dot = height / CGFloat(rows)
        let box = rect(band, x: x, width: 0)
        let clip = ctx.boundingBoxOfClipPath
        var column = 0
        for character in text {
            if character == " " { column += (footed ? columns : 18) + gap; continue }
            // Neighbouring slots are needed on panoramas. Advance their
            // full widths, but rasterize only letters that meet this rail.
            if paint, x + CGFloat(column + columns) * dot > clip.minX,
               x + CGFloat(column) * dot < clip.maxX {
                for cell in EdgeMatrix.dots(character, columns: columns, rows: rows, brush: (across, down), footed: footed) {
                    ctx.addRect(CGRect(x: x + CGFloat(column + cell[0]) * dot, y: box.minY + CGFloat(cell[1]) * dot,
                                       width: dot * EdgeMatrix.fill, height: dot * EdgeMatrix.fill))
                }
                ctx.fillPath()
            }
            column += columns + gap
        }
        return CGFloat(max(0, column - gap)) * dot
    }
}
#endif
