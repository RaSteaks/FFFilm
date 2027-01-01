#if os(iOS)
import OSLog
import SwiftUI
import UIKit

/// Keep UIKit's synchronous expiration contract at the save queue boundary.
@MainActor
protocol CameraBackgroundTasks {
    func beginBackgroundTask(withName: String?, expirationHandler: (@MainActor @Sendable () -> Void)?) -> UIBackgroundTaskIdentifier
    func endBackgroundTask(_ identifier: UIBackgroundTaskIdentifier)
}

extension UIApplication: CameraBackgroundTasks {}

/// The queue outlives the full-screen view. A single writer owns all albums
/// and all windows; unrelated camera/UI state is local to each scene.
@MainActor @Observable
final class CameraDelivery {
    static let shared: CameraDelivery = {
        let base = URL.applicationSupportDirectory.appendingPathComponent("FilmCamera-v1", isDirectory: true)
        #if DEBUG && targetEnvironment(simulator)
        if let fixture = CameraFixtureLibrary.current {
            return CameraDelivery(root: fixture.root, library: fixture)
        }
        #endif
        return CameraDelivery(root: base, library: NegativePhotoLibrary(), widgets: .live())
    }()

    enum Issue: Equatable {
        case permission, failed, uncertain, cleanup
    }

    enum FailureCause: Equatable {
        case storage, original, rendering, journal, photos
    }

    enum Resolution { case retry, resubmit, alreadySaved, originalOnly, discard }

    /// At most one capture can be awaiting its first durable write. While
    /// retained, no other shutter may take its frame number, even in another window.
    private struct Unwritten {
        let data: Data
        let recipe: PhotoRecipe
        let date: Date
    }

    private enum Recovery: Hashable {
        case staging, job(UUID)
    }

    private let archive: CameraPhotoArchive
    private let albumReader: CameraAlbumReader
    private(set) var projects: [CameraProject] = [.standard]
    private(set) var currentProject = CameraProject.standard
    private(set) var album: [CameraAlbumPhoto] = []
    private(set) var albumReady = false
    private(set) var albumUnavailable = false
    private var switchingProject = false
    @ObservationIgnored private var albumRequested = false
    @ObservationIgnored private var albumLoad: UUID?
    private let processor = CameraPhotoProcessor()
    /// Separate from the save queue, which may be busy with a full-size photo.
    private let viewer = CameraPhotoProcessor()
    private let library: any CameraPhotoSaving
    private let background: any CameraBackgroundTasks
    private let widgets: CameraWidgetPublisher?
    private var counts: [String: Int] = [:]
    private var issues: [UUID: Issue] = [:]
    private(set) var failureCauses: [UUID: FailureCause] = [:]
    private var unwritten: Unwritten?
    private let retryDelays: [Duration]
    private var retryTasks: [Recovery: Task<Void, Never>] = [:]
    @ObservationIgnored private var attempts: [Recovery: Int] = [:]
    @ObservationIgnored private var resolving: Set<UUID> = []
    @ObservationIgnored private var reviewers: [UUID: Int] = [:]
    @ObservationIgnored private var deferredRetries: Set<UUID> = []
    private(set) var pending: [CameraShot] = []
    private(set) var ready = false
    private(set) var reserving = false
    private(set) var archiveUnavailable = false
    private(set) var activeJob: UUID?
    // A user may already have requested a return by the time a capture
    // callback reports an error. Keep that notice above the current workspace.
    var captureWarning: String?
    @ObservationIgnored private var opening = false
    @ObservationIgnored private var foreground = true
    @ObservationIgnored private var worker: Task<Void, Never>?
    // One RAW measurement may overlap acquisition of the next shot. Count its
    // durable original against queue capacity, but don't render it yet.
    private var registration: (id: UUID, task: Task<Void, Never>)?
    // A confirmed import can generate its small review while the next
    // full-size print renders. Keep at most one review in flight.
    private var publication: (id: UUID, task: Task<Void, Never>)?
    @ObservationIgnored private var backgroundTask = UIBackgroundTaskIdentifier.invalid
    @ObservationIgnored private var backgroundSession: UUID?
    @ObservationIgnored private var backgroundExpired = false

