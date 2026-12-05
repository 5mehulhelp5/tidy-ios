import XCTest
import UniformTypeIdentifiers
@testable import Tidy

final class FolderCompressionTests: XCTestCase {
    private let settings = ImageCompressionSettings(quality: 0.35, maxPixelDimension: 550, format: .jpeg)

    func testRetryReusesTheCopyAndCanDeleteTheOriginalAfterReselectingFolder() async throws {
        let (folder, source, originalData) = try fixture()
        defer { try? FileManager.default.removeItem(at: folder) }
        let history = FolderCompressionHistory(directory: folder.appendingPathComponent(".receipts"))

        let first = try await FolderCompressor.compress(source, in: folder, photos: settings, videos: .small,
                                                        requiresAccess: false, history: history)
        let receipt = try XCTUnwrap(first)
        XCTAssertEqual(receipt.copy.path, "Photo_tidy.jpg")
        XCTAssertLessThan(receipt.copy.bytes, source.bytes)
        XCTAssertEqual(try Data(contentsOf: source.url), originalData)

        let report = try FilesFolderScanner.scan(folder: folder, requiresAccess: false, checkDuplicates: false)
        let saved = try XCTUnwrap(FolderCompressor.savedReceipts(for: report.files, history: history).first)
        XCTAssertEqual(saved.copy.url, receipt.copy.url)
        let retry = try await FolderCompressor.compress(source, in: folder, photos: settings, videos: .small,
                                                        requiresAccess: false, history: history)
        XCTAssertEqual(retry?.copy.url, receipt.copy.url)
        XCTAssertEqual(try FilesFolderScanner.scan(folder: folder, requiresAccess: false, checkDuplicates: false).files.count, 2)
        let copyData = try Data(contentsOf: saved.copy.url)
        try FolderCompressor.deleteOriginal(saved, in: folder, requiresAccess: false, history: history)
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.url.path))
        XCTAssertEqual(try Data(contentsOf: saved.copy.url), copyData)
        XCTAssertNil(history.receipt(for: source))
    }

    func testWillNotPublishAnotherCopyOverAnUnverifiedLegacyCopy() async throws {
        let (folder, source, originalData) = try fixture()
        let manager = FileManager.default
        defer { try? manager.removeItem(at: folder) }
        let collision = folder.appendingPathComponent("Photo_tidy_2.jpg")
        let previous = Data("unverified previous copy".utf8)
        try previous.write(to: collision)

        do {
            _ = try await FolderCompressor.compress(source, in: folder, photos: settings, videos: .small,
                                                    requiresAccess: false, history: nil)
            XCTFail("Compression should ask the user to review an unverified copy.")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("compressed copy already exists"))
        }
        XCTAssertEqual(try Data(contentsOf: source.url), originalData)
        XCTAssertEqual(try Data(contentsOf: collision), previous)
        XCTAssertEqual(try manager.contentsOfDirectory(atPath: folder.path).count, 2)
    }

    func testOriginalSurvivesIfItsCompressedCopyChanges() async throws {
        let (folder, source, originalData) = try fixture()
        let manager = FileManager.default
        defer { try? manager.removeItem(at: folder) }
        let result = try await FolderCompressor.compress(source, in: folder, photos: settings, videos: .small,
                                                         requiresAccess: false, history: nil)
        let receipt = try XCTUnwrap(result)
        var altered = try Data(contentsOf: receipt.copy.url)
        altered[0] ^= 0xff
        try altered.write(to: receipt.copy.url)
        let date = try XCTUnwrap(receipt.copy.modified)
        try manager.setAttributes([.modificationDate: date], ofItemAtPath: receipt.copy.url.path)
        XCTAssertThrowsError(try FolderCompressor.deleteOriginal(receipt, in: folder, requiresAccess: false, history: nil))
        XCTAssertEqual(try Data(contentsOf: source.url), originalData)
    }

    private func fixture() throws -> (URL, CleanupFile, Data) {
        let manager = FileManager.default
        let folder = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: false)
        let original = folder.appendingPathComponent("Photo.jpg")
        let originalData = TestImages.encode(TestImages.make(width: 1600, height: 1200, noiseSeed: 42), as: .jpeg)
        try originalData.write(to: original)
        let report = try FilesFolderScanner.scan(folder: folder, requiresAccess: false, checkDuplicates: false)
        return (folder, try XCTUnwrap(report.files.first), originalData)
    }
}
