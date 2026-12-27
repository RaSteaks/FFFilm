import SwiftUI

/// App-wide language and storage preferences are shared across windows and retained after relaunch.
struct SettingsView: View {
    #if os(iOS)
    var body: some View {
        SettingsScroll { GeneralSettings() }
            // Native navigation bars cache localized keys; change the resolved title on each switch.
            .navigationTitle(AppText.localized("settings.title"))
    }
    #else
    @AppStorage(StorageUnit.preferenceKey) private var unit: StorageUnit = .decimal
    @Bindable private var appearance = WorkbenchAppearance.shared
    @Bindable private var languagePreference = AppLanguagePreference.shared

    var body: some View {
        // Each native row already supplies its label; avoid duplicate headings and
        // routine persistence instructions, keeping unit explanations in the disclosure.
        Form {
            Section {
                // Native names remain recognizable even when the current language is unfamiliar.
                Picker("settings.language", selection: $languagePreference.language) {
                    ForEach(AppLanguage.allCases) { language in
                        Text(verbatim: language.nativeName).tag(language)
                    }
                }
                .accessibilityIdentifier("app-language-picker")
                Toggle("settings.highContrast", isOn: $appearance.highContrast)
            }
            Section {
                Picker("settings.capacity", selection: $unit) {
                    ForEach(StorageUnit.allCases) { Text($0.title).tag($0) }
                }
                .accessibilityIdentifier("storage-unit-picker")
                // Keep collapsed explanations in the same section as the capacity preference.
                DisclosureGroup("settings.details") {
                    StorageUnitExplanation().padding(.vertical, 8)
                }
                .accessibilityIdentifier("storage-unit-details")
            }
            Section {
                Link(destination: AppLinks.repository) {
                    HStack(spacing: 12) {
                        Image(systemName: "chevron.left.forwardslash.chevron.right")
                            .font(.title3)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("settings.repository")
                                .font(.headline)
                            Text(verbatim: AppLinks.repositoryName)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 8)
                        Image(systemName: "arrow.up.right")
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                    }
                    .foregroundStyle(.primary)
                    .padding(.vertical, 8)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("github-repository-link")
            }
            Section {
                LabeledContent {
                    Text(verbatim: AppLinks.feedbackEmail)
                        .textSelection(.enabled)
                        .accessibilityIdentifier("feedback-email")
                } label: {
                    Label("feedback.email.title", systemImage: "envelope")
                }
            } header: {
                Text("feedback.email.section")
            } footer: {
                // Keep attribution and the registration number separate from preference rows.
                AppRegistrationFooter().padding(.top, 8)
            }
        }
        .formStyle(.grouped)
        // Native navigation bars cache localized keys; change the resolved title on each switch.
        .navigationTitle(AppText.localized("settings.title"))
        .preferredColorScheme(.dark)
        .frame(width: 560, height: 580)
    }
    #endif
}

enum AppLinks {
    static let repositoryName = "RaSteaks/FFFilm"
    static let repository = URL(string: "https://github.com/RaSteaks/FFFilm")!
    static let feedbackEmail = "zhuyutian041119@foxmail.com"
}

/// The difference between 1000 and 1024, and what it changes in the results.
struct StorageUnitExplanation: View {
    /// The row that opens this on iOS already carries the title.
    var titled = true

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if titled { Text("settings.unitDifferenceTitle").font(.headline) }
            Text("settings.decimalExplanation")
            Text("settings.binaryExplanation")
            Text("settings.unitDifferenceNote")
            Divider()
            Text("settings.impactTitle").font(.headline)
            Text("settings.impactExplanation")
            Link(destination: URL(string: "https://support.apple.com/en-us/102119")!) { Text("settings.appleLink").underline(!titled) }
            Link(destination: URL(string: "https://devblogs.microsoft.com/oldnewthing/20090611-00/?p=17933")!) { Text("settings.microsoftLink").underline(!titled) }
        }
    }
}

struct AppRegistrationFooter: View {
    var body: some View {
        VStack(spacing: 8) {
            AppCopyrightFooter()
            // The registered identifier stays unchanged in both app languages.
            Text(verbatim: "浙ICP备2026090281号-2A")
                .font(.caption2)
                .foregroundStyle(Palette.muted)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity)
                .accessibilityIdentifier("app-icp-registration")
        }
    }
}

#if os(macOS)
/// The desktop toolbar opens the native settings scene; iOS uses its settings tab.
struct SettingsButton: View {
    var body: some View {
        SettingsLink { Label("nav.settings", systemImage: "gearshape") }
            .help(Text("settings.shortcut"))
            .accessibilityIdentifier("settings-action")
    }
}
#endif
