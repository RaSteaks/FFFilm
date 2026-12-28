#if os(iOS)
import Foundation

nonisolated struct RollPosition: Hashable, Codable, Sendable {
    static let length = 36
    let roll: Int
    let frame: Int

    var exposuresBeforeShot: Int { (roll - 1) * Self.length + frame - 1 }

    init(exposures: Int = 0) {
        roll = exposures / Self.length + 1
        frame = exposures % Self.length + 1
    }

    // The counter points at the next frame. A fresh roll starts with an empty ring.
    var completedFraction: Double { Double(frame - 1) / Double(Self.length) }

    var label: String { String(format: "%03d · %02d/%d", roll, frame, Self.length) }
}
#endif
