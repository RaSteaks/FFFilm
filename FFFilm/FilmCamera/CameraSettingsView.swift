#if os(iOS)
import CoreMedia
import SwiftUI

struct CameraHomeChoice: View {
    let select: (CameraHome) -> Void

    var body: some View {
        GeometryReader { bounds in
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack {
                        Image(systemName: "film.stack")
                        Text(verbatim: "FFFilm").tracking(2)
                    }
                    .font(.headline.monospaced())
                    .foregroundStyle(Palette.muted)
                    .accessibilityElement(children: .combine)
                    Text("camera.welcome").font(.largeTitle.bold())
                    Text("camera.welcomeHint").font(.subheadline).foregroundStyle(Palette.muted)
                        .padding(.bottom, 10)
                    choice(.camera, symbol: "camera.aperture", title: "camera.title", subtitle: "camera.homeCamera")
                    choice(.tools, symbol: "slider.horizontal.3", title: "camera.tools", subtitle: "camera.homeTools")
                }
                .frame(maxWidth: 450, alignment: .leading)
                .padding(24)
                .frame(maxWidth: .infinity, minHeight: bounds.size.height)
            }
        }
        .background(Palette.background.ignoresSafeArea())
    }

    private func choice(_ home: CameraHome, symbol: String, title: LocalizedStringKey,
                        subtitle: LocalizedStringKey) -> some View {
        Button { select(home) } label: {
            HStack(spacing: 16) {
                Image(systemName: symbol).font(.title).frame(width: 34)
                VStack(alignment: .leading, spacing: 5) {
                    Text(title).font(.headline)
                    Text(subtitle).font(.subheadline).foregroundStyle(Palette.muted)
                }
                .multilineTextAlignment(.leading)
                // The scroll view proposes no height, and a tight fit cuts the last words.
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(Palette.muted)
            }
            .padding(18)
            .background(Palette.surface, in: RoundedRectangle(cornerRadius: 18))
            .overlay { RoundedRectangle(cornerRadius: 18).stroke(Palette.line) }
        }
        .buttonStyle(SpringPressStyle(scale: 0.97))
        .accessibilityIdentifier("camera-home-" + home.rawValue)
        #if DEBUG && targetEnvironment(simulator)
        .accessibilityValue(Text(verbatim: CameraFixtureLibrary.current?.marker ?? ""))
        #endif
    }
}

