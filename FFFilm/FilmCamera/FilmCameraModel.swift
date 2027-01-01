#if os(iOS)
import SwiftUI
import CoreImage
import CoreMedia
#if DEBUG
import OSLog
#endif

@MainActor @Observable
final class CameraPreferences {
    static let defaultHighlightEV = 3.0
    static let defaultShadowEV = -6.0
    static let highlightRange = (1.0 / 3)...6.0
    static let shadowRange = -6.0 ... (-1.0 / 3)

    static let shared: CameraPreferences = {
        #if DEBUG && targetEnvironment(simulator)
        if let fixture = CameraFixtureLibrary.current {
            return CameraPreferences(defaults: fixture.defaults, lutRoot: fixture.root.appending(path: "LUTs"))
        }
        #endif
        return CameraPreferences()
    }()
    private let defaults: UserDefaults
    let luts: CameraLUTLibrary

    var home: CameraHome? {
        didSet { defaults.set(home?.rawValue, forKey: CameraPreference.home) }
    }
    @ObservationIgnored var stockDidChange: (() -> Void)?
    var stock: FilmStock {
        didSet {
            defaults.set(stock.rawValue, forKey: CameraPreference.stock)
            // An unreadable LUT can still have a saved selection. An explicit
            // film choice supersedes it, including a tap on the fallback stock.
            luts.deselect()
            if stock != oldValue { stockDidChange?() }
        }
    }
    // Retain the last built-in stock only as the return selection.
    var simulatedStock: FilmStock? { luts.selected == nil ? stock : nil }
    var look: CameraLook { luts.selected?.look ?? .stock(stock) }
    var looks: [CameraLook] { FilmStock.allCases.map(CameraLook.stock) + luts.available.map(\.look) }
    var aspect: PhotoAspect { didSet { defaults.set(aspect.rawValue, forKey: CameraPreference.aspect) } }
    var metering: CameraMeteringMode { didSet { defaults.set(metering.rawValue, forKey: CameraPreference.metering) } }
    var mirror: Bool { didSet { defaults.set(mirror, forKey: CameraPreference.mirror) } }
    var framePreview: Bool { didSet { defaults.set(framePreview, forKey: CameraPreference.framePreview) } }
    var showHistogram: Bool { didSet { defaults.set(showHistogram, forKey: CameraPreference.showHistogram) } }
    var highlightEV: Double { didSet { defaults.set(highlightEV, forKey: CameraPreference.highlightEV) } }
    var shadowEV: Double { didSet { defaults.set(shadowEV, forKey: CameraPreference.shadowEV) } }
    var edgePosition: FilmEdgePosition { didSet { defaults.set(edgePosition.rawValue, forKey: CameraPreference.edgePosition) } }
    var plain: Bool { didSet { defaults.set(plain, forKey: CameraPreference.plain) } }
    var original: Bool { didSet { defaults.set(original, forKey: CameraPreference.original) } }
    var autoCorrectScan: Bool { didSet { defaults.set(autoCorrectScan, forKey: CameraPreference.autoCorrectScan) } }
    var compensateReciprocity: Bool {
        didSet { defaults.set(compensateReciprocity, forKey: CameraPreference.compensateReciprocity) }
    }
    var tint: Int { didSet { defaults.set(tint, forKey: CameraPreference.tint) } }
    /// The still format to use wherever the lens offers it.
    var format: CameraSignal { didSet { defaults.set(format.rawValue, forKey: CameraPreference.format) } }

    init(defaults: UserDefaults = .standard, lutRoot: URL = .applicationSupportDirectory.appending(path: "CameraLUTs-v1")) {
        self.defaults = defaults
        luts = CameraLUTLibrary(defaults: defaults, root: lutRoot)
        home = defaults.string(forKey: CameraPreference.home).flatMap(CameraHome.init)
        stock = defaults.string(forKey: CameraPreference.stock).flatMap(FilmStock.init) ?? .gold200
        aspect = defaults.string(forKey: CameraPreference.aspect).flatMap(PhotoAspect.init) ?? .classic
        metering = defaults.string(forKey: CameraPreference.metering).flatMap(CameraMeteringMode.init) ?? .smart
        mirror = defaults.bool(forKey: CameraPreference.mirror)
        framePreview = defaults.bool(forKey: CameraPreference.framePreview)
        showHistogram = defaults.object(forKey: CameraPreference.showHistogram) as? Bool ?? true
        let high = defaults.double(forKey: CameraPreference.highlightEV)
        let low = defaults.double(forKey: CameraPreference.shadowEV)
        highlightEV = Self.highlightRange.contains(high) ? (high * 3).rounded() / 3 : Self.defaultHighlightEV
        shadowEV = Self.shadowRange.contains(low) ? (low * 3).rounded() / 3 : Self.defaultShadowEV
        edgePosition = defaults.string(forKey: CameraPreference.edgePosition).flatMap(FilmEdgePosition.init) ?? .automatic
        plain = defaults.bool(forKey: CameraPreference.plain)
        original = defaults.bool(forKey: CameraPreference.original)
        autoCorrectScan = defaults.bool(forKey: CameraPreference.autoCorrectScan)
        compensateReciprocity = defaults.object(forKey: CameraPreference.compensateReciprocity) as? Bool ?? true
        let storedTint = defaults.integer(forKey: CameraPreference.tint)
        tint = PhotoRecipe.tintRange.contains(storedTint) ? storedTint : 0
        let storedFormat = defaults.string(forKey: CameraPreference.format).flatMap(CameraSignal.init)
        format = storedFormat.flatMap { CameraSignal.automatic.contains($0) ? $0 : nil } ?? .proRAW
    }

    func recipe(portrait: Bool, front: Bool, signal: CameraSignal, kelvin: Float, seed: UInt32) -> PhotoRecipe {
        PhotoRecipe(stock: stock, aspect: aspect, portrait: portrait, mirror: front && mirror,
                    savePlain: plain, saveOriginal: original, seed: seed, signal: signal,
                    whiteBalanceKelvin: kelvin, spectralLight: FilmIllumination(kelvin: kelvin, duv: nil),
                    tint: tint, edgePosition: edgePosition, lut: luts.selected)
    }
}

/// Auto references are immutable and independent of the lens or project.
/// Share their tiny tables across camera visits. A cold GPU readback must
/// not hold up the serial queue that builds the first finder frame.
private actor CameraFilmReferences {
    static let shared = CameraFilmReferences()
    private let renderer = FilmPhotoRenderer()
    private var references: [FilmStock: CameraFilmReference] = [:]

    /// Keep Core Image and lookup expansion off both the UI and capture
    /// queues. Each cached Auto reference is just one float per illuminant.
    func reference(for stock: FilmStock) throws -> CameraFilmReference {
        if let cached = references[stock] { return cached }
        let result = try CameraFilmReference(stock: stock, renderer: renderer)
        references[stock] = result
        return result
    }
}

