import Foundation
import Photos

struct SpacePlan {
    enum Action: Hashable, Sendable {
        case removeDuplicate, removeScreenshot, compressVideo, removeVideo
    }

    struct Estimate: Sendable {
        let id: String
        let bytes: Int64
        let action: Action
    }

    /// A photo can be both a screenshot and a duplicate. Preserving a keeper takes precedence.
    static func rank(_ estimates: [Estimate], target: Int64, protectedIDs: Set<String>) -> [Estimate] {
        guard target > 0 else { return [] }
        let sorted = estimates.filter { $0.bytes > 0 && !protectedIDs.contains($0.id) }.sorted {
            if $0.bytes != $1.bytes { return $0.bytes > $1.bytes }
            if $0.id != $1.id { return $0.id < $1.id }
            return $0.action == .removeDuplicate && $1.action != .removeDuplicate
        }
        var seen = Set<String>()
        var remaining = target
        var result: [Estimate] = []
        for estimate in sorted where seen.insert(estimate.id).inserted {
            result.append(estimate)
            remaining -= estimate.bytes
            if remaining <= 0 { break }
        }
        return result
    }

    struct Candidate: Identifiable, Sendable {
        let item: MediaItem
        let estimate: Estimate
        var id: String { item.id }
    }

    static func candidates(from result: ScanResult, target: Int64, protectFavorites: Bool, compressVideos: Bool,
                           preset: VideoCompressionPreset, profile: CompressionProfile, filter: CompressionHistory.Filter?,
                           today: Date = .now) -> [Candidate] {
        var protected = Set((result.duplicates + result.similar).map(\.keeperID))
        var items: [String: MediaItem] = [:]
        var estimates: [Estimate] = []
        func add(_ item: MediaItem, _ action: Action, bytes: Int64) {
            if protectFavorites && item.isFavorite { protected.insert(item.id) }
            items[item.id] = item
            estimates.append(Estimate(id: item.id, bytes: bytes, action: action))
        }
        for group in result.duplicates {
            for item in group.items where item.id != group.keeperID {
                add(item, .removeDuplicate, bytes: item.fileSize)
            }
        }
        let screenshotCutoff = Calendar.current.date(byAdding: .day, value: -30, to: today) ?? today
        for item in result.screenshots where item.creationDate.map({ $0 < screenshotCutoff }) == true {
            add(item, .removeScreenshot, bytes: item.fileSize)
        }
        let compressor = VideoCompressor()
        for item in result.largeVideos {
            if compressVideos {
                if filter?.excludes(id: item.id, revision: item.asset.modificationDate, profile: profile) == true { continue }
                if PHAssetResource.assetResources(for: item.asset).contains(where: { CompressionHistory.isOutputFilename($0.originalFilename) }) { continue }
                add(item, .compressVideo, bytes: item.fileSize - compressor.estimate(for: item, preset: preset))
            } else {
                add(item, .removeVideo, bytes: item.fileSize)
            }
        }
        return rank(estimates, target: target, protectedIDs: protected).compactMap { estimate in
            items[estimate.id].map { Candidate(item: $0, estimate: estimate) }
        }
    }
}
