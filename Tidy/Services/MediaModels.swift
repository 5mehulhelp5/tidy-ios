import Foundation
import Photos

/// A photo or video from the library plus the metadata Tidy needs. `PHAsset` is an immutable
/// snapshot and is documented as safe to pass between threads, hence `@unchecked Sendable`.
struct MediaItem: Identifiable, Hashable, @unchecked Sendable {
    let asset: PHAsset
    let fileSize: Int64

    var id: String { asset.localIdentifier }
    var creationDate: Date? { asset.creationDate }
    var isVideo: Bool { asset.mediaType == .video }
    var isLivePhoto: Bool { asset.mediaSubtypes.contains(.photoLive) }
    var isFavorite: Bool { asset.isFavorite }
    var pixelWidth: Int { asset.pixelWidth }
    var pixelHeight: Int { asset.pixelHeight }
    var pixelCount: Int { asset.pixelWidth * asset.pixelHeight }
    var duration: TimeInterval { asset.duration }

    var resolutionLabel: String {
        let longSide = max(pixelWidth, pixelHeight)
        if isVideo {
            switch longSide {
            case 3800...: return "4K"
            case 2500..<3800: return "1440p"
            case 1900..<2500: return "1080p"
            case 1200..<1900: return "720p"
            default: return "\(min(pixelWidth, pixelHeight))p"
            }
        }
        let megapixels = Double(pixelCount) / 1_000_000
        return String(format: "%.1f MP", megapixels)
    }

    static func == (lhs: MediaItem, rhs: MediaItem) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }

    var keeperCandidate: KeeperCandidate {
        KeeperCandidate(
            id: id,
            isFavorite: isFavorite,
            pixelCount: pixelCount,
            fileSize: fileSize,
            creationDate: creationDate,
            isEdited: asset.hasAdjustmentsCompat
        )
    }
}

enum MediaGroupKind: String, Sendable {
    case duplicate, similar

    var title: String {
        switch self {
        case .duplicate: return String(localized: "Duplicates")
        case .similar: return String(localized: "Similar Photos")
        }
    }
}

/// A cluster of near-identical photos. `keeperID` is the one Tidy recommends keeping.
struct MediaGroup: Identifiable, Hashable, Sendable {
    let id: UUID
    let kind: MediaGroupKind
    var items: [MediaItem]
    var keeperID: String

    init(id: UUID = UUID(), kind: MediaGroupKind, items: [MediaItem], keeperID: String) {
        self.id = id
        self.kind = kind
        self.items = items
        self.keeperID = keeperID
    }

    var totalBytes: Int64 { items.reduce(0) { $0 + $1.fileSize } }
    var reclaimableBytes: Int64 { items.filter { $0.id != keeperID }.reduce(0) { $0 + $1.fileSize } }
    var redundantIDs: Set<String> { Set(items.map(\.id)).subtracting([keeperID]) }
}

extension PHAsset {
    /// Best-effort edited flag. Uses only public API: an edited photo has an
    /// `.adjustmentData` resource alongside the original.
    var hasAdjustmentsCompat: Bool {
        PHAssetResource.assetResources(for: self).contains { $0.type == .adjustmentData }
    }
}
