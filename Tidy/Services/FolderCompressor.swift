import AVFoundation
import CryptoKit
import ImageIO

enum FolderCompressor {
    enum Kind: Sendable { case photo, video }

    struct Receipt: Codable, Sendable {
        let original: CleanupFile
        let copy: CleanupFile
        fileprivate let originalDigest: Data
        fileprivate let copyDigest: Data
    }

    static func kind(for file: CleanupFile) -> Kind? {
        guard file.bytes > 0, outputStem(file.url.lastPathComponent) == nil else { return nil }
        switch file.url.pathExtension.lowercased() {
        case "jpg", "jpeg", "heic", "heif", "png", "tiff", "tif": return .photo
        case "mov", "mp4", "m4v": return .video
        default: return nil
        }
    }

    static func savedReceipts(for files: [CleanupFile], history: FolderCompressionHistory? = .live) -> [Receipt] {
        guard let history else { return [] }
        let byURL = Dictionary(files.map { ($0.url.standardizedFileURL, $0) }, uniquingKeysWith: { first, _ in first })
        return files.compactMap { file in
            guard !Task.isCancelled, kind(for: file) != nil, let receipt = history.receipt(for: file),
                  let copy = byURL[receipt.copy.url.standardizedFileURL], !copy.isCloudOnly,
                  receipt.copy.matches(copy) else { return nil }
            return Receipt(original: file, copy: copy, originalDigest: receipt.originalDigest, copyDigest: receipt.copyDigest)
        }
    }

    static func compress(_ file: CleanupFile, in folder: URL, photos: ImageCompressionSettings,
                         videos: VideoCompressionPreset, requiresAccess: Bool = true,
                         history: FolderCompressionHistory? = .live) async throws -> Receipt? {
        guard let kind = kind(for: file) else { throw AppError.unsupportedMedia }
        let canAccess = folder.startAccessingSecurityScopedResource()
        guard canAccess || !requiresAccess else { throw folderUnavailable }
        defer { if canAccess { folder.stopAccessingSecurityScopedResource() } }
        try Task.checkCancellation()
        if let saved = history?.receipt(for: file),
           (try? FilesFolderScanner.coordinatedRead(saved.copy.url) { url in
               try FolderFileDeletion.validate(saved.copy, at: url, in: folder)
           }) != nil {
            return saved
        }
        try StorageService().ensureSpace(for: file.bytes)

        let manager = FileManager.default
        let staging = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: staging) }
        let source = staging.appendingPathComponent(file.url.lastPathComponent)
        let sourceDigest = try FilesFolderScanner.coordinatedRead(file.url) { url in
            try FolderFileDeletion.validate(file, at: url, in: folder)
            try manager.copyItem(at: url, to: source)
            try FolderFileDeletion.validate(file, at: url, in: folder)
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
        let receipt = Receipt(original: file, copy: copy, originalDigest: sourceDigest, copyDigest: encodedDigest)
        do { try history?.save(receipt) } catch {
            Log.compression.error("Couldn’t save a folder compression receipt: \(error.localizedDescription, privacy: .private)")
        }
        return receipt
    }

    static func deleteOriginal(_ receipt: Receipt, in folder: URL, requiresAccess: Bool = true,
                               history: FolderCompressionHistory? = .live) throws {
        try FolderFileDeletion.delete(receipt.original, in: folder, keeping: receipt.copy, requiresAccess: requiresAccess) { original, copy in
            guard let copy, try digest(copy) == receipt.copyDigest else { throw copyUnavailable }
            guard try digest(original) == receipt.originalDigest else { throw sourceChanged }
        }
        history?.remove(receipt.original)
    }

    private static func publish(_ encoded: URL, beside file: CleanupFile, folder: URL,
                                expectedDigest: Data, bytes: Int64) throws -> CleanupFile {
        let coordinator = NSFileCoordinator()
        let parent = file.url.deletingLastPathComponent()
        var failure: NSError?
        var outcome: Result<CleanupFile, Error>?
        coordinator.coordinate(writingItemAt: parent, options: [], error: &failure) { directory in
            outcome = Result {
                try FolderFileDeletion.validate(file, at: directory.appendingPathComponent(file.url.lastPathComponent), in: folder)
                let manager = FileManager.default
                let base = file.url.deletingPathExtension().lastPathComponent
                let relativeDirectory = (file.path as NSString).deletingLastPathComponent
                func snapshot(_ url: URL) throws -> CleanupFile {
                    let relative = relativeDirectory.isEmpty ? url.lastPathComponent : relativeDirectory + "/" + url.lastPathComponent
                    let info = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey])
                    guard info.isRegularFile == true, info.isSymbolicLink != true, info.fileSize.map(Int64.init) == bytes
                    else { throw copyUnavailable }
                    return CleanupFile(url: url, path: relative, bytes: bytes, modified: info.contentModificationDate, isCloudOnly: false)
                }

                let previous = try manager.contentsOfDirectory(atPath: directory.path).filter {
                    outputStem($0)?.caseInsensitiveCompare(base) == .orderedSame
                }.sorted()
                for name in previous {
                    try Task.checkCancellation()
                    let url = directory.appendingPathComponent(name)
                    guard let copy = try? snapshot(url), !Task.isCancelled else { continue }
                    if (try? digest(url)) == expectedDigest { return copy }
                }
                try Task.checkCancellation()
                guard previous.isEmpty else {
                    throw AppError.underlying(String(localized: "A compressed copy already exists. Review the existing files in Clean Downloads before compressing this original again."))
                }

                let temp = directory.appendingPathComponent(".tidy-\(UUID().uuidString)")
                defer { try? manager.removeItem(at: temp) }
                try manager.copyItem(at: encoded, to: temp)
                guard try digest(temp) == expectedDigest else { throw copyUnavailable }
                try Task.checkCancellation()

                let output = directory.appendingPathComponent(base + "_tidy").appendingPathExtension(encoded.pathExtension)
                try manager.moveItem(at: temp, to: output)
                return try snapshot(output)
            }
        }
        if let failure { throw failure }
        guard let outcome else { throw folderUnavailable }
        return try outcome.get()
    }

    private static func outputStem(_ name: String) -> String? {
        let stem = (name as NSString).deletingPathExtension
        guard let marker = stem.range(of: "_tidy(?:_[0-9]+)?$", options: [.regularExpression, .caseInsensitive]) else { return nil }
        return String(stem[..<marker.lowerBound])
    }

    private static func fileSize(_ url: URL) throws -> Int64 {
        Int64(try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
    }

    private static func digest(_ url: URL) throws -> Data {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var hash = SHA256()
        while let data = try file.read(upToCount: 512 * 1024), !data.isEmpty {
            try Task.checkCancellation()
            hash.update(data: data)
        }
        return Data(hash.finalize())
    }

    private static var folderUnavailable: AppError { .assetUnavailable }
    private static var sourceChanged: AppError {
        .underlying(String(localized: "The original file changed. Scan the folder again before compressing or removing it."))
    }
    private static var copyUnavailable: AppError {
        .underlying(String(localized: "The compressed copy could not be verified. The original was kept."))
    }
}
