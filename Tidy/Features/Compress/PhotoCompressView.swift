import SwiftUI

struct PhotoCompressView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(ScanStore.self) private var scanStore
    @State private var loader = CandidateLoader()
    @State private var queue = CompressionQueue()
    @State private var selection: Set<String> = []
    @State private var showProgress = false

    private let columns = [GridItem(.adaptive(minimum: 104), spacing: 6)]

    private var imageSettings: ImageCompressionSettings {
        ImageCompressionSettings(preset: settings.imagePreset, format: settings.imageFormat, keepLocation: settings.keepLocation)
    }

    private var profile: CompressionProfile { CompressionProfile(imageSettings) }

    private var selectedItems: [MediaItem] {
        loader.items.filter { selection.contains($0.id) }
    }

    var body: some View {
        @Bindable var settings = settings
        let activeProfile = profile
        Group {
            if loader.isLoading && !loader.hasLoaded {
                ProgressView("Finding your largest photos…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(spacing: Theme.spacing) {
                        optionsCard(preset: $settings.imagePreset, format: $settings.imageFormat)
                        if !loader.isReady(for: activeProfile) {
                            ProgressView("Checking photos for these settings…").padding()
                        } else if loader.items.isEmpty {
                            EmptyStateView(
                                systemImage: "photo",
                                title: "Nothing to compress",
                                message: "Eligible photos over 1 MB appear here. You can try a different quality or format."
                            )
                        } else {
                            candidates
                        }
                    }
                    .padding(.horizontal)
                    .padding(.bottom, 100)
                }
                .refreshable { await loader.load(.photos, profile: activeProfile, force: true) }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if loader.isReady(for: activeProfile), !loader.items.isEmpty {
                ActionBar {
                    PrimaryButton(
                        title: selection.isEmpty ? "Select photos to compress" : "Compress \(selection.count) photos",
                        systemImage: "arrow.down.right.and.arrow.up.left",
                        isDisabled: selection.isEmpty
                    ) {
                        let batch = selectedItems
                        guard !batch.isEmpty else { return }
                        selection.removeAll()
                        queue.start(items: batch, mode: .photos(imageSettings), keepLocation: settings.keepLocation)
                        showProgress = true
                    }
                }
            }
        }
        .task(id: activeProfile) { await loader.load(.photos, profile: activeProfile) }
        .onChange(of: activeProfile) { selection.removeAll() }
        .onChange(of: loader.items.map(\.id)) { _, ids in selection.formIntersection(ids) }
        .sheet(isPresented: $showProgress, onDismiss: {
            selection.removeAll()
            loader.remove(ids: queue.evaluatedIDs)
            Task { await loader.load(.photos, profile: profile, force: true) }
        }) {
            CompressionProgressView(queue: queue, promptsForOriginalRemoval: true) { deleted in
                loader.remove(ids: deleted)
                scanStore.applyExternalDeletion(deleted)
            }
        }
    }

    @ViewBuilder private var candidates: some View {
        estimateCard
        if selectedItems.contains(where: \.isLivePhoto) {
            InfoBanner(
                systemImage: "livephoto",
                text: "Compressed Live Photos are saved as still photos. The motion part is not kept.",
                color: .orange
            )
        }
        LazyVGrid(columns: columns, spacing: 6) {
            ForEach(loader.items) { item in
                Button { toggle(item.id) } label: {
                    AssetThumbnailView(item: item, isSelected: selection.contains(item.id), showsSelection: true)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func optionsCard(preset: Binding<ImageCompressionPreset>, format: Binding<ImageOutputFormat>) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Quality").font(.headline)
            Picker("Quality", selection: preset) {
                ForEach(ImageCompressionPreset.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            Text(preset.wrappedValue.detail)
                .font(.footnote)
                .foregroundStyle(.secondary)
            Divider()
            HStack {
                Text("Format").font(.subheadline.weight(.medium))
                Spacer()
                Picker("Format", selection: format) {
                    ForEach(ImageOutputFormat.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .frame(width: 160)
            }
            Text(format.wrappedValue == .heic
                 ? "HEIC is about half the size of JPEG at the same quality."
                 : "JPEG works everywhere, including older Windows PCs.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .cardStyle()
    }

    private var estimateCard: some View {
        let original = selectedItems.reduce(Int64(0)) { $0 + $1.fileSize }
        let ratio = settings.imagePreset.estimatedRatio * (settings.imageFormat == .jpeg ? 1.6 : 1)
        let saved = Int64(Double(original) * max(0, 1 - ratio))
        return HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(selection.isEmpty ? "Tap photos to select them" : "Estimated savings")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Text(selection.isEmpty ? "–" : "~\(ByteFormatter.string(saved))")
                    .font(.title2.weight(.bold))
                    .foregroundStyle(Theme.brandGradient)
                    .contentTransition(.numericText())
            }
            Spacer()
            Menu {
                Button("Select over 5 MB") { selectOver(5_000_000) }
                Button("Select over 3 MB") { selectOver(3_000_000) }
                Button("Select all") { selection = Set(loader.items.map(\.id)) }
                Button("Deselect all") { selection.removeAll() }
            } label: {
                Label("Select", systemImage: "checklist")
            }
            .buttonStyle(.bordered)
        }
        .cardStyle()
    }

    private func toggle(_ id: String) {
        if selection.contains(id) { selection.remove(id) } else { selection.insert(id) }
    }

    private func selectOver(_ bytes: Int64) {
        selection = Set(loader.items.filter { $0.fileSize >= bytes }.map(\.id))
    }
}
