import SwiftUI

struct VideoCompressView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(ScanStore.self) private var scanStore
    @State private var loader = CandidateLoader()
    @State private var queue = CompressionQueue()
    @State private var selection: Set<String> = []
    @State private var showProgress = false

    private let compressor = VideoCompressor()

    private var profile: CompressionProfile {
        .video(preset: settings.videoPreset.rawValue, keepLocation: settings.keepLocation)
    }

    private var selectedItems: [MediaItem] {
        loader.items.filter { selection.contains($0.id) }
    }

    var body: some View {
        @Bindable var settings = settings
        let activeProfile = profile
        Group {
            if loader.isLoading && !loader.hasLoaded {
                ProgressView("Measuring your videos…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(spacing: Theme.spacing) {
                        presetCard(selection: $settings.videoPreset)
                        if !loader.isReady(for: activeProfile) {
                            ProgressView("Checking videos for these settings…").padding()
                        } else if loader.items.isEmpty {
                            EmptyStateView(
                                systemImage: "film",
                                title: "Nothing to compress",
                                message: "Eligible videos over 10 MB appear here. You can try a different quality."
                            )
                        } else {
                            estimateCard
                            LazyVStack(spacing: 8) {
                                ForEach(loader.items) { item in
                                    row(item)
                                }
                            }
                        }
                    }
                    .padding(.horizontal)
                    .padding(.bottom, 100)
                }
                .refreshable { await loader.load(.videos, profile: activeProfile, force: true) }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if loader.isReady(for: activeProfile), !loader.items.isEmpty {
                ActionBar {
                    PrimaryButton(
                        title: selection.isEmpty ? "Select videos to compress" : "Compress \(selection.count) videos",
                        systemImage: "arrow.down.right.and.arrow.up.left",
                        isDisabled: selection.isEmpty
                    ) {
                        let batch = selectedItems
                        guard !batch.isEmpty else { return }
                        selection.removeAll()
                        queue.start(items: batch, mode: .videos(settings.videoPreset), keepLocation: settings.keepLocation)
                        showProgress = true
                    }
                }
            }
        }
        .task(id: activeProfile) { await loader.load(.videos, profile: activeProfile) }
        .onChange(of: activeProfile) { selection.removeAll() }
        .onChange(of: loader.items.map(\.id)) { _, ids in selection.formIntersection(ids) }
        .sheet(isPresented: $showProgress, onDismiss: {
            selection.removeAll()
            loader.remove(ids: queue.evaluatedIDs)
            Task { await loader.load(.videos, profile: profile, force: true) }
        }) {
            CompressionProgressView(queue: queue) { deleted in
                loader.remove(ids: deleted)
                scanStore.applyExternalDeletion(deleted)
            }
        }
    }

    private func presetCard(selection preset: Binding<VideoCompressionPreset>) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Quality").font(.headline)
            Picker("Quality", selection: preset) {
                ForEach(VideoCompressionPreset.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            Text(preset.wrappedValue.detail)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .cardStyle()
    }

    private var estimateCard: some View {
        let original = selectedItems.reduce(Int64(0)) { $0 + $1.fileSize }
        let estimated = selectedItems.reduce(Int64(0)) { $0 + compressor.estimate(for: $1, preset: settings.videoPreset) }
        return HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(selection.isEmpty ? "Tap videos to select them" : "Estimated savings")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Text(selection.isEmpty ? "–" : ByteFormatter.string(max(0, original - estimated)))
                    .font(.title2.weight(.bold))
                    .foregroundStyle(Theme.brandGradient)
                    .contentTransition(.numericText())
            }
            Spacer()
            Button(selection.count == loader.items.count ? "Deselect all" : "Select all") {
                if selection.count == loader.items.count {
                    selection.removeAll()
                } else {
                    selection = Set(loader.items.map(\.id))
                }
            }
            .buttonStyle(.bordered)
        }
        .cardStyle()
    }

    private func row(_ item: MediaItem) -> some View {
        let isSelected = selection.contains(item.id)
        let estimate = compressor.estimate(for: item, preset: settings.videoPreset)
        return Button {
            if isSelected { selection.remove(item.id) } else { selection.insert(item.id) }
        } label: {
            HStack(spacing: 12) {
                AssetThumbnailView(item: item)
                    .frame(width: 68, height: 68)
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.creationDate?.formatted(date: .abbreviated, time: .omitted) ?? String(localized: "Unknown date"))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text("\(DurationFormatter.string(item.duration)) · \(item.resolutionLabel)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 4) {
                        Text(ByteFormatter.string(item.fileSize))
                        Image(systemName: "arrow.right")
                        Text("~\(ByteFormatter.string(estimate))").foregroundStyle(Theme.Category.photos)
                    }
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title2)
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary.opacity(0.5))
            }
            .cardStyle(padding: 10)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
