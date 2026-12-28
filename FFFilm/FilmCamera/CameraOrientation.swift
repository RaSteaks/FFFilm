#if os(iOS)
import SwiftUI
import UIKit

/// On a phone the camera behaves like the system camera: the layout stays in
/// portrait and nothing moves when the phone turns. Only symbols and short
/// labels turn in place, and the picture follows the photo's orientation.
/// A tablet keeps rotating its whole interface.
@MainActor enum CameraOrientationLock {
    static var portraitOnly: Bool { UIDevice.current.userInterfaceIdiom == .phone }
    fileprivate(set) static var mask: UIInterfaceOrientationMask = .all

    /// The camera holds the lock while it is on screen, including when it is
    /// the window's root, and releases it for the tools behind it.
    static func hold(_ held: Bool) {
        guard portraitOnly else { return }
        let next: UIInterfaceOrientationMask = held ? .portrait : .all
        guard next != mask else { return }
        mask = next
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            for window in scene.windows {
                var controller = window.rootViewController
                while let current = controller {
                    current.setNeedsUpdateOfSupportedInterfaceOrientations()
                    controller = current.presentedViewController
                }
            }
            if held { scene.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait)) }
        }
    }
}

final class CameraOrientationDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: nil, sessionRole: session.role)
        if session.role == .windowApplication { configuration.delegateClass = CameraLaunchScene.self }
        return configuration
    }

    func application(_ application: UIApplication,
                     supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        MainActor.assumeIsolated { CameraOrientationLock.mask }
    }
}

extension EnvironmentValues {
    /// How far a control turns to stay upright: +90 with the top of the phone
    /// to the left, −90 to the right, 180 upside down. Always 0 on a tablet.
    @Entry var cameraTurn: CGFloat = 0
}

/// Turns a control in place, as the system camera turns its symbols.
private struct CameraUpright: ViewModifier {
    @Environment(\.cameraTurn) private var turn
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .rotationEffect(.degrees(turn))
            .animation(reduceMotion ? nil : TouchMotion.turn, value: turn)
    }
}

extension View {
    func cameraUpright() -> some View { modifier(CameraUpright()) }

    /// For a control that is longer than the header is high: on its side it
    /// keeps the header's height and reaches up into the black margin, never
    /// down over the picture. Anything shorter stays centred.
    func cameraUprightInHeader(height: CGFloat = 44) -> some View {
        modifier(CameraTurnedRoom(height: height))
    }

    /// Turns a block of text upright and gives it the room it takes once turned.
    func cameraUprightTaking() -> some View { modifier(CameraTurnedRoom(height: nil)) }
}

private struct CameraTurnedRoom: ViewModifier {
    let height: CGFloat?
    @Environment(\.cameraTurn) private var turn

    func body(content: Content) -> some View {
        CameraTurnedLayout(sideways: turn.sideways, height: height) { content.cameraUpright() }
    }
}

/// Measures one view at the size it has once turned. With a fixed height,
/// a taller view keeps its foot on the bottom edge and rises above it.
private struct CameraTurnedLayout: SwiftUI.Layout {
    let sideways: Bool
    let height: CGFloat?

    private func turned(_ view: LayoutSubview) -> CGSize {
        let size = view.sizeThatFits(.unspecified)
        return sideways ? CGSize(width: size.height, height: size.width) : size
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let view = subviews.first else { return .zero }
        let size = turned(view)
        return CGSize(width: size.width, height: height ?? size.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let view = subviews.first else { return }
        let size = turned(view)
        let y = size.height > bounds.height ? bounds.maxY - size.height / 2 : bounds.midY
        view.place(at: CGPoint(x: bounds.midX, y: y), anchor: .center,
                   proposal: ProposedViewSize(view.sizeThatFits(.unspecified)))
    }
}

extension CGFloat {
    /// A quarter turn to the side, which swaps the two axes of the picture.
    var sideways: Bool { abs(self) == 90 }
}
#endif
