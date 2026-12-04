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
        XCTAssertEqual(report.files.map(\.bytes), [600_000, 600_000, 600_000, 5])
        XCTAssertEqual(report.duplicates.map { $0.map(\.path) }, [["Nested/copy.pdf", "large.pdf"]])
        XCTAssertEqual(report.skippedCount, 0)
        XCTAssertEqual(try Data(contentsOf: outside), content)
    }

    func testSavedSummaryRoundTripsWithoutStoringPhotoData() throws {
        let date = Date(timeIntervalSince1970: 100)
        let sample = ScanResult(duplicates: [], similar: [], screenshots: [], largeVideos: [],
                                photoCount: 3, videoCount: 1, finishedAt: date)
        let archive = ScanArchive.Contents(version: 1, token: nil, options: ScanOptions().signature,
                                           fingerprints: ["photo-id": .init(revision: date, hash: 12, featurePrint: nil)],
                                           summary: ScanArchive.Summary(sample))
        let data = try PropertyListEncoder().encode(archive)
        let decoded = try PropertyListDecoder().decode(ScanArchive.Contents.self, from: data)
        XCTAssertEqual(decoded.options, ScanOptions().signature)
        XCTAssertEqual(decoded.summary.finishedAt, date)
        XCTAssertEqual(decoded.summary.photoCount, 3)
        XCTAssertEqual(decoded.fingerprints["photo-id"]?.hash, 12)
    }
}
