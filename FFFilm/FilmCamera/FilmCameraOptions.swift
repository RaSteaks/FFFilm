#if os(iOS)
import Foundation
import CoreGraphics

/// These identifiers persist in the roll ledger and in pending photos. Display names can change.
nonisolated enum FilmStock: String, CaseIterable, Codable, Identifiable, Sendable {
    case gold200, ultramax400, e100, portra400, ektar100, triX400, c200, fuji400, xtra400, provia100f, cine50d, cine400d, cine800t

    var id: String { rawValue }

    var brand: String {
        switch self {
        case .gold200, .ultramax400, .e100, .portra400, .ektar100, .triX400: "Kodak"
        case .c200, .fuji400, .xtra400, .provia100f: "FUJIFILM"
        case .cine50d, .cine400d, .cine800t: "CineStill"
        }
    }

    var name: String {
        switch self {
        case .gold200: "GOLD 200"
        case .ultramax400: "ULTRAMAX 400"
        case .e100: "EKTACHROME E100"
        case .portra400: "PORTRA 400"
        case .ektar100: "EKTAR 100"
        case .triX400: "TRI-X 400"
        case .c200: "C200"
        case .fuji400: "FUJIFILM 400"
        case .xtra400: "SUPERIA X-TRA 400"
        case .provia100f: "PROVIA 100F"
        case .cine50d: "CineStill 50D"
        case .cine400d: "CineStill 400D"
        case .cine800t: "CineStill 800T"
        }
    }

    var isCinema: Bool { self == .cine50d || self == .cine400d || self == .cine800t }

    /// The box speed is descriptive. It never sets the phone's sensor gain.
    var boxSpeed: Int {
        switch self {
        case .cine50d: 50
        case .e100, .ektar100, .provia100f: 100
        case .gold200, .c200: 200
        case .ultramax400, .portra400, .triX400, .fuji400, .xtra400, .cine400d: 400
        case .cine800t: 800
        }
    }

    var balanceKelvin: Int? {
        switch self {
        case .triX400: nil
        case .cine800t: 3200
        default: 5500
        }
    }

    /// Relative texture scale and variation, then red highlight diffusion.
    /// The first two are ratios to GOLD in the density model. The old
    /// 2000-pixel pitch and overlay strength still apply to pending v1/v2 photos.
    /// Films with matching published granularity stay close together: E100 and
    /// PROVIA (RMS 8), C200 and X-TRA 400 (RMS 4), GOLD 200 and ULTRAMAX 400
    /// (print grain index 44 and 46, half of a just noticeable step).
    var texture: (size: CGFloat, grain: CGFloat, halation: CGFloat) {
        switch self {
        case .gold200: (1.65, 0.095, 0.072)
        case .ultramax400, .fuji400: (1.74, 0.103, 0.078)
        case .e100: (1.10, 0.053, 0.024)
        // These are relative estimates. The layer response is calculated
        // separately from the stock's developed density curves.
        case .portra400: (1.50, 0.082, 0.060)
        case .ektar100: (1.10, 0.049, 0.042)
        case .triX400: (2.20, 0.145, 0.055)
        case .c200: (1.50, 0.086, 0.057)
        case .xtra400: (1.62, 0.097, 0.065)
        case .provia100f: (1.10, 0.053, 0.018)
        case .cine50d: (1.02, 0.049, 0.235)
        case .cine400d: (1.72, 0.095, 0.335)
        case .cine800t: (2.13, 0.140, 0.520)
        }
    }
}

/// Nominal Wratten conversions. The glass has the same effect regardless
/// of which film is loaded, including when deliberately used off balance.
nonisolated enum FilmFilter: String, Codable, CaseIterable, Sendable {
    case clear, blue80A = "80A", amber85 = "85", amber85B = "85B"

    var conversion: (from: Int, to: Int)? {
        switch self {
        case .clear: nil
        case .blue80A: (3200, 5500)
        case .amber85: (5500, 3400)
        case .amber85B: (5500, 3200)
        }
    }

    var stopLoss: Double {
        switch self {
        case .clear: 0
        case .blue80A: 2
        case .amber85, .amber85B: 2.0 / 3
        }
    }
}

