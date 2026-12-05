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

    func assets(withIDs ids: [String]) -> [PHAsset] {
        guard !ids.isEmpty else { return [] }
        let result = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
        var assets: [PHAsset] = []
        result.enumerateObjects { asset, _, _ in assets.append(asset) }
        return assets
    }

    /// Size of the primary photo or video resource without downloading the original.
    func fileSize(of asset: PHAsset, resources: [PHAssetResource]? = nil) -> Int64 {
        let resources = resources ?? PHAssetResource.assetResources(for: asset)
        let preferred: [PHAssetResourceType] = asset.mediaType == .video
            ? [.fullSizeVideo, .video]
            : [.fullSizePhoto, .photo]
        let primary = preferred.lazy.compactMap { type in resources.first { $0.type == type } }.first
            ?? resources.first
        guard let resource = primary else { return 0 }
        var total = resourceSize(resource)
        // Live Photos also store a paired video that is freed together with the photo.
        if asset.mediaSubtypes.contains(.photoLive),
           let paired = resources.first(where: { $0.type == .pairedVideo }) {
            total += resourceSize(paired)
        }
        return total
    }

    private func resourceSize(_ resource: PHAssetResource) -> Int64 {
        // Resolve the public iOS 27 getter at runtime so older Xcode SDKs can also build Tidy.
        if #available(iOS 27, *), resource.responds(to: NSSelectorFromString("dataSize")),
           let bytes = resource.value(forKey: "dataSize") as? NSNumber {
            return bytes.int64Value
        }
        // Earlier SDKs don't expose a public size. Guard the existing compatibility lookup.
        guard resource.responds(to: NSSelectorFromString("fileSize")) else { return 0 }
        return (resource.value(forKey: "fileSize") as? NSNumber)?.int64Value ?? 0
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

        return try? await imageRequest { complete in
            imageManager.requestImage(
                for: asset,
                targetSize: CGSize(width: side, height: side),
                contentMode: .aspectFit,
                options: options
            ) { image, info in
                let degraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
                if degraded && image != nil { return } // wait for the final callback
                complete(.success(image?.cgImage))
            }
        }
    }

    func previewImage(for asset: PHAsset) async throws -> UIImage {
        let options = PHImageRequestOptions()
        options.deliveryMode = .highQualityFormat
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = true
        let box: UncheckedBox<UIImage> = try await imageRequest { complete in
            imageManager.requestImage(for: asset, targetSize: CGSize(width: 1800, height: 1800),
                                      contentMode: .aspectFit, options: options) { image, info in
                if info?[PHImageResultIsDegradedKey] as? Bool == true { return }
                if let image {
                    complete(.success(UncheckedBox(image)))
                } else if info?[PHImageResultIsInCloudKey] as? Bool == true {
                    complete(.failure(AppError.iCloudDownloadFailed))
                } else {
                    complete(.failure(AppError.assetUnavailable))
                }
            }
        }
        try Task.checkCancellation()
        return box.value
    }

    /// Full original image data (downloads from iCloud if needed).
    func originalImageData(for asset: PHAsset) async throws -> Data {
        let options = PHImageRequestOptions()
        options.deliveryMode = .highQualityFormat
        options.isNetworkAccessAllowed = true
        options.version = .current

        return try await imageRequest { complete in
            imageManager.requestImageDataAndOrientation(for: asset, options: options) { data, _, _, info in
                if let data {
                    complete(.success(data))
                } else if (info?[PHImageCancelledKey] as? Bool) == true {
                    complete(.failure(AppError.cancelled))
                } else if (info?[PHImageResultIsInCloudKey] as? Bool) == true {
                    complete(.failure(AppError.iCloudDownloadFailed))
                } else if let error = info?[PHImageErrorKey] as? Error {
                    complete(.failure(AppError.wrap(error)))
                } else {
                    complete(.failure(AppError.assetUnavailable))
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

        let box: UncheckedBox<AVAsset> = try await imageRequest { complete in
            imageManager.requestAVAsset(forVideo: asset, options: options) { avAsset, _, info in
                if let avAsset {
                    complete(.success(UncheckedBox(avAsset)))
                } else if (info?[PHImageCancelledKey] as? Bool) == true {
                    complete(.failure(AppError.cancelled))
                } else if let error = info?[PHImageErrorKey] as? Error {
                    complete(.failure(AppError.wrap(error)))
                } else if (info?[PHImageResultIsInCloudKey] as? Bool) == true {
                    complete(.failure(AppError.iCloudDownloadFailed))
                } else {
                    complete(.failure(AppError.assetUnavailable))
                }
            }
        }
        return box.value
    }

    private func imageRequest<Value: Sendable>(
        _ start: (@escaping @Sendable (Result<Value, Error>) -> Void) -> PHImageRequestID
    ) async throws -> Value {
        let pending = PendingPhotoRequest<Value>()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard pending.begin(continuation) else {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                let id = start { pending.complete($0) }
                if pending.record(id) { imageManager.cancelImageRequest(id) }
            }
        } onCancel: {
            if let id = pending.cancel() { self.imageManager.cancelImageRequest(id) }
        }
    }

    // MARK: Changes

    /// Moves the assets to "Recently Deleted". iOS shows its own confirmation sheet.
    @discardableResult
    func delete(ids: [String]) async throws -> Set<String> {
        guard hasAccess else { throw AppError.photoAccessDenied }
        let assets = await Task.detached(priority: .userInitiated) { self.assets(withIDs: ids) }.value
        guard !assets.isEmpty else { return [] }
        guard assets.allSatisfy({ $0.canPerform(.delete) }) else {
            throw AppError.deleteFailed(String(localized: "Photos doesn’t allow Tidy to remove one or more selected originals. Try removing them individually in Photos."))
        }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.deleteAssets(assets as NSArray)
            }
            Log.photos.info("Deleted \(assets.count) assets")
            return Set(assets.map(\.localIdentifier))
        } catch {
            let wrapped = AppError.wrap(error)
            if wrapped == .userCancelled { throw wrapped }
            throw AppError.deleteFailed(error.localizedDescription)
        }
    }

    /// Saves compressed image data as a new asset that inherits the original's date, location
    /// and favorite flag so it sorts into the same place in the library.
    func saveImage(data: Data, fileExtension: String, basedOn original: PHAsset, keepLocation: Bool) async throws -> String? {
        let filename = Self.filename(for: original, extension: fileExtension)
        let identifier = CreatedAssetIdentifier()
        do {
            try await PHPhotoLibrary.shared().performChanges {
                let request = PHAssetCreationRequest.forAsset()
                let options = PHAssetResourceCreationOptions()
                options.originalFilename = filename
                request.addResource(with: .photo, data: data, options: options)
                request.creationDate = original.creationDate
                request.location = keepLocation ? original.location : nil
                request.isFavorite = original.isFavorite
                identifier.set(request.placeholderForCreatedAsset?.localIdentifier)
            }
        } catch {
            throw AppError.saveFailed(error.localizedDescription)
        }
        return identifier.value
    }

    func saveVideo(fileURL: URL, basedOn original: PHAsset, keepLocation: Bool) async throws -> String? {
        let filename = Self.filename(for: original, extension: fileURL.pathExtension)
        let identifier = CreatedAssetIdentifier()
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
                identifier.set(request.placeholderForCreatedAsset?.localIdentifier)
            }
        } catch {
            throw AppError.saveFailed(error.localizedDescription)
        }
        return identifier.value
    }

    private static func filename(for asset: PHAsset, extension ext: String) -> String {
        let original = PHAssetResource.assetResources(for: asset).first?.originalFilename ?? "IMG"
        let base = (original as NSString).deletingPathExtension
        return "\(base)_tidy.\(ext.lowercased())"
    }
}

