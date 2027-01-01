#if os(iOS)
@preconcurrency import AVFoundation
import CoreImage
import CoreMedia
import CoreVideo
import QuartzCore
import simd

nonisolated struct CameraLens: Identifiable, Equatable, Sendable {
    let id: String
    let nameKey: String
    let front: Bool
    /// Rear virtual cameras can switch only among their advertised physical devices.
    var constituentIDs: Set<String> = []
    var automatic: Bool { !constituentIDs.isEmpty }
    var signals: [CameraSignal] = [.photo]
    /// Magnification relative to the main camera, as the system camera labels it.
    var factor: CGFloat = 1
    /// Zoom at which the middle of a denser sensor still supplies every pixel.
    var cropZoom: CGFloat?
    /// 35 mm equivalent, where the system publishes it.
    var focalLength: Float?
    /// Only the focusing rear ultra-wide can provide close focus without
    /// handing exposure and constituent switching back to a virtual device.
    var supportsMacro = false
}

/// One position on the lens switch: a lens, or the full-resolution crop inside it.
nonisolated struct LensStop: Identifiable, Equatable, Sendable {
    let lens: CameraLens
    var zoom: CGFloat = 1
    var id: String { "\(lens.id)@\(zoom)" }
    var magnification: CGFloat { lens.factor * zoom }
}

/// What the device holds, not what was asked for. A fixed-focus front camera
/// can lock exposure only.
nonisolated struct CameraLock: OptionSet, Hashable, Sendable {
    let rawValue: Int
    static let focus = CameraLock(rawValue: 1)
    static let exposure = CameraLock(rawValue: 2)
}

nonisolated struct CameraMeter: Equatable, Sendable {
    var iso: Float = 100
    var seconds: Double = 1 / 125
    var focus: Float = 0.6
    var kelvin: Float = 5200
    var whitePoint: CameraWhitePoint?
    var aperture: Float = 1.8

    /// Metered settings, before any simulated lens filters. All comparisons
    /// use readback from the same frame, including the physical f-number.
    var ev100: Float? {
        guard aperture > 0, iso > 0, seconds > 0 else { return nil }
        let value = Float(log2(100 * Double(aperture * aperture) / (Double(iso) * seconds)))
        return value.isFinite ? value : nil
    }
}

/// Pro controls never write the measured illuminant back to the device.
/// A nil focus keeps autofocus independent of the locked exposure.
nonisolated struct CameraManual: Equatable, Sendable {
    enum Program: String, CaseIterable, Sendable {
        case manual = "M", aperture = "Av", shutter = "Tv"
    }

    var iso: Float
    var seconds: Double
    var focus: Float?
    var filter: FilmFilter = .clear
    var nd: FilmND = .clear
    var program: Program = .manual
    var aperture: Double = 1.8

    var filterLoss: Double { filter.stopLoss + Double(nd.rawValue) }
}

/// Each dial has its own completion stream. An older focus completion cannot
/// release a newer focus request or acknowledge a pending exposure change.
nonisolated struct CameraAdjustments {
    enum Setting: Hashable { case exposure, bias, focus }
    private var pending: [Setting: UUID] = [:]
    private var earliest = CMTime.invalid
    private(set) var needsFrame = false

    mutating func begin(_ setting: Setting) -> UUID {
        let id = UUID()
        pending[setting] = id
        needsFrame = true
        return id
    }

    mutating func applied(_ setting: Setting, id: UUID, time: CMTime) {
        guard pending[setting] == id else { return }
        pending[setting] = nil
        if time.isNumeric && (!earliest.isNumeric || time > earliest) { earliest = time }
    }

    mutating func observe(deviceTime: CMTime) {
        guard needsFrame, pending.isEmpty else { return }
        if earliest.isNumeric && (!deviceTime.isNumeric || deviceTime < earliest) { return }
        earliest = .invalid
        needsFrame = false
    }
}

nonisolated struct CameraControls: Equatable, Sendable {
    var manual: CameraManual?
    var film: CameraFilmReference?
    // Only the value set by the user. Automatic corrections never rewrite it.
    var bias: Float = 0
    var metering = CameraMeteringTarget.smart(CameraMeteringTarget.center)
    /// One identifier per request, so a late result cannot confirm a newer one.
    var lock: UUID?
    var zoom: CGFloat = 1
}

/// Optional, validated sensor/decoder characterizations. A phone model
/// alone does not identify a lens, capture path or effective observer.
/// Only the immutable asset identifier and covered stocks enter a journal.
nonisolated struct CameraObserver: Equatable, Codable, Sendable {
    let id: UUID
    let stocks: [FilmStock]

    struct Context: Decodable, Equatable, Sendable {
        let model, lens, system, decoder: String
        let front, speed: Bool
        let signal: CameraSignal
        let width, height: Int

        func matches(_ filter: CIRAWFilter) -> Bool {
            let size = filter.nativeSize
            return decoder == filter.decoderVersion.rawValue && width == Int(max(size.width, size.height)) &&
                height == Int(min(size.width, size.height))
        }
    }

    struct Entry: Decodable, Sendable {
        let capture: Context
        let id: UUID
        let stocks: [FilmStock]
    }

    private struct Catalog: Decodable { let entries: [Entry] }

    static func profiles(device: AVCaptureDevice, signal: CameraSignal) -> [Entry] {
        guard signal.isRAW, !device.isVirtualDevice,
              let uri = Bundle.main.url(forResource: "FilmLayers_observers", withExtension: "plist"),
              let catalog = try? PropertyListDecoder().decode(Catalog.self, from: Data(contentsOf: uri)) else { return [] }
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let system = "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"
        return catalog.entries.filter { entry in
            let key = entry.capture
            return key.model == device.modelID && key.lens == device.deviceType.rawValue &&
                key.front == (device.position == .front) && key.signal == signal && key.system == system &&
                entry.stocks.allSatisfy {
                    Bundle.main.url(forResource: "FilmLayers_camera_\(entry.id.uuidString)_\($0.rawValue)",
                                    withExtension: "plist") != nil
                }
        }
    }
}

