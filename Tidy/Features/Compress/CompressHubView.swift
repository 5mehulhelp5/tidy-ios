import Photos
import SwiftUI

/// Loads compression candidates (largest first) off the main thread.
@MainActor
@Observable
final class CandidateLoader {
    enum Kind: Sendable { case photos, videos }

    private(set) var items: [MediaItem] = []
    private(set) var isLoading = false
    private(set) var hasLoaded = false

    @ObservationIgnored private let library = PhotoLibraryService.shared

    func load(_ kind: Kind, force: Bool = false) async {
        guard !isLoading, force || !hasLoaded else { return }
        isLoading = true
        defer { isLoading = false }
        let library = self.library
        let records = await CompressionHistory.shared.entries()
        let loaded: [MediaItem] = await Task.detached(priority: .utility) {
            let alreadyCompressed = Set(CompressionHistory.available(records, library: library).map { $0.0.id })
            let assets = library.fetchAssets(kind == .photos ? .image : .video, newestFirst: true)
            let minimum: Int64 = kind == .photos ? 1_000_000 : 10_000_000
            var result: [MediaItem] = []
            for asset in assets {
                if Task.isCancelled { break }
                if alreadyCompressed.contains(asset.localIdentifier) { continue }
                let resources = PHAssetResource.assetResources(for: asset)
                // Skip files Tidy already produced so they are not compressed twice.
                if resources.contains(where: { $0.originalFilename.contains("_tidy.") }) { continue }
                let size = library.fileSize(of: asset, resources: resources)
                if size >= minimum { result.append(MediaItem(asset: asset, fileSize: size)) }
            }
            return result.sorted { $0.fileSize > $1.fileSize }
        }.value
        items = loaded
        hasLoaded = true
    }

    func remove(ids: Set<String>) {
        items.removeAll { ids.contains($0.id) }
    }
}

struct CompressHubView: View {
    enum Segment: String, CaseIterable, Identifiable {
        case photos, videos
        var id: String { rawValue }
    }

    @Environment(ScanStore.self) private var scanStore
    @Binding var segment: Segment
    @State private var history = CompressionQueue()
    @State private var showHistory = false
    @State private var isLoadingHistory = false

    var body: some View {
        NavigationStack {
            Group {
                if scanStore.hasPhotoAccess {
                    VStack(spacing: 0) {
                        Picker("Media type", selection: $segment) {
                            Text("Videos").tag(Segment.videos)
                            Text("Photos").tag(Segment.photos)
                        }
                        .pickerStyle(.segmented)
                        .padding(.horizontal)
                        .padding(.vertical, 8)

                        switch segment {
                        case .videos: VideoCompressView()
                        case .photos: PhotoCompressView()
                        }
                    }
                } else {
                    VStack {
                        EmptyStateView(
                            systemImage: "photo.badge.exclamationmark",
                            title: "Photo access needed",
                            message: "Allow access so Tidy can compress your photos and videos."
                        )
                        PhotoAccessButton(startsScanOnGrant: false).padding(.horizontal)
                    }
                    .frame(maxHeight: .infinity)
                }
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Compress")
            .toolbar {
                if scanStore.hasPhotoAccess {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Results", systemImage: "clock.arrow.circlepath") { openHistory() }
                            .disabled(isLoadingHistory)
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink {
                        FolderCompressionView()
                    } label: {
                        Label("Compress Files", systemImage: "folder")
                    }
                    .accessibilityIdentifier("open-folder-compression")
                }
            }
        }
        .sheet(isPresented: $showHistory) {
            if history.jobs.isEmpty {
                NavigationStack {
                    ContentUnavailableView("No saved compression results", systemImage: "archivebox",
                                           description: Text("When Tidy saves a smaller copy, you can return here to review it and remove its original."))
                        .navigationTitle("Compression Results")
                        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Close") { showHistory = false } } }
                }
            } else {
                CompressionProgressView(queue: history) { scanStore.applyExternalDeletion($0) }
            }
        }
    }

    private func openHistory() {
        isLoadingHistory = true
        Task {
            await history.restoreSavedResults()
            isLoadingHistory = false
            showHistory = true
        }
    }
}
