#if os(iOS)
import SwiftUI

/// The aspect and the edge position, opposite the way back in the header,
/// so neither covers the picture. A narrow header keeps only the edge symbol.
struct CameraFrameBar: View {
    static let height: CGFloat = 44
    /// Each button's inner margin. The header pulls the last one into its own.
    static let padding: CGFloat = 8

    let model: FilmCameraModel
    var edgeName = true
    let chooseAspect: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let framed = model.preferences.framePreview
        HStack(spacing: 0) {
            Button(action: chooseAspect) {
                HStack(spacing: 6) {
                    AspectGlyph(ratio: model.preferences.aspect.ratio(portrait: model.portrait))
                        .foregroundStyle(Palette.muted)
                    Text(verbatim: model.preferences.aspect.rawValue).monospacedDigit()
                }
                .fixedSize()
                .cameraUprightInHeader(height: Self.height)
                .padding(.horizontal, Self.padding)
                .frame(minHeight: Self.height)
                .contentShape(Rectangle())
            }
            .disabled(!model.live || model.shooting)
            .accessibilityLabel("camera.aspect")
            .accessibilityValue(model.preferences.aspect.rawValue)
            .accessibilityIdentifier("camera-aspect-shortcut")
            if framed {
                Rectangle().fill(Palette.line).frame(width: 1, height: 14).accessibilityHidden(true)
                CameraEdgeSwitch(model: model, plain: true, showsName: edgeName)
                    .transition(.opacity)
            }
        }
        .font(.caption.weight(.semibold))
        .lineLimit(1)
        .fixedSize()
        .buttonStyle(SpringPressStyle())
        // One line at every text size, as with the lens stops.
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .animation(reduceMotion ? nil : TouchMotion.select, value: framed)
    }
}

/// The chosen frame, drawn to proportion.
private struct AspectGlyph: View {
    let ratio: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let side: CGFloat = 15
        RoundedRectangle(cornerRadius: 2).strokeBorder(lineWidth: 1.5)
            .frame(width: ratio >= 1 ? side : side * ratio, height: ratio >= 1 ? side / ratio : side)
            .frame(width: side, height: side)
            .animation(reduceMotion ? nil : TouchMotion.select, value: ratio)
            .accessibilityHidden(true)
    }
}
#endif