/// Raw values are stops. Keep neutral attenuation independent of the colour glass.
nonisolated enum FilmND: Int, Codable, CaseIterable, Sendable {
    case clear = 0, nd2 = 1, nd4 = 2, nd8 = 3, nd16 = 4, nd32 = 5, nd64 = 6

    var transmission: Double { exp2(-Double(rawValue)) }
}

/// Automatic preserves the original strip orientation, including on square photos.
nonisolated enum FilmEdgePosition: String, Codable, Sendable {
    case automatic, topBottom, leftRight

    func onSides(portrait: Bool) -> Bool {
        switch self {
        case .automatic: portrait
        case .topBottom: false
        case .leftRight: true
        }
    }
}

/// How much film shows around the picture, in millimetres of its 24 mm side.
/// The artwork is scaled whole, so slim rails carry finer perforations, not squashed ones.
nonisolated enum FilmEdgeWidth: String, Codable, Sendable {
    /// The measured strip. Photos queued before the slimmer rails keep it.
    case full
    case slim

    /// The perforated edge.
    var rail: CGFloat { self == .full ? 5.5 : 4 }
    /// The bare film towards the neighbouring frame.
    var end: CGFloat { self == .full ? 1 : 0.7 }
}

nonisolated enum PhotoAspect: String, CaseIterable, Codable, Identifiable, Sendable {
    case classic = "3:2", standard = "4:3", square = "1:1", wide = "16:9", panorama = "65:24"
    var id: String { rawValue }

    var ratio: CGFloat {
        switch self {
        case .classic: 3 / 2
        case .standard: 4 / 3
        case .square: 1
        case .wide: 16 / 9
        case .panorama: 65 / 24
        }
    }

    func ratio(portrait: Bool) -> CGFloat { portrait ? 1 / ratio : ratio }

    /// The area shared by video and still capture, before choosing a film aperture.
    static func sharedCrop(in size: CGSize, portrait: Bool, sharedAspect: CGFloat?, zoom: CGFloat) -> CGRect {
        var gate = size
        // Photo-mode video can show a shorter vertical aperture than the
        // still. Match the common field before cropping to a square or 3:2.
        if let sharedAspect {
            if portrait { gate.width = min(size.width, (size.height / sharedAspect).rounded()) }
            else { gate.height = min(size.height, (size.width / sharedAspect).rounded()) }
        }
        if zoom > 1 {
            gate.width = (gate.width / zoom).rounded()
            gate.height = (gate.height / zoom).rounded()
        }
        return CGRect(x: floor((size.width - gate.width) / 2), y: floor((size.height - gate.height) / 2),
                      width: gate.width, height: gate.height)
    }

    /// Center crop in source pixels. The margin of the film is *outside* this rectangle.
    func crop(in size: CGSize, portrait: Bool, sharedAspect: CGFloat? = nil, zoom: CGFloat = 1) -> CGRect {
        let gate = Self.sharedCrop(in: size, portrait: portrait, sharedAspect: sharedAspect, zoom: zoom).size
        let target = ratio(portrait: portrait)
        let width = min(gate.width, (gate.height * target).rounded())
        let height = min(gate.height, (gate.width / target).rounded())
        // Round the origin once on the original sensor grid, even for an odd-sized shared crop.
        return CGRect(x: floor((size.width - width) / 2), y: floor((size.height - height) / 2),
                      width: width, height: height)
    }

    /// Keep the exposed short side at 24 mm even when the rails run along it.
    func aperture(portrait: Bool) -> CGSize {
        portrait ? CGSize(width: 24, height: 24 * ratio) : CGSize(width: 24 * ratio, height: 24)
    }
}

nonisolated enum CameraHome: String, CaseIterable, Identifiable {
    case tools, camera
    var id: String { rawValue }
}