private actor FinderRenderer {
    private let renderer = FilmPhotoRenderer()
    private var nextHistogram: TimeInterval = 0
    private var nextPriorityReading: TimeInterval = 0
    private var histogramSession: UUID?

    struct Reading: Sendable {
        let offset: Float
        var saturated = false
    }

    /// Read the selected patch against the histogram's film-grey reference.
    /// Only the uncorrected SDR buffer tells us if the meter ran out of headroom.
    func regionalReading(_ frame: CameraFrame, region: CGRect, recipe: PhotoRecipe) throws -> Reading? {
        let area = CameraSampleMeter(region: region)
        guard let sample = area.reading(frame.sensor, previewCorrection: frame.previewCorrection,
                                       response: frame.response) else { return nil }
        let gray = try renderer.middleGrayOffset(recipe: recipe)
        return Reading(offset: log2(max(sample.level, 0.001) / 0.18) - gray, saturated: sample.saturated)
    }

    func make(_ frame: CameraFrame, recipe: PhotoRecipe, quality: FinderQuality, fullField: Bool,
              histogramSession session: UUID?, film: CameraFilmReference?,
              priority: CameraMeteringTarget?) throws -> (image: CIImage, histogram: CameraHistogram?, reading: Reading?) {
        try autoreleasepool {
            let now = CACurrentMediaTime()
            var reading: Reading?
            if let priority, now >= nextPriorityReading {
                nextPriorityReading = now + 0.25
                switch priority {
                case .smart:
                    // Custom exposure has zero device bias. Account for the
                    // film and both filters here, once, before the user trim.
                    reading = Reading(offset: frame.systemExposureOffset - (try renderer.middleGrayOffset(recipe: recipe)))
                case .region(let area):
                    reading = try regionalReading(frame, region: area, recipe: recipe)
                }
            }
            var histogram: CameraHistogram?
            if let session, film?.stock == recipe.simulatedStock, !fullField, session != histogramSession || now >= nextHistogram {
                let offset: Float
                if let film, recipe.pro == nil && recipe.tint == 0 {
                    offset = film.offset(at: frame.meter.kelvin, duv: recipe.illuminantOffset)
                } else {
                    offset = try renderer.middleGrayOffset(recipe: recipe)
                }
                histogram = CameraHistogram(frame: frame, recipe: recipe, filmOffset: offset)
                histogramSession = session
                nextHistogram = now + 1.0 / 8
            }
            let image = try renderer.finderImage(frame.image, recipe: recipe, quality: quality, fullField: fullField)
            // Keep every drawable in sensor coordinates. The view turns the
            // existing texture with its aperture before the next frame arrives.
            // A horizontal reflection reverses the direction of a quarter turn.
            let oriented = switch frame.rotation {
            case 90: image.oriented(recipe.mirror ? .right : .left)
            case 180: image.oriented(.down)
            case 270: image.oriented(recipe.mirror ? .left : .right)
            default: image
            }
            return (oriented, histogram, reading)
        }
    }
}

/// Live pixels go directly to the mounted surface on the main actor.
/// SwiftUI observes geometry, first presentation and lower-rate readouts.
@MainActor @Observable
final class CameraFeed {
    // Reuse the Metal context across orientation and aspect changes. SwiftUI
    // may replace the entire portrait hierarchy with the landscape one.
    var display: NegativeMetalRenderer?
    struct Frame {
        let image: CIImage
        let transition: UUID?
        let histogram: CameraHistogram?
        var sharedAspect: CGFloat?
        var lutID: UUID?
        var spectralLight: FilmIllumination?
        var lightField: FilmLightField?
        var fieldRotation: CGFloat?
        var hardwareZoom: CGFloat = 1

        /// Metal can hand back a drawable of the previous size after a resize.
        /// Keep its aspect constant across the handoff. Pad the developed crop
        /// in sensor coordinates so off-frame light never enters the film look.
        var displayImage: CIImage {
            guard transition == nil, let sharedAspect else { return image }
            let extent = image.extent
            let width = max(extent.width, (extent.height * sharedAspect).rounded())
            let height = max(extent.height, (extent.width / sharedAspect).rounded())
            guard width != extent.width || height != extent.height else { return image }
            // Match PhotoAspect.crop's pixel origin. A half-pixel margin
            // would make Core Image round both edges outward on odd crops.
            let field = CGRect(x: extent.minX - floor((width - extent.width) / 2),
                               y: extent.minY - floor((height - extent.height) / 2),
                               width: width, height: height)
            return image.composited(over: CIImage.clear.cropped(to: field))
        }
    }

    // A replacement surface (e.g. after rotation) immediately receives the
    // latest frame. The handler holds the view weakly and owns no frame.
    @ObservationIgnored var present: ((Frame?, UUID) -> Void)? {
        didSet { present?(frame, sessionID) }
    }
    @ObservationIgnored var firstPresentation: (@Sendable () -> Void)?
    @ObservationIgnored private(set) var sessionID = UUID()
    // Switching a filter off also needs a new drawable. Distinguish a
    // pending presentation from a confirmed, unfiltered picture.
    enum LUTPresentation: Equatable { case pending, displayed(UUID?) }
    private(set) var lut: LUTPresentation = .displayed(nil)
    var image: CIImage? { frame?.image }
    private(set) var presented = false
    // Only the histogram overlay subscribes to these lower-rate samples.
    var histogram: CameraHistogram?
    // The exposure panel remains useful when the histogram is switched off.
    var filmOffset: Float?
    @ObservationIgnored var frame: Frame? {
        didSet {
            if frame == nil && oldValue != nil {
                sessionID = UUID()
                presented = false
                lut = .displayed(nil)
                histogram = nil
                filmOffset = nil
                load = FinderLoad()
                transition = nil
                heldAspect = nil
            } else if frame?.lutID != oldValue?.lutID {
                // The surface discards older in-flight submissions on a new
                // session. A headless feed has no separate display queue.
                sessionID = UUID()
                lut = present == nil ? .displayed(frame?.lutID) : .pending
            }
            present?(frame, sessionID)
        }
    }
    @ObservationIgnored private var load = FinderLoad()
    @ObservationIgnored private(set) var transition: UUID?
    private(set) var heldAspect: PhotoAspect?

    func presentation(for session: UUID) -> (@Sendable () -> Void)? {
        let startup = presented ? nil : firstPresentation
        guard lut == .pending else { return startup }
        return { [weak self] in
            startup?()
            Task { @MainActor [weak self] in
                guard let self, session == self.sessionID, self.lut == .pending else { return }
                self.lut = .displayed(self.frame?.lutID)
            }
        }
    }

    // The outgoing crop cannot supply newly exposed pixels. Keep it in its
    // original gate until Metal presents the first common-field texture.
    func prepareSwitch(from aspect: PhotoAspect) {
        guard frame != nil else { return }
        if heldAspect == nil { heldAspect = aspect }
        transition = UUID()
    }

    func fieldPresented(_ id: UUID, reduceMotion: Bool) {
        guard transition == id, heldAspect != nil else { return }
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.24), completionCriteria: .removed) {
            heldAspect = nil
        } completion: { [weak self] in
            // An interrupted animation must not crop the next switch early.
            if self?.transition == id { self?.transition = nil }
        }
    }

    func limit(busy: Bool, queued: Int) -> FinderQuality {
        let limit = load.limit()
        guard busy else { return limit }
        return limit.limited(by: queued >= 3 ? .minimum : .reduced)
    }

    func rendered(in time: TimeInterval) {
        if !presented, frame != nil { presented = true }
        load.observe(duration: time, finder: true)
    }
}

/// A short message about something the camera changed on its own.
struct CameraNotice: Equatable, Identifiable {
    let id = UUID()
    let text: String
}

enum CameraLockState: Equatable {
    case off, settling
    case held(CameraLock)

    var held: CameraLock {
        if case .held(let lock) = self { return lock }
        return []
    }
}

@MainActor @Observable
final class FilmCameraModel {
    static func prewarmMetering(for stock: FilmStock?) {
        guard let stock else { return }
        // Give layout and the lens queue priority over this optional readback.
        // The shared actor caches successes only. The normal request retries
        // a failed warm-up and presents errors for the current film.
        Task.detached(priority: .utility) {
            _ = try? await CameraFilmReferences.shared.reference(for: stock)
        }
    }

