#if os(iOS)
import SwiftUI
import CoreImage

@MainActor extension FilmStock {
    func specification(stacked: Bool = false) -> String {
        // Keep the light source and its temperature together in a narrow side panel.
        let iso = AppText.key("camera.stock.speed") + " \(boxSpeed)" + (stacked ? "\n" : " · ")
        guard let balanceKelvin else { return iso + AppText.key("camera.stock.mono") }
        let lighting = AppText.key(self == .cine800t ? "camera.stock.tungsten" : "camera.stock.daylight")
        return iso + lighting + " \(balanceKelvin) K"
    }
}

@MainActor private extension FilmND {
    var title: String { self == .clear ? AppText.key("camera.filter.clear") : "ND\(1 << rawValue)" }

    var detail: String {
        let loss = self == .clear ? "0" : "−\(rawValue)"
        return AppText.key("camera.nd.simulated") + " · \(loss) EV"
    }
}

@MainActor private extension FilmFilter {
    var title: String { self == .clear ? AppText.key("camera.filter.clear") : rawValue }

    var detail: String {
        guard let conversion else { return AppText.key("camera.filter.bare") }
        let colour = AppText.key(self == .blue80A ? "camera.filter.blue" : "camera.filter.amber")
        let loss = self == .blue80A ? "2" : "⅔"
        return "\(colour) · \(conversion.from) → \(conversion.to) K · −\(loss) EV"
    }
}

extension CameraMeteringMode {
    var symbol: String {
        switch self {
        case .spot: "camera.metering.spot"
        case .wide: "camera.metering.matrix"
        case .partial: "camera.metering.partial"
        case .average: "square.grid.3x3"
        case .smart: "sparkles"
        }
    }
}

