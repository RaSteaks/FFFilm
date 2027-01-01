#if DEBUG && os(iOS) && targetEnvironment(simulator)
import AVFoundation
import CoreImage
import Observation
import QuartzCore
import simd

/// Explicit UI-test opt-in. The finder, film processing, durable queue and
/// navigation are real. Sensor, PhotoKit and optional Files inputs are local.
nonisolated final class CameraFixture: CameraHardware, @unchecked Sendable {
    private let queue = DispatchQueue(label: "FFFilm.camera.test-source")
    private var timer: DispatchSourceTimer?
    private var input = CameraSignal.photo
    private var stillScale: CGFloat { input == .bayerRAW ? 1 : 2 }
    private var front = false
    private var landscape = ProcessInfo.processInfo.environment["FFFILM_CAMERA_LANDSCAPE"] == "1"
    private var controls = CameraControls()
    private var events: CameraEventHandler?
    private var meter = CameraMeter()
    private var lightTracker = FilmLightTracker()
    private var exposureMeter = CameraExposureMeter()
    private var sensor: CVPixelBuffer?
    private var meterTime: TimeInterval = 0
    private let failingLens: String?
    private let captureIlluminant: Float?
    private let supportsExposurePoint: Bool

    private let rejectedSignals: Set<CameraSignal>
    private var rejectOnceBeforeSetup: CameraSignal?

    init(failingLens: String? = nil, rejectedSignals: Set<CameraSignal> = [],
         rejectOnceBeforeSetup: CameraSignal? = nil, captureIlluminant: Float? = nil, scene: CIImage? = nil,
         supportsExposurePoint: Bool = true) {
        self.failingLens = failingLens
        self.rejectedSignals = rejectedSignals
        self.rejectOnceBeforeSetup = rejectOnceBeforeSetup
        self.captureIlluminant = captureIlluminant
        self.scene = scene ?? Self.defaultScene
        self.supportsExposurePoint = supportsExposurePoint
    }

    func simulateInterruption(_ interrupted: Bool) {
        queue.async { [self] in
            if interrupted { timer?.cancel() }
            events?(interrupted ? .interrupted : .interruptionEnded)
        }
    }

    func simulateRotation(landscape: Bool) {
        queue.async { [self] in self.landscape = landscape }
    }

    private let scene: CIImage
    private static let defaultScene: CIImage = {
        let background = CIFilter(name: "CILinearGradient", parameters: [
            "inputPoint0": CIVector(x: 0, y: 0), "inputPoint1": CIVector(x: 0, y: 960),
            "inputColor0": CIColor(red: 0.045, green: 0.11, blue: 0.14),
            "inputColor1": CIColor(red: 0.30, green: 0.57, blue: 0.78)
        ])!.outputImage!.cropped(to: CGRect(x: 0, y: 0, width: 720, height: 960))
        let light = CIFilter(name: "CIRadialGradient", parameters: [
            "inputCenter": CIVector(x: 235, y: 608), "inputRadius0": 55, "inputRadius1": 140,
            "inputColor0": CIColor(red: 1, green: 0.98, blue: 0.88),
            "inputColor1": CIColor(red: 1, green: 0.54, blue: 0.22, alpha: 0)
        ])!.outputImage!.cropped(to: background.extent)
        var image = light.composited(over: background)
        for i in 0..<9 {
            let patch = CIImage(color: CIColor(red: 0.85 - CGFloat(i) * 0.09,
                                               green: 0.12 + CGFloat(i) * 0.075, blue: 0.25))
                .cropped(to: CGRect(x: 60 + i * 68, y: 300, width: 60, height: 112))
            image = patch.composited(over: image)
        }
        return image
    }()

    /// The fixture scene is metered at the default ISO and shutter. Expose
    /// both preview and still with the applied values, including its 1/2 s cap.
    private var exposureEV: Float {
        let reference = CameraMeter()
        let gain = Double(meter.iso / reference.iso) * meter.seconds / reference.seconds
        return Float(log2(gain))
    }

    private var exposedScene: CIImage {
        scene.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: exposureEV])
    }

    var authorized: Bool {
        ProcessInfo.processInfo.environment["FFFILM_CAMERA_DENIED"] != "1"
    }

    func authorize() async -> Bool { authorized }

    func start(lensID: String?, signals: [CameraSignal], events: @escaping CameraEventHandler) {
        queue.async { [self] in
            self.events = events
            controls = CameraControls()
            meter = CameraMeter()
            lightTracker = FilmLightTracker()
            exposureMeter = CameraExposureMeter()
            self.sensor = nil
            timer?.cancel()
            let lenses = [
                CameraLens(id: "wide", nameKey: "negative.lens.wide", front: false, signals: CameraSignal.automatic,
                           cropZoom: 2, focalLength: 24),
                CameraLens(id: "ultra", nameKey: "negative.lens.ultraWide", front: false, signals: [.bayerRAW, .photo],
                           factor: 0.5, focalLength: 13, supportsMacro: true),
                CameraLens(id: "macro", nameKey: "negative.lens.automatic", front: false, constituentIDs: ["wide", "ultra"]),
                CameraLens(id: "front", nameKey: "camera.front", front: true, signals: [.photo])
            ]
            let lens = lenses.first { $0.id == lensID } ?? lenses[0]
            guard let chosen = signals.first(where: lens.signals.contains) else {
                events(.failed("camera.formatUnavailable"))
                return
            }
            if chosen == rejectOnceBeforeSetup {
                rejectOnceBeforeSetup = nil
                events(.rejected(chosen))
                return
            }
            input = chosen
            front = lens.front
            let dimensions = CMVideoDimensions(width: Int32(scene.extent.height * stillScale),
                                               height: Int32(scene.extent.width * stillScale))
            let setup = CameraSetup(lenses: lenses, lens: lens, signal: chosen, p3: true,
                dimensions: dimensions, iso: lens.automatic ? nil : 32...3200, seconds: lens.automatic ? nil : 0.0002...1,
                bias: -3...3, maxZoom: lens.automatic ? 8 : 4, manualFocus: !lens.front && !lens.automatic, focusPoint: true,
                locks: lens.front ? [.exposure] : [.focus, .exposure], lensAperture: Double(meter.aperture),
                supportsExposurePoint: supportsExposurePoint)
            events(.configured(setup))
            if lens.id == failingLens {
                events(.failed("negative.error.camera"))
                return
            }
            if rejectedSignals.contains(chosen) {
                events(.rejected(chosen))
                return
            }
            // Render the fixed test scene once, before its simulated exposure,
            // in the same landscape coordinates as the hardware meter.
            var sensor: CVPixelBuffer?
            guard CVPixelBufferCreate(nil, Int(scene.extent.height), Int(scene.extent.width), kCVPixelFormatType_32BGRA,
                                      nil, &sensor) == kCVReturnSuccess, let sensor else {
                events(.failed("negative.error.render"))
                return
            }
            let landscapeScene = scene.oriented(.left)
            Self.context.render(landscapeScene, to: sensor, bounds: landscapeScene.extent, colorSpace: CameraColor.display)
            CVBufferSetAttachment(sensor, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_P3_D65, .shouldPropagate)
            self.sensor = sensor
            let timer = DispatchSource.makeTimerSource(queue: queue)
            // The simulator has no motion sensor to turn the picture with the device.
            timer.setEventHandler { [weak self] in
                guard let self else { return }
                let image = self.landscape ? self.exposedScene.oriented(.left) : self.exposedScene
                let angle: CGFloat = self.landscape ? 0 : 90
                let field = self.lightTracker.update(sensor: sensor, rotation: angle, meter: self.meter,
                                                     now: CACurrentMediaTime(), moving: false, reduced: false)
                let frame = CameraFrame(image: image, rotation: angle, meter: self.meter,
                                        quality: .normal, sensor: sensor, previewCorrection: self.exposureEV,
                                        systemExposureOffset: self.exposureEV, confirmedManual: self.controls.manual,
                                        hardwareZoom: setup.cropsInRenderer ? 1 : self.controls.zoom,
                                        metering: self.controls.metering, lightField: field)
                events(.frame(frame, { _ in }))
            }
            self.timer = timer
            timer.schedule(deadline: .now(), repeating: 0.18)
            timer.resume()
        }
    }

    private static let context = CIContext(options: [.workingColorSpace: CameraColor.working,
                                                     .workingFormat: CIFormat.RGBAf])

    /// An uncompressed, single-strip DNG for the simulator. A linear RGB DNG
    /// exercises the ProRAW file path without simulating Apple's fusion. The
    /// Bayer variant contains one RGGB sample per pixel. Neither has a preview.
    static func dng(_ sensor: CIImage, bayer: Bool, portrait: Bool) -> Data {
        let width = Int(sensor.extent.width), height = Int(sensor.extent.height)
        let channels = bayer ? 1 : 3
        let byteCount = width * height * channels * 2
        var file = Data(count: 512 + byteCount)
        file.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
            func put<T: FixedWidthInteger>(_ value: T, at offset: Int) {
                bytes.storeBytes(of: value.littleEndian, toByteOffset: offset, as: T.self)
            }
            // TIFF directory at 8, out-of-line values at 320 and pixels at 512.
            put(UInt32(0x002A4949), at: 0)
            put(UInt32(8), at: 4)
            var offset = 10
            func tag(_ id: UInt16, _ type: UInt16, _ count: UInt32, _ value: UInt32) {
                put(id, at: offset)
                put(type, at: offset + 2)
                put(count, at: offset + 4)
                put(value, at: offset + 8)
                offset += 12
            }
            tag(254, 4, 1, 0)
            tag(256, 4, 1, UInt32(width))
            tag(257, 4, 1, UInt32(height))
            tag(258, 3, UInt32(channels), bayer ? 16 : 320)
            tag(259, 3, 1, 1)
            tag(262, 3, 1, bayer ? 32803 : 34892) // CFA or LinearRaw
            tag(273, 4, 1, 512)
            tag(274, 3, 1, portrait ? 6 : 1)
            tag(277, 3, 1, UInt32(channels))
            tag(278, 4, 1, UInt32(height))
            tag(279, 4, 1, UInt32(byteCount))
            tag(284, 3, 1, 1)
            if bayer {
                tag(33421, 3, 2, 0x00020002)
                tag(33422, 1, 4, 0x02010100)
            }
            tag(50706, 1, 4, 0x00000401) // DNG 1.4
            tag(50707, 1, 4, 0x00000101)
            tag(50708, 2, 7, 326) // UniqueCameraModel
            tag(50717, 4, 1, 65535)
            tag(50721, 10, 9, 336) // D65 XYZ to sensor RGB
            tag(50728, 5, 3, 408) // AsShotNeutral
            tag(50778, 3, 1, 21)
            put(UInt16((offset - 10) / 12), at: 8)
            for i in 0..<3 { put(UInt16(16), at: 320 + 2 * i) }
            for (i, byte) in "FFFilm".utf8.enumerated() { put(byte, at: 326 + i) }
            let matrix = CameraColor.rec2020ToXYZ.inverse
            for i in 0..<9 {
                put(Int32((matrix[i % 3][i / 3] * 100000).rounded()), at: 336 + i * 8)
                put(Int32(100000), at: 340 + i * 8)
            }
            for i in 0..<6 { put(UInt32(1), at: 408 + 4 * i) }

            var rgba = [UInt16](repeating: 0, count: width * height * 4)
            context.render(sensor, toBitmap: &rgba, rowBytes: width * 8, bounds: sensor.extent,
                           format: .RGBA16, colorSpace: CameraColor.working)
            let pixels = bytes.baseAddress!.advanced(by: 512).assumingMemoryBound(to: UInt16.self)
            for i in 0..<(width * height) {
                if bayer {
                    pixels[i] = rgba[i * 4 + (i / width) % 2 + i % 2]
                } else {
                    pixels[i * 3] = rgba[i * 4]
                    pixels[i * 3 + 1] = rgba[i * 4 + 1]
                    pixels[i * 3 + 2] = rgba[i * 4 + 2]
                }
            }
        }
        return file
    }

    func capture(rotation: CGFloat, completion: @escaping CameraCaptureResult) {
        queue.async { [self] in
            let image = exposedScene.transformed(by: .init(scaleX: stillScale, y: stillScale))
            let data: Data
            if input.isRAW {
                data = Self.dng(image.oriented(.left), bayer: input == .bayerRAW, portrait: rotation == 90)
            } else {
                let upright = rotation == 0 ? image.oriented(.left) : image
                guard let jpeg = Self.context.jpegRepresentation(of: upright, colorSpace: CameraColor.display) else {
                    completion(.failure(.capture))
                    return
                }
                data = jpeg
            }
            // AWB can settle between the last finder frame and exposure.
            var captured = meter
            if let captureIlluminant { captured.kelvin = captureIlluminant }
            let finder = rotation == 0 ? exposedScene.oriented(.left) : exposedScene
            completion(.success(CameraCapture(data: data, meter: captured, finder: finder)))
        }
    }

    /// Reports what a sensor could deliver, which differs from the request at
    /// the slow end, and confirms locks after a settling delay.
    func adjust(_ values: CameraControls, at point: CGPoint?) {
        queue.async { [self] in
            let range: ClosedRange<Float> = -3...3
            let bias = exposureMeter.configure(values, previous: controls, kelvin: meter.kelvin,
                                               customExposure: true, supportsAE: true, range: range)
            meter = CameraMeter(kelvin: meter.kelvin)
            if let manual = values.manual {
                meter.seconds = min(0.5, max(0.0002, manual.sensorTime(native: Double(meter.aperture))))
                meter.iso = manual.iso.rounded()
                if let focus = manual.focus { meter.focus = focus }
            } else if let sensor {
                // The fixture's system AE starts at the nominal exposure.
                // Model bias with the shutter so the original and the finder
                // both see the exposure selected by the real feedback loop.
                let nominal = meter.seconds
                meter.seconds = nominal * exp2(Double(bias))
                // Each simulated command takes effect immediately. Sample the
                // fixed scene with its new gain, without modifying the buffer.
                repeat {
                    meterTime += 0.25
                    guard let target = exposureMeter.update(sensor, time: meterTime, controls: values,
                        kelvin: meter.kelvin, range: range, waiting: true, previewCorrection: exposureEV) else { break }
                    meter.seconds = nominal * exp2(Double(target))
                } while exposureMeter.needsSample
            }
            if let request = values.lock, request != controls.lock {
                let held: CameraLock = front ? [.exposure] : [.focus, .exposure]
                queue.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                    guard let self, self.controls.lock == request else { return }
                    self.exposureMeter.didLock(held)
                    self.events?(.locked(request, held))
                }
            }
            controls = values
        }
    }

    func stop() { queue.async { [self] in timer?.cancel(); timer = nil; sensor = nil; events = nil } }
    deinit { timer?.cancel() }
}

