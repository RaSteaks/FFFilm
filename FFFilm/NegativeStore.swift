#if os(iOS)
import SwiftUI
import PhotosUI
import AVFoundation
import CoreTransferable

/// Transfer photos as files, avoiding a whole-file Data copy for large images.
nonisolated struct NegativePhoto: Transferable, Sendable {
    let url: URL
    let sourceName: String
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) { received in
            NegativePhoto(url: try NegativeRenderer.copiedFile(received.file), sourceName: received.file.lastPathComponent)
        }
    }
}

/// Video invalidation is confined to the canvas, not the surrounding SwiftUI controls.
@MainActor @Observable
final class NegativeImageState {
    var original: CGImage?
    var positive: CGImage?
    // Only the canvas observes full-rate camera sources; controls observe workflow changes.
    var cameraImage: CIImage?
    @ObservationIgnored var cameraSessionID: UUID?
    var loupe: CGImage?

    /// Memory pressure can cap a requested upgrade below the already displayed tier.
    /// Keep each comparison variant's best bitmap; equal tiers also avoid needless swaps.
    func publishSharper(_ image: CGImage, positive isPositive: Bool) {
        let current = isPositive ? positive : original
        if let current, max(image.width, image.height) <= max(current.width, current.height) { return }
        if isPositive { positive = image } else { original = image }
    }
}

// New workflow notices resolve through AppText using the current app language.
@MainActor @Observable
final class NegativeStore {
    private(set) var asset: NegativeAsset?
    private(set) var externalOpenID: UUID?
    @ObservationIgnored private var pendingExternalFile: NegativeExternalFile?
    let imageState = NegativeImageState()
    private var positive: CGImage? {
        get { imageState.positive }
        set { imageState.positive = newValue }
    }
    @ObservationIgnored private var latestCameraAsset: NegativeAsset?
    private(set) var inputType: FilmPreviewInput
    @ObservationIgnored private let defaults: UserDefaults?
    private static let inputPreference = "fffilm.film-preview-input-type"
    private(set) var base: NegativeBase?
    private(set) var candidate: NegativeBase?
    private(set) var isCamera = false
    private(set) var live = false
    private(set) var sampling = false
    // Workflow decisions use phases; localization keys are presentation only.
    enum Phase: String {
        case loading = "negative.loading"
        case cameraStarting = "negative.cameraStarting"
        case locking = "negative.locking"
        case rendering = "negative.rendering"
        case exporting = "negative.exporting"
        case savingPhotos = "negative.photos.saving"

        func acceptsCameraFrame(frozenForSampling: Bool) -> Bool {
            switch self {
            case .cameraStarting: return !frozenForSampling
            case .locking: return frozenForSampling
            case .loading, .rendering, .exporting, .savingPhotos: return false
            }
        }
    }
    private(set) var phase: Phase?
    var busy: String? { phase?.rawValue }
    private(set) var candidateBusy = false
    /// Belongs to the displayed source. A failed or cancelled replacement keeps its look.
    var filmLook = CameraFilmLook.neutral
    let lookPreferences: FilmLookPreferences
    private(set) var isComparingOriginal = false
    /// Calibration determines inversion. Sampling and temporary comparison always show the input.
    var showsPositive: Bool { base != nil && !isComparingOriginal && !sampling && phase != .locking }
    var point = CGPoint(x: 0.5, y: 0.5)
    var error: String? {
        didSet { hasDisplayFailure = false }
    }
    @ObservationIgnored private var hasDisplayFailure = false
    var share: NegativeShare?
    private(set) var exportProgress = 0.0
    var outputName = ""
    private func exportUpdates(for id: UUID) -> @Sendable (Double) -> Void {
        { [weak self] value in
            Task { @MainActor [weak self] in
                guard let self, self.revision == id, self.phase == .exporting,
                      value > self.exportProgress else { return }
                self.exportProgress = value
            }
        }
    }
    var photoNotice: String?
    private(set) var photoAccessDenied = false
    var cameraDenied = false
    private(set) var sampleError: String?
    private(set) var paused = false
    private(set) var captureLocked = false
    private(set) var cameraSettings = NegativeCameraSettings()
    private(set) var cameraConfiguration: NegativeCameraConfiguration?
    private(set) var macroActive = false
    private(set) var needsCameraResampling = false
    private(set) var focusPoint: CGPoint?
    /// Long-side pixels the current zoom demands of the displayed file bitmap.
    @ObservationIgnored private(set) var displayLimit: CGFloat = 1800
    @ObservationIgnored private var focusFeedback: Task<Void, Never>?
    @ObservationIgnored private let renderer = NegativeRenderer()
    @ObservationIgnored private let photoLibrary: any NegativePhotoSaving
    @ObservationIgnored private let camera: any NegativeCameraCapture
    @ObservationIgnored private var operation: Task<Void, Never>?
    @ObservationIgnored private var displayTask: Task<Void, Never>?
    @ObservationIgnored private var sampleTask: Task<Void, Never>?
    @ObservationIgnored private var revision = UUID()
    @ObservationIgnored private var sampleRevision = UUID()
    @ObservationIgnored private var cameraRevision = UUID()
    @ObservationIgnored private var calibrationID: UUID?
    @ObservationIgnored private var beforeSamplingLive = false