/// What shapes a photo, from the finder to the files in the album. Reached only
/// from the camera's tray, where a change shows at once.
struct CameraSettings: View {
    let model: FilmCameraModel
    @Bindable private var settings = CameraPreferences.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 24) {
            SettingsCard(title: "camera.captureFormat", footer: "camera.captureFormat.hint") {
                ForEach(CameraSignal.automatic, id: \.self) { format in
                    CameraFormatRow(model: model, format: format)
                }
            }
            SettingsCard(title: "settings.section.finder", footer: "camera.edges.hint") {
                SettingsField(title: "camera.edges", symbol: "film") {
                    TouchSegments(title: "camera.edges", values: FilmEdgeChoice.allCases, selection: $settings.edges,
                                  identifier: "camera-edges-picker", minHeight: 60,
                                  name: { AppText.key($0.nameKey) },
                                  segmentIdentifier: { "camera-edges-" + $0.rawValue }) { choice in
                        VStack(spacing: 5) {
                            FilmEdgeGlyph(choice: choice)
                            Text(verbatim: AppText.key(choice.nameKey)).font(.caption.weight(.medium))
                                .lineLimit(1).minimumScaleFactor(0.7)
                        }
                    }
                }
                SettingsToggle(title: "camera.mirror", symbol: "arrow.left.and.right.righttriangle.left.righttriangle.right",
                               identifier: "camera-mirror", isOn: $settings.mirror)
            }
            SettingsCard(title: "camera.histogram.title",
                         footer: settings.showHistogram ? "camera.histogram.hint" : nil) {
                SettingsToggle(title: "camera.histogram.show", symbol: "chart.bar.xaxis",
                               identifier: "camera-show-histogram", isOn: $settings.showHistogram)
                if settings.showHistogram {
                    VStack(spacing: 12) {
                        HistogramLimitRow(title: "camera.histogram.highlights", tint: CameraHistogramStyle.highlight,
                                          sign: 1, identifier: "camera-histogram-highlights", ev: $settings.highlightEV)
                        // Further right is further from grey, so darker.
                        HistogramLimitRow(title: "camera.histogram.shadows", tint: CameraHistogramStyle.shadow,
                                          sign: -1, identifier: "camera-histogram-shadows", ev: $settings.shadowEV)
                    }
                    .settingsRow()
                    .transition(.opacity)
                }
            }
            SettingsCard(title: "camera.delivery") {
                // The one version that is not a choice, so the other two read as additions.
                HStack {
                    SettingsLabel(title: "settings.save.framed", symbol: "photo.artframe")
                    Spacer(minLength: 8)
                    Text("settings.save.always").font(.subheadline).foregroundStyle(Palette.muted)
                }
                .settingsRow()
                .accessibilityElement(children: .combine)
                SettingsToggle(title: "camera.plain", detail: "settings.save.plainDetail", symbol: "photo",
                               identifier: "camera-save-plain", isOn: $settings.plain)
                SettingsToggle(title: "camera.original", detail: "settings.save.originalDetail", symbol: "camera.aperture",
                               identifier: "camera-save-original", isOn: $settings.original)
            }
            SettingsCard(title: "camera.science", footer: "camera.autoCorrectScanHint") {
                SettingsToggle(title: "camera.reciprocity", detail: "camera.reciprocity.hint", symbol: "timer",
                               identifier: "camera-reciprocity", isOn: $settings.compensateReciprocity)
                    .disabled(settings.simulatedStock == nil)
                NavigationLink {
                    CameraLUTSettings(library: settings.luts)
                } label: {
                    SettingsLabel(title: "camera.lut.title", symbol: "camera.filters")
                    if let active = settings.luts.selected {
                        Text(verbatim: active.name).font(.footnote).foregroundStyle(Palette.muted)
                            .lineLimit(1).truncationMode(.middle)
                    }
                }
                .buttonStyle(SettingsLinkStyle(arrow: "chevron.right"))
                .accessibilityIdentifier("camera-lut-settings")
                SettingsToggle(title: "camera.autoCorrectScan", symbol: "eyedropper.halffull",
                               identifier: "camera-auto-correct-scan", isOn: $settings.autoCorrectScan)
                    .disabled(settings.simulatedStock == nil)
                NavigationLink {
                    CameraColorInfo()
                } label: {
                    SettingsLabel(title: "camera.color", symbol: "circle.hexagongrid")
                }
                .buttonStyle(SettingsLinkStyle(arrow: "chevron.right"))
                .accessibilityIdentifier("camera-colour-info")
            }
        }
        // The cards below have to move along with the one that opens.
        .animation(reduceMotion ? nil : TouchMotion.reveal, value: settings.showHistogram)
    }
}

/// One preferred still format, remembered for every lens and visit. The
/// format in use carries its size, one a lens lacks says which lens has it.
private struct CameraFormatRow: View {
    let model: FilmCameraModel
    let format: CameraSignal

    var body: some View {
        let selected = model.preferences.format == format
        let detail = details.joined(separator: "\n")
        Button { model.selectFormat(format) } label: {
            HStack(spacing: 12) {
                Image(systemName: "checkmark")
                    .font(.body.weight(.semibold))
                    .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                    .frame(width: 24)
                    .opacity(selected ? 1 : 0)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: format.isRAW ? format.profile + " · DNG" : AppText.key("camera.photoMode"))
                    if !detail.isEmpty {
                        Text(verbatim: detail).font(.footnote.monospacedDigit()).foregroundStyle(Palette.muted)
                    }
                }
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .buttonStyle(CameraFormatRowStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("camera-" + format.rawValue + "-mode")
    }

    private var details: [String] {
        guard let setup = model.setup else { return [] }
        if setup.signal == format {
            let size = setup.maximumSize
            return [format == .photo && setup.p3 ? size + " · P3" : size]
        }
        return model.unavailableReason(for: format).map { [$0] } ?? []
    }
}

private struct CameraFormatRowStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let down = configuration.isPressed
        configuration.label
            .settingsRow()
            .background(Palette.controlSurface.opacity(down ? 1 : 0))
            .contentShape(.rect)
            .animation(reduceMotion ? nil : TouchMotion.press(down), value: down)
    }
}

