import Foundation

/// Plain-value description of a photo used to decide which copy in a group to keep.
struct KeeperCandidate: Equatable, Sendable {
    let id: String
    let isFavorite: Bool
    let pixelCount: Int
    let fileSize: Int64
    let creationDate: Date?
    let isEdited: Bool
}

/// Picks the best photo in a group of duplicates or similar shots.
///
/// Priority: favorite → edited by the user → highest resolution → largest file (least compressed)
/// → oldest (the original capture rather than a re-saved copy) → stable ID tiebreak.
enum KeeperSelector {
    static func bestID(in candidates: [KeeperCandidate]) -> String? {
        candidates.max(by: isWorse)?.id
    }

    /// `true` when `lhs` is a worse keeper than `rhs`.
    static func isWorse(_ lhs: KeeperCandidate, _ rhs: KeeperCandidate) -> Bool {
        if lhs.isFavorite != rhs.isFavorite { return !lhs.isFavorite }
        if lhs.isEdited != rhs.isEdited { return !lhs.isEdited }
        if lhs.pixelCount != rhs.pixelCount { return lhs.pixelCount < rhs.pixelCount }
        if lhs.fileSize != rhs.fileSize { return lhs.fileSize < rhs.fileSize }
        let lDate = lhs.creationDate ?? .distantFuture
        let rDate = rhs.creationDate ?? .distantFuture
        if lDate != rDate { return lDate > rDate }
        return lhs.id > rhs.id
    }
}