    func prepareDisplay() async {
        let display = await NegativeMetalRenderer.finder(stock: preferences.simulatedStock)
        guard !Task.isCancelled else { return }
        guard let display else { previewFailed(); return }
        feed.display = display
    }

    let preferences: CameraPreferences
    let delivery: CameraDelivery
    let feed = CameraFeed()
    private let camera: any CameraHardware
    private let renderer = FinderRenderer()
    private(set) var setup: CameraSetup?
    private(set) var live = false
    private(set) var portrait = true
    // The hardware supplies quarter-turn degrees. A half turn changes the
    // comparison image even though its portrait/landscape layout stays put.
    private var angle: CGFloat = 90
    private(set) var error: String?
    private(set) var notice: CameraNotice?
    private(set) var shooting = false
    private(set) var returning = false
    private(set) var controls = CameraControls()
    var acceptsBias: Bool { controls.manual?.program != .manual }
    private var meteringCurve: FilmReciprocity {
        guard let stock = preferences.simulatedStock, preferences.compensateReciprocity else { return .linear }
        return FilmReciprocity(stock: stock)
    }
    // Hardware confirmation alone can still describe the last M exposure.
    // The automatic axis is deliberately absent: tracking a moving subject
    // must not keep disabling the shutter after the initial reading.
    private struct PriorityRequest: Equatable {
        let program: CameraManual.Program
        let target: CameraMeteringTarget
        let stock: FilmStock?
        let compensate: Bool
    }
    private var priorityRequest: PriorityRequest? {
        guard let manual = controls.manual, manual.program != .manual else { return nil }
        return PriorityRequest(program: manual.program, target: meteringTarget, stock: preferences.simulatedStock,
                               compensate: preferences.simulatedStock != nil && preferences.compensateReciprocity)
    }
    private struct PriorityMeter {
        var request: PriorityRequest?
        var steps = 0
        var ready = false
    }
    private var priorityMeter = PriorityMeter()
    private var priorityReady: Bool {
        guard let request = priorityRequest else { return true }
        return priorityMeter.ready && priorityMeter.request == request
    }
    private(set) var exposureLimit: Float?
    private var focusedSensorPoint: CGPoint?
    private var showingFocus = false
    private(set) var lock = CameraLockState.off
    /// What the sensor and lens report in Pro mode, next to the requested
    /// values in `controls`. Written only when a displayed digit changes.
    private(set) var applied: CameraMeter?
    /// Observable, unlike `sample`: a sheet opened before the first frame waits for it.
    private(set) var hasSample = false
    // Keep the user's choice separate from this connection's fallback.
    // A rejected format is retried on the next visit, not on every frame.
    private var sessionPreference: CameraSignal?
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var lastMeter = CameraMeter()
    @ObservationIgnored private var observer: (speed: Bool, value: CameraObserver)?
    @ObservationIgnored private var spectralLight = FilmIllumination.daylight
    @ObservationIgnored private var illuminantTime: TimeInterval?
    @ObservationIgnored private(set) var sample: CameraFrame?
    @ObservationIgnored var finderCovered = false {
        didSet { if !finderCovered { refreshLUT() } }
    }
    private var frameSize = CGSize.zero
    private(set) var sharedAspect: CGFloat?
    @ObservationIgnored private var requestedLens: String?
    @ObservationIgnored private var requestedZoom: CGFloat = 1
    @ObservationIgnored private var previous: (setup: CameraSetup, controls: CameraControls)?
    @ObservationIgnored private var isActive = false
    @ObservationIgnored private var focusTask: Task<Void, Never>?
    @ObservationIgnored private var referenceTask: Task<Void, Never>?
    @ObservationIgnored private var requestedStock: FilmStock?
    @ObservationIgnored private var configured = false
    @ObservationIgnored private var startTask: Task<Void, Never>?
    #if DEBUG
    @ObservationIgnored private var cameraRequestedAt: TimeInterval = 0
    #endif
    #if DEBUG && targetEnvironment(simulator)
    @ObservationIgnored private var orientationObserver: NSObjectProtocol?
    #endif
    @ObservationIgnored private var stopAfterCapture = false
    @ObservationIgnored private var restartAfterCapture = false
    @ObservationIgnored private var close: (() -> Void)?
    @ObservationIgnored private var noticeTask: Task<Void, Never>?
    @ObservationIgnored private var changedFrom: CameraSignal?
    @ObservationIgnored private var previewSeed = UInt32.random(in: .min ... .max)

    init(preferences: CameraPreferences, delivery: CameraDelivery, hardware: (any CameraHardware)? = nil) {
        self.preferences = preferences
        self.delivery = delivery
        #if DEBUG && targetEnvironment(simulator)
        if CameraFixtureLibrary.current != nil {
            let fixture = CameraFixture()
            camera = fixture
            // The interface stays in portrait on a phone. Turn the test
            // picture with the simulated device, as a sensor would.
            UIDevice.current.beginGeneratingDeviceOrientationNotifications()
            orientationObserver = NotificationCenter.default.addObserver(
                forName: UIDevice.orientationDidChangeNotification, object: nil, queue: .main
            ) { _ in
                MainActor.assumeIsolated {
                    switch UIDevice.current.orientation {
                    case .portrait: fixture.simulateRotation(landscape: false)
                    case .landscapeLeft: fixture.simulateRotation(landscape: true)
                    default: break
                    }
                }
            }
            return
        }
        #endif
        camera = hardware ?? StillCamera()
    }

    #if DEBUG && targetEnvironment(simulator)
    isolated deinit {
        if let orientationObserver {
            NotificationCenter.default.removeObserver(orientationObserver)
            UIDevice.current.endGeneratingDeviceOrientationNotifications()
        }
    }
    #endif

    var position: RollPosition { delivery.position(for: preferences.look) }
    var authorized: Bool { camera.authorized }
    var finderAspect: PhotoAspect { feed.heldAspect ?? preferences.aspect }
    var finderRotation: CGFloat { setup?.lens.front == true ? -angle : angle }

    /// The quarter turn from a portrait interface to the photo's upright.
    /// A preview fixed to the phone is the portrait projection, so the
    /// difference is what the picture and the symbols turn by.
    var turn: CGFloat {
        let portrait: CGFloat = setup?.lens.front == true ? -90 : 90
        let quarters = Int(((portrait - finderRotation) / 90).rounded())
        return [0, 90, 180, -90][(quarters % 4 + 4) % 4]
    }

    func selectStock(_ stock: FilmStock) {
        guard !shooting else { return }
        preferences.stock = stock
        prepareMetering()
    }

    func selectLook(_ look: CameraLook) throws {
        guard !shooting else { return }
        switch look {
        case .stock(let stock): selectStock(stock)
        case .lut(let id, _):
            guard id != preferences.luts.selected?.id else { return }
            guard let item = preferences.luts.items.first(where: { $0.id == id }) else { throw CameraLUT.Failure.format }
            try preferences.luts.select(item)
        }
    }

