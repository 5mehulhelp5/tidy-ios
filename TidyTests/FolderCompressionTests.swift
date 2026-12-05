import XCTest
import UniformTypeIdentifiers
@testable import Tidy

final class FolderCompressionTests: XCTestCase {
    func testWritesSmallerCopyAndRetainsOriginalIfCopyWasRemoved() async throws {
        let manager = FileManager.default
        let folder = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: folder) }

        let original = folder.appendingPathComponent("Photo.jpg")
        let originalData = TestImages.encode(TestImages.make(width: 1600, height: 1200, noiseSeed: 42), as: .jpeg)
        try originalData.write(to: original)
        let collision = folder.appendingPathComponent("Photo_tidy.jpg")
        try Data("previous copy".utf8).write(to: collision)

        let report = try FilesFolderScanner.scan(folder: folder, requiresAccess: false, checkDuplicates: false)
        let file = try XCTUnwrap(report.files.first { $0.path == "Photo.jpg" })
        let settings = ImageCompressionSettings(quality: 0.35, maxPixelDimension: 550, format: .jpeg)
        let result = try await FolderCompressor.compress(file, in: folder, photos: settings, videos: .small, requiresAccess: false)
        let receipt = try XCTUnwrap(result)
        XCTAssertEqual(receipt.copy.path, "Photo_tidy_2.jpg")
        XCTAssertLessThan(receipt.copy.bytes, file.bytes)
        XCTAssertEqual(try Data(contentsOf: original), originalData)
        XCTAssertEqual(try Data(contentsOf: collision), Data("previous copy".utf8))

        try manager.removeItem(at: receipt.copy.url)
        XCTAssertThrowsError(try FolderCompressor.trashOriginal(receipt, in: folder, requiresAccess: false))
        XCTAssertEqual(try Data(contentsOf: original), originalData)
    }
}