nonisolated struct CameraSetup: Sendable {
    let lenses: [CameraLens]
    let lens: CameraLens
    let signal: CameraSignal
    let p3: Bool
    let dimensions: CMVideoDimensions
    let iso: ClosedRange<Float>?
    let seconds: ClosedRange<Double>?
    let bias: ClosedRange<Float>
    let maxZoom: CGFloat
    let manualFocus: Bool
    let focusPoint: Bool
    let locks: CameraLock
    var lensAperture: Double?
    var supportsExposurePoint = true
    var firstPresentation: (@Sendable () -> Void)?
    var observers: [CameraObserver.Entry] = []

    static let simulatedOpening = 1.8

    // AVFoundation reports a read-only physical f-number. Never simulate a
    // wider opening than the lens. With no readback the whole scale is virtual.
    var apertures: ClosedRange<Double> {
        let open = lensAperture ?? Self.simulatedOpening
        return open...max(open, 22)
    }

    var filmTimes: ClosedRange<Double>? {
        seconds.map { $0.lowerBound...max($0.upperBound, 30) }
    }

    // Bayer requires 1× at the device. On a physical ProRAW lens, keeping
    // the whole sensor also avoids losing the high-resolution mode to zoom.
    var cropsInRenderer: Bool { signal == .bayerRAW || (signal == .proRAW && !lens.automatic) }

    /// The physical lenses facing the same way, widest first.
    var stops: [LensStop] {
        lenses.filter { $0.front == lens.front && !$0.automatic }.flatMap { lens in
            [LensStop(lens: lens)] + (lens.cropZoom.map { [LensStop(lens: lens, zoom: $0)] } ?? [])
        }
        .sorted { $0.magnification < $1.magnification }
    }

    /// The camera that changes lenses on its own, for macro and seamless zoom.
    var automatic: CameraLens? { lenses.first { $0.automatic && $0.front == lens.front } }

    var macroLens: CameraLens? { lenses.first { $0.supportsMacro && $0.front == lens.front } }

    /// Keep this virtual session only when both the lens and the requested
    /// magnification are available. Its 1× is relative to the main camera.
    func lens(for physical: CameraLens, at magnification: CGFloat) -> CameraLens {
        if lens.constituentIDs.contains(physical.id), (1...maxZoom).contains(magnification) { return lens }
        return physical
    }

    /// A digital crop must not light up a telephoto stop outside this session.
    func stop(at zoom: CGFloat) -> LensStop? {
        let magnification = lens.factor * zoom
        return stops.last { stop in
            stop.magnification <= magnification + 0.005 && lens(for: stop.lens, at: stop.magnification).id == lens.id
        }
    }
}

nonisolated struct CameraFrame: @unchecked Sendable {
    let image: CIImage
    let rotation: CGFloat
    let meter: CameraMeter
    let quality: FinderQuality
    // The CI graph already owns this buffer. Sample the unrotated Y plane
    // directly so the exposure meter never needs to read the display back.
    let sensor: CVPixelBuffer
    let previewCorrection: Float
    let systemExposureOffset: Float
    // Snapshot the exact response used by this frame, even if a previous
    // shot finishes calibration before its histogram is computed.
    var response: CameraPreviewResponse = .identity
    var turn: CameraPreviewExposure.Turn?
    // A later dial command may already be queued by the time this frame
    // reaches the finder. Only feed back light from a confirmed command.
    var confirmedManual: CameraManual?
    // These describe the buffer on the serial capture queue. A dial or a
    // tap can change the requested framing before the main actor sees it.
    var hardwareZoom: CGFloat = 1
    var metering: CameraMeteringTarget = .smart(CameraMeteringTarget.center)
    // Sampled from the unmirrored video before exposure correction or film.
    var lightField: FilmLightField = .uniform
}

nonisolated enum CameraEvent: Sendable {
    case configured(CameraSetup)
    /// A nil render limit means a sheet covers the finder. Even a minimum
    /// quality visible finder should still receive fresh motion samples.
    case frame(CameraFrame, @Sendable (FinderQuality?) -> Void)
    /// Reported once focus and the selected metering area have settled.
    case locked(UUID, CameraLock)
    case rejected(CameraSignal)
    case interrupted, interruptionEnded
    case failed(String)
}

nonisolated struct CameraCapture: Sendable {
    typealias Reference = (exposure: CameraExposureReference?, observer: CameraObserver?)

    let data: Data
    let meter: CameraMeter
    // RAW registration needs the original video samples, not last shot's
    // inverse response. Never retain a pixel buffer in the photo journal.
    var finder: CIImage?
    var previewCorrection: Float = 0
    var response: CameraPreviewResponse = .identity
    var turn: CameraPreviewExposure.Turn?
    var speedPriority = false
    var workingToVideo = matrix_identity_float3x3
    var calibrated: (@Sendable (CameraPreviewResponse) -> Void)?
}

typealias CameraCaptureResult = @Sendable (Result<CameraCapture, CameraPhotoError>) -> Void
typealias CameraEventHandler = @Sendable (CameraEvent) -> Void

nonisolated protocol CameraHardware: Sendable {
    var authorized: Bool { get }
    func authorize() async -> Bool
    func start(lensID: String?, signals: [CameraSignal], events: @escaping CameraEventHandler)
    func adjust(_ values: CameraControls, at point: CGPoint?)
    func capture(rotation: CGFloat, completion: @escaping CameraCaptureResult)
    func stop()
}

/// ProRAW must be enabled before starting the session, but its pixel type
/// can only be checked after configuring the connected output.
nonisolated struct StillPhotoRequest {
    let signals: [CameraSignal]
    let supportsProRAW: Bool
    var enablesProRAW: Bool { signals.first == .proRAW && supportsProRAW }

    func resolve(_ formats: StillPhotoFormats, baseZoom: CGFloat) throws -> (signal: CameraSignal, menu: [CameraSignal]) {
        var menu = formats.signals.filter { $0 != .bayerRAW || baseZoom == 1 }
        guard let signal = signals.first(where: menu.contains),
              !enablesProRAW || signal == .proRAW else { throw CameraPhotoError.unavailable }
        // A disabled output doesn't list the ProRAW pixel type. Keep it in
        // the menu for explicit selection, never for this capture request.
        if !enablesProRAW && supportsProRAW { menu.insert(.proRAW, at: 0) }
        return (signal, menu)
    }
}

/// RAW support is a property of a connected photo output, not a video
/// format. Query again at the shutter because capture settings are validated
/// against the current output and invalid requests raise an exception.
nonisolated struct StillPhotoFormats {
    let rawTypes: [OSType]
    let jpeg: Bool

    var signals: [CameraSignal] {
        CameraSignal.automatic.filter { $0 == .photo ? jpeg : pixelFormat(for: $0) != nil }
    }

    private func pixelFormat(for signal: CameraSignal) -> OSType? {
        switch signal {
        case .proRAW: rawTypes.first(where: AVCapturePhotoOutput.isAppleProRAWPixelFormat)
        case .bayerRAW: rawTypes.first(where: AVCapturePhotoOutput.isBayerRAWPixelFormat)
        default: nil
        }
    }

    static func largest(_ dimensions: [CMVideoDimensions]) -> CMVideoDimensions? {
        dimensions.max { Int64($0.width) * Int64($0.height) < Int64($1.width) * Int64($1.height) }
    }

    func settings(for signal: CameraSignal, dimensions: CMVideoDimensions,
                  preserveExposure: Bool) -> AVCapturePhotoSettings? {
        let settings: AVCapturePhotoSettings
        if let type = pixelFormat(for: signal) {
            settings = AVCapturePhotoSettings(rawPixelFormatType: type)
        } else if signal == .photo && jpeg {
            settings = AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.jpeg])
        } else {
            return nil
        }
        settings.maxPhotoDimensions = dimensions
        // AVFoundation requires .speed for Bayer and to honour a custom
        // or locked exposure. Automatic exposure can use full-quality fusion.
        settings.photoQualityPrioritization = signal == .bayerRAW || preserveExposure ? .speed : .quality
        return settings
    }
}