/// Auto and both priority programs meter continuously. M only reads the scene.
struct CameraExposurePanel: View {
    let model: FilmCameraModel
    let setup: CameraSetup
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.cameraTurn) private var turn
    @State private var reading: Float?

    private func hint(_ mode: CameraMeteringMode) -> String {
        if let manual = model.controls.manual {
            if manual.program != .manual {
                return AppText.key("camera.program." + manual.program.rawValue + ".hint")
            }
            return AppText.key(mode.hasMovableRegion ? "camera.metering.proArea" : "camera.metering.pro")
        }
        return AppText.key(model.lock == .off ? mode.nameKey + ".hint" : "camera.metering.locked")
    }

    var body: some View {
        VStack(spacing: 8) {
            let current = model.preferences.metering
            if let manual = model.controls.manual, setup.iso != nil, setup.seconds != nil {
                TouchSegments(title: "camera.program", values: CameraManual.Program.allCases,
                              selection: Binding(get: { manual.program }, set: { program in
                                  model.setMeter { $0.program = program }
                              }), identifier: "camera-program", minHeight: 44,
                              name: { AppText.key("camera.program." + $0.rawValue) },
                              segmentIdentifier: { "camera-program-" + $0.rawValue }) { program in
                    Text(verbatim: program.rawValue).font(.subheadline.bold()).cameraUpright()
                }
            }
            HStack(spacing: 4) {
                ForEach(CameraMeteringMode.allCases, id: \.self) { mode in
                    let selected = current == mode
                    Button { model.selectMetering(mode) } label: {
                        VStack(spacing: 4) {
                            Image(systemName: mode.symbol).font(.body).frame(height: 22)
                            Text(verbatim: AppText.key(mode.nameKey))
                                .font(.caption.weight(.medium))
                                .lineLimit(1).minimumScaleFactor(0.65)
                        }
                        .cameraUpright()
                        .padding(.vertical, 7).padding(.horizontal, 2)
                        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 44)
                        .foregroundStyle(selected ? Palette.background : Palette.text)
                        .background(selected ? Palette.text : Palette.controlSurface, in: RoundedRectangle(cornerRadius: 10))
                    }
                    .accessibilityLabel(Text(verbatim: AppText.key(mode.nameKey)))
                    .accessibilityHint(Text(verbatim: hint(mode)))
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("camera-metering-" + mode.rawValue)
                }
            }
            .buttonStyle(SpringPressStyle())
            .animation(reduceMotion ? nil : TouchMotion.select, value: current)
            .disabled(model.lock != .off)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("camera.metering")
            .sensoryFeedback(.selection, trigger: current)
            // Sentences would stand across the page on a phone held sideways.
            // The choice itself still shows on the selected button.
            if !turn.sideways {
                Text(verbatim: hint(current))
                    .font(.caption).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !model.acceptsBias {
                let value = reading.map { CameraHistogramStyle.filmOffset($0) } ?? "—"
                let key = current == .smart ? "camera.metering.systemOffset" : "camera.metering.grayOffset"
                Text(verbatim: turn.sideways ? value : String(format: AppText.key(key), value))
                    .font(.subheadline.monospacedDigit().weight(.semibold))
                    .cameraUprightTaking()
                    .accessibilityIdentifier("camera-manual-meter")
                    .task(id: current) {
                        // Only sample while this page is visible. A new selection
                        // cancels the previous reading, including an in-flight render.
                        reading = nil
                        while !Task.isCancelled {
                            do {
                                let offset = try await model.manualMeterReading()
                                guard !Task.isCancelled else { return }
                                reading = offset
                            } catch {
                                // A missing grey reference should not stop the finder.
                                if !Task.isCancelled { reading = nil }
                            }
                            try? await Task.sleep(for: .milliseconds(250))
                        }
                    }
            } else {
                if let manual = model.controls.manual {
                    HStack {
                        if let meter = model.applied {
                            Text(verbatim: CameraReadout.aperture(manual.aperture) + "   ISO " + CameraReadout.iso(meter.iso)
                                 + "   " + CameraReadout.shutter(manual.seconds))
                        }
                        if let limit = model.exposureLimit {
                            Label(CameraHistogramStyle.filmOffset(limit), systemImage: "exclamationmark.triangle")
                                .accessibilityIdentifier("camera-exposure-limit")
                        }
                    }
                    .font(.caption.monospacedDigit())
                    .lineLimit(1).minimumScaleFactor(0.65)
                    .cameraUprightTaking()
                } else if !turn.sideways, !model.lock.held.contains(.exposure), let offset = model.feed.filmOffset {
                    Text(verbatim: String(format: AppText.key("camera.metering.film"), CameraHistogramStyle.filmOffset(offset)))
                        .font(.caption.monospacedDigit()).foregroundStyle(Palette.muted)
                        .accessibilityIdentifier("camera-film-meter")
                }
                compensation
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
    }

    @ViewBuilder private var compensation: some View {
        if setup.bias.upperBound > setup.bias.lowerBound {
            HStack(spacing: 10) {
                let value = String(format: "%+.1f", model.controls.bias)
                Text(verbatim: value).font(.callout.monospaced().weight(.semibold))
                    .fixedSize().cameraUpright()
                    .accessibilityHidden(true)
                Slider(value: Binding(get: { model.controls.bias }, set: { model.setBias($0) }), in: setup.bias) {
                    Text("camera.dial.bias")
                }
                .accessibilityValue(value)
                .accessibilityIdentifier("camera-slider-bias")
                .frame(minHeight: 44)
                Button { model.setBias(0) } label: {
                    Label("camera.reset", systemImage: "arrow.counterclockwise")
                        .labelStyle(.iconOnly).cameraUpright().frame(width: 44, height: 44)
                }
            }
        }
    }
}

/// The readings stay in place while a single ruler opens beside them.
/// In a short, wide finder they run down the shutter side of the picture.
struct CameraParameterPanel: View {
    enum Dial: String, CaseIterable, Identifiable {
        case lens, iso, aperture, shutter, focus, filter, nd
        var id: Self { self }
        var name: String { AppText.key("camera.dial." + rawValue) }
        var caption: String {
            switch self {
            case .iso, .filter: AppText.key("camera.dial." + rawValue + ".short")
            default: name
            }
        }
    }

    static let maxWidth: CGFloat = 490
    private static let sideRuler: CGFloat = 104
    private static let sideReadings: CGFloat = 68
    // The two horizontal insets, the gap and the trailing viewport margin.
    static let sideAllowance = sideRuler + sideReadings + 8 + 6 + 8

    let model: FilmCameraModel
    let setup: CameraSetup
    let manual: CameraManual
    let zoom: CameraZoomDrive
    let vertical: Bool
    /// Owned by the camera, so folding the panel keeps the chosen dial.
    @Binding var selection: Dial?
    let fold: () -> Void
    let returnToAuto: () -> Void
    @State private var settled = false
    @Environment(\.cameraTurn) private var turn
    @ScaledMetric(relativeTo: .caption) private var readingWidth: CGFloat = 45
    private var dials: [Dial] {
        manual.program == .manual ? [.lens, .iso, .shutter, .focus, .filter, .nd] : Dial.allCases
    }

    private func available(_ dial: Dial) -> Bool {
        switch dial {
        case .lens, .filter, .nd: true
        case .iso: setup.iso != nil
        case .aperture: manual.program == .aperture
        case .shutter: setup.seconds != nil && manual.program != .aperture
        case .focus: setup.manualFocus
        }
    }

    private func value(_ dial: Dial) -> String {
        switch dial {
        case .lens:
            if let focal = setup.lens.focalLength {
                return String(format: "%.0f mm", Double(focal) * model.controls.zoom)
            }
            return CameraZoomDial.title(setup.lens.factor * model.controls.zoom) + "×"
        case .iso: return setup.iso == nil ? "AE" : CameraReadout.iso(manual.iso)
        case .aperture:
            return (manual.program == .shutter ? "A" : "") + CameraReadout.aperture(manual.aperture)
        case .shutter:
            if manual.program == .aperture { return "A" + CameraReadout.shutter(manual.seconds) }
            return setup.seconds == nil ? "AE" : CameraReadout.shutter(manual.seconds)
        case .focus:
            guard setup.manualFocus else { return setup.locks.contains(.focus) ? "AF" : "—" }
            return manual.focus.map { "MF " + CameraReadout.focus($0) } ?? "AF"
        case .filter: return manual.filter.title
        case .nd: return manual.nd.title
        }
    }

    var body: some View {
        let active = selection.flatMap { available($0) ? $0 : nil }
        Group {
            if vertical {
                sideControls(active)
            } else {
                bottomControls(active)
            }
        }
        .buttonStyle(SpringPressStyle())
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .sensoryFeedback(.selection, trigger: selection)
        .task(id: manual) {
            settled = false
            try? await Task.sleep(for: .milliseconds(700))
            if !Task.isCancelled { settled = true }
        }
    }

    private func bottomControls(_ active: Dial?) -> some View {
        VStack(spacing: 3) {
            if let active {
                HStack(spacing: 6) {
                    foldButton
                    adjustment(active).id(active).frame(maxWidth: .infinity)
                    // On its side the line below would stand across the panel.
                    // Its readings stack beside the ruler instead.
                    if turn.sideways { status(active, stacked: true).fixedSize().cameraUprightTaking() }
                }
                if !turn.sideways { status(active, stacked: false) }
            }
            HStack(spacing: 6) {
                autoButton
                // Av/Tv add an aperture readout. Scroll rather than shrinking
                // the touch targets on narrow screens.
                let minimum = max(44, min(76, readingWidth))
                let count = CGFloat(dials.count)
                ScrollView(.horizontal) {
                    HStack(spacing: 2) {
                        ForEach(dials) { dial in
                            readout(dial)
                                .containerRelativeFrame(.horizontal) { width, _ in
                                    max(minimum, (width - 2 * (count - 1)) / count)
                                }
                        }
                    }
                }
                .scrollIndicators(.hidden)
                .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                .accessibilityIdentifier("camera-dial-strip")
                .fixedSize(horizontal: false, vertical: true)
                .background(Palette.surface, in: RoundedRectangle(cornerRadius: 12))
            }
        }
        .padding(.horizontal, 4).padding(.bottom, 2)
        .background(.black.opacity(0.86), in: RoundedRectangle(cornerRadius: 16))
        .frame(maxWidth: Self.maxWidth)
    }

    private func sideControls(_ active: Dial?) -> some View {
        // Keep lens stops horizontal for drag-to-zoom. In focus mode the AF/MF
        // toggle joins the actions, leaving the height for the distance scale.
        let width: CGFloat = switch active {
        case .lens: max(116, CGFloat(setup.stops.count) * 48 + 6 + (model.canToggleMacro ? 50 : 0))
        case .focus: 148
        default: Self.sideRuler
        }
        return HStack(alignment: .bottom, spacing: 6) {
            VStack(spacing: 4) {
                if let active {
                    adjustment(active).id(active)
                    status(active, stacked: true)
                }
                HStack(spacing: 8) {
                    autoButton
                    if active == .focus { focusButton }
                    foldButton
                }
            }
            .frame(width: width)
            .padding(4)
            .background(.black.opacity(0.86), in: RoundedRectangle(cornerRadius: 16))
            VStack(spacing: 2) {
                ForEach(dials) { dial in readout(dial) }
            }
            .frame(width: Self.sideReadings)
            .background(Palette.surface, in: RoundedRectangle(cornerRadius: 12))
        }
    }

    private func readout(_ dial: Dial) -> some View {
        let enabled = available(dial)
        let selected = dial == selection && enabled
        let reading = value(dial)
        return Button { selection = selected ? nil : dial } label: {
            VStack(spacing: 2) {
                Text(verbatim: dial.caption).font(.caption2)
                    .foregroundStyle(selected ? Palette.background : Palette.muted)
                Text(verbatim: reading).font(.caption.monospaced().weight(.semibold))
                    .foregroundStyle(selected ? Palette.background : Palette.text)
            }
            .lineLimit(1).minimumScaleFactor(0.7)
            .cameraUpright()
            .padding(.horizontal, 2)
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 44)
            .background(selected ? Palette.text : .clear, in: RoundedRectangle(cornerRadius: 10))
        }
        .disabled(!enabled)
        .accessibilityLabel(Text(verbatim: dial.name + ", " + reading))
        .accessibilityHint(Text(verbatim: dial == .iso ? AppText.key("camera.gainScale") : ""))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("camera-dial-" + dial.rawValue)
    }

    private var autoButton: some View {
        Button(action: returnToAuto) {
            VStack(spacing: 2) {
                Image(systemName: "arrow.uturn.backward")
                Text("camera.auto").lineLimit(1).minimumScaleFactor(0.75)
            }
            .cameraUpright()
            .font(.caption2.weight(.semibold))
            .frame(width: 44, height: 44)
            .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Palette.line) }
        }
        .accessibilityLabel("camera.enableAuto")
        .accessibilityIdentifier("camera-auto")
    }

    private var foldButton: some View {
        Button(action: fold) {
            Image(systemName: vertical ? "chevron.forward" : "chevron.down")
                .font(.footnote.weight(.semibold))
                .frame(width: 44, height: 44)
        }
        .accessibilityLabel("camera.hideDials")
        .accessibilityIdentifier("camera-dials-fold")
    }

    private var focusButton: some View {
        Button {
            let focus = manual.focus == nil ? model.applied?.focus ?? 0.5 : nil
            model.setMeter { $0.focus = focus }
        } label: {
            Text(verbatim: manual.focus == nil ? "MF" : "AF")
                .font(.footnote.weight(.semibold)).cameraUpright().frame(width: 44, height: 44)
                .background(Palette.controlSurface, in: Circle())
        }
        .accessibilityLabel(manual.focus == nil ? "camera.focus.manual" : "camera.focus.auto")
        .accessibilityIdentifier("camera-focus-mode")
    }

    @ViewBuilder private func adjustment(_ dial: Dial) -> some View {
        switch dial {
        case .lens:
            CameraLensPicker(model: model, setup: setup, drive: zoom)
        case .iso:
            if let limits = setup.iso {
                ruler(dial, stops: CameraReadout.isoStops(limits), current: Double(manual.iso),
                      label: { CameraReadout.iso(Float($0)) }) { setting in
                    model.setMeter { $0.iso = Float(setting) }
                }
                .accessibilityHint("camera.gainScale")
            }
        case .aperture:
            ruler(dial, stops: CameraReadout.apertureStops(setup.apertures), current: manual.aperture,
                  label: CameraReadout.aperture) { setting in
                model.setMeter { $0.aperture = setting }
            }
        case .shutter:
            if let limits = manual.program == .manual ? setup.seconds : setup.filmTimes {
                ruler(dial, stops: CameraReadout.shutterStops(limits), current: manual.seconds,
                      label: CameraReadout.shutter) { setting in
                    model.setMeter { $0.seconds = setting }
                }
            }
        case .focus:
            let layout = vertical ? AnyLayout(VStackLayout(spacing: 2)) : AnyLayout(HStackLayout(spacing: 6))
            layout {
                if !vertical { focusButton }
                Text("camera.near").fixedSize().cameraUpright()
                ruler(dial, stops: (0...100).map { Double($0) / 100 },
                      current: Double(manual.focus ?? model.applied?.focus ?? 0.5),
                      label: { CameraReadout.focus(Float($0)) }) { setting in
                    model.setMeter { $0.focus = Float(setting) }
                }
                Text("camera.far").fixedSize().cameraUpright()
            }
            .font(.caption2)
        case .filter:
            RulerDial(values: FilmFilter.allCases, selection: manual.filter, spacing: vertical ? 44 : 64,
                      identifier: "camera-ruler-filter", accessibilityLabel: Text(verbatim: dial.name),
                      label: { $0.title }, accessibilityValue: { $0.title + ", " + $0.detail },
                      face: vertical ? .verticalWheel : .cameraRuler,
                      onSelect: { filter in model.setMeter { $0.filter = filter } })
        case .nd:
            RulerDial(values: FilmND.allCases, selection: manual.nd, spacing: vertical ? 44 : 64,
                      identifier: "camera-ruler-nd", accessibilityLabel: Text(verbatim: dial.name),
                      label: { $0.title }, accessibilityValue: { $0.title + ", " + $0.detail },
                      face: vertical ? .verticalWheel : .cameraRuler,
                      onSelect: { nd in model.setMeter { $0.nd = nd } })
        }
    }

    private func ruler(_ dial: Dial, stops: [Double], current: Double, label: @escaping (Double) -> String,
                       select: @escaping (Double) -> Void) -> some View {
        let nearest = stops.min { abs($0 - current) < abs($1 - current) }
        let spacing: CGFloat = dial == .shutter || dial == .aperture ? 62 : 46
        return RulerDial(values: stops, selection: stops.contains(current) ? current : nil, parking: nearest,
                         spacing: vertical ? 44 : spacing,
                         identifier: "camera-ruler-" + dial.rawValue, accessibilityLabel: Text(verbatim: dial.name),
                         label: label, accessibilityValue: label, customValueDescription: label(current),
                         face: vertical ? .verticalWheel : .cameraRuler, onSelect: select)
    }

    private func status(_ dial: Dial, stacked: Bool) -> some View {
        let layout = stacked ? AnyLayout(VStackLayout(spacing: 2)) : AnyLayout(HStackLayout(spacing: 8))
        return layout {
            if let limit = model.exposureLimit {
                Label(CameraHistogramStyle.filmOffset(limit), systemImage: "exclamationmark.triangle")
                    .accessibilityIdentifier("camera-exposure-limit")
            }
            if let stock = model.preferences.simulatedStock, manual.program != .manual, let meter = model.applied,
               let film = manual.filmExposure(meter: meter, setup: setup, stock: stock),
               film.reciprocityLoss > 0.005 {
                let sign = model.preferences.compensateReciprocity ? 1.0 : -1.0
                Text(verbatim: AppText.key("camera.reciprocity.short") + String(format: " %+.2f EV", sign * film.reciprocityLoss))
                    .accessibilityIdentifier("camera-reciprocity-reading")
            } else if let stock = model.preferences.simulatedStock, dial == .iso && model.exposureLimit == nil {
                // The fixed speed belongs to the film. The live reading beside
                // it is the phone's gain, even when the numbers happen to match.
                Text(verbatim: stock.specification(stacked: stacked))
                    .accessibilityIdentifier("camera-film-specification")
            }
            detail(dial)
            if model.preferences.autoCorrectScan && model.preferences.simulatedStock?.balanceKelvin != nil {
                Image(systemName: "wand.and.stars")
                    .accessibilityLabel("camera.scanActive")
                    .accessibilityIdentifier("camera-scan-active")
            }
        }
        .font(.caption.monospacedDigit())
        .foregroundStyle(Palette.muted)
        .multilineTextAlignment(.center)
        .lineLimit(stacked ? 2 : 1).minimumScaleFactor(0.72)
        .frame(minHeight: 18)
    }

    @ViewBuilder private func detail(_ dial: Dial) -> some View {
        switch dial {
        case .lens:
            Text(verbatim: AppText.key(setup.lens.nameKey) + " · " + CameraZoomDial.title(setup.lens.factor * model.controls.zoom) + "×")
        case .filter:
            Text(verbatim: manual.filter.detail).accessibilityIdentifier("camera-filter-detail")
        case .nd:
            Text(verbatim: manual.nd.detail).accessibilityIdentifier("camera-nd-detail")
        case .aperture, .iso, .shutter, .focus:
            if manual.program != .manual, dial == .aperture || dial == .shutter, let meter = model.applied {
                let native = CameraReadout.aperture(Double(meter.aperture))
                let simulated = setup.lensAperture == nil || manual.aperture > setup.apertures.lowerBound
                    || manual.seconds > (setup.seconds?.upperBound ?? 0)
                Text(verbatim: AppText.key(simulated ? "camera.program.simulated" : "camera.applied")
                     + " " + native + "  " + CameraReadout.shutter(meter.seconds))
                    .accessibilityIdentifier("camera-priority-reading")
            } else {
                CameraReading(model: model, dial: dial, manual: manual, requested: value(dial), settled: settled)
                    .layoutPriority(1)
            }
        }
    }
}

