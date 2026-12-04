import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import Tidy

final class KeeperSelectorTests: XCTestCase {
    private func candidate(
        _ id: String, favorite: Bool = false, pixels: Int = 12_000_000, size: Int64 = 3_000_000,
        date: Date? = Date(timeIntervalSince1970: 1_000), edited: Bool = false
    ) -> KeeperCandidate {
        KeeperCandidate(id: id, isFavorite: favorite, pixelCount: pixels, fileSize: size, creationDate: date, isEdited: edited)
    }

    func testFavoriteWins() {
        let best = KeeperSelector.bestID(in: [
            candidate("a", pixels: 48_000_000),
            candidate("b", favorite: true, pixels: 3_000_000),
        ])
        XCTAssertEqual(best, "b")
    }

    func testEditedBeatsUnedited() {
        XCTAssertEqual(KeeperSelector.bestID(in: [candidate("a"), candidate("b", edited: true)]), "b")
    }

    func testHigherResolutionThenLargerFile() {
        XCTAssertEqual(KeeperSelector.bestID(in: [candidate("a", pixels: 3_000_000), candidate("b")]), "b")
        XCTAssertEqual(KeeperSelector.bestID(in: [candidate("a", size: 5_000_000), candidate("b", size: 1_000_000)]), "a")
    }

    func testOlderCopyWinsTie() {
        let best = KeeperSelector.bestID(in: [
            candidate("new", date: Date(timeIntervalSince1970: 2_000)),
            candidate("old", date: Date(timeIntervalSince1970: 1_000)),
        ])
        XCTAssertEqual(best, "old")
    }

    func testDeterministicOnFullTie() {
        let a = KeeperSelector.bestID(in: [candidate("x"), candidate("y")])
        let b = KeeperSelector.bestID(in: [candidate("y"), candidate("x")])
        XCTAssertEqual(a, b)
    }

    func testEmpty() {
        XCTAssertNil(KeeperSelector.bestID(in: []))
    }
}

final class HealthScoreTests: XCTestCase {
    func testPerfectPhone() {
        let score = HealthScore.compute(
            storageFreeFraction: 0.5, memoryUsedFraction: 0.5, thermal: .nominal,
            reclaimableBytes: 0, totalStorageBytes: 128_000_000_000
        )
        XCTAssertEqual(score.value, 100)
        XCTAssertEqual(score.grade, .excellent)
    }

    func testFullStorageAndHotPhoneIsPoor() {
        let score = HealthScore.compute(
            storageFreeFraction: 0.02, memoryUsedFraction: 0.97, thermal: .serious,
            reclaimableBytes: 10_000_000_000, totalStorageBytes: 128_000_000_000
        )
        XCTAssertLessThan(score.value, 50)
        XCTAssertEqual(score.grade, .poor)
    }

    func testScoreIsMonotonicInFreeStorage() {
        var previous = -1
        for free in stride(from: 0.0, through: 0.4, by: 0.02) {
            let value = HealthScore.compute(
                storageFreeFraction: free, memoryUsedFraction: 0.6, thermal: .nominal,
                reclaimableBytes: 0, totalStorageBytes: 1
            ).value
            XCTAssertGreaterThanOrEqual(value, previous)
            previous = value
        }
    }

    func testUnknownMemoryIsNeutral() {
        let score = HealthScore.compute(
            storageFreeFraction: 0.5, memoryUsedFraction: nil, thermal: .nominal,
            reclaimableBytes: 0, totalStorageBytes: 0
        )
        XCTAssertEqual(score.memoryPoints, 15)
        XCTAssertEqual(score.clutterPoints, 15)
    }
}

final class ImageCompressorTests: XCTestCase {
    func testCompressesAndDownscales() throws {
        let image = TestImages.make(width: 1600, height: 1200, noiseSeed: 42)
        let png = TestImages.encode(image, as: .png)
        let settings = ImageCompressionSettings(quality: 0.6, maxPixelDimension: 800, format: .jpeg)

        let output = try ImageCompressor.compress(png, settings: settings)

        XCTAssertLessThan(output.data.count, png.count)
        XCTAssertEqual(max(output.pixelWidth, output.pixelHeight), 800)
        let source = try XCTUnwrap(CGImageSourceCreateWithData(output.data as CFData, nil))
        XCTAssertEqual(CGImageSourceGetType(source) as String?, UTType.jpeg.identifier)
        XCTAssertNotNil(CGImageSourceCreateImageAtIndex(source, 0, nil))
    }

    func testNeverUpscales() throws {
        let image = TestImages.make(width: 300, height: 200)
        let jpeg = TestImages.encode(image, as: .jpeg)
        let output = try ImageCompressor.compress(jpeg, settings: ImageCompressionSettings(quality: 0.8, maxPixelDimension: 4000, format: .jpeg))
        XCTAssertEqual(output.pixelWidth, 300)
        XCTAssertEqual(output.pixelHeight, 200)
    }