/// A single serial owner reconfigures the real camera. Negative sampling / AE
/// calibration belongs to NegativeCamera and never shares this session.
nonisolated final class StillCamera: NSObject, CameraHardware, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let queue = DispatchQueue(label: "FFFilm.camera.capture", qos: .userInitiated)
    private let pool = NegativeCameraBufferPool(capacity: 5)
    private var captureSession: AVCaptureSession?
    private var device: AVCaptureDevice?
    private var photo: AVCapturePhotoOutput?
    private var rotation: AVCaptureDevice.RotationCoordinator?
    private var events: CameraEventHandler?
    private var controls = CameraControls()
    private var cadence = NegativeFrameCadence()
    private var delivering = false
    private var generation = UUID()
    private var observers: [NSObjectProtocol] = []
    private var shutter: StillDelegate?
    private var waitingShot: (id: UUID, angle: CGFloat, completion: CameraCaptureResult)?
    private var adjustments = CameraAdjustments()
    private var exposureMeter = CameraExposureMeter()
    private var requestedBias: Float = 0
    private var knownSignals: [String: [CameraSignal]] = [:]
    private var cropsInRenderer = false
    private var requestedDeviceZoom: CGFloat = 1
    private var signal = CameraSignal.photo
    private var firstFramePending = false
    private var deferredPhotoStart = false
    private var interrupted = false
    private var reducedUntil: CFTimeInterval = 0
    private var renderLimit: FinderQuality? = .normal
    private var motion = FinderMotion()
    private var lightTracker = FilmLightTracker()
    private var previewExposure = CameraPreviewExposure()
    private var previewCalibration = CameraPreviewResponse.Calibration()
    // ProRAW with still-image fusion and a speed-priority manual capture
    // can have different responses even on the same physical camera.
    private struct PreviewInput: Equatable {
        let lens: String
        let speed: Bool
    }
    private var previewInput: PreviewInput?
    private var lastFinder: CameraFrame?

    override init() {
        super.init()
        // Overlap discovery with the camera screen's layout, including when
        // opened from Tools. Never prompt, create an input or start capture
        // here. Other launch routes have no reason to touch AVFoundation.
        queue.async { [weak self] in
            guard self?.authorized == true else { return }
            _ = Self.builtInLenses
        }
    }

    // Session creation and notification wiring belong to the same serial
    // queue as configuration. Never pay for them while SwiftUI builds a view.
    private var session: AVCaptureSession {
        if let captureSession { return captureSession }
        let session = AVCaptureSession()
        captureSession = session
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: AVCaptureSession.wasInterruptedNotification,
                                            object: session, queue: nil) { [weak self] _ in
            self?.queue.async { [weak self] in
                guard let self, self.session.isInterrupted else { return }
                self.interrupt()
            }
        })
        observers.append(center.addObserver(forName: AVCaptureSession.interruptionEndedNotification,
                                            object: session, queue: nil) { [weak self] _ in
            self?.queue.async { [weak self] in
                guard let self, self.interrupted else { return }
                self.events?(.interruptionEnded)
            }
        })
        observers.append(center.addObserver(forName: AVCaptureSession.runtimeErrorNotification,
                                            object: session, queue: nil) { [weak self] note in
            let reset = (note.userInfo?[AVCaptureSessionErrorKey] as? AVError)?.code == .mediaServicesWereReset
            self?.queue.async { [weak self] in
                guard let self, self.events != nil else { return }
                if reset {
                    self.interrupt()
                    self.events?(.interruptionEnded)
                } else if self.firstFramePending && self.signal.isRAW && !self.interrupted {
                    self.rejectInput()
                } else { self.fail("camera.interrupted") }
            }
        })
        observers.append(NotificationCenter.default.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification,
                                                                  object: nil, queue: nil) { [weak self] _ in
            self?.queue.async { [weak self] in
                if ProcessInfo.processInfo.thermalState == .critical { self?.fail("negative.error.thermal") }
            }
        })
        return session
    }

    deinit {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        if let session = captureSession { queue.async { session.stopRunning() } }
    }

    var authorized: Bool { AVCaptureDevice.authorizationStatus(for: .video) == .authorized }

    func authorize() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: true
        case .notDetermined: await AVCaptureDevice.requestAccess(for: .video)
        default: false
        }
    }

    func start(lensID: String?, signals: [CameraSignal], events: @escaping CameraEventHandler) {
        queue.async { [self] in
            stopSession()
            self.events = events
            guard ProcessInfo.processInfo.thermalState != .critical else {
                fail("negative.error.thermal")
                return
            }
            do {
                let setup = try configure(lensID: lensID, signals: signals)
                events(.configured(setup))
                firstFramePending = true
                session.startRunning()
                if session.isInterrupted { interrupt() }
                else if !session.isRunning { rejectInput() }
                else {
                    let token = generation
                    queue.asyncAfter(deadline: .now() + 4) { [weak self] in
                        guard let self, self.generation == token, self.firstFramePending,
                              !self.interrupted else { return }
                        self.rejectInput()
                    }
                }
            } catch {
                // Configuration can fail before .configured, so self.signal
                // may still describe the previous lens. Use the request.
                if signals.count > 1, let first = signals.first {
                    stopSession()
                    events(.rejected(first))
                } else {
                    fail(signals.contains(.photo) ? "negative.error.camera" : "camera.formatUnavailable")
                }
            }
        }
    }

    private func rejectInput() {
        let callback = events
        let rejected = signal
        stopSession()
        callback?(.rejected(rejected))
    }

    private static func lens(_ device: AVCaptureDevice, among devices: [AVCaptureDevice],
                             combined: [AVCaptureDevice]) -> CameraLens {
        let key: String
        if device.position == .front {
            key = device.deviceType == .builtInUltraWideCamera ? "camera.frontUltra" : "camera.front"
        } else {
            switch device.deviceType {
            case .builtInUltraWideCamera: key = "negative.lens.ultraWide"
            case .builtInTelephotoCamera: key = "negative.lens.telephoto"
            case .builtInDualWideCamera, .builtInTripleCamera: key = "negative.lens.automatic"
            default: key = "negative.lens.wide"
            }
        }
        // An ultra-wide crop only repeats the main camera with fewer pixels.
        let crop = device.isVirtualDevice || device.deviceType == .builtInUltraWideCamera ? nil
            : device.formats.lazy.flatMap(\.secondaryNativeResolutionZoomFactors).first { $0 > 1 }
        var focalLength: Float?
        if #available(iOS 26.0, *), device.nominalFocalLengthIn35mmFilm > 0 {
            focalLength = device.nominalFocalLengthIn35mmFilm
        }
        return CameraLens(id: device.uniqueID, nameKey: key, front: device.position == .front,
                          constituentIDs: device.isVirtualDevice && device.position == .back
                              ? Set(device.constituentDevices.map(\.uniqueID)) : [],
                          signals: [],
                          factor: Self.factor(device, among: devices, combined: combined), cropZoom: crop, focalLength: focalLength,
                          supportsMacro: Self.supportsMacro(device))
    }

    /// The virtual cameras publish where one lens takes over from the next.
    /// Without one, compare the widest field of view of each lens.
    private static func factor(_ device: AVCaptureDevice, among devices: [AVCaptureDevice],
                               combined: [AVCaptureDevice]) -> CGFloat {
        guard !device.isVirtualDevice, device.deviceType != .builtInWideAngleCamera else { return 1 }
        for camera in combined where camera.position == device.position {
            let zooms = [1] + camera.virtualDeviceSwitchOverVideoZoomFactors.map { CGFloat(truncating: $0) }
            if let index = camera.constituentDevices.firstIndex(of: device),
               let wide = camera.constituentDevices.firstIndex(where: { $0.deviceType == .builtInWideAngleCamera }),
               zooms.indices.contains(index), zooms.indices.contains(wide) {
                return zooms[index] / zooms[wide]
            }
        }
        func view(_ camera: AVCaptureDevice) -> Double {
            tan(Double(camera.formats.map(\.videoFieldOfView).max() ?? 0) * .pi / 360)
        }
        guard let main = devices.first(where: { $0.position == device.position && $0.deviceType == .builtInWideAngleCamera })
        else { return 1 }
        let wide = view(main), current = view(device)
        guard wide > 0, current > 0 else { return 1 }
        return (wide / current * 10).rounded() / 10
    }

    private static func locks(_ device: AVCaptureDevice) -> CameraLock {
        var available: CameraLock = []
        // A fixed-focus lens can report the locked mode without ever focusing.
        if device.isFocusModeSupported(.locked),
           device.isFocusModeSupported(.autoFocus) || device.isFocusModeSupported(.continuousAutoFocus) {
            available.insert(.focus)
        }
        if device.isExposureModeSupported(.locked) { available.insert(.exposure) }
        return available
    }

    private static func supportsMacro(_ device: AVCaptureDevice) -> Bool {
        device.position == .back && device.deviceType == .builtInUltraWideCamera
            && (device.isFocusModeSupported(.continuousAutoFocus) || device.isFocusModeSupported(.autoFocus))
    }

    private static let physical: [AVCaptureDevice.DeviceType] = [.builtInUltraWideCamera, .builtInWideAngleCamera, .builtInTelephotoCamera]
    private static let multi: [AVCaptureDevice.DeviceType] = [.builtInTripleCamera, .builtInDualWideCamera, .builtInDualCamera]
    private static let discovery = AVCaptureDevice.DiscoverySession(
        deviceTypes: physical + multi + [.builtInTrueDepthCamera], mediaType: .video, position: .unspecified)

    // Only the physical descriptors are stable. Re-read available devices
    // and the selected output's RAW formats on every connection.
    private static let builtInLenses: [String: CameraLens] = {
        let (devices, combined) = cameras()
        return Dictionary(uniqueKeysWithValues: devices.map {
            ($0.uniqueID, lens($0, among: devices, combined: combined))
        })
    }()

    private static func cameras() -> (devices: [AVCaptureDevice], combined: [AVCaptureDevice]) {
        // Resolve lens labels, zoom stops and macro eligibility from one
        // discovery snapshot, without rediscovering virtual cameras per lens.
        let all = discovery.devices
        let combined = all.filter { multi.contains($0.deviceType) }
        var devices = all.filter { physical.contains($0.deviceType) && ($0.position == .back || $0.position == .front) }
        // TrueDepth can expose the same colour lens as the wide front camera.
        if !devices.contains(where: { $0.position == .front }),
           let front = all.first(where: { $0.deviceType == .builtInTrueDepthCamera && $0.position == .front }) {
            devices.append(front)
        }
        let macro = combined.filter { $0.position == .back && $0.deviceType != .builtInDualCamera
            && $0.constituentDevices.contains(where: supportsMacro) }
        // A triple camera can also reach the telephoto without a session switch.
        if let automatic = macro.first(where: { $0.deviceType == .builtInTripleCamera }) ?? macro.first {
            devices.insert(automatic, at: 0)
        }
        return (devices, combined)
    }

    private func formats(of output: AVCapturePhotoOutput) -> StillPhotoFormats {
        StillPhotoFormats(rawTypes: output.availableRawPhotoPixelFormatTypes,
                          jpeg: output.availablePhotoCodecTypes.contains(.jpeg))
    }

    private func configure(lensID: String?, signals: [CameraSignal]) throws -> CameraSetup {
        let (devices, combined) = Self.cameras()
        let selected: AVCaptureDevice?
        if let lensID {
            selected = devices.first { $0.uniqueID == lensID }
        } else {
            selected = devices.first { $0.position == .back && $0.deviceType == .builtInWideAngleCamera } ?? devices.first
        }
        guard let camera = selected else { throw CameraPhotoError.unavailable }
        let input = try AVCaptureDeviceInput(device: camera)
        let video = AVCaptureVideoDataOutput()
        video.alwaysDiscardsLateVideoFrames = true
        // PhotoOutput owns the original. Never copy a full sensor raster just
        // to scale it back to the screen when the preset allows a proxy.
        video.automaticallyConfiguresOutputBufferDimensions = false
        video.deliversPreviewSizedOutputBuffers = true
        let still = AVCapturePhotoOutput()
        session.beginConfiguration()
        var committed = false
        defer { if !committed { session.commitConfiguration() } }
        session.automaticallyConfiguresCaptureDeviceForWideColor = false
        for output in session.outputs { session.removeOutput(output) }
        for input in session.inputs { session.removeInput(input) }
        guard session.canAddInput(input) else { throw CameraPhotoError.unavailable }
        session.addInput(input)
        // Keep the photo preset. Assigning a video activeFormat would switch
        // to inputPriority and can remove the largest still dimensions.
        guard session.canSetSessionPreset(.photo) else { throw CameraPhotoError.unavailable }
        session.sessionPreset = .photo
        guard session.canAddOutput(still) else { throw CameraPhotoError.unavailable }
        session.addOutput(still)
        still.maxPhotoQualityPrioritization = .quality
        guard session.canAddOutput(video) else { throw CameraPhotoError.unavailable }
        session.addOutput(video)
        try camera.lockForConfiguration()
        if camera.activeFormat.supportedColorSpaces.contains(.P3_D65) {
            camera.activeColorSpace = .P3_D65
        } else if camera.activeFormat.supportedColorSpaces.contains(.sRGB) {
            camera.activeColorSpace = .sRGB
        }
        if camera.isFocusModeSupported(.continuousAutoFocus) { camera.focusMode = .continuousAutoFocus }
        if camera.isExposureModeSupported(.continuousAutoExposure) {
            // A reused lens may still have an explicit rectangle and face
            // priority from the previous session. Start from system AE.
            camera.automaticallyAdjustsFaceDrivenAutoExposureEnabled = true
            if camera.isExposurePointOfInterestSupported { camera.exposurePointOfInterest = CameraMeteringTarget.center }
            camera.exposureMode = .continuousAutoExposure
        }
        if camera.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) { camera.whiteBalanceMode = .continuousAutoWhiteBalance }
        if camera.isVirtualDevice, camera.primaryConstituentDeviceSwitchingBehavior != .unsupported {
            camera.setPrimaryConstituentDeviceSwitchingBehavior(.auto, restrictedSwitchingBehaviorConditions: [])
        }
        let base = Self.baseZoom(camera)
        camera.videoZoomFactor = base
        requestedDeviceZoom = base
        camera.unlockForConfiguration()
        // Each attempt owns a new output. A rejected ProRAW pipeline must
        // stay off when restarting in Bayer or processed-photo mode.
        let request = StillPhotoRequest(signals: signals, supportsProRAW: still.isAppleProRAWSupported)
        if request.enablesProRAW { still.isAppleProRAWEnabled = true }
        guard let maximum = StillPhotoFormats.largest(camera.activeFormat.supportedMaxPhotoDimensions) else {
            throw CameraPhotoError.unavailable
        }
        still.maxPhotoDimensions = maximum
        if #available(iOS 26.0, *) {
            // The system's automatic trigger is delivery of a video buffer.
            // Our finder still has to develop it. Give Metal the first frame
            // before preparing the high-resolution photo output.
            deferredPhotoStart = session.isManualDeferredStartSupported && still.isDeferredStartSupported
            session.automaticallyRunsDeferredStart = !deferredPhotoStart
            video.isDeferredStartEnabled = false
            if deferredPhotoStart { still.isDeferredStartEnabled = true }
        }
        session.commitConfiguration()
        committed = true
        guard camera.activeColorSpace == .sRGB || camera.activeColorSpace == .P3_D65,
              let pixel = NegativeCapturePixelFormat.preferred(in: video.availableVideoPixelFormatTypes) else {
            throw CameraPhotoError.unavailable
        }
        video.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: pixel]
        video.setSampleBufferDelegate(self, queue: queue)
        if let link = video.connection(with: .video) {
            if link.isVideoRotationAngleSupported(0) { link.videoRotationAngle = 0 }
            if link.isVideoMirroringSupported {
                link.automaticallyAdjustsVideoMirroring = false
                link.isVideoMirrored = false
            }
            if link.isVideoStabilizationSupported { link.preferredVideoStabilizationMode = .off }
        }
        let format = camera.activeFormat
        if let link = still.connection(with: .video), link.isVideoMirroringSupported {
            link.automaticallyAdjustsVideoMirroring = false
            link.isVideoMirrored = false
        }
        let (signal, menu) = try request.resolve(formats(of: still), baseZoom: base)
        knownSignals[camera.uniqueID] = menu
        device = camera
        photo = still
        self.signal = signal
        rotation = AVCaptureDevice.RotationCoordinator(device: camera, previewLayer: nil)
        controls = CameraControls()
        requestedBias = camera.exposureTargetBias
        let exposure = camera.isExposureModeSupported(.custom)
        let low = max(format.minExposureDuration.seconds, 0.000001)
        let high = max(low, format.maxExposureDuration.seconds)
        let lenses = devices.map { device in
            var value = Self.builtInLenses[device.uniqueID] ?? Self.lens(device, among: devices, combined: combined)
            value.signals = knownSignals[device.uniqueID] ?? []
            return value
        }
        guard let active = lenses.first(where: { $0.id == camera.uniqueID }) else { throw CameraPhotoError.unavailable }
        var setup = CameraSetup(lenses: lenses, lens: active, signal: signal,
            p3: camera.activeColorSpace == .P3_D65, dimensions: still.maxPhotoDimensions,
            iso: exposure ? format.minISO...format.maxISO : nil, seconds: exposure ? low...high : nil,
            bias: camera.minExposureTargetBias...camera.maxExposureTargetBias,
            maxZoom: max(1, min(8, camera.maxAvailableVideoZoomFactor / base)),
            manualFocus: camera.isLockingFocusWithCustomLensPositionSupported,
            focusPoint: camera.isFocusPointOfInterestSupported || camera.isExposurePointOfInterestSupported,
            locks: Self.locks(camera),
            lensAperture: camera.lensAperture > 0 ? Double(camera.lensAperture) : nil,
            supportsExposurePoint: camera.isExposurePointOfInterestSupported)
        setup.observers = CameraObserver.profiles(device: camera, signal: signal)
        let token = generation
        setup.firstPresentation = { [weak self] in
            self?.queue.async { [weak self] in
                guard let self, self.generation == token, self.session.isRunning else { return }
                self.startPhotoOutputIfNeeded()
                // Prepare only this lens's full-size capture after the finder is visible.
                // An immediate shutter never waits for this optional allocation.
                guard self.shutter == nil, self.waitingShot == nil, let photo = self.photo,
                      let device = self.device, let settings = self.photoSettings(photo, on: device) else { return }
                photo.setPreparedPhotoSettingsArray([settings], completionHandler: nil)
            }
        }
        cropsInRenderer = setup.cropsInRenderer
        return setup
    }

    private func startPhotoOutputIfNeeded() {
        guard #available(iOS 26.0, *), deferredPhotoStart, session.isRunning,
              !session.automaticallyRunsDeferredStart else { return }
        deferredPhotoStart = false
        session.runDeferredStartWhenNeeded()
    }

    private static func baseZoom(_ camera: AVCaptureDevice) -> CGFloat {
        let index = camera.constituentDevices.firstIndex { $0.deviceType == .builtInWideAngleCamera } ?? 0
        let value = index > 0 ? CGFloat(truncating: camera.virtualDeviceSwitchOverVideoZoomFactors[index - 1]) : 1
        return min(camera.maxAvailableVideoZoomFactor, max(camera.minAvailableVideoZoomFactor, value))
    }

    func stop() {
        queue.async { [self] in stopSession() }
    }

    private func fail(_ key: String) {
        let callback = events
        stopSession()
        callback?(.failed(key))
    }

    private func interrupt() {
        guard !interrupted, let events else { return }
        interrupted = true
        // An exposure already submitted to PhotoOutput retains its delegate.
        // A shutter still waiting for a qualified frame has no photo to save.
        waitingShot?.completion(.failure(.capture))
        waitingShot = nil
        events(.interrupted)
    }

    private func stopSession() {
        events = nil
        generation = UUID()
        delivering = false
        reducedUntil = 0
        renderLimit = .normal
        cadence = NegativeFrameCadence()
        motion = FinderMotion()
        lightTracker = FilmLightTracker()
        previewExposure = CameraPreviewExposure()
        previewCalibration = .init()
        previewInput = nil
        lastFinder = nil
        waitingShot?.completion(.failure(.capture))
        waitingShot = nil
        adjustments = CameraAdjustments()
        exposureMeter = CameraExposureMeter()
        firstFramePending = false
        deferredPhotoStart = false
        if let session = captureSession, session.isRunning || session.isInterrupted { session.stopRunning() }
        interrupted = false
        device = nil
        photo = nil
        rotation = nil
        pool.flush()
    }
}

