import Foundation
import Observation
import Photos

/// App-wide state of the library scan, shared by the Home and Cleanup tabs.
@MainActor
@Observable
final class ScanStore {
    enum State: Equatable {
        case idle
        case scanning(ScanProgress)
        case finished
        case failed(String)
    }

    private(set) var state: State = .idle
    private(set) var result: ScanResult? {
        didSet {
            reclaimableBytes = result?.totalReclaimable ?? 0
            resultRevision &+= 1
        }
    }
    private(set) var resultRevision = 0
    private(set) var reclaimableBytes: Int64 = 0
    private(set) var authorization: PHAuthorizationStatus
    private(set) var lastFreedBytes: Int64 = 0
    private(set) var movedToRecentlyDeletedBytes: Int64 = 0
    private(set) var showingSavedResults = false

    @ObservationIgnored private let library: PhotoLibraryService
    @ObservationIgnored private let scanner: any LibraryScanning
    @ObservationIgnored private var scanTask: Task<Void, Never>?
    @ObservationIgnored private var scanID: UUID?
    @ObservationIgnored private var deletedDuringScan: Set<String> = []
    @ObservationIgnored private var keeperChoices: [UUID: String] = [:]
    @ObservationIgnored private var clearedArchiveForCurrentAccess = false

    init(
        library: PhotoLibraryService = .shared,
        scanner: (any LibraryScanning)? = nil,
        initialAuthorization: PHAuthorizationStatus? = nil
    ) {
        self.library = library
        self.scanner = scanner ?? MediaScanner(library: library)
        self.authorization = initialAuthorization ?? library.authorizationStatus
    }

    var hasPhotoAccess: Bool { authorization == .authorized || authorization == .limited }
    var isLimitedAccess: Bool { authorization == .limited }

    var isScanning: Bool {
        if case .scanning = state { return true }
        return false
    }

    var progress: ScanProgress? {
        if case .scanning(let progress) = state { return progress }
        return nil
    }

    // MARK: Authorization

    func refreshAuthorization() {
        let previous = authorization
        authorization = library.authorizationStatus
        if !hasPhotoAccess || (previous == .authorized && isLimitedAccess) {
            result = nil
            cancelScan()
            state = .idle
            showingSavedResults = false
            keeperChoices.removeAll()
        }
        if authorization == .authorized {
            clearedArchiveForCurrentAccess = false
        } else if !clearedArchiveForCurrentAccess {
            clearedArchiveForCurrentAccess = true
            Task { await ScanArchive.shared.clear() }
        }
    }

    func requestAccess() async {
        authorization = await library.requestAuthorization()
    }

    func restoreAndRefresh(settings: AppSettings) async {
        refreshAuthorization()
        guard authorization == .authorized, !isScanning else { return }
        if result == nil {
            let cached = await Task.detached(priority: .utility) { [library] in
                await ScanArchive.shared.load()?.summary.restore(from: library)
            }.value
            guard !Task.isCancelled, authorization == .authorized,
                  state == .idle, let cached else { return }
            result = cached
            state = .finished
            showingSavedResults = true
        }
        startScan(settings: settings)
    }

    // MARK: Scanning

    func startScan(settings: AppSettings) {
        guard hasPhotoAccess, !isScanning else { return }
        let options = ScanOptions(
            sensitivity: settings.sensitivity,
            largeVideoThreshold: settings.largeVideoThresholdBytes
        )
        let id = UUID()
        scanID = id
        state = .scanning(ScanProgress(phase: .preparing, completed: 0, total: 0, fraction: 0))

        // Progress arrives on background threads; hop to the main actor to publish it.
        let reportProgress: @Sendable (ScanProgress) -> Void = { [weak self] progress in
            guard let self else { return }
            Task { @MainActor in
                guard self.scanID == id, let current = self.progress,
                      progress.fraction >= current.fraction else { return }
                self.state = .scanning(progress)
            }
        }

        let worker = Task.detached(priority: .utility) { [scanner] in
            try await scanner.scan(options: options, progress: reportProgress)
        }
        scanTask = Task { [weak self] in
            do {
                let result = try await withTaskCancellationHandler {
                    try await worker.value
                } onCancel: {
                    worker.cancel()
                }
                guard let self, self.scanID == id, !Task.isCancelled else { return }
                let current = self.deletedDuringScan.isEmpty ? result : result.removing(ids: self.deletedDuringScan)
                self.result = self.result.map { current.preservingReviewChoices(from: $0, chosenKeepers: self.keeperChoices) } ?? current
                self.showingSavedResults = false
                self.clearScan()
                self.state = .finished
            } catch {
                guard let self, self.scanID == id else { return }
                self.clearScan()
                let wrapped = AppError.wrap(error)
                if wrapped == .cancelled {
                    self.state = self.result == nil ? .idle : .finished
                } else {
                    Log.scan.error("Scan failed: \(wrapped.localizedDescription, privacy: .public)")
                    self.state = .failed(wrapped.localizedDescription)
                }
            }
        }
    }

    func cancelScan() {
        guard let task = scanTask else { return }
        clearScan()
        state = result == nil ? .idle : .finished
        task.cancel()
    }

    private func clearScan() {
        scanID = nil
        scanTask = nil
        deletedDuringScan.removeAll()
    }

    // MARK: Mutations

    /// Deletes assets (iOS asks the user to confirm) and updates the cached result.
    /// Returns the number of bytes that will be freed once "Recently Deleted" is emptied.
    @discardableResult
    func delete(ids: Set<String>) async throws -> Int64 {
        guard !ids.isEmpty else { return 0 }
        let removed = try await library.delete(ids: Array(ids))
        let bytes = bytes(for: removed)
        applyExternalDeletion(removed, movedBytes: bytes)
        lastFreedBytes = bytes
        return bytes
    }

    /// Keeps the result in sync when another screen (e.g. compression) deleted assets.
    func applyExternalDeletion(_ ids: Set<String>, movedBytes: Int64? = nil) {
        movedToRecentlyDeletedBytes += movedBytes ?? bytes(for: ids)
        result = result?.removing(ids: ids)
        if isScanning { deletedDuringScan.formUnion(ids) }
    }

    func update(group: MediaGroup) {
        keeperChoices[group.id] = group.keeperID
        result = result?.replacingGroup(group)
    }

    func bytes(for ids: Set<String>) -> Int64 {
        guard let result else { return 0 }
        var seen = Set<String>()
        var total: Int64 = 0
        let all = result.duplicates.flatMap(\.items) + result.similar.flatMap(\.items)
            + result.screenshots + result.largeVideos
        for item in all where ids.contains(item.id) && seen.insert(item.id).inserted {
            total += item.fileSize
        }
        return total
    }
}
