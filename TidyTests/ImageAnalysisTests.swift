import XCTest
@testable import Tidy

final class ImageHasherTests: XCTestCase {
    func testHammingDistance() {
        XCTAssertEqual(ImageHasher.hammingDistance(0, 0), 0)
        XCTAssertEqual(ImageHasher.hammingDistance(0, .max), 64)
        XCTAssertEqual(ImageHasher.hammingDistance(0b1011, 0b0001), 2)
    }

    func testDifferenceHashOfIncreasingRowsIsZero() {
        // Every pixel darker than its right neighbour → no bits set.
        let pixels = (0..<8).flatMap { _ in (0..<9).map { UInt8($0 * 20) } }
        XCTAssertEqual(ImageHasher.differenceHash(grayscale9x8: pixels), 0)
    }

    func testDifferenceHashOfDecreasingRowsIsAllOnes() {
        let pixels = (0..<8).flatMap { _ in (0..<9).map { UInt8(200 - $0 * 20) } }
        XCTAssertEqual(ImageHasher.differenceHash(grayscale9x8: pixels), .max)
    }

    func testResizedAndRecompressedCopyHashesAlmostTheSame() throws {
        let original = TestImages.make(width: 1200, height: 900)
        let smaller = TestImages.make(width: 400, height: 300)
        let a = try XCTUnwrap(ImageHasher.differenceHash(original))
        let b = try XCTUnwrap(ImageHasher.differenceHash(smaller))
        XCTAssertLessThanOrEqual(ImageHasher.hammingDistance(a, b), 3)
    }

    func testDifferentImagesHashFarApart() throws {
        let a = try XCTUnwrap(ImageHasher.differenceHash(TestImages.make(width: 600, height: 450, variant: 0)))
        let b = try XCTUnwrap(ImageHasher.differenceHash(TestImages.make(width: 600, height: 450, variant: 1)))
        XCTAssertGreaterThan(ImageHasher.hammingDistance(a, b), 10)
    }
}

final class DuplicateClustererTests: XCTestCase {
    func testChunkRangesCoverAllBitsWithoutOverlap() {
        for count in 1...10 {
            let ranges = DuplicateClusterer.chunkRanges(count: count)
            XCTAssertEqual(ranges.count, count)
            XCTAssertEqual(ranges.first?.lowerBound, 0)
            XCTAssertEqual(ranges.last?.upperBound, 64)
            XCTAssertEqual(ranges.reduce(0) { $0 + $1.count }, 64)
            for (a, b) in zip(ranges, ranges.dropFirst()) {
                XCTAssertEqual(a.upperBound, b.lowerBound)
            }
        }
    }

    func testGroupsHashesWithinThreshold() {
        let base: UInt64 = 0xF0F0_1234_ABCD_0000
        let hashes: [UInt64?] = [
            base,
            base ^ 0b111,             // 3 bits off → duplicate of 0
            0x0F0F_FFFF_0000_1111,    // unrelated
            base ^ (1 << 40),         // 1 bit off → duplicate of 0
            nil,                      // failed to analyze — ignored
            0x0F0F_FFFF_0000_1110,    // 1 bit off from 2
        ]
        let groups = DuplicateClusterer.cluster(hashes: hashes, threshold: 3)
        XCTAssertEqual(groups, [[0, 1, 3], [2, 5]])
    }

    func testRespectsThresholdBoundary() {
        let hashes: [UInt64?] = [0, 0b1111] // distance 4
        XCTAssertTrue(DuplicateClusterer.cluster(hashes: hashes, threshold: 3).isEmpty)
        XCTAssertEqual(DuplicateClusterer.cluster(hashes: hashes, threshold: 4), [[0, 1]])
    }

    func testLargeSetOfExactCopiesStillJoinsNearMatch() {
        let base: UInt64 = 0xF0F0_1234_ABCD_0000
        let hashes = Array<UInt64?>(repeating: base, count: 8_000) + [base ^ 1, ~base, nil]
        XCTAssertEqual(DuplicateClusterer.cluster(hashes: hashes, threshold: 3), [Array(0...8_000)])
    }

    func testFindsPairsSpreadAcrossAllChunks() {
        // Differences in three different chunks must still be found with threshold 3 (4 chunks).
        let a: UInt64 = 0
        let b: UInt64 = (1 << 0) | (1 << 20) | (1 << 40)
        XCTAssertEqual(DuplicateClusterer.cluster(hashes: [a, b], threshold: 3), [[0, 1]])
    }
}

final class SimilarityClustererTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_700_000_000)

    func testOnlyComparesPhotosInsideTimeWindow() {
        let dates: [Date?] = [start, start + 10, start + 20, start + 1_000]
        var compared: [(Int, Int)] = []
        let groups = SimilarityClusterer.cluster(dates: dates, window: 60) { i, j in
            compared.append((i, j))
            return true
        }
        XCTAssertEqual(groups, [[0, 1, 2]])
        XCTAssertFalse(compared.contains { $0.1 == 3 })
    }

    func testUsesSimilarityPredicate() {
        let dates: [Date?] = [start, start + 1, start + 2, start + 3]
        let groups = SimilarityClusterer.cluster(dates: dates, window: 60) { i, j in
            (i < 2 && j < 2) || (i >= 2 && j >= 2)
        }
        XCTAssertEqual(groups, [[0, 1], [2, 3]])
    }

    func testIndicesWithNeighbors() {
        let dates: [Date?] = [start, start + 30, nil, start + 500, start + 2_000, start + 2_010]
        XCTAssertEqual(SimilarityClusterer.indicesWithNeighbors(dates: dates, window: 60), [0, 1, 4, 5])
    }
}

final class UnionFindTests: XCTestCase {
    func testUnionAndGroups() {
        var uf = UnionFind(count: 6)
        XCTAssertTrue(uf.union(0, 1))
        XCTAssertTrue(uf.union(1, 2))
        XCTAssertFalse(uf.union(0, 2))
        XCTAssertTrue(uf.union(4, 5))
        XCTAssertEqual(uf.find(2), uf.find(0))
        XCTAssertNotEqual(uf.find(3), uf.find(0))
        XCTAssertEqual(uf.groups(), [[0, 1, 2], [4, 5]])
    }
}