/// One opt-in controls the sensor, preferences, journal and Photos boundary.
/// The UI test checks this launch's identity before touching a camera control.
@MainActor @Observable
final class CameraFixtureLibrary: CameraPhotoSaving {
    static let current = CameraFixtureLibrary()
    let defaults: UserDefaults
    let root: URL
    /// The Files picker runs in a separate process. Replace only its URL
    /// handoff in the isolated fixture, keeping the real importer and storage.
    var lutFile: Result<URL, Error>? {
        guard let text = ProcessInfo.processInfo.environment["FFFILM_CAMERA_LUT"] else { return nil }
        return Result {
            let file = root.appending(path: "Look.cube")
            try Data(text.utf8).write(to: file, options: .atomic)
            return file
        }
    }
    private var awaitingReply = false
    var marker: String { "camera-fixture-" + root.lastPathComponent + (awaitingReply ? "-submitted" : "") }

    private init?() {
        guard let suite = ProcessInfo.processInfo.environment["FFFILM_CAMERA_FIXTURE"] else { return nil }
        guard let id = UUID(uuidString: suite), let defaults = UserDefaults(suiteName: "fffilm." + suite) else {
            preconditionFailure("Camera UI tests require an isolated preferences suite and a valid fixture UUID.")
        }
        self.defaults = defaults
        root = URL.temporaryDirectory.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    func requestAccess() async -> Bool {
        ProcessInfo.processInfo.environment["FFFILM_CAMERA_SAVE"] != "denied"
    }

    func save(_ files: [URL], takenAt: Date) async throws {
        switch ProcessInfo.processInfo.environment["FFFILM_CAMERA_SAVE"] {
        case "failed": throw CameraPhotoError.storage
        case "rejectPrints" where files.count != 1 || files.first?.lastPathComponent != CameraSignal.proRAW.originalName:
            throw CameraPhotoError.storage
        case "unknown":
            // Only signal after the real queue has committed the in-flight
            // marker. The test terminates the process before our reply.
            awaitingReply = true
            defer { awaitingReply = false }
            try await Task.sleep(for: .seconds(3600))
        default: break
        }
        let output = root.appendingPathComponent("test-photos").appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for file in files {
            try FileManager.default.copyItem(at: file, to: output.appendingPathComponent(file.lastPathComponent))
        }
    }
}
#endif
