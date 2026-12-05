import PhotosUI
import SwiftUI

struct UnusedAppsView: View {
    @State private var screenshots: [PhotosPickerItem] = []
    @State private var review: AppUsageReview?
    @State private var progress = 0
    @State private var unreadableScreenshots = 0

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Theme.spacing) {
                importCard
                if !screenshots.isEmpty {
                    ProgressView(value: Double(progress), total: Double(screenshots.count)) {
                        Text("Reading screenshots…")
                    }
                    .cardStyle()
                } else if let review {
                    results(review)
                }
                offloadCard
            }
            .padding()
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Unused Apps")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: screenshots) { await importScreenshots(screenshots) }
    }

    private var importCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Six months of inactivity", systemImage: "clock.arrow.circlepath")
                .font(.headline)
            Text("In Settings → General → iPhone Storage, sort by Last Used Date and take screenshots of the app list. Include the dates shown under each name. Import recent screenshots in English.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            PhotosPicker(selection: $screenshots, matching: .screenshots, preferredItemEncoding: .current) {
                Label("Import Screenshots", systemImage: "photo.on.rectangle")
                    .frame(maxWidth: .infinity, minHeight: 36)
            }
            .buttonStyle(.borderedProminent)
            .tint(Theme.brandStart)
            .disabled(!screenshots.isEmpty)
            Text("Tidy reads only the screenshots you select, on your iPhone.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .cardStyle()
    }

    @ViewBuilder private func results(_ review: AppUsageReview) -> some View {
        if review.recognizedCount == 0 {
            InfoBanner(
                systemImage: "exclamationmark.triangle",
                text: "No app usage dates could be read. Try full-screen iPhone Storage screenshots with Last Used or Never Used visible.",
                color: .orange
            )
        } else {
            SectionHeader(title: "Apps to review", subtitle: "Last used on or before \(review.cutoff.formatted(date: .abbreviated, time: .omitted)), or never used")
            if unreadableScreenshots > 0 {
                InfoBanner(systemImage: "exclamationmark.triangle", text: "Some screenshots had no readable app usage dates.", color: .orange)
            }
            if review.candidates.isEmpty {
                Text("No matching apps in the screenshots you imported.")
                    .foregroundStyle(.secondary)
                    .cardStyle()
            }
            ForEach(review.candidates) { entry in
                HStack(spacing: 12) {
                    IconBadge(systemImage: "app", color: Theme.brandStart, size: 36)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: entry.name).font(.body.weight(.semibold)).textSelection(.enabled)
                        Group {
                            if let date = entry.lastUsed {
                                Text("Last used \(date.formatted(date: .abbreviated, time: .omitted))")
                            } else {
                                Text("Never used")
                            }
                        }
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    }
                }
                .cardStyle(padding: 12)
                .accessibilityElement(children: .combine)
            }
        }
    }

    private var offloadCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Offload an app", systemImage: "arrow.down.app").font(.headline)
            Text("In Settings → General → iPhone Storage, tap the app and then tap Offload App if available. Offloading keeps its documents and data.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .cardStyle()
    }

    private func importScreenshots(_ selection: [PhotosPickerItem]) async {
        guard !selection.isEmpty else { return }
        let reference = Date.now
        var entries: [AppUsageEntry] = []
        var unreadable = 0
        progress = 0

        for item in selection {
            guard !Task.isCancelled else { return }
            do {
                let data = try await item.loadTransferable(type: Data.self)
                let apps: [AppUsageEntry] = if let data {
                    try await StorageScreenshotReader.read(data, reference: reference)
                } else {
                    []
                }
                if apps.isEmpty { unreadable += 1 }
                entries.append(contentsOf: apps)
            } catch {
                if Task.isCancelled { return }
                unreadable += 1
            }
            progress += 1
        }

        guard !Task.isCancelled else { return }
        review = AppUsageReview(entries: entries, reference: reference)
        unreadableScreenshots = unreadable
        screenshots = []
    }
}