nonisolated enum CameraPreference {
    static let home = "fffilm.camera.home"
    static let mirror = "fffilm.camera.mirror"
    static let framePreview = "fffilm.camera.framePreview"
    static let showHistogram = "fffilm.camera.showHistogram"
    static let highlightEV = "fffilm.camera.highlightEV"
    static let shadowEV = "fffilm.camera.shadowEV"
    static let edgePosition = "fffilm.camera.edgePosition"
    static let plain = "fffilm.camera.plain"
    static let original = "fffilm.camera.original"
    static let autoCorrectScan = "fffilm.camera.autoCorrectScan"
    static let tint = "fffilm.camera.tint"
    static let stock = "fffilm.camera.stock"
    static let aspect = "fffilm.camera.aspect"
    static let metering = "fffilm.camera.metering"
    static let format = "fffilm.camera.format"
}

nonisolated struct RollPosition: Hashable, Codable, Sendable {
    static let length = 36
    let roll: Int
    let frame: Int

    var exposuresBeforeShot: Int { (roll - 1) * Self.length + frame - 1 }

    init(exposures: Int = 0) {
        roll = exposures / Self.length + 1
        frame = exposures % Self.length + 1
    }

    var label: String { String(format: "%03d · %02d/%d", roll, frame, Self.length) }
}

/// Older journals and exported TIFFs still need the video decoders. Only
/// still formats participate in new captures and the format menu.
nonisolated enum CameraSignal: String, CaseIterable, Codable, Sendable {
    case proRAW, bayerRAW, photo
    case appleLog2, appleLog, hlg

    static let automatic: [Self] = [.proRAW, .bayerRAW, .photo]
    /// The preferred still format, then the ones after it that a lens may
    /// offer instead. Always a tail of `automatic`: ProRAW must lead a request
    /// for the output to enable it, so it is never a fallback.
    var fallbacks: [Self] {
        let tail = Self.automatic.drop { $0 != self }
        return tail.isEmpty ? Self.automatic : Array(tail)
    }
    var isRAW: Bool { self == .proRAW || self == .bayerRAW }
    var isVideo: Bool { self == .appleLog2 || self == .appleLog || self == .hlg }
    var originalName: String {
        if isRAW { return "original.dng" }
        return isVideo ? "original.tiff" : "original.jpg"
    }

    var badge: String {
        switch self {
        case .proRAW: "ProRAW"
        case .bayerRAW: "RAW"
        case .appleLog2: "LOG 2"
        case .appleLog: "LOG"
        case .hlg: "HLG"
        case .photo: "PHOTO"
        }
    }
    var tiffDescription: String { profile + " / 10-bit camera frame in 16-bit RGB" }
    var profile: String {
        switch self {
        case .proRAW: "Apple ProRAW"
        case .bayerRAW: "Bayer RAW"
        case .appleLog2: "Apple Log 2 / Apple Gamut"
        case .appleLog: "Apple Log / BT.2020"
        case .hlg: "HLG / BT.2020"
        case .photo: "PHOTO"
        }
    }
}

/// A shutter press owns its choices, even after switching lenses, stocks or workspaces.
nonisolated struct PhotoRecipe: Equatable, Codable, Sendable {
    // A retry can outlive an app update. Version the processing independently
    // of the camera signal so old negatives and their frame edges stay paired.
    enum Process: Int, Codable, Sendable { case original = 1, layered = 2, densityGrain = 3 }

    /// Absent for Auto, the negative workbench and pending pre-Pro photos.
    /// A clear lens in Pro still exposes daylight stocks at their own balance.
    struct Pro: Codable, Hashable, Sendable {
        let filter: FilmFilter
        let autoCorrectScan: Bool
        var nd: FilmND = .clear
    }

    var stock: FilmStock
    var aspect: PhotoAspect
    var portrait: Bool
    var mirror: Bool
    var savePlain: Bool
    var saveOriginal: Bool
    var seed: UInt32
    var signal: CameraSignal = .photo
    var whiteBalanceKelvin: Float = 5200
    static let tintRange = -100...100
    var tint: Int = 0
    var sharedAspect: CGFloat?
    // Physical RAW capture stays at native zoom. Save the crop with the
    // exposure so retries and previews reproduce it without altering the DNG.
    var cropZoom: CGFloat = 1
    var process: Process = .densityGrain
    var pro: Pro?
    var edgePosition: FilmEdgePosition = .automatic
    var edgeWidth: FilmEdgeWidth = .slim
    // Captured before filters and film. Missing for old jobs, stock previews
    // and the negative workbench, which have no corresponding live reference.
    var finderLight: CameraExposureReference?

    /// Only GOLD transports light and inhibition spatially in emulsion coordinates.
    var hasLayerExposure: Bool { stock == .gold200 && process != .original }

    /// Auto leaves daylight films balanced by the camera. A single neutral
    /// bracket suffices for them and for a silver image at every temperature.
    var variesWithIlluminant: Bool { stock.balanceKelvin != nil && (pro != nil || stock == .cine800t) }

    /// Allow for the extra film area and the optional full-frame album copy.
    /// The original in Application Support is budgeted separately.
    func estimatedAlbumBytes(pixels: Int64, sourceBytes: Int64) -> Int64 {
        pixels * (savePlain ? 5 : 3) + (saveOriginal ? sourceBytes : 0)
    }
}