extension StillCamera {
    /// The device timestamp and the regional feedback loop must agree
    /// before a lock, shutter or saved finder reference uses this exposure.
    private var exposureReady: Bool { !adjustments.needsFrame && !exposureMeter.needsSample }

    /// A shorter custom exposure does not undo a previous slow shutter's
    /// frame duration. Recover the finder cadence even between two slow stops.
    static func shorterFrameDuration(exposure: CMTime, current: CMTime,
                                     supported: [ClosedRange<CMTime>]) -> CMTime? {
        let normal = CMTime(value: 1, timescale: CMTimeScale(FinderQuality.normal.captureFPS))
        let target = max(normal, exposure)
        guard current > target else { return nil }
        // Use only advertised intervals. When a long exposure goes beyond
        // the video range, setExposureModeCustom extends the interval again
        // to fit the new shutter, without retaining the previous longer one.
        let interval = supported.compactMap { range in
            range.lowerBound <= target ? min(target, range.upperBound) : nil
        }.max() ?? supported.map(\.lowerBound).min()
        guard let interval, interval < current else { return nil }
        return interval
    }

    private func confirmation(for setting: CameraAdjustments.Setting) -> @Sendable (CMTime) -> Void {
        // A film change can be smaller than the normal frame-to-frame EV
        // tolerance. Matching the still to the old frame would undo it.
        if setting != .focus { lastFinder = nil }
        let id = adjustments.begin(setting)
        return { [weak self] timestamp in
            self?.queue.async { [weak self] in
                self?.adjustments.applied(setting, id: id, time: timestamp)
            }
        }
    }

