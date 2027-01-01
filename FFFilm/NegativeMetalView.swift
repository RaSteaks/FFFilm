#if os(iOS)
import CoreImage
import MetalKit
import OSLog

/// On-demand, color-managed camera display. No timer, CGImage readback, or frame history.
final class NegativeMetalView: MTKView, MTKViewDelegate {
    private let worker: NegativeMetalRenderer?
    private var input: NegativeMetalRenderer.Input?
    private var appearance = NegativeMetalRenderer.Appearance()
    private var load = FinderLoad()
    private var revision: UInt64 = 0
    private var sourceGeneration: UInt64 = 0
    private var inFlight = false
    private var reportedFailure = false
    private var pendingHistogram: CameraHistogram?
    var failed: (() -> Void)?
    var frameCompleted: ((TimeInterval) -> Void)?
    var firstPresentation: (@Sendable () -> Void)?
    var fieldPresented: ((UUID) -> Void)?
    var histogramUpdated: ((CameraHistogram) -> Void)?

    init(worker: NegativeMetalRenderer?) {
        self.worker = worker
        super.init(frame: .zero, device: worker?.device)
        // A linear half-float drawable avoids a second 8-bit quantization of the negative.
        colorPixelFormat = .rgba16Float
        (layer as? CAMetalLayer)?.colorspace = worker?.displaySpace ?? NegativePixels.linear
        // One submitted job only needs double buffering, including when inspecting 4K detail.
        (layer as? CAMetalLayer)?.maximumDrawableCount = 2
        framebufferOnly = false
        autoResizeDrawable = false
        isPaused = true; enableSetNeedsDisplay = true
        isUserInteractionEnabled = false
        delegate = self
    }
    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Hiding an MTKView alone leaves its last CI graph holding a camera
    /// buffer. An in-flight command already retains its own input until done.
    func clear() {
        guard input != nil else { return }
        input = nil
        load = FinderLoad()
        pendingHistogram = nil
        sourceGeneration &+= 1
        revision &+= 1
    }

    func show(_ input: NegativeMetalRenderer.Input, base: NegativeBase?, look: CameraFilmLook, strength: Double = 1,
              monochrome: Bool = false, live: Bool = false, histogram: CameraHistogram? = nil,
              finderScale: CGFloat? = nil) {
        if self.input?.sessionID != input.sessionID { clear() }
        // Only the live negative camera develops here. The full-screen photo
        // finder already chose a quality tier upstream. Freezing restores detail.
        let adaptive = live && look != .neutral && strength > 0
        let next = NegativeMetalRenderer.Appearance(base: base, look: look, strength: strength,
                                                     monochrome: monochrome, adaptive: adaptive,
                                                     quality: adaptive ? load.limit() : .normal)
        // Size the drawable before a direct submission. Submitting once at
        // the previous size would be visible on the first frame of a new crop.
        let resized = finderScale.map { resize(input.image, zoom: 1, displayScale: $0) } ?? false
        guard resized || self.input?.image !== input.image || self.input?.transition != input.transition ||
              self.input?.isCroppedFinder != input.isCroppedFinder || appearance != next else { return }
        // A busy display may coalesce multiple source frames. Retain the
        // latest low-rate reading until a frame of this crop is submitted.
        if !input.isCroppedFinder { pendingHistogram = nil }
        else if let histogram { pendingHistogram = histogram }
        reportedFailure = false
        self.input = input
        appearance = next
        requestDisplay()
    }

    func updateResolution(zoom: CGFloat, displayScale: CGFloat) {
        guard let source = input?.image, resize(source, zoom: zoom, displayScale: displayScale) else { return }
        requestDisplay()
    }

