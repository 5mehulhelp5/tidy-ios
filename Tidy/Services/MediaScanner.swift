import Foundation
import Photos
import Vision

struct ScanOptions: Sendable {
    var sensitivity: SimilaritySensitivity = .balanced
    var largeVideoThreshold: Int64 = 100_000_000
    /// dHash bits that may differ for two photos to count as the *same* image.
    var duplicateHashThreshold: Int = 3
    var maxConcurrentAnalyses: Int = 3
}

struct ScanProgress: Equatable, Sendable {
    enum Phase: Equatable, Sendable { case preparing, analyzing, grouping, videos, finishing }
    var phase: Phase
    var completed: Int
    var total: Int
    var fraction: Double

    var message: String {
        switch phase {
        case .preparing: return String(localized: "Reading your library…")
        case .analyzing: return String(localized: "Analyzing photo \(completed) of \(total)")
        case .grouping: return String(localized: "Finding duplicates and similar shots…")
        case .videos: return String(localized: "Measuring videos…")
        case .finishing: return String(localized: "Wrapping up…")
        }
    }
}

struct ScanResult: Sendable {
    var duplicates: [MediaGroup]
    var similar: [MediaGroup]
    var screenshots: [MediaItem]
    var largeVideos: [MediaItem]
    var photoCount: Int
    var videoCount: Int
    var finishedAt: Date

    var duplicatesReclaimable: Int64 { duplicates.reduce(0) { $0 + $1.reclaimableBytes } }
    var similarReclaimable: Int64 { similar.reduce(0) { $0 + $1.reclaimableBytes } }
    var screenshotsBytes: Int64 { screenshots.reduce(0) { $0 + $1.fileSize } }
    var largeVideosBytes: Int64 { largeVideos.reduce(0) { $0 + $1.fileSize } }

    var duplicateRedundantCount: Int { duplicates.reduce(0) { $0 + $1.items.count - 1 } }
    var similarRedundantCount: Int { similar.reduce(0) { $0 + $1.items.count - 1 } }

    /// Space freed by removing redundant duplicates, similar shots and screenshots — counted once
    /// even if an item falls into several categories.
    var totalReclaimable: Int64 {
        var seen = Set<String>()
        var total: Int64 = 0
        for group in duplicates + similar {
            for item in group.items where item.id != group.keeperID && seen.insert(item.id).inserted {
                total += item.fileSize
            }
        }
        for item in screenshots where seen.insert(item.id).inserted { total += item.fileSize }
        return total
    }

    /// Returns a copy with deleted assets removed everywhere; groups that drop below two items
    /// disappear and a new keeper is chosen if the old one was deleted.
    func removing(ids: Set<String>) -> ScanResult {
        func prune(_ groups: [MediaGroup]) -> [MediaGroup] {
            groups.compactMap { group in
                var copy = group
                copy.items.removeAll { ids.contains($0.id) }
                guard copy.items.count > 1 else { return nil }
                if !copy.items.contains(where: { $0.id == copy.keeperID }) {
                    copy.keeperID = KeeperSelector.bestID(in: copy.items.map(\.keeperCandidate)) ?? copy.items[0].id
                }
                return copy
            }
        }
        var copy = self
        copy.duplicates = prune(duplicates)
        copy.similar = prune(similar)
        copy.screenshots.removeAll { ids.contains($0.id) }
        copy.largeVideos.removeAll { ids.contains($0.id) }
        return copy
    }

    func replacingGroup(_ group: MediaGroup) -> ScanResult {
        var copy = self
        if let index = copy.duplicates.firstIndex(where: { $0.id == group.id }) { copy.duplicates[index] = group }
        if let index = copy.similar.firstIndex(where: { $0.id == group.id }) { copy.similar[index] = group }
        return copy
    }

