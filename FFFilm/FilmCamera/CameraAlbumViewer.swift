#if os(iOS)
import SwiftUI

/// Full-size pages in the grid's order: newest on the left, older to the
/// right. Only the page in view and its two neighbours hold 2048 px images.
struct CameraAlbumViewer: View {
    let delivery: CameraDelivery
    let film: String?
    @State private var current: UUID?
    @State private var images: [UUID: CGImage] = [:]
    @State private var missing: Set<UUID> = []
    @State private var chrome = true
    @State private var zoomed = false
    @State private var zoomTarget = CameraAlbumZoomTarget()
    @State private var removing: CameraAlbumPhoto?
    @State private var removalFailed = false
    private let start: UUID
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    init(delivery: CameraDelivery, film: String?, start: UUID) {
        self.delivery = delivery
        self.film = film
        self.start = start
        _current = State(initialValue: start)
    }

    /// Live, so a save that finishes meanwhile joins the pages without moving the one in view.
    private var photos: [CameraAlbumPhoto] {
        guard let film else { return delivery.album }
        return delivery.album.filter { $0.look.id == film }
    }

    var body: some View {
        let photos = photos
        let index = current.flatMap { id in photos.firstIndex { $0.id == id } }
        ZStack {
            Color.black.ignoresSafeArea()
            if photos.isEmpty {
                ContentUnavailableView("camera.album.empty", systemImage: "photo.stack")
            } else {
                pager(photos, index: index)
            }
        }
        .overlay(alignment: .bottom) {
            if let index, photos.indices.contains(index) { details(photos, index: index) }
        }
        .navigationTitle(Text(verbatim: index.map { "\($0 + 1) / \(photos.count)" } ?? ""))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(chrome ? .visible : .hidden, for: .navigationBar)
        .toolbarBackground(.black.opacity(0.7), for: .navigationBar)
        .toolbar {
            if let index {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("camera.album.remove", systemImage: "trash") { removing = photos[index] }
                        .accessibilityIdentifier("camera-album-remove")
                }
            }
        }
        .alert("camera.album.removeTitle", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }
        ), presenting: removing) { photo in
            Button("camera.album.remove", role: .destructive) {
                Task {
                    do {
                        try await delivery.removeReview(photo)
                        CameraAlbumThumbnails.forget(photo)
                    } catch { removalFailed = true }
                }
            }
            .accessibilityIdentifier("camera-album-confirm-remove")
            Button("shutter.library.cancel", role: .cancel) {}
        } message: { _ in
            Text("camera.album.removeHint")
        }
        .alert("camera.album.removeFailed", isPresented: $removalFailed) {
            Button("negative.done", role: .cancel) {}
        }
        .task(id: current) { await load(around: current) }
        // The page in view can leave the project, for example after a switch in another window.
        .onChange(of: photos.map(\.id)) { previous, ids in
            if ids.isEmpty { dismiss() }
            else if let current, !ids.contains(current) {
                self.current = ids[min(previous.firstIndex(of: current) ?? 0, ids.count - 1)]
            }
        }
        .preferredColorScheme(.dark)
    }

    private func pager(_ photos: [CameraAlbumPhoto], index: Int?) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                LazyHStack(spacing: 0) {
                    ForEach(photos) { photo in
                        page(photo).containerRelativeFrame([.horizontal, .vertical])
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.paging)
            .scrollPosition(id: $current)
            .scrollIndicators(.hidden)
            .scrollDisabled(zoomed)
            .onChange(of: current) { zoomed = false }
            // The initial position is not always applied to a lazy stack on its first layout.
            .onAppear { proxy.scrollTo(current ?? start) }
            // One adjustable element: swipe up or down for the next or previous photo.
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: index.map { photos[$0].albumSpoken } ?? ""))
            .accessibilityValue(Text(verbatim: index.map {
                String(format: AppText.key("camera.album.index"), $0 + 1, photos.count)
            } ?? ""))
            .accessibilityAddTraits(.isImage)
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: step(1)
                case .decrement: step(-1)
                @unknown default: break
                }
            }
            .accessibilityActions {
                if let current, images[current] != nil {
                    Button("negative.zoomIn") { _ = zoomTarget.view?.zoomIn() }
                    if zoomed {
                        Button("negative.resetZoom") { _ = zoomTarget.view?.resetZoom() }
                    }
                }
            }
            .accessibilityIdentifier("camera-album-viewer")
        }
    }

    /// The thumbnail from the grid stands in while the full size renders.
    private func page(_ photo: CameraAlbumPhoto) -> some View {
        let full = images[photo.id]
        let image = full ?? CameraAlbumThumbnails.cached(photo)
        return ZStack {
            if current == photo.id, let image {
                // Only the selected page owns a viewport. Returning to a photo starts at fit.
                CameraAlbumImage(image: image, zoomed: $zoomed, target: zoomTarget, tapped: toggleChrome)
            } else if let image {
                Image(decorative: image, scale: 1).resizable().scaledToFit()
            } else {
                Color.clear.contentShape(Rectangle()).onTapGesture(perform: toggleChrome)
            }
            if full == nil {
                if missing.contains(photo.id) {
                    Label("camera.album.photoUnavailable", systemImage: "film")
                        .font(.footnote).foregroundStyle(Palette.muted)
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .background(.black.opacity(0.7), in: Capsule())
                        .allowsHitTesting(false)
                } else {
                    ProgressView().tint(.white).allowsHitTesting(false)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func toggleChrome() {
        // The details carry the only buttons VoiceOver could lose.
        guard !voiceOver else { return }
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { chrome.toggle() }
    }

    private func details(_ photos: [CameraAlbumPhoto], index: Int) -> some View {
        let photo = photos[index]
        return HStack(spacing: 8) {
            arrow("chevron.backward", label: "camera.album.previous", id: "camera-album-previous",
                  enabled: index > 0) { step(-1) }
                .keyboardShortcut(.leftArrow, modifiers: [])
            VStack(spacing: 2) {
                Text(verbatim: photo.albumTitle).font(.subheadline.monospaced().weight(.semibold))
                Text(verbatim: photo.albumTime).font(.caption.monospaced()).foregroundStyle(Palette.muted)
            }
            .lineLimit(1).minimumScaleFactor(0.7)
            .frame(maxWidth: .infinity)
            // The pager already reads the same details.
            .accessibilityHidden(true)
            .accessibilityIdentifier("camera-album-details")
            arrow("chevron.forward", label: "camera.album.next", id: "camera-album-next",
                  enabled: index < photos.count - 1) { step(1) }
                .keyboardShortcut(.rightArrow, modifiers: [])
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .padding(.horizontal, 8).padding(.vertical, 6)
        .background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .padding(.horizontal, 12).padding(.bottom, 8)
        .frame(maxWidth: 560)
        // Hidden rather than removed, so the arrow keys keep working.
        .opacity(chrome ? 1 : 0)
        .allowsHitTesting(chrome)
    }

    private func arrow(_ symbol: String, label: LocalizedStringKey, id: String, enabled: Bool,
                       action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.body.weight(.semibold))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(SpringPressStyle(scale: 0.88))
        .disabled(!enabled)
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
    }

    private func step(_ offset: Int) {
        let photos = photos
        guard let current, let index = photos.firstIndex(where: { $0.id == current }),
              photos.indices.contains(index + offset) else { return }
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.3)) { self.current = photos[index + offset].id }
    }

    private func load(around id: UUID?) async {
        let photos = photos
        guard let id, let index = photos.firstIndex(where: { $0.id == id }) else { return }
        let window = photos[max(0, index - 1)...min(photos.count - 1, index + 1)]
        let near = Set(window.map(\.id))
        images = images.filter { near.contains($0.key) }
        // The page in view first, so it never waits for a neighbour.
        for photo in [photos[index]] + window.filter({ $0.id != id }) {
            guard !Task.isCancelled else { return }
            guard images[photo.id] == nil, !missing.contains(photo.id) else { continue }
            let image = await delivery.albumImage(photo, longEdge: CameraAlbumPhoto.reviewSize)
            // A swipe may have moved on while this page rendered.
            guard !Task.isCancelled, current == id else { return }
            if let image { images[photo.id] = image } else { missing.insert(photo.id) }
        }
    }
}

/// The pager owns the VoiceOver actions. Forward them to the current page
/// without retaining the previous page's image or exposing its negative-preview label.
private final class CameraAlbumZoomTarget {
    weak var view: NegativeZoomView?
}

/// Use the same native inspection gestures and viewport restoration as the negative preview.
private struct CameraAlbumImage: UIViewRepresentable {
    let image: CGImage
    @Binding var zoomed: Bool
    let target: CameraAlbumZoomTarget
    let tapped: () -> Void

    func makeUIView(context: Context) -> NegativeZoomView {
        let view = NegativeZoomView()
        // The pager exposes the photo and its position as one adjustable element.
        view.isAccessibilityElement = false
        view.accessibilityElementsHidden = true
        view.accessibilityLabel = nil
        return view
    }

    func updateUIView(_ view: NegativeZoomView, context: Context) {
        target.view = view
        view.viewportTapped = tapped
        view.zoomChanged = { enlarged in
            if zoomed != enlarged { zoomed = enlarged }
        }
        // At fit, leave one-finger swipes to the pager while keeping pinch available.
        view.panGestureRecognizer.minimumNumberOfTouches = zoomed ? 1 : 2
        view.setImage(image, sourceURL: nil, sampling: false, point: .zero)
    }
}
#endif
