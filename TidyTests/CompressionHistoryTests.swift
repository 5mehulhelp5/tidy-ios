import XCTest
@testable import Tidy

final class CompressionHistoryTests: XCTestCase {
    func testPreviouslyOptimizedPhotoIsExcludedOnlyAtTheSameRevisionAndSettings() {
        let originalRevision = Date(timeIntervalSinceReferenceDate: 100)
        let editedRevision = Date(timeIntervalSinceReferenceDate: 200)
        let balanced = CompressionProfile(.init(quality: 0.7, maxPixelDimension: 4_000, format: .heic))
        let jpeg = CompressionProfile(.init(quality: 0.7, maxPixelDimension: 4_000, format: .jpeg))
        let filter = CompressionHistory.Filter(outputIDs: [], sourceRevisions: [:], checks: [
            "original": .init(revision: originalRevision, profiles: [balanced]),
        ])

        XCTAssertTrue(filter.excludes(id: "original", revision: originalRevision, profile: balanced))
        XCTAssertFalse(filter.excludes(id: "original", revision: originalRevision, profile: jpeg))
        XCTAssertFalse(filter.excludes(id: "original", revision: editedRevision, profile: balanced))
        XCTAssertFalse(filter.excludes(id: "new-photo", revision: originalRevision, profile: balanced))
    }

    func testCompressedCopyIsExcludedWithoutAnOriginalReceipt() {
        let filter = CompressionHistory.Filter(outputIDs: ["copy"], sourceRevisions: [:], checks: [:])
        let profile = CompressionProfile(.init(quality: 0.7, maxPixelDimension: 4_000, format: .heic))

        XCTAssertTrue(filter.excludes(id: "copy", revision: nil, profile: profile))
        XCTAssertTrue(CompressionHistory.isOutputFilename("IMG_0001_TIDY.HEIC"))
        XCTAssertFalse(CompressionHistory.isOutputFilename("IMG_tidy_holiday.JPG"))
    }
}