    func preservingReviewChoices(from previous: ScanResult, chosenKeepers: [UUID: String]) -> ScanResult {
        func retain(_ refreshed: [MediaGroup], from existing: [MediaGroup]) -> [MediaGroup] {
            let previous = Dictionary(existing.map { (Set($0.items.map(\.id)), $0) }, uniquingKeysWith: { first, _ in first })
            return refreshed.map { group in
                guard let saved = previous[Set(group.items.map(\.id))] else { return group }
                let keeper = chosenKeepers[saved.id] ?? group.keeperID
                return MediaGroup(id: saved.id, kind: group.kind, items: group.items, keeperID: keeper)
            }
        }
        var updated = self
        updated.duplicates = retain(duplicates, from: previous.duplicates)
        updated.similar = retain(similar, from: previous.similar)
        return updated
    }
}

protocol LibraryScanning: Sendable {
    func scan(options: ScanOptions, progress: @escaping @Sendable (ScanProgress) -> Void) async throws -> ScanResult
}

/// Runs a full on-device library analysis. Nothing leaves the phone.
struct MediaScanner: LibraryScanning {
    let library: PhotoLibraryService

    init(library: PhotoLibraryService = .shared) {
        self.library = library
    }

    private struct Analysis: @unchecked Sendable {
        let index: Int
        let hash: UInt64?
        let print: VNFeaturePrintObservation?
    }

