import SwiftUI
import UniformTypeIdentifiers

struct FolderCompressionView: View {
    @Environment(AppSettings.self) private var settings
    @State private var picker = false
    @State private var folder: URL?
    @State private var items: [CleanupFile] = []
    @State private var selection: Set<URL> = []
    @State private var receipts: [FolderCompressor.Receipt] = []
    @State private var statuses: [URL: String] = [:]
    @State private var trashed: Set<URL> = []
    @State private var work: Task<Void, Never>?
    @State private var progress: String?
    @State private var scanning = false
    @State private var deleting = false
    @State private var pendingRemoval: FolderCompressor.Receipt?
    @State private var preview: CleanupFile?
    @State private var error: String?

    private var busy: Bool { work != nil || deleting }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                controls
                if let progress {
                    ProgressView(progress).cardStyle()
                    Button("Cancel", role: .cancel) { work?.cancel() }.buttonStyle(.bordered)
                }
                if let error {
                    InfoBanner(systemImage: "exclamationmark.triangle", text: "\(error)", color: .orange)
                }
                if !receipts.isEmpty { copies }
                if items.isEmpty, folder != nil, !scanning, error == nil, receipts.isEmpty {
                    Text("No supported photos or videos found in this folder.").foregroundStyle(.secondary).cardStyle()
                }
                ForEach(items.filter { !trashed.contains($0.id) && statuses[$0.id] == nil }) { item in
                    Button {
                        if selection.contains(item.id) { selection.remove(item.id) } else { selection.insert(item.id) }
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: selection.contains(item.id) ? "checkmark.circle.fill" : "circle")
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
        .confirmationDialog("Move original to trash?", isPresented: Binding(
            get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } }
        ), titleVisibility: .visible, presenting: pendingRemoval) { receipt in
            Button("Move Original to Trash", role: .destructive) { remove(receipt) }
        } message: { receipt in
            Text("The compressed copy \(receipt.copy.url.lastPathComponent) stays in the folder. Removal from a synced folder can affect your other devices.")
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
        VStack(alignment: .leading, spacing: 10) {
            if let folder { Label(folder.lastPathComponent, systemImage: "folder").font(.headline) }
            Text("Choose a folder in Files and select photos or videos. Tidy saves smaller copies beside the originals using your compression settings.")
                .font(.subheadline).foregroundStyle(.secondary)
            PrimaryButton(title: folder == nil ? "Choose Folder" : "Choose Another Folder", systemImage: "folder",
                          isDisabled: busy) { picker = true }
            if let folder {
                Button("Scan Again", systemImage: "arrow.clockwise") { scan(folder, keepReceipts: true) }
                    .buttonStyle(.bordered).disabled(busy)
            }
        }
        .cardStyle()
    }

    private var copies: some View {
        Section("Compressed Copies") {
            ForEach(receipts, id: \.copy.id) { receipt in
                VStack(alignment: .leading, spacing: 8) {
                    fileLabel(receipt.copy)
                    Text("Original: \(receipt.original.path) · \(ByteFormatter.string(receipt.original.bytes))")
                        .font(.footnote).foregroundStyle(.secondary)
                    Button("Preview Compressed Copy", systemImage: "eye") { preview = receipt.copy }
                        .buttonStyle(.bordered)
                    if trashed.contains(receipt.original.id) {
                        Label("Original moved to trash", systemImage: "checkmark.circle").foregroundStyle(.green)
                    } else {
                        Button("Delete Original", role: .destructive) { pendingRemoval = receipt }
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
        if !keepReceipts { receipts = []; trashed = [] }
        scanning = true
        error = nil
        progress = String(localized: "Reading folder…")
        let scanner = Task.detached(priority: .utility) { try FilesFolderScanner.scan(folder: url, checkDuplicates: false) }
        work = Task {
            defer { work = nil; scanning = false; progress = nil }
            do {
                let report = try await withTaskCancellationHandler { try await scanner.value } onCancel: { scanner.cancel() }
                try Task.checkCancellation()
                let processed = Set(receipts.map(\.original.id))
                items = report.files.filter { FolderCompressor.kind(for: $0) != nil && !processed.contains($0.id) }
                if report.skippedCount > 0 {
                    error = String(localized: "Some files in this folder could not be read.")
                }
            } catch { show(error) }
        }
    }

    private func compressSelection() {
        guard !busy, let folder else { return }
        let batch = items.filter { selection.contains($0.id) }
        guard !batch.isEmpty else { return }
        let photos = ImageCompressionSettings(preset: settings.imagePreset, format: settings.imageFormat, keepLocation: settings.keepLocation)
        let videos = settings.videoPreset
        error = nil
        work = Task {
            defer { work = nil; progress = nil }
            for (index, item) in batch.enumerated() {
                guard !Task.isCancelled else { break }
                progress = String(localized: "Compressing \(index + 1) of \(batch.count)…")
                do {
                    if let receipt = try await FolderCompressor.compress(item, in: folder, photos: photos, videos: videos) {
                        receipts.append(receipt)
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
        }
    }

    private func remove(_ receipt: FolderCompressor.Receipt) {
        guard !busy, let folder else { return }
        deleting = true
        error = nil
        Task {
            defer { deleting = false }
            do {
                try await Task.detached(priority: .userInitiated) { try FolderCompressor.trashOriginal(receipt, in: folder) }.value
                trashed.insert(receipt.original.id)
            } catch { show(error) }
        }
    }

    private func show(_ error: Error) {
        let wrapped = AppError.wrap(error)
        if wrapped != .cancelled && wrapped != .userCancelled { self.error = wrapped.localizedDescription }
    }
}
