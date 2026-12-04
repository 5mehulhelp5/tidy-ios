import SwiftUI

/// Sheet showing batch progress, then the result with an option to remove the originals.
struct CompressionProgressView: View {
    @Bindable var queue: CompressionQueue
    let onOriginalsDeleted: (Set<String>) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(AppSettings.self) private var settings
    @State private var isDeleting = false
    @State private var showBulkConfirmation = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: Theme.spacing) {
                    header
                    if queue.isFinished { resultCard }
                    jobList
                }
                .padding()
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle(queue.isFinished ? "Done" : queue.isCancelling ? "Stopping…" : "Compressing")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if queue.isRunning {
                        Button("Stop", role: .cancel) { queue.cancel() }
                            .disabled(queue.isCancelling)
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if queue.isFinished {
                        Button("Close") { dismiss() }.fontWeight(.semibold)
                    }
                }
            }
            .alert("Couldn’t delete originals", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
            .confirmationDialog("Move all remaining compressed originals to Recently Deleted?", isPresented: $showBulkConfirmation, titleVisibility: .visible) {
                Button("Delete Originals", role: .destructive) { deleteOriginals(Set(queue.compressedOriginalIDs)) }
            } message: {
                Text("If you use iCloud Photos, the originals are also removed from other devices using that library.")
            }
        }
        .interactiveDismissDisabled(queue.isRunning || isDeleting)
        .hapticFeedback(.success, trigger: queue.isFinished, enabled: settings.hapticsEnabled)
    }

    private var header: some View {
        VStack(spacing: 14) {
            RingGauge(progress: queue.overallProgress) {
                VStack(spacing: 2) {
                    Text(PercentFormatter.string(queue.overallProgress))
                        .font(.system(size: 32, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                    Text("\(queue.completedCount) of \(queue.jobs.count)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: 150, height: 150)

            if queue.isRunning {
                Text("Keep Tidy open for the fastest results. Your originals stay untouched.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity)
        .cardStyle(padding: 20)
    }

    private var resultCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(queue.savedBytes > 0 ? "Difference in file sizes" : "No savings this time")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
            if queue.savedBytes > 0 {
                Text(ByteFormatter.string(queue.savedBytes))
                    .font(.system(size: 40, weight: .bold, design: .rounded))
                    .foregroundStyle(Theme.brandGradient)
                Text("\(ByteFormatter.string(queue.originalBytes)) → \(ByteFormatter.string(queue.newBytes))")
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            if !queue.deletedOriginalIDs.isEmpty {
                Text("\(queue.deletedOriginalIDs.count) originals moved to Recently Deleted.")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            if !queue.compressedOriginalIDs.isEmpty {
                if settings.offerDeleteOriginals {
                    Text("Compare each compressed copy below. Remove the originals you no longer need through Photos.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    if queue.compressedOriginalIDs.count > 1 {
                        Button("Review Batch Removal", role: .destructive) { showBulkConfirmation = true }
                            .buttonStyle(.bordered)
                            .disabled(isDeleting)
                    }
                } else {
                    Text("Compressed copies were added to your library. Your originals were kept.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .cardStyle()
    }

    private var jobList: some View {
        LazyVStack(spacing: 8) {
            ForEach(queue.jobs) { job in
                HStack(spacing: 12) {
                    AssetThumbnailView(item: job.item)
                        .frame(width: 52, height: 52)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(job.item.creationDate?.formatted(date: .abbreviated, time: .shortened) ?? String(localized: "Unknown date"))
                            .font(.subheadline.weight(.medium))
                        statusText(job)
                    }
                    Spacer()
                    statusIcon(job.status)
                }
                .cardStyle(padding: 10)
                if case .done(let copy) = job.status, let id = copy.assetID, !queue.deletedOriginalIDs.contains(job.id) {
                    NavigationLink {
                        CompressionComparisonView(job: job, copy: copy, copyID: id, queue: queue,
                                                  canDelete: settings.offerDeleteOriginals && queue.isFinished,
                                                  isDeleting: isDeleting) {
                            deleteOriginals([job.id])
                        }
                    } label: {
                        Label("Compare Original and Copy", systemImage: "rectangle.split.2x1")
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.bordered)
                    .padding(.bottom, 8)
                }
            }
        }
    }

    @ViewBuilder private func statusText(_ job: CompressionQueue.Job) -> some View {
        switch job.status {
        case .pending:
            Text("Waiting · \(ByteFormatter.string(job.item.fileSize))").font(.caption).foregroundStyle(.secondary)
        case .running(let progress):
            ProgressView(value: progress).frame(maxWidth: 160)
        case .done(let copy):
            Text("\(ByteFormatter.string(copy.originalBytes)) → \(ByteFormatter.string(copy.newBytes))")
                .font(.caption.monospacedDigit()).foregroundStyle(.green)
        case .skipped(let reason):
            Text(reason).font(.caption).foregroundStyle(.secondary)
        case .failed(let message):
            Text(message).font(.caption).foregroundStyle(.red).lineLimit(2)
        }
    }

    @ViewBuilder private func statusIcon(_ status: CompressionQueue.Status) -> some View {
        switch status {
        case .pending: Image(systemName: "clock").foregroundStyle(.tertiary)
        case .running: ProgressView().controlSize(.small)
        case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .skipped: Image(systemName: "minus.circle.fill").foregroundStyle(.secondary)
        case .failed: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        }
    }

    private func deleteOriginals(_ ids: Set<String>) {
        guard !isDeleting else { return }
        isDeleting = true
        Task {
            defer { isDeleting = false }
            do {
                let ids = try await queue.deleteOriginals(ids)
                onOriginalsDeleted(ids)
            } catch {
                let wrapped = AppError.wrap(error)
                if wrapped != .userCancelled { errorMessage = wrapped.localizedDescription }
            }
        }
    }
}

private struct CompressionComparisonView: View {
    let job: CompressionQueue.Job
    let copy: CompressionQueue.SavedCopy
    let copyID: String
    let queue: CompressionQueue
    let canDelete: Bool
    let isDeleting: Bool
    let deleteOriginal: () -> Void

    @State private var compressed: MediaItem?
    @State private var didLoad = false

    var body: some View {
        Group {
            if let compressed {
                MediaComparisonView(first: MediaItem(asset: job.item.asset, fileSize: copy.originalBytes),
                                    second: compressed, firstTitle: "Original", secondTitle: "Compressed")
                    .safeAreaInset(edge: .bottom) {
                        if queue.deletedOriginalIDs.contains(job.id) {
                            ActionBar { Label("Original moved to Recently Deleted", systemImage: "checkmark.circle") }
                        } else if canDelete {
                            ActionBar {
                                DestructiveButton(title: String(localized: "Delete Original"), isLoading: isDeleting,
                                                  action: deleteOriginal)
                            }
                        }
                    }
            } else if didLoad {
                ContentUnavailableView("Copy unavailable in Photos", systemImage: "photo.badge.exclamationmark",
                                       description: Text("Check your Photos access or open the copy in Photos."))
            } else {
                ProgressView("Finding compressed copy…")
            }
        }
        .navigationTitle("Compare Compression")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            compressed = await Task.detached(priority: .userInitiated) {
                PhotoLibraryService.shared.assets(withIDs: [copyID]).first.map {
                    MediaItem(asset: $0, fileSize: copy.newBytes)
                }
            }.value
            didLoad = true
        }
    }
}
