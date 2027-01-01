#if os(iOS)
import CoreImage

/// Workbench choices keep the existing preference keys. A selected stock
/// always resolves to the camera's catalogue and shared film renderer.
nonisolated enum CameraFilmLook: Hashable, CaseIterable, Sendable {
    case neutral
    case softNegative, vividSlide, classicMono
    case film(FilmStock)

    static let allCases: [Self] = [.neutral, .softNegative, .vividSlide, .classicMono] + FilmStock.allCases.map(Self.film)

    // Preserve the three familiar shortcuts without maintaining independent
    // rendering algorithms or sharing their old strength preferences.
    var stock: FilmStock? {
        switch self {
        case .neutral: nil
        case .softNegative: .portra400
        case .vividSlide: .e100
        case .classicMono: .triX400
        case .film(let value): value
        }
    }

    var rawValue: String {
        switch self {
        case .neutral: "negative.look.neutral"
        case .softNegative: "negative.look.softNegative"
        case .vividSlide: "negative.look.vividSlide"
        case .classicMono: "negative.look.classicMono"
        case .film(.e100): "negative.look.ektachromeE100"
        case .film(let value): "negative.look." + value.rawValue
        }
    }

    @MainActor var displayName: String {
        if case .film(let value) = self { return value.name }
        return AppText.key(rawValue)
    }

    var kodakDataSheet: URL? {
        switch stock {
        case .portra400: URL(string: "https://kodakprofessional.com/sites/default/files/2025-07/e4050.pdf")
        case .ektar100: URL(string: "https://kodakprofessional.com/sites/default/files/wysiwyg/pro/resources/e4046_ektar_100.pdf")
        case .e100: URL(string: "https://kodakprofessional.com/sites/default/files/wysiwyg/pro/resources/e4000_ektachrome_100.pdf")
        case .triX400: URL(string: "https://www.kodakprofessional.com/sites/default/files/wysiwyg/pro/resources/f4017_TriX.pdf")
        default: nil
        }
    }
}

nonisolated extension FilmPhotoRenderer {
    /// Calibration, inversion and the standard export remain in linear sRGB.
    /// Only an already positive image crosses this colour-space boundary.
    func applyLook(_ look: CameraFilmLook, to image: CIImage, strength: Double,
                   frameSize: CGSize, quality: FinderQuality = .normal, sceneReferred: Bool = false,
                   sourceAspect: CGFloat? = nil, lightField: FilmLightField = .uniform) throws -> CIImage {
        guard let stock = look.stock, strength > 0 else {
            return sceneReferred ? CameraColor.sdrImage(image) : image
        }
        let styled = try printImage(image, stock: stock, frameSize: frameSize, quality: quality,
                                    sceneReferred: sceneReferred, sourceAspect: sourceAspect ?? frameSize.width / frameSize.height,
                                    lightField: lightField)
        guard strength < 1 else { return styled }
        let standard = sceneReferred ? CameraColor.sdrImage(image) : image
        return Self.blend(standard, with: styled, strength: strength)
    }

    fileprivate func printImage(_ image: CIImage, stock: FilmStock, frameSize: CGSize,
                                quality: FinderQuality, sceneReferred: Bool, sourceAspect: CGFloat,
                                lightField: FilmLightField) throws -> CIImage {
        // Develop the unassociated subject colour. A white matte here would
        // expose half-transparent edges twice and create artificial lamps.
        let opaque = image.isOpaque ? image : image.unpremultiplyingAlpha().settingAlphaOne(in: image.extent)
        guard let input = opaque.matchedFromWorkingSpace(to: CameraColor.working) else {
            throw NegativeFailure(key: "negative.error.render")
        }
        // A scan has no reliable illuminant reading. Keep the tungsten
        // reference neutral, and keep grain anchored while comparing strengths.
        let recipe = PhotoRecipe(stock: stock, aspect: .standard, portrait: false, mirror: false,
                                 savePlain: false, saveOriginal: false, seed: 0x464646,
                                 signal: .photo, whiteBalanceKelvin: 3200, lightField: lightField)
        // A tagged Log/HLG original was already decoded at import. Its real
        // highlights must not receive the synthetic clipped-lamp boost.
        let light = CameraColor.filmInput(input, recipe: recipe)
        let scan = try develop(filmLight: light, recipe: recipe, quality: quality, frameSize: frameSize,
                               clippedHighlights: !sceneReferred, contextSpace: NegativePixels.linear,
                               sourceAspect: sourceAspect)
        guard var styled = scan.matchedToWorkingSpace(from: CameraColor.working) else {
            throw NegativeFailure(key: "negative.error.render")
        }
        if !image.isOpaque {
            styled = styled.applyingFilter("CISourceInCompositing", parameters: [kCIInputBackgroundImageKey: image])
        }
        return styled.cropped(to: image.extent)
    }

    fileprivate static func blend(_ image: CIImage, with styled: CIImage, strength: Double) -> CIImage {
        if strength >= 1 { return styled }
        return image.applyingFilter("CIDissolveTransition", parameters: [
            kCIInputTargetImageKey: styled, kCIInputTimeKey: strength
        ]).cropped(to: image.extent)
    }
}