    init(root: URL, library: any CameraPhotoSaving, retryDelays: [Duration] = [.seconds(2), .seconds(8), .seconds(30)],
         background: (any CameraBackgroundTasks)? = nil, widgets: CameraWidgetPublisher? = nil) {
        archive = CameraPhotoArchive(root: root)
        albumReader = CameraAlbumReader(root: root)
        self.library = library
        self.background = background ?? UIApplication.shared
        self.retryDelays = retryDelays
        self.widgets = widgets
        widgets?.preferences.stockDidChange = { [weak self] in self?.publishPosition() }
        widgets?.preferences.luts.selectionDidChange = { [weak self] in self?.publishPosition() }
    }

    var firstIssue: (shot: CameraShot, issue: Issue)? { unresolved.first }

    // Export to Files remains available without Photos permission.
    var canReview: Bool { firstIssue != nil }

    /// Oldest first, in the order the photos were taken.
    var unresolved: [(shot: CameraShot, issue: Issue)] {
        pending.compactMap { shot in issue(for: shot).map { (shot, $0) } }
    }

    func issue(for shot: CameraShot) -> Issue? {
        // Don't hide the recovery actions while a blocked shutter is waiting
        // for the next automatic retry.
        if !full, retryTasks[.job(shot.id)] != nil, failureCauses[shot.id] != .storage,
           failureCauses[shot.id] != .original { return nil }
        return issues[shot.id]
    }

    func exportOriginal(_ shot: CameraShot) async throws -> Data {
        try await archive.originalData(shot)
    }

    func preview(_ shot: CameraShot) async -> CGImage? {
        let source = await archive.previewSource(shot)
        return try? await viewer.preview(shot, source: source)
    }

    // Backpressure applies *before* capture. Never discard a photo as a late preview frame.
    var full: Bool { pending.count >= 12 }
    var canAccept: Bool {
        canChangeProject && !full &&
            !issues.values.contains(.permission) && !failureCauses.values.contains(.storage)
    }
    var busy: Bool { activeJob != nil || reserving || registration != nil || publication != nil }
    var waitingForStorage: Bool { unwritten != nil }

    func position(_ stock: FilmStock) -> RollPosition {
        position(for: .stock(stock))
    }

    func position(for look: CameraLook) -> RollPosition {
        RollPosition(exposures: counts[look.id, default: 0])
    }

    private func publishPosition() {
        // Until open() succeeds, the empty in-memory ledger isn't evidence of a new roll.
        guard ready, !archiveUnavailable, let widgets else { return }
        widgets.publish(position: position(for: widgets.preferences.look))
    }

    // A shutter owns the active roll from reservation through staging. Once
    // staged, even an unresolved Photos job has its own durable project ID.
    var canChangeProject: Bool { ready && !switchingProject && !reserving && unwritten == nil }