extension CameraSetup {
    /// PhotoOutput may return fewer pixels than requested.
    var maximumSize: String {
        String(format: AppText.key("camera.maximumDimensions"), "\(dimensions.width)×\(dimensions.height)")
    }

    /// The format in use, for VoiceOver and the finder's mark.
    var formatDescription: String {
        #if DEBUG && targetEnvironment(simulator)
        let prefix = CameraFixtureLibrary.current == nil ? "" : "SIM "
        #else
        let prefix = ""
        #endif
        let encoding = signal.isRAW ? " DNG" : (p3 ? " P3" : " SDR")
        return prefix + signal.profile + encoding + ", " + maximumSize
    }
}

/// A limit on one side of 18% grey, from a third of a stop to six stops.
private struct HistogramLimitRow: View {
    let title: String
    let tint: Color
    let sign: Double
    let identifier: String
    @Binding var ev: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let value = CameraHistogramStyle.setting(ev)
        let thirds = Int((abs(ev) * 3).rounded())
        VStack(spacing: 2) {
            HStack(spacing: 8) {
                Circle().fill(tint).frame(width: 8, height: 8)
                Text(LocalizedStringKey(title))
                Spacer(minLength: 8)
                Text(verbatim: value).monospacedDigit()
                    .padding(.horizontal, 12).padding(.vertical, 4)
                    .frame(minWidth: 84, alignment: .trailing)
                    .background(Palette.controlSurface, in: Capsule())
                    .contentTransition(.numericText(value: ev))
                    .animation(reduceMotion ? nil : .snappy(duration: 0.18), value: thirds)
            }
            .font(.subheadline)
            // The slider carries both for VoiceOver.
            .accessibilityHidden(true)
            ThirdStopSlider(thirds: thirds, tint: tint, label: AppText.key(title), value: value,
                            identifier: identifier) { ev = sign * Double($0) / 3 }
                // A slider keeps every touch that lands on it, and the page could
                // not be scrolled from there. Take only the horizontal drags.
                .allowsHitTesting(false)
                .background { ticks }
                .overlay {
                    GeometryReader { bounds in
                        Color.clear.contentShape(Rectangle())
                            .gesture(StopSlide(thirds: thirds, width: bounds.size.width) { ev = sign * Double($0) / 3 })
                    }
                    .accessibilityHidden(true)
                }
        }
        .sensoryFeedback(.selection, trigger: thirds)
    }

    private var ticks: some View {
        Canvas { context, size in
            for third in StopSlider.thirds {
                let whole = third % 3 == 0
                let x = StopSlider.x(of: CGFloat(third), in: size.width)
                let mark = CGRect(x: x - (whole ? 0.75 : 0.5), y: size.height / 2 + (whole ? -5 : 4),
                                  width: whole ? 1.5 : 1, height: whole ? 15 : 4)
                context.fill(Path(mark), with: .color(whole ? tint.opacity(0.75) : Palette.mutedDeep))
            }
        }
        .accessibilityHidden(true)
    }
}

/// Moves the limit with the finger, from wherever the drag starts. As with the
/// switches, a vertical one belongs to the scroll view.
private struct StopSlide: UIGestureRecognizerRepresentable {
    let thirds: Int
    let width: CGFloat
    let change: (Int) -> Void

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var start = 0

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return false }
            let movement = pan.translation(in: nil)
            return abs(movement.x) > abs(movement.y)
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.delegate = context.coordinator
        return pan
    }

    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
        switch pan.state {
        case .began: context.coordinator.start = thirds
        case .changed, .ended: break
        default: return
        }
        let step = StopSlider.x(of: 2, in: width) - StopSlider.x(of: 1, in: width)
        guard step > 0 else { return }
        let moved = Int((pan.translation(in: nil).x / step).rounded())
        let next = min(StopSlider.thirds.upperBound, max(StopSlider.thirds.lowerBound, context.coordinator.start + moved))
        if next != thirds { change(next) }
    }
}

/// The SwiftUI slider either draws its own even ticks or, without a step, lets
/// VoiceOver skip positions. This one moves by exactly a third of a stop.
private struct ThirdStopSlider: UIViewRepresentable {
    let thirds: Int
    let tint: Color
    let label: String
    let value: String
    let identifier: String
    let change: (Int) -> Void

    func makeUIView(context: Context) -> StopSlider { StopSlider(tint: UIColor(tint)) }

