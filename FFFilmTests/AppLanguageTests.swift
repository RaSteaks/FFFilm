import Foundation
import Testing
@testable import FFFilm

@MainActor
struct AppLanguageTests {
    @Test func systemFallbackAndSavedChoice() throws {
        let suite = "AppLanguageTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(AppLanguage.initial(defaults: defaults, preferredLanguages: ["zh-Hans-CN"]) == .simplifiedChinese)
        #expect(AppLanguage.initial(defaults: defaults, preferredLanguages: ["zh-CN"]) == .simplifiedChinese)
        #expect(AppLanguage.initial(defaults: defaults, preferredLanguages: ["en-GB"]) == .english)
        #expect(AppLanguage.initial(defaults: defaults, preferredLanguages: ["ja-JP"]) == .english)
        #expect(AppLanguage.initial(defaults: defaults, preferredLanguages: ["zh-Hant-TW"]) == .english)
        #expect(AppLanguage.initial(defaults: defaults, preferredLanguages: []) == .english)
        defaults.set("invalid", forKey: AppLanguage.preferenceKey)
        #expect(AppLanguage.initial(defaults: defaults, preferredLanguages: ["zh-Hans"]) == .simplifiedChinese)

        let preference = AppLanguagePreference(defaults: defaults, preferredLanguages: ["en"])
        preference.language = .simplifiedChinese
        // A fresh preference must restore the override even with a different system language.
        let restored = AppLanguagePreference(defaults: defaults, preferredLanguages: ["en"])
        #expect(restored.language == .simplifiedChinese)
        preference.language = .english
        #expect(AppLanguagePreference(defaults: defaults, preferredLanguages: ["zh-Hans"]).language == .english)
    }

    @Test func dynamicTextFollowsTheSelectedLanguage() {
        let preference = AppLanguagePreference.shared
        let oldLanguage = preference.language
        let oldSaved = UserDefaults.standard.object(forKey: AppLanguage.preferenceKey)
        defer {
            preference.language = oldLanguage
            if let oldSaved { UserDefaults.standard.set(oldSaved, forKey: AppLanguage.preferenceKey) }
            else { UserDefaults.standard.removeObject(forKey: AppLanguage.preferenceKey) }
        }
        preference.language = .simplifiedChinese
        #expect(AppText.localized("settings.title") == "设置")
        #expect(AppText.localized("settings.language") == "应用语言")
        #expect(AppText.resource(StorageUnit.decimal.title).contains("十进制"))
        #expect(AppText.imported(sensorFps: 48, projectFps: 24).contains("48"))
        #expect(AppText.imported(sensorFps: 48, projectFps: nil) == "已导入相机帧率 48 fps")
        #expect(ShutterInputField.sensorFps.error(for: -1)?.contains("请输入") == true)
        preference.language = .english
        #expect(AppText.localized("settings.title") == "Settings")
        #expect(AppText.localized("settings.language") == "App language")
        #expect(AppText.resource(StorageUnit.decimal.title).contains("Decimal"))
        #expect(AppText.imported(sensorFps: 48, projectFps: nil) == "Imported camera rate 48 fps")
        #expect(AppText.imported(sensorFps: 48, projectFps: 24) == "Imported: camera 48 fps · project 24 fps")
        #expect(ShutterInputField.sensorFps.error(for: -1)?.hasPrefix("Enter") == true)
    }

    @Test func privacyDescriptionsMatchPlatform() throws {
        // Check the packaged plist: Xcode can synthesize empty keys from SDK-conditional settings.
        for key in ["NSCameraUsageDescription", "NSPhotoLibraryAddUsageDescription"] {
            #if os(iOS)
            let description = try #require(Bundle.main.infoDictionary?[key] as? String)
            #expect(!description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            for language in AppLanguage.allCases {
                let localized = language.bundle.localizedString(forKey: key, value: nil, table: "InfoPlist")
                #expect(!localized.isEmpty && localized != key)
            }
            #else
            // The desktop workbench uses selected files, with no camera or Photos access.
            #expect(Bundle.main.infoDictionary?[key] == nil)
            #endif
        }
    }
}