    func createProject(named name: String) async throws {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw CameraPhotoError.unavailable }
        try await changeProject { try await archive.select(CameraProject(id: UUID(), name: title)) }
    }

    func selectProject(_ id: UUID) async throws {
        guard let project = projects.first(where: { $0.id == id }) else { throw CameraPhotoError.unavailable }
        guard id != currentProject.id else { return }
        try await changeProject { try await archive.select(project) }
    }

    func deleteProject(_ id: UUID) async throws {
        try await changeProject { try await archive.deleteProject(id) }
    }

    private func changeProject(_ update: () async throws -> CameraPhotoArchive.Journal) async throws {
        guard canChangeProject else { throw CameraPhotoError.unavailable }
        switchingProject = true
        defer { switchingProject = false }
        let snapshot = try await update()
        // Publish the selection only after the counters are durable. Pending
        // jobs can finish during this await and must not be restored here.
        let previous = currentProject.id
        restoreProjects(snapshot)
        guard currentProject.id != previous else { return }
        publishPosition()
        album = []
        albumReady = false
        albumUnavailable = false
        albumLoad = nil
        await loadAlbum()
    }

    private func restoreProjects(_ snapshot: CameraPhotoArchive.Journal) {
        projects = snapshot.projects
        currentProject = snapshot.currentProject
        counts = snapshot.counts
    }

    func loadAlbum() async {
        albumRequested = true
        if archiveUnavailable {
            await activate()
            return
        }
        guard ready, !albumReady, albumLoad == nil else { return }
        let token = UUID()
        albumLoad = token
        defer { if albumLoad == token { albumLoad = nil } }
        do {
            let photos = try await albumReader.list(projectID: currentProject.id)
            guard albumLoad == token else { return }
            album = photos
            albumReady = true
            albumUnavailable = false
        } catch {
            if albumLoad == token { albumUnavailable = true }
        }
    }

    func albumImage(_ photo: CameraAlbumPhoto, longEdge: Int) async -> CGImage? {
        await albumReader.image(photo, longEdge: longEdge)
    }

    /// Removing a review never touches PhotoKit or reuses a frame number.
    func removeReview(_ photo: CameraAlbumPhoto) async throws {
        guard album.contains(photo) else { return }
        try await archive.removeReview(photo)
        album.removeAll { $0.id == photo.id }
    }

    func activate() async {
        foreground = true
        widgets?.foreground = true
        backgroundExpired = false
        // An expired capture or exposure match may still be finishing when
        // the app returns. Cover it again if the user immediately locks it.
        if busy { extendBackgroundTime() }
        guard !opening else { return }
        if !ready {
            opening = true
            defer { opening = false }
            do {
                let snapshot = try await archive.open()
                pending = snapshot.pending
                restoreProjects(snapshot)
                for id in snapshot.submitted { issues[id] = .uncertain }
                for id in await archive.pendingCleanup {
                    issues[id] = .cleanup
                    failureCauses[id] = .journal
                    schedule(.job(id))
                }
                ready = true
                archiveUnavailable = false
                publishPosition()
                if albumRequested { await loadAlbum() }
            } catch {
                archiveUnavailable = true
                albumUnavailable = true
                return
            }
        } else {
            // The user may have restored add-only permission or freed disk space.
            cancelRetries()
            let acknowledged = issues.compactMap { $0.value == .cleanup ? $0.key : nil }
            issues = issues.filter { $0.value == .uncertain || $0.value == .cleanup || resolving.contains($0.key) }
            failureCauses = failureCauses.filter { issues[$0.key] != nil }
            if unwritten != nil { await retryStaging() }
            for id in acknowledged { await resolve(id) }
        }
        drain()
    }

    func suspend() {
        foreground = false
        widgets?.foreground = false
        cancelRetries()
        endBackgroundTimeIfIdle()
    }

    func beginCapture() -> Bool {
        guard canAccept else { return false }
        captureWarning = nil
        reserving = true
        extendBackgroundTime()
        return true
    }

    /// Budget for a 16-bit mosaic or three linear channels before compression.
    /// DNG and JPEG sizes vary, so still handle write errors after capture.
    func hasRoom(width: Int, height: Int, recipe: PhotoRecipe) async -> Bool {
        // Capacity is advisory. A volume without that resource key may still
        // accept an atomic write and must not disable capture altogether.
        guard let available = await archive.availableBytes() else { return true }
        return available >= requiredBytes(width: width, height: height, recipe: recipe)
    }

    func requiredBytes(width: Int, height: Int, recipe: PhotoRecipe) -> Int64 {
        let pixels = Int64(width) * Int64(height)
        let source: Int64 = switch recipe.signal {
        case .proRAW: pixels * 6
        case .bayerRAW, .photo: pixels * 2
        case .appleLog2, .appleLog, .hlg: pixels * 8
        }
        // The volume already accounts for staged originals. Keep room for
        // the album versions still to be written by earlier shutter presses.
        let output = recipe.estimatedAlbumBytes(pixels: pixels, sourceBytes: source)
        let outstanding = pending.reduce(Int64.zero) { bytes, shot in
            // Photos already owns a copy while its local review finishes.
            if shot.id == publication?.id || issues[shot.id] == .cleanup || issues[shot.id] == .uncertain { return bytes }
            return bytes + (shot.estimatedAlbumBytes ?? 0)
        }
        return source + output + outstanding + Int64(recipe.lut?.pixels?.count ?? 0) + 32 * 1024 * 1024
    }

    func releaseCapture() {
        reserving = false
        endBackgroundTimeIfIdle()
    }

    /// Returns the durable shot and releases the shutter. Its roll, project
    /// and look are final. The exposure match may still be pending.
    @discardableResult
    func accept(_ data: Data, recipe: PhotoRecipe, date: Date,
                measure: (@MainActor () async -> CameraCapture.Reference)? = nil) async throws -> CameraShot {
        defer { releaseCapture() }
        // A high-resolution RAW probe can take longer than the atomic write.
        // If interrupted mid-probe, replay the durable original at native
        // exposure without assuming this file matches the previous sensor.
        var fallback = recipe
        if measure != nil { fallback.observer = nil }
        let initial = fallback
        async let staged = archive.enqueue(data, recipe: initial, date: date)
        // Start the write immediately, even if a previous probe is still
        // running. Do not retain a queue of full DNGs or finder buffers.
        await registration?.task.value
        let measurement = measure.map { measure in
            Task {
                #if DEBUG
                let start = CACurrentMediaTime()
                #endif
                let reference = await measure()
                #if DEBUG
                let elapsed = (CACurrentMediaTime() - start) * 1000
                Logger(subsystem: "com.rasteaks.FFFilm", category: "CameraCapture")
                    .debug("exposure_match_ms=\(elapsed, privacy: .public)")
                #endif
                var registered = recipe
                registered.finderLight = reference.exposure
                if reference.observer != recipe.observer { registered.observer = nil }
                return registered
            }
        }
        let shot: CameraShot
        do {
            shot = try await staged
        } catch CameraPhotoError.capture {
            measurement?.cancel()
            throw CameraPhotoError.capture
        } catch {
            let registered = await measurement?.value ?? recipe
            unwritten = Unwritten(data: data, recipe: registered, date: date)
            schedule(.staging)
            throw CameraPhotoError.storage
        }
        unwritten = nil
        attempts[.staging] = nil
        counts[recipe.look.id] = shot.position.exposuresBeforeShot + 1
        publishPosition()
        pending.append(shot)
        if let measurement {
            registration = (shot.id, Task { [self] in
                let registered = await measurement.value
                await register(registered, for: shot.id)
            })
        }
        drain()
        return shot
    }

    private func register(_ recipe: PhotoRecipe, for id: UUID) async {
        defer {
            registration = nil
            drain()
            endBackgroundTimeIfIdle()
        }
        guard let exposure = recipe.finderLight else { return }
        do {
            let registered = try await archive.registerExposure(exposure, observer: recipe.observer, for: id)
            // Older jobs can leave the queue while the journal is being written.
            if let index = pending.firstIndex(where: { $0.id == id }) { pending[index] = registered }
        } catch {
            // A second enqueue would duplicate a durable original. Render
            // the native exposure if only the optional amendment failed.
            Logger(subsystem: "com.rasteaks.FFFilm", category: "CameraExposure")
                .warning("Could not store the exposure match. Preserving native exposure.")
        }
    }

    func retryStaging() async {
        guard foreground, let unwritten, !reserving else { return }
        // A manual retry supersedes only this timer. Leave every other photo's
        // failure, permission decision and retry schedule alone.
        retryTasks.removeValue(forKey: .staging)?.cancel()
        reserving = true
        extendBackgroundTime()
        do {
            try await accept(unwritten.data, recipe: unwritten.recipe, date: unwritten.date)
        } catch CameraPhotoError.storage {
            // accept retained the same bytes and scheduled the next attempt.
        } catch {
            self.unwritten = nil
            captureWarning = "camera.captureFailed"
        }
    }

    private func cancelRetries() {
        for task in retryTasks.values { task.cancel() }
        retryTasks.removeAll()
        deferredRetries.removeAll()
        attempts.removeAll()
    }

    // Two windows can review the same shot. A timer must not replace its
    // buttons with a progress indicator between touch-down and touch-up.
    func beginReview(_ id: UUID) {
        reviewers[id, default: 0] += 1
    }

    func endReview(_ id: UUID) {
        guard let count = reviewers[id] else { return }
        if count > 1 {
            reviewers[id] = count - 1
            return
        }
        reviewers[id] = nil
        guard deferredRetries.remove(id) != nil, issues[id] == .failed else { return }
        // The delay already elapsed. Return this job to the normal worker
        // without spending another retry or postponing unrelated photos.
        issues[id] = nil
        failureCauses[id] = nil
        drain()
    }

    private func schedule(_ target: Recovery) {
        let index = attempts[target, default: 0]
        guard foreground, retryTasks[target] == nil, index < retryDelays.count else { return }
        let delay = retryDelays[index]
        attempts[target] = index + 1
        retryTasks[target] = Task { [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard let self, self.foreground, !Task.isCancelled else { return }
            self.retryTasks[target] = nil
            switch target {
            case .staging:
                await self.retryStaging()
            case .job(let id):
                // An interrupted Photos write must never enter a timed retry.
                guard self.issues[id] == .failed || self.issues[id] == .cleanup else { return }
                if self.issues[id] == .failed, self.reviewers[id] != nil {
                    self.deferredRetries.insert(id)
                    return
                }
                await self.resolve(id)
            }
        }
    }

    /// The prompt may still be visible after a retry, or in a second window.
    /// Check the action against the current issue before changing any files.
    func resolve(_ id: UUID, action: Resolution = .retry) async {
        guard let issue = issues[id], let shot = pending.first(where: { $0.id == id }),
              resolving.insert(id).inserted else { return }
        defer { resolving.remove(id) }
        switch (issue, action) {
        case (.cleanup, .retry), (.uncertain, .alreadySaved), (.uncertain, .resubmit),
             (.failed, .retry), (.failed, .originalOnly), (.failed, .discard), (.permission, .discard):
            break
        default: return
        }
        retryTasks.removeValue(forKey: .job(id))?.cancel()
        deferredRetries.remove(id)
        do {
            if action == .resubmit {
                try await archive.submitting(id, false)
            } else if action == .discard {
                // The receipt makes this local cleanup even if Photos had
                // failed when storage was too full to roll back its marker.
                try await archive.markDiscarded(id)
            }
            if issue == .cleanup || action == .alreadySaved || action == .discard {
                await finish(shot, saved: action == .alreadySaved)
            } else {
                if action == .originalOnly {
                    let updated = try await archive.keepOriginalOnly(id)
                    // Other jobs can finish while the journal is being written.
                    guard let index = pending.firstIndex(where: { $0.id == id }) else { return }
                    pending[index] = updated
                }
                issues[id] = nil
                failureCauses[id] = nil
            }
        } catch {
            // The existing request is still authoritative. In particular,
            // never submit after a failed change to an uncertain receipt.
            failureCauses[id] = Self.failureCause(error, during: .journal)
            return
        }
        drain()
    }

    private static func failureCause(_ error: Error, during stage: FailureCause) -> FailureCause {
        if (error as? CameraPhotoError) == .storage || (error as? CocoaError)?.code == .fileWriteOutOfSpace {
            return .storage
        }
        if (error as? CameraPhotoError) == .original || (error as? CocoaError)?.code == .fileReadNoSuchFile {
            return .original
        }
        return stage
    }

    private func awaitingDelivery(_ shot: CameraShot) -> Bool {
        shot.id != registration?.id && shot.id != publication?.id && issues[shot.id] == nil
    }

    private func deferForPermission() {
        // Never offer to discard a confirmed import or an unfinished recipe.
        for job in pending where awaitingDelivery(job) { issues[job.id] = .permission }
    }

    private var nextJob: CameraShot? {
        pending.first(where: awaitingDelivery)
    }

    private func drain() {
        // Permission covers the whole queue. A resubmission or late capture
        // must keep its recovery actions even when no worker can start.
        if issues.values.contains(.permission) {
            deferForPermission()
            return
        }
        guard ready, foreground, worker == nil, nextJob != nil else { return }
        extendBackgroundTime()
        worker = Task { [self] in
            defer {
                activeJob = nil
                worker = nil
                endBackgroundTimeIfIdle()
            }
            while foreground && !Task.isCancelled, let shot = nextJob {
                activeJob = shot.id
                guard await library.requestAccess() else {
                    deferForPermission()
                    break
                }
                // Start GPU work only in the foreground. A rendered file can
                // still be handed to Photos during the granted background time.
                guard foreground && !backgroundExpired else { break }
                var cause = FailureCause.rendering
                do {
                    #if DEBUG
                    let start = CACurrentMediaTime()
                    #endif
                    let files = try await processor.render(shot, source: archive.original(shot))
                    // Finish the prior receipt before registering another
                    // Photos transaction, even when the next render is cached.
                    await publication?.task.value
                    guard !backgroundExpired else { break }
                    cause = .journal
                    try await archive.submitting(shot.id, true)
                    // Expiry may have occurred while writing the in-flight marker.
                    if backgroundExpired {
                        try await archive.submitting(shot.id, false)
                        break
                    }
                    #if DEBUG
                    let submitted = CACurrentMediaTime()
                    #endif
                    do {
                        cause = .photos
                        try await library.save(files, takenAt: shot.date)
                    } catch {
                        cause = .journal
                        try await archive.submitting(shot.id, false)
                        cause = .photos
                        throw error
                    }
                    #if DEBUG
                    let confirmed = CACurrentMediaTime()
                    #endif
                    // Record success before releasing the writer. Nothing
                    // after a successful import may retry the Photos call.
                    do {
                        try await archive.markDelivered(shot.id)
                    } catch {
                        deferCleanup(shot.id)
                        continue
                    }
                    publication = (shot.id, Task { [self] in
                        await finish(shot, saved: true)
                        publication = nil
                        endBackgroundTimeIfIdle()
                        #if DEBUG
                        let renderMS = (submitted - start) * 1000
                        let photosMS = (confirmed - submitted) * 1000
                        let reviewMS = (CACurrentMediaTime() - confirmed) * 1000
                        let log = Logger(subsystem: "com.rasteaks.FFFilm", category: "CameraCapture")
                        log.debug("render_ms=\(renderMS, privacy: .public) photos_ms=\(photosMS, privacy: .public) review_ms=\(reviewMS, privacy: .public)")
                        #endif
                    })
                } catch {
                    // The source and recipe stay on disk. A known failure must
                    // not block later independent jobs or spin in a retry loop.
                    if (error as? CameraPhotoError) == .denied {
                        deferForPermission()
                        break
                    }
                    failureCauses[shot.id] = Self.failureCause(error, during: cause)
                    issues[shot.id] = .failed
                    schedule(.job(shot.id))
                }
                activeJob = nil
            }
        }
    }

    private func finish(_ shot: CameraShot, saved: Bool = false) async {
        let id = shot.id
        do {
            let photo = try await archive.finish(shot)
            if saved, photo == nil { captureWarning = "camera.album.reviewFailed" }
            if let photo, photo.projectID == currentProject.id, albumRequested, !albumReady {
                // A listing that began before the atomic rename may omit
                // this photo. Supersede it with one after publication.
                albumLoad = nil
                await loadAlbum()
            }
            // Publish the review and clear progress in the same main-actor turn.
            if let photo, photo.projectID == currentProject.id, albumReady,
               !album.contains(where: { $0.id == photo.id }) {
                let index = album.firstIndex { CameraAlbumPhoto.newestFirst(photo, $0) } ?? album.endIndex
                album.insert(photo, at: index)
            }
            pending.removeAll { $0.id == id }
            issues[id] = nil
            failureCauses[id] = nil
            attempts[.job(id)] = nil
        } catch {
            // The user confirmed removal or Photos already succeeded.
            // Retry only local cleanup, never an album submission.
            deferCleanup(id)
        }
    }

    private func deferCleanup(_ id: UUID) {
        issues[id] = .cleanup
        failureCauses[id] = .journal
        schedule(.job(id))
    }

    private func extendBackgroundTime() {
        guard backgroundTask == .invalid && !backgroundExpired else { return }
        let session = UUID()
        backgroundSession = session
        backgroundTask = background.beginBackgroundTask(withName: "FFFilm.SavePhoto") { [weak self] in
            guard let self, self.backgroundSession == session else { return }
            // UIKit calls this on the main actor and may suspend us as soon
            // as it returns. Do not defer the matching end to a later turn.
            self.backgroundExpired = true
            self.endBackgroundTime()
        }
    }

    // The writer can finish ahead of the last review, or a second shutter
    // may have acquired the same background grant in the meantime.
    private func endBackgroundTimeIfIdle() {
        if worker == nil && !busy { endBackgroundTime() }
    }

    private func endBackgroundTime() {
        backgroundSession = nil
        guard backgroundTask != .invalid else { return }
        let identifier = backgroundTask
        backgroundTask = .invalid
        background.endBackgroundTask(identifier)
    }
}
#endif
