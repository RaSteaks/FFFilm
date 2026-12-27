#if os(iOS)
import SwiftUI

/// The settings of the app itself. What shapes a photo is set in the camera.
struct GeneralSettings: View {
    @AppStorage(StorageUnit.preferenceKey) private var unit: StorageUnit = .decimal
    @AppStorage("fffilm.dialSound") private var dialSound = true
    @Bindable private var appearance = WorkbenchAppearance.shared
    @Bindable private var languagePreference = AppLanguagePreference.shared
    @Bindable private var camera = CameraPreferences.shared
    @State private var explainsUnits = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 24) {
            SettingsCard(title: "settings.section.app") {
                SettingsField(title: "camera.home", symbol: "house") {
                    // Nothing is chosen until the first launch has asked.
                    TouchSegments(title: "camera.home", values: [CameraHome.camera, .tools].map(Optional.some),
                                  selection: $camera.home, identifier: "camera-home-picker", name: homeName) { home in
                        Text(verbatim: homeName(home)).font(.subheadline.weight(.medium))
                    }
                }
                SettingsField(title: "settings.language", symbol: "character.bubble") {
                    // Native names remain recognizable even when the current language is unfamiliar.
                    TouchSegments(title: "settings.language", values: AppLanguage.allCases,
                                  selection: $languagePreference.language, identifier: "app-language-picker",
                                  name: \.nativeName) { language in
                        Text(verbatim: language.nativeName).font(.subheadline.weight(.medium))
                    }
                }
            }
            SettingsCard(title: "settings.section.readouts") {
                SettingsField(title: "settings.capacity", symbol: "internaldrive") {
                    TouchSegments(title: "settings.capacity", values: StorageUnit.allCases, selection: $unit,
                                  identifier: "storage-unit-picker", minHeight: 48,
                                  name: { AppText.resource($0.title) }) { unit in
                        VStack(spacing: 2) {
                            Text(unit == .decimal ? "settings.decimal" : "settings.binary")
                                .font(.subheadline.weight(.medium))
                            Text(verbatim: unit == .decimal ? "1 GB = 1000 MB" : "1 GiB = 1024 MiB")
                                .font(.caption.monospaced()).opacity(0.7)
                                .lineLimit(1).minimumScaleFactor(0.7)
                        }
                    }
                }
                unitDetails
                SettingsToggle(title: "settings.highContrast", symbol: "circle.lefthalf.filled",
                               identifier: "settings-high-contrast", isOn: $appearance.highContrast)
                SettingsToggle(title: "settings.dialSound", symbol: "speaker.wave.2",
                               identifier: "settings-dial-sound", isOn: $dialSound)
            }
            SettingsCard(title: "settings.section.about") {
                Link(destination: AppLinks.repository) {
                    SettingsLabel(title: "settings.repository", detail: "\(AppLinks.repositoryName)",
                                  symbol: "chevron.left.forwardslash.chevron.right")
                }
                .buttonStyle(SettingsLinkStyle(arrow: "arrow.up.right"))
                .accessibilityIdentifier("github-repository-link")
                VStack(alignment: .leading, spacing: 2) {
                    SettingsLabel(title: "feedback.email.title", symbol: "envelope")
                    Text(verbatim: AppLinks.feedbackEmail)
                        .font(.footnote).foregroundStyle(Palette.muted)
                        .textSelection(.enabled)
                        .padding(.leading, SettingsLabel.textInset - SettingsLabel.inset)
                        .accessibilityIdentifier("feedback-email")
                }
                .settingsRow()
            }
            // Keep attribution and the registration number separate from preference rows.
            AppRegistrationFooter()
        }
    }

    private var unitDetails: some View {
        VStack(spacing: 0) {
            Button {
                withAnimation(reduceMotion ? nil : TouchMotion.reveal) { explainsUnits.toggle() }
            } label: {
                HStack {
                    SettingsLabel(title: "settings.unitDifferenceTitle", symbol: "info.circle")
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.down").font(.footnote.bold())
                        .foregroundStyle(Palette.muted)
                        .rotationEffect(.degrees(explainsUnits ? 180 : 0))
                        .accessibilityHidden(true)
                }
                .settingsRow()
            }
            .buttonStyle(SpringPressStyle(scale: 0.98))
            .accessibilityValue(Text(explainsUnits ? "settings.expanded" : "settings.collapsed"))
            .accessibilityIdentifier("storage-unit-details")
            if explainsUnits {
                StorageUnitExplanation(titled: false)
                    .font(.subheadline)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, SettingsLabel.inset).padding(.bottom, 16)
                    .transition(.opacity)
            }
        }
        // Uncovered as the rows below make room, never drawn through them.
        .clipped()
    }

    private func homeName(_ home: CameraHome?) -> String {
        guard let home else { return AppText.key("camera.choose") }
        return AppText.key(home == .camera ? "camera.title" : "camera.tools")
    }
}
#endif