    private func resize(_ source: CIImage, zoom: CGFloat, displayScale: CGFloat) -> Bool {
        guard bounds.width > 0, bounds.height > 0 else { return false }
        var scale = min(1, max(bounds.width / source.extent.width, bounds.height / source.extent.height)
                        * max(1, displayScale) * zoom)
        // Preserve source detail during an explicit zoom inspection.
        if zoom <= 1, appearance.quality != .normal, let limit = appearance.quality.longEdge {
            scale = min(scale, limit / max(source.extent.width, source.extent.height))
        }
        let size = CGSize(width: max(1, (source.extent.width * scale).rounded()),
                          height: max(1, (source.extent.height * scale).rounded()))
        guard drawableSize != size else { return false }
        drawableSize = size
        return true
    }

    private func requestDisplay() {
        revision &+= 1
        if case .finder = input, window != nil, !bounds.isEmpty {
            // The display queue obtains the drawable asynchronously. If the
            // GPU is busy complete() submits just the newest revision.
            submitLatest()
            return
        }
        setNeedsDisplay()
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    struct Submission: Sendable {
        fileprivate let revision: UInt64
        fileprivate let generation: UInt64
        fileprivate let appearance: NegativeMetalRenderer.Appearance
        fileprivate let transition: UUID?
        fileprivate let began: TimeInterval
        fileprivate let histogram: CameraHistogram?
    }

    func draw(in view: MTKView) {
        submitLatest()
    }

    private func submitLatest() {
        guard !inFlight, !reportedFailure, let input, window != nil,
              drawableSize.width > 0, drawableSize.height > 0 else { return }
        guard let worker else { reportFailure(); return }
        let surface: NegativeMetalRenderer.Surface
        if case .finder = input {
            // nextDrawable can wait for the compositor. Acquire it on the
            // display queue, leaving the main thread free to accept new frames.
            guard let layer = layer as? CAMetalLayer else { reportFailure(); return }
            surface = .finder(layer)
        } else {
            guard let drawable = currentDrawable else { return }
            surface = .workbench(drawable)
        }
        // One GPU job plus the latest source only: a busy GPU never builds a stale-frame queue.
        let submission = beginSubmission()
        worker.render(input, appearance: submission.appearance, surface: surface) { [weak self] result in
            Task { @MainActor [weak self] in self?.complete(submission, result: result) }
        }
    }

    func beginSubmission() -> Submission {
        inFlight = true
        defer { pendingHistogram = nil }
        return Submission(revision: revision, generation: sourceGeneration, appearance: appearance,
                          transition: input?.transition, began: CACurrentMediaTime(), histogram: pendingHistogram)
    }

    func complete(_ submission: Submission, result: NegativeMetalRenderer.Result) {
        inFlight = false
        guard let input else { return }
        defer {
            if revision != submission.revision, !reportedFailure {
                // A newer finder frame arrived during rendering. Submit it now
                // instead of waiting for another UIKit display cycle.
                if case .finder = self.input { submitLatest() } else { setNeedsDisplay() }
            }
        }
        // A failed buffer from the old lens must not stop the new session
        // or feed its latency into the new session's quality control.
        guard submission.generation == sourceGeneration else { return }
        if case .file = input, revision != submission.revision { return }
        switch result {
        case .unavailable: return
        case .failed: break
        case .rendered(let frame):
            // A cleared lens can no longer present, even if acquiring its
            // drawable took longer than the whole session change.
            if let frame {
                let completion = firstPresentation
                firstPresentation = nil
                #if targetEnvironment(simulator)
                // The simulator's MTLDrawable has no presentation handler.
                frame.drawable.present()
                completion?()
                #else
                if let completion { frame.drawable.addPresentedHandler { _ in completion() } }
                frame.drawable.present()
                #endif
            }
        }
        let elapsed = CACurrentMediaTime() - submission.began
        if submission.appearance.adaptive { load.observe(duration: elapsed) }
        frameCompleted?(elapsed)
        if case .rendered = result {
            if let transition = submission.transition { fieldPresented?(transition) }
            if input.isCroppedFinder, let histogram = submission.histogram { histogramUpdated?(histogram) }
        } else if appearance == submission.appearance {
            // Newer live frames must not hide a persistent render failure.
            reportFailure()
        }
    }

    private func reportFailure() {
        guard !reportedFailure else { return }
        reportedFailure = true
        failed?()
    }
}

/// All CI graph encoding/context initialization runs away from the UI and capture queues.
nonisolated final class NegativeMetalRenderer: @unchecked Sendable {
    /// A file tier owns its exact image. A new live frame cannot accidentally
    /// reuse a cached print from a different source with the same dimensions.
    enum Input {
        case frame(CIImage, sessionID: UUID? = nil)
        case finder(CIImage, sessionID: UUID, transition: UUID? = nil)
        case file(FileFilmPreview)

        var sessionID: UUID? {
            switch self {
            case .frame(_, let id): id
            case .finder(_, let id, _): id
            case .file: nil
            }
        }

        var transition: UUID? {
            if case .finder(_, _, let id) = self { return id }
            return nil
        }

        var isCroppedFinder: Bool {
            if case .finder(_, _, nil) = self { return true }
            return false
        }

        var image: CIImage {
            switch self {
            case .frame(let source, _), .finder(let source, _, _): source
            case .file(let preview): preview.source
            }
        }
    }

    struct Appearance: Equatable, Sendable {
        var base: NegativeBase?
        var look = CameraFilmLook.neutral
        var strength = 1.0
        var monochrome = false
        var adaptive = false
        var quality = FinderQuality.normal
    }

    enum Surface {
        case finder(CAMetalLayer)
        case workbench(CAMetalDrawable)
    }

    /// Only the display queue writes this drawable. Main may present it
    /// once or drop it if its session has already been replaced.
    struct FinderFrame: @unchecked Sendable {
        let drawable: CAMetalDrawable
    }

    enum Result: Sendable {
        // The workbench presents in its own command buffer.
        case rendered(FinderFrame? = nil)
        case unavailable
        case failed
    }

    /// Only this canvas's serial queue acquires finder drawables and updates
    /// the optional file cache. All view and layer configuration stays on main.
    private struct Target: @unchecked Sendable {
        let surface: Surface
        let input: Input

        func invalidate() {
            if case .file(let preview) = input { preview.invalidate() }
        }
    }
    private let queue = DispatchQueue(label: "FFFilm.negative.display", qos: .userInitiated)
    private let commands: MTLCommandQueue
    private let workingSpace: CGColorSpace
    private let workingFormat: CIFormat
    let displaySpace: CGColorSpace
    var device: MTLDevice { commands.device }
    private var context: CIContext?
    private let film = FilmPhotoRenderer()
    #if DEBUG
    private let log = Logger(subsystem: "com.rasteaks.FFFilm", category: "NegativeCameraDisplay")
    private var logStart = CACurrentMediaTime()
    private var completedFrames = 0
    private var gpuSeconds: Double = 0
    private var drawableSeconds: Double = 0
    #endif

    init?(workingSpace: CGColorSpace = NegativePixels.linear, displaySpace: CGColorSpace = NegativePixels.linear,
          workingFormat: CIFormat = .RGBAf) {
        guard let device = MTLCreateSystemDefaultDevice(), let commands = device.makeCommandQueue() else { return nil }
        self.commands = commands
        self.workingSpace = workingSpace
        self.workingFormat = workingFormat
        self.displaySpace = displaySpace
    }

    // Only the serial display queue creates or accesses this context.
    private func renderContext() -> CIContext {
        if let context { return context }
        let created = CIContext(mtlCommandQueue: commands, options: [
            .workingColorSpace: workingSpace, .workingFormat: workingFormat, .cacheIntermediates: false
        ])
        context = created
        return created
    }

    /// Metal device discovery and command queue creation can be expensive
    /// on a cold launch. Only the eventual MTKView belongs on the main actor.
    @concurrent static func finder(stock: FilmStock?) async -> NegativeMetalRenderer? {
        let renderer = NegativeMetalRenderer(workingSpace: CameraColor.working, displaySpace: CameraColor.drawable,
                                             workingFormat: .RGBAh)
        if let stock { renderer?.prepareFinder(stock: stock) }
        return renderer
    }

    /// Compile the initial film graph on the actual finder context while
    /// the camera starts. No camera buffer or onscreen drawable is needed.
    func prepareFinder(stock: FilmStock) {
        queue.async { [weak self] in
            guard let self else { return }
            do {
                try autoreleasepool {
                    try Self.prepareFinder(stock: stock, device: self.device, context: self.renderContext())
                }
            } catch {
                // Preparation is optional. The first live draw still goes
                // through normal error handling and can recover from pressure.
                #if DEBUG
                log.warning("Film preparation failed, retrying on the first frame: \(error.localizedDescription)")
                #endif
            }
        }
    }

    static func prepareFinder(stock: FilmStock, device: MTLDevice, context: CIContext) throws {
        let target = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: 192, height: 128,
                                                               mipmapped: false)
        target.storageMode = .private
        target.usage = [.shaderRead, .shaderWrite, .renderTarget]
        guard let texture = device.makeTexture(descriptor: target) else { throw CameraPhotoError.processing }
        let destination = CIRenderDestination(mtlTexture: texture, commandBuffer: nil)
        destination.colorSpace = CameraColor.drawable
        destination.alphaMode = .premultiplied
        destination.isFlipped = true
        let patch = CIImage(color: CIColor(red: 0.18, green: 0.18, blue: 0.18))
            .cropped(to: CGRect(x: 0, y: 0, width: target.height, height: target.width))
        let recipe = PhotoRecipe(stock: stock, aspect: .classic, portrait: true, mirror: false,
                                 savePlain: false, saveOriginal: false, seed: 0)
        let image = try FilmPhotoRenderer().finderImage(patch, recipe: recipe, quality: .normal).oriented(.left)
        try context.prepareRender(image, from: image.extent, to: destination, at: .zero)
    }