    func scan(options: ScanOptions, progress: @escaping @Sendable (ScanProgress) -> Void) async throws -> ScanResult {
        let throttle = ProgressThrottle()
        progress(ScanProgress(phase: .preparing, completed: 0, total: 0, fraction: 0))

        try Task.checkCancellation()
        let photos = library.fetchAssets(.image)
        try Task.checkCancellation()
        let videos = library.fetchAssets(.video)
        try Task.checkCancellation()
        let screenshotAssets = photos.reversed().filter { $0.mediaSubtypes.contains(.photoScreenshot) }
        let total = photos.count
        Log.scan.info("Scan started: \(photos.count) photos, \(videos.count) videos")

        // 1. Analyze the current library using a bounded number of workers.
        let dates = photos.map(\.creationDate)
        let window = options.sensitivity.timeWindow
        let needsPrint = SimilarityClusterer.indicesWithNeighbors(dates: dates, window: window)
        try Task.checkCancellation()

        var hashes = [UInt64?](repeating: nil, count: total)
        var prints = [VNFeaturePrintObservation?](repeating: nil, count: total)
        try await withThrowingTaskGroup(of: Analysis.self) { group in
            var next = 0
            var completed = 0
            let limit = min(max(1, options.maxConcurrentAnalyses), total)

            func enqueue(_ index: Int) {
                let asset = photos[index]
                let wantsPrint = needsPrint.contains(index)
                group.addTask {
                    try Task.checkCancellation()
                    let loaded = await library.analysisImage(for: asset)
                    try Task.checkCancellation()
                    guard let image = loaded, let hash = ImageHasher.differenceHash(image) else {
                        return Analysis(index: index, hash: nil, print: nil)
                    }
                    let print = wantsPrint ? ImageHasher.featurePrint(image) : nil
                    return Analysis(index: index, hash: hash, print: print)
                }
            }

            while next < limit {
                enqueue(next)
                next += 1
            }

            while let analysis = try await group.next() {
                try Task.checkCancellation()
                hashes[analysis.index] = analysis.hash
                prints[analysis.index] = analysis.print
                completed += 1
                if next < total {
                    enqueue(next)
                    next += 1
                }
                if throttle.shouldEmit(force: completed == total) {
                    progress(ScanProgress(
                        phase: .analyzing, completed: completed, total: total,
                        fraction: 0.02 + 0.83 * Double(completed) / Double(max(total, 1))
                    ))
                }
            }
        }
        try Task.checkCancellation()

        // 2. Exact duplicates.
        progress(ScanProgress(phase: .grouping, completed: total, total: total, fraction: 0.86))
        var itemCache: [Int: MediaItem] = [:]
        func item(_ index: Int) -> MediaItem {
            if let cached = itemCache[index] { return cached }
            let made = MediaItem(asset: photos[index], fileSize: library.fileSize(of: photos[index]))
            itemCache[index] = made
            return made
        }

        let duplicateIndexGroups = DuplicateClusterer.cluster(hashes: hashes, threshold: options.duplicateHashThreshold)
        try Task.checkCancellation()
        var duplicateGroups: [MediaGroup] = []
        var nonKeeperDuplicates = Set<Int>()
        for indices in duplicateIndexGroups {
            try Task.checkCancellation()
            let items = indices.map(item)
            guard let keeper = KeeperSelector.bestID(in: items.map(\.keeperCandidate)) else { continue }
            duplicateGroups.append(MediaGroup(kind: .duplicate, items: items, keeperID: keeper))
            for index in indices where photos[index].localIdentifier != keeper {
                nonKeeperDuplicates.insert(index)
            }
        }
        try Task.checkCancellation()

        // 3. Similar shots (bursts, retakes) among photos not already marked as duplicates.
        let featureThreshold = options.sensitivity.featurePrintThreshold
        let hashThreshold = options.sensitivity.similarHashThreshold
        let similarIndexGroups = SimilarityClusterer.cluster(dates: dates, window: window) { i, j in
            if nonKeeperDuplicates.contains(i) || nonKeeperDuplicates.contains(j) { return false }
            if let pi = prints[i], let pj = prints[j], let distance = ImageHasher.distance(pi, pj) {
                return distance <= featureThreshold
            }
            if let hi = hashes[i], let hj = hashes[j] {
                return ImageHasher.hammingDistance(hi, hj) <= hashThreshold
            }
            return false
        }
        try Task.checkCancellation()
        var similarGroups: [MediaGroup] = []
        for indices in similarIndexGroups {
            try Task.checkCancellation()
            let items = indices.map(item)
            guard let keeper = KeeperSelector.bestID(in: items.map(\.keeperCandidate)) else { continue }
            similarGroups.append(MediaGroup(kind: .similar, items: items, keeperID: keeper))
        }
        prints.removeAll() // release Vision buffers early
        try Task.checkCancellation()

        // 4. Videos and screenshots.
        progress(ScanProgress(phase: .videos, completed: 0, total: videos.count, fraction: 0.92))
        let largeVideos = try videos.compactMap { asset -> MediaItem? in
            try Task.checkCancellation()
            let bytes = library.fileSize(of: asset)
            guard bytes >= options.largeVideoThreshold else { return nil }
            return MediaItem(asset: asset, fileSize: bytes)
        }.sorted { $0.fileSize > $1.fileSize }
        let screenshots = try screenshotAssets.map { asset in
            try Task.checkCancellation()
            return MediaItem(asset: asset, fileSize: library.fileSize(of: asset))
        }

        progress(ScanProgress(phase: .finishing, completed: total, total: total, fraction: 1))
        let result = ScanResult(
            duplicates: duplicateGroups.sorted { $0.reclaimableBytes > $1.reclaimableBytes },
            similar: similarGroups.sorted { $0.reclaimableBytes > $1.reclaimableBytes },
            screenshots: screenshots,
            largeVideos: largeVideos,
            photoCount: photos.count,
            videoCount: videos.count,
            finishedAt: .now
        )
        try Task.checkCancellation()
        Log.scan.info("Scan finished: \(result.duplicates.count) duplicate groups, \(result.similar.count) similar groups")
        return result
    }

    static func removeLegacyArchive() {
        let manager = FileManager.default
        guard let support = try? manager.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                             appropriateFor: nil, create: false) else { return }
        let archive = support.appendingPathComponent("ScanHistory", isDirectory: true).appendingPathComponent("Library.plist")
        try? manager.removeItem(at: archive)
    }
}
