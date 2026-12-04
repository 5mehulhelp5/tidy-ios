import AVFoundation
import XCTest
@testable import Tidy

final class AppUsageReviewTests: XCTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    func testSixCalendarMonthsAndOverlappingScreenshots() throws {
        let reference = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 8, day: 31)))
        let cutoff = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 2, day: 28)))
        let review = AppUsageReview(entries: [
            AppUsageEntry(name: "On the cutoff", lastUsed: cutoff),
            AppUsageEntry(name: "Too recent", lastUsed: cutoff + 86_400),
            AppUsageEntry(name: "Never opened", lastUsed: nil),
            AppUsageEntry(name: "Used again", lastUsed: cutoff),
            AppUsageEntry(name: "Used Again", lastUsed: reference),
        ], reference: reference, calendar: calendar)
        XCTAssertEqual(review.recognizedCount, 4)
        XCTAssertEqual(review.cutoff, cutoff)
        XCTAssertEqual(review.candidates.map(\.name), ["Never opened", "On the cutoff"])
    }

    func testReadsEnglishSettingsRowsAndSkipsMissingDates() throws {
        let reference = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 7, day: 31)))
        func line(_ text: String, _ y: CGFloat, x: CGFloat = 0.20, width: CGFloat = 0.25) -> StorageScreenshotReader.Line {
            StorageScreenshotReader.Line(text: text, bounds: CGRect(x: x, y: y, width: width, height: 0.015))
        }
        let result = StorageScreenshotReader.entries(from: [
            line("App Store", 0.86), line("Last Used: 3/1/26", 0.84), line("58.1 MB", 0.85, x: 0.72),
            line("Games", 0.78), line("Never Used", 0.76),
            line("Notes", 0.70), line("Last Used:", 0.68, width: 0.17), line("Yesterday", 0.68, x: 0.38),
            line("Music", 0.62), line("Last Used: unreadable", 0.60),
            line("Last Used: 3/1/24", 0.51), // Cropped so its own app name is missing.
        ], reference: reference, calendar: calendar, locale: Locale(identifier: "en_US"))

        XCTAssertEqual(result.map(\.name), ["App Store", "Games", "Notes"])
        XCTAssertEqual(result.first?.lastUsed, calendar.date(from: DateComponents(year: 2026, month: 3, day: 1)))
        XCTAssertNil(result.first(where: { $0.name == "Games" })?.lastUsed)
        XCTAssertEqual(result.last?.lastUsed, calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: reference)))
    }
}

final class ScanCancellationTests: XCTestCase {
    @MainActor func testCancelRestoresPreviousResultAndAllowsImmediateRestart() async throws {
        let scanner = ControlledScanner()
        let store = ScanStore(scanner: scanner, initialAuthorization: .authorized)
        let settings = AppSettings()

        store.startScan(settings: settings)
        try await waitUntil("first scan to start") { await scanner.started == 1 }
        await scanner.finish(0, photoCount: 10)
        try await waitUntil("first scan result") { store.result?.photoCount == 10 }

        store.startScan(settings: settings)
        try await waitUntil("second scan to start") { await scanner.started == 2 }
        store.cancelScan()
        XCTAssertFalse(store.isScanning)
        XCTAssertEqual(store.result?.photoCount, 10)

        store.startScan(settings: settings)
        try await waitUntil("replacement scan to start") { await scanner.started == 3 }
        await scanner.finish(1, photoCount: 99)
        await scanner.finish(2, photoCount: 12)
        try await waitUntil("replacement scan to finish") { !store.isScanning }
        XCTAssertEqual(store.result?.photoCount, 12)
    }

    @MainActor private func waitUntil(_ stage: String, _ condition: @MainActor () async -> Bool) async throws {
        for _ in 0..<300 {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw WaitError.timedOut(stage)
    }

    private enum WaitError: Error { case timedOut(String) }

    private actor ControlledScanner: LibraryScanning {
        private var runs: [(CheckedContinuation<ScanResult, Never>, @Sendable (ScanProgress) -> Void)] = []
        var started: Int { runs.count }

        func scan(options: ScanOptions, progress: @escaping @Sendable (ScanProgress) -> Void) async throws -> ScanResult {
            await withCheckedContinuation { runs.append(($0, progress)) }
        }

        func finish(_ run: Int, photoCount: Int) {
            let (continuation, progress) = runs[run]
            progress(ScanProgress(phase: .finishing, completed: 1, total: 1, fraction: 1))
            continuation.resume(returning: ScanResult(
                duplicates: [], similar: [], screenshots: [], largeVideos: [],
                photoCount: photoCount, videoCount: 0, finishedAt: .now
            ))
        }
    }
}

final class VideoCompressionIntegrationTests: XCTestCase {
    func testReencodesSmallerPlayablePortraitVideoWithAudio() async throws {
        // Generated color bars and a sine wave, with rotation stored in the video track.
        let sourceURL = try XCTUnwrap(Bundle(for: VideoCompressionIntegrationTests.self).url(forResource: "CompressionInput", withExtension: "mov"))
        let originalBytes = try XCTUnwrap(sourceURL.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        let source = AVURLAsset(url: sourceURL)
        let output = try await VideoCompressor().compress(asset: source, preset: .small, keepLocation: false) { _ in }
        defer { try? FileManager.default.removeItem(at: output.url) }

        XCTAssertGreaterThan(output.bytes, 0)
        XCTAssertLessThan(Double(output.bytes), Double(originalBytes) * 0.95)
        XCTAssertEqual(try sourceURL.resourceValues(forKeys: [.fileSizeKey]).fileSize, originalBytes)

        let compressed = AVURLAsset(url: output.url)
        let videoTracks = try await compressed.loadTracks(withMediaType: .video)
        let audioTracks = try await compressed.loadTracks(withMediaType: .audio)
        let track = try XCTUnwrap(videoTracks.first)
        XCTAssertEqual(audioTracks.count, 1)
        let size = try await track.load(.naturalSize)
        let transform = try await track.load(.preferredTransform)
        let portrait = CGRect(origin: .zero, size: size).applying(transform)
        XCTAssertGreaterThan(portrait.height, portrait.width)
        XCTAssertEqual(Int(portrait.height), 960)
        XCTAssertEqual(portrait.minX, 0, accuracy: 1)
        XCTAssertEqual(portrait.minY, 0, accuracy: 1)

        let decoder = try AVAssetReader(asset: compressed)
        let samples = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
        ])
        XCTAssertTrue(decoder.canAdd(samples))
        decoder.add(samples)
        XCTAssertTrue(decoder.startReading())
        XCTAssertNotNil(samples.copyNextSampleBuffer())
        decoder.cancelReading()
    }
}