/// PhotoKit creates the identifier inside its change block and reports success separately.
private final class CreatedAssetIdentifier: @unchecked Sendable {
    private let lock = NSLock()
    private var identifier: String?

    var value: String? { lock.withLock { identifier } }

    func set(_ value: String?) { lock.withLock { identifier = value } }
}

/// PhotoKit can complete synchronously or return its request ID after the Swift task was cancelled.
private final class PendingPhotoRequest<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Value, Error>?
    private var requestID: PHImageRequestID?
    private var cancelled = false

    func begin(_ continuation: CheckedContinuation<Value, Error>) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !cancelled else { return false }
        self.continuation = continuation
        return true
    }

    func record(_ id: PHImageRequestID) -> Bool {
        lock.lock(); defer { lock.unlock() }
        if continuation != nil { requestID = id }
        return cancelled
    }

    func complete(_ result: Result<Value, Error>) {
        lock.lock()
        let continuation = self.continuation
        self.continuation = nil
        requestID = nil
        lock.unlock()
        continuation?.resume(with: result)
    }

    func cancel() -> PHImageRequestID? {
        lock.lock()
        cancelled = true
        let continuation = self.continuation
        let id = requestID
        self.continuation = nil
        requestID = nil
        lock.unlock()
        continuation?.resume(throwing: CancellationError())
        return id
    }
}

/// Wraps a non-Sendable framework object that is safe to hand over once.
struct UncheckedBox<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
}
