import AVFoundation
import CryptoKit
import ImageIO

enum FolderCompressor {
    enum Kind: Sendable { case photo, video }

    struct Receipt: Sendable {
        let original: CleanupFile
        let copy: CleanupFile
        fileprivate let originalDigest: SHA256.Digest
        fileprivate let copyDigest: SHA256.Digest
    }

    static func kind(for file: CleanupFile) -> Kind? {
        guard file.bytes > 0, !file.url.deletingPathExtension().lastPathComponent.contains("_tidy") else { return nil }
        switch file.url.pathExtension.lowercased() {
        case "jpg", "jpeg", "heic", "heif", "png", "tiff", "tif": return .photo
        case "mov", "mp4", "m4v": return .video
        default: return nil
        }
    }

    static func compress(_ file: CleanupFile, in folder: URL, photos: ImageCompressionSettings,
                         videos: VideoCompressionPreset, requiresAccess: Bool = true) async throws -> Receipt? {
        guard let kind = kind(for: file) else { throw AppError.unsupportedMedia }
        let canAccess = folder.startAccessingSecurityScopedResource()
        guard canAccess || !requiresAccess else { throw folderUnavailable }
        defer { if canAccess { folder.stopAccessingSecurityScopedResource() } }
        try Task.checkCancellation()
        try StorageService().ensureSpace(for: file.bytes)

        let manager = FileManager.default
        let staging = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: staging) }
        let source = staging.appendingPathComponent(file.url.lastPathComponent)
        let sourceDigest = try FilesFolderScanner.coordinatedRead(file.url) { url in
            try checkOriginal(file, at: url, in: folder)
            try manager.copyItem(at: url, to: source)
            try checkOriginal(file, at: url, in: folder)
            return try digest(source)
        }
        try Task.checkCancellation()

        let encoded: URL
        switch kind {
        case .photo:
            let original = try Data(contentsOf: source, options: .mappedIfSafe)
            // Preserve transparency by keeping it in Files rather than flattening it during compression.
            if let imageSource = CGImageSourceCreateWithData(original as CFData, nil) {
                let info = CGImageSourceCopyPropertiesAtIndex(imageSource, 0, nil) as? [CFString: Any]
                if CGImageSourceGetCount(imageSource) > 1 || info?[kCGImagePropertyHasAlpha] as? Bool == true { return nil }
            }
            let copy = try await ImageCompressor.compressOffMain(original, settings: photos)
            encoded = staging.appendingPathComponent("Compressed").appendingPathExtension(copy.format.fileExtension)
            try copy.data.write(to: encoded)
            guard let image = CGImageSourceCreateWithURL(encoded as CFURL, nil), CGImageSourceGetCount(image) > 0
            else { throw AppError.encodingFailed(String(localized: "The compressed image can’t be opened.")) }
        case .video:
            let asset = AVURLAsset(url: source)
            let sourceAudio = try await asset.loadTracks(withMediaType: .audio)
            let sourceVideo = try await asset.loadTracks(withMediaType: .video)
            guard sourceAudio.count <= 1, sourceVideo.count == 1 else { return nil }
            let copy = try await VideoCompressor().compress(asset: asset, preset: videos,
                                                            keepLocation: photos.keepLocation) { _ in }
            let moved = staging.appendingPathComponent("Compressed.mov")
            do { try manager.moveItem(at: copy.url, to: moved) } catch {
                try? manager.removeItem(at: copy.url)
                throw error
            }
            encoded = moved
            let playable = AVURLAsset(url: encoded)
            let audio = try await playable.loadTracks(withMediaType: .audio)
            guard try await playable.load(.isPlayable), audio.count == sourceAudio.count else {
                throw AppError.encodingFailed(String(localized: "The compressed video can’t be played."))
            }
        }

        try Task.checkCancellation()
        let encodedBytes = try fileSize(encoded)
        guard encodedBytes > 0, Double(encodedBytes) < Double(file.bytes) * 0.95 else { return nil }
        let encodedDigest = try digest(encoded)
        let copy = try publish(encoded, beside: file, folder: folder, expectedDigest: encodedDigest, bytes: encodedBytes)
        return Receipt(original: file, copy: copy, originalDigest: sourceDigest, copyDigest: encodedDigest)
    }

    static func trashOriginal(_ receipt: Receipt, in folder: URL, requiresAccess: Bool = true) throws {
        let canAccess = folder.startAccessingSecurityScopedResource()
        guard canAccess || !requiresAccess else { throw folderUnavailable }
        defer { if canAccess { folder.stopAccessingSecurityScopedResource() } }
        let coordinator = NSFileCoordinator()
        var failure: NSError?
        var outcome: Result<Void, Error>?
        coordinator.coordinate(readingItemAt: receipt.copy.url, options: .withoutChanges,
                                writingItemAt: receipt.original.url, options: .forDeleting, error: &failure) { copy, original in
            outcome = Result {
                try checkOriginal(receipt.original, at: original, in: folder)
                try validateRegularFile(copy, in: folder)
                guard try digest(copy) == receipt.copyDigest else { throw copyUnavailable }
                guard try digest(original) == receipt.originalDigest else { throw sourceChanged }
                try Task.checkCancellation()
                try FileManager.default.trashItem(at: original, resultingItemURL: nil)
            }
        }
        if let failure { throw failure }
        guard let outcome else { throw folderUnavailable }
        try outcome.get()
    }

    private static func publish(_ encoded: URL, beside file: CleanupFile, folder: URL,
                                expectedDigest: SHA256.Digest, bytes: Int64) throws -> CleanupFile {
        let coordinator = NSFileCoordinator()
        let parent = file.url.deletingLastPathComponent()
        var failure: NSError?
        var outcome: Result<CleanupFile, Error>?
        coordinator.coordinate(writingItemAt: parent, options: [], error: &failure) { directory in
            outcome = Result {
                try checkOriginal(file, at: directory.appendingPathComponent(file.url.lastPathComponent), in: folder)
                let manager = FileManager.default
                let base = file.url.deletingPathExtension().lastPathComponent
                let temp = directory.appendingPathComponent(".tidy-\(UUID().uuidString)")
                defer { try? manager.removeItem(at: temp) }
                try manager.copyItem(at: encoded, to: temp)
                guard try digest(temp) == expectedDigest else { throw copyUnavailable }
                try Task.checkCancellation()

                for index in 0..<1_000 {
                    let suffix = index == 0 ? "_tidy" : "_tidy_\(index + 1)"
                    let output = directory.appendingPathComponent(base + suffix).appendingPathExtension(encoded.pathExtension)
                    if manager.fileExists(atPath: output.path) { continue }
                    try manager.moveItem(at: temp, to: output)
                    let path = (file.path as NSString).deletingLastPathComponent
                    let relative = path.isEmpty ? output.lastPathComponent : path + "/" + output.lastPathComponent
                    return CleanupFile(url: output, path: relative, bytes: bytes, modified: nil, isCloudOnly: false)
                }
                throw AppError.saveFailed(String(localized: "There are too many copies with this name."))
            }
        }
        if let failure { throw failure }
        guard let outcome else { throw folderUnavailable }
        return try outcome.get()
    }

    private static func checkOriginal(_ file: CleanupFile, at url: URL, in folder: URL) throws {
        try validateRegularFile(url, in: folder)
        var fresh = url
        fresh.removeAllCachedResourceValues()
        let properties = try fresh.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        guard properties.fileSize.map(Int64.init) == file.bytes,
              properties.contentModificationDate == file.modified else { throw sourceChanged }
    }

    private static func validateRegularFile(_ url: URL, in folder: URL) throws {
        let root = folder.resolvingSymlinksInPath().standardizedFileURL.path
        let path = url.resolvingSymlinksInPath().standardizedFileURL.path
        var fresh = url
        fresh.removeAllCachedResourceValues()
        let properties = try fresh.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey])
        guard path.hasPrefix(root + "/"), properties.isSymbolicLink != true, properties.isRegularFile == true
        else { throw folderUnavailable }
    }

    private static func fileSize(_ url: URL) throws -> Int64 {
        Int64(try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
    }

    private static func digest(_ url: URL) throws -> SHA256.Digest {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var hash = SHA256()
        while let data = try file.read(upToCount: 512 * 1024), !data.isEmpty {
            try Task.checkCancellation()
            hash.update(data: data)
        }
        return hash.finalize()
    }

    private static var folderUnavailable: AppError { .assetUnavailable }
    private static var sourceChanged: AppError {
        .underlying(String(localized: "The original file changed. Scan the folder again before compressing or removing it."))
    }
    private static var copyUnavailable: AppError {
        .underlying(String(localized: "The compressed copy could not be verified. The original was kept."))
    }
}
