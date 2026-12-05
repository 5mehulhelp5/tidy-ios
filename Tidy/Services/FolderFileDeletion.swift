import Foundation

/// Removes selected files using the security scope for the folder the user opened.
enum FolderFileDeletion {
    struct Target: Sendable {
        let file: CleanupFile
        var keeper: CleanupFile? = nil
    }

    struct Batch: Sendable {
        var removed: Set<URL> = []
        var failedCount = 0
        var firstFailure: String?

        mutating func record(_ error: Error) {
            failedCount += 1
            if firstFailure == nil { firstFailure = AppError.wrap(error).localizedDescription }
        }
    }

    static func delete(_ target: Target, in folder: URL, requiresAccess: Bool = true) throws {
        try delete(target.file, in: folder, keeping: target.keeper, requiresAccess: requiresAccess) { original, keeper in
            if let keeper, try !FilesFolderScanner.sameBytes(original, keeper) {
                throw AppError.underlying(String(localized: "The files no longer match. Scan the folder again to review the latest copies."))
            }
        }
    }

    /// The mutation inside the coordinator is the actual unlink. Calling a system trash operation
    /// here can start another coordination and block on the coordinator already holding the file.
    static func delete(_ file: CleanupFile, in folder: URL, keeping keeper: CleanupFile?,
                       requiresAccess: Bool, verify: (URL, URL?) throws -> Void) throws {
        let accessed = folder.startAccessingSecurityScopedResource()
        guard accessed || !requiresAccess else { throw unavailable }
        defer { if accessed { folder.stopAccessingSecurityScopedResource() } }

        try Task.checkCancellation()
        var coordinationError: NSError?
        var result: Result<Void, Error>?
        let coordinator = NSFileCoordinator()
        func remove(_ original: URL, keeperURL: URL?) {
            result = Result {
                try validate(file, at: original, in: folder)
                if let keeper, let keeperURL {
                    guard path(original) != path(keeperURL) else { throw unavailable }
                    try validate(keeper, at: keeperURL, in: folder)
                }
                try verify(original, keeperURL)
                try Task.checkCancellation()
                try FileManager.default.removeItem(at: original)
            }
        }
        if let keeper {
            coordinator.coordinate(readingItemAt: keeper.url, options: .withoutChanges,
                                    writingItemAt: file.url, options: .forDeleting, error: &coordinationError) { retained, original in
                remove(original, keeperURL: retained)
            }
        } else {
            coordinator.coordinate(writingItemAt: file.url, options: .forDeleting, error: &coordinationError) { original in
                remove(original, keeperURL: nil)
            }
        }
        if let result { return try result.get() }
        throw coordinationError.map { $0 as Error } ?? unavailable
    }

    static func validate(_ file: CleanupFile, at url: URL, in folder: URL) throws {
        let root = path(folder)
        guard path(url).hasPrefix(root.hasSuffix("/") ? root : root + "/"),
              path(url) == path(file.url) else { throw unavailable }
        var fresh = url
        fresh.removeAllCachedResourceValues()
        let info = try fresh.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey, .contentModificationDateKey])
        guard info.isSymbolicLink != true, info.isRegularFile == true else { throw unavailable }
        guard info.fileSize.map(Int64.init) == file.bytes, info.contentModificationDate == file.modified else {
            throw AppError.underlying(String(localized: "A file changed since it was reviewed. Scan the folder again."))
        }
    }

    private static func path(_ url: URL) -> String { url.resolvingSymlinksInPath().standardizedFileURL.path }

    private static var unavailable: AppError {
        .underlying(String(localized: "Tidy couldn’t access the selected file in this folder. Choose the folder again."))
    }
}