    init(camera: any NegativeCameraCapture = NegativeCamera(), photoLibrary: (any NegativePhotoSaving)? = nil,
         defaults: UserDefaults? = nil, lookPreferences: FilmLookPreferences? = nil) {
        self.photoLibrary = photoLibrary ?? NegativePhotoLibrary()
        self.camera = camera
        self.defaults = defaults
        self.lookPreferences = lookPreferences ?? .shared
        inputType = defaults?.string(forKey: Self.inputPreference).flatMap(FilmPreviewInput.init(rawValue:)) ?? .colorNegative
    }

    var displayed: CGImage? { showsPositive ? positive ?? imageState.original : imageState.original }
    var canChangeInputType: Bool { !sampling && busy == nil }
    private var exportContent: FilmExportContent? {
        guard canChangeInputType, isCamera ? latestCameraAsset != nil : asset != nil else { return nil }
        return inputType.exportContent(base: base)
    }
    var canExport: Bool { exportContent != nil }

    // Comparison is transient. Snapshot the selected look and intensity before
    // freezing the frame or awaiting a Photos permission dialog.
    private var exportStyle: NegativeExportStyle {
        let strength = lookPreferences[filmLook]
        guard filmLook != .neutral, strength > 0 else { return .standard }
        return .film(filmLook, strength: strength)
    }

    var exportsOriginal: Bool {
        guard inputType == .slide else { return false }
        if case .standard = exportStyle { return true }
        return false
    }

    var hasSourceSignal: Bool { inputType == .slide && asset?.filePixels?.isSceneReferred == true }

    var canAdjustCamera: Bool { isCamera && live && busy == nil && !sampling && cameraConfiguration != nil }

    func setComparingOriginal(_ comparing: Bool) {
        guard comparing != isComparingOriginal else { return }
        if comparing, asset == nil || sampling || phase != nil { return }
        isComparingOriginal = comparing
        // The other cached bitmap may predate the current pinch zoom.
        sharpenDisplay(target: displayLimit)
    }

    func setInputType(_ type: FilmPreviewInput) {
        guard canChangeInputType, inputType != type else { return }
        displayTask?.cancel()
        revision = UUID()
        inputType = type
        filmLook = .neutral
        defaults?.set(type.rawValue, forKey: Self.inputPreference)
        resetDisplayFailure()
        // A material change starts uncalibrated even if the new roll uses the same lens.
        // Keep the current source/freeze state; only the optical lock and derived pixels expire.
        base = nil; positive = nil; candidate = nil; sampleError = nil
        captureLocked = false; needsCameraResampling = false; isComparingOriginal = false
        if isCamera { camera.setBase(nil) }
        // The discarded positive may have been the only bitmap sharpened at this zoom.
        sharpenDisplay(target: displayLimit)
    }

    func reportImportError(_ error: Error) {
        // Picker cancellation is not an import failure, including provider cancellation.
        let cocoa = error as NSError
        guard !(error is CancellationError),
              !(cocoa.domain == NSCocoaErrorDomain && cocoa.code == NSUserCancelledError) else { return }
        self.error = error.localizedDescription
    }