    func adjust(_ values: CameraControls, at point: CGPoint?) {
        queue.async { [self] in
            guard let device, !interrupted else { return }
            do {
                try device.lockForConfiguration()
                defer { device.unlockForConfiguration() }
                let changedMode = (values.manual != nil) != (controls.manual != nil)
                // A switch back to automatic supersedes in-flight manual settings.
                if changedMode {
                    adjustments = CameraAdjustments()
                    previewExposure = CameraPreviewExposure()
                    if values.manual == nil, device.exposureMode == .custom, !device.isAutoVideoFrameRateEnabled {
                        device.activeVideoMinFrameDuration = .invalid
                        device.activeVideoMaxFrameDuration = .invalid
                    }
                }
                if !cropsInRenderer, controls.zoom != values.zoom {
                    lastFinder = nil
                    lightTracker = FilmLightTracker()
                    let zoom = Self.baseZoom(device) * values.zoom
                    requestedDeviceZoom = min(device.maxAvailableVideoZoomFactor, max(device.minAvailableVideoZoomFactor, zoom))
                    device.videoZoomFactor = requestedDeviceZoom
                }
                let custom = device.isExposureModeSupported(.custom)
                let newTarget = values.metering != controls.metering
                if changedMode || newTarget || values.lock != controls.lock {
                    configureMetering(values, on: device)
                }
                let reading = Self.readMeter(device)
                let ev = exposureMeter.configure(values, previous: controls, kelvin: reading.kelvin, duv: reading.whitePoint?.duv ?? 0,
                    customExposure: custom, supportsAE: device.isExposureModeSupported(.continuousAutoExposure),
                    range: device.minExposureTargetBias...device.maxExposureTargetBias)
                if changedMode || requestedBias != ev {
                    setBias(ev, on: device)
                }
                if let manual = values.manual {
                    let old = controls.manual
                    let format = device.activeFormat
                    // Moving both film dials can leave the same sensor time.
                    // Compare at the resolution of the hardware command.
                    func sensorTime(_ value: CameraManual) -> CMTime {
                        let native = device.lensAperture > 0 ? Double(device.lensAperture) : CameraSetup.simulatedOpening
                        let duration = value.sensorTime(native: native)
                        let seconds = CMTime(seconds: duration, preferredTimescale: 1_000_000_000)
                        return CMTimeMaximum(format.minExposureDuration, CMTimeMinimum(seconds, format.maxExposureDuration))
                    }
                    // A new point needs an exposure command even when both
                    // dials are unchanged. Keep the priority program in custom
                    // mode and wait for the first frame using the new point.
                    let retarget = newTarget && manual.program != .manual && device.isExposurePointOfInterestSupported
                    if custom, retarget || old.map(sensorTime) != sensorTime(manual) || old?.iso != manual.iso {
                        let time = sensorTime(manual)
                        let iso = min(format.maxISO, max(format.minISO, manual.iso))
                        if !device.isAutoVideoFrameRateEnabled,
                           let interval = Self.shorterFrameDuration(exposure: time, current: device.activeVideoMaxFrameDuration,
                               supported: format.videoSupportedFrameRateRanges.map { $0.minFrameDuration...$0.maxFrameDuration }) {
                            if device.activeVideoMinFrameDuration > interval { device.activeVideoMinFrameDuration = interval }
                            device.activeVideoMaxFrameDuration = interval
                        }
                        device.setExposureModeCustom(duration: time, iso: iso, completionHandler: confirmation(for: .exposure))
                    }
                    if let focus = manual.focus, device.isLockingFocusWithCustomLensPositionSupported, old?.focus != focus {
                        device.setFocusModeLocked(lensPosition: focus,
                                                  completionHandler: confirmation(for: .focus))
                    } else if manual.focus == nil, changedMode || old?.focus != nil || point != nil {
                        // AF is independent of the Smart meter target above.
                        if device.isFocusPointOfInterestSupported {
                            device.focusPointOfInterest = point ?? CGPoint(x: 0.5, y: 0.5)
                        }
                        if device.isFocusModeSupported(.continuousAutoFocus) { device.focusMode = .continuousAutoFocus }
                        else if device.isFocusModeSupported(.autoFocus) { device.focusMode = .autoFocus }
                    }
                    if changedMode, !custom, device.isExposureModeSupported(.continuousAutoExposure) {
                        device.exposureMode = .continuousAutoExposure
                    }
                } else if let request = values.lock {
                    // Bias and zoom changes keep the lock they were made under.
                    if request != controls.lock {
                        if let point, device.isFocusPointOfInterestSupported { device.focusPointOfInterest = point }
                        if device.isFocusModeSupported(.autoFocus) { device.focusMode = .autoFocus }
                        else if device.isFocusModeSupported(.continuousAutoFocus) { device.focusMode = .continuousAutoFocus }
                        // One-shot AE would freeze before the software meter
                        // can apply its first reading. settle() locks it below.
                        if !exposureMeter.needsSample, device.isExposureModeSupported(.autoExpose) { device.exposureMode = .autoExpose }
                        else if device.isExposureModeSupported(.continuousAutoExposure) { device.exposureMode = .continuousAutoExposure }
                        let limit = CFAbsoluteTimeGetCurrent() + 1.6
                        // The adjusting flags rise a few frames after the request.
                        queue.asyncAfter(deadline: .now() + 0.18) { [weak self] in self?.settle(request, limit: limit) }
                    }
                } else {
                    // A tap moves AF independently of the exposure region.
                    // In particular, average metering ignores the tap.
                    if point != nil || controls.lock != nil || changedMode {
                        if device.isFocusPointOfInterestSupported {
                            device.focusPointOfInterest = point ?? CameraMeteringTarget.center
                        }
                        if device.isFocusModeSupported(.continuousAutoFocus) { device.focusMode = .continuousAutoFocus }
                        else if device.isFocusModeSupported(.autoFocus) { device.focusMode = .autoFocus }
                    }
                    if newTarget || controls.lock != nil || changedMode {
                        if device.isExposureModeSupported(.continuousAutoExposure) { device.exposureMode = .continuousAutoExposure }
                    }
                }
                controls = values
            } catch { fail("negative.error.camera") }
        }
    }

