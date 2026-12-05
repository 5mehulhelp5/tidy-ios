import Photos
import SwiftUI

struct SpacePlanView: View {
    @Environment(ScanStore.self) private var scanStore
    @Environment(AppSettings.self) private var settings

    @State private var goal = 2
    @State private var customGoal = ""
    @State private var protectFavorites = true
    @State private var compressVideos = true
    @State private var candidates: [SpacePlan.Candidate] = []
    @State private var builtInput: PlanInput?
    @State private var selection: Set<String> = []
    @State private var compressionRevision = 0
    @State private var queue = CompressionQueue()
    @State private var showCompression = false
    @State private var confirmDelete = false
    @State private var isDeleting = false
    @State private var error: String?

    private struct PlanInput: Equatable {
        let date: Date?
        let revision: Int
        let target: Int64
        let protectFavorites: Bool
        let compressVideos: Bool
        let preset: VideoCompressionPreset
        let keepLocation: Bool
        let compressionRevision: Int
    }

    private var target: Int64 {
        guard goal == 0 else { return Int64(goal) * 1_000_000_000 }
        let normalized = customGoal.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: Locale.current.decimalSeparator ?? ".", with: ".")
        guard let amount = Double(normalized), amount.isFinite, (0.01...10_000).contains(amount) else { return 0 }
        return Int64(amount * 1_000_000_000)
    }

    private var input: PlanInput {
        PlanInput(date: scanStore.result?.finishedAt, revision: scanStore.resultRevision, target: target,
                  protectFavorites: protectFavorites, compressVideos: compressVideos, preset: settings.videoPreset,
                  keepLocation: settings.keepLocation, compressionRevision: compressionRevision)
    }

    private var canApply: Bool {
        builtInput == input && !scanStore.isScanning && !isDeleting
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Theme.spacing) {
                if let progress = scanStore.progress {
                    ProgressView(value: progress.fraction) { Text(progress.message) }.cardStyle()
                    Button("Cancel Scan", role: .cancel) { scanStore.cancelScan() }
                }
                if case .failed(let message) = scanStore.state {
                    InfoBanner(systemImage: "exclamationmark.triangle", text: "\(message)", color: .orange)
                }
                if !scanStore.hasPhotoAccess {
                    PhotoAccessButton()
                } else if !scanStore.isScanning, scanStore.result == nil {
                    scanButton
                } else if !scanStore.isScanning {
                    goalCard
                    if scanStore.isLimitedAccess {
                        InfoBanner(systemImage: "info.circle", text: "This plan covers the photos and videos you allowed Tidy to see.")
                    }
                    if target > 0 { planResults }
                }
            }
            .padding()
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Free Up Space")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: input) { await updatePlan(input) }
        .confirmationDialog("Move selected items to Recently Deleted?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete Selected", role: .destructive) { removeSelection() }
        } message: {
            Text("If you use iCloud Photos, this also removes them from other devices using that library.")
        }
        .alert("Couldn’t apply the plan", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(error ?? "")
        }
        .sheet(isPresented: $showCompression, onDismiss: {
            compressionRevision &+= 1
            selection.subtract(queue.evaluatedIDs)
        }) {
            CompressionProgressView(queue: queue) { ids in
                let bytes = queue.jobs.filter { ids.contains($0.id) }.reduce(Int64(0)) { $0 + $1.item.fileSize }
                scanStore.applyExternalDeletion(ids, movedBytes: bytes)
            }
        }
    }

    private var scanButton: some View {
        PrimaryButton(title: "Run Smart Scan", systemImage: "sparkle.magnifyingglass", isDisabled: scanStore.isScanning) {
            scanStore.startScan(settings: settings)
        }
    }

    private var goalCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Storage goal").font(.headline)
            Picker("Storage goal", selection: $goal) {
                Text("1 GB").tag(1)
                Text("2 GB").tag(2)
                Text("5 GB").tag(5)
                Text("Custom").tag(0)
            }
            .pickerStyle(.segmented)
            if goal == 0 {
                TextField("Amount in GB", text: $customGoal)
                    .keyboardType(.decimalPad)
                    .textFieldStyle(.roundedBorder)
                if !customGoal.isEmpty && target == 0 {
                    Text("Enter a value from 0.01 to 10,000 GB.").font(.footnote).foregroundStyle(.secondary)
                }
            }
            Toggle("Protect favorites", isOn: $protectFavorites)
            Toggle("Suggest compressing large videos", isOn: $compressVideos)
            if !compressVideos {
                Text("Large videos appear as removal suggestions for you to review.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .cardStyle()
    }

    private var planResults: some View {
        let bytes = candidates.reduce(Int64(0)) { $0 + $1.estimate.bytes }
        let selected = candidates.filter { selection.contains($0.id) }
        let videos = selected.filter { $0.estimate.action == .compressVideo }
        let removals = selected.count - videos.count
        return Group {
            VStack(alignment: .leading, spacing: 8) {
                Text("\(ByteFormatter.string(bytes)) estimated toward \(ByteFormatter.string(target))").font(.headline)
                Text("iPhone storage recovered can differ, especially when iCloud Photos already keeps smaller copies on this device.")
                    .font(.footnote).foregroundStyle(.secondary)
                if scanStore.movedToRecentlyDeletedBytes > 0 {
                    Text("Moved to Recently Deleted this session: \(ByteFormatter.string(scanStore.movedToRecentlyDeletedBytes)) in file sizes.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if bytes < target {
                    Text("These suggestions are below your goal. Try a smaller target or review more large videos in Clean.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .cardStyle()
            if videos.count > 0 {
                PrimaryButton(title: "Compress \(videos.count) Videos", systemImage: "arrow.down.right.and.arrow.up.left", isDisabled: !canApply) {
                    startCompression(videos.map(\.item))
                }
            }
            if removals > 0 {
                Button(role: .destructive) { confirmDelete = true } label: {
                    Label("Review Removal of \(removals) Items", systemImage: "trash")
                }
                    .buttonStyle(.bordered)
                    .disabled(!canApply)
            }
            ForEach(candidates) { candidate in
                candidateRow(candidate)
            }
        }
    }

    private func candidateRow(_ candidate: SpacePlan.Candidate) -> some View {
        let selected = selection.contains(candidate.id)
        return HStack(spacing: 10) {
            Button {
                if selected { selection.remove(candidate.id) } else { selection.insert(candidate.id) }
            } label: {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.title2)
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(selected ? "Deselect" : "Select")
            .accessibilityHint(Text(actionTitle(candidate.estimate.action)))
            NavigationLink {
                MediaPlaybackView(item: candidate.item)
                    .padding()
                    .navigationTitle(actionTitle(candidate.estimate.action))
                    .navigationBarTitleDisplayMode(.inline)
            } label: {
                HStack {
                    AssetThumbnailView(item: candidate.item).frame(width: 48, height: 48)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(actionTitle(candidate.estimate.action)).font(.subheadline.weight(.semibold))
                        Text("About \(ByteFormatter.string(candidate.estimate.bytes))")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .cardStyle(padding: 8)
    }

    private func actionTitle(_ action: SpacePlan.Action) -> LocalizedStringKey {
        switch action {
        case .removeDuplicate: "Review duplicate photo"
        case .removeScreenshot: "Review old screenshot"
        case .compressVideo: "Compress large video"
        case .removeVideo: "Review large video"
        }
    }

    private func updatePlan(_ input: PlanInput) async {
        if builtInput?.compressVideos != input.compressVideos || builtInput?.protectFavorites != input.protectFavorites {
            selection.removeAll()
        }
        candidates = []
        guard let result = scanStore.result else { selection = []; return }
        let filter = input.compressVideos ? await CompressionHistory.shared.filter(library: .shared) : nil
        let profile = CompressionProfile.video(preset: input.preset.rawValue, keepLocation: input.keepLocation)
        guard !Task.isCancelled else { return }
        let updated = await Task.detached(priority: .utility) {
            SpacePlan.candidates(from: result, target: input.target, protectFavorites: input.protectFavorites,
                                 compressVideos: input.compressVideos, preset: input.preset, profile: profile, filter: filter)
        }.value
        guard !Task.isCancelled, self.input == input else { return }
        candidates = updated
        builtInput = input
        selection.formIntersection(updated.map(\.id))
    }

    // Refresh asset metadata before acting so a new favorite still gets protected.
    private func validatedItems(_ items: [MediaItem]) async -> [MediaItem] {
        let sizes = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0.fileSize) })
        let protect = protectFavorites
        return await Task.detached(priority: .userInitiated) {
            PhotoLibraryService.shared.assets(withIDs: Array(sizes.keys)).compactMap { asset in
                guard !asset.isHidden, !protect || !asset.isFavorite else { return nil }
                return MediaItem(asset: asset, fileSize: sizes[asset.localIdentifier] ?? 0)
            }
        }.value
    }

    private func removeSelection() {
        guard canApply else { return }
        let selected = candidates.filter { selection.contains($0.id) && $0.estimate.action != .compressVideo }.map(\.item)
        isDeleting = true
        Task {
            defer { isDeleting = false }
            let approved = await validatedItems(selected)
            guard approved.count == selected.count, !approved.isEmpty, !scanStore.isScanning else {
                error = String(localized: "The library changed. Review the latest suggestions before deleting.")
                return
            }
            do {
                let ids = Set(approved.map(\.id))
                try await scanStore.delete(ids: ids)
                selection.subtract(ids)
            } catch {
                let wrapped = AppError.wrap(error)
                if wrapped != .userCancelled { self.error = wrapped.localizedDescription }
            }
        }
    }

    private func startCompression(_ items: [MediaItem]) {
        guard canApply else { return }
        isDeleting = true
        Task {
            defer { isDeleting = false }
            let approved = await validatedItems(items)
            guard approved.count == items.count, !approved.isEmpty, !scanStore.isScanning else {
                error = String(localized: "The library changed. Review the latest suggestions before compressing.")
                return
            }
            queue.start(items: approved, mode: .videos(settings.videoPreset), keepLocation: settings.keepLocation)
            showCompression = true
        }
    }
}
