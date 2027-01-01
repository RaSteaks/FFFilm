#if os(iOS)
import AVFoundation
import CoreImage
import MetalKit
import SwiftUI

/// The root can evaluate the camera branch several times during activation.
/// Only the mounted presentation should allocate a capture queue and start
/// lens discovery. Closing it still releases its own model and textures.
@MainActor private final class CameraWorkspace {
    lazy var model = FilmCameraModel(preferences: .shared, delivery: .shared)
}

struct FilmCameraView: View {
    // Camera home is the window's root. Only a camera opened over a tool
    // has a presentation to dismiss.
    var onReturn: (() -> Void)? = nil
    var confirmLaunch: (() -> Bool)?

    private enum Panel: String, Identifiable {
        case stocks, settings, album
        var id: String { rawValue }
    }

    @State private var workspace = CameraWorkspace()
    private var model: FilmCameraModel { workspace.model }
    @State private var panel: Panel?
    @State private var tray: CameraTray.Page?
    @State private var trayHeight: CGFloat = 0
    /// Folding the dials only hides them. Leaving Pro is a separate choice.
    @State private var dialsOpen = true
    @State private var dial: CameraParameterPanel.Dial? = .iso
    @State private var border: (style: FilmBorder.Preview, image: CGImage)?
    @State private var zoom = CameraZoomDrive()
    /// Each switch turns its symbol by another half.
    @State private var flips = 0
    @Environment(\.dismiss) private var dismiss
    @Environment(CameraLaunchRouter.self) private var launch
    @Environment(\.scenePhase) private var phase
    @Environment(\.openURL) private var openURL
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { bounds in
            // The picture gets every point the controls don't need: the full
            // width for a 3:2 frame on a phone, as in the system camera.
            if bounds.size.width > bounds.size.height * 1.18 {
                HStack(spacing: 0) {
                    viewport(shutterBelow: false)
                        .overlay { trayDismissal }
                        .overlay(alignment: .bottomTrailing) { trayPanel.padding(8) }
                    rail.frame(width: min(max(bounds.size.width * 0.235, textSize.isAccessibilitySize ? 240 : 196), 300))
                }
            } else {
                VStack(spacing: 0) {
                    header
                    viewport(shutterBelow: true)
                    deck(bottomInset: bounds.safeAreaInsets.bottom)
                }
                .accessibilityHidden(tray == .menu)
                .overlay { trayDismissal }
                .overlay(alignment: .bottom) {
                    // Reach past the safe area to 8 pt from the edge of the screen.
                    trayPanel.padding(.horizontal, 8).padding(.bottom, 8 - bounds.safeAreaInsets.bottom)
                }
            }
        }
        .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: tray)
        .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: dialsOpen)
        .environment(\.cameraTurn, turn)
        .onAppear { CameraOrientationLock.hold(true) }
        .onDisappear { CameraOrientationLock.hold(false) }
        .foregroundStyle(Palette.text)
        .background(Color.black.ignoresSafeArea())
        .statusBarHidden()
        .interactiveDismissDisabled()
        .accessibilityAction(.escape) {
            if tray != nil { tray = nil } else { returnToTool() }
        }
        .onChange(of: launch.finderRequest?.id, initial: true) { _, request in
            guard request != nil else { return }
            // Reuse this finder and its live camera. A second open only clears transient controls.
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                panel = nil
                tray = nil
                zoom.dismiss()
                launch.applyRequest(to: model)
            }
        }
        .onChange(of: model.shooting || model.delivery.reserving) { _, occupied in
            if !occupied { launch.applyRequest(to: model) }
        }
        .onChange(of: model.controls.manual?.program) { _, program in
            // Open the adjustable axis, never a ruler owned by the meter.
            if program == .aperture { dial = .aperture }
            if program == .shutter { dial = .shutter }
            if program == .manual, dial == .aperture { dial = .iso }
        }
        .onChange(of: phase, initial: true) { old, state in
            if state == .background { model.stop(); return }
            // Overlap an authorized start with foreground activation, but
            // never start on the way out or prompt while still inactive.
            if state == .active || (old != .active && model.authorized) {
                model.start(confirmLaunch: confirmLaunch)
            }
        }
        .onDisappear { model.stop() }
        .onChange(of: model.feed.presented || model.error != nil) { _, ready in
            if ready { _ = FFFilmShortcuts.launchRefresh }
        }
        .onChange(of: panel != nil) { _, covered in model.finderCovered = covered }
        .onChange(of: model.preferences.luts.selected?.id) { model.refreshLUT() }
        .sensoryFeedback(.impact(weight: .medium), trigger: model.shooting) { _, pressed in pressed }
        .sensoryFeedback(.success, trigger: model.lock) { _, lock in !lock.held.isEmpty }
        .sheet(item: $panel) { sheet in
            NavigationStack {
                Group {
                    switch sheet {
                    case .stocks:
                        CameraStockChooser(model: model) { panel = nil }
                    case .settings:
                        SettingsScroll { CameraSettings(model: model) }
                            .navigationTitle(AppText.key("camera.settings"))
                            .navigationBarTitleDisplayMode(.inline)
                    case .album:
                        // Reads stored photos only, so it opens while the camera is unavailable.
                        CameraAlbumView(delivery: model.delivery)
                    }
                }
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("negative.done") { panel = nil }
                            .accessibilityIdentifier("camera-sheet-done")
                    }
                }
            }
            .presentationDetents([.large])
        }
    }

    /// A phone keeps its portrait layout and turns its symbols instead.
    private var turn: CGFloat { CameraOrientationLock.portraitOnly ? model.turn : 0 }

    private func returnToTool() {
        if panel != nil { panel = nil; return }
        launch.cancelRequest()
        let dismiss = dismiss
        model.requestReturn(onReturn ?? { dismiss() })
    }

    private var header: some View {
        HStack(spacing: 8) {
            backButton.frame(maxWidth: .infinity, alignment: .leading)
            Group {
                if turn.sideways { turnedStatus } else { filmStatus }
            }
            .layoutPriority(1)
            frameControls.frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.horizontal, 12)
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .buttonStyle(SpringPressStyle())
    }

    private var backButton: some View {
        Button(action: returnToTool) {
            ViewThatFits(in: .horizontal) {
                // Turned upright, a word would stand across the header.
                if !textSize.isAccessibilitySize && !turn.sideways {
                    HStack(spacing: 5) {
                        Image(systemName: "chevron.backward")
                        Text("camera.tools")
                    }
                    .fixedSize()
                }
                Image(systemName: "chevron.backward").cameraUpright()
            }
            .font(.footnote.weight(.semibold))
            .frame(minWidth: 44, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("camera.tools")
        .disabled(model.returning)
        .accessibilityIdentifier("camera-back")
    }

    /// What is loaded and what has been changed, readable with the tray closed.
    private var filmStatus: some View {
        VStack(spacing: 2) {
            Text(verbatim: model.preferences.look.name)
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .lineLimit(1).minimumScaleFactor(0.65)
                .accessibilityLabel(Text(verbatim: model.preferences.look.spoken))
                .accessibilityIdentifier("camera-film-name")
            HStack(spacing: 5) {
                Text(verbatim: model.position.label)
                    .lineLimit(1).minimumScaleFactor(0.7).layoutPriority(1)
                    .accessibilityLabel(Text(verbatim: model.position.spoken))
                    .accessibilityIdentifier("camera-counter")
                if model.preferences.metering != .smart {
                    Image(systemName: model.preferences.metering.symbol)
                        .accessibilityLabel(Text(verbatim: AppText.key(model.preferences.metering.nameKey)))
                        .accessibilityIdentifier("camera-metering-mode")
                }
                if model.acceptsBias, model.controls.bias != 0 {
                    Text(verbatim: String(format: "%+.1f EV", model.controls.bias))
                        .lineLimit(1).foregroundStyle(Palette.text)
                        .accessibilityIdentifier("camera-bias")
                }
                if model.delivery.firstIssue == nil, !model.delivery.pending.isEmpty {
                    DeliveryProgress(count: model.delivery.pending.count, compact: true)
                }
                if let setup = model.setup, setup.signal.isRAW { formatMark(setup) }
            }
            .font(.caption.monospacedDigit())
            .lineLimit(1).minimumScaleFactor(0.7)
            .foregroundStyle(Palette.muted)
        }
        .frame(minHeight: 44)
        // Upside down the header reads the right way round as well.
        .cameraUpright()
    }

    /// The same readings for a phone held on its side: short lines that stand
    /// upright in the middle of the header, reaching into the black margin
    /// above it. The roll number waits for portrait.
    private var turnedStatus: some View {
        VStack(spacing: 1) {
            // A long name takes two lines rather than reaching the island.
            Text(verbatim: model.preferences.look.name)
                .font(.caption.weight(.semibold))
                .multilineTextAlignment(.center).lineLimit(2)
                .frame(maxWidth: 56)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel(Text(verbatim: model.preferences.look.spoken))
                .accessibilityIdentifier("camera-film-name")
            HStack(spacing: 4) {
                Text(verbatim: String(format: "%02d/%d", model.position.frame, RollPosition.length))
                    .accessibilityLabel(Text(verbatim: model.position.spoken))
                    .accessibilityIdentifier("camera-counter")
                if model.acceptsBias, model.controls.bias != 0 {
                    Text(verbatim: String(format: "%+.1f", model.controls.bias)).foregroundStyle(Palette.text)
                        .accessibilityIdentifier("camera-bias")
                }
                if model.delivery.firstIssue == nil, !model.delivery.pending.isEmpty {
                    DeliveryProgress(count: model.delivery.pending.count, compact: true)
                }
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(Palette.muted)
            if let setup = model.setup, setup.signal.isRAW { formatMark(setup) }
        }
        .fixedSize()
        .cameraUprightInHeader()
    }

    /// What the camera records now, which a lens without the preferred format
    /// can change. It is chosen in the camera settings. A processed photo has no mark.
    private func formatMark(_ setup: CameraSetup) -> some View {
        Text(verbatim: setup.signal.badge)
            .font(.caption2.weight(.bold))
            .foregroundStyle(Palette.text)
            .padding(.horizontal, 4).padding(.vertical, 1)
            .overlay { RoundedRectangle(cornerRadius: 3).strokeBorder(Palette.muted, lineWidth: 1) }
            .fixedSize()
            .accessibilityLabel(Text(verbatim: setup.formatDescription))
            .accessibilityIdentifier("camera-format")
    }

    /// Opposite the way back, so neither the aspect nor the edges cover the picture.
    @ViewBuilder private var frameControls: some View {
        // The open grid has its own edge switch. Both sides of the header keep
        // their width, so the film name stays where it is.
        if model.setup != nil, model.error == nil, tray != .menu {
            ViewThatFits(in: .horizontal) {
                if !turn.sideways { CameraFrameBar(model: model, chooseAspect: chooseAspect) }
                CameraFrameBar(model: model, edgeName: false, chooseAspect: chooseAspect)
            }
            // The last label lines up with the margin, its touch area reaches into it.
            .padding(.trailing, -CameraFrameBar.padding)
            .transition(.opacity)
        } else { Color.clear.frame(width: 44, height: 44).accessibilityHidden(true) }
    }

    private func chooseAspect() { tray = tray == .aspect ? nil : .aspect }

    /// Over the finder rather than above it, where each message would push the
    /// image down in the middle of a composition.
    private var messages: some View {
        VStack(spacing: 6) {
            DeliveryNotice(delivery: model.delivery, showsProgress: false)
                .clipShape(RoundedRectangle(cornerRadius: 12))
            if let notice = model.notice {
                Button { model.dismissNotice() } label: {
                    Text(verbatim: notice.text).font(.footnote).multilineTextAlignment(.center)
                        .padding(.horizontal, 14).padding(.vertical, 9)
                        .background(Palette.controlSurface, in: RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(.plain)
                .accessibilityHint("camera.dismissNotice")
                .accessibilityIdentifier("camera-notice")
            }
            CameraLockBadge(lock: model.lock)
        }
        .frame(maxWidth: 520)
        .padding(8)
    }

    @ViewBuilder private func finder(gate: CameraGate, edges: CGImage?) -> some View {
        if let error = model.error {
            ViewThatFits(in: .vertical) {
                failure(error)
                ScrollView { failure(error) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            CameraFinder(model: model, gate: gate, edges: edges)
        }
    }

    private func failure(_ error: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "camera.metering.unknown").font(.largeTitle).accessibilityHidden(true)
            Text(verbatim: AppText.key(error)).font(.headline).multilineTextAlignment(.center)
                .accessibilityIdentifier("camera-error")
            if error == "camera.denied" {
                Button {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                } label: { failureAction("negative.openSettings", prominent: true) }
                .accessibilityIdentifier("camera-open-settings")
            }
            Button { model.retry() } label: { failureAction("camera.retry", prominent: error != "camera.denied") }
                .accessibilityIdentifier("camera-retry")
        }
        .buttonStyle(.plain)
        .padding(22).frame(maxWidth: 360)
    }

    private func failureAction(_ title: LocalizedStringKey, prominent: Bool) -> some View {
        Text(title).font(.subheadline.weight(.semibold))
            .frame(maxWidth: .infinity, minHeight: 44)
            .foregroundStyle(prominent ? Palette.background : Palette.text)
            .background(prominent ? Palette.text : Palette.controlSurface, in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
    }

    /// The finder keeps its size and place whatever lies over it. As on the
    /// system camera, the lens stops and their dial lie at its lower edge.
    private func viewport(shutterBelow: Bool) -> some View {
        let preferences = model.preferences
        let aspect = model.finderAspect
        // A lens change stops the feed for a moment. Without its rails the picture
        // would grow and shrink again in that time.
        let style = preferences.framePreview && model.error == nil && (model.live || border != nil)
            ? FilmBorder.Preview(stock: preferences.stock, frame: model.position.frame, aspect: aspect,
                                 portrait: model.portrait, position: preferences.edgePosition,
                                 lut: FilmBorder.LUTMark(preferences.luts.selected, position: model.position)) : nil
        // Keep the previous rails during an edge switch. A new aspect or
        // orientation has a different opening and needs its own artwork.
        let sameCrop = border?.style.aspect == aspect && border?.style.portrait == model.portrait
        let position = sameCrop ? border?.style.position : (preferences.framePreview ? preferences.edgePosition : nil)
        return GeometryReader { space in
            // A rotation or a new crop needs new artwork, but the picture
            // shouldn't briefly expand to the unframed size while it renders.
            let reserve = CameraPlacement.controlsHeight(largeText: textSize > .large)
            // A phone on its side keeps this layout. The photo is fitted
            // upright in the turned room above the dials, then laid back into
            // the screen, where it covers the same area as a portrait frame.
            let turned = shutterBelow && turn != 0 && model.error == nil
            let across = turned && turn.sideways
            let room = across ? CGSize(width: max(0, space.size.height - reserve), height: space.size.width) : space.size
            let gate = CameraGate(in: room, aspect: aspect, portrait: model.portrait,
                                  edges: position, sharedAspect: model.sharedAspect,
                                  controlsHeight: shutterBelow && !across ? reserve : 0)
            let pictureHeight = across ? gate.outer.width : gate.outer.height
            let place = CameraPlacement(picture: model.error == nil ? pictureHeight : space.size.height,
                                        in: space.size.height, shutterBelow: shutterBelow, largeText: textSize > .large)
            let finderHeight = max(0, space.size.height - place.top - place.bottom)
            let upright = across ? CGSize(width: finderHeight, height: space.size.width)
                : CGSize(width: space.size.width, height: finderHeight)
            // A short finder needs vertical controls. A wider tablet can
            // also use them when the entire panel fits beside the picture.
            let free = max(0, (space.size.width - gate.outer.width) / 2)
            let leadingSpace = CameraHistogramPlacement.full.width + 8
            let fitsBeside = 2 * free >= CameraParameterPanel.sideAllowance + leadingSpace
            let sideDials = !shutterBelow && space.size.width >= 440
                && space.size.height >= 352 && (space.size.height < 520 || fitsBeside)
            // In a wide window, use empty space to the left of a narrow
            // frame for the picture before letting the controls cover it.
            // Keep the same position across dial changes and Auto/Pro.
            let shift = sideDials && model.error == nil
                ? min(max(0, free - leadingSpace), max(0, CameraParameterPanel.sideAllowance - free)) : 0
            let histogram = CameraHistogramPlacement(gate: gate, top: place.top, in: space.size,
                                                     shutterBelow: shutterBelow, dialsHeight: sideDials ? 0 : place.dialsHeight)
            let showsHistogram = preferences.showHistogram && model.live && model.error == nil
            ZStack(alignment: .bottom) {
                // The same view in both postures, so the Metal surface survives a turn.
                // The turn itself is instant: the picture on the screen stays put.
                ZStack(alignment: .top) {
                    finder(gate: gate, edges: sameCrop ? border?.image : nil)
                    if turned {
                        // These read the right way up, like the photo.
                        let local = CameraGate(in: upright, aspect: aspect, portrait: model.portrait, edges: position,
                                               sharedAspect: model.sharedAspect)
                        if showsHistogram {
                            CameraHistogramView(feed: model.feed, highlight: preferences.highlightEV,
                                                shadow: preferences.shadowEV,
                                                placement: across
                                                    ? CameraHistogramPlacement(sideways: local, outside: place.top, in: upright)
                                                    : CameraHistogramPlacement(gate: local, top: 0, in: upright,
                                                                               shutterBelow: false, dialsHeight: 0))
                        }
                        VStack(spacing: 6) {
                            if tray == .film { filmLabel }
                            messages
                        }
                    }
                }
                .frame(width: upright.width, height: upright.height)
                .rotationEffect(.degrees(turned ? turn : 0))
                .frame(width: space.size.width, height: finderHeight)
                .padding(.top, place.top).padding(.bottom, place.bottom)
                .offset(x: -shift)
                .overlay {
                    if showsHistogram && !turned {
                        CameraHistogramView(feed: model.feed, highlight: preferences.highlightEV,
                                            shadow: preferences.shadowEV, placement: histogram)
                    }
                }
                .overlay(alignment: .top) { if !turned { messages.padding(.top, place.top) } }
                // Preserve the gesture target until a zoom drag has settled.
                if let setup = model.setup, model.error == nil, tray == nil {
                    Group {
                        if let manual = model.controls.manual, dialsOpen {
                            CameraParameterPanel(model: model, setup: setup, manual: manual, zoom: zoom,
                                                 vertical: sideDials, selection: $dial, fold: { dialsOpen = false },
                                                 returnToAuto: returnToAuto)
                                .frame(maxWidth: .infinity, maxHeight: sideDials && fitsBeside ? .infinity : nil,
                                       alignment: sideDials ? .trailing : .center)
                                .padding(.leading, preferences.showHistogram ? histogram.dialsLeading : 8)
                                .padding(.trailing, 8).padding(.bottom, 8)
                        } else {
                            CameraLensPicker(model: model, setup: setup, drive: zoom, centered: true)
                                .padding(.bottom, place.stops)
                                .offset(x: -shift)
                        }
                    }
                    .disabled(!model.live || model.shooting)
                    .opacity(zoom.value == nil ? 1 : 0)
                    .transition(.opacity)
                }
                if let value = zoom.value, let setup = model.setup, tray == nil {
                    CameraZoomDial(value: value, setup: setup)
                        .onTapGesture { zoom.dismiss() }
                        .cameraZoom(zoom, model: model, setup: setup)
                        .padding(.bottom, place.bottom)
                        .transition(.opacity)
                }
            }
            .frame(width: space.size.width, height: space.size.height, alignment: .bottom)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: zoom.value == nil)
        }
        .task(id: style) {
            do {
                let next: (style: FilmBorder.Preview, image: CGImage)?
                if let style {
                    next = (style, try await style.render())
                } else {
                    next = nil
                }
                guard !Task.isCancelled else { return }
                let animate = !reduceMotion && (border?.style.position != next?.style.position
                                                || border?.style.aspect != next?.style.aspect)
                withAnimation(animate ? .easeInOut(duration: 0.28) : nil) { border = next }
            } catch {
                if !Task.isCancelled { model.previewFailed() }
            }
        }
    }

    @ViewBuilder private var trayPanel: some View {
        if let tray {
            CameraTray(model: model, page: tray) { self.tray = $0 } showDials: { unfoldDials() }
                openCatalogue: { panel = .stocks } openSettings: { panel = .settings }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { trayHeight = $0 }
                .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
        }
    }

    /// Touching the picture folds the grid away. Pages leave it usable.
    @ViewBuilder private var trayDismissal: some View {
        if tray == .menu {
            Color.clear.contentShape(Rectangle())
                .onTapGesture { tray = nil }
                .accessibilityHidden(true)
        }
    }

    /// One row for everything the thumb needs. A page covers it, and the whole
    /// row moves up onto the picture to stay within reach.
    private func deck(bottomInset: CGFloat) -> some View {
        // Phones with a home button have no safe area below.
        let edge = max(8, bottomInset)
        // The page starts 8 pt above the edge of the screen. Keep 8 pt between them.
        let lift = tray != nil && tray != .menu ? max(0, trayHeight + 16 - edge) : 0
        // Two equally sized controls on each side keep the shutter on the
        // optical axis, including when the lens has no macro capability.
        return HStack(spacing: 0) {
            albumButton
            Spacer(minLength: 0)
            modeButton
            Spacer(minLength: 0)
            shutterButton
            Spacer(minLength: 0)
            trayButton
            Spacer(minLength: 0)
            flipButton
        }
        .padding(.horizontal, 18)
        // Lifted over the picture, the bare symbols need their discs back.
        .environment(\.cameraControlsOverPicture, lift > 0)
        .overlay(alignment: .top) { fullNotice }
        .overlay(alignment: .top) {
            // A transparent label still occupies the accessibility hit
            // region over the Pro controls at larger text sizes.
            if tray == .film && turn == 0 {
                // The optional filter row lifts the whole deck. Move the
                // label by its measured height so it always clears the shutter.
                filmLabel.visualEffect { content, geometry in
                    content.offset(y: -geometry.size.height - 8)
                }
            }
        }
        .offset(y: -lift)
        .padding(.bottom, edge - bottomInset)
        .frame(maxWidth: 500)
    }

    private var filmLabel: some View {
        Text(verbatim: model.preferences.look.name)
            .font(.footnote.weight(.semibold))
            .lineLimit(1).truncationMode(.middle)
            .dynamicTypeSize(...DynamicTypeSize.xxLarge)
            .foregroundStyle(Palette.background)
            .padding(.horizontal, 9).padding(.vertical, 5)
            .background(Palette.text, in: RoundedRectangle(cornerRadius: 6))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    /// Beside a landscape picture everything shares one column, with the
    /// shutter halfway down under the right thumb. The frame selector moves
    /// up beside the way back, as in the portrait header, off the picture.
    private var rail: some View {
        VStack(spacing: 6) {
            HStack(spacing: 4) {
                backButton
                Spacer(minLength: 0)
                frameControls.layoutPriority(1)
            }
            filmStatus
            Spacer(minLength: 0)
            HStack(spacing: 0) {
                modeButton
                Spacer(minLength: 0)
                shutterButton
                Spacer(minLength: 0)
                trayButton
            }
            .overlay(alignment: .top) { fullNotice }
            Spacer(minLength: 0)
            HStack {
                albumButton
                Spacer(minLength: 0)
                flipButton
            }
        }
        .buttonStyle(SpringPressStyle())
        .padding(.leading, 10)
        .padding(.vertical, 2)
    }

    @ViewBuilder private var fullNotice: some View {
        if model.delivery.full {
            Text("camera.full").font(.caption).padding(4).background(Palette.controlSurface, in: Capsule())
        }
    }

    private func unfoldDials() {
        tray = nil
        dialsOpen = true
    }

    private func returnToAuto() {
        zoom.dismiss()
        tray = nil
        model.setManual(false)
        // The next visit to Pro starts with its dials in view.
        dialsOpen = true
    }

    /// Enters Pro, then folds and unfolds its dials. A second tap must not drop
    /// the manual exposure, so Auto has its own button beside the dials.
    private var modeButton: some View {
        let manual = model.controls.manual != nil
        let program = model.controls.manual?.program ?? .manual
        let mode = program == .manual ? AppText.key(manual ? "camera.pro" : "camera.auto") : program.rawValue
        // An open tray hides the dials, whether or not they are folded.
        let showing = dialsOpen && tray == nil
        return Button {
            zoom.dismiss()
            if manual && showing {
                dialsOpen = false
            } else {
                unfoldDials()
                if !manual { model.setManual(true) }
            }
        } label: {
            VStack(spacing: 3) {
                Text(verbatim: mode)
                    .font(.footnote.weight(.semibold))
                    .lineLimit(1).minimumScaleFactor(0.5)
                if manual {
                    Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold))
                        .rotationEffect(.degrees(showing ? 0 : 180))
                        .animation(reduceMotion ? nil : TouchMotion.select, value: showing)
                }
            }
            .padding(.horizontal, 5)
            .cameraUpright()
        }
        .buttonStyle(CameraDiscStyle(filled: manual))
        .disabled(!model.live || model.shooting)
        .accessibilityLabel(LocalizedStringKey(!manual ? "camera.enablePro" : showing ? "camera.hideDials" : "camera.showDials"))
        .accessibilityValue(Text(verbatim: mode))
        .accessibilityActions {
            if manual { Button("camera.enableAuto", action: returnToAuto) }
        }
        .accessibilityIdentifier("camera-mode")
    }

    private var shutterButton: some View {
        Button { model.takePhoto() } label: {
            if model.shooting { ProgressView().tint(.black) }
        }
        .buttonStyle(CameraShutterStyle(shooting: model.shooting))
        .disabled(!model.canShoot)
        .accessibilityLabel("camera.shoot")
        .accessibilityIdentifier("camera-shutter")
        #if DEBUG && targetEnvironment(simulator)
        .accessibilityValue(Text(verbatim: CameraFixtureLibrary.current?.marker ?? ""))
        #endif
    }

    private var trayButton: some View {
        Button { tray = tray == nil ? .menu : nil } label: {
            CameraTrayGlyph(open: tray != nil).cameraUpright()
        }
        .buttonStyle(CameraDiscStyle())
        .accessibilityLabel(tray == nil ? "camera.controls" : "camera.closeControls")
        .accessibilityIdentifier("camera-controls")
    }

    /// The newest saved photo of the current project. Stays enabled while the
    /// camera starts, fails or shoots, since the album reads stored copies only.
    private var albumButton: some View {
        Button { panel = .album } label: {
            CameraAlbumThumbnail(delivery: model.delivery, feed: model.feed, cameraUnavailable: model.error != nil)
                .cameraUpright()
        }
        .buttonStyle(SpringPressStyle(scale: 0.9))
        .accessibilityLabel("camera.album")
        .accessibilityValue(Text(verbatim: CameraAlbumText.summary(model.delivery)))
        .accessibilityIdentifier("camera-album")
    }

    private var flipButton: some View {
        Button {
            flips += 1
            model.switchSide()
        } label: {
            Image(systemName: "arrow.triangle.2.circlepath").font(.body.weight(.medium))
                .rotationEffect(.degrees(Double(flips) * 180))
                .animation(reduceMotion ? nil : .spring(duration: 0.5, bounce: 0.2), value: flips)
                .cameraUpright()
        }
        .buttonStyle(CameraDiscStyle())
        .disabled(!model.live || model.shooting || !canFlip)
        .accessibilityLabel("camera.flip")
        .accessibilityIdentifier("camera-flip")
    }

    private var canFlip: Bool {
        guard let setup = model.setup else { return false }
        return setup.lenses.contains { $0.front != setup.lens.front }
    }
}

/// The preview occupies a fitted rectangle. Only its inner gate maps to the
/// camera; the extra film at the ends and along the rails belongs to the strip artwork.
struct CameraGate {
    let outer: CGRect
    let image: CGRect
    let surface: CGSize
    let scale: CGFloat

    init(in size: CGSize, aspect: PhotoAspect, portrait: Bool, edges: FilmEdgePosition?,
         sharedAspect: CGFloat? = nil, controlsHeight: CGFloat = 0) {
        guard size.width > 0, size.height > 0 else {
            outer = .zero
            image = .zero
            surface = .zero
            scale = 1
            return
        }
        let aperture = aspect.aperture(portrait: portrait)
        let onSides = edges?.onSides(portrait: portrait) == true
        let end = edges == nil ? 0 : FilmEdgeWidth.slim.end
        let rail = edges == nil ? 0 : FilmEdgeWidth.slim.rail
        let dx = onSides ? rail : end
        let dy = onSides ? end : rail
        let strip = CGSize(width: aperture.width + 2 * dx, height: aperture.height + 2 * dy)
        let natural = AVMakeRect(aspectRatio: strip, insideRect: CGRect(origin: .zero, size: size))
        // First fit the entire strip. On shorter phones let the ruler cover
        // the lower rail before it covers the photograph. Limit shrinkage to
        // the height of both rails so very tall formats still fill the finder.
        // Auto and Pro always use this same fit.
        let available = max(0, size.height - controlsHeight)
        let railFraction = onSides ? 0 : rail / strip.height
        let margin = natural.height * railFraction
        let missing = max(0, natural.height - available)
        let cover = max(0, natural.height - available / (1 - railFraction))
        let inset = min(missing, max(margin, min(2 * margin, cover)))
        outer = inset == 0 ? natural : AVMakeRect(aspectRatio: strip, insideRect: natural.insetBy(dx: 0, dy: inset / 2))
        image = outer.insetBy(dx: outer.width * dx / strip.width, dy: outer.height * dy / strip.height)

        // The common field is the reference for interpolating the image scale
        // independently of the two sides of the aperture.
        let field = sharedAspect ?? aspect.ratio
        let ratio = portrait ? 1 / field : field
        let width = max(size.width, size.height * ratio)
        surface = CGSize(width: width, height: width / ratio)
        scale = max(image.width / surface.width, image.height / surface.height)
    }
}

/// Project the shared sensor field at a uniform scale. Changing the aperture
/// only moves its clip and scale, never the Metal layer's aspect ratio.
private struct FinderProjection: ViewModifier {
    let gate: CameraGate
    let rotation: CGFloat

    func body(content: Content) -> some View {
        let size = gate.surface
        let swap = abs(rotation) == 90 || abs(rotation) == 270
        content
            .frame(width: swap ? size.height : size.width, height: swap ? size.width : size.height)
            .rotationEffect(.degrees(rotation))
            .animation(nil, value: rotation)
            .scaleEffect(gate.scale)
            .frame(width: gate.image.width, height: gate.image.height)
            .clipped()
    }
}

private struct CameraFinder: View {
    let model: FilmCameraModel
    let gate: CameraGate
    let edges: CGImage?
    @State private var initialZoom: CGFloat?
    @State private var initialEV: Float?

    var body: some View {
        let target = CGRect(origin: .zero, size: gate.image.size)
        ZStack {
            ZStack {
                if let display = model.feed.display {
                    CameraSurface(feed: model.feed, renderer: display, fail: model.previewFailed)
                        .modifier(FinderProjection(gate: gate, rotation: model.finderRotation))
                        // Clipping alone leaves the offscreen pixels in the
                        // accessibility frame. The aperture owns all interaction.
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                } else {
                    Color.clear.task { await model.prepareDisplay() }
                }
                if !model.feed.presented || model.returning {
                    ProgressView().tint(.white)
                }
                if model.live && !model.shooting && !target.isEmpty {
                    interaction(in: target)
                }
                indicators(in: target)
            }
            .frame(width: target.width, height: target.height)
            if let edges {
                Image(decorative: edges, scale: 1)
                    .resizable()
                    .frame(width: gate.outer.width, height: gate.outer.height)
                    .allowsHitTesting(false)
                    .id(ObjectIdentifier(edges))
                    // New rails already have their final size. They wait until the
                    // picture is about to reach it, or two frames show at once.
                    .transition(.asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.14).delay(0.2)),
                                            removal: .opacity.animation(.easeOut(duration: 0.12))))
            }
        }
        .contentShape(.accessibility, Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("camera.finder")
        .accessibilityValue(Text(verbatim: status))
        .accessibilityIdentifier("camera-viewfinder")
        .accessibilityActions {
            // Offer only what this lens and mode can do at the moment.
            if model.live && !model.shooting {
                if model.controls.manual?.focus == nil && model.setup?.focusPoint == true {
                    Button("camera.centerFocus") { model.focus(CGPoint(x: 0.5, y: 0.5), lock: false) }
                } else if model.canAimMeter {
                    Button("camera.metering.center") { model.focus(CameraMeteringTarget.center, lock: false) }
                }
                if model.canLock {
                    Button(LocalizedStringKey(model.lock == .off ? model.setup?.locks.actionKey ?? "camera.lock" : "camera.unlock")) {
                        model.toggleLock()
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
    }

    private var status: String {
        var parts = [model.preferences.look.name, model.position.spoken, model.finderAspect.rawValue]
        if let program = model.controls.manual?.program { parts.append(AppText.key("camera.program." + program.rawValue)) }
        parts.append(AppText.key(model.preferences.metering.nameKey))
        switch model.lock {
        case .off: break
        case .settling: parts.append(AppText.key("camera.locking"))
        case .held(let held): parts.append(AppText.key(held.nameKey))
        }
        return parts.joined(separator: ", ")
    }

    private func interaction(in target: CGRect) -> some View {
        func normalized(_ location: CGPoint) -> CGPoint {
            CGPoint(x: location.x / target.width, y: location.y / target.height)
        }
        return Color.clear.contentShape(Rectangle())
            .frame(width: target.width, height: target.height)
            .onTapGesture(coordinateSpace: .local) { location in
                model.focus(normalized(location), lock: false)
            }
            .gesture(HoldGesture { location in model.focus(normalized(location), lock: true) })
            .simultaneousGesture(DragGesture(minimumDistance: 12).onChanged { drag in
                guard model.acceptsBias, initialZoom == nil else { return }
                let initial = initialEV ?? model.controls.bias
                initialEV = initial
                model.setBias(initial - 4 * Float(drag.translation.height / target.height))
            }.onEnded { _ in initialEV = nil })
            .simultaneousGesture(MagnifyGesture().onChanged { value in
                let initial = initialZoom ?? model.controls.zoom
                initialZoom = initial
                model.setZoom(initial * value.magnification)
            }.onEnded { _ in initialZoom = nil })
            .onDisappear { initialEV = nil; initialZoom = nil }
            .position(x: target.midX, y: target.midY)
    }

    @ViewBuilder private func indicators(in target: CGRect) -> some View {
        if let guide = model.meteringGuide {
            Rectangle().strokeBorder(.white.opacity(0.85), lineWidth: 1)
                .frame(width: guide.width * target.width, height: guide.height * target.height)
                .shadow(color: .black.opacity(0.8), radius: 1)
                .position(x: target.minX + guide.midX * target.width, y: target.minY + guide.midY * target.height)
                .allowsHitTesting(false)
        }
        if let point = model.focusPoint {
            FocusMark(lock: model.lock)
                .position(x: target.minX + point.x * target.width, y: target.minY + point.y * target.height)
                .allowsHitTesting(false)
        }
    }
}

/// SwiftUI's long press has no location. The lock must land under the finger.
private struct HoldGesture: UIGestureRecognizerRepresentable {
    let perform: (CGPoint) -> Void

    func makeUIGestureRecognizer(context: Context) -> UILongPressGestureRecognizer {
        let hold = UILongPressGestureRecognizer()
        hold.minimumPressDuration = 0.45
        return hold
    }

    func handleUIGestureRecognizerAction(_ recognizer: UILongPressGestureRecognizer, context: Context) {
        if recognizer.state == .began { perform(context.converter.localLocation) }
    }
}

/// A square focuses, a circle meters. An exposure-only lock never draws the square.
private struct FocusMark: View {
    let lock: CameraLockState

    var body: some View {
        let held = lock.held
        ZStack {
            if held.isEmpty || held.contains(.focus) {
                RoundedRectangle(cornerRadius: 3).stroke(.white, style: stroke).frame(width: 54, height: 54)
            }
            if held.contains(.exposure) {
                Circle().stroke(.white, lineWidth: 1.5).frame(width: 34, height: 34)
            }
            if !held.isEmpty {
                Image(systemName: "lock.fill").font(.system(size: 11, weight: .bold)).foregroundStyle(.white)
            }
        }
        .shadow(color: .black.opacity(0.7), radius: 1.5)
    }

    private var stroke: StrokeStyle {
        StrokeStyle(lineWidth: 1.5, dash: lock == .settling ? [6, 4] : [])
    }
}

private struct CameraLockBadge: View {
    let lock: CameraLockState

    var body: some View {
        HStack(spacing: 6) {
            switch lock {
            case .off: EmptyView()
            case .settling:
                ProgressView().controlSize(.mini).tint(.white)
                Text("camera.locking")
            case .held(let held):
                Image(systemName: "lock.fill")
                Text(verbatim: held.symbol).monospaced()
                Text(LocalizedStringKey(held.nameKey))
            }
        }
        .font(.caption.bold())
        .padding(.horizontal, lock == .off ? 0 : 11).padding(.vertical, lock == .off ? 0 : 7)
        .background(.black.opacity(0.8), in: Capsule())
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("camera-lock-state")
        .accessibilityHidden(lock == .off)
    }
}

private struct CameraSurface: UIViewRepresentable {
    let feed: CameraFeed
    let renderer: NegativeMetalRenderer
    let fail: () -> Void
    @Environment(\.displayScale) private var scale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeUIView(context: Context) -> NegativeMetalView {
        let view = NegativeMetalView(worker: renderer)
        view.failed = fail
        view.frameCompleted = { [weak feed] duration in feed?.rendered(in: duration) }
        // Only creation transfers the feed. During rotation SwiftUI can
        // update the outgoing portrait view after mounting its replacement.
        feed.present = { [weak feed, weak view] frame, session in
            guard let view else { return }
            guard let frame else {
                view.clear()
                view.isHidden = true
                return
            }
            view.isHidden = false
            view.firstPresentation = feed?.presentation(for: session)
            view.histogramUpdated = { [weak feed] histogram in
                guard let feed, feed.sessionID == session, feed.histogram != histogram else { return }
                feed.histogram = histogram
            }
            view.show(.finder(frame.displayImage, sessionID: session, transition: frame.transition), base: nil, look: .neutral,
                      histogram: frame.histogram, finderScale: view.traitCollection.displayScale)
        }
        return view
    }

    func updateUIView(_ view: NegativeMetalView, context: Context) {
        view.fieldPresented = { [weak feed, reduceMotion] id in
            feed?.fieldPresented(id, reduceMotion: reduceMotion)
        }
        view.updateResolution(zoom: 1, displayScale: scale)
    }

    static func dismantleUIView(_ view: NegativeMetalView, coordinator: ()) {
        view.clear()
    }
}
#endif
