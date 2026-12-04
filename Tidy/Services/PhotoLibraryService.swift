import AVFoundation
import CoreGraphics
import Photos
import UIKit

/// The only type that talks to PhotoKit. All methods are safe to call from any thread.
final class PhotoLibraryService: @unchecked Sendable {
    static let shared = PhotoLibraryService()

    let imageManager = PHCachingImageManager()

    // MARK: Authorization

    var authorizationStatus: PHAuthorizationStatus {
        PHPhotoLibrary.authorizationStatus(for: .readWrite)
    }

    var hasAccess: Bool {
        let status = authorizationStatus
        return status == .authorized || status == .limited
    }

    func requestAuthorization() async -> PHAuthorizationStatus {
        await PHPhotoLibrary.requestAuthorization(for: .readWrite)
    }

    // MARK: Fetching

    func fetchAssets(_ mediaType: PHAssetMediaType, newestFirst: Bool = false) -> [PHAsset] {
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: !newestFirst)]
        options.includeHiddenAssets = false
        let result = PHAsset.fetchAssets(with: mediaType, options: options)
        var assets: [PHAsset] = []
        assets.reserveCapacity(result.count)
        result.enumerateObjects { asset, _, _ in assets.append(asset) }
        return assets
    }

    func fetchScreenshots() -> [PHAsset] {
        let collections = PHAssetCollection.fetchAssetCollections(
            with: .smartAlbum, subtype: .smartAlbumScreenshots, options: nil
        )
        guard let album = collections.firstObject else { return [] }
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        let result = PHAsset.fetchAssets(in: album, options: options)
        var assets: [PHAsset] = []
        assets.reserveCapacity(result.count)
        result.enumerateObjects { asset, _, _ in assets.append(asset) }
        return assets
    }

    func assets(withIDs ids: [String]) -> [PHAsset] {
        guard !ids.isEmpty else { return [] }
        let result = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
        var assets: [PHAsset] = []
        result.enumerateObjects { asset, _, _ in assets.append(asset) }
        return assets
    }

    /// On-disk size of the asset's primary resource (original photo or video file).
    /// `fileSize` is read through KVC on the public `PHAssetResource` class; it is the only
    /// way to get the size without downloading the full original.
    func fileSize(of asset: PHAsset) -> Int64 {
        let resources = PHAssetResource.assetResources(for: asset)
        let preferred: [PHAssetResourceType] = asset.mediaType == .video
            ? [.fullSizeVideo, .video]
            : [.fullSizePhoto, .photo]
        let primary = preferred.lazy.compactMap { type in resources.first { $0.type == type } }.first
            ?? resources.first
        guard let resource = primary else { return 0 }
        var total = (resource.value(forKey: "fileSize") as? NSNumber)?.int64Value ?? 0
        // Live Photos also store a paired video that is freed together with the photo.
        if asset.mediaSubtypes.contains(.photoLive),
           let paired = resources.first(where: { $0.type == .pairedVideo }) {
            total += (paired.value(forKey: "fileSize") as? NSNumber)?.int64Value ?? 0
        }
        return total
    }

    func makeItems(_ assets: [PHAsset]) -> [MediaItem] {
        assets.map { MediaItem(asset: $0, fileSize: fileSize(of: $0)) }
    }

    // MARK: Image loading

    /// Small, locally available image used for analysis. Never hits the network.
    func analysisImage(for asset: PHAsset, side: CGFloat = 256) async -> CGImage? {
        let options = PHImageRequestOptions()
        options.deliveryMode = .highQualityFormat
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = false
        options.isSynchronous = false
        options.version = .current

        let once = ResumeOnce()
        return await withCheckedContinuation { continuation in
            imageManager.requestImage(
                for: asset,
                targetSize: CGSize(width: side, height: side),
                contentMode: .aspectFit,
                options: options
            ) { image, info in
                let degraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
                if degraded && image != nil { return } // wait for the final callback
                guard once.claim() else { return }
                continuation.resume(returning: image?.cgImage)
            }
        }
    }

    /// Full original image data (downloads from iCloud if needed).
    func originalImageData(for asset: PHAsset) async throws -> Data {
        let options = PHImageRequestOptions()
        options.deliveryMode = .highQualityFormat
        options.isNetworkAccessAllowed = true
        options.version = .current

        let once = ResumeOnce()
        return try await withCheckedThrowingContinuation { continuation in
            imageManager.requestImageDataAndOrientation(for: asset, options: options) { data, _, _, info in
                guard once.claim() else { return }
                if let data {
                    continuation.resume(returning: data)
                } else if (info?[PHImageCancelledKey] as? Bool) == true {
                    continuation.resume(throwing: AppError.cancelled)
                } else if (info?[PHImageResultIsInCloudKey] as? Bool) == true {
                    continuation.resume(throwing: AppError.iCloudDownloadFailed)
                } else if let error = info?[PHImageErrorKey] as? Error {
                    continuation.resume(throwing: AppError.wrap(error))
                } else {
                    continuation.resume(throwing: AppError.assetUnavailable)
                }
            }
        }
    }

    /// Playable/readable `AVAsset` for a video (downloads from iCloud if needed).
    func avAsset(for asset: PHAsset) async throws -> AVAsset {
        let options = PHVideoRequestOptions()
        options.deliveryMode = .highQualityFormat
        options.isNetworkAccessAllowed = true
        options.version = .current

        let once = ResumeOnce()
        let box: UncheckedBox<AVAsset> = try await withCheckedThrowingContinuation { continuation in
            imageManager.requestAVAsset(forVideo: asset, options: options) { avAsset, _, info in
                guard once.claim() else { return }
                if let avAsset {
                    continuation.resume(returning: UncheckedBox(avAsset))
                } else if let error = info?[PHImageErrorKey] as? Error {
                    continuation.resume(throwing: AppError.wrap(error))
                } else if (info?[PHImageResultIsInCloudKey] as? Bool) == true {
                    continuation.resume(throwing: AppError.iCloudDownloadFailed)
                } else {
                    continuation.resume(throwing: AppError.assetUnavailable)
                }
            }
        }
        return box.value
    }

    // MARK: Changes

    /// Moves the assets to "Recently Deleted". iOS shows its own confirmation sheet.
    func delete(ids: [String]) async throws {
        let assets = self.assets(withIDs: ids)
        guard !assets.isEmpty else { return }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.deleteAssets(assets as NSArray)
            }
            Log.photos.info("Deleted \(assets.count) assets")
        } catch {
            let wrapped = AppError.wrap(error)
            if wrapped == .userCancelled { throw wrapped }
            throw AppError.deleteFailed(error.localizedDescription)
        }
    }

    /// Saves compressed image data as a new asset that inherits the original's date, location
    /// and favorite flag so it sorts into the same place in the library.
    func saveImage(data: Data, fileExtension: String, basedOn original: PHAsset, keepLocation: Bool) async throws {
        let filename = Self.filename(for: original, extension: fileExtension)
        do {
            try await PHPhotoLibrary.shared().performChanges {
                let request = PHAssetCreationRequest.forAsset()
                let options = PHAssetResourceCreationOptions()
                options.originalFilename = filename
                request.addResource(with: .photo, data: data, options: options)
                request.creationDate = original.creationDate
                request.location = keepLocation ? original.location : nil
                request.isFavorite = original.isFavorite
            }
        } catch {
            throw AppError.saveFailed(error.localizedDescription)
        }
    }

    func saveVideo(fileURL: URL, basedOn original: PHAsset, keepLocation: Bool) async throws {
        let filename = Self.filename(for: original, extension: fileURL.pathExtension)
        do {
            try await PHPhotoLibrary.shared().performChanges {
                let request = PHAssetCreationRequest.forAsset()
                let options = PHAssetResourceCreationOptions()
                options.originalFilename = filename
                options.shouldMoveFile = true
                request.addResource(with: .video, fileURL: fileURL, options: options)
                request.creationDate = original.creationDate
                request.location = keepLocation ? original.location : nil
                request.isFavorite = original.isFavorite
            }
        } catch {
            throw AppError.saveFailed(error.localizedDescription)
        }
    }

    private static func filename(for asset: PHAsset, extension ext: String) -> String {
        let original = PHAssetResource.assetResources(for: asset).first?.originalFilename ?? "IMG"
        let base = (original as NSString).deletingPathExtension
        return "\(base)_tidy.\(ext.lowercased())"
    }
}

/// Wraps a non-Sendable framework object that is safe to hand over once.
struct UncheckedBox<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
}
