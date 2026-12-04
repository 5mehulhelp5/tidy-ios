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

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                controls
                if let error {
                    InfoBanner(systemImage: "exclamationmark.triangle", text: "\(error)", color: .orange)
                }
                if request != nil {
                    ProgressView(status).cardStyle()
                    Button("Cancel Scan", role: .cancel) { request = nil }
                        .buttonStyle(.bordered)
                } else if let report {
                    results(report)
                }
            }
            .padding()
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Clean Downloads in Files")
        .navigationBarTitleDisplayMode(.inline)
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
                          isDisabled: request != nil) { showPicker = true }
            if folder != nil && request == nil {
                Button("Scan Again", systemImage: "arrow.clockwise", action: start).buttonStyle(.bordered)
            }
        }
        .cardStyle()
    }

    @ViewBuilder private func results(_ report: FilesFolderReport) -> some View {
        InfoBanner(systemImage: "info.circle", text: "Review files here, then use Files to delete them. For iCloud Drive items, Remove Download can free local space while keeping the file in iCloud.")
        if report.skippedCount > 0 {
            InfoBanner(systemImage: "exclamationmark.triangle", text: "Some items could not be read or changed during the scan. Scan again to refresh.", color: .orange)
        }
        Picker("Results", selection: $copies) {
            Text("Largest Files").tag(false)
            Text("Exact Copies").tag(true)
        }
        .pickerStyle(.segmented)
        if copies {
            if report.duplicates.isEmpty {
                Text("No identical downloaded files found.").foregroundStyle(.secondary).cardStyle()
            }
            ForEach(report.duplicates.prefix(visibleCount), id: \.self) { group in
                VStack(alignment: .leading, spacing: 8) {
                    Text("\(group.count) identical files · \(ByteFormatter.string(group[0].bytes)) each").font(.headline)
                    ForEach(group) { file in fileRow(file) }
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

    private func fileRow(_ file: CleanupFile) -> some View {
        HStack(alignment: .center, spacing: 12) {
            IconBadge(systemImage: file.isCloudOnly ? "icloud.and.arrow.down" : "doc", color: Theme.brandStart, size: 34)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: file.path).font(.subheadline.weight(.semibold)).textSelection(.enabled)
                Text(ByteFormatter.string(file.bytes)).font(.caption).foregroundStyle(.secondary)
                if file.isCloudOnly { Text("In iCloud").font(.caption).foregroundStyle(.secondary) }
            }
            Spacer(minLength: 0)
            Button {
                preview = file
            } label: {
                Image(systemName: "eye").frame(minWidth: 34, minHeight: 36)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Preview \(file.url.lastPathComponent)")
        }
    }

    private func start() {
        error = nil
        report = nil
        status = String(localized: "Reading folder…")
        visibleCount = 50
        request = UUID()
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

private struct FolderFilePreview: View {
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
