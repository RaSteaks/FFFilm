#if os(iOS)
import Foundation
import CoreGraphics
import ImageIO

/// One journal per application, shared between windows. The counter and its new
/// pending shot are committed in the same atomic replacement, before rendering.
actor CameraPhotoArchive {
    nonisolated struct Journal: Codable, Sendable {
        struct Rolls: Codable, Sendable {
            let project: CameraProject
            var counts: [String: Int] = [:]
        }

        // Keep the old dictionary as the default project's authoritative
        // counters. No migration rewrites an existing user's roll numbers.
        var exposures: [String: Int] = [:]
        var namedRolls: [Rolls]?
        // Older journals always include the original default project.
        var removedStandard: Bool?
        var albumsToRemove: Set<UUID>?
        var selectedID: UUID?
        var pending: [CameraShot] = []
        var submitted: Set<UUID> = []
        var staging: UUID?

        var projects: [CameraProject] {
            (removedStandard == true ? [] : [.standard]) + (namedRolls?.map(\.project) ?? [])
        }
        private var selection: Int? { namedRolls?.firstIndex { $0.project.id == selectedID } }
        var currentProject: CameraProject {
            if let selection, let namedRolls { return namedRolls[selection].project }
            return .standard
        }

        var counts: [String: Int] {
            get {
                if let selection, let namedRolls { return namedRolls[selection].counts }
                return exposures
            }
            set {
                if let selection { namedRolls?[selection].counts = newValue }
                else { exposures = newValue }
            }
        }
    }

    private let root: URL
    private let files = FileManager.default
    private var journal = Journal()
    // Reconstructed from receipts. A local cleanup failure must not stop other deliveries.
    private(set) var pendingCleanup = Set<UUID>()
    private var manifest: URL { root.appendingPathComponent("rolls.json") }
    private var recovery: URL { root.appendingPathComponent("rolls-recovery.json") }

    // Older receipts use delivered- for both saves and unsubmitted removals.
    private func delivered(_ id: UUID) -> URL {
        root.appendingPathComponent("delivered-" + id.uuidString, isDirectory: true)
    }

    // A confirmed discard overrides even a stale in-flight Photos marker.
    private func discarded(_ id: UUID) -> URL {
        root.appendingPathComponent("discarded-" + id.uuidString, isDirectory: true)
    }

    init(root: URL) { self.root = root }

    nonisolated func original(_ shot: CameraShot) -> URL {
        root.appendingPathComponent(shot.id.uuidString, isDirectory: true)
            .appendingPathComponent(shot.recipe.signal.originalName)
    }

    func previewSource(_ shot: CameraShot) -> URL {
        let source = original(shot)
        let receipt = delivered(shot.id)
        return files.fileExists(atPath: receipt.path) ? receipt.appendingPathComponent(source.lastPathComponent) : source
    }

    /// The export can outlive a retry that cleans up the job directory.
    /// Hold immutable bytes, mapped when possible, instead of lending its URL.
    func originalData(_ shot: CameraShot) throws -> Data {
        let bytes = try Data(contentsOf: original(shot), options: .mappedIfSafe)
        guard !bytes.isEmpty else { throw CameraPhotoError.original }
        return bytes
    }

    /// Commit the revised delivery before starting another Photos transaction.
    /// A restart must never submit the rendered versions the user declined.
    func keepOriginalOnly(_ id: UUID) throws -> CameraShot {
        guard let index = journal.pending.firstIndex(where: { $0.id == id }) else {
            throw CameraPhotoError.original
        }
        var next = journal
        let url = original(next.pending[index])
        guard let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 0 else {
            throw CameraPhotoError.original
        }
        next.pending[index].originalOnly = true
        next.pending[index].estimatedAlbumBytes = Int64(size)
        next.submitted.remove(id)
        try commit(next)
        return next.pending[index]
    }

    func open() throws -> Journal {
        try files.createDirectory(at: root, withIntermediateDirectories: true,
                                  attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        var folder = root
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try folder.setResourceValues(flags)
        let entries = try files.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        let hasManifest = entries.contains { $0.lastPathComponent == manifest.lastPathComponent }
        let hasRecovery = entries.contains { $0.lastPathComponent == recovery.lastPathComponent }
        var receipts: [UUID: URL] = [:]
        for entry in entries {
            let parts = entry.lastPathComponent.split(separator: "-", maxSplits: 1)
            guard parts.count == 2, parts[0] == "delivered" || parts[0] == "discarded",
                  let id = UUID(uuidString: String(parts[1])) else { continue }
            receipts[id] = entry
        }
        var repair = false
        if hasManifest {
            // I/O and file-protection errors are transient. Only a damaged
            // document may be replaced with its independently written copy.
            let bytes = try Data(contentsOf: manifest)
            do {
                journal = try JSONDecoder().decode(Journal.self, from: bytes)
            } catch is DecodingError where hasRecovery {
                journal = try JSONDecoder().decode(Journal.self, from: Data(contentsOf: recovery))
                repair = true
            }
        } else if hasRecovery {
            journal = try JSONDecoder().decode(Journal.self, from: Data(contentsOf: recovery))
            repair = true
        } else if !receipts.isEmpty || entries.contains(where: { $0.lastPathComponent == "Album" || UUID(uuidString: $0.lastPathComponent) != nil }) {
            // A missing index does not prove the camera roll was empty.
            // Preserve the originals and refuse to allocate duplicate numbers.
            throw CameraPhotoError.storage
        }
        var restored = journal
        if let id = journal.staging, let shot = journal.pending.last, shot.id == id {
            // The journal is written before the source. The atomic image rename
            // is the commit point. Only a genuinely missing file rolls it back.
            do {
                if receipts[id] == nil { _ = try files.attributesOfItem(atPath: original(shot).path) }
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
                restored.pending.removeLast()
                // No project switch can commit between the reservation and
                // its atomic source write on this actor.
                restored.counts[shot.recipe.stock.rawValue] = shot.position.exposuresBeforeShot
                let directory = original(shot).deletingLastPathComponent()
                if (try? files.contentsOfDirectory(atPath: directory.path).isEmpty) == true {
                    try? files.removeItem(at: directory)
                }
            }
            restored.staging = nil
            repair = true
        }
        pendingCleanup.removeAll()
        for shot in restored.pending {
            guard let receipt = receipts[shot.id] else { continue }
            do {
                try prepareCleanup(shot, receipt: receipt)
            } catch {
                // Keep the durable decision for a local retry. Photos must not be called again.
                receipts[shot.id] = nil
                pendingCleanup.insert(shot.id)
            }
        }
        if restored.pending.contains(where: { receipts[$0.id] != nil }) {
            restored.pending.removeAll { receipts[$0.id] != nil }
            restored.submitted.subtract(receipts.keys)
            repair = true
        }
        if repair || (hasManifest && !hasRecovery) { try commit(restored) }
        // Only an explicitly acknowledged directory is disposable. A failed
        // cleanup can wait until next launch without blocking other shots.
        for receipt in receipts.values { try? files.removeItem(at: receipt) }
        cleanRemovedAlbums()
        return journal
    }

    func select(_ project: CameraProject) throws -> Journal {
        var next = journal
        if !next.projects.contains(where: { $0.id == project.id }) {
            if next.namedRolls == nil { next.namedRolls = [] }
            next.namedRolls?.append(.init(project: project))
        }
        next.selectedID = project.id
        try commit(next)
        return next
    }

    func deleteProject(_ id: UUID) throws -> Journal {
        guard journal.projects.contains(where: { $0.id == id }) else { throw CameraPhotoError.unavailable }
        guard !journal.pending.contains(where: { $0.albumProjectID == id }) else {
            throw CameraPhotoError.projectHasPendingPhotos
        }
        var next = journal
        if id == CameraProject.standard.id {
            next.removedStandard = true
            next.exposures = [:]
        } else {
            next.namedRolls?.removeAll { $0.project.id == id }
        }
        if journal.currentProject.id == id {
            if let remaining = next.projects.first {
                next.selectedID = remaining.id
            } else {
                // A fresh identity keeps late reads and cleanup of the last album
                // separate from the next photo, even when both display "Default Project".
                let fresh = CameraProject(id: UUID(), name: nil)
                next.namedRolls = [.init(project: fresh)]
                next.selectedID = fresh.id
            }
        }
        next.albumsToRemove = (next.albumsToRemove ?? []).union([id])
        // Publish the deletion and fallback counters together before unlinking
        // any reviews. A failed journal write leaves the entire album usable.
        try commit(next)
        cleanRemovedAlbums()
        return journal
    }

    private func cleanRemovedAlbums() {
        guard let ids = journal.albumsToRemove else { return }
        for id in ids {
            do {
                try files.removeItem(at: CameraAlbumPhoto.folder(root, projectID: id))
            } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
                // Empty projects have no folder, and a previous unlink may have finished.
            } catch {
                continue // Keep the durable request for the next open.
            }
            journal.albumsToRemove?.remove(id)
        }
        if journal.albumsToRemove?.isEmpty == true { journal.albumsToRemove = nil }
    }

    func availableBytes() -> Int64? {
        try? root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage
    }

    func enqueue(_ data: Data, recipe: PhotoRecipe, date: Date) throws -> CameraShot {
        guard let image = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(image) > 0, CGImageSourceGetStatus(image) == .statusComplete,
              let headers = CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [String: Any],
              let width = headers[kCGImagePropertyPixelWidth as String] as? NSNumber,
              let height = headers[kCGImagePropertyPixelHeight as String] as? NSNumber else {
            throw CameraPhotoError.capture
        }
        // Reject a processed result before allocating a number. Renaming
        // JPEG bytes to .dng would make the durable job impossible to retry.
        if recipe.signal.isRAW && headers[kCGImagePropertyDNGDictionary as String] == nil {
            throw CameraPhotoError.capture
        }
        var next = journal
        let count = next.counts[recipe.stock.rawValue, default: 0]
        let estimate = recipe.estimatedAlbumBytes(pixels: width.int64Value * height.int64Value, sourceBytes: Int64(data.count))
        let shot = CameraShot(id: UUID(), date: date, recipe: recipe, position: RollPosition(exposures: count),
                              estimatedAlbumBytes: estimate, projectID: next.currentProject.id)
        let target = original(shot)
        let previous = journal
        next.staging = shot.id
        next.pending.append(shot)
        next.counts[recipe.stock.rawValue] = count + 1
        do {
            try commit(next)
            try files.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: target, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            // Subsequent operations persist the cleared flag. If the app is
            // killed before then, open() sees the completed source and keeps it.
            journal.staging = nil
            return shot
        } catch {
            // A full volume may also prevent rewriting the journal. Its durable
            // staging flag is enough to undo this reservation on relaunch.
            journal = previous
            try? files.removeItem(at: target.deletingLastPathComponent())
            throw error
        }
    }

    /// Photos and local storage cannot participate in a common transaction.
    /// Mark submissions durably so a crash before the callback never blindly duplicates an asset.
    func submitting(_ id: UUID, _ submitted: Bool) throws {
        if !submitted, !journal.submitted.contains(id) { return }
        var next = journal
        if submitted { next.submitted.insert(id) } else { next.submitted.remove(id) }
        try commit(next)
    }

    /// Persist the destructive choice before cleanup can release any original bytes.
    func markDiscarded(_ id: UUID) throws {
        try recordReceipt(discarded(id), for: id)
    }

    private func recordReceipt(_ receipt: URL, for id: UUID) throws {
        guard !files.fileExists(atPath: receipt.path) else { return }
        let source = root.appendingPathComponent(id.uuidString, isDirectory: true)
        do {
            try files.moveItem(at: source, to: receipt)
        } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
            // A missing original can still be explicitly removed from the queue.
            try files.createDirectory(at: receipt, withIntermediateDirectories: false)
        }
    }

    @discardableResult
    func finish(_ shot: CameraShot) throws -> CameraAlbumPhoto? {
        let id = shot.id
        let discard = discarded(id)
        let receipt = files.fileExists(atPath: discard.path) ? discard : delivered(id)
        if journal.pending.contains(where: { $0.id == id }) {
            try recordReceipt(receipt, for: id)
            try prepareCleanup(shot, receipt: receipt)
            var next = journal
            next.pending.removeAll { $0.id == id }
            next.submitted.remove(id)
            try commit(next)
        }
        pendingCleanup.remove(id)
        if files.fileExists(atPath: receipt.path) { try files.removeItem(at: receipt) }
        // A retry may arrive after the journal was committed but unlink failed.
        // The published review still belongs in an already loaded album.
        let photo = CameraAlbumPhoto(shot)
        return files.fileExists(atPath: photo.url(in: root).path) ? photo : nil
    }

    private func prepareCleanup(_ shot: CameraShot, receipt: URL) throws {
        if receipt.lastPathComponent.hasPrefix("discarded-") || !journal.submitted.contains(shot.id) {
            // On a full volume, free the original and renditions before the
            // atomic journal rewrite. Keep the empty receipt until it commits.
            for file in try files.contentsOfDirectory(at: receipt, includingPropertiesForKeys: nil) {
                try files.removeItem(at: file)
            }
            return
        }
        let source = CameraAlbumPhoto.staged(in: receipt, originalOnly: shot.originalOnly == true)
        // Legacy jobs and a second cleanup after a successful rename have
        // nothing to publish. The receipt still prevents another submission.
        guard files.fileExists(atPath: source.path) else { return }
        let target = CameraAlbumPhoto(shot).url(in: root)
        try files.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try files.moveItem(at: source, to: target)
    }

    private func commit(_ next: Journal) throws {
        let bytes = try JSONEncoder().encode(next)
        let options: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        // Write the recovery copy first. A submission cannot reach Photos
        // until *both* files contain its in-flight marker.
        try bytes.write(to: recovery, options: options)
        try bytes.write(to: manifest, options: options)
        journal = next
    }
}

