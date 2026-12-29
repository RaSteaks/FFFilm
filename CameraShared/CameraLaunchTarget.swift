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

    // App Intents extracts these literal display names at build time. Product names are never
    // translated; the shared table keeps them out of each target's Localizable catalog.
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .current: DisplayRepresentation(title: LocalizedStringResource("intent.camera.current", table: "CameraIntents")),
        .gold200: DisplayRepresentation(title: LocalizedStringResource("GOLD 200", table: "CameraIntents")),
        .ultramax400: DisplayRepresentation(title: LocalizedStringResource("ULTRAMAX 400", table: "CameraIntents")),
        .e100: DisplayRepresentation(title: LocalizedStringResource("EKTACHROME E100", table: "CameraIntents")),
        .portra400: DisplayRepresentation(title: LocalizedStringResource("PORTRA 400", table: "CameraIntents")),
        .ektar100: DisplayRepresentation(title: LocalizedStringResource("EKTAR 100", table: "CameraIntents")),
        .triX400: DisplayRepresentation(title: LocalizedStringResource("TRI-X 400", table: "CameraIntents")),
        .c200: DisplayRepresentation(title: LocalizedStringResource("C200", table: "CameraIntents")),
        .fuji400: DisplayRepresentation(title: LocalizedStringResource("FUJIFILM 400", table: "CameraIntents")),
        .xtra400: DisplayRepresentation(title: LocalizedStringResource("SUPERIA X-TRA 400", table: "CameraIntents")),
        .provia100f: DisplayRepresentation(title: LocalizedStringResource("PROVIA 100F", table: "CameraIntents")),
        .cine50d: DisplayRepresentation(title: LocalizedStringResource("CineStill 50D", table: "CameraIntents")),
        .cine400d: DisplayRepresentation(title: LocalizedStringResource("CineStill 400D", table: "CameraIntents")),
        .cine800t: DisplayRepresentation(title: LocalizedStringResource("CineStill 800T", table: "CameraIntents")),
    ]
}
#endif
