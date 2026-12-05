import CryptoKit
import Foundation

struct CleanupFile: Identifiable, Hashable, Codable, Sendable {
    let url: URL
    let path: String
    let bytes: Int64
    let modified: Date?
    let isCloudOnly: Bool

    var id: URL { url }

    func matches(_ other: CleanupFile) -> Bool {
        url.standardizedFileURL == other.url.standardizedFileURL && bytes == other.bytes && modified == other.modified
    }
}

struct FilesFolderReport: Sendable {
    let files: [CleanupFile]
    let duplicates: [[CleanupFile]]
    let skippedCount: Int

    func removing(_ ids: Set<URL>) -> Self {
        let groups = duplicates.map { $0.filter { !ids.contains($0.id) } }.filter { $0.count > 1 }
        return Self(files: files.filter { !ids.contains($0.id) }, duplicates: groups, skippedCount: skippedCount)
    }
}

enum FilesFolderScanner {
    private static let keys: Set<URLResourceKey> = [
        .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey,
        .contentModificationDateKey, .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey,
    ]
    private static let chunkSize = 512 * 1024

    static func scan(folder: URL, requiresAccess: Bool = true, checkDuplicates: Bool = true,
                     progress: (String) -> Void = { _ in }) throws -> FilesFolderReport {
        let accessed = folder.startAccessingSecurityScopedResource()
        guard accessed || !requiresAccess else {
            throw AppError.underlying(String(localized: "Tidy couldn’t access this folder. Choose the folder again."))
        }
        defer { if accessed { folder.stopAccessingSecurityScopedResource() } }

        progress(String(localized: "Reading folder…"))
        var skipped = 0
        let files = try coordinatedRead(folder) { root in
            let prefix = root.standardizedFileURL.path + "/"
            guard let iterator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys),
                options: [.skipsHiddenFiles, .skipsPackageDescendants], errorHandler: { _, _ in
                    skipped += 1
                    return true
                }) else {
                throw CocoaError(.fileReadNoPermission)
            }
            var result: [CleanupFile] = []
            for case let url as URL in iterator {
                try Task.checkCancellation()
                do {
                    let info = try url.resourceValues(forKeys: keys)
                    // The enumerator already avoids traversing links. Ignore the link itself.
                    guard info.isSymbolicLink != true, info.isRegularFile == true,
                          let size = info.fileSize, size >= 0 else { continue }
                    let path = url.standardizedFileURL.path
                    guard path.hasPrefix(prefix) else { continue }
                    result.append(CleanupFile(url: url, path: String(path.dropFirst(prefix.count)), bytes: Int64(size),
                                              modified: info.contentModificationDate, isCloudOnly: cloudOnly(info)))
                } catch {
                    skipped += 1
                }
            }
            return result.sorted { $0.bytes != $1.bytes ? $0.bytes > $1.bytes : $0.path < $1.path }
        }

        guard checkDuplicates else { return FilesFolderReport(files: files, duplicates: [], skippedCount: skipped) }
        progress(String(localized: "Checking identical files…"))
        let comparable = files.filter { $0.bytes > 0 && !$0.isCloudOnly }
        var identical: [[CleanupFile]] = []
        var unverified = Set<URL>()
        for sameSize in Dictionary(grouping: comparable, by: \.bytes).values where sameSize.count > 1 {
            try Task.checkCancellation()
            var matchingHashes: [SHA256.Digest: [CleanupFile]] = [:]
            for file in sameSize {
                try Task.checkCancellation()
                do {
                    matchingHashes[try digest(file), default: []].append(file)
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    unverified.insert(file.id)
                }
            }
            // Confirm equal bytes after hashing. A hash match alone is never used to label a copy.
            for matches in matchingHashes.values where matches.count > 1 {
                var groups: [[CleanupFile]] = []
                for file in matches {
                    try Task.checkCancellation()
                    do {
                        if let index = try groups.firstIndex(where: { try equalContents(file, $0[0]) }) {
                            groups[index].append(file)
                        } else {
                            groups.append([file])
                        }
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        unverified.insert(file.id)
                    }
                }
                identical.append(contentsOf: groups.filter { $0.count > 1 })
            }
        }
        let groups = identical.sorted {
            let first = $0[0], second = $1[0]
            return first.bytes != second.bytes ? first.bytes > second.bytes : first.path < second.path
        }
        return FilesFolderReport(files: files, duplicates: groups, skippedCount: skipped + unverified.count)
    }

    private static func cloudOnly(_ info: URLResourceValues) -> Bool {
        info.isUbiquitousItem == true && info.ubiquitousItemDownloadingStatus != .current
            && info.ubiquitousItemDownloadingStatus != .downloaded
    }

    private static func check(_ file: CleanupFile, at url: URL) throws {
        var fresh = url
        fresh.removeAllCachedResourceValues()
        let current = try fresh.resourceValues(forKeys: keys)
        guard current.isRegularFile == true, current.isSymbolicLink != true,
              current.fileSize.map(Int64.init) == file.bytes, current.contentModificationDate == file.modified,
              !cloudOnly(current) else { throw CocoaError(.fileReadUnknown) }
    }

    private static func digest(_ file: CleanupFile) throws -> SHA256.Digest {
        try coordinatedRead(file.url) { url in
            try check(file, at: url)
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            var digest = SHA256()
            while let data = try handle.read(upToCount: chunkSize), !data.isEmpty {
                try Task.checkCancellation()
                digest.update(data: data)
            }
            try check(file, at: url)
            return digest.finalize()
        }
    }

    private static func equalContents(_ first: CleanupFile, _ second: CleanupFile) throws -> Bool {
        var coordinationError: NSError?
        var result: Result<Bool, Error>?
        let coordinator = NSFileCoordinator()
        coordinator.prepare(forReadingItemsAt: [first.url, second.url], options: .withoutChanges,
                            writingItemsAt: [], options: [], error: &coordinationError) { finished in
            defer { finished() }
            result = Result {
                try check(first, at: first.url)
                try check(second, at: second.url)
                guard try sameBytes(first.url, second.url) else { return false }
                try check(first, at: first.url)
                try check(second, at: second.url)
                return true
            }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw CocoaError(.fileReadUnknown) }
        return try result.get()
    }

    static func sameBytes(_ first: URL, _ second: URL) throws -> Bool {
        let left = try FileHandle(forReadingFrom: first)
        defer { try? left.close() }
        let right = try FileHandle(forReadingFrom: second)
        defer { try? right.close() }
        while true {
            try Task.checkCancellation()
            let chunk = try left.read(upToCount: chunkSize) ?? Data()
            guard chunk == (try right.read(upToCount: chunkSize) ?? Data()) else { return false }
            if chunk.isEmpty { return true }
        }
    }

    static func coordinatedRead<Value>(_ url: URL, _ read: (URL) throws -> Value) throws -> Value {
        var coordinationError: NSError?
        var result: Result<Value, Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &coordinationError) { coordinatedURL in
            result = Result { try read(coordinatedURL) }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw CocoaError(.fileReadUnknown) }
        return try result.get()
    }
}