/// Settled hardware readings can differ from the requested detents. They change
/// with the sensor, so a view of their own keeps the rulers from redrawing.
private struct CameraReading: View {
    let model: FilmCameraModel
    let dial: CameraParameterPanel.Dial
    let manual: CameraManual
    let requested: String
    let settled: Bool

    var body: some View {
        let actual = model.applied
        let reading: String
        let differs: Bool
        switch dial {
        case .iso:
            reading = actual.map { CameraReadout.iso($0.iso) } ?? "—"
            differs = actual.map { abs(manual.iso - $0.iso) > max(1, manual.iso * 0.03) } ?? false
        case .shutter:
            reading = actual.map { CameraReadout.shutter($0.seconds) } ?? "—"
            differs = actual.map { abs(log2(manual.seconds / max($0.seconds, 1e-7))) > 0.05 } ?? false
        default:
            reading = actual.map { CameraReadout.focus($0.focus) } ?? "—"
            differs = actual.map { abs((manual.focus ?? $0.focus) - $0.focus) > 0.02 } ?? false
        }
        let warning = settled && differs
        return HStack(spacing: 4) {
            // The selected segment already shows the setting. Call out the
            // discrepancy on the same line once the sensor has settled.
            if warning {
                Image(systemName: "exclamationmark.triangle.fill")
                Text(verbatim: requested + " →").foregroundStyle(Palette.text)
            } else {
                Text("camera.applied")
            }
            Text(verbatim: reading)
                .padding(.horizontal, 4).padding(.vertical, 1)
                .foregroundStyle(warning ? Palette.background : Palette.text)
                .background(warning ? Palette.text : .clear, in: RoundedRectangle(cornerRadius: 5))
        }
        .lineLimit(1)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(verbatim: AppText.key("camera.requested") + " " + requested + ", "
            + AppText.key("camera.applied") + " " + reading))
        .accessibilityIdentifier("camera-applied")
    }
}

