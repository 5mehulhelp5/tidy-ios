import Foundation

/// Measures and clears the caches that belong to Tidy itself.
///
/// iOS sandboxing means no App Store app can read or delete another app's cache. Tidy clears its
/// own thumbnail, network and temp-file caches (which grow while scanning and compressing) and
/// guides the user to the system screens that clear other apps' data.
struct AppCacheService: Sendable {
    private var fileManager: FileManager { .default }

    private var cacheDirectories: [URL] {
        var urls: [URL] = [fileManager.temporaryDirectory]
        if let caches = fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first {
            urls.append(caches)
        }
        return urls
    }

    func measure() async -> Int64 {
        await Task.detached(priority: .utility) {
            var total = Int64(URLCache.shared.currentDiskUsage)
            for directory in cacheDirectories {
                total += directorySize(directory)
            }
            return total
        }.value
    }

    /// Deletes every file in the cache and temp directories. Returns the bytes freed.
    @discardableResult
    func clear() async -> Int64 {
        let before = await measure()
        await Task.detached(priority: .userInitiated) {
            URLCache.shared.removeAllCachedResponses()
            for directory in cacheDirectories {
                guard let children = try? fileManager.contentsOfDirectory(
                    at: directory, includingPropertiesForKeys: nil, options: []
                ) else { continue }
                for child in children {
                    do {
                        try fileManager.removeItem(at: child)
                    } catch {
                        Log.app.notice("Skipped cache item: \(error.localizedDescription, privacy: .public)")
                    }
                }
            }
        }.value
        let after = await measure()
        Log.app.info("Cleared app cache: \(before - after) bytes")
        return max(0, before - after)
    }

    private func directorySize(_ url: URL) -> Int64 {
        let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .isRegularFileKey]
        guard let enumerator = fileManager.enumerator(
            at: url, includingPropertiesForKeys: Array(keys), options: [], errorHandler: { _, _ in true }
        ) else { return 0 }

        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(forKeys: keys), values.isRegularFile == true else { continue }
            total += Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? 0)
        }
        return total
    }
}