    /// A fast swipe may supersede a cold chart calculation. Never submit
    /// the previous stock's bias after a new choice or camera connection.
    private func prepareMetering() {
        guard isActive, !shooting else { return }
        guard let stock = preferences.simulatedStock else {
            // A LUT meters the camera scene directly. Cancel a pending film
            // chart and remove its hardware bias even when returning to Auto.
            requestedStock = nil
            referenceTask?.cancel()
            feed.filmOffset = nil
            if controls.film != nil {
                controls.film = nil
                if configured { camera.adjust(controls, at: nil) }
            }
            return
        }
        guard requestedStock != stock else { return }
        requestedStock = stock
        referenceTask?.cancel()
        guard controls.film?.stock != stock else { return }
        feed.filmOffset = nil
        let token = generation
        referenceTask = Task { [weak self] in
            do {
                let reference = try await CameraFilmReferences.shared.reference(for: stock)
                guard let self, !Task.isCancelled, token == generation, preferences.simulatedStock == stock else { return }
                controls.film = reference
                // If discovery is still running, the configured event sends
                // the complete set of controls once the new lens is ready.
                if configured { camera.adjust(controls, at: nil) }
            } catch {
                guard let self, !Task.isCancelled, token == generation, preferences.simulatedStock == stock else { return }
                previewFailed()
            }
        }
    }

    func selectAspect(_ aspect: PhotoAspect) {
        guard preferences.aspect != aspect else { return }
        feed.prepareSwitch(from: preferences.aspect)
        // The shutter always snapshots the latest selection, including while
        // the finder is waiting for the first frame of the transition.
        preferences.aspect = aspect
        refreshMetering()
        // Reuse the latest owned sample instead of waiting for the camera's
        // next delivery, which may be throttled to ten frames per second.
        if live, !finderCovered, let sample, let setup {
            renderFinder(sample, setup: setup)
        }
    }

    /// Reuse the owned frame for a filter change, including changes made
    /// under a sheet. Long sensor exposures need not delay the new look.
    func refreshLUT() {
        prepareMetering()
        guard live, !finderCovered, let sample, let setup,
              feed.frame?.lutID != preferences.luts.selected?.id else { return }
        renderFinder(sample, setup: setup)
    }

    var canShoot: Bool {
        live && isActive && setup != nil && sessionPreference == preferences.format && controls.film?.stock == preferences.simulatedStock
            && priorityReady && feed.lut == .displayed(preferences.luts.selected?.id)
            && lock != .settling && !shooting && !returning && delivery.canAccept
    }

    func start(confirmLaunch: (() -> Bool)? = nil) {
        guard !returning else { return }
        // A quick trip through the background can end before the shutter callback.
        // Don't stop a now-visible finder when that callback finally arrives.
        if shooting {
            if !isActive { restartAfterCapture = true }
            stopAfterCapture = false
            isActive = true
            return
        }
        guard !isActive else { return }
        isActive = true
        stopAfterCapture = false
        connect(lens: requestedLens, confirmLaunch: confirmLaunch)
    }

    func retry() {
        error = nil
        isActive = false
        start()
    }

    func stop() {
        isActive = false
        restartAfterCapture = false
        if shooting {
            // Finish the in-flight exposure, but don't request any more
            // preview renders when the scene has already left the foreground.
            stopAfterCapture = true
            return
        }
        startTask?.cancel()
        focusTask?.cancel()
        generation = UUID()
        camera.stop()
        feed.frame = nil
        clearSample()
        live = false
        focusedSensorPoint = nil
        lock = .off
    }

    private func clearSample() {
        resetPriority()
        referenceTask?.cancel()
        configured = false
        requestedStock = nil
        sample = nil
        observer = nil
        illuminantTime = nil
        hasSample = false
        applied = nil
    }