struct CameraStockChooser: View {
    let model: FilmCameraModel
    let close: () -> Void
    @State private var previews = StockPreviews()
    @State private var attempt = 0
    @State private var failed = false

    private struct Job: Hashable {
        let comparison: FilmCameraModel.Comparison
        let attempt: Int
    }

    var body: some View {
        let comparison = model.comparison
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 145, maximum: 256), spacing: 12, alignment: .top)],
                      alignment: .leading, spacing: 16) {
                ForEach(model.preferences.looks) { look in
                    Button {
                        do {
                            try model.selectLook(look)
                            close()
                        } catch { failed = true }
                    } label: { cell(look) }
                    .buttonStyle(.plain)
                    .disabled(model.shooting)
                    .accessibilityLabel(Text(verbatim: look.spoken + ", " + specification(look)
                        + ", " + model.delivery.position(for: look).spoken))
                    .accessibilityIdentifier("camera-stock-" + look.id)
                    .accessibilityAddTraits(look == model.preferences.look ? .isSelected : [])
                }
            }
            .padding(16)
            if previews.incomplete {
                Button { attempt += 1 } label: {
                    Label("camera.retryPreviews", systemImage: "arrow.clockwise").frame(minHeight: 44)
                }
                .padding(.bottom, 16)
                .accessibilityIdentifier("camera-retry-previews")
            }
        }
        .navigationTitle("camera.chooseFilm")
        .alert("camera.lut.failed", isPresented: $failed) { Button("negative.done", role: .cancel) {} }
        .background(Palette.background)
        // Runs again for the first frame, a new lens, aspect or orientation.
        .task(id: Job(comparison: comparison, attempt: attempt)) { await previews.render(comparison, of: model) }
    }

    private func specification(_ look: CameraLook) -> String {
        switch look {
        case .stock(let stock): stock.specification()
        case .lut(let id, _): model.preferences.luts.items.first { $0.id == id }?.conversion?.label ?? "3D LUT"
        }
    }

    private func cell(_ look: CameraLook) -> some View {
        let selected = look == model.preferences.look
        let brand = switch look {
        case .stock(let stock): stock.brand
        case .lut: "3D LUT"
        }
        // The current gate, whole. Very long or tall gates sit in a calmer cell.
        let ratio = model.preferences.aspect.ratio(portrait: model.portrait)
        return VStack(alignment: .leading, spacing: 6) {
            ZStack {
                Rectangle().fill(.black).aspectRatio(min(1.5, max(0.75, ratio)), contentMode: .fit)
                    .overlay {
                        if let thumb = previews.images[look] {
                            Image(decorative: thumb, scale: 1).resizable().scaledToFit()
                        } else if previews.incomplete || model.error != nil {
                            Image(systemName: "film").foregroundStyle(Palette.muted)
                        } else { ProgressView() }
                    }
                    .clipped()
                if selected {
                    Image(systemName: "checkmark.circle.fill").font(.title2)
                        .symbolRenderingMode(.palette).foregroundStyle(.black, .white)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing).padding(6)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10))
            Text(verbatim: look.name).font(.subheadline.weight(.semibold))
                .lineLimit(1).minimumScaleFactor(0.6)
            Text(verbatim: specification(look))
                .font(.caption2.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.65)
            Text(verbatim: brand + " · " + model.delivery.position(for: look).label)
                .font(.caption2.monospaced()).foregroundStyle(Palette.muted)
                .lineLimit(1).minimumScaleFactor(0.6)
        }
        .padding(7)
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: 14))
        .overlay { RoundedRectangle(cornerRadius: 14).stroke(selected ? Palette.text : Palette.line, lineWidth: selected ? 2 : 1) }
    }
}
#endif
