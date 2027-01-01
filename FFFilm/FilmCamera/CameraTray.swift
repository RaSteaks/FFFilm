#if os(iOS)
import SwiftUI

/// Everything the finder does not need at all times, folded behind one button:
/// a grid of settings, and one page for each that takes more than a tap. It
/// lies over the picture and never changes the finder's size.
struct CameraTray: View {
    enum Page { case menu, film, aspect, exposure, tint }

    let model: FilmCameraModel
    let page: Page
    let show: (Page?) -> Void
    let showDials: () -> Void
    let openCatalogue: () -> Void
    let openSettings: () -> Void
    @GestureState private var pull: CGFloat = 0
    @Environment(\.cameraTurn) private var turn
    /// The old page leaves before the new one shows, so they never read through each other.
    private static let turn = AnyTransition.asymmetric(
        insertion: .opacity.animation(.easeOut(duration: 0.14).delay(0.07)),
        removal: .opacity.animation(.easeOut(duration: 0.06)))
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // Only the menu blocks the finder. A containing accessibility group
        // around the glass reports a window-sized frame, obscuring the raised
        // shutter on the individual pages.
        if page == .menu {
            panel
                .accessibilityElement(children: .contain)
                .accessibilityAddTraits(.isModal)
                .accessibilityIdentifier("camera-tray")
        } else {
            panel
        }
    }

    private var panel: some View {
        VStack(spacing: 0) {
            Group {
                if page == .menu { grabber.transition(Self.turn) } else { titleBar.transition(Self.turn) }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 10, coordinateSpace: .global)
                .updating($pull) { drag, pull, _ in pull = max(0, drag.translation.height) }
                .onEnded { drag in
                    if max(drag.translation.height, drag.predictedEndTranslation.height) > 70 { show(nil) }
                })
            .overlay(alignment: .leading) {
                if page == .menu {
                    Button { show(.tint) } label: {
                        // On its side a word would stand across the bar.
                        Group {
                            if turn.sideways { Image(systemName: "slider.horizontal.3").cameraUpright() }
                            else { Label("camera.tint", systemImage: "slider.horizontal.3") }
                        }
                        .font(.subheadline.weight(.semibold))
                        .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(SpringPressStyle())
                    .accessibilityValue(Text(verbatim: tintValue))
                    .accessibilityIdentifier("camera-tint")
                    .padding(.leading, 18)
                }
            }
            .overlay(alignment: .trailing) {
                if page == .menu && model.preferences.framePreview {
                    GeometryReader { bounds in
                        // Reserve the middle 44 pt for dismissing the tray.
                        CameraEdgeSwitch(model: model)
                            .frame(width: max(44, bounds.size.width / 2 - 40), alignment: .trailing)
                            .padding(.trailing, 18)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                    .transition(.opacity)
                }
            }
            Group {
                switch page {
                case .menu: CameraTrayMenu(model: model, show: show, showDials: showDials, openSettings: openSettings)
                case .film: CameraFilmPage(model: model)
                case .aspect: aspects
                case .tint: tintControls.disabled(model.shooting)
                case .exposure:
                    if let setup = model.setup {
                        CameraExposurePanel(model: model, setup: setup)
                            .disabled(model.shooting || !model.live)
                    }
                }
            }
            .id(page)
            .transition(Self.turn)
            .padding(.horizontal, page == .film ? 0 : 20)
            .frame(maxWidth: .infinity, minHeight: 64)
        }
        .padding(.top, 6).padding(.bottom, 26)
        // Three tiles in one row. Larger labels would only be cut off.
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .background(.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 40))
        .clipShape(RoundedRectangle(cornerRadius: 40))
        .workbenchSurface(cornerRadius: 40)
        .frame(maxWidth: 460)
        .offset(y: pull)
        .animation(reduceMotion ? nil : .snappy(duration: 0.2), value: pull == 0)
    }

    private var grabber: some View {
        Button { show(nil) } label: {
            Capsule().fill(Palette.text.opacity(0.5)).frame(width: 36, height: 4)
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("camera.closeControls")
        .accessibilityIdentifier("camera-tray-close")
    }

    private var title: LocalizedStringKey {
        switch page {
        case .menu: "camera.controls"
        case .film: "camera.menu.film"
        case .aspect: "camera.menu.aspect"
        case .exposure: model.controls.manual == nil ? "camera.menu.exposure" : "camera.metering"
        case .tint: "camera.tint"
        }
    }

    private var titleBar: some View {
        HStack {
            round("chevron.backward", label: "camera.controls", id: "camera-tray-back") { show(.menu) }
            // The combined title would overlap the mode buttons when rotated.
            Group {
                if page == .exposure && turn.sideways {
                    Image(systemName: model.preferences.metering.symbol).accessibilityLabel(Text(title))
                } else {
                    Text(title).lineLimit(1).fixedSize()
                }
            }
            .font(.subheadline.weight(.semibold))
            .cameraUpright().frame(maxWidth: .infinity)
            .accessibilityAddTraits(.isHeader)
            if page == .film {
                round("square.grid.2x2", label: "camera.allFilms", id: "camera-catalogue", action: openCatalogue)
            } else { Color.clear.frame(width: 44, height: 44) }
        }
        .padding(.horizontal, 14)
    }

    private func round(_ symbol: String, label: LocalizedStringKey, id: String,
                       action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.footnote.bold())
                .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                .cameraUpright()
                .frame(width: 34, height: 34)
                .background(.black.opacity(0.4), in: Circle())
                .frame(width: 44, height: 44)
        }
        .buttonStyle(SpringPressStyle(scale: 0.88))
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
    }

    private var aspects: some View {
        TouchSegments(title: "camera.aspect", values: PhotoAspect.allCases,
                      selection: Binding(get: { model.preferences.aspect }, set: { model.selectAspect($0) }),
                      identifier: "camera-aspects", minHeight: 44, track: .black.opacity(0.4),
                      name: { $0.rawValue }, segmentIdentifier: { "camera-aspect-" + $0.rawValue }) { aspect in
            Text(verbatim: aspect.rawValue)
                .font(.subheadline.monospaced().weight(.semibold))
                .lineLimit(1).minimumScaleFactor(0.5)
                .cameraUpright()
        }
        .disabled(!model.live || model.shooting)
    }

    private var tintValue: String {
        let tint = model.preferences.tint
        guard tint != 0 else { return AppText.key("camera.tint.neutral") }
        return AppText.key(tint < 0 ? "camera.tint.green" : "camera.tint.magenta") + " " + abs(tint).formatted()
    }

    private var tintControls: some View {
        let settings = model.preferences
        let range = PhotoRecipe.tintRange
        return HStack(spacing: 12) {
            VStack(spacing: 0) {
                HStack {
                    Text("camera.tint.green").cameraUpright()
                    Spacer()
                    Text(verbatim: settings.tint.formatted(.number.sign(strategy: .always(includingZero: false))))
                        .fontWeight(.semibold).monospacedDigit().fixedSize().cameraUpright()
                    Spacer()
                    Text("camera.tint.magenta").cameraUpright()
                }
                .font(.caption).accessibilityHidden(true)
                Slider(value: Binding(get: { Double(settings.tint) }, set: { settings.tint = Int($0.rounded()) }),
                       in: Double(range.lowerBound)...Double(range.upperBound), step: 1) {
                    Text("camera.tint")
                }
                .accessibilityValue(Text(verbatim: tintValue))
                .accessibilityIdentifier("camera-slider-tint")
                .frame(minHeight: 44)
            }
            Button { settings.tint = 0 } label: {
                Label("camera.reset", systemImage: "arrow.counterclockwise")
                    .labelStyle(.iconOnly).cameraUpright().frame(width: 44, height: 44)
            }
            .disabled(settings.tint == 0)
            .accessibilityIdentifier("camera-reset-tint")
        }
    }
}