    func testLowerQualityIsSmaller() throws {
        let jpeg = TestImages.encode(TestImages.make(width: 1200, height: 900, noiseSeed: 7), as: .jpeg)
        let high = try ImageCompressor.compress(jpeg, settings: ImageCompressionSettings(quality: 0.9, maxPixelDimension: nil, format: .jpeg))
        let low = try ImageCompressor.compress(jpeg, settings: ImageCompressionSettings(quality: 0.4, maxPixelDimension: nil, format: .jpeg))
        XCTAssertLessThan(low.data.count, high.data.count)
    }

    func testStripsGPSWhenLocationNotKept() {
        let properties: [CFString: Any] = [
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 52.0],
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifPixelXDimension: 4000, kCGImagePropertyExifFNumber: 1.8],
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFOrientation: 6, kCGImagePropertyTIFFMake: "Apple"],
        ]
        let stripped = ImageCompressor.metadata(from: properties, keepLocation: false)
        XCTAssertNil(stripped[kCGImagePropertyGPSDictionary])
        let exif = stripped[kCGImagePropertyExifDictionary] as? [CFString: Any]
        XCTAssertNil(exif?[kCGImagePropertyExifPixelXDimension])
        XCTAssertNotNil(exif?[kCGImagePropertyExifFNumber])
        let tiff = stripped[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
        XCTAssertNil(tiff?[kCGImagePropertyTIFFOrientation])

        let kept = ImageCompressor.metadata(from: properties, keepLocation: true)
        XCTAssertNotNil(kept[kCGImagePropertyGPSDictionary])
    }

    func testRejectsGarbage() {
        XCTAssertThrowsError(try ImageCompressor.compress(Data("not an image".utf8), settings: ImageCompressionSettings(quality: 0.5, maxPixelDimension: nil, format: .jpeg)))
    }
}

final class VideoEncodePlanTests: XCTestCase {
    func test4KLandscapeTo1080p() {
        let plan = VideoEncodePlan.make(naturalWidth: 3840, naturalHeight: 2160, frameRate: 30, sourceBitrate: 45_000_000, isHDR: false, preset: .high)
        XCTAssertEqual(plan.width, 1920)
        XCTAssertEqual(plan.height, 1080)
        XCTAssertEqual(plan.videoBitrate, 6_000_000)
    }

    func testNeverUpscalesAndKeepsEvenDimensions() {
        let plan = VideoEncodePlan.make(naturalWidth: 853, naturalHeight: 481, frameRate: 30, sourceBitrate: 0, isHDR: false, preset: .high)
        XCTAssertEqual(plan.width % 2, 0)
        XCTAssertEqual(plan.height % 2, 0)
        XCTAssertLessThanOrEqual(plan.width, 853)
    }

    func testBitrateNeverExceedsSeventyPercentOfSource() {
        let plan = VideoEncodePlan.make(naturalWidth: 1920, naturalHeight: 1080, frameRate: 30, sourceBitrate: 4_000_000, isHDR: false, preset: .high)
        XCTAssertLessThanOrEqual(plan.videoBitrate, 2_800_000)
    }

    func testHighFrameRateAndHDRGetMoreBits() {
        let base = VideoEncodePlan.make(naturalWidth: 3840, naturalHeight: 2160, frameRate: 30, sourceBitrate: 0, isHDR: false, preset: .balanced)
        let fast = VideoEncodePlan.make(naturalWidth: 3840, naturalHeight: 2160, frameRate: 60, sourceBitrate: 0, isHDR: false, preset: .balanced)
        let hdr = VideoEncodePlan.make(naturalWidth: 3840, naturalHeight: 2160, frameRate: 30, sourceBitrate: 0, isHDR: true, preset: .balanced)
        XCTAssertGreaterThan(fast.videoBitrate, base.videoBitrate)
        XCTAssertGreaterThan(hdr.videoBitrate, base.videoBitrate)
        XCTAssertEqual(base.width, 1280)
        XCTAssertEqual(base.height, 720)
    }

    func testEstimatedBytes() {
        let plan = VideoEncodePlan(width: 1280, height: 720, videoBitrate: 3_000_000, audioBitrate: 128_000, frameRate: 30)
        XCTAssertEqual(plan.estimatedBytes(duration: 60), 23_460_000)
        XCTAssertEqual(plan.estimatedBytes(duration: .nan), 0)
    }
}

final class FormatterTests: XCTestCase {
    func testDuration() {
        XCTAssertEqual(DurationFormatter.string(0), "0:00")
        XCTAssertEqual(DurationFormatter.string(42), "0:42")
        XCTAssertEqual(DurationFormatter.string(725), "12:05")
        XCTAssertEqual(DurationFormatter.string(3_753), "1:02:33")
        XCTAssertEqual(DurationFormatter.string(-5), "0:00")
    }

    func testBytesNeverNegative() {
        XCTAssertEqual(ByteFormatter.string(Int64(-10)), ByteFormatter.string(Int64(0)))
    }
}
