import AppIntents
import SwiftUI

extension FFFilmShortcuts {
    // App Intents can synchronously load the catalogue. The first window
    // to finish opening starts this utility task once for the whole process.
    static let launchRefresh = Task.detached(priority: .utility) {
        FFFilmShortcuts.updateAppShortcutParameters()
    }
}

@main
struct FFFilmApp: App {
    #if os(iOS)
    @Environment(\.scenePhase) private var appPhase
    /// Lets the film camera keep a phone's interface in portrait.
    @UIApplicationDelegateAdaptor(CameraOrientationDelegate.self) private var orientationDelegate
    #endif
    init() {
        #if os(macOS)
        _ = FFFilmShortcuts.launchRefresh
        #endif
        #if DEBUG
        // UI regression launches opt into a clean shutter memory; normal launches restore it.
        if ProcessInfo.processInfo.environment["FFFILM_UI_RESET_SHUTTER"] == "1" {
            UserDefaults.standard.removeObject(forKey: ShutterSettingsMemory.key)
            UserDefaults.standard.removeObject(forKey: ShutterWorkspace.rigsKey)
            UserDefaults.standard.removeObject(forKey: ShutterWorkspace.libraryKey)
        }
        // Workflows that read RATE values (such as FPS import) start from default camera formats.
        if ProcessInfo.processInfo.environment["FFFILM_UI_RESET_CAMERA_MEMORY"] == "1" {
            UserDefaults.standard.removeObject(forKey: CalculatorStore.cameraMemoryKey)
        }
        // Summary workflows start from an empty, persisted shooting-day list.
        if ProcessInfo.processInfo.environment["FFFILM_UI_RESET_SUMMARY"] == "1" {
            UserDefaults.standard.removeObject(forKey: RecordingSummary.key)
            UserDefaults.standard.removeObject(forKey: RecordingSummary.daysKey)
        }
        #endif
        #if DEBUG && targetEnvironment(simulator)
        // Isolate language UI regressions without changing production launch behavior.
        if ProcessInfo.processInfo.environment["FFFILM_UI_RESET_LANGUAGE"] == "1" {
            UserDefaults.standard.removeObject(forKey: AppLanguage.preferenceKey)
        }
        #endif
    }

    #if os(macOS)
    // Quit and window-close both protect unsaved film documents; iOS has no delegate bridge.
    @NSApplicationDelegateAdaptor(FilmAppDelegate.self) private var filmDelegate
    #endif
    var body: some Scene {
        WindowGroup {
            // Updating the environment preserves tabs, editor drafts and active image sessions.
            ContentView().environment(\.locale, AppLanguagePreference.shared.language.locale)
        }
        #if os(iOS)
        // Aggregate phase across iPad windows. Closing a camera cover must not
        // cancel the application-wide delivery of previously accepted photos.
        .onChange(of: appPhase, initial: true) { previous, phase in
            // Only the initial notification repeats the same phase. Overlap
            // the selected home's immutable data with the first layout, but
            // never run a GPU warm-up for a background launch or open a lens.
            if previous == phase, phase != .background {
                let preferences = CameraPreferences.shared
                switch preferences.home {
                case .camera: FilmCameraModel.prewarmMetering(for: preferences.simulatedStock)
                case .tools:
                    Task.detached(priority: .userInitiated) { _ = CatalogData.bundled }
                case nil: break
                }
            }
            if phase == .active { Task { await CameraDelivery.shared.activate() } }
            if phase == .background { CameraDelivery.shared.suspend() }
        }
        #endif
        #if os(macOS)
        // Each window retains its own calculator store; commands follow the focused window.
        .defaultSize(width: 1040, height: 760)
        .windowToolbarStyle(.unified)
        // The film workbench now lives as a tab inside the main window; its
        // document commands act through the focused scene's film store.
        .commands { MacWorkbenchCommands() }
        .commands { FilmCommands() }
        #endif
        #if os(macOS)
        // Preferences are app-wide, while calculator scenes retain independent selections.
        Settings {
            SettingsView().environment(\.locale, AppLanguagePreference.shared.language.locale)
        }
        #endif
    }
}