/// A tap pins the opposite of the *visible* orientation, even in Auto.
struct CameraEdgeSwitch: View {
    let model: FilmCameraModel
    /// Without its own capsule, inside a bar that already has one.
    var plain = false
    /// The turning symbol alone still tells the two positions apart.
    var showsName = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.cameraTurn) private var turn

    var body: some View {
        let sides = model.preferences.edgePosition.onSides(portrait: model.portrait)
        Button {
            model.preferences.edgePosition = sides ? .topBottom : .leftRight
        } label: {
            HStack(spacing: 6) {
                // The symbol turns with the rails, and with the phone on its side.
                Image(systemName: "film").rotationEffect(.degrees(sides ? 0 : 90))
                    .animation(reduceMotion ? nil : TouchMotion.select, value: sides)
                    .cameraUpright()
                // Upright, a name would stand across the bar.
                if showsName && !turn.sideways {
                    Text(sides ? "camera.edges.leftRight" : "camera.edges.topBottom")
                }
            }
            .font(.caption.weight(.semibold))
            .lineLimit(1).minimumScaleFactor(0.7)
            .padding(.horizontal, plain ? CameraFrameBar.padding : 12).frame(height: 34)
            .background { if !plain { Capsule().fill(Palette.surface.opacity(0.94)) } }
            .overlay { if !plain { Capsule().strokeBorder(Palette.line) } }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .buttonStyle(SpringPressStyle())
        .accessibilityLabel("camera.edges.switch")
        .accessibilityValue(Text(sides ? "camera.edges.leftRight" : "camera.edges.topBottom"))
        .accessibilityIdentifier("camera-edge-switch")
        .sensoryFeedback(.selection, trigger: model.preferences.edgePosition)
    }
}

