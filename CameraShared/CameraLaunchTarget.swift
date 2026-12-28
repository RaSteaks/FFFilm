#if os(iOS)
import AppIntents
import Foundation

/// Keep "current" in the launch configuration only. A stored photo always names a real stock.
nonisolated enum CameraLaunchTarget: String, AppEnum {
    case current
    case gold200, ultramax400, e100, portra400, ektar100, triX400, c200, fuji400, xtra400, provia100f, cine50d, cine400d, cine800t

    var stock: FilmStock? { FilmStock(rawValue: rawValue) }

    static let typeDisplayRepresentation = TypeDisplayRepresentation(
        name: LocalizedStringResource("intent.camera.stock", table: "CameraIntents")
    )

    // App Intents extracts these literal display names at build time.
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .current: DisplayRepresentation(title: LocalizedStringResource("intent.camera.current", table: "CameraIntents")),
        .gold200: "GOLD 200",
        .ultramax400: "ULTRAMAX 400",
        .e100: "EKTACHROME E100",
        .portra400: "PORTRA 400",
        .ektar100: "EKTAR 100",
        .triX400: "TRI-X 400",
        .c200: "C200",
        .fuji400: "FUJIFILM 400",
        .xtra400: "SUPERIA X-TRA 400",
        .provia100f: "PROVIA 100F",
        .cine50d: "CineStill 50D",
        .cine400d: "CineStill 400D",
        .cine800t: "CineStill 800T",
    ]
}
#endif
