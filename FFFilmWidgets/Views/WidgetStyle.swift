import Foundation
import SwiftUI
import WidgetKit

/// Widget ink is white at an opacity rather than a grey, so full colour, accented,
/// vibrant and clear rendering keep the same hierarchy over the dark body or the system glass.
enum WidgetInk {
    static let ink = Color.white.opacity(0.95)
    static let muted = Color.white.opacity(0.62)
    static let deep = Color.white.opacity(0.40)
    /// The three time slices of the app icon, darkest first.
    static let slices = [Color.white.opacity(0.50), Color.white.opacity(0.73), Color.white.opacity(0.91)]
}

extension Image {
    /// The viewfinder around the icon's time slices. A custom SF Symbol, so it follows font weight and size.
    static var filmViewfinder: Image { Image("fffilm.viewfinder") }
}

extension RollPosition {
    var rollText: String { String(format: "%03d", roll) }
    var frameText: String { String(format: "%02d", frame) }
    var frameOfRollText: String { "\(frameText)/\(Self.length)" }
}

extension View {
    /// Every family reads as one element with the same sentence and hint, so VoiceOver never depends on layout or colour.
    func filmCameraAccessibility(_ snapshot: CameraWidgetSnapshot?) -> some View {
        accessibilityElement(children: .ignore)
            .accessibilityLabel(Self.filmCameraLabel(snapshot))
            .accessibilityHint(Text("widget.camera.accessibilityHint"))
    }

    private static func filmCameraLabel(_ snapshot: CameraWidgetSnapshot?) -> Text {
        guard let snapshot else { return Text("widget.camera.title") }
        let position = snapshot.position
        return Text("widget.camera.accessibilityLabel \(snapshot.displayName) \(position.roll) \(position.frame) \(RollPosition.length)")
    }
}