/// A file can change zoom tier during a comparison. Analyse one immutable,
/// oriented source for both the preview and every export stripe. A scan's
/// light box says nothing about the lighting in the photographed scene.
nonisolated final class FileLightSurvey: @unchecked Sendable {
    private static let context = NegativePixels.context()
    private let preview: CGImage
    private let lock = NSLock()
    private var cached: (base: NegativeBase?, field: FilmLightField)?

    init(_ preview: CGImage) { self.preview = preview }

    func field(base: NegativeBase?, monochrome: Bool) throws -> FilmLightField {
        // Monochrome only applies to a developed positive. Original-file
        // display and export must share the same full-colour survey.
        guard base == nil || !monochrome else { return .uniform }
        return try lock.withLock {
            if let cached, cached.base == base { return cached.field }
            let source = CIImage(cgImage: preview)
            let side = 2 * FilmLightField.side
            let small = NegativePixels.displayInput(source, base: base, monochrome: false,
                                                     sx: CGFloat(side) / source.extent.width,
                                                     sy: CGFloat(side) / source.extent.height)
            var pixels = [SIMD4<Float>](repeating: .zero, count: side * side)
            try pixels.withUnsafeMutableBytes { bytes in
                try NegativePixels.renderBitmap(small, context: Self.context, toBitmap: bytes.baseAddress!,
                    rowBytes: side * MemoryLayout<SIMD4<Float>>.stride,
                    bounds: CGRect(x: 0, y: 0, width: side, height: side),
                    format: .RGBAf, colorSpace: CameraColor.working)
            }
            let rgb = pixels.map { p in
                guard p.w > 0 else { return SIMD3<Float>.zero }
                let value = SIMD3(p.x, p.y, p.z) / p.w
                return value.x.isFinite && value.y.isFinite && value.z.isFinite ? value : .zero
            }
            var tracker = FilmLightTracker()
            let field = tracker.measure(rgb, rotation: 0, kelvin: 5500, duv: nil, now: 0)
            cached = (base, field)
            return field
        }
    }
}

/// One immutable file tier per canvas. Only its serial Metal worker touches
/// the cached endpoint. Replacing the tier or showing the original releases it.
nonisolated final class FileFilmPreview {
    let source: CIImage
    let sceneReferred: Bool
    // Preserve the oriented original's ratio even when the file preview
    // and its drawable have each been rounded to a different pixel grid.
    let sourceAspect: CGFloat
    let survey: FileLightSurvey?
    let base: NegativeBase?
    let monochrome: Bool
    // At most one pair per canvas. NSCache can evict the textures under
    // memory pressure without touching the immutable original file tier.
    private let endpoints = NSCache<NSString, CIImage>()

    init(image: CGImage, sceneReferred: Bool, sourceAspect: CGFloat? = nil, survey: FileLightSurvey? = nil,
         base: NegativeBase? = nil, monochrome: Bool = false) {
        source = CIImage(cgImage: image)
        self.sceneReferred = sceneReferred
        self.sourceAspect = sourceAspect ?? CGFloat(image.width) / CGFloat(image.height)
        self.survey = survey
        self.base = base
        self.monochrome = monochrome
    }

    /// Hold two RGBAh endpoints rather than one RGBAf intermediate. A
    /// strength change then samples only GPU textures, with no full-tier
    /// CGImage upload. The pair has the same 48 MiB nominal pixel budget.
    func image(_ display: CIImage, look: CameraFilmLook, strength: Double, size: CGSize,
               film: FilmPhotoRenderer, prepare: ((CIImage) throws -> CIImage?)?) throws -> CIImage {
        guard let stock = look.stock, strength > 0 else {
            invalidate()
            return sceneReferred ? CameraColor.sdrImage(display) : display
        }
        let key = stock.rawValue as NSString
        let previous = endpoints.object(forKey: "standard")
        let standard = previous?.extent.size == size ? previous : nil
        if let standard, let styled = endpoints.object(forKey: key) {
            return FilmPhotoRenderer.blend(standard, with: styled, strength: strength)
        }
        endpoints.removeAllObjects()
        let unstyled = standard ?? (sceneReferred ? CameraColor.sdrImage(display) : display)
        let field = try survey?.field(base: base, monochrome: monochrome) ?? .uniform
        let styled = try film.printImage(display, stock: stock, frameSize: size, quality: .normal,
                                         sceneReferred: sceneReferred, sourceAspect: sourceAspect, lightField: field)
        // The standard image survives a stock change. Develop from the
        // original display graph to avoid rounding its highlights twice.
        guard size.width * size.height <= 3 * 1024 * 1024, let prepare,
              let standard = try standard ?? prepare(unstyled), let printed = try prepare(styled) else {
            // An allocation failure or large zoom should still show the print.
            return FilmPhotoRenderer.blend(unstyled, with: styled, strength: strength)
        }
        endpoints.setObject(standard, forKey: "standard")
        endpoints.setObject(printed, forKey: key)
        return FilmPhotoRenderer.blend(standard, with: printed, strength: strength)
    }

    /// The producer and consumer are ordered by a single Metal command
    /// buffer. If it never completes successfully, neither endpoint is valid.
    func invalidate() { endpoints.removeAllObjects() }
}
#endif
