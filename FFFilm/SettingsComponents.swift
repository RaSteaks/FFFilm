#if os(iOS)
import SwiftUI

/// The page behind the settings of the app and those of the camera.
struct SettingsScroll<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            content
                // Explanations stay readable in a wide iPad window.
                .frame(maxWidth: 648)
                .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 32)
                .frame(maxWidth: .infinity)
        }
        .background(Palette.background)
        .tint(Palette.text)
        .preferredColorScheme(.dark)
    }
}

/// Settings that belong together, on one surface with a hairline between them.
struct SettingsCard<Content: View>: View {
    let title: LocalizedStringKey
    var footer: LocalizedStringKey?
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Palette.muted)
                .padding(.horizontal, SettingsLabel.inset)
                .accessibilityAddTraits(.isHeader)
            VStack(spacing: 0) {
                Group(subviews: content) { rows in
                    ForEach(rows) { row in
                        if row.id != rows.first?.id {
                            Rectangle().fill(Palette.line).frame(height: 0.5)
                                .padding(.leading, SettingsLabel.textInset)
                        }
                        row
                    }
                }
            }
            .background(Palette.surface)
            // Rows that open must not show below the card before it has grown.
            .clipShape(RoundedRectangle(cornerRadius: 20))
            .overlay { RoundedRectangle(cornerRadius: 20).strokeBorder(Palette.line).allowsHitTesting(false) }
            if let footer {
                Text(footer)
                    .font(.footnote)
                    .foregroundStyle(Palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, SettingsLabel.inset)
            }
        }
    }
}

/// Symbol, name and, where the name leaves a question open, one line of explanation.
struct SettingsLabel: View {
    static let inset: CGFloat = 16
    static let textInset: CGFloat = inset + 24 + 12

    let title: LocalizedStringKey
    var detail: LocalizedStringKey?
    let symbol: String

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.body.weight(.medium))
                .foregroundStyle(Palette.muted)
                .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                .frame(width: 24)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let detail { Text(detail).font(.footnote).foregroundStyle(Palette.muted) }
            }
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct SettingsToggle: View {
    let title: LocalizedStringKey
    var detail: LocalizedStringKey?
    let symbol: String
    let identifier: String
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) { SettingsLabel(title: title, detail: detail, symbol: symbol) }
            .toggleStyle(WorkbenchSwitchStyle())
            .settingsRow()
            .accessibilityIdentifier(identifier)
    }
}

/// A name above a control that needs the full width.
struct SettingsField<Content: View>: View {
    let title: LocalizedStringKey
    let symbol: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // The control repeats the name for VoiceOver.
            SettingsLabel(title: title, symbol: symbol).accessibilityHidden(true)
            content
        }
        .settingsRow()
    }
}

/// A row that leads somewhere. Only its arrow moves under the finger.
struct SettingsLinkStyle: ButtonStyle {
    /// The direction the arrow gives: further in, or out of the app.
    let arrow: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let down = configuration.isPressed
        let outward = arrow == "arrow.up.right"
        HStack(spacing: 8) {
            configuration.label
            Spacer(minLength: 8)
            Image(systemName: arrow)
                .font(.footnote.bold())
                .foregroundStyle(down ? Palette.text : Palette.muted)
                .offset(x: down && !reduceMotion ? 3 : 0, y: down && outward && !reduceMotion ? -3 : 0)
                .accessibilityHidden(true)
        }
        .settingsRow()
        .background(Palette.controlSurface.opacity(down ? 1 : 0))
        .contentShape(.rect)
        .animation(reduceMotion ? nil : TouchMotion.press(down), value: down)
    }
}

extension View {
    func settingsRow() -> some View {
        frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
            .padding(.horizontal, SettingsLabel.inset).padding(.vertical, 12)
    }
}
#endif
