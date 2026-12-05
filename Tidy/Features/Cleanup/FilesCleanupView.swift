import QuickLook
import SwiftUI
import UniformTypeIdentifiers

struct FilesCleanupView: View {
    @State private var showPicker = false
    @State private var folder: URL?
    @State private var request: UUID?
    @State private var status = ""
    @State private var report: FilesFolderReport?
    @State private var error: String?
    @State private var preview: CleanupFile?
    @State private var copies = false
    @State private var visibleCount = 50
    @State private var selection: Set<URL> = []
    @State private var confirmDelete = false
    @State private var deletion: Task<Void, Never>?
    @State private var removalSummary: String?

    private var busy: Bool { request != nil || deletion != nil }

    private var targets: [FolderFileDeletion.Target] {
        guard let report else { return [] }
        if copies {
            return report.duplicates.flatMap { group in
                group.dropFirst().map { .init(file: $0, keeper: group.first) }
            }
        }
        return report.files.prefix(visibleCount).map { .init(file: $0) }
    }

    private var selected: [FolderFileDeletion.Target] { targets.filter { selection.contains($0.file.id) } }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                controls
                if let error {
                    InfoBanner(systemImage: "exclamationmark.triangle", text: "\(error)", color: .orange)
                }
                if deletion != nil {
                    ProgressView(status).cardStyle()
                    Button("Stop Deleting", role: .cancel) { deletion?.cancel() }.buttonStyle(.bordered)
                } else if request != nil {
                    ProgressView(status).cardStyle()
                    Button("Cancel Scan", role: .cancel) { request = nil }
                        .buttonStyle(.bordered)
                } else if let report {
                    if let removalSummary {
                        InfoBanner(systemImage: "checkmark.circle", text: "\(removalSummary)", color: .green)
                    }
                    results(report)
                }
            }
            .padding()
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Clean Downloads in Files")
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) {
            if !selection.isEmpty, !busy {
                let bytes = selected.reduce(Int64(0)) { $0 + $1.file.bytes }
                ActionBar {
                    DestructiveButton(title: String(localized: "Delete \(selected.count) Files · \(ByteFormatter.string(bytes))")) {
                        confirmDelete = true
                    }
                }
            }
        }
        .confirmationDialog("Permanently delete the selected files?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete \(selected.count) Selected Files", role: .destructive, action: deleteSelection)
            Button("Cancel", role: .cancel) {}
        } message: {
            if copies {
                Text("Tidy checks that an identical copy remains in each group. Deletions can sync to your other devices.")
            } else {
                Text("This deletes the selected files from the folder. Deletions can sync to your other devices.")
            }
        }
        .onChange(of: copies) {
            selection.removeAll()
            visibleCount = 50
        }
        .fileImporter(isPresented: $showPicker, allowedContentTypes: [.folder]) { result in
            switch result {
            case .success(let url):
                folder = url
                copies = false
                start()
            case .failure(let error):
                let wrapped = AppError.wrap(error)
                if wrapped != .userCancelled { self.error = wrapped.localizedDescription }
            }
        }
        .task(id: request) { await scan(id: request) }
        .sheet(item: $preview) { file in
            if let folder {
                NavigationStack {
                    FolderFilePreview(folder: folder, file: file)
                        .navigationTitle(file.url.lastPathComponent)
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("Close") { preview = nil }
                            }
                        }
                }
            }
        }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let folder {
                Label(folder.lastPathComponent, systemImage: "folder").font(.headline)
            }
            Text("Choose Downloads or another folder in Files to look for large files and identical copies in that folder.")
                .font(.subheadline).foregroundStyle(.secondary)
            PrimaryButton(title: folder == nil ? "Choose Folder" : "Choose Another Folder", systemImage: "folder",
                          isDisabled: busy) { showPicker = true }
            if folder != nil && !busy {
                Button("Scan Again", systemImage: "arrow.clockwise", action: start).buttonStyle(.bordered)
            }
        }
        .cardStyle()
    }

    @ViewBuilder private func results(_ report: FilesFolderReport) -> some View {
        if report.files.contains(where: \.isCloudOnly) {
            InfoBanner(systemImage: "info.circle", text: "Use Remove Download in Files to free local space while keeping an iCloud Drive file.")
        }
        if report.skippedCount > 0 {
            InfoBanner(systemImage: "exclamationmark.triangle", text: "Some items could not be read or changed during the scan. Scan again to refresh.", color: .orange)
        }
        Picker("Results", selection: $copies) {
            Text("Largest Files").tag(false)
            Text("Exact Copies").tag(true)
        }
        .pickerStyle(.segmented)
        let available = targets
        if !available.isEmpty {
            let selectAll = selection.count < available.count
            Button(selectAll ? (copies ? "Select All Extra Copies" : "Select All Listed") : "Deselect All",
                   systemImage: "checklist") {
                selection = selectAll ? Set(available.map(\.file.id)) : []
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .accessibilityIdentifier("select-all-cleanup-files")
        }
        if copies {
            if report.duplicates.isEmpty {
                Text("No identical downloaded files found.").foregroundStyle(.secondary).cardStyle()
            }
            ForEach(report.duplicates.prefix(visibleCount), id: \.self) { group in
                VStack(alignment: .leading, spacing: 8) {
                    Text("\(group.count) identical files · \(ByteFormatter.string(group[0].bytes)) each").font(.headline)
                    if let keeper = group.first { fileRow(keeper, keeper: true) }
                    ForEach(group.dropFirst()) { file in fileRow(file) }
                }
                .cardStyle()
            }
        } else {
            if report.files.isEmpty {
                Text("No files found in this folder.").foregroundStyle(.secondary).cardStyle()
            }
            ForEach(report.files.prefix(visibleCount)) { file in fileRow(file).cardStyle(padding: 10) }
        }
        if visibleCount < (copies ? report.duplicates.count : report.files.count) {
            Button("Show More") { visibleCount += 50 }.buttonStyle(.bordered)
        }
    }

    private func fileRow(_ file: CleanupFile, keeper: Bool = false) -> some View {
        HStack(alignment: .center, spacing: 12) {
            if keeper {
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.shield").foregroundStyle(Theme.brandStart).accessibilityHidden(true)
                    fileLabel(file, keeper: true)
                }
            } else {
                Button {
                    if selection.contains(file.id) { selection.remove(file.id) } else { selection.insert(file.id) }
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: selection.contains(file.id) ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(selection.contains(file.id) ? Theme.brandStart : .secondary)
                            .accessibilityHidden(true)
                        fileLabel(file, keeper: false)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selection.contains(file.id) ? .isSelected : [])
            }
            Spacer(minLength: 0)
            Button {
                preview = file
            } label: {
                Image(systemName: "eye").frame(minWidth: 44, minHeight: 44)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Preview \(file.url.lastPathComponent)")
        }
    }

    private func fileLabel(_ file: CleanupFile, keeper: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: file.path).font(.subheadline.weight(.semibold))
            Text(ByteFormatter.string(file.bytes)).font(.caption).foregroundStyle(.secondary)
            if keeper {
                Text("Keep this copy").font(.caption).foregroundStyle(.secondary)
            } else if file.isCloudOnly {
                Label("In iCloud", systemImage: "icloud").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func start() {
        guard deletion == nil else { return }
        error = nil
        removalSummary = nil
        selection.removeAll()
        report = nil
        status = String(localized: "Reading folder…")
        visibleCount = 50
        request = UUID()
    }

    private func deleteSelection() {
        guard !busy, let folder else { return }
        let batch = selected
        guard !batch.isEmpty else { return }
        error = nil
        removalSummary = nil
        status = String(localized: "Preparing selected files…")
        deletion = Task {
            defer { deletion = nil }
            var outcome = FolderFileDeletion.Batch()
            for (index, target) in batch.enumerated() {
                guard !Task.isCancelled else { break }
                status = String(localized: "Checking and deleting \(index + 1) of \(batch.count)…")
                let worker = Task.detached(priority: .userInitiated) { try FolderFileDeletion.delete(target, in: folder) }
                do {
                    try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
                    outcome.removed.insert(target.file.id)
                } catch is CancellationError {
                    break
                } catch { outcome.record(error) }
            }
            report = report?.removing(outcome.removed)
            selection.formIntersection(targets.map(\.file.id))
            if !outcome.removed.isEmpty {
                removalSummary = String(localized: "Deleted \(outcome.removed.count) files.")
            }
            if let firstFailure = outcome.firstFailure {
                error = String(localized: "\(outcome.failedCount) files were kept. \(firstFailure)")
            }
        }
    }

    private func scan(id: UUID?) async {
        guard let id, let folder else { return }
        let worker = Task.detached(priority: .utility) {
            try FilesFolderScanner.scan(folder: folder) { message in
                Task { @MainActor in if request == id { status = message } }
            }
        }
        do {
            let result = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
            guard request == id, !Task.isCancelled else { return }
            report = result
            request = nil
        } catch {
            guard request == id, !Task.isCancelled else { return }
            self.error = AppError.wrap(error).localizedDescription
            request = nil
        }
    }
}

struct FolderFilePreview: View {
    let folder: URL
    let file: CleanupFile
    @State private var access: Bool?

    var body: some View {
        Group {
            if access == true {
                QuickLookFile(url: file.url)
            } else if access == false {
                ContentUnavailableView("File unavailable", systemImage: "doc.badge.ellipsis",
                                       description: Text("Open this file directly in Files or scan the folder again."))
            } else {
                ProgressView()
            }
        }
        .onAppear {
            guard access == nil else { return }
            access = folder.startAccessingSecurityScopedResource()
        }
        .onDisappear {
            if access == true { folder.stopAccessingSecurityScopedResource() }
            access = nil
        }
    }
}

private struct QuickLookFile: UIViewControllerRepresentable {
    let url: URL

    func makeCoordinator() -> Coordinator { Coordinator(url: url) }

    func makeUIViewController(context: Context) -> QLPreviewController {
        let controller = QLPreviewController()
        controller.dataSource = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: QLPreviewController, context: Context) {}

    final class Coordinator: NSObject, QLPreviewControllerDataSource {
        private let url: URL
        init(url: URL) { self.url = url }
        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> any QLPreviewItem { url as NSURL }
    }
}