    /// Capture security access while handling the system URL, before any asynchronous work.
    func openExternalFile(_ url: URL) {
        externalOpenID = UUID()
        share = nil; photoNotice = nil
        guard url.isFileURL else {
            error = AppText.localized("negative.error.decode")
            return
        }
        let file = NegativeExternalFile(url)
        if phase == .savingPhotos {
            // A submitted Photos write must finish; the latest incoming file wins.
            pendingExternalFile = file
        } else {
            importExternalFile(file)
        }
    }

    private func importExternalFile(_ file: NegativeExternalFile) {
        cancelSampling()
        importImage { [renderer] in
            // Retain the security scope until the renderer has made and decoded its copy.
            defer { withExtendedLifetime(file) {} }
            return try await renderer.load(file.url)
        }
    }

    func loadFile(_ url: URL) { importImage { [renderer] in try await renderer.load(url) } }
    func loadPhoto(_ item: PhotosPickerItem) {
        importImage { [renderer] in
            guard let photo = try await item.loadTransferable(type: NegativePhoto.self) else { throw NegativeFailure(key: "negative.error.decode") }
            // Transfer the app-owned copy to the renderer, including cleanup on failure.
            return try await renderer.load(owned: photo.url, sourceName: photo.sourceName)
        }
    }

    private func importImage(_ load: @escaping () async throws -> NegativeAsset) {
        cancelWork()
        freeze()
        let id = revision
        phase = .loading; error = nil
        operation = Task {
            do {
                let result = try await load()
                guard !Task.isCancelled, revision == id else { return }
                camera.stop(); cameraRevision = UUID()
                outputName = result.sourceName.map { URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent } ?? ""
                asset = result; imageState.original = result.preview; imageState.cameraImage = nil
                filmLook = .neutral
                latestCameraAsset = nil; positive = nil; base = nil; candidate = nil
                captureLocked = false; needsCameraResampling = false; calibrationID = nil
                isCamera = false; live = false; paused = false; sampling = false; displayLimit = 1800; isComparingOriginal = false
            } catch {
                if revision == id && !Task.isCancelled { reportImportError(error) }
            }
            if revision == id { phase = nil }
        }
    }

    func startCamera() {
        cancelWork(); error = nil; cameraDenied = false
        // Invalidate old configuration callbacks before the permission await can yield.
        cameraRevision = UUID()
        let requestedSettings = cameraSettings
        focusFeedback?.cancel(); focusPoint = nil
        macroActive = false; needsCameraResampling = false; calibrationID = nil
        let id = revision
        phase = .cameraStarting
        operation = Task {
            let granted = await camera.requestAccess()
            guard revision == id, !Task.isCancelled else { return }
            guard granted else { cancelWork(); cameraDenied = true; error = AppText.localized("negative.error.permission"); return }
            let generation = UUID(); cameraRevision = generation
            // A new configuration invalidates the previous camera lock immediately.
            // An imported file keeps its calibration until a camera frame replaces it.
            if isCamera { base = nil; captureLocked = false }
            camera.start(settings: requestedSettings, onConfiguration: { [weak self] configuration in
                Task { @MainActor [weak self] in
                    guard let self, self.cameraRevision == generation else { return }
                    self.cameraConfiguration = configuration
                    self.cameraSettings = configuration.settings
                }
            }) { [weak self] frame, acknowledge in
                Task { @MainActor [weak self] in
                    defer { acknowledge() }
                    guard let self, self.cameraRevision == generation,
                          self.live || self.phase == .cameraStarting else { return }
                    if let phase = self.phase, !phase.acceptsCameraFrame(frozenForSampling: frame.frozenForSampling) { return }
                    if self.phase == .cameraStarting {
                        if !self.isCamera { self.outputName = ""; self.filmLook = .neutral }
                        self.base = nil; self.positive = nil; self.candidate = nil; self.sampling = false
                        self.isComparingOriginal = false; self.captureLocked = false
                        self.isCamera = true; self.live = true; self.paused = false
                    }
                    self.macroActive = frame.isMacro
                    if let previous = self.calibrationID, let current = frame.calibrationID, previous != current {
                        // Switching into or out of macro changes the optical/color pipeline.
                        self.needsCameraResampling = self.needsCameraResampling || self.base != nil
                        self.base = nil; self.positive = nil; self.isComparingOriginal = false; self.captureLocked = false
                    }
                    self.calibrationID = frame.calibrationID
                    self.latestCameraAsset = frame.asset
                    if self.asset?.width != frame.asset.width || self.asset?.height != frame.asset.height || self.asset?.fileURL != nil || frame.frozenForSampling {
                        self.asset = frame.asset
                    }
                    self.imageState.original = frame.asset.preview
                    self.imageState.cameraSessionID = generation
                    self.imageState.cameraImage = frame.asset.image
                    self.phase = nil
                    if frame.frozenForSampling { self.live = false; self.captureLocked = true; self.beginSampling() }
                }
            } onError: { [weak self] key in
                Task { @MainActor [weak self] in
                    guard let self, self.cameraRevision == generation else { return }
                    if self.isCamera {
                        self.suspend()
                        self.base = nil; self.positive = nil; self.camera.setBase(nil)
                    } else {
                        // Startup failed before replacing the document. Ignore late frames.
                        self.cancelWork()
                    }
                    self.error = AppText.key(key)
                }
            }
        }
    }