    /// Called under the configuration lock, before reapplying exposureMode.
    /// Setting an exposure point after a rectangle would erase the rectangle.
    private func configureMetering(_ values: CameraControls, on device: AVCaptureDevice) {
        if let manual = values.manual, manual.program != .manual {
            if case .smart(let point) = values.metering, device.isExposurePointOfInterestSupported {
                device.exposurePointOfInterest = point
            }
            return
        }
        guard device.isExposureModeSupported(.continuousAutoExposure) else { return }
        switch values.metering {
        case .smart(let point):
            device.automaticallyAdjustsFaceDrivenAutoExposureEnabled = true
            if device.isExposurePointOfInterestSupported { device.exposurePointOfInterest = point }
        case .region(let region):
            device.automaticallyAdjustsFaceDrivenAutoExposureEnabled = false
            device.isFaceDrivenAutoExposureEnabled = false
            if #available(iOS 26.0, *), device.isExposureRectOfInterestSupported,
               let rect = values.metering.nativeRegion(minimum: device.minExposureRectOfInterestSize) {
                device.exposureRectOfInterest = rect
            } else if device.isExposurePointOfInterestSupported {
                device.exposurePointOfInterest = CGPoint(x: region.midX, y: region.midY)
            }
        }
    }

    private func setBias(_ ev: Float, on device: AVCaptureDevice) {
        requestedBias = ev
        device.setExposureTargetBias(ev, completionHandler: confirmation(for: .bias))
    }

