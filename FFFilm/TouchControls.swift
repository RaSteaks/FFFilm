#if os(iOS)
import SwiftUI

/// Timing shared by the camera and the settings. Motion stays within the control
/// that was touched. Pages and screens still change at once.
enum TouchMotion {
    /// A selection travelling to its new place.
    static let select = Animation.spring(duration: 0.32, bounce: 0.18)
    /// Rows that open below the control that owns them.
    static let reveal = Animation.spring(duration: 0.34, bounce: 0.06)
    /// Camera symbols turning upright after the phone, without overshoot.
    static let turn = Animation.spring(duration: 0.4, bounce: 0)

    /// Down at once, back with a little give.
    static func press(_ down: Bool) -> Animation {
        down ? .easeOut(duration: 0.09) : .spring(duration: 0.36, bounce: 0.42)
    }
}

/// Gives under the finger and springs back.
struct SpringPressStyle: ButtonStyle {
    var scale: CGFloat = 0.94
    var disabledOpacity = 0.45
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let down = configuration.isPressed
        configuration.label
            .contentShape(.rect)
            .scaleEffect(down && !reduceMotion ? scale : 1)
            .opacity(!isEnabled ? disabledOpacity : down ? 0.8 : 1)
            .animation(reduceMotion ? nil : TouchMotion.press(down), value: down)
    }
}

/// One choice out of a few, all in view. A single thumb travels between them,
/// so the eye can follow what changed.
struct TouchSegments<Value: Hashable, Segment: View>: View {
    let title: LocalizedStringKey
    let values: [Value]
    @Binding var selection: Value
    let identifier: String
    var minHeight: CGFloat = 40
    var track = Palette.controlSurface
    /// Spoken name of a choice. The label can then be a drawing or an abbreviation.
    let name: (Value) -> String
    var segmentIdentifier: (Value) -> String? = { _ in nil }
    @ViewBuilder let segment: (Value) -> Segment

    @Namespace private var space
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static var corner: CGFloat { 12 }

    var body: some View {
        // Side by side, long names would be cut off at accessibility sizes.
        let layout = textSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 2)) : AnyLayout(HStackLayout(spacing: 2))
        layout {
            ForEach(values, id: \.self) { value in
                Button { selection = value } label: { face(value) }
                    .buttonStyle(SpringPressStyle())
                    .matchedGeometryEffect(id: value, in: space)
                    .accessibilityLabel(Text(verbatim: name(value)))
                    .accessibilityAddTraits(value == selection ? .isSelected : [])
                    .accessibilityIdentifier(segmentIdentifier(value) ?? identifier + "-option")
            }
        }
        .foregroundStyle(Palette.text)
        .background { thumb }
        // Dark copies of the labels, seen only through the thumb. Every label
        // stays legible while the thumb passes, which a change of colour doesn't do.
        .overlay {
            layout { ForEach(values, id: \.self) { face($0) } }
                .foregroundStyle(Palette.background)
                .mask { thumb }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .padding(3)
        .background(track, in: RoundedRectangle(cornerRadius: Self.corner + 3))
        .animation(reduceMotion ? nil : TouchMotion.select, value: selection)
        .sensoryFeedback(.selection, trigger: selection)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
        .accessibilityValue(Text(verbatim: name(selection)))
        .accessibilityIdentifier(identifier)
    }

    private func face(_ value: Value) -> some View {
        segment(value)
            .padding(.horizontal, 6).padding(.vertical, 5)
            .frame(maxWidth: .infinity, minHeight: minHeight)
    }

    /// A preference that was never set has none.
    @ViewBuilder private var thumb: some View {
        if values.contains(selection) {
            RoundedRectangle(cornerRadius: Self.corner).fill(Palette.text)
                .matchedGeometryEffect(id: selection, in: space, isSource: false)
        }
    }
}
#endif
