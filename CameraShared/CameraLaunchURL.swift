#if os(iOS)
import Foundation

nonisolated enum CameraLaunchURL {
    // A timeline can lag behind the finder. Resolve the current film in the app at launch.
    static let camera = URL(string: "fffilm://camera")!
}
#endif
