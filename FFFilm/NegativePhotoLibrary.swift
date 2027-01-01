#if os(iOS)
import Photos

/// Add-only access keeps saving independent from permission to read existing photos.
@MainActor
protocol NegativePhotoSaving {
    func requestAccess() async -> Bool
    func save(_ file: URL) async throws
}

/// Each rendition is a separate album photo. One Photos transaction covers a
/// shutter press so a retry cannot append just the missing half of a pair.
@MainActor
protocol CameraPhotoSaving {
    func requestAccess() async -> Bool
    func save(_ files: [URL], takenAt: Date) async throws
}

struct NegativePhotoLibrary: NegativePhotoSaving, CameraPhotoSaving {
    func requestAccess() async -> Bool {
        let status = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        guard status == .notDetermined else { return status == .authorized }
        return await PHPhotoLibrary.requestAuthorization(for: .addOnly) == .authorized
    }

    func save(_ file: URL) async throws {
        // Photos reads the original encoded file. The caller retains it until this
        // transaction completes; do not move/delete it while Photos is importing.
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetCreationRequest.forAsset().addResource(with: .photo, fileURL: file, options: nil)
        }
    }

    func save(_ files: [URL], takenAt: Date) async throws {
        do {
            try await PHPhotoLibrary.shared().performChanges {
                for file in files {
                    let request = PHAssetCreationRequest.forAsset()
                    request.creationDate = takenAt
                    request.addResource(with: .photo, fileURL: file, options: nil)
                }
            }
        } catch let failure as PHPhotosError {
            // Permission and free space can change while the GPU renders.
            switch failure.code {
            case .accessRestricted, .accessUserDenied: throw CameraPhotoError.denied
            case .notEnoughSpace: throw CameraPhotoError.storage
            default: throw failure
            }
        }
    }
}
#endif
