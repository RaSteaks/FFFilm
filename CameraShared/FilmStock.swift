#if os(iOS)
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
}
#endif
