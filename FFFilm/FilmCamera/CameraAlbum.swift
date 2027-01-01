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

/// The review's filename identifies its project roll. A LUT's arbitrary
/// Unicode label stays out of paths and is published before the JPEG rename.
nonisolated struct CameraAlbumPhoto: Identifiable, Hashable, Sendable {
    static let reviewSize = 2048
    let id: UUID
    let projectID: UUID
    let date: Date
    let look: CameraLook
    let position: RollPosition

    init(_ shot: CameraShot) {
        id = shot.id
        projectID = shot.albumProjectID
        date = shot.date
        look = shot.recipe.look
        position = shot.position
    }

    private init?(file: URL, projectID: UUID) throws {
        guard file.pathExtension == "jpg" else { return nil }
        let fields = file.deletingPathExtension().lastPathComponent.split(separator: "_")
        guard fields.count == 4, let id = UUID(uuidString: String(fields[0])),
              let time = Double(fields[1]), time.isFinite,
              let count = Int(fields[3]), count >= 0 else { return nil }
        self.id = id
        self.projectID = projectID
        date = Date(timeIntervalSinceReferenceDate: time)
        let key = fields[2]
        if let stock = FilmStock(rawValue: String(key)) {
            look = .stock(stock)
        } else if key.hasPrefix("lut-"), let lutID = UUID(uuidString: String(key.dropFirst(4))) {
            // The JPEG filename owns the roll identity. An absent or
            // undecodable sidecar only affects this photo's display name.
            // Propagate real I/O errors so protected storage can be retried.
            let label: Data?
            do { label = try Data(contentsOf: Self.labelFile(file)) }
            catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
                label = nil
            }
            if let label, let name = String(data: label, encoding: .utf8), !name.isEmpty {
                look = .lut(lutID, name)
            } else {
                look = .lut(lutID, "3D LUT " + lutID.uuidString.prefix(8))
            }
        } else { return nil }
        position = RollPosition(exposures: count)
    }

    static func folder(_ root: URL, projectID: UUID) -> URL {
        root.appending(path: "Album", directoryHint: .isDirectory)
            .appending(path: projectID.uuidString, directoryHint: .isDirectory)
    }

    func url(in root: URL) -> URL {
        let name = "\(id.uuidString)_\(date.timeIntervalSinceReferenceDate)_\(look.id)_\(position.exposuresBeforeShot).jpg"
        return Self.folder(root, projectID: projectID).appending(path: name)
    }

    static func labelFile(_ file: URL) -> URL {
        file.deletingPathExtension().appendingPathExtension("lutname")
    }

    static func newestFirst(_ a: Self, _ b: Self) -> Bool {
        if a.date != b.date { return a.date > b.date }
        return a.id.uuidString > b.id.uuidString
    }

    static func list(in root: URL, projectID: UUID) throws -> [Self] {
        let directory = folder(root, projectID: projectID)
        do {
            let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [])
            return try files.compactMap { try Self(file: $0, projectID: projectID) }.sorted(by: newestFirst)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return []
        }
    }

    /// An original-only recovery must never reuse the previous staged print.
    static func staged(in folder: URL, originalOnly: Bool) -> URL {
        folder.appending(path: originalOnly ? "review-original.jpg" : "review.jpg")
    }

    /// Downsample the confirmed output off the journal actor. A large HEIF
    /// decode must not hold up the next shutter's original or its roll number.
    @concurrent static func stage(from file: URL, to target: URL) async throws {
        try autoreleasepool {
            try reviewData(from: file).write(to: target, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
    }

    private static func reviewData(from file: URL) throws -> Data {
        let bytes = NSMutableData()
        guard let image = subsampledPrint(file) ?? CameraColor.thumbnail(file, longEdge: reviewSize),
              let writer = CGImageDestinationCreateWithData(bytes, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw CameraPhotoError.processing
        }
        // JPEG cannot encode packed RGB10. Finish scaling and converting to
        // 8-bit P3 in one draw, leaving the 10-bit file in Photos untouched.
        let review: CGImage
        let edge = max(image.width, image.height)
        if image.bitsPerComponent == 8, edge <= reviewSize {
            review = image
        } else {
            let scale = min(1, CGFloat(reviewSize) / CGFloat(edge))
            let width = max(1, Int((CGFloat(image.width) * scale).rounded()))
            let height = max(1, Int((CGFloat(image.height) * scale).rounded()))
            guard let canvas = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                         bytesPerRow: 0, space: CameraColor.display,
                                         bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
                throw CameraPhotoError.processing
            }
            canvas.interpolationQuality = .high
            canvas.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            guard let converted = canvas.makeImage() else { throw CameraPhotoError.processing }
            review = converted
        }
        CGImageDestinationAddImage(writer, review, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        guard CGImageDestinationFinalize(writer) else { throw CameraPhotoError.processing }
        return bytes as Data
    }

    /// Only the renderer's upright HEIF prints can bypass EXIF orientation.
    /// Defer decoding until the draw above. Some decoders ignore subsampling,
    /// so fall back to ImageIO's thumbnail path before drawing a full sensor.
    private static func subsampledPrint(_ file: URL) -> CGImage? {
        guard file.pathExtension == "heic",
              let source = CGImageSourceCreateWithURL(file as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              let factor = [8, 4, 2].first(where: { max(width, height) / $0 >= reviewSize }) else { return nil }
        let options: [CFString: Any] = [kCGImageSourceSubsampleFactor: factor, kCGImageSourceShouldCacheImmediately: false]
        guard let image = CGImageSourceCreateImageAtIndex(source, 0, options as CFDictionary),
              (reviewSize ... (2 * reviewSize)).contains(max(image.width, image.height)) else { return nil }
        return image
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
}
#endif