/// Slow Core Image work does not occupy the journal actor or the main thread.
actor CameraPhotoProcessor {
    private let renderer = FilmPhotoRenderer()
    private var prepared: [UUID: [URL]] = [:]

    func render(_ shot: CameraShot, source: URL) throws -> [URL] {
        // A prior album failure may have cached the original set of files.
        // Bypass both that cache and the renderer for original-only recovery.
        if shot.originalOnly == true {
            guard FileManager.default.isReadableFile(atPath: source.path) else { throw CameraPhotoError.original }
            return [source]
        }
        // Only cache the URLs of a complete render. After a relaunch partial
        // files are never trusted. A transient PhotoKit error can reuse the
        // same bytes without running a second full-resolution render.
        if let files = prepared[shot.id], files.allSatisfy({ FileManager.default.fileExists(atPath: $0.path) }) {
            return files
        }
        let files = try autoreleasepool { try renderer.render(shot: shot, source: source) }
        prepared[shot.id] = files
        return files
    }

    func forget(_ id: UUID) { prepared[id] = nil }

    func stageReview(_ shot: CameraShot, photo: URL) throws {
        try autoreleasepool { try CameraAlbumPhoto.stage(from: photo, originalOnly: shot.originalOnly == true) }
    }

    /// The photo as it will appear in the album, small enough for a list.
    func preview(_ shot: CameraShot, source: URL) throws -> CGImage {
        // A list row may have disappeared while another row was rendering.
        try Task.checkCancellation()
        return try autoreleasepool {
            // An interrupted original-only submission must be identifiable
            // by its full framing, even if film processing never succeeded.
            if shot.originalOnly == true {
                let options: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageIfAbsent: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 720
                ]
                guard let image = CGImageSourceCreateWithURL(source as CFURL, nil),
                      let preview = CGImageSourceCreateThumbnailAtIndex(image, 0, options as CFDictionary) else {
                    throw CameraPhotoError.original
                }
                return preview
            }
            return try renderer.preview(shot: shot, source: source, longEdge: 720)
        }
    }
}
#endif