    /// Shared by onscreen and offscreen verification, with the same floating-point inversion.
    static func displayImage(_ input: Input, appearance: Appearance, size: CGSize,
                             film: FilmPhotoRenderer = FilmPhotoRenderer(),
                             prepare: ((CIImage) throws -> CIImage?)? = nil) throws -> CIImage {
        let image = input.image
        let extent = image.extent
        let source = extent.origin == .zero ? image : image.transformed(
            by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
        // Match file previews: invert at source precision, then style the display pixels.
        // Applying a nonlinear curve before reduction changes the tone of fine detail.
        let display = NegativePixels.displayInput(source, base: appearance.base, monochrome: appearance.monochrome,
                                                  sx: size.width / extent.width, sy: size.height / extent.height)
        switch input {
        case .finder:
            // CameraSurface supplies the developed picture. The static rails
            // animate independently above this surface.
            return display
        case .file(let preview):
            return try preview.image(display, look: appearance.look, strength: appearance.strength,
                                     size: size, film: film, prepare: prepare)
        case .frame:
            return try film.applyLook(appearance.look, to: display, strength: appearance.strength,
                                      frameSize: size, quality: appearance.quality, sourceAspect: extent.width / extent.height)
        }
    }

    @discardableResult
    static func encode(_ input: Input, appearance: Appearance,
                       texture: MTLTexture, context: CIContext, command: MTLCommandBuffer?,
                       displaySpace: CGColorSpace = NegativePixels.linear,
                       film: FilmPhotoRenderer = FilmPhotoRenderer()) throws -> CIRenderTask {
        let size = CGSize(width: texture.width, height: texture.height)
        let output = try displayImage(input, appearance: appearance, size: size, film: film) { image in
            // File slider endpoints and their blend must share the caller's buffer.
            guard let command else { return nil }
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: texture.width,
                                                                        height: texture.height, mipmapped: false)
            descriptor.storageMode = .private
            descriptor.usage = [.shaderRead, .shaderWrite, .renderTarget]
            guard let pixels = texture.device.makeTexture(descriptor: descriptor),
                  let cached = CIImage(mtlTexture: pixels, options: [.colorSpace: NegativePixels.linear]) else { return nil }
            let destination = CIRenderDestination(mtlTexture: pixels, commandBuffer: command)
            destination.colorSpace = NegativePixels.linear
            destination.alphaMode = .premultiplied
            // Keep intermediate textures in CI coordinates. Only the final
            // drawable has UIKit's top-first row order.
            destination.isFlipped = false
            _ = try context.startTask(toRender: image, to: destination)
            return cached
        }
        let destination = CIRenderDestination(mtlTexture: texture, commandBuffer: command)
        destination.colorSpace = displaySpace
        destination.alphaMode = .premultiplied
        destination.isFlipped = true
        return try context.startTask(toRender: output, to: destination)
    }

