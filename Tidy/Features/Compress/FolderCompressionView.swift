import SwiftUI
import UniformTypeIdentifiers

struct FolderCompressionView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var picker = false
    @State private var folder: URL?
    @State private var items: [CleanupFile] = []
    @State private var selection: Set<URL> = []
    @State private var receipts: [FolderCompressor.Receipt] = []
    @State private var statuses: [URL: String] = [:]
    @State private var deletedOriginals: Set<URL> = []
    @State private var work: Task<Void, Never>?
    @State private var progress: String?
    @State private var scanning = false
    @State private var deleting = false
    @State private var pendingRemoval: [FolderCompressor.Receipt]?
    @State private var preview: CleanupFile?
    @State private var error: String?

    private var busy: Bool { work != nil || deleting }
    private var selectableItems: [CleanupFile] { items.filter { statuses[$0.id] == nil } }
    private var removableCopies: [FolderCompressor.Receipt] { receipts.filter { !deletedOriginals.contains($0.original.id) } }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                controls
                if let progress {
                    ProgressView(progress).cardStyle()
                    if let work {
                        Button(deleting ? "Stop Deleting" : "Cancel", role: .cancel) { work.cancel() }.buttonStyle(.bordered)
                    }
                }
                if let error {
                    InfoBanner(systemImage: "exclamationmark.triangle", text: "\(error)", color: .orange)
                }
                if !receipts.isEmpty { copies }
                if items.isEmpty, folder != nil, !scanning, error == nil, receipts.isEmpty {
                    Text("No supported photos or videos found in this folder.").foregroundStyle(.secondary).cardStyle()
                }
                ForEach(selectableItems) { item in
                    Button {
                        if selection.contains(item.id) { selection.remove(item.id) } else { selection.insert(item.id) }
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: selection.contains(item.id) ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(selection.contains(item.id) ? Theme.brandStart : .secondary)
                                .accessibilityHidden(true)
                            fileLabel(item)
                            Spacer(minLength: 0)
                        }
                        .cardStyle(padding: 12)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selection.contains(item.id) ? .isSelected : [])
                    .disabled(busy)
                }
                ForEach(items.filter { statuses[$0.id] != nil }) { item in
                    VStack(alignment: .leading, spacing: 4) {
                        fileLabel(item)
                        Text(statuses[item.id] ?? "").font(.footnote).foregroundStyle(.secondary)
                    }
                    .cardStyle(padding: 12)
                }
            }
            .padding()
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Compress Files")
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) {
            if !selection.isEmpty {
                ActionBar {
                    PrimaryButton(title: "Compress \(selection.count) Files", systemImage: "arrow.down.right.and.arrow.up.left",
                                  isDisabled: busy, action: compressSelection)
                }
            }
        }
        .fileImporter(isPresented: $picker, allowedContentTypes: [.folder]) { choice in
            switch choice {
            case .success(let url): scan(url)
            case .failure(let error): show(error)
            }
        }
        .confirmationDialog("Permanently delete the originals?", isPresented: Binding(
            get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } }
        ), titleVisibility: .visible, presenting: pendingRemoval) { copies in
            Button(copies.count == 1 ? "Delete Original" : "Delete \(copies.count) Originals", role: .destructive) {
                remove(copies)
            }
            Button("Review Copies", role: .cancel) {}
        } message: { _ in
            Text("Tidy verifies each compressed copy before deleting its original. Deletions from synced folders can affect your other devices.")
        }
        .sheet(item: $preview) { file in
            if let folder {
                NavigationStack {
                    FolderFilePreview(folder: folder, file: file)
                        .navigationTitle(file.url.lastPathComponent)
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Close") { preview = nil } } }
                }
            }
        }
        .onDisappear { work?.cancel() }
    }

    private var controls: some View {
        let selectable = selectableItems
        let layout = dynamicTypeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
        return VStack(alignment: .leading, spacing: 10) {
            if let folder { Label(folder.lastPathComponent, systemImage: "folder").font(.headline) }
            Text("Choose a folder in Files and select photos or videos. Tidy saves smaller copies beside the originals using your compression settings.")
                .font(.subheadline).foregroundStyle(.secondary)
            PrimaryButton(title: folder == nil ? "Choose Folder" : "Choose Another Folder", systemImage: "folder",
                          isDisabled: busy) { picker = true }
            if let folder {
                layout {
                    Button("Scan Again", systemImage: "arrow.clockwise") { scan(folder, keepReceipts: true) }
                    if !selectable.isEmpty {
                        Button(selection.count == selectable.count ? "Deselect All" : "Select All",
                               systemImage: "checklist") {
                            selection = selection.count == selectable.count ? [] : Set(selectable.map(\.id))
                        }
                        .accessibilityIdentifier("select-all-compressible-files")
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .disabled(busy)
            }
        }
        .cardStyle()
    }

    private var copies: some View {
        Section("Compressed Copies") {
            if !removableCopies.isEmpty {
                Button("Review Removal of \(removableCopies.count) Originals", role: .destructive) {
                    pendingRemoval = removableCopies
                }
                .buttonStyle(.bordered)
                .disabled(busy)
            }
            ForEach(receipts, id: \.copy.id) { receipt in
                VStack(alignment: .leading, spacing: 8) {
                    fileLabel(receipt.copy)
                    Text("Original: \(receipt.original.path) · \(ByteFormatter.string(receipt.original.bytes))")
                        .font(.footnote).foregroundStyle(.secondary)
                    Button("Preview Compressed Copy", systemImage: "eye") { preview = receipt.copy }
                        .buttonStyle(.bordered)
                    if deletedOriginals.contains(receipt.original.id) {
                        Label("Original deleted", systemImage: "checkmark.circle").foregroundStyle(.green)
                    } else {
                        Button("Delete Original", role: .destructive) { pendingRemoval = [receipt] }
                            .buttonStyle(.bordered).disabled(busy)
                    }
                }
                .cardStyle(padding: 12)
            }
        }
    }

    private func fileLabel(_ item: CleanupFile) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: item.path).font(.subheadline.weight(.semibold))
            Text(ByteFormatter.string(item.bytes)).font(.caption).foregroundStyle(.secondary)
        }
    }

    private func scan(_ url: URL, keepReceipts: Bool = false) {
        guard !busy else { return }
        folder = url
        items = []
        selection = []
        statuses = [:]
        if !keepReceipts { receipts = []; deletedOriginals = [] }
        scanning = true
        error = nil
        progress = String(localized: "Reading folder…")
        let scanner = Task.detached(priority: .utility) {
            let report = try FilesFolderScanner.scan(folder: url, checkDuplicates: false)
            let previous = FolderCompressor.savedReceipts(for: report.files)
            let candidates = report.files.filter { FolderCompressor.kind(for: $0) != nil }
            return (previous, candidates, report.skippedCount)
        }
        work = Task {
            defer { work = nil; scanning = false; progress = nil }
            do {
                let (previous, candidates, skippedCount) = try await withTaskCancellationHandler {
                    try await scanner.value
                } onCancel: { scanner.cancel() }
                try Task.checkCancellation()
                let completed = receipts.filter { deletedOriginals.contains($0.original.id) }
                receipts = previous + completed
                let processed = Set(receipts.map(\.original.id))
                items = candidates.filter { !processed.contains($0.id) }
                if skippedCount > 0 {
                    error = String(localized: "Some files in this folder could not be read.")
                }
            } catch { show(error) }
        }
    }

    private func compressSelection() {
        guard !busy, let folder else { return }
        let batch = selectableItems.filter { selection.contains($0.id) }
        guard !batch.isEmpty else { return }
        let photos = ImageCompressionSettings(preset: settings.imagePreset, format: settings.imageFormat, keepLocation: settings.keepLocation)
        let videos = settings.videoPreset
        error = nil
        work = Task {
            defer { work = nil; progress = nil }
            var newCopies: [FolderCompressor.Receipt] = []
            for (index, item) in batch.enumerated() {
                guard !Task.isCancelled else { break }
                progress = String(localized: "Compressing \(index + 1) of \(batch.count)…")
                do {
                    if let receipt = try await FolderCompressor.compress(item, in: folder, photos: photos, videos: videos) {
                        receipts.append(receipt)
                        newCopies.append(receipt)
                        items.removeAll { $0.id == item.id }
                    } else {
                        statuses[item.id] = String(localized: "Original kept. Compression saved too little space or this file has features Tidy can’t preserve.")
                    }
                    selection.remove(item.id)
                } catch {
                    if Task.isCancelled { break }
                    statuses[item.id] = AppError.wrap(error).localizedDescription
                    selection.remove(item.id)
                }
            }
            if settings.offerDeleteOriginals, !Task.isCancelled, !newCopies.isEmpty {
                pendingRemoval = newCopies
            }
        }
    }

    private func remove(_ copies: [FolderCompressor.Receipt]) {
        guard !busy, let folder, !copies.isEmpty else { return }
        deleting = true
        error = nil
        work = Task {
            defer { deleting = false; progress = nil; work = nil }
            var outcome = FolderFileDeletion.Batch()
            for (index, receipt) in copies.enumerated() {
                guard !Task.isCancelled else { break }
                progress = String(localized: "Checking and deleting original \(index + 1) of \(copies.count)…")
                let worker = Task.detached(priority: .userInitiated) { try FolderCompressor.deleteOriginal(receipt, in: folder) }
                do {
                    try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
                    deletedOriginals.insert(receipt.original.id)
                } catch is CancellationError {
                    break
                } catch { outcome.record(error) }
            }
            if let firstFailure = outcome.firstFailure {
                error = String(localized: "\(outcome.failedCount) originals were kept. \(firstFailure)")
            }
        }
    }

    private func show(_ error: Error) {
        let wrapped = AppError.wrap(error)
        if wrapped != .cancelled && wrapped != .userCancelled { self.error = wrapped.localizedDescription }
    }
}
