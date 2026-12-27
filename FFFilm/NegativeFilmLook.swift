#if os(iOS)
import CoreImage

/// Workbench choices keep the existing preference keys. A selected stock
/// always resolves to the camera's catalogue and its shared Log 2 renderer.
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
                   sourceAspect: CGFloat? = nil) throws -> CIImage {
        guard let stock = look.stock, strength > 0 else {
            return sceneReferred ? CameraColor.sdrImage(image) : image
        }
        let styled = try printImage(image, stock: stock, frameSize: frameSize, quality: quality,
                                    sceneReferred: sceneReferred, sourceAspect: sourceAspect ?? frameSize.width / frameSize.height)
        guard strength < 1 else { return styled }
        let standard = sceneReferred ? CameraColor.sdrImage(image) : image
        return Self.blend(standard, with: styled, strength: strength)
    }

    fileprivate func printImage(_ image: CIImage, stock: FilmStock, frameSize: CGSize,
                                quality: FinderQuality, sceneReferred: Bool, sourceAspect: CGFloat) throws -> CIImage {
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
                                 signal: .photo, whiteBalanceKelvin: 3200)
        // A tagged Log/HLG original was already decoded at import. Its real
        // highlights must not receive the synthetic clipped-lamp boost.
        let light = CameraColor.appleLight(input, signal: .photo)
        let scan = try develop(appleLight: light, recipe: recipe, quality: quality, frameSize: frameSize,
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

/// One immutable file tier per canvas. Only its serial Metal worker touches
/// the cached endpoint. Replacing the tier or showing the original releases it.
nonisolated final class FileFilmPreview {
    let source: CIImage
    let sceneReferred: Bool
    // Preserve the oriented original's ratio even when the file preview
    // and its drawable have each been rounded to a different pixel grid.
    let sourceAspect: CGFloat
    // At most one pair per canvas. NSCache can evict the textures under
    // memory pressure without touching the immutable original file tier.
    private let endpoints = NSCache<NSString, CIImage>()

    init(image: CGImage, sceneReferred: Bool, sourceAspect: CGFloat? = nil) {
        source = CIImage(cgImage: image)
        self.sceneReferred = sceneReferred
        self.sourceAspect = sourceAspect ?? CGFloat(image.width) / CGFloat(image.height)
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
        let styled = try film.printImage(display, stock: stock, frameSize: size, quality: .normal,
                                         sceneReferred: sceneReferred, sourceAspect: sourceAspect)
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