private struct CameraTrayMenu: View {
    let model: FilmCameraModel
    let show: (CameraTray.Page?) -> Void
    let showDials: () -> Void
    let openSettings: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let manual = model.controls.manual != nil
        let locks = model.setup?.locks ?? []
        let held = model.lock.held
        let adjustable = model.live && !model.shooting
        Grid(horizontalSpacing: 8, verticalSpacing: 20) {
            GridRow {
                tile("camera.menu.film") { show(.film) } glyph: { Image(systemName: "film.stack") }
                    .accessibilityLabel(Text(verbatim: AppText.key("camera.chooseFilm") + ", " + model.preferences.look.name))
                    .accessibilityIdentifier("camera-film")
                tile("camera.menu.aspect") { show(.aspect) } glyph: {
                    Image(systemName: "viewfinder").font(.system(size: 38, weight: .light))
                        .overlay {
                            Text(verbatim: model.preferences.aspect.rawValue)
                                .font(.caption2.weight(.semibold)).minimumScaleFactor(0.6).padding(.horizontal, 4)
                        }
                }
                .disabled(!adjustable)
                .accessibilityLabel("camera.aspect")
                .accessibilityValue(model.preferences.aspect.rawValue)
                .accessibilityIdentifier("camera-aspect")
                tile(manual ? "camera.pro" : "camera.menu.exposure",
                     active: !manual && (model.controls.bias != 0 || model.preferences.metering != .smart)) {
                    // Exposure lives on the dials in Pro, which may be folded away.
                    if manual { showDials() } else { show(.exposure) }
                } glyph: {
                    if manual { Image(systemName: "slider.horizontal.3") }
                    else if model.controls.bias == 0 && model.preferences.metering != .smart {
                        Image(systemName: model.preferences.metering.symbol)
                    }
                    else if model.controls.bias == 0 { Image(systemName: "plusminus") }
                    else {
                        Text(verbatim: String(format: "%+.1f", model.controls.bias))
                            .font(.callout.monospaced().weight(.semibold))
                    }
                }
                .disabled(!adjustable)
                .accessibilityValue(Text(verbatim: manual ? "" : AppText.key(model.preferences.metering.nameKey)))
                .accessibilityIdentifier("camera-exposure")
            }
            GridRow {
                if manual {
                    // Pro has its own dials instead of the exposure page.
                    // Use the otherwise inactive AE/AF lock position.
                    tile("camera.metering", active: model.preferences.metering != .smart) { show(.exposure) } glyph: {
                        Image(systemName: model.preferences.metering.symbol)
                    }
                    .disabled(!adjustable)
                    .accessibilityValue(Text(verbatim: AppText.key(model.preferences.metering.nameKey)))
                    .accessibilityIdentifier("camera-metering")
                } else {
                    // Names what this lens can lock, then what it holds.
                    tile("camera.menu.lock", active: model.lock != .off) { model.toggleLock() } glyph: {
                        VStack(spacing: 2) {
                            Image(systemName: held.isEmpty ? "lock.open" : "lock.fill").font(.body.weight(.medium))
                            if !locks.isEmpty {
                                Text(verbatim: (held.isEmpty ? locks : held).symbol).font(.caption2.bold())
                            }
                        }
                    }
                    .disabled(!model.canLock)
                    .accessibilityLabel(LocalizedStringKey(model.lock != .off ? "camera.unlock"
                                                           : locks.isEmpty ? "camera.lock" : locks.actionKey))
                    .accessibilityValue(Text(verbatim: held.isEmpty ? "" : AppText.key(held.nameKey)))
                    .accessibilityIdentifier("camera-lock")
                }
                tile("camera.menu.edges", active: model.preferences.framePreview) {
                    model.preferences.framePreview.toggle()
                } glyph: {
                    Image(systemName: "film")
                        .rotationEffect(.degrees(model.preferences.edgePosition.onSides(portrait: model.portrait) ? 0 : 90))
                }
                .accessibilityLabel("camera.framed")
                .accessibilityAddTraits(model.preferences.framePreview ? .isSelected : [])
                .accessibilityIdentifier("camera-edges")
                tile("nav.settings", action: openSettings) { Image(systemName: "gearshape") }
                    .accessibilityIdentifier("camera-settings")
            }
        }
        .padding(.top, 8).padding(.bottom, 4)
        .buttonStyle(SpringPressStyle())
    }

    private func tile(_ title: LocalizedStringKey, active: Bool = false, action: @escaping () -> Void,
                      @ViewBuilder glyph: () -> some View) -> some View {
        Button(action: action) {
            VStack(spacing: 8) {
                glyph()
                    .font(.title2)
                    .lineLimit(1)
                    .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                    .frame(width: 64, height: 64)
                    .foregroundStyle(active ? Palette.background : Palette.text)
                    .background(active ? Palette.text : .black.opacity(0.4), in: Circle())
                    .animation(reduceMotion ? nil : TouchMotion.select, value: active)
                Text(title).font(.footnote).lineLimit(1).minimumScaleFactor(0.6)
            }
            .cameraUpright()
            .frame(maxWidth: .infinity)
        }
    }
}