    func updateUIView(_ slider: StopSlider, context: Context) {
        slider.change = change
        slider.show(thirds)
        slider.isEnabled = context.environment.isEnabled
        slider.accessibilityLabel = label
        slider.accessibilityValue = value
        slider.accessibilityIdentifier = identifier
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: StopSlider, context: Context) -> CGSize? {
        CGSize(width: proposal.replacingUnspecifiedDimensions(by: CGSize(width: 240, height: 44)).width, height: 44)
    }
}

private final class StopSlider: UISlider {
    static let thirds = 1...18
    private static let thumb: CGFloat = 28
    var change: ((Int) -> Void)?
    private var shown = 0

    /// Shared with the ticks, so the thumb always rests on one.
    static func x(of third: CGFloat, in width: CGFloat) -> CGFloat {
        let fraction = (third - CGFloat(thirds.lowerBound)) / CGFloat(thirds.count - 1)
        return thumb / 2 + (width - thumb) * fraction
    }

    init(tint: UIColor) {
        super.init(frame: .zero)
        minimumValue = Float(Self.thirds.lowerBound)
        maximumValue = Float(Self.thirds.upperBound)
        // The track is even on both sides. The value is a distance, not a fill.
        minimumTrackTintColor = UIColor(white: 0.3, alpha: 1)
        maximumTrackTintColor = UIColor(white: 0.3, alpha: 1)
        // Transparent around the ring, for an easier grip.
        let size = CGSize(width: Self.thumb, height: Self.thumb)
        let ring = UIGraphicsImageRenderer(size: size).image { _ in
            let circle = UIBezierPath(ovalIn: CGRect(origin: .zero, size: size).insetBy(dx: 4, dy: 4))
            UIColor(Palette.text).setFill()
            circle.fill()
            tint.setStroke()
            circle.lineWidth = 2
            circle.stroke()
        }
        setThumbImage(ring, for: .normal)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func show(_ third: Int) {
        shown = third
        if value != Float(third) { setValue(Float(third), animated: false) }
    }

    private func select(_ third: Int) {
        let next = min(Self.thirds.upperBound, max(Self.thirds.lowerBound, third))
        let changed = next != shown
        show(next)
        if changed { change?(next) }
    }

    override func accessibilityIncrement() { select(shown + 1) }
    override func accessibilityDecrement() { select(shown - 1) }

    override func trackRect(forBounds bounds: CGRect) -> CGRect {
        CGRect(x: bounds.minX + 6, y: bounds.midY - 2.5, width: bounds.width - 12, height: 5)
    }

    override func thumbRect(forBounds bounds: CGRect, trackRect rect: CGRect, value: Float) -> CGRect {
        CGRect(x: bounds.minX + Self.x(of: CGFloat(value), in: bounds.width) - Self.thumb / 2,
               y: bounds.midY - Self.thumb / 2, width: Self.thumb, height: Self.thumb)
    }
}

struct CameraColorInfo: View {
    var body: some View {
        List {
            Section {
                Text("camera.rawHint")
                Text("camera.rawOriginalHint")
            } header: {
                Text(verbatim: "Apple ProRAW · Bayer RAW")
            }
            Section("camera.photoMode") {
                Text("camera.photoModeHint")
            }
            Section("camera.science") {
                Text("camera.scanHint")
                Text("camera.proColourHint")
                Text("camera.interpretations")
                Text(verbatim: "Derived from spektrafilm by Andrea Volpato · CC BY-SA 4.0")
                    .font(.footnote)
                Link("spektrafilm", destination: URL(string: "https://github.com/andreavolpato/spektrafilm")!)
                Link("CC BY-SA 4.0", destination: URL(string: "https://creativecommons.org/licenses/by-sa/4.0/")!)
                NavigationLink("camera.credits") {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 24) {
                            ForEach(["CHANGELOG", "SPEKTRAFILM_LICENSE"], id: \.self) { name in
                                if let url = Bundle.main.url(forResource: name, withExtension: "txt"),
                                   let text = try? String(contentsOf: url, encoding: .utf8) {
                                    Text(verbatim: text).font(.footnote.monospaced()).textSelection(.enabled)
                                }
                            }
                        }
                        .padding()
                    }
                    .navigationTitle("camera.credits")
                }
            }
        }
        .navigationTitle("camera.color")
    }
}
#endif
