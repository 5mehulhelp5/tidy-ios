import SwiftUI

/// Sheet showing batch progress, then the result with an option to remove the originals.
struct CompressionProgressView: View {
    @Bindable var queue: CompressionQueue
    let onOriginalsDeleted: (Set<String>) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(AppSettings.self) private var settings
    @State private var isDeleting = false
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
        }
        .interactiveDismissDisabled(queue.isRunning)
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
            Text(queue.savedBytes > 0 ? "You saved" : "No savings this time")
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

            if !queue.compressedOriginalIDs.isEmpty {
                if queue.originalsDeleted {
                    Label("Originals moved to Recently Deleted", systemImage: "checkmark.circle.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.green)
                } else if settings.offerDeleteOriginals {
                    Text("Compressed copies were added to your library. Delete the \(queue.compressedOriginalIDs.count) originals to actually free the space.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    DestructiveButton(
                        title: String(localized: "Delete \(queue.compressedOriginalIDs.count) originals"),
                        isLoading: isDeleting
                    ) {
                        deleteOriginals()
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
            }
        }
    }

    @ViewBuilder private func statusText(_ job: CompressionQueue.Job) -> some View {
        switch job.status {
        case .pending:
            Text("Waiting · \(ByteFormatter.string(job.item.fileSize))").font(.caption).foregroundStyle(.secondary)
        case .running(let progress):
            ProgressView(value: progress).frame(maxWidth: 160)
        case .done(let newBytes):
            Text("\(ByteFormatter.string(job.item.fileSize)) → \(ByteFormatter.string(newBytes))")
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

    private func deleteOriginals() {
        isDeleting = true
        Task {
            defer { isDeleting = false }
            do {
                let ids = try await queue.deleteOriginals()
                onOriginalsDeleted(ids)
            } catch {
                let wrapped = AppError.wrap(error)
                if wrapped != .userCancelled { errorMessage = wrapped.localizedDescription }
            }
        }
    }
}