    private func show(_ text: String) {
        notice = CameraNotice(text: text)
        AccessibilityNotification.Announcement(text).post()
        noticeTask?.cancel()
        noticeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            if !Task.isCancelled { self?.notice = nil }
        }
    }

    func dismissNotice() {
        noticeTask?.cancel()
        notice = nil
    }

    func requestReturn(_ action: @escaping () -> Void) {
        guard !returning else { return }
        returning = true
        if shooting {
            close = action
        } else {
            stop()
            action()
        }
    }

    private func connect(lens: String?, startingAt fallback: CameraSignal? = nil, confirmLaunch: (() -> Bool)? = nil) {
        guard !shooting, isActive, !returning else { return }
        restartAfterCapture = false
        // A failed configuration has no setup event to identify its lens.
        // Retry the requested device, including on a cross-lens switch.
        requestedLens = lens
        sessionPreference = preferences.format
        let signals = (fallback ?? preferences.format).fallbacks
        focusTask?.cancel()
        generation = UUID()
        let token = generation
        error = nil
        focusedSensorPoint = nil
        lock = .off
        live = false
        feed.frame = nil
        clearSample()
        sharedAspect = nil
        startTask?.cancel()
        startTask = Task { [weak self, camera] in
            if let confirmLaunch {
                // Give a cold document or hand-off first refusal, but don't
                // wait for SwiftUI to lay out the entire window a second time.
                await Task.yield()
                guard !Task.isCancelled else { return }
                guard confirmLaunch() else { self?.isActive = false; return }
            }
            let granted = await camera.authorize()
            guard let self, token == self.generation, !Task.isCancelled else { return }
            guard granted else { self.error = "camera.denied"; return }
            #if DEBUG
            self.cameraRequestedAt = CACurrentMediaTime()
            #endif
            camera.start(lensID: lens, signals: signals) { [weak self] event in
                // Preserve the serial camera's order, especially a configure
                // immediately followed by a session startup failure.
                DispatchQueue.main.async { [weak self] in
                    // Settings remain available during startup, and another
                    // window can change them while this finder is live.
                    if let self, token == self.generation, self.sessionPreference != self.preferences.format {
                        self.applyPreferredFormat()
                    }
                    guard let self, token == self.generation else {
                        if case .frame(_, let release) = event { release(.normal) }
                        return
                    }
                    self.receive(event, token: token)
                }
            }
            // Overlap the film's neutral reference with camera configuration.
            self.prepareMetering()
        }
    }

    private func receive(_ event: CameraEvent, token: UUID) {
        switch event {
        case .configured(let configuration):
            configured = true
            #if DEBUG
            // Measure each successful connection separately. The actual drawable
            // callback excludes permission prompts and includes display latency.
            let start = cameraRequestedAt
            let configurationMS = (CACurrentMediaTime() - start) * 1000
            feed.firstPresentation = { [startPhoto = configuration.firstPresentation] in
                let firstFrameMS = (CACurrentMediaTime() - start) * 1000
                startPhoto?()
                let log = Logger(subsystem: "com.rasteaks.FFFilm", category: "CameraStartup")
                log.debug("configured_ms=\(configurationMS, privacy: .public) first_frame_ms=\(firstFrameMS, privacy: .public)")
            }
            #else
            feed.firstPresentation = configuration.firstPresentation
            #endif
            let restore = setup?.lens.id == configuration.lens.id
            setup = configuration
            requestedLens = configuration.lens.id
            if !restore {
                // Keep the exposure and glass across physical lenses. A focus
                // position is relative to one lens and cannot be transferred.
                var manual = controls.manual
                manual?.focus = nil
                controls = CameraControls(manual: manual, film: controls.film, bias: controls.bias, zoom: requestedZoom)
            }
            controls.lock = nil
            controls.metering = .smart(CameraMeteringTarget.center)
            controls.zoom = min(controls.zoom, configuration.maxZoom)
            controls.bias = min(configuration.bias.upperBound, max(configuration.bias.lowerBound, controls.bias))
            if let manual = controls.manual { controls.manual = bounded(manual, configuration) }
            camera.adjust(controls, at: nil)
            prepareMetering()
        case .rejected(let rejected):
            // A failed startup can still leave a usable still format on this lens.
            guard let next = rejected.fallbacks.dropFirst().first else {
                receive(.failed(rejected.isRAW ? "camera.formatUnavailable" : "negative.error.camera"), token: token)
                return
            }
            changedFrom = rejected
            connect(lens: requestedLens, startingAt: next)
        case .locked(let request, let held):
            guard controls.lock == request else { return }
            if held.isEmpty {
                releaseLock()
                show(AppText.key("camera.lockFailed"))
            } else {
                lock = .held(held)
                AccessibilityNotification.Announcement(AppText.key(held.nameKey)).post()
            }
        case .interrupted:
            guard isActive, !returning else { return }
            live = false
            controls.lock = nil
            lock = .off
            focusedSensorPoint = nil
            clearSample()
            feed.frame = nil
            error = "camera.interrupted"
        case .interruptionEnded:
            guard isActive, !returning else { return }
            // Let an in-flight PhotoOutput delegate deliver its result before
            // replacing the session. Returning to a tool cancels this restart.
            if shooting { restartAfterCapture = true }
            else { connect(lens: requestedLens) }
        case .failed(let key):
            changedFrom = nil
            // A failed mode change must leave a way back to a working camera.
            if let previous, !live {
                self.previous = nil
                // Configuration can succeed before the first frame fails its
                // format check. Recover the old controls as well as the device.
                setup = previous.setup
                controls = previous.controls
                controls.lock = nil
                connect(lens: previous.setup.lens.id, startingAt: previous.setup.signal)
                show(AppText.key("camera.switchFailed"))
            } else {
                stop()
                error = key
            }
        case .frame(let frame, let release):
            guard isActive, let setup, frame.hardwareZoom == hardwareZoom else { release(.normal); return }
            let newGeometry = !live || frameSize != frame.image.extent.size || angle != frame.rotation
            if !live {
                live = true
                if let changedFrom, changedFrom != setup.signal {
                    show(String(format: AppText.key("camera.signalChanged"), AppText.key(setup.lens.nameKey), setup.signal.badge))
                }
                changedFrom = nil
                previous = nil
            }
            lastMeter = frame.meter
            let now = CACurrentMediaTime()
            let observation = FilmIllumination(kelvin: lastMeter.kelvin, duv: lastMeter.whitePoint?.duv)
            if let illuminantTime {
                spectralLight.follow(observation, elapsed: now - illuminantTime)
            } else {
                spectralLight = observation
            }
            illuminantTime = now
            sample = frame
            // Preferences may also change in a second window. Keep the shot
            // being captured on its original stock until it has been handed off.
            if requestedStock != preferences.simulatedStock { prepareMetering() }
            if controls.manual == nil, let film = controls.film, film.stock == preferences.simulatedStock {
                let offset = (film.offset(at: frame.meter.kelvin, duv: frame.meter.whitePoint?.duv ?? 0) * 100).rounded() / 100
                if feed.filmOffset != offset { feed.filmOffset = offset }
            }
            if !hasSample { hasSample = true }
            if controls.manual != nil {
                if applied?.reads(like: frame.meter) != true { applied = frame.meter }
            } else if applied != nil { applied = nil }
            if frameSize != frame.image.extent.size { frameSize = frame.image.extent.size }
            if angle != frame.rotation { angle = frame.rotation }
            let isPortrait = frameSize.height == frameSize.width
                ? (angle == 90 || angle == 270) : frameSize.height > frameSize.width
            if portrait != isPortrait { portrait = isPortrait }
            let videoRatio = max(frameSize.width, frameSize.height) / min(frameSize.width, frameSize.height)
            let sensor = setup.dimensions
            let stillRatio = CGFloat(max(sensor.width, sensor.height)) / CGFloat(max(1, min(sensor.width, sensor.height)))
            let common = max(videoRatio, stillRatio)
            if sharedAspect != common { sharedAspect = common }
            if newGeometry { refreshMetering() }
            // The large sheet needs a current sample and orientation for
            // comparisons. It does not need a second moving print underneath.
            // Capture requests are independent of rendering this preview.
            guard !finderCovered else { release(nil); return }
            renderFinder(frame, setup: setup, release: release)
        }
    }

    private func renderFinder(_ frame: CameraFrame, setup: CameraSetup,
                              release: (@Sendable (FinderQuality?) -> Void)? = nil) {
        let token = generation
        let recipe = recipe(setup, preview: true)
        // Return only the renderer's own limit. Feeding the combined
        // value back to the camera would latch a temporary thermal drop.
        let load = feed.limit(busy: delivery.busy, queued: delivery.pending.count)
        let quality = frame.quality.limited(by: load)
        let transition = feed.transition
        // Develop the first picture before taking 2,304 extra sensor samples
        // or laying out the scale. A headless feed has no presentation callback.
        let canReadHistogram = feed.frame != nil && (feed.presented || feed.present == nil)
        let histogramSession = preferences.showHistogram && canReadHistogram ? token : nil
        if histogramSession == nil, feed.histogram != nil { feed.histogram = nil }
        // Reprinting a cached frame for a filter or crop is not a new meter sample.
        let confirmed = frame.confirmedManual == controls.manual && frame.metering == controls.metering
        let priority = release != nil && !shooting && confirmed ? priorityRequest : nil
        let manual = controls.manual
        let bias = controls.bias
        Task { [weak self, renderer, recipe, quality, film = controls.film] in
            defer { release?(load) }
            do {
                let output = try await renderer.make(frame, recipe: recipe, quality: quality,
                                                     fullField: transition != nil, histogramSession: histogramSession,
                                                     film: film, priority: priority?.target)
                guard let self, self.live, self.isActive, !self.finderCovered, token == self.generation,
                      transition == self.feed.transition,
                      recipe.aspect == self.preferences.aspect, recipe.stock == self.preferences.stock,
                      recipe.portrait == self.portrait, recipe.pro == self.pro, recipe.tint == self.preferences.tint,
                      recipe.filmExposure == nil || manual == self.controls.manual,
                      recipe.lut?.id == self.preferences.luts.selected?.id,
                      frame.hardwareZoom == self.hardwareZoom, recipe.cropZoom == self.cropZoom,
                      recipe.seed == self.previewSeed else { return }
                self.feed.frame = CameraFeed.Frame(image: output.image, transition: transition,
                                                   histogram: self.preferences.showHistogram ? output.histogram : nil,
                                                   sharedAspect: recipe.sharedAspect, lutID: recipe.lut?.id,
                                                   spectralLight: recipe.spectralLight, lightField: recipe.lightField,
                                                   fieldRotation: frame.rotation, hardwareZoom: frame.hardwareZoom)
                if let priority, let reading = output.reading, reading.offset.isFinite, let exposure = recipe.filmExposure,
                   !self.shooting, self.controls.bias == bias,
                   self.controls.manual == frame.confirmedManual, priority == self.priorityRequest {
                    self.followMeter(reading, for: priority, measured: frame.meter, exposure: exposure, setup: setup)
                }
            } catch {
                guard let self, token == self.generation else { return }
                self.previewFailed()
            }
        }
    }

    private var pro: PhotoRecipe.Pro? {
        guard let manual = controls.manual else { return nil }
        return PhotoRecipe.Pro(filter: manual.filter, autoCorrectScan: preferences.autoCorrectScan, nd: manual.nd)
    }

    private var cropZoom: CGFloat { setup?.cropsInRenderer == true ? controls.zoom : 1 }
    private var hardwareZoom: CGFloat { setup?.cropsInRenderer == false ? controls.zoom : 1 }

    /// The finder shows a selfie mirrored, whatever the saved photo does.
    private func recipe(_ setup: CameraSetup, preview: Bool, comparingStocks: Bool = false) -> PhotoRecipe {
        // The finder is always colour-managed SDR. Only a shutter exposure
        // carries the selected RAW signal and its unclipped highlights.
        var recipe = preferences.recipe(portrait: portrait, front: setup.lens.front,
                                        signal: preview ? .photo : setup.signal, kelvin: lastMeter.kelvin, seed: previewSeed)
        if preview { recipe.mirror = setup.lens.front }
        recipe.whitePoint = lastMeter.whitePoint
        recipe.pro = pro
        recipe.filmExposure = controls.manual?.filmExposure(meter: lastMeter, setup: setup, stock: recipe.simulatedStock)
        recipe.sharedAspect = sharedAspect
        recipe.cropZoom = cropZoom
        // The first DNG verifies the actual decoder and capture dimensions.
        // Start on the same general observer in both preview and output.
        let speed = setup.signal == .bayerRAW || (controls.manual != nil && setup.seconds != nil) || lock.held.contains(.exposure)
        if let observer, observer.speed == speed { recipe.observer = observer.value }
        // Keep the scene estimate for comparing built-in films, but do not
        // prepare or journal a film illumination map for a standalone LUT.
        if recipe.sceneLUT != nil && !comparingStocks {
            recipe.observer = nil
            recipe.spectralLight = nil
            recipe.lightField = nil
            return recipe
        }
        // Freeze the latest rendered estimate at the shutter. The RAW
        // decoder and the next AWB reading must not choose a new prior.
        recipe.spectralLight = preview ? spectralLight : (feed.frame?.spectralLight ?? spectralLight)
        if let sample, sample.hardwareZoom == hardwareZoom {
            // A pending turn or framing change must not reuse a map in
            // different coordinates. Register from the actual finder gate.
            let current = sample.lightField.framed(size: sample.image.extent.size, recipe: recipe,
                                                   previewCorrection: sample.previewCorrection)
            if !preview, let shown = feed.frame, shown.fieldRotation == sample.rotation,
               shown.hardwareZoom == sample.hardwareZoom,
               let previous = shown.lightField, previous.window == current.window,
               previous.guideEV == current.guideEV, !current.pixels.isEmpty {
                recipe.lightField = previous
            } else {
                recipe.lightField = current
            }
        }
        return recipe
    }

    /// Changes whenever the stock comparisons need another picture or crop.
    struct Comparison: Hashable {
        var lens: String?
        var signal = CameraSignal.photo
        var ready = false
        let aspect: PhotoAspect
        let portrait: Bool
        let rotation: CGFloat
        var zoom: CGFloat = 1
        var pro: PhotoRecipe.Pro?
        var tint: Int = 0
        var customLooks: [CameraLook] = []
        var priority: CameraManual.Program?
    }

    var comparison: Comparison {
        Comparison(lens: setup?.lens.id, signal: setup?.signal ?? .photo, ready: hasSample,
                   aspect: preferences.aspect, portrait: portrait, rotation: angle, zoom: controls.zoom, pro: pro,
                   tint: preferences.tint, customLooks: preferences.luts.available.map(\.look), priority: controls.manual?.program)
    }

    /// One finder frame with its framing, so a moving subject cannot bias the comparison.
    func comparisonSample() -> (image: CIImage, recipe: PhotoRecipe)? {
        guard let sample, let setup else { return nil }
        return (sample.image, recipe(setup, preview: true, comparingStocks: true))
    }

    func previewFailed() {
        stop()
        error = "negative.error.render"
    }

    var canToggleMacro: Bool {
        guard let setup else { return false }
        return controls.manual == nil ? setup.automatic != nil : setup.macroLens != nil
    }

    var macroActive: Bool {
        guard let setup else { return false }
        return controls.manual == nil ? setup.lens.automatic : setup.lens.supportsMacro
    }

    func toggleMacro() {
        guard live, !shooting, let setup, canToggleMacro else { return }
        let magnification = max(1, setup.lens.factor * controls.zoom)
        let macro = controls.manual == nil ? setup.automatic : setup.macroLens
        let destination = macroActive ? setup.coveringLens(Double(magnification)) : macro
        guard let destination else { return }
        select(destination, zoom: magnification / destination.factor)
    }

    /// The current lens only moves to the zoom. Another lens starts there.
    func select(_ lens: CameraLens, zoom: CGFloat = 1) {
        guard live, !shooting, let setup else { return }
        // Virtual multi-camera devices do not support custom ISO/shutter.
        // Resolve a macro request to the physical camera without leaving Pro.
        if lens.automatic, controls.manual != nil {
            guard let macro = setup.macroLens else { return }
            select(macro, zoom: zoom / macro.factor)
            return
        }
        guard setup.lens.id != lens.id else { setZoom(zoom); return }
        switchLens(from: setup, to: lens, zoom: zoom, manual: controls.manual)
    }

    private func switchLens(from setup: CameraSetup, to lens: CameraLens, zoom: CGFloat, manual: CameraManual?) {
        requestedZoom = zoom
        previous = (setup, controls)
        changedFrom = setup.signal
        // Save the outgoing mode before changing it so a failed switch
        // restores the complete previous configuration.
        controls.manual = manual
        connect(lens: lens.id)
    }

    func switchSide() {
        guard let setup else { return }
        let options = setup.lenses.filter { $0.front != setup.lens.front && !$0.automatic }
        if let lens = options.first(where: { $0.nameKey == "negative.lens.wide" }) ?? options.first { select(lens) }
    }

    func unavailableReason(for signal: CameraSignal) -> String? {
        guard let setup, !setup.lens.signals.contains(signal) else { return nil }
        let lenses = setup.lenses.filter { $0.signals.contains(signal) }.map { AppText.key($0.nameKey) }
        if lenses.isEmpty { return AppText.key("camera.formatUnavailable") }
        let locale = AppLanguagePreference.shared.language.locale
        return String(format: AppText.key("camera.formatOtherLens"), lenses.formatted(.list(type: .or).locale(locale)))
    }

    /// Remembers the format for every lens and later visits. A lens without
    /// it uses the next one it offers, so only a different result reconnects.
    func selectFormat(_ format: CameraSignal) {
        guard CameraSignal.automatic.contains(format) else { return }
        preferences.format = format
        // A pending launch will pick up the latest choice at its next event.
        if live { applyPreferredFormat() }
    }

    private func applyPreferredFormat() {
        // A shutter keeps its session and recipe until the photo is handed off.
        guard isActive, !returning, !shooting, error == nil else { return }
        if live, let setup {
            let format = preferences.format
            if format.fallbacks.first(where: setup.lens.signals.contains) == setup.signal {
                sessionPreference = format
                return
            }
            previous = (setup, controls)
        }
        connect(lens: requestedLens)
    }

    private func manualSettings(from meter: CameraMeter, setup: CameraSetup) -> CameraManual {
        bounded(CameraManual(iso: meter.iso, seconds: meter.seconds), setup)
    }

    private func bounded(_ manual: CameraManual, _ setup: CameraSetup) -> CameraManual {
        var value = manual
        if setup.iso == nil || setup.seconds == nil { value.program = .manual }
        if let iso = setup.iso { value.iso = min(iso.upperBound, max(iso.lowerBound, value.iso)) }
        if let range = value.program == .manual ? setup.seconds : setup.filmTimes {
            value.seconds = min(range.upperBound, max(range.lowerBound, value.seconds))
        }
        value.aperture = value.program == .manual ? setup.apertures.lowerBound
            : min(setup.apertures.upperBound, max(setup.apertures.lowerBound, value.aperture))
        value.focus = setup.manualFocus ? value.focus.map { min(1, max(0, $0)) } : nil
        return value
    }

    func setManual(_ enabled: Bool) {
        guard live, let setup, !shooting, enabled != (controls.manual != nil) else { return }
        let manual = enabled ? manualSettings(from: lastMeter, setup: setup) : nil
        resetPriority()
        // Keep the framing and close-focus selection when the exposure mode
        // changes. An automatic lens's 1× is already relative to the wide lens.
        if enabled, setup.lens.automatic {
            guard let physical = setup.macroLens ?? setup.coveringLens(1) else { return }
            switchLens(from: setup, to: physical, zoom: controls.zoom / physical.factor, manual: manual)
            return
        }
        if !enabled, setup.lens.supportsMacro, let automatic = setup.automatic,
           setup.lens.factor * controls.zoom >= 1 {
            switchLens(from: setup, to: automatic, zoom: setup.lens.factor * controls.zoom, manual: nil)
            return
        }
        controls.manual = manual
        releaseLock()
    }

    func setMeter(_ change: (inout CameraManual) -> Void) {
        guard live, !shooting, let previous = controls.manual, let setup else { return }
        var manual = previous
        change(&manual)
        if previous.program != .manual, manual.program == .manual {
            // Returning to M removes the simulated iris. Start from its real
            // sensor duration so the switch does not blow out the next frame.
            manual.seconds = previous.sensorTime(native: setup.apertures.lowerBound)
        }
        manual = bounded(manual, setup)
        if previous.program == manual.program, manual.program != .manual,
           manual.iso != previous.iso || manual.seconds != previous.seconds || manual.aperture != previous.aperture
            || manual.filterLoss != previous.filterLoss {
            // Apply the reciprocal change immediately, even if the shutter
            // follows the dial before the next metered frame arrives.
            let curve = meteringCurve
            let target = previous.exposure(curve) * exp2(manual.filterLoss - previous.filterLoss)
            manual.match(target, curve: curve, on: setup)
        }
        if manual.program != previous.program { resetPriority() }
        controls.manual = manual
        if manual.focus != nil {
            showingFocus = false
            if !canAimMeter { focusedSensorPoint = nil }
        }
        controls.metering = deviceMetering
        camera.adjust(controls, at: nil)
    }

    func setBias(_ bias: Float) {
        guard !shooting, let setup, acceptsBias else { return }
        let previous = controls.bias
        controls.bias = min(setup.bias.upperBound, max(setup.bias.lowerBound, bias))
        if var manual = controls.manual {
            let curve = meteringCurve
            manual.match(manual.exposure(curve) * exp2(Double(controls.bias - previous)), curve: curve, on: setup)
            controls.manual = manual
        }
        camera.adjust(controls, at: nil)
    }

    private func resetPriority() {
        priorityMeter = PriorityMeter()
        exposureLimit = nil
    }

    /// Positive error is overexposure. The print always includes film failure.
    /// With compensation off only the meter ignores this loss.
    private func followMeter(_ reading: FinderRenderer.Reading, for request: PriorityRequest,
                             measured: CameraMeter, exposure: FilmExposure, setup: CameraSetup) {
        guard var manual = controls.manual, manual.program != .manual else { return }
        let ignored = request.compensate ? 0 : Float(exposure.reciprocityLoss)
        let error = reading.offset - controls.bias + ignored
        if priorityMeter.request != request { priorityMeter = PriorityMeter(request: request) }
        // Channel clipping gives only a lower bound on incident light. Keep
        // the reciprocal dial setting when more light cannot be measured,
        // but still allow a bright patch to drive the exposure back down.
        var residual = error
        if abs(error) > 0.08, !(reading.saturated && error < 0) {
            let curve = meteringCurve
            let actual = Double(measured.iso) * curve.effective(exposure.seconds) / (manual.aperture * manual.aperture)
            let target = actual * exp2(-Double(error))
            manual.match(target, curve: curve, on: setup)
            residual = Float(log2(manual.exposure(curve) / target))
            // Solve the first usable reading directly. Dampen subsequent
            // changes and back away from clipped highlights in bounded steps.
            if priorityMeter.ready || priorityMeter.steps > 0 || reading.saturated {
                let step = min(1.5, max(-1.5, -Double(error) * 0.8))
                manual.match(actual * exp2(step), curve: curve, on: setup)
            }
        }
        let limit = abs(residual) > 0.08 ? (residual * 10).rounded() / 10 : nil
        if exposureLimit != limit { exposureLimit = limit }
        // As in Auto, allow five initial corrections plus a confirmed frame
        // so the shutter remains usable on a moving scene.
        guard manual != controls.manual, priorityMeter.ready || priorityMeter.steps < 5 else {
            if !priorityMeter.ready { priorityMeter.ready = true }
            return
        }
        if !priorityMeter.ready { priorityMeter.steps += 1 }
        controls.manual = manual
        camera.adjust(controls, at: nil)
    }

    func selectMetering(_ mode: CameraMeteringMode) {
        guard live, !shooting, lock == .off, preferences.metering != mode else { return }
        preferences.metering = mode
        refreshMetering()
    }

    func manualMeterReading() async throws -> Float? {
        guard live, controls.manual != nil, let setup, let sample else { return nil }
        switch meteringTarget {
        case .smart:
            return sample.systemExposureOffset.isFinite ? sample.systemExposureOffset : nil
        case .region(let region):
            return try await renderer.regionalReading(sample, region: region, recipe: recipe(setup, preview: true))?.offset
        }
    }

    func setZoom(_ zoom: CGFloat) {
        guard !shooting, let setup else { return }
        let bounded = min(setup.maxZoom, max(1, zoom))
        guard bounded != controls.zoom else { return }
        controls.zoom = bounded
        if !setup.cropsInRenderer {
            // The displayed frame can stay on screen. Until a buffer for
            // this field of view arrives, the shutter uses the global prior.
            sample = nil
            hasSample = false
        }
        if lock == .off { controls.metering = deviceMetering }
        camera.adjust(controls, at: nil)
    }

    private var focusCrop: CGRect {
        finderAspect.crop(in: frameSize, portrait: portrait, sharedAspect: sharedAspect, zoom: cropZoom)
    }

    /// The AF mark times out, but subsequent changes to the metering area
    /// must still follow the last tap while it is inside the composition.
    var focusPoint: CGPoint? { showingFocus ? subjectPoint : nil }

    private var subjectPoint: CGPoint? { subjectPoint(in: focusCrop) }

    private func subjectPoint(in crop: CGRect) -> CGPoint? {
        guard let setup, let focusedSensorPoint,
              let oriented = NegativeFocusCoordinates.sensorPoint(focusedSensorPoint, rotation: 360 - angle) else {
            return nil
        }
        let x = ((oriented.x - 0.5) * hardwareZoom + 0.5) * frameSize.width
        let y = ((oriented.y - 0.5) * hardwareZoom + 0.5) * frameSize.height
        // CI crop origins are bottom-left. View and sensor points use top-left.
        let u = (x - crop.minX) / crop.width
        let v = (y - (frameSize.height - crop.maxY)) / crop.height
        guard (0...1).contains(u), (0...1).contains(v) else { return nil }
        return CGPoint(x: setup.lens.front ? 1 - u : u, y: v)
    }

    /// Only the two small areas need a persistent aiming guide. The lock
    /// indicator takes its place while the exposure is held.
    var meteringGuide: CGRect? {
        let mode = preferences.metering
        guard live, lock == .off, mode == .spot || mode == .partial else { return nil }
        return mode.region(in: CGRect(x: 0, y: 0, width: 1, height: 1), at: subjectPoint ?? CameraMeteringTarget.center)
    }

    private func refreshMetering() {
        guard live, lock == .off else { return }
        let target = deviceMetering
        guard controls.metering != target else { return }
        controls.metering = target
        camera.adjust(controls, at: nil)
    }

    // In Av/Tv only Smart reads the device's offset. Regional metering
    // samples the chosen rectangle directly. M never meters a tap into a
    // custom exposure command.
    private var deviceMetering: CameraMeteringTarget {
        guard let manual = controls.manual else { return meteringTarget }
        if manual.program != .manual, case .smart(let point) = meteringTarget { return .smart(point) }
        return .smart(CameraMeteringTarget.center)
    }

    private var meteringTarget: CameraMeteringTarget {
        let center = CameraMeteringTarget.center
        guard let setup, frameSize.width > 0 else { return .smart(center) }
        let crop = preferences.aspect.crop(in: frameSize, portrait: portrait, sharedAspect: sharedAspect, zoom: cropZoom)
        func sensor(_ point: CGPoint) -> CGPoint {
            Self.focusCoordinates(point, front: setup.lens.front, crop: crop, size: frameSize, angle: angle) ?? center
        }
        let aim = subjectPoint(in: crop).map(sensor)
        let point = aim ?? center
        // Map both corners through the same rotation and mirror as AF. The
        // order reverses for some orientations, so standardize before use.
        let start = sensor(.zero)
        let end = sensor(CGPoint(x: 1, y: 1))
        let field = CGRect(x: start.x, y: start.y, width: end.x - start.x, height: end.y - start.y).standardized
        var mode = preferences.metering
        if mode == .smart, !setup.supportsExposurePoint, aim != nil, controls.manual != nil, acceptsBias {
            // A lens with no native point cannot retarget its system meter.
            // A deliberate tap still controls the automatic exposure axis.
            mode = .partial
        }
        guard let region = mode.region(in: field, at: point) else { return .smart(point) }
        return .region(region)
    }

    var canAimMeter: Bool {
        controls.manual != nil && (preferences.metering.hasMovableRegion || (acceptsBias && preferences.metering == .smart))
    }

    /// 'point' is normalized to the image, not the enclosing view or film edge.
    /// The lock uses the current metering pattern, even when AF is off centre.
    func focus(_ point: CGPoint, lock wanted: Bool) {
        guard let setup, live, !shooting, frameSize.width > 0 else { return }
        if wanted && controls.manual != nil { return }
        let locks = wanted && !setup.locks.isEmpty
        let canFocus = controls.manual?.focus == nil && setup.focusPoint
        guard locks || canFocus || canAimMeter else {
            if wanted { show(AppText.key("camera.lockUnavailable")) }
            return
        }
        let point = CGPoint(x: min(1, max(0, point.x)), y: min(1, max(0, point.y)))
        guard let sensor = Self.focusCoordinates(point, front: setup.lens.front, crop: focusCrop,
                                                 size: frameSize, angle: angle) else { return }
        // The software crop is already undone. For hardware zoom, retain a
        // point relative to the unzoomed lens as well as the device request.
        focusedSensorPoint = CGPoint(x: (sensor.x - 0.5) / hardwareZoom + 0.5,
                                     y: (sensor.y - 0.5) / hardwareZoom + 0.5)
        // With manual focus, a tap moves the meter only. No lens command.
        guard locks || canFocus else {
            showingFocus = false
            refreshMetering()
            return
        }
        showingFocus = true
        controls.metering = deviceMetering
        controls.lock = locks ? UUID() : nil
        lock = locks ? .settling : .off
        camera.adjust(controls, at: setup.focusPoint ? sensor : nil)
        if wanted && !locks { show(AppText.key("camera.lockUnavailable")) }
        focusTask?.cancel()
        guard !locks else { return }
        focusTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1200))
            if !Task.isCancelled { self?.showingFocus = false }
        }
    }

    var canLock: Bool { live && !shooting && controls.manual == nil && setup?.locks.isEmpty == false }

    func toggleLock() {
        guard canLock else { return }
        if lock == .off { focus(subjectPoint ?? CameraMeteringTarget.center, lock: true) }
        else { releaseLock() }
    }

    private func releaseLock() {
        focusTask?.cancel()
        controls.lock = nil
        lock = .off
        focusedSensorPoint = nil
        controls.metering = deviceMetering
        camera.adjust(controls, at: nil)
    }

    static func focusCoordinates(_ point: CGPoint, front: Bool, crop: CGRect, size: CGSize, angle: CGFloat) -> CGPoint? {
        let x = (crop.minX + (front ? 1 - point.x : point.x) * crop.width) / size.width
        let y = (size.height - crop.maxY + point.y * crop.height) / size.height
        return NegativeFocusCoordinates.sensorPoint(CGPoint(x: x, y: y), rotation: angle)
    }

    func takePhoto() {
        guard canShoot, let setup, delivery.beginCapture() else { return }
        #if DEBUG
        let pressed = CACurrentMediaTime()
        #endif
        shooting = true
        let date = Date()
        let recipe = recipe(setup, preview: false)
        // Snapshot before the asynchronous disk check. The camera may rotate
        // or another window may change preferences before the callback.
        Task { [self, recipe, angle, manual = controls.manual, session = generation] in
            defer {
                shooting = false
                if stopAfterCapture || returning {
                    stop()
                    let action = close
                    close = nil
                    action?()
                } else if restartAfterCapture {
                    connect(lens: requestedLens)
                } else if sessionPreference != preferences.format {
                    applyPreferredFormat()
                }
            }
            guard await delivery.hasRoom(width: Int(setup.dimensions.width), height: Int(setup.dimensions.height),
                                         recipe: recipe) else {
                delivery.releaseCapture()
                delivery.captureWarning = "camera.stagingFailed"
                return
            }
            guard live else {
                delivery.releaseCapture()
                delivery.captureWarning = "camera.captureFailed"
                return
            }
            let result: Result<CameraCapture, CameraPhotoError> = await withCheckedContinuation { continuation in
                camera.capture(rotation: angle) { continuation.resume(returning: $0) }
            }
            guard case .success(let capture) = result else {
                delivery.releaseCapture()
                delivery.captureWarning = "camera.captureFailed"
                return
            }
            #if DEBUG
            let acquired = CACurrentMediaTime()
            #endif
            previewSeed = .random(in: .min ... .max)
            var measured = recipe
            measured.whiteBalanceKelvin = capture.meter.kelvin
            measured.whitePoint = capture.meter.whitePoint
            measured.filmExposure = manual?.filmExposure(meter: capture.meter, setup: setup, stock: measured.simulatedStock)
            do {
                let shot = try await delivery.accept(capture.data, recipe: measured, date: date) { [self, measured] in
                    let reference = await FilmPhotoRenderer.captureReference(capture, recipe: measured, observers: setup.observers)
                    if generation == session { observer = reference.observer.map { (capture.speedPriority, $0) } }
                    return reference
                }
                #if DEBUG
                let captureMS = (acquired - pressed) * 1000
                let stagingMS = (CACurrentMediaTime() - acquired) * 1000
                let log = Logger(subsystem: "com.rasteaks.FFFilm", category: "CameraCapture")
                log.debug("capture_ms=\(captureMS, privacy: .public) staging_ms=\(stagingMS, privacy: .public)")
                #endif
                if shot.position.frame == RollPosition.length {
                    show(String(format: AppText.key("camera.rollFinished"), shot.recipe.look.name,
                                shot.position.roll, shot.position.roll + 1))
                }
            } catch CameraPhotoError.storage {
                // The app-level delivery queue owns the in-memory copy and
                // reports the storage problem until the original is durable.
            } catch {
                delivery.captureWarning = "camera.captureFailed"
            }
        }
    }
}
#endif
