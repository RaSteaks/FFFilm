#if os(iOS)
import Foundation
import OSLog
import WidgetKit

/// One publisher for the application-wide roll ledger, independent of the number of open windows.
@MainActor
final class CameraWidgetPublisher {
    static func live() -> CameraWidgetPublisher? {
        // Test hosts and UI automation can activate the app even without mounting a test camera.
        let environment = ProcessInfo.processInfo.environment
        guard environment["FFFILM_CAMERA_FIXTURE"] == nil,
              environment["FFFILM_DISABLE_WIDGET_WRITES"] != "1",
              !environment.keys.contains(where: { $0.hasPrefix("XCTest") }),
              let store = CameraWidgetStore.shared else { return nil }
        return CameraWidgetPublisher(preferences: .shared, store: store) { stockChanged in
            WidgetCenter.shared.reloadTimelines(ofKind: CameraWidgetKind.widget)
            if stockChanged { ControlCenter.shared.reloadControls(ofKind: CameraWidgetKind.control) }
        }
    }

    let preferences: CameraPreferences
    private let store: CameraWidgetStore
    private let reload: @MainActor (Bool) -> Void
    private(set) var lastWrite: Task<Void, Never>?
    private var refresh: Task<Void, Never>?
    private var controlChanged = false
    var foreground = true {
        didSet { if !foreground, refresh != nil { flush() } }
    }

    init(preferences: CameraPreferences, store: CameraWidgetStore, reload: @escaping @MainActor (Bool) -> Void) {
        self.preferences = preferences
        self.store = store
        self.reload = reload
    }

    func publish(position: RollPosition) {
        let snapshot = CameraWidgetSnapshot(stock: preferences.stock, position: position, updatedAt: .now,
                                            lutName: preferences.luts.selected?.name)
        // Capture the queue tail on the main actor so a slow disk can't reorder a stock switch
        // and a shutter commit. Neither disk I/O nor WidgetKit blocks the camera's reservation.
        lastWrite = Task.detached(priority: .utility) { [store, lastWrite, weak self] in
            await lastWrite?.value
            let previous = store.read()
            let changed = previous?.stock != snapshot.stock || previous?.lutName != snapshot.lutName
            guard changed || previous?.position != snapshot.position else { return }
            do {
                try store.write(snapshot)
                await self?.didWrite(stockChanged: changed)
            } catch {
                // The ledger remains authoritative. The next publish will compare against disk again.
                Logger(subsystem: "com.rasteaks.FFFilm", category: "CameraWidget")
                    .error("Could not publish the camera snapshot: \(error.localizedDescription)")
            }
        }
    }

    private func didWrite(stockChanged: Bool) {
        controlChanged = controlChanged || stockChanged
        // Flush the final change before suspension, including shots staged after leaving the app.
        guard foreground else { flush(); return }
        refresh?.cancel()
        refresh = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
            self?.flush()
        }
    }

    private func flush() {
        refresh?.cancel()
        refresh = nil
        reload(controlChanged)
        controlChanged = false
    }
}
#endif