    func render(_ input: Input, appearance: Appearance, surface: Surface,
                completion: @escaping @Sendable (Result) -> Void) {
        let target = Target(surface: surface, input: input)
        queue.async { [self] in
            autoreleasepool {
                let context = renderContext()
                do {
                    switch target.surface {
                    case .finder(let layer):
                        #if DEBUG
                        let began = CACurrentMediaTime()
                        #endif
                        guard let drawable = layer.nextDrawable() else { completion(.unavailable); return }
                        #if DEBUG
                        drawableSeconds += CACurrentMediaTime() - began
                        #endif
                        // Let Core Image schedule the resize and development passes on
                        // its Metal queue without forcing them into one command buffer.
                        // Keep YUV planes alive until the last of those passes finishes.
                        defer { withExtendedLifetime(target.input.image) {} }
                        let task = try Self.encode(target.input, appearance: appearance, texture: drawable.texture,
                                                   context: context, command: nil, displaySpace: displaySpace, film: film)
                        let info = try task.waitUntilCompleted()
                        #if DEBUG
                        recordFrame(seconds: info.kernelExecutionTime)
                        #endif
                        completion(.rendered(FinderFrame(drawable: drawable)))
                    case .workbench(let drawable):
                        guard let command = commands.makeCommandBuffer() else { completion(.failed); return }
                        try Self.encode(target.input, appearance: appearance, texture: drawable.texture,
                                        context: context, command: command, displaySpace: displaySpace, film: film)
                        command.present(drawable)
                        command.addCompletedHandler { [self] command in
                            if command.status != .completed { target.invalidate() }
                            #if DEBUG
                            let elapsed = max(0, command.gpuEndTime - command.gpuStartTime)
                            queue.async { [self] in recordFrame(seconds: elapsed) }
                            #endif
                            // Keep the copied YUV planes alive until the GPU has finished reading them.
                            withExtendedLifetime(target.input.image) {
                                completion(command.status == .completed ? .rendered() : .failed)
                            }
                        }
                        command.commit()
                    }
                } catch {
                    target.invalidate()
                    #if DEBUG
                    log.error("Camera display encoding failed")
                    #endif
                    completion(.failed)
                }
            }
        }
    }

    #if DEBUG
    // Kernel execution for the finder, command-buffer time for the workbench.
    // Neither measures screen presentation latency.
    private func recordFrame(seconds: TimeInterval) {
        completedFrames += 1
        gpuSeconds += seconds
        let now = CACurrentMediaTime(), interval = now - logStart
        if interval >= 5 {
            let count = Double(completedFrames)
            let gpuMS = gpuSeconds * 1000 / count
            let drawableMS = drawableSeconds * 1000 / count
            log.debug("GPU completed_fps=\(count / interval, privacy: .public) gpu_ms=\(gpuMS, privacy: .public) finder_drawable_ms=\(drawableMS, privacy: .public)")
            logStart = now; completedFrames = 0; gpuSeconds = 0; drawableSeconds = 0
        }
    }
    #endif
}
#endif
