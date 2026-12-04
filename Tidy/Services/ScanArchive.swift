import Foundation
import Photos
import Vision

/// Stores only analysis fingerprints and result metadata. Original images stay in Photos.
actor ScanArchive {
    static let shared = ScanArchive()

    struct Fingerprint: Codable, Sendable {
        let revision: Date?
        let hash: UInt64
        let featurePrint: Data?
    }

    struct Contents: Codable, Sendable {
        let version: Int
        let token: Data?
        let options: ScanOptions.Signature
        let fingerprints: [String: Fingerprint]
        let summary: Summary
    }

    struct Summary: Codable, Sendable {
        struct Group: Codable, Sendable {
            let id: UUID
            let items: [String]
            let keeper: String

            init(_ group: MediaGroup) {
                id = group.id
                items = group.items.map(\.id)
                keeper = group.keeperID
            }
        }

        let duplicates: [Group]
        let similar: [Group]
        let screenshots: [String]
        let videos: [String]
        let sizes: [String: Int64]
        let photoCount: Int
        let videoCount: Int
        let finishedAt: Date

        init(_ result: ScanResult) {
            duplicates = result.duplicates.map(Group.init)
            similar = result.similar.map(Group.init)
            screenshots = result.screenshots.map(\.id)
            videos = result.largeVideos.map(\.id)
            let items = (result.duplicates + result.similar).flatMap(\.items) + result.screenshots + result.largeVideos
            sizes = Dictionary(items.map { ($0.id, $0.fileSize) }, uniquingKeysWith: max)
            photoCount = result.photoCount
            videoCount = result.videoCount
            finishedAt = result.finishedAt
        }

        func restore(from library: PhotoLibraryService) -> ScanResult {
            let items = Dictionary(uniqueKeysWithValues: library.assets(withIDs: Array(sizes.keys))
                .filter { !$0.isHidden }.map { asset in
                    let id = asset.localIdentifier
                    return (id, MediaItem(asset: asset, fileSize: sizes[id] ?? 0))
                })
            func groups(_ records: [Group], kind: MediaGroupKind) -> [MediaGroup] {
                records.compactMap { record in
                    let visible = record.items.compactMap { items[$0] }
                    guard visible.count > 1, visible.contains(where: { $0.id == record.keeper }) else { return nil }
                    return MediaGroup(id: record.id, kind: kind, items: visible, keeperID: record.keeper)
                }
            }
            return ScanResult(duplicates: groups(duplicates, kind: .duplicate), similar: groups(similar, kind: .similar),
                              screenshots: screenshots.compactMap { items[$0] }, largeVideos: videos.compactMap { items[$0] },
                              photoCount: photoCount, videoCount: videoCount, finishedAt: finishedAt)
        }
    }

    private static let version = 1
    private var activeScan: UUID?

    func begin(_ id: UUID) -> Contents? {
        guard !Task.isCancelled else { return nil }
        activeScan = id
        return load()
    }

    func load() -> Contents? {
        guard let url = try? fileURL(), let data = try? Data(contentsOf: url),
              let contents = try? PropertyListDecoder().decode(Contents.self, from: data),
              contents.version == Self.version else { return nil }
        return contents
    }

    func save(_ id: UUID, token: Data?, options: ScanOptions.Signature, fingerprints: [String: Fingerprint], result: ScanResult) {
        guard !Task.isCancelled, id == activeScan,
              PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized else { return }
        do {
            let contents = Contents(version: Self.version, token: token, options: options, fingerprints: fingerprints, summary: Summary(result))
            let encoder = PropertyListEncoder()
            encoder.outputFormat = .binary
            let url = try fileURL()
            try encoder.encode(contents).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            Log.scan.notice("Couldn’t save scan history: \(error.localizedDescription, privacy: .public)")
        }
    }

    func clear() {
        activeScan = nil
        guard let url = try? fileURL() else { return }
        try? FileManager.default.removeItem(at: url)
    }

    private func fileURL() throws -> URL {
        var directory = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                     appropriateFor: nil, create: true)
            .appendingPathComponent("ScanHistory", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? directory.setResourceValues(values)
        return directory.appendingPathComponent("Library.plist")
    }

    static func changedAssets(since archivedToken: Data?) -> Set<String>? {
        guard let archivedToken else { return nil }
        do {
            guard let token = try NSKeyedUnarchiver.unarchivedObject(ofClass: PHPersistentChangeToken.self, from: archivedToken)
            else { return nil }
            let history = try PHPhotoLibrary.shared().fetchPersistentChanges(since: token)
            var ids = Set<String>()
            for change in history {
                try Task.checkCancellation()
                if let details = try change.changeDetails(for: .asset) {
                    ids.formUnion(details.insertedLocalIdentifiers)
                    ids.formUnion(details.updatedLocalIdentifiers)
                    ids.formUnion(details.deletedLocalIdentifiers)
                }
            }
            return ids
        } catch {
            return nil
        }
    }
}
