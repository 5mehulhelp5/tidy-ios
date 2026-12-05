import XCTest
@testable import Tidy

final class SpaceToolsTests: XCTestCase {
    func testPlanProtectsKeepersCountsItemsOnceAndStopsAtGoal() {
        let candidates = [
            SpacePlan.Estimate(id: "protected", bytes: 800, action: .removeScreenshot),
            SpacePlan.Estimate(id: "photo", bytes: 300, action: .removeScreenshot),
            SpacePlan.Estimate(id: "photo", bytes: 300, action: .removeDuplicate),
            SpacePlan.Estimate(id: "video", bytes: 250, action: .compressVideo),
            SpacePlan.Estimate(id: "old", bytes: 200, action: .removeScreenshot),
        ]
        let plan = SpacePlan.rank(candidates, target: 500, protectedIDs: ["protected"])
        XCTAssertEqual(plan.map(\.id), ["photo", "video"])
        XCTAssertEqual(plan.map(\.action), [.removeDuplicate, .compressVideo])
        XCTAssertEqual(plan.reduce(0) { $0 + $1.bytes }, 550)
    }

    func testFolderFindsExactCopiesAndLeavesLinksOutsideTheFolderAlone() throws {
        let manager = FileManager.default
        let temp = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let folder = temp.appendingPathComponent("Downloads", isDirectory: true)
        let subfolder = folder.appendingPathComponent("Nested", isDirectory: true)
        try manager.createDirectory(at: subfolder, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: temp) }

        let content = Data(repeating: 42, count: 600_000)
        try content.write(to: folder.appendingPathComponent("large.pdf"))
        try content.write(to: subfolder.appendingPathComponent("copy.pdf"))
        var distinct = content
        distinct[distinct.count - 1] = 43
        try distinct.write(to: folder.appendingPathComponent("different.pdf"))
        try Data("small".utf8).write(to: folder.appendingPathComponent("small.txt"))
        let outside = temp.appendingPathComponent("outside.pdf")
        try content.write(to: outside)
        try manager.createSymbolicLink(at: folder.appendingPathComponent("link.pdf"), withDestinationURL: outside)

        let report = try FilesFolderScanner.scan(folder: folder, requiresAccess: false)
        XCTAssertEqual(report.files.map(\.path), ["Nested/copy.pdf", "different.pdf", "large.pdf", "small.txt"])
        XCTAssertEqual(report.files.map(\.bytes), [600_000, 600_000, 600_000, 5])
        XCTAssertEqual(report.duplicates.map { $0.map(\.path) }, [["Nested/copy.pdf", "large.pdf"]])
        XCTAssertEqual(report.skippedCount, 0)
        XCTAssertEqual(try Data(contentsOf: outside), content)
    }

    func testFolderDeletionVerifiesTheRetainedCopyAndRemovesOnlySelectedFiles() throws {
        let manager = FileManager.default
        let folder = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: folder) }

        let keeperURL = folder.appendingPathComponent("a.txt")
        let extraURL = folder.appendingPathComponent("b.txt")
        let largeURL = folder.appendingPathComponent("large.zip")
        let bytes = Data("example".utf8)
        try bytes.write(to: keeperURL)
        try bytes.write(to: extraURL)
        try Data(repeating: 42, count: 100_000).write(to: largeURL)

        let report = try FilesFolderScanner.scan(folder: folder, requiresAccess: false)
        let pair = try XCTUnwrap(report.duplicates.first)
        let extra = try XCTUnwrap(pair.last)
        let keeper = try XCTUnwrap(pair.first)
        let large = try XCTUnwrap(report.files.first)
        XCTAssertEqual(large.url, largeURL)

        try Data("changed".utf8).write(to: keeperURL)
        let date = try XCTUnwrap(keeper.modified)
        try manager.setAttributes([.modificationDate: date], ofItemAtPath: keeperURL.path)
        XCTAssertThrowsError(try FolderFileDeletion.delete(.init(file: extra, keeper: keeper), in: folder, requiresAccess: false))
        XCTAssertEqual(try Data(contentsOf: extraURL), bytes)

        try bytes.write(to: keeperURL)
        let refreshed = try FilesFolderScanner.scan(folder: folder, requiresAccess: false)
        let refreshedKeeper = try XCTUnwrap(refreshed.duplicates.first?.first)
        try FolderFileDeletion.delete(.init(file: extra, keeper: refreshedKeeper), in: folder, requiresAccess: false)
        try FolderFileDeletion.delete(.init(file: large), in: folder, requiresAccess: false)
        XCTAssertFalse(manager.fileExists(atPath: extraURL.path))
        XCTAssertFalse(manager.fileExists(atPath: largeURL.path))
        XCTAssertEqual(try Data(contentsOf: keeperURL), bytes)
        XCTAssertEqual(refreshed.removing([extraURL, largeURL]).files.map(\.path), ["a.txt"])
        XCTAssertTrue(refreshed.removing([extraURL, largeURL]).duplicates.isEmpty)
    }
}
