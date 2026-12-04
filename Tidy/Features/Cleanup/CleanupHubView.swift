import SwiftUI

enum CleanupRoute: Hashable {
    case duplicates, similar, screenshots, largeVideos, unusedApps, spacePlan, files
}

struct CleanupDestination: View {
    let route: CleanupRoute

    var body: some View {
        switch route {
        case .duplicates: GroupReviewView(kind: .duplicate)
        case .similar: GroupReviewView(kind: .similar)
        case .screenshots: AssetGridReviewView(category: .screenshots)
        case .largeVideos: AssetGridReviewView(category: .largeVideos)
        case .unusedApps: UnusedAppsView()
        case .spacePlan: SpacePlanView()
        case .files: FilesCleanupView()
        }
    }
}

struct CleanupHubView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(ScanStore.self) private var scanStore

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: Theme.spacing) {
                    NavigationLink(value: CleanupRoute.spacePlan) {
                        CategoryRow(title: "Free Up Space", subtitle: String(localized: "Build a cleanup plan for your storage goal"),
                                    systemImage: "internaldrive", color: Theme.brandStart)
                    }
                    .buttonStyle(.plain)
                    NavigationLink(value: CleanupRoute.files) {
                        CategoryRow(title: "Clean Downloads in Files", subtitle: String(localized: "Review large files and exact copies in a folder"),
                                    systemImage: "folder", color: Theme.Category.screenshots)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("open-files-cleanup")
                    NavigationLink(value: CleanupRoute.unusedApps) {
                        CategoryRow(
                            title: "Unused Apps",
                            subtitle: String(localized: "Review apps you haven’t opened in six months"),
                            systemImage: "clock.arrow.circlepath",
                            color: Theme.brandStart
                        )
                    }
                    .buttonStyle(.plain)

                    if case .failed(let message) = scanStore.state {
                        InfoBanner(systemImage: "exclamationmark.triangle.fill", text: "\(message)", color: .orange)
                    }
                    if !scanStore.hasPhotoAccess {
                        EmptyStateView(
                            systemImage: "photo.badge.exclamationmark",
                            title: "Photo access needed",
                            message: "Tidy needs access to your library to find duplicates, screenshots and large videos. Everything stays on your device."
                        )
                        PhotoAccessButton()
                    } else if let result = scanStore.result {
                        if let progress = scanStore.progress {
                            ProgressView(value: progress.fraction) { Text("Updating previous scan…") }
                                .cardStyle()
                            Button("Cancel update", role: .cancel) { scanStore.cancelScan() }
                        }
                        if scanStore.isLimitedAccess {
                            InfoBanner(
                                systemImage: "info.circle.fill",
                                text: "Tidy can only see the photos you selected. Allow full access in Settings to scan your whole library."
                            )
                        }
                        summary
                        categories(result)
                    } else if let progress = scanStore.progress {
                        scanningView(progress)
                    } else {
                        EmptyStateView(
                            systemImage: "sparkle.magnifyingglass",
                            title: "Find what’s taking up space",
                            message: "Smart Scan looks for duplicate photos, similar shots, screenshots and large videos. It runs entirely on your iPhone.",
                            actionTitle: "Run Smart Scan",
                            action: { scanStore.startScan(settings: settings) }
                        )
                    }
                }
                .padding()
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Clean")
            .navigationDestination(for: CleanupRoute.self) { CleanupDestination(route: $0) }
            .toolbar {
                if scanStore.result != nil && !scanStore.isScanning {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            scanStore.startScan(settings: settings)
                        } label: {
                            Label("Rescan", systemImage: "arrow.clockwise")
                        }
                    }
                }
            }
        }
    }

    private func scanningView(_ progress: ScanProgress) -> some View {
        VStack(spacing: 20) {
            RingGauge(progress: progress.fraction) {
                VStack(spacing: 2) {
                    Text(PercentFormatter.string(progress.fraction))
                        .font(.system(size: 36, weight: .bold, design: .rounded))
                        .monospacedDigit()
                    Text("scanning").font(.caption).foregroundStyle(.secondary)
                }
            }
            .frame(width: 180, height: 180)
            .padding(.top, 24)
            Text(progress.message)
                .font(.headline)
                .multilineTextAlignment(.center)
            Text("You can keep using your phone. Large libraries can take a few minutes.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("Cancel", role: .cancel) { scanStore.cancelScan() }
                .buttonStyle(.bordered)
        }
        .frame(maxWidth: .infinity)
        .cardStyle(padding: 24)
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Reclaimable space")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
            Text(ByteFormatter.string(scanStore.reclaimableBytes))
                .font(.system(size: 40, weight: .bold, design: .rounded))
                .foregroundStyle(Theme.brandGradient)
                .contentTransition(.numericText())
            Text("Deleted items stay in Recently Deleted for 30 days. Empty it in Photos to free the space immediately.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            if scanStore.showingSavedResults {
                Text("Saved results from the last scan").font(.footnote).foregroundStyle(.secondary)
            } else if let count = scanStore.result?.reanalyzedPhotoCount {
                Text("Photos reanalyzed in the last scan: \(count)").font(.footnote).foregroundStyle(.secondary)
            }
        }
        .cardStyle()
    }

    private func categories(_ result: ScanResult) -> some View {
        VStack(spacing: 10) {
            NavigationLink(value: CleanupRoute.duplicates) {
                CategoryRow(
                    title: "Duplicates",
                    subtitle: String(localized: "\(result.duplicates.count) groups · \(result.duplicateRedundantCount) extra copies"),
                    systemImage: "square.on.square",
                    color: Theme.Category.duplicates,
                    trailing: ByteFormatter.string(result.duplicatesReclaimable)
                )
            }
            NavigationLink(value: CleanupRoute.similar) {
                CategoryRow(
                    title: "Similar Photos",
                    subtitle: String(localized: "\(result.similar.count) groups · \(result.similarRedundantCount) look-alikes"),
                    systemImage: "photo.stack",
                    color: Theme.Category.similar,
                    trailing: ByteFormatter.string(result.similarReclaimable)
                )
            }
            NavigationLink(value: CleanupRoute.screenshots) {
                CategoryRow(
                    title: "Screenshots",
                    subtitle: String(localized: "\(result.screenshots.count) items"),
                    systemImage: "camera.viewfinder",
                    color: Theme.Category.screenshots,
                    trailing: ByteFormatter.string(result.screenshotsBytes)
                )
            }
            NavigationLink(value: CleanupRoute.largeVideos) {
                CategoryRow(
                    title: "Large Videos",
                    subtitle: String(localized: "\(result.largeVideos.count) videos"),
                    systemImage: "film.stack",
                    color: Theme.Category.videos,
                    trailing: ByteFormatter.string(result.largeVideosBytes)
                )
            }
        }
        .buttonStyle(.plain)
    }
}