    private func meter(_ buffer: CVPixelBuffer, on device: AVCaptureDevice, reading: CameraMeter,
                       response: CameraPreviewResponse, time: TimeInterval) throws {
        guard device.exposureMode == .continuousAutoExposure, !device.isAdjustingExposure,
              !adjustments.needsFrame, shutter == nil, waitingShot == nil || exposureMeter.needsSample else { return }
        let range = device.minExposureTargetBias...device.maxExposureTargetBias
        guard let ev = exposureMeter.update(buffer, time: time, controls: controls, kelvin: reading.kelvin,
                                            duv: reading.whitePoint?.duv ?? 0,
                                            range: range, waiting: waitingShot != nil, response: response) else { return }
        try device.lockForConfiguration()
        defer { device.unlockForConfiguration() }
        setBias(ev, on: device)
    }

    /// Lock what the lens settled on for the requested area, then report the
    /// modes the device is really in.
    private func settle(_ request: UUID, limit: CFTimeInterval) {
        guard !interrupted, controls.lock == request, let device else { return }
        if device.isAdjustingFocus || device.isAdjustingExposure || !exposureReady {
            guard CFAbsoluteTimeGetCurrent() < limit else {
                events?(.locked(request, []))
                return
            }
            queue.asyncAfter(deadline: .now() + 0.06) { [weak self] in self?.settle(request, limit: limit) }
            return
        }
        let available = Self.locks(device)
        do {
            try device.lockForConfiguration()
            if available.contains(.focus) { device.focusMode = .locked }
            if available.contains(.exposure) {
                device.exposureMode = .locked
                exposureMeter.didLock(.exposure)
            }
            device.unlockForConfiguration()
        } catch {
            events?(.locked(request, []))
            return
        }
        queue.asyncAfter(deadline: .now() + 0.06) { [weak self] in
            guard let self, self.controls.lock == request, let device = self.device else { return }
            var held: CameraLock = []
            if available.contains(.focus), device.focusMode == .locked { held.insert(.focus) }
            if available.contains(.exposure), device.exposureMode == .locked { held.insert(.exposure) }
            self.exposureMeter.didLock(held)
            self.events?(.locked(request, held))
        }
    }

    func capture(rotation: CGFloat, completion: @escaping CameraCaptureResult) {
        queue.async { [self] in
            guard session.isRunning, !interrupted, !session.isInterrupted, shutter == nil, waitingShot == nil, let device else {
                completion(.failure(.capture))
                return
            }
            if exposureReady {
                let meter = Self.readMeter(device)
                var finder: CameraFrame?
                // A rapid dial turn may have settled before another frame made
                // it through the UI delivery gate. Never undo that turn.
                if let lastFinder, lastFinder.rotation == rotation, previewInput == inputContext(device),
                   let then = lastFinder.meter.ev100,
                   let now = meter.ev100, abs(then - now) < 0.15 {
                    finder = lastFinder
                }
                captureStill(rotation: rotation, meter: meter, finder: finder, completion: completion)
                return
            }
            let id = UUID()
            waitingShot = (id, rotation, completion)
            let native = device.lensAperture > 0 ? Double(device.lensAperture) : CameraSetup.simulatedOpening
            let duration = controls.manual?.sensorTime(native: native) ?? 0
            let timeout = max(5, 4 * min(duration, device.activeFormat.maxExposureDuration.seconds) + 1)
            queue.asyncAfter(deadline: .now() + timeout) { [weak self] in
                guard let self, let shot = self.waitingShot, shot.id == id else { return }
                self.waitingShot = nil
                shot.completion(.failure(.capture))
                // Reconfigure if the driver never acknowledged a setting.
                if self.adjustments.needsFrame { self.fail("camera.interrupted") }
            }
        }
    }

    private func inputContext(_ device: AVCaptureDevice) -> PreviewInput? {
        let physical = device.isVirtualDevice ? device.activePrimaryConstituent : device
        guard let physical else { return nil }
        let speed = signal == .bayerRAW || device.exposureMode == .custom || device.exposureMode == .locked
        return PreviewInput(lens: physical.uniqueID, speed: speed)
    }

    // A prepared setting is a resource hint. Each shutter needs a new unique
    // request reflecting the current exposure mode and supported pixel formats.
    private func photoSettings(_ photo: AVCapturePhotoOutput, on device: AVCaptureDevice) -> AVCapturePhotoSettings? {
        formats(of: photo).settings(for: signal, dimensions: photo.maxPhotoDimensions,
                                    preserveExposure: device.exposureMode == .custom || device.exposureMode == .locked)
    }

    private func captureStill(rotation: CGFloat, meter: CameraMeter, finder: CameraFrame?,
                              completion: @escaping CameraCaptureResult) {
        // An immediate shutter or a covered finder may beat the drawable.
        startPhotoOutputIfNeeded()
        guard let device, let photo, let connection = photo.connection(with: .video), connection.isActive,
              connection.isVideoRotationAngleSupported(rotation),
              signal != .bayerRAW || (device.videoZoomFactor == 1 && connection.videoScaleAndCropFactor == 1),
              let settings = photoSettings(photo, on: device)
        else {
            completion(.failure(.capture))
            return
        }
        connection.videoRotationAngle = rotation
        let raw = signal.isRAW
        let speed = settings.photoQualityPrioritization == .speed
        let token = generation
        let input = previewInput
        let delegate = StillDelegate(expectsRAW: raw) { [weak self] result in
            self?.queue.async { [weak self] in self?.shutter = nil }
            completion(result.map { data in
                var shot = CameraCapture(data: data, meter: meter, finder: finder?.image)
                shot.speedPriority = speed
                if raw, let finder {
                    shot.finder = Self.upright(finder.sensor, angle: rotation)
                    shot.previewCorrection = finder.previewCorrection
                    shot.response = finder.response
                    shot.turn = finder.turn
                    shot.workingToVideo = CameraSampleMeter.workingToVideo(finder.sensor)
                    shot.calibrated = { [weak self] response in
                        self?.queue.async { [weak self] in
                            guard let self, self.generation == token, let input,
                                  self.previewInput == input, speed == input.speed else { return }
                            self.previewCalibration.record(response, kelvin: meter.kelvin)
                            self.lightTracker = FilmLightTracker()
                            self.previewExposure.adopt(response)
                        }
                    }
                }
                return shot
            })
        }
        shutter = delegate
        photo.capturePhoto(with: settings, delegate: delegate)
    }

    private static func readMeter(_ device: AVCaptureDevice) -> CameraMeter {
        // During a switch the sensor can still be settling. AVFoundation
        // raises an exception for gain values outside the current device range.
        let gains = device.deviceWhiteBalanceGains
        let maxGain = device.maxWhiteBalanceGain
        let valid = [gains.redGain, gains.greenGain, gains.blueGain].allSatisfy { $0 >= 1 && $0 <= maxGain }
        var reading = CameraMeter(iso: device.iso, seconds: device.exposureDuration.seconds,
                                  focus: device.lensPosition, aperture: device.lensAperture)
        guard valid else { return reading }
        let balance = device.temperatureAndTintValues(for: gains)
        guard balance.temperature.isFinite else { return reading }
        reading.kelvin = balance.temperature
        // AVFoundation knows the active camera's RGB sensitivities. Ask
        // that device for chromaticity instead of treating gains as XYZ.
        let xy = device.chromaticityValues(for: gains)
        if balance.tint.isFinite, let duv = CameraColor.duv(x: xy.x, y: xy.y, kelvin: reading.kelvin) {
            reading.whitePoint = CameraWhitePoint(gains: SIMD3(gains.redGain, gains.greenGain, gains.blueGain),
                                                  tint: balance.tint, duv: duv)
        }
        return reading
    }