/// The scene in every film, side by side. The frame in the middle is loaded.
private struct CameraFilmPage: View {
    let model: FilmCameraModel
    @State private var previews = StockPreviews()

    private static let side: CGFloat = 58

    var body: some View {
        let comparison = model.comparison
        CameraStockWheel(model: model, cellWidth: Self.side, spacing: 8) { look in
            RoundedRectangle(cornerRadius: 9).fill(.black)
                .overlay {
                    Group {
                        if let image = previews.images[look] {
                            Image(decorative: image, scale: 1).resizable().scaledToFill()
                        } else if previews.incomplete || model.error != nil {
                            Image(systemName: "film").foregroundStyle(Palette.muted)
                        } else { ProgressView().controlSize(.small) }
                    }
                    .cameraUpright()
                }
                .clipShape(RoundedRectangle(cornerRadius: 9))
                .overlay(alignment: .bottomTrailing) {
                    if case .lut = look {
                        Text(verbatim: "LUT").font(.system(size: 9, weight: .bold, design: .monospaced))
                            .padding(.horizontal, 4).padding(.vertical, 2)
                            .background(.black.opacity(0.74), in: RoundedRectangle(cornerRadius: 4))
                            .cameraUpright().padding(3)
                    }
                }
                .frame(width: Self.side, height: Self.side)
        }
        .frame(height: 68)
        .mask {
            LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.14),
                                   .init(color: .black, location: 0.86), .init(color: .clear, location: 1)],
                           startPoint: .leading, endPoint: .trailing)
        }
        .overlay {
            RoundedRectangle(cornerRadius: 13).stroke(Palette.text, lineWidth: 3)
                .frame(width: Self.side + 7, height: Self.side + 7)
                .allowsHitTesting(false)
        }
        .accessibilityIdentifier("camera-film-previews")
        .task(id: comparison) { await previews.render(comparison, of: model) }
    }
}
#endif