nonisolated extension PhotoRecipe.Pro {
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        filter = try values.decode(FilmFilter.self, forKey: .filter)
        autoCorrectScan = try values.decode(Bool.self, forKey: .autoCorrectScan)
        nd = try values.decodeIfPresent(FilmND.self, forKey: .nd) ?? .clear
    }
}

nonisolated extension PhotoRecipe {
    private enum LegacyKey: String, CodingKey { case appleLog }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        stock = try values.decode(FilmStock.self, forKey: .stock)
        aspect = try values.decode(PhotoAspect.self, forKey: .aspect)
        portrait = try values.decode(Bool.self, forKey: .portrait)
        mirror = try values.decode(Bool.self, forKey: .mirror)
        savePlain = try values.decode(Bool.self, forKey: .savePlain)
        saveOriginal = try values.decode(Bool.self, forKey: .saveOriginal)
        seed = try values.decode(UInt32.self, forKey: .seed)
        whiteBalanceKelvin = try values.decode(Float.self, forKey: .whiteBalanceKelvin)
        let storedTint = try values.decodeIfPresent(Int.self, forKey: .tint) ?? 0
        tint = Self.tintRange.contains(storedTint) ? storedTint : 0
        sharedAspect = try values.decodeIfPresent(CGFloat.self, forKey: .sharedAspect)
        cropZoom = try values.decodeIfPresent(CGFloat.self, forKey: .cropZoom) ?? 1
        process = try values.decodeIfPresent(Process.self, forKey: .process) ?? .original
        pro = try values.decodeIfPresent(Pro.self, forKey: .pro)
        edgePosition = try values.decodeIfPresent(FilmEdgePosition.self, forKey: .edgePosition) ?? .automatic
        edgeWidth = try values.decodeIfPresent(FilmEdgeWidth.self, forKey: .edgeWidth) ?? .full
        finderLight = try values.decodeIfPresent(CameraExposureReference.self, forKey: .finderLight)
        if values.contains(.signal) {
            signal = try values.decode(CameraSignal.self, forKey: .signal)
        } else {
            let legacy = try decoder.container(keyedBy: LegacyKey.self)
            signal = try legacy.decode(Bool.self, forKey: .appleLog) ? .appleLog : .photo
        }
    }
}

nonisolated struct CameraShot: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    let date: Date
    let recipe: PhotoRecipe
    let position: RollPosition
    // A pre-budget journal can still resume with its original recipe and ID.
    var estimatedAlbumBytes: Int64?
    // Only an explicit recovery choice replaces the planned album versions.
    // Missing in older journals, whose original recipe remains authoritative.
    var originalOnly: Bool?
    // Older shots belong to the default project. A queued job never follows
    // a later project selection, even if delivery takes several launches.
    var projectID: UUID?
    var albumProjectID: UUID { projectID ?? CameraProject.standard.id }
}

nonisolated enum CameraPhotoError: Error, Equatable {
    case unavailable, processing, storage, denied, capture, original, projectHasPendingPhotos
}
#endif
