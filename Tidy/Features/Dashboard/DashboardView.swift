import SwiftUI

struct DashboardView: View {
    @Binding var selectedTab: RootView.Tab
    @Binding var compressionSegment: CompressHubView.Segment

    @Environment(AppSettings.self) private var settings
    @Environment(ScanStore.self) private var scanStore
    @Environment(MetricsMonitor.self) private var metrics

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: Theme.spacing) {
                    healthCard
                    NavigationLink(value: CleanupRoute.spacePlan) {
                        CategoryRow(title: "Free Up Space", subtitle: String(localized: "Build a cleanup plan for your storage goal"),
                                    systemImage: "internaldrive", color: Theme.brandStart)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("open-space-plan")
                    scanCard
                    if !scanStore.isScanning, let result = scanStore.result {
                        categoriesSection(result)
                    }
                    quickActions
                    deviceSection
                }
                .padding()
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Tidy")
            .navigationDestination(for: CleanupRoute.self) { route in
                CleanupDestination(route: route)
            }
            .refreshable { metrics.refresh() }
            .onAppear { metrics.subscribe() }
            .onDisappear { metrics.unsubscribe() }
        }
    }

    // MARK: Health

    private var healthCard: some View {
        let score = metrics.healthScore(reclaimableBytes: scanStore.reclaimableBytes)
        let color = Theme.color(for: score.grade)
        return HStack(spacing: 20) {
            RingGauge(progress: Double(score.value) / 100, lineWidth: 12) {
                VStack(spacing: 0) {
                    Text("\(score.value)")
                        .font(.system(size: 34, weight: .bold, design: .rounded))
                        .contentTransition(.numericText())
                    Text("score").font(.caption2).foregroundStyle(.secondary)
                }
            }
            .frame(width: 112, height: 112)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Phone health score \(score.value) out of 100")

            VStack(alignment: .leading, spacing: 8) {
                Text(score.grade.title)
                    .font(.title2.weight(.bold))
                    .foregroundStyle(color)
                Text(healthSummary(score))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .cardStyle()
    }

    private func healthSummary(_ score: HealthScore) -> String {
        if score.storagePoints < 30 {
            return String(localized: "Storage is getting full. Clearing space will help iOS run smoothly.")
        }
        if score.thermalPoints < 15 {
            return String(localized: "Your iPhone is warm, so iOS may slow it down until it cools.")
        }
        if score.clutterPoints < 10 {
            return String(localized: "You have reclaimable clutter. Review it in Clean.")
        }
        if scanStore.result == nil {
            return String(localized: "Run a Smart Scan to find space you can free up.")
        }
        return String(localized: "Everything looks healthy. Nice!")
    }

    // MARK: Scan

    @ViewBuilder private var scanCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            storageSummary
            Divider()
            if !scanStore.hasPhotoAccess {
                Text("Allow photo access so Tidy can look for duplicates and large files.")
                    .font(.subheadline).foregroundStyle(.secondary)
                PhotoAccessButton()
            } else if let progress = scanStore.progress {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(progress.message).font(.subheadline.weight(.medium))
                        Spacer()
                        Text(PercentFormatter.string(progress.fraction))
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    ProgressView(value: progress.fraction)
                    Button("Cancel scan", role: .cancel) { scanStore.cancelScan() }
                        .font(.footnote.weight(.semibold))
                }
            } else {
                if let result = scanStore.result {
                    HStack(alignment: .firstTextBaseline) {
                        Text(ByteFormatter.string(scanStore.reclaimableBytes))
                            .font(.title.weight(.bold))
                            .foregroundStyle(Theme.brandGradient)
                        Text("can be freed").foregroundStyle(.secondary)
                    }
                    Text("Scanned \(result.photoCount) photos and \(result.videoCount) videos · \(result.finishedAt.formatted(.relative(presentation: .named)))")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if case .failed(let message) = scanStore.state {
                    InfoBanner(systemImage: "exclamationmark.triangle.fill", text: "\(message)", color: .orange)
                }
                PrimaryButton(
                    title: scanStore.result == nil ? "Run Smart Scan" : "Scan Again",
                    systemImage: "sparkle.magnifyingglass"
                ) {
                    scanStore.startScan(settings: settings)
                }
            }
        }
        .cardStyle()
        .animation(.default, value: scanStore.isScanning)
    }

    private var storageSummary: some View {
        let storage = metrics.storage
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Storage", systemImage: "internaldrive").font(.headline)
                Spacer()
                Text("\(ByteFormatter.string(storage.availableBytes)) free")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.color(forUsage: storage.usedFraction))
            }
            UsageBar(fraction: storage.usedFraction, color: Theme.color(forUsage: storage.usedFraction))
            Text("\(ByteFormatter.string(storage.usedBytes)) of \(ByteFormatter.string(storage.totalBytes)) used")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    // MARK: Categories

    private func categoriesSection(_ result: ScanResult) -> some View {
        VStack(spacing: 10) {
            SectionHeader(title: "Clean up")
            NavigationLink(value: CleanupRoute.duplicates) {
                CategoryRow(
                    title: "Duplicates",
                    subtitle: String(localized: "\(result.duplicateRedundantCount) extra copies"),
                    systemImage: "square.on.square",
                    color: Theme.Category.duplicates,
                    trailing: ByteFormatter.string(result.duplicatesReclaimable)
                )
            }
            NavigationLink(value: CleanupRoute.similar) {
                CategoryRow(
                    title: "Similar Photos",
                    subtitle: String(localized: "\(result.similarRedundantCount) look-alike shots"),
                    systemImage: "photo.stack",
                    color: Theme.Category.similar,
                    trailing: ByteFormatter.string(result.similarReclaimable)
                )
            }
            NavigationLink(value: CleanupRoute.screenshots) {
                CategoryRow(
                    title: "Screenshots",
                    subtitle: String(localized: "\(result.screenshots.count) screenshots"),
                    systemImage: "camera.viewfinder",
                    color: Theme.Category.screenshots,
                    trailing: ByteFormatter.string(result.screenshotsBytes)
                )
            }
            NavigationLink(value: CleanupRoute.largeVideos) {
                CategoryRow(
                    title: "Large Videos",
                    subtitle: String(localized: "\(result.largeVideos.count) over \(settings.largeVideoThresholdMB) MB"),
                    systemImage: "film.stack",
                    color: Theme.Category.videos,
                    trailing: ByteFormatter.string(result.largeVideosBytes)
                )
            }
        }
        .buttonStyle(.plain)
    }

    // MARK: Quick actions

    private var quickActions: some View {
        VStack(spacing: 10) {
            SectionHeader(title: "Quick actions")
            HStack(spacing: 12) {
                quickAction("Compress Photos", systemImage: "photo", color: Theme.Category.photos) {
                    compressionSegment = .photos
                    selectedTab = .compress
                }
                quickAction("Compress Videos", systemImage: "video", color: Theme.Category.videos) {
                    compressionSegment = .videos
                    selectedTab = .compress
                }
                quickAction("Live Monitor", systemImage: "waveform.path.ecg", color: Theme.Category.screenshots) {
                    selectedTab = .monitor
                }
            }
        }
    }

    private func quickAction(_ title: LocalizedStringKey, systemImage: String, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 10) {
                IconBadge(systemImage: systemImage, color: color)
                Text(title)
                    .font(.footnote.weight(.semibold))
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity)
            .cardStyle(padding: 14)
        }
        .buttonStyle(PressableButtonStyle())
    }

    // MARK: Device

    private var deviceSection: some View {
        VStack(spacing: 10) {
            SectionHeader(title: "Right now")
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                StatTile(
                    title: "Memory in use",
                    value: metrics.memory.map { PercentFormatter.string($0.usedFraction) } ?? "–",
                    systemImage: "memorychip",
                    color: Theme.color(forUsage: metrics.memory?.usedFraction ?? 0),
                    caption: metrics.memory.map { "\(ByteFormatter.string($0.used)) / \(ByteFormatter.string($0.total))" }
                )
                StatTile(
                    title: "Temperature",
                    value: metrics.thermalState.title,
                    systemImage: "thermometer.medium",
                    color: metrics.thermalState == .nominal ? Theme.Category.photos : Theme.Category.duplicates
                )
                StatTile(
                    title: "Battery",
                    value: metrics.batteryLevel >= 0 ? PercentFormatter.string(Double(metrics.batteryLevel)) : "–",
                    systemImage: metrics.isLowPowerMode ? "battery.25" : "battery.100",
                    color: metrics.isLowPowerMode ? Theme.Category.similar : Theme.Category.photos,
                    caption: metrics.isLowPowerMode ? String(localized: "Low Power Mode on") : nil
                )
                StatTile(
                    title: "CPU load",
                    value: metrics.systemCPU.map { PercentFormatter.string($0) } ?? "–",
                    systemImage: "cpu",
                    color: Theme.Category.screenshots
                )
            }
        }
    }
}

/// Requests photo access, or deep-links to Settings when the user previously declined.
struct PhotoAccessButton: View {
    var startsScanOnGrant = true

    @Environment(ScanStore.self) private var scanStore
    @Environment(AppSettings.self) private var settings
    @Environment(\.openURL) private var openURL

    var body: some View {
        if scanStore.authorization == .notDetermined {
            PrimaryButton(title: "Allow Photo Access", systemImage: "photo.on.rectangle") {
                Task {
                    await scanStore.requestAccess()
                    if startsScanOnGrant && scanStore.hasPhotoAccess { scanStore.startScan(settings: settings) }
                }
            }
        } else {
            PrimaryButton(title: "Open Settings", systemImage: "gear") {
                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
            }
        }
    }
}
