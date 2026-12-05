import Foundation
import Photos

/// A small output with one preset may still benefit from a different preset or format.
enum CompressionProfile: Hashable, Codable, Sendable {
    case photo(quality: Double, pixels: Int?, format: String, keepMetadata: Bool, keepLocation: Bool)
    case video(preset: String, keepLocation: Bool)

    init(_ settings: ImageCompressionSettings) {
        self = .photo(quality: settings.quality, pixels: settings.maxPixelDimension, format: settings.format.rawValue,
                      keepMetadata: settings.keepMetadata, keepLocation: settings.keepLocation)
    }
}

/// Keeps compression receipts and remembers which Photos assets have already been evaluated.
actor CompressionHistory {
    static let shared = CompressionHistory()

    struct Entry: Codable, Sendable {
        let originalID: String
        let revision: Date?
        let copy: CompressionQueue.SavedCopy
    }

    private let key = "compression.savedCopies.v1"
    private let copyKey = "compression.outputIDs.v1"
    private let checksKey = "compression.noSavings.v1"

    struct Check: Codable, Sendable {
        let revision: Date?
        var profiles: Set<CompressionProfile>
    }

    struct Filter: Sendable {
        let outputIDs: Set<String>
        let sourceRevisions: [String: Entry]
        let checks: [String: Check]

        func excludes(id: String, revision: Date?, profile: CompressionProfile) -> Bool {
            if outputIDs.contains(id) { return true }
            if let entry = sourceRevisions[id], entry.revision == revision { return true }
            guard let check = checks[id], check.revision == revision else { return false }
            return check.profiles.contains(profile)
        }
    }

    func entries() -> [Entry] {
        guard let data = UserDefaults.standard.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([Entry].self, from: data)) ?? []
    }

    func record(id: String, revision: Date?, copy: CompressionQueue.SavedCopy) {
        var current = entries().filter { $0.originalID != id }
        current.insert(Entry(originalID: id, revision: revision, copy: copy), at: 0)
        rememberOutputIDs(current)
        save(current)
    }

    func remove(_ ids: Set<String>) {
        let current = entries()
        rememberOutputIDs(current)
        save(current.filter { !ids.contains($0.originalID) })
    }

    func recordNoSavings(_ items: [(id: String, revision: Date?)], profile: CompressionProfile) {
        guard !items.isEmpty else { return }
        var current = checks()
        for (id, revision) in items {
            var check = current[id].flatMap { $0.revision == revision ? $0 : nil } ?? Check(revision: revision, profiles: [])
            check.profiles.insert(profile)
            current[id] = check
        }
        if let data = try? JSONEncoder().encode(current) { UserDefaults.standard.set(data, forKey: checksKey) }
    }

    func filter(library: PhotoLibraryService) async -> Filter {
        let current = entries()
        let outputIDs = storedOutputIDs().union(current.compactMap(\.copy.assetID))
        let checks = self.checks()
        let revisions = await Task.detached(priority: .utility) {
            Self.available(current, library: library).map { ($0.1.originalID, $0.1) }
        }.value
        return Filter(outputIDs: outputIDs, sourceRevisions: Dictionary(uniqueKeysWithValues: revisions), checks: checks)
    }

    private func checks() -> [String: Check] {
        guard let data = UserDefaults.standard.data(forKey: checksKey) else { return [:] }
        return (try? JSONDecoder().decode([String: Check].self, from: data)) ?? [:]
    }

    private func storedOutputIDs() -> Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: copyKey) ?? [])
    }

    private func rememberOutputIDs(_ entries: [Entry]) {
        let outputIDs = storedOutputIDs()
        let merged = outputIDs.union(entries.compactMap(\.copy.assetID))
        if merged != outputIDs { UserDefaults.standard.set(Array(merged), forKey: copyKey) }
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

    nonisolated static func isOutputFilename(_ name: String) -> Bool {
        (name as NSString).deletingPathExtension.lowercased().hasSuffix("_tidy")
    }
}