    func selectBase(at selected: CGPoint = CGPoint(x: 0.5, y: 0.5)) {
        guard inputType.requiresBase, asset != nil, busy == nil, !sampling,
              selected.x.isFinite, selected.y.isFinite,
              (0...1).contains(selected.x), (0...1).contains(selected.y) else { return }
        // Preserve a tap in source coordinates while exposure and white balance lock.
        isComparingOriginal = false
        point = selected
        beforeSamplingLive = live
        if isCamera && live {
            phase = .locking
            camera.sampleWhenLocked()
        } else {
            // Manual freeze and error recovery must sample the visible latest source.
            if isCamera, let latestCameraAsset { asset = latestCameraAsset }
            beginSampling()
        }
    }

    private func beginSampling() {
        sampling = true; candidate = nil; sampleError = nil
        sampleAtPoint()
    }

    func selectSamplePoint(_ selected: CGPoint) {
        guard sampling, busy == nil else { return }
        point = selected
        sampleAtPoint()
    }

    func sampleAtPoint() {
        guard sampling, busy == nil, let asset else { return }
        sampleTask?.cancel()
        let id = UUID(); sampleRevision = id
        let selected = point
        candidate = nil; sampleError = nil; candidateBusy = true
        imageState.loupe = nil
        sampleTask = Task {
            do {
                // Render just the source region, including when no CPU preview bitmap exists.
                let loupe = try await renderer.loupe(asset, point: selected)
                guard !Task.isCancelled, sampleRevision == id, sampling else { return }
                imageState.loupe = loupe
                let value = try await renderer.sample(asset, point: selected)
                guard !Task.isCancelled, sampleRevision == id, sampling else { return }
                candidate = value
            } catch {
                if !Task.isCancelled && sampleRevision == id { sampleError = error.localizedDescription }
            }
            if sampleRevision == id { candidateBusy = false }
        }
    }

    func moveSample(x: CGFloat, y: CGFloat) {
        selectSamplePoint(CGPoint(x: min(0.98, max(0.02, point.x + x)), y: min(0.98, max(0.02, point.y + y))))
    }

    func confirmBase() {
        guard inputType.requiresBase, sampling, let candidate, let asset, busy == nil else { return }
        let id = revision
        phase = .rendering
        operation = Task {
            do {
                // Live and frozen camera comparison is evaluated directly by the GPU surface.
                let result = isCamera ? nil : try await renderer.render(asset, base: candidate, monochrome: inputType == .monochromeNegative, limit: displayLimit)
                guard revision == id, !Task.isCancelled else { return }
                // Keep the user's look; its input now becomes this calibrated positive.
                base = candidate; positive = result; sampling = false
                needsCameraResampling = false
                // Only the sampled RGB values persist for this capture session, not a frame history.
                camera.setBase(candidate)
                if isCamera && beforeSamplingLive && captureLocked && !paused { live = true; camera.freeze(false) }
            } catch { if revision == id && !Task.isCancelled { self.error = error.localizedDescription } }
            if revision == id { phase = nil }
        }
    }

