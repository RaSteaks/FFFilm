#if os(iOS)
import Foundation

nonisolated struct CameraWidgetStore: Sendable {
    static let shared: CameraWidgetStore? = {
        #if FFFILM_CAMERA_APP_GROUP_YES
        let directory = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.com.rasteaks.FFFilm")
        return directory.map(CameraWidgetStore.init(directory:))
        #else
        return nil
        #endif
    }()

    private let file: URL

    init(directory: URL) {
        file = directory.appending(path: "camera-widget-v1.json")
    }

    /// Missing, unreadable or incompatible snapshots all leave the launcher usable without a counter.
    func read() -> CameraWidgetSnapshot? {
        guard let data = try? Data(contentsOf: file),
              let snapshot = try? JSONDecoder().decode(CameraWidgetSnapshot.self, from: data),
              snapshot.position.roll > 0, (1...RollPosition.length).contains(snapshot.position.frame) else { return nil }
        return snapshot
    }

    #if !FFFILM_WIDGET_EXTENSION
    func write(_ snapshot: CameraWidgetSnapshot) throws {
        // A locked widget may read the last complete snapshot after the first unlock.
        try JSONEncoder().encode(snapshot).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
    #endif
}
#endif
