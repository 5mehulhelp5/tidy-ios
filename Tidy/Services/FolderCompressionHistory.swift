import CryptoKit
import Foundation

/// Receipts describe verified originals and copies. The Files picker still grants access.
struct FolderCompressionHistory: Sendable {
    let directory: URL

    static var live: Self? {
        guard let support = try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                        appropriateFor: nil, create: true) else { return nil }
        return Self(directory: support.appendingPathComponent("FolderCompressionReceipts", isDirectory: true))
    }

    func receipt(for original: CleanupFile) -> FolderCompressor.Receipt? {
        guard let data = try? Data(contentsOf: fileURL(for: original)),
              let saved = try? JSONDecoder().decode(FolderCompressor.Receipt.self, from: data),
              saved.original.matches(original) else { return nil }
        return saved
    }

    func save(_ receipt: FolderCompressor.Receipt) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(receipt)
        try data.write(to: fileURL(for: receipt.original), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    func remove(_ original: CleanupFile) {
        try? FileManager.default.removeItem(at: fileURL(for: original))
    }

    private func fileURL(for original: CleanupFile) -> URL {
        let path = original.url.standardizedFileURL.path
        let identifier = SHA256.hash(data: Data(path.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent(identifier).appendingPathExtension("json")
    }
}
