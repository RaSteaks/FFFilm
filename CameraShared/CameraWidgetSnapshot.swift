#if os(iOS)
import Foundation

/// The widget only needs the active roll. Project and photo data stay in the app.
nonisolated struct CameraWidgetSnapshot: Codable, Equatable, Sendable {
    let stock: FilmStock
    let position: RollPosition
    let updatedAt: Date

    static let gallery = CameraWidgetSnapshot(stock: .gold200, position: RollPosition(exposures: 11), updatedAt: .now)
}
#endif
