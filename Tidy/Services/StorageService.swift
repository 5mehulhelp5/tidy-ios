import Foundation

struct StorageSnapshot: Equatable, Sendable {
    let totalBytes: Int64
    /// Space iOS reports as available for important (user-initiated) work — what Settings shows.
    let availableBytes: Int64

    var usedBytes: Int64 { max(0, totalBytes - availableBytes) }
    var usedFraction: Double { totalBytes > 0 ? Double(usedBytes) / Double(totalBytes) : 0 }
    var freeFraction: Double { 1 - usedFraction }

    static let empty = StorageSnapshot(totalBytes: 0, availableBytes: 0)
}

/// Reads device storage capacity through public `URLResourceValues` APIs.
struct StorageService: Sendable {
    func snapshot() -> StorageSnapshot {
        let url = URL(fileURLWithPath: NSHomeDirectory())
        do {
            let values = try url.resourceValues(forKeys: [
                .volumeTotalCapacityKey,
                .volumeAvailableCapacityForImportantUsageKey,
                .volumeAvailableCapacityKey,
            ])
            let total = Int64(values.volumeTotalCapacity ?? 0)
            let important = values.volumeAvailableCapacityForImportantUsage ?? 0
            let plain = Int64(values.volumeAvailableCapacity ?? 0)
            return StorageSnapshot(totalBytes: total, availableBytes: max(important, plain))
        } catch {
            Log.app.error("Storage query failed: \(error.localizedDescription, privacy: .public)")
            return .empty
        }
    }

    /// Throws `AppError.notEnoughStorage` when writing `bytes` would not fit (with a 200 MB safety margin).
    func ensureSpace(for bytes: Int64) throws {
        let margin: Int64 = 200_000_000
        let snapshot = snapshot()
        guard snapshot.totalBytes > 0 else { return } // unknown — let the write itself fail if needed
        if snapshot.availableBytes < bytes + margin {
            throw AppError.notEnoughStorage(required: bytes + margin)
        }
    }
}
