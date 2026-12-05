import Foundation
import Photos

/// Persists only Photos identifiers and sizes, so saved copies remain reviewable after relaunch.
actor CompressionHistory {
    static let shared = CompressionHistory()

    struct Entry: Codable, Sendable {
        let originalID: String
        let revision: Date?
        let copy: CompressionQueue.SavedCopy
    }

    private let key = "compression.savedCopies.v1"

    func entries() -> [Entry] {
        guard let data = UserDefaults.standard.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([Entry].self, from: data)) ?? []
    }

    func record(id: String, revision: Date?, copy: CompressionQueue.SavedCopy) {
        var current = entries().filter { $0.originalID != id }
        current.insert(Entry(originalID: id, revision: revision, copy: copy), at: 0)
        save(current)
    }

    func remove(_ ids: Set<String>) {
        save(entries().filter { !ids.contains($0.originalID) })
    }

    private func save(_ entries: [Entry]) {
        guard let data = try? JSONEncoder().encode(entries) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }

    nonisolated static func available(_ entries: [Entry], library: PhotoLibraryService) -> [(MediaItem, Entry)] {
        let ids = Set(entries.map(\.originalID) + entries.compactMap(\.copy.assetID))
        let assets = Dictionary(uniqueKeysWithValues: library.assets(withIDs: Array(ids)).filter { !$0.isHidden }.map { ($0.localIdentifier, $0) })
        return entries.compactMap { entry in
            guard let original = assets[entry.originalID], original.modificationDate == entry.revision,
                  let copyID = entry.copy.assetID, copyID != entry.originalID, assets[copyID] != nil else { return nil }
            return (MediaItem(asset: original, fileSize: entry.copy.originalBytes), entry)
        }
    }
}