    /// The zoom view reports the bitmap long side the current zoom needs. File previews
    /// re-render at that tier (bounded by the source size and the memory budget); camera
    /// frames already arrive at capture resolution and ignore the demand.
    func displayNeeds(_ limit: CGFloat) {
        guard limit.isFinite, limit > 0, let asset else { return }
        sharpenDisplay(target: min(limit, CGFloat(max(asset.width, asset.height))))
    }

    /// Debounced so one render follows a settled pinch instead of every intermediate zoom step.
    private func sharpenDisplay(target: CGFloat) {
        guard !sampling, busy == nil, asset?.filePixels != nil, target > 0,
              let shown = displayed,
              target > CGFloat(max(shown.width, shown.height)) * 1.15 else { return }
        displayLimit = max(displayLimit, target)
        displayTask?.cancel()
        let id = revision, wanted = target
        displayTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            guard let self, self.revision == id, !Task.isCancelled,
                  let asset = self.asset, asset.filePixels != nil,
                  !self.sampling, self.busy == nil,
                  let shown = self.displayed,
                  wanted > CGFloat(max(shown.width, shown.height)) else { return }
            do {
                if self.showsPositive, let base = self.base {
                    let result = try await self.renderer.render(asset, base: base, monochrome: self.inputType == .monochromeNegative, limit: wanted)
                    // Actor work can finish after cancellation or a new source/calibration.
                    guard !Task.isCancelled, self.revision == id, self.base == base else { return }
                    self.imageState.publishSharper(result, positive: true)
                } else {
                    let result = try await self.renderer.filePreview(asset, limit: wanted)
                    guard !Task.isCancelled, self.revision == id else { return }
                    self.imageState.publishSharper(result, positive: false)
                }
            } catch {
                // Keep the current tier; the next zoom demand retries with a fresh budget.
            }
        }
    }

    func cancelSampling() {
        let shouldResume = sampling && isCamera && beforeSamplingLive && !paused
        sampleTask?.cancel(); sampleRevision = UUID(); candidateBusy = false
        sampling = false; candidate = nil; sampleError = nil; imageState.loupe = nil
        if shouldResume {
            // The first sample locks AE/AWB before confirmation. Abandoning it
            // releases those locks, while cancelling a resample keeps the old base.
            if base == nil {
                captureLocked = false
                camera.setBase(nil)
            }
            live = true; camera.freeze(false)
        }
    }

    func freeze() {
        if isCamera { live = false; if let latestCameraAsset { asset = latestCameraAsset }; camera.freeze(true) }
    }
    func resume() {
        if paused { startCamera() }
        else {
            // A manually frozen auto-exposed frame is valid only as a static preview.
            if !captureLocked { base = nil; positive = nil; camera.setBase(nil) }
            live = true; camera.freeze(false)
        }
    }
    func focus(_ point: CGPoint) {
        guard canAdjustCamera, cameraConfiguration?.supportsFocus == true,
              NegativeFocusCoordinates.sensorPoint(point, rotation: 0) != nil else { return }
        camera.focus(point)
        // This reticle acknowledges the requested point, not a claim that focus has completed.
        focusPoint = point; focusFeedback?.cancel()
        focusFeedback = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(1.5)) } catch { return }
            self?.focusPoint = nil
        }
    }
    func displayFailed() {
        if isCamera { suspend() }
        error = AppText.localized("negative.error.render")
        hasDisplayFailure = true
    }

    func resetDisplayFailure() {
        // Returning to the file bitmap can recover a GPU display failure. Preserve
        // any independent import/export error that arrived after the failed draw.
        if hasDisplayFailure { error = nil }
    }
    func setCameraLens(_ id: String) {
        guard canAdjustCamera, cameraConfiguration?.lenses.contains(where: { $0.id == id }) == true, id != cameraSettings.lensID else { return }
        cameraSettings.lensID = id
        startCamera()
    }
    func setCameraResolution(_ resolution: NegativeResolution) {
        guard canAdjustCamera, cameraConfiguration?.resolutions.contains(resolution) == true, resolution != cameraSettings.resolution else { return }
        cameraSettings.resolution = resolution
        startCamera()
    }
    func rotate(_ orientation: UIDeviceOrientation) {
        let angle: CGFloat
        switch orientation {
        case .portrait: angle = 90
        case .portraitUpsideDown: angle = 270
        case .landscapeLeft: angle = 0
        case .landscapeRight: angle = 180
        default: return
        }
        camera.rotate(angle)
    }

    func export(_ format: NegativeFormat, originalSignal: Bool = false) {
        guard let content = exportContent else { return }
        guard !originalSignal || (hasSourceSignal && format == .tiff) else { return }
        let style: NegativeExportStyle = originalSignal ? .sourceSignal : exportStyle
        freeze()
        guard let asset else { return }
        let id = revision
        exportProgress = 0; phase = .exporting; error = nil
        operation = Task {
            do {
                let url = try await renderer.export(asset, content: content, format: format, name: outputName, style: style, progress: exportUpdates(for: id))
                guard revision == id, !Task.isCancelled else { try? FileManager.default.removeItem(at: url); return }
                share = NegativeShare(url: url)
            } catch { if revision == id && !Task.isCancelled { self.error = error.localizedDescription } }
            if revision == id { phase = nil }
        }
    }

    /// Save the committed positive or slide at source dimensions, regardless of comparison or zoom.
    func saveToPhotos() {
        guard let content = exportContent else { return }
        let style = exportStyle
        freeze()
        guard let asset else { return }
        let id = revision
        exportProgress = 0; phase = .exporting; error = nil; photoNotice = nil; photoAccessDenied = false
        operation = Task {
            defer {
                if revision == id {
                    phase = nil
                    if let file = pendingExternalFile {
                        pendingExternalFile = nil
                        importExternalFile(file)
                    }
                }
            }
            let granted = await photoLibrary.requestAccess()
            guard revision == id, !Task.isCancelled else { return }
            guard granted else {
                photoAccessDenied = true
                photoNotice = AppText.localized("negative.photos.denied")
                return
            }
            do {
                let url = try await renderer.export(asset, content: content, format: .jpg, name: outputName, style: style, progress: exportUpdates(for: id))
                defer { try? FileManager.default.removeItem(at: url) }
                guard revision == id, !Task.isCancelled else { return }
                // Once handed to Photos the transaction cannot be cancelled. Keep the
                // busy state (also across backgrounding) until completion to prevent duplicates.
                phase = .savingPhotos
                try await photoLibrary.save(url)
                if case .original = content, case .standard = style {
                    photoNotice = asset.filePixels?.isSceneReferred == true
                        ? AppText.localized("negative.photos.sdrSaved") : AppText.localized("negative.photos.originalSaved")
                } else {
                    photoNotice = AppText.localized("negative.photos.saved")
                }
            } catch {
                if revision == id && !Task.isCancelled {
                    photoNotice = AppText.localized("negative.photos.failed") + "\n" + error.localizedDescription
                }
            }
        }
    }

    func cancelWork() {
        guard phase != .savingPhotos else { return }
        let discardLock = phase == .locking && base == nil
        if phase == .cameraStarting {
            cameraRevision = UUID(); camera.stop()
            paused = isCamera || asset == nil
            captureLocked = false
        }
        operation?.cancel(); operation = nil
        displayTask?.cancel()
        revision = UUID(); phase = nil
        if isCamera { freeze() }
        // Cancel the pending lock on the capture queue before releasing AE/AWB.
        if discardLock { camera.setBase(nil) }
    }
    func suspend() {
        setComparingOriginal(false)
        focusFeedback?.cancel(); focusPoint = nil
        // File operations and committed exports belong to the workspace and can finish offscreen.
        // A stopped capture pipeline cannot certify a new exposure, but its last frozen pixels
        // and their base still form a valid static image.
        if phase == .cameraStarting {
            cancelWork()
            error = AppText.key("negative.interrupted")
            return
        }
        guard isCamera else { return }
        paused = true
        if phase == .locking {
            cancelWork()
            error = AppText.key("negative.interrupted")
        }
        freeze(); cancelSampling()
        cameraRevision = UUID(); camera.stop()
        live = false; captureLocked = false
    }
}

/// The share sheet retains its file through the system's asynchronous read lifetime.
nonisolated final class NegativeShare: Identifiable, @unchecked Sendable {
    let id = UUID()
    let url: URL
    init(url: URL) { self.url = url }
    deinit { try? FileManager.default.removeItem(at: url) }
}
#endif
