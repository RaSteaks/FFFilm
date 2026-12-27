#if os(iOS)
import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

nonisolated struct CameraProject: Identifiable, Codable, Hashable, Sendable {
    // The built-in project has a stable identity across legacy journals and
    // languages. Only its display name is supplied by the view.
    static let standard = CameraProject(id: UUID(uuidString: "00000000-0000-0000-0000-000000000000")!, name: nil)
    let id: UUID
    let name: String?
}

/// One review image per shutter. Keeping the immutable fields in the filename
/// makes a single rename the publication point. Opening the camera journal
/// never decodes the album, and a grid listing never opens the image files.
nonisolated struct CameraAlbumPhoto: Identifiable, Hashable, Sendable {
    static let reviewSize = 2048
    let id: UUID
    let projectID: UUID
    let date: Date
    let stock: FilmStock
    let position: RollPosition

    init(_ shot: CameraShot) {
        id = shot.id
        projectID = shot.albumProjectID
        date = shot.date
        stock = shot.recipe.stock
        position = shot.position
    }

    private init?(file: URL, projectID: UUID) {
        guard file.pathExtension == "jpg" else { return nil }
        let fields = file.deletingPathExtension().lastPathComponent.split(separator: "_")
        guard fields.count == 4, let id = UUID(uuidString: String(fields[0])),
              let time = Double(fields[1]), time.isFinite, let stock = FilmStock(rawValue: String(fields[2])),
              let count = Int(fields[3]), count >= 0 else { return nil }
        self.id = id
        self.projectID = projectID
        date = Date(timeIntervalSinceReferenceDate: time)
        self.stock = stock
        position = RollPosition(exposures: count)
    }

    static func folder(_ root: URL, projectID: UUID) -> URL {
        root.appending(path: "Album", directoryHint: .isDirectory)
            .appending(path: projectID.uuidString, directoryHint: .isDirectory)
    }

    func url(in root: URL) -> URL {
        let name = "\(id.uuidString)_\(date.timeIntervalSinceReferenceDate)_\(stock.rawValue)_\(position.exposuresBeforeShot).jpg"
        return Self.folder(root, projectID: projectID).appending(path: name)
    }

    static func newestFirst(_ a: Self, _ b: Self) -> Bool {
        if a.date != b.date { return a.date > b.date }
        return a.id.uuidString > b.id.uuidString
    }

    static func list(in root: URL, projectID: UUID) throws -> [Self] {
        let directory = folder(root, projectID: projectID)
        do {
            let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [])
            return files.compactMap { Self(file: $0, projectID: projectID) }.sorted(by: newestFirst)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return []
        }
    }

    /// An original-only recovery must never reuse the previous staged print.
    static func staged(in folder: URL, originalOnly: Bool) -> URL {
        folder.appending(path: originalOnly ? "review-original.jpg" : "review.jpg")
    }

    /// Downsample the actual output, including the chosen rails and grain.
    /// Neither the full-resolution photo nor its EXIF is duplicated in the album.
    static func stage(from file: URL, originalOnly: Bool) throws {
        let target = staged(in: file.deletingLastPathComponent(), originalOnly: originalOnly)
        if FileManager.default.fileExists(atPath: target.path) { return }
        let bytes = NSMutableData()
        guard let image = CameraColor.thumbnail(file, longEdge: reviewSize),
              let writer = CGImageDestinationCreateWithData(bytes, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw CameraPhotoError.processing
        }
        // An ImageIO thumbnail of HEIF10 can still be packed RGB10. JPEG
        // cannot encode that layout. Convert only the review-sized image,
        // preserving the original 10-bit file delivered to Photos.
        let review: CGImage
        if image.bitsPerComponent == 8 {
            review = image
        } else {
            guard let canvas = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                         bytesPerRow: 0, space: CameraColor.display,
                                         bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
                throw CameraPhotoError.processing
            }
            canvas.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            guard let converted = canvas.makeImage() else { throw CameraPhotoError.processing }
            review = converted
        }
        CGImageDestinationAddImage(writer, review, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        guard CGImageDestinationFinalize(writer) else { throw CameraPhotoError.processing }
        try (bytes as Data).write(to: target, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}

/// Keep scrolling and large-image decoding off the shutter and print queues.
actor CameraAlbumReader {
    private let root: URL

    init(root: URL) { self.root = root }

    func list(projectID: UUID) throws -> [CameraAlbumPhoto] {
        try CameraAlbumPhoto.list(in: root, projectID: projectID)
    }

    func image(_ photo: CameraAlbumPhoto, longEdge: Int) -> CGImage? {
        guard !Task.isCancelled else { return nil }
        return autoreleasepool { CameraColor.thumbnail(photo.url(in: root), longEdge: longEdge) }
    }

    func remove(_ photo: CameraAlbumPhoto) throws {
        try FileManager.default.removeItem(at: photo.url(in: root))
    }
}
#endif
