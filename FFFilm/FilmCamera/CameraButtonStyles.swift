#if os(iOS)
import SwiftUI

extension EnvironmentValues {
    /// The controls lie over the picture, where a bare symbol would be lost.
    @Entry var cameraControlsOverPicture = false
}

/// The round controls beside the shutter. Only the shutter and an active
/// control are solid; the others are bare symbols on the black margin and
/// show their disc while pressed.
struct CameraDiscStyle: ButtonStyle {
    static let size: CGFloat = 50
    var filled = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.cameraControlsOverPicture) private var overPicture

    func makeBody(configuration: Configuration) -> some View {
        let down = configuration.isPressed
        let disc = filled || overPicture || down
        configuration.label
            .frame(width: Self.size, height: Self.size)
            // A larger symbol would leave its disc. The labels stay available
            // to VoiceOver at every size.
            .dynamicTypeSize(...DynamicTypeSize.xxLarge)
            .foregroundStyle(filled ? Palette.background : Palette.text)
            .background(filled ? Palette.text : Palette.surface.opacity(disc ? 1 : 0), in: Circle())
            .overlay { Circle().strokeBorder(Palette.line.opacity(disc && !filled ? 1 : 0)) }
            .animation(reduceMotion ? nil : TouchMotion.select, value: filled)
            .animation(reduceMotion ? nil : TouchMotion.select, value: overPicture)
            .scaleEffect(down && !reduceMotion ? 0.88 : 1)
            .opacity(!isEnabled ? 0.45 : down ? 0.85 : 1)
            .animation(reduceMotion ? nil : TouchMotion.press(down), value: down)
            // Each exposure disables the row for a moment. Fade instead of blinking.
            .animation(.easeOut(duration: 0.2), value: isEnabled)
            .contentShape(Rectangle())
    }
}

/// Only the button moves inside its ring, like a mechanical release.
struct CameraShutterStyle: ButtonStyle {
    static let size: CGFloat = 72
    let shooting: Bool
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let down = configuration.isPressed
        ZStack {
            Circle().strokeBorder(Palette.text, lineWidth: 3)
            Circle().fill(Palette.text)
                .padding(6.5)
                .scaleEffect(shooting ? 0.74 : down ? 0.88 : 1)
            configuration.label
        }
        .frame(width: Self.size, height: Self.size)
        .opacity(isEnabled || shooting ? 1 : 0.45)
        .animation(reduceMotion ? nil : TouchMotion.press(down), value: down)
        .animation(reduceMotion ? nil : TouchMotion.select, value: shooting)
        .contentShape(Circle())
    }
}

/// Six dots that gather into a cross while the tray is open.
struct CameraTrayGlyph: View {
    let open: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let grid: [CGSize] = [-4.5, 4.5].flatMap { y in [-9, 0, 9].map { x in CGSize(width: x, height: y) } }
    private static let cross = [CGSize(width: -7, height: -7), .zero, CGSize(width: 7, height: -7),
                                CGSize(width: -7, height: 7), .zero, CGSize(width: 7, height: 7)]

    var body: some View {
        ZStack {
            ForEach(Self.grid.indices, id: \.self) { index in
                Circle().frame(width: open ? 2.5 : 4.5, height: open ? 2.5 : 4.5)
                    .offset(open ? Self.cross[index] : Self.grid[index])
            }
            // The strokes that make the cross grow from its centre.
            ForEach([45.0, -45], id: \.self) { angle in
                Capsule().frame(width: open ? 18 : 0, height: 2.5).rotationEffect(.degrees(angle)).opacity(open ? 1 : 0)
            }
        }
        .animation(reduceMotion ? nil : TouchMotion.select, value: open)
    }
}
#endif