    private static func upright(_ buffer: CVPixelBuffer, angle: CGFloat) -> CIImage {
        let image = CIImage(cvPixelBuffer: buffer)
        switch Int(angle.rounded()) {
        case 90: return image.oriented(.right)
        case 180: return image.oriented(.down)
        case 270: return image.oriented(.left)
        default: return image
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard !interrupted, let device, let events, session.outputs.contains(where: { $0 === output }),
              let previewBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        firstFramePending = false
        if adjustments.needsFrame, let sessionClock = session.synchronizationClock,
           let deviceClock = connection.inputPorts.first?.clock {
            // Setting completions are timestamped by the device. Buffers arrive
            // on the session clock, which may have a different epoch and rate.
            let time = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
            adjustments.observe(deviceTime: sessionClock.convertTime(time, to: deviceClock))
        }
        // Still capture, the buffer orientation and tap-to-focus must use
        // the same quarter turn, including near the 0°/360° boundary.
        let rotationAngle = rotation?.videoRotationAngleForHorizonLevelCapture ?? 90
        let angle = Self.captureAngle(rotationAngle)
        // Meter before the UI delivery gate. A busy renderer must not delay
        // the first reading or the shutter waiting for its bias confirmation.
        let now = CACurrentMediaTime()
        let reading = Self.readMeter(device)
        let input = inputContext(device)
        if previewInput != input {
            previewInput = input
            previewCalibration = .init()
            previewExposure = .init()
            lightTracker = .init()
            lastFinder = nil
        }
        let response = previewCalibration.response(at: reading.kelvin)
        do { try meter(previewBuffer, on: device, reading: reading, response: response, time: now) }
        catch { fail("negative.error.camera"); return }
        let confirmed = exposureReady ? waitingShot : nil
        if confirmed != nil { waitingShot = nil }
        var reference: CameraFrame?
        // A new setting qualifies on this exact buffer. Even if the UI is
        // busy or the preview pool is exhausted, do not lose the shutter.
        defer {
            if let shot = confirmed {
                captureStill(rotation: shot.angle, meter: reading, finder: reference, completion: shot.completion)
            }
        }
        // A fast shutter can land between this confirmation and the next
        // display tick. Retain the first settled sample even if the UI drops
        // it, so a just-applied ISO or zoom still has a matching reference.
        let needsReference = confirmed != nil || (exposureReady && lastFinder == nil)
        guard !delivering || needsReference else { return }
        let level = device.systemPressureState.level
        let cameraLimit: FinderQuality
        if ProcessInfo.processInfo.thermalState == .serious || level == .serious || level == .critical {
            cameraLimit = .minimum
        } else if ProcessInfo.processInfo.thermalState == .fair || level == .fair || now < reducedUntil {
            cameraLimit = .reduced
        } else { cameraLimit = .normal }
        let fps = renderLimit == nil ? FinderQuality.minimum.captureFPS : cameraLimit.captureFPS
        let sendFrame = !delivering && cadence.shouldDeliver(CMSampleBufferGetPresentationTimeStamp(sampleBuffer), fps: fps)
        guard sendFrame || needsReference else { return }
        let owned: CVPixelBuffer
        do {
            guard let buffer = try pool.copy(previewBuffer) else { return }
            owned = buffer
        } catch {
            if sendFrame && confirmed == nil { fail("negative.error.render") }
            return
        }
        var quality = cameraLimit.limited(by: renderLimit ?? .minimum)
        var moving = false
        if let light = CameraSampleMeter.meterSamples(owned, region: CGRect(x: 0, y: 0, width: 1, height: 1), count: 16) {
            let motionLimit = motion.limit(light: light.map(\.level), now: now)
            quality = quality.limited(by: motionLimit)
            moving = motionLimit != .normal
            if controls.manual != nil, device.exposureMode == .custom, !adjustments.needsFrame {
                // Keep the grid correspondence but exclude channel clipping
                // from the dial response, just like a white plateau.
                previewExposure.observe(light: light.map { $0.clipped ? 1 : $0.level },
                                        meter: reading, time: now, response: response)
            }
        }
        // Keep showing the latest frame while AE is settling, but only
        // retain confirmed light as a reference for the independent still.
        let image: CIImage
        do {
            image = previewExposure.applying(to: try response.applying(to: Self.upright(owned, angle: angle)))
        } catch {
            fail("negative.error.render")
            return
        }
        // A virtual camera's actual zoom can lag the command. Keep the
        // picture live but don't seed spatial history with that transition.
        let zoomSettled = cropsInRenderer || abs(device.videoZoomFactor - requestedDeviceZoom) < 0.001
        let field = lightTracker.update(sensor: owned, rotation: angle, meter: reading, now: now,
                                        moving: moving || !zoomSettled, reduced: quality != .normal, response: response)
        let frame = CameraFrame(image: image, rotation: angle, meter: reading, quality: quality,
                                sensor: owned, previewCorrection: previewExposure.correction,
                                systemExposureOffset: device.exposureTargetOffset, response: response,
                                turn: previewExposure.turn,
                                confirmedManual: exposureReady && zoomSettled ? controls.manual : nil,
                                hardwareZoom: cropsInRenderer ? 1 : controls.zoom,
                                metering: controls.metering, lightField: field)
        if exposureReady && zoomSettled { lastFinder = frame }
        if confirmed?.angle == angle && zoomSettled { reference = frame }
        guard sendFrame else { return }
        delivering = true
        let token = generation
        events(.frame(frame) { [weak self] load in
            self?.queue.async { [weak self] in
                guard let self, self.generation == token else { return }
                self.renderLimit = load
                let completed = CACurrentMediaTime()
                if completed - now > 0.055 { self.reducedUntil = completed + 3 }
                self.delivering = false
            }
        })
    }

    static func captureAngle(_ angle: CGFloat) -> CGFloat {
        let turns = Int((angle / 90).rounded())
        return CGFloat((turns % 4 + 4) % 4) * 90
    }
}

/// AVFoundation can return a metadata-only result or fail at the final callback.
/// Do not commit a number until both the bytes and the completion are valid.
nonisolated private final class StillDelegate: NSObject, AVCapturePhotoCaptureDelegate {
    private let completion: @Sendable (Result<Data, CameraPhotoError>) -> Void
    private var data: Data?
    private let expectsRAW: Bool

    init(expectsRAW: Bool, completion: @escaping @Sendable (Result<Data, CameraPhotoError>) -> Void) {
        self.expectsRAW = expectsRAW
        self.completion = completion
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        if error == nil, photo.isRawPhoto == expectsRAW { data = photo.fileDataRepresentation() }
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings,
                     error: Error?) {
        if error == nil, let data { completion(.success(data)) }
        else { completion(.failure(.capture)) }
    }
}
#endif
