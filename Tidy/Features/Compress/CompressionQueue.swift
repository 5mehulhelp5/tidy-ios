import Foundation
import Observation
import UIKit

/// Runs a batch of photo or video compressions one at a time, tracking per-item status.
/// Originals are never touched until the user explicitly confirms deleting them.
@MainActor
@Observable
final class CompressionQueue {
    enum Mode: Sendable {
        case photos(ImageCompressionSettings)
        case videos(VideoCompressionPreset)
    }

    enum Status: Equatable {
        case pending
        case running(Double)
        case done(newBytes: Int64)
        case skipped(String)
        case failed(String)

        var isTerminal: Bool {
            switch self {
            case .pending, .running: return false
            default: return true
            }
        }
    }

    struct Job: Identifiable, Equatable {
        let item: MediaItem
        var status: Status = .pending
        var id: String { item.id }
    }

    private(set) var jobs: [Job] = []
    private(set) var isRunning = false
    private(set) var isCancelling = false
    private(set) var isFinished = false
    private(set) var wasCancelled = false
    private(set) var originalsDeleted = false

    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    @ObservationIgnored private let library: PhotoLibraryService
    @ObservationIgnored private let videoCompressor: VideoCompressor

    init(library: PhotoLibraryService = .shared) {
        self.library = library
        self.videoCompressor = VideoCompressor(library: library)
    }

    // MARK: Derived

    var completedCount: Int { jobs.filter { $0.status.isTerminal }.count }

    var overallProgress: Double {
        guard !jobs.isEmpty else { return 0 }
        let sum = jobs.reduce(0.0) { partial, job in
            switch job.status {
            case .pending: return partial
            case .running(let p): return partial + p
            default: return partial + 1
            }
        }
        return sum / Double(jobs.count)
    }

    var originalBytes: Int64 {
        var total: Int64 = 0
        for job in jobs {
            if case .done = job.status { total += job.item.fileSize }
        }
        return total
    }

    var newBytes: Int64 {
        var total: Int64 = 0
        for job in jobs {
            if case .done(let bytes) = job.status { total += bytes }
        }
        return total
    }

    var savedBytes: Int64 { max(0, originalBytes - newBytes) }

    var compressedOriginalIDs: [String] {
        jobs.compactMap { if case .done = $0.status { return $0.id } else { return nil } }
    }

    var currentJob: Job? {
        jobs.first { if case .running = $0.status { return true } else { return false } }
    }

    // MARK: Control

    func start(items: [MediaItem], mode: Mode, keepLocation: Bool) {
        guard !items.isEmpty, !isRunning else { return }
        jobs = items.map { Job(item: $0) }
        isRunning = true
        isCancelling = false
        isFinished = false
        wasCancelled = false
        originalsDeleted = false
        beginBackgroundWork()

        task = Task { [weak self] in
            guard let self else { return }
            for index in self.jobs.indices {
                if Task.isCancelled { break }
                await self.process(index: index, mode: mode, keepLocation: keepLocation)
            }
            self.finish(cancelled: Task.isCancelled)
        }
    }

    func cancel() {
        guard let task, !isCancelling else { return }
        isCancelling = true
        task.cancel()
    }

    /// Moves the successfully compressed originals to Recently Deleted (iOS confirms first).
    func deleteOriginals() async throws -> Set<String> {
        let ids = compressedOriginalIDs
        guard !ids.isEmpty else { return [] }
        try await library.delete(ids: ids)
        originalsDeleted = true
        return Set(ids)
    }

    // MARK: Processing

    private func process(index: Int, mode: Mode, keepLocation: Bool) async {
        let item = jobs[index].item
        jobs[index].status = .running(0)
        do {
            switch mode {
            case .photos(let settings):
                jobs[index].status = try await compressPhoto(item, settings: settings)
            case .videos(let preset):
                jobs[index].status = try await compressVideo(item, preset: preset, keepLocation: keepLocation)
            }
        } catch {
            let wrapped = AppError.wrap(error)
            jobs[index].status = wrapped == .cancelled
                ? .skipped(String(localized: "Cancelled"))
                : .failed(wrapped.localizedDescription)
            Log.compression.error("Compression failed: \(wrapped.localizedDescription, privacy: .public)")
        }
    }

    private func compressPhoto(_ item: MediaItem, settings: ImageCompressionSettings) async throws -> Status {
        let original = try await library.originalImageData(for: item.asset)
        try Task.checkCancellation()
        updateProgress(item.id, 0.5)

        let compressed = try await ImageCompressor.compressOffMain(original, settings: settings)
        try Task.checkCancellation()

        // Not worth replacing if we save less than 5 %.
        if Double(compressed.data.count) >= Double(original.count) * 0.95 {
            return .skipped(String(localized: "Already optimized"))
        }
        try StorageService().ensureSpace(for: Int64(compressed.data.count))
        updateProgress(item.id, 0.85)
        try await library.saveImage(
            data: compressed.data,
            fileExtension: compressed.format.fileExtension,
            basedOn: item.asset,
            keepLocation: settings.keepLocation
        )
        return .done(newBytes: Int64(compressed.data.count))
    }

    private func compressVideo(_ item: MediaItem, preset: VideoCompressionPreset, keepLocation: Bool) async throws -> Status {
        let id = item.id
        let output = try await videoCompressor.compress(item: item, preset: preset, keepLocation: keepLocation) { progress in
            Task { @MainActor [weak self] in self?.updateProgress(id, progress * 0.95) }
        }
        defer { try? FileManager.default.removeItem(at: output.url) }
        try Task.checkCancellation()
        if item.fileSize > 0, Double(output.bytes) >= Double(item.fileSize) * 0.95 {
            return .skipped(String(localized: "Already optimized"))
        }
        try await library.saveVideo(fileURL: output.url, basedOn: item.asset, keepLocation: keepLocation)
        return .done(newBytes: output.bytes)
    }

    private func updateProgress(_ id: String, _ value: Double) {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        if case .running = jobs[index].status {
            jobs[index].status = .running(min(max(value, 0), 1))
        }
    }

    private func finish(cancelled: Bool) {
        for index in jobs.indices where !jobs[index].status.isTerminal {
            jobs[index].status = .skipped(String(localized: "Cancelled"))
        }
        isRunning = false
        isCancelling = false
        isFinished = true
        wasCancelled = cancelled
        task = nil
        endBackgroundWork()
    }

    // MARK: Background & idle

    private func beginBackgroundWork() {
        UIApplication.shared.isIdleTimerDisabled = true
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "tidy.compression") { [weak self] in
            MainActor.assumeIsolated { self?.cancel(); self?.endBackgroundWork() }
        }
    }

    private func endBackgroundWork() {
        UIApplication.shared.isIdleTimerDisabled = false
        if backgroundTask != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundTask)
            backgroundTask = .invalid
        }
    }
}
