#if os(iOS)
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
    var busy: Bool { activeJob != nil || reserving }
    var waitingForStorage: Bool { unwritten != nil }

    func position(_ stock: FilmStock) -> RollPosition {
        RollPosition(exposures: counts[stock.rawValue, default: 0])
    }

    private func publishPosition() {
        // Until open() succeeds, the empty in-memory ledger isn't evidence of a new roll.
        guard ready, !archiveUnavailable, let widgets else { return }
        widgets.publish(position: position(widgets.preferences.stock))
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
        try await albumReader.remove(photo)
        album.removeAll { $0.id == photo.id }
    }

    func activate() async {
        foreground = true
        widgets?.foreground = true
        backgroundExpired = false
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
        if !busy { endBackgroundTime() }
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
            if issues[shot.id] == .cleanup || issues[shot.id] == .uncertain { return bytes }
            return bytes + (shot.estimatedAlbumBytes ?? 0)
        }
        return source + output + outstanding + 32 * 1024 * 1024
    }

    func releaseCapture() {
        reserving = false
        if worker == nil { endBackgroundTime() }
    }

    /// Called once capture has delivered the complete image.
    /// Re-enable the shutter after staging, not after expensive rendering or album I/O.
    @discardableResult
    func accept(_ data: Data, recipe: PhotoRecipe, date: Date) async throws -> CameraShot {
        defer { releaseCapture() }
        let shot: CameraShot
        do {
            shot = try await archive.enqueue(data, recipe: recipe, date: date)
        } catch CameraPhotoError.capture {
            throw CameraPhotoError.capture
        } catch {
            unwritten = Unwritten(data: data, recipe: recipe, date: date)
            schedule(.staging)
            throw CameraPhotoError.storage
        }
        unwritten = nil
        attempts[.staging] = nil
        counts[recipe.stock.rawValue] = shot.position.exposuresBeforeShot + 1
        publishPosition()
        pending.append(shot)
        drain()
        return shot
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
        attempts.removeAll()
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
        do {
            if action == .resubmit {
                try await archive.submitting(id, false)
            } else if action == .discard {
                // The receipt makes this local cleanup even if Photos had
                // failed when storage was too full to roll back its marker.
                try await archive.markDiscarded(id)
            }
            if issue == .cleanup || action == .alreadySaved || action == .discard {
                await finish(shot)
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

    private func deferForPermission() {
        for job in pending where issues[job.id] == nil { issues[job.id] = .permission }
    }

    private func drain() {
        // Permission covers the whole queue. A resubmission or late capture
        // must keep its recovery actions even when no worker can start.
        if issues.values.contains(.permission) {
            deferForPermission()
            return
        }
        guard ready, foreground, worker == nil, pending.contains(where: { issues[$0.id] == nil }) else { return }
        extendBackgroundTime()
        worker = Task { [self] in
            defer {
                activeJob = nil
                worker = nil
                if !reserving { endBackgroundTime() }
            }
            while foreground && !Task.isCancelled, let shot = pending.first(where: { issues[$0.id] == nil }) {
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
                    let files = try await processor.render(shot, source: archive.original(shot))
                    guard !backgroundExpired else { break }
                    // Stage beside the original. A failed or uncertain save
                    // must never appear as a completed exposure in the grid.
                    var reviewFailed = false
                    if let primary = files.first {
                        do { try await processor.stageReview(shot, photo: primary) }
                        catch {
                            // The full-resolution Photos transaction has priority
                            // over an optional local review on a full volume.
                            reviewFailed = true
                        }
                    }
                    guard !backgroundExpired else { break }
                    cause = .journal
                    try await archive.submitting(shot.id, true)
                    // Expiry may have occurred while writing the in-flight marker.
                    if backgroundExpired {
                        try await archive.submitting(shot.id, false)
                        break
                    }
                    do {
                        cause = .photos
                        try await library.save(files, takenAt: shot.date)
                    } catch {
                        cause = .journal
                        try await archive.submitting(shot.id, false)
                        cause = .photos
                        throw error
                    }
                    await finish(shot)
                    if reviewFailed { captureWarning = "camera.album.reviewFailed" }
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

    private func finish(_ shot: CameraShot) async {
        let id = shot.id
        do {
            let photo = try await archive.finish(shot)
            pending.removeAll { $0.id == id }
            issues[id] = nil
            failureCauses[id] = nil
            attempts[.job(id)] = nil
            await processor.forget(id)
            if let photo, photo.projectID == currentProject.id {
                if albumReady {
                    if !album.contains(where: { $0.id == photo.id }) {
                        let index = album.firstIndex { CameraAlbumPhoto.newestFirst(photo, $0) } ?? album.endIndex
                        album.insert(photo, at: index)
                    }
                } else if albumRequested {
                    // A listing that began before the atomic rename may omit
                    // this photo. Supersede it with one after publication.
                    albumLoad = nil
                    await loadAlbum()
                }
            }
        } catch {
            // The user confirmed removal or Photos already succeeded.
            // Retry only local cleanup, never an album submission.
            issues[id] = .cleanup
            failureCauses[id] = .journal
            schedule(.job(id))
        }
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

    private func endBackgroundTime() {
        backgroundSession = nil
        guard backgroundTask != .invalid else { return }
        let identifier = backgroundTask
        backgroundTask = .invalid
        background.endBackgroundTask(identifier)
    }
}
#endif
