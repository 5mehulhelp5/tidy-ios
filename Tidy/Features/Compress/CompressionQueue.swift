import Foundation
import Observation
import Photos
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
        case done(SavedCopy)
        case optimized
        case skipped(String)
        case failed(String)

        var isTerminal: Bool {
            switch self {
            case .pending, .running: return false
            default: return true
            }
        }
    }

    struct SavedCopy: Codable, Equatable, Sendable {
        let originalBytes: Int64
        let newBytes: Int64
        let assetID: String?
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
    private(set) var deletedOriginalIDs: Set<String> = []

    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    @ObservationIgnored private var isDeletingOriginals = false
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
            if case .done(let copy) = job.status { total += copy.originalBytes }
        }
        return total
    }

    var newBytes: Int64 {
        var total: Int64 = 0
        for job in jobs {
            if case .done(let copy) = job.status { total += copy.newBytes }
        }
        return total
    }

    var savedBytes: Int64 { max(0, originalBytes - newBytes) }

    var evaluatedIDs: Set<String> {
        Set(jobs.compactMap { job in
            switch job.status {
            case .done, .optimized: job.id
            default: nil
            }
        })
    }

    var compressedOriginalIDs: [String] {
        jobs.compactMap { job in
            guard case .done(let copy) = job.status, copy.assetID != nil, !deletedOriginalIDs.contains(job.id) else { return nil }
            return job.id
        }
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
        deletedOriginalIDs = []
        beginBackgroundWork()

        task = Task { [weak self] in
            guard let self else { return }
            let profile: CompressionProfile = switch mode {
            case .photos(let settings): CompressionProfile(settings)
            case .videos(let preset): .video(preset: preset.rawValue, keepLocation: keepLocation)
            }
            let filter = await CompressionHistory.shared.filter(library: self.library)
            var noSavings: [(id: String, revision: Date?)] = []
            for index in self.jobs.indices {
                if Task.isCancelled { break }
                let item = self.jobs[index].item
                if filter.excludes(id: item.id, revision: item.asset.modificationDate, profile: profile) {
                    self.jobs[index].status = .optimized
                    continue
                }
                await self.process(index: index, mode: mode, keepLocation: keepLocation)
                if case .optimized = self.jobs[index].status {
                    noSavings.append((item.id, item.asset.modificationDate))
                    if noSavings.count >= 25 {
                        await CompressionHistory.shared.recordNoSavings(noSavings, profile: profile)
                        noSavings.removeAll(keepingCapacity: true)
                    }
                }
            }
            await CompressionHistory.shared.recordNoSavings(noSavings, profile: profile)
            self.finish(cancelled: Task.isCancelled)
        }
    }

    func cancel() {
        guard let task, !isCancelling else { return }
        isCancelling = true
        task.cancel()
    }

    func restoreSavedResults() async {
        let entries = await CompressionHistory.shared.entries()
        let available = await Task.detached(priority: .utility) { [library] in
            CompressionHistory.available(entries, library: library)
        }.value
        jobs = available.map { item, record in
            Job(item: item, status: .done(record.copy))
        }
        deletedOriginalIDs = []
        isFinished = true
    }

    /// Moves the successfully compressed originals to Recently Deleted (iOS confirms first).
    func deleteOriginals(_ selection: Set<String>? = nil) async throws -> Set<String> {
        guard isFinished, !isDeletingOriginals else { return [] }
        let ids = compressedOriginalIDs.filter { selection?.contains($0) ?? true }
        guard !ids.isEmpty else { return [] }
        isDeletingOriginals = true
        defer { isDeletingOriginals = false }
        let selected = Set(ids)
        let copyIDs = jobs.compactMap { job -> String? in
            guard selected.contains(job.id), case .done(let copy) = job.status else { return nil }
            return copy.assetID
        }
        let available = await Task.detached(priority: .userInitiated) { [library] in
            library.assets(withIDs: copyIDs).count
        }.value
        guard available == ids.count else {
            throw AppError.underlying(String(localized: "A compressed copy is unavailable in Photos. The originals were kept."))
        }
        let originals = await Task.detached(priority: .userInitiated) { [library] in library.assets(withIDs: ids) }.value
        let snapshots = Dictionary(uniqueKeysWithValues: jobs.filter { selected.contains($0.id) }.map { ($0.id, $0.item) })
        guard originals.allSatisfy({ original in
            guard let snapshot = snapshots[original.localIdentifier] else { return false }
            return snapshot.asset.modificationDate == original.modificationDate
        }) else {
            throw AppError.underlying(String(localized: "An original changed after compression. It was kept."))
        }
        let removed = try await library.delete(ids: ids)
        guard !removed.isEmpty else { throw AppError.assetUnavailable }
        deletedOriginalIDs.formUnion(removed)
        await CompressionHistory.shared.remove(removed)
        return removed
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
            if case .done(let copy) = jobs[index].status, copy.assetID != nil {
                await CompressionHistory.shared.record(id: item.id, revision: item.asset.modificationDate, copy: copy)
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
        let originalBytes = item.isLivePhoto ? max(item.fileSize, Int64(original.count)) : Int64(original.count)
        if Double(compressed.data.count) >= Double(originalBytes) * 0.95 {
            return .optimized
        }
        try StorageService().ensureSpace(for: Int64(compressed.data.count))
        updateProgress(item.id, 0.85)
        let id = try await library.saveImage(
            data: compressed.data,
            fileExtension: compressed.format.fileExtension,
            basedOn: item.asset,
            keepLocation: settings.keepLocation
        )
        return .done(.init(originalBytes: originalBytes, newBytes: Int64(compressed.data.count), assetID: id))
    }

    private func compressVideo(_ item: MediaItem, preset: VideoCompressionPreset, keepLocation: Bool) async throws -> Status {
        let id = item.id
        let output = try await videoCompressor.compress(item: item, preset: preset, keepLocation: keepLocation) { progress in
            Task { @MainActor [weak self] in self?.updateProgress(id, progress * 0.95) }
        }
        defer { try? FileManager.default.removeItem(at: output.url) }
        try Task.checkCancellation()
        if item.fileSize > 0, Double(output.bytes) >= Double(item.fileSize) * 0.95 {
            return .optimized
        }
        let copyID = try await library.saveVideo(fileURL: output.url, basedOn: item.asset, keepLocation: keepLocation)
        return .done(.init(originalBytes: item.fileSize, newBytes: output.bytes, assetID: copyID))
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
