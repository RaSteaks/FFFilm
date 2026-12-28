#if os(iOS)
import AppIntents
import Combine
import SwiftUI
import UIKit

/// SwiftUI injects this delegate into its own window. Connection options are available before
/// the first active frame, while onOpenURL can arrive after the tools have already appeared.
@MainActor
final class CameraLaunchScene: NSObject, UIWindowSceneDelegate, ObservableObject {
    let router = CameraLaunchRouter(home: CameraPreferences.shared.home)

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        guard let url = options.urlContexts.first?.url else { return }
        // Preselect the root only. SwiftUI still owns file access, configuration and the launch action.
        router.show(CameraLaunchRouter.isCameraURL(url) ? .camera : .tools)
    }
}

/// One router per WindowGroup instance. Pending launches are transient and never change the home preference.
@MainActor @Observable
final class CameraLaunchRouter {
    struct Request: Identifiable {
        let id = UUID()
        let target: CameraLaunchTarget
    }

    private(set) var startPage: CameraHome?
    private(set) var awaitingLaunchURL = true
    var showsFilmCamera = false
    private(set) var request: Request?
    private var presentations: [UUID: Bool] = [:]

    init(home: CameraHome?) {
        startPage = home
    }

    var showingCamera: Bool { startPage == .camera || showsFilmCamera }
    var finderRequest: Request? { presentations.isEmpty ? request : nil }
    // A nested draft or recovery prompt also protects the sheet that contains it.
    var dismissRequest: Request? { presentations.values.contains(false) ? nil : request }

    func finishLaunch() {
        awaitingLaunchURL = false
    }

    func confirmCameraHome() -> Bool {
        guard startPage == .camera else { return false }
        finishLaunch()
        return true
    }

    func show(_ page: CameraHome) {
        finishLaunch()
        request = nil
        startPage = page
    }

    static func isCameraURL(_ url: URL) -> Bool {
        // Only the bare widget URL can open the finder. Only a typed intent may choose a film.
        url.absoluteString.caseInsensitiveCompare(CameraLaunchURL.camera.absoluteString) == .orderedSame
    }

    func handleCameraURL(_ url: URL) -> Bool {
        guard Self.isCameraURL(url) else { return false }
        open(.current)
        return true
    }

    func open(_ target: CameraLaunchTarget) {
        let cold = awaitingLaunchURL || startPage == nil
        finishLaunch()
        request = Request(target: target)
        if cold {
            startPage = .camera
        } else {
            presentOverToolsIfNeeded()
        }
    }

    func cancelRequest() {
        request = nil
    }

    func setPresentation(_ id: UUID, visible: Bool, canDismiss: Bool = false) {
        if visible {
            presentations[id] = canDismiss
        } else if presentations.removeValue(forKey: id) != nil {
            presentOverToolsIfNeeded()
        }
    }

    private func presentOverToolsIfNeeded() {
        guard finderRequest != nil, !showingCamera else { return }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { showsFilmCamera = true }
    }

    /// Repeated opens replace the requested film even while another window owns the shutter.
    func applyRequest(to model: FilmCameraModel) {
        guard let launch = finderRequest, !model.returning else { return }
        if let stock = launch.target.stock {
            guard !model.shooting, !model.delivery.reserving else { return }
            model.selectStock(stock)
        }
        request = nil
    }
}

/// iOS 18 has no scene-targeted intent callback. Retain at most one unclaimed action, and
/// prefer a visible finder to the most recently activated tools window. Never retain a scene.
@MainActor
final class CameraIntentHandoff {
    static let shared = CameraIntentHandoff()

    private struct Window {
        weak var router: CameraLaunchRouter?
    }

    private var active: [Window] = []
    private var pending: CameraLaunchTarget?

    func phaseChanged(_ phase: ScenePhase, in router: CameraLaunchRouter) {
        active.removeAll { $0.router == nil || $0.router === router }
        guard phase == .active else { return }
        active.append(Window(router: router))
        if let pending {
            self.pending = nil
            router.open(pending)
        }
    }

    func deliver(_ target: CameraLaunchTarget) {
        let windows = active.reversed().compactMap(\.router)
        if let router = windows.first(where: \.showingCamera) ?? windows.first {
            router.open(target)
        } else {
            pending = target
        }
    }

    func cancelPending() {
        pending = nil
    }
}

extension View {
    @ViewBuilder
    func cameraIntentReceiver(_ router: CameraLaunchRouter, phase: ScenePhase) -> some View {
        if #available(iOS 26, *) {
            onAppIntentExecution(OpenFilmCameraIntent.self) { intent in
                router.open(intent.target)
            }
        } else {
            onChange(of: phase, initial: true) { _, phase in
                CameraIntentHandoff.shared.phaseChanged(phase, in: router)
            }
        }
    }

    /// A tool editor or system picker must finish before its window can present another cover.
    func cameraLaunchBarrier(while visible: Bool, close: (() -> Void)? = nil) -> some View {
        modifier(CameraLaunchBarrier(visible: visible, close: close))
    }
}

private struct CameraLaunchBarrier: ViewModifier {
    @Environment(CameraLaunchRouter.self) private var router: CameraLaunchRouter?
    @State private var id = UUID()
    let visible: Bool
    let close: (() -> Void)?

    func body(content: Content) -> some View {
        content
            .onChange(of: visible, initial: true) { _, value in
                router?.setPresentation(id, visible: value, canDismiss: close != nil)
            }
            .onChange(of: router?.dismissRequest?.id) { _, request in
                guard request != nil, visible, let close else { return }
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction, close)
            }
            .onDisappear { router?.setPresentation(id, visible: false) }
    }
}
#endif
