import Charts
import SwiftUI

/// Live device monitor plus honest, actionable advice for keeping the iPhone fast.
struct PerformanceView: View {
    @Environment(MetricsMonitor.self) private var metrics
    @Environment(\.openURL) private var openURL
    @State private var showMemoryExplainer = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: Theme.spacing) {
                    memoryCard
                    cpuCard
                    statusGrid
                    tipsSection
                    explainerCard
                }
                .padding()
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Monitor")
            .onAppear { metrics.subscribe() }
            .onDisappear { metrics.unsubscribe() }
        }
    }

    // MARK: Memory

    private var memoryCard: some View {
        let memory = metrics.memory
        let used = memory?.usedFraction ?? 0
        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("Memory", systemImage: "memorychip").font(.headline)
                Spacer()
                pressureBadge
            }
            HStack(spacing: 20) {
                RingGauge(
                    progress: used,
                    lineWidth: 12,
                    gradient: AngularGradient(colors: [Theme.color(forUsage: used), Theme.color(forUsage: used).opacity(0.6)], center: .center)
                ) {
                    VStack(spacing: 0) {
                        Text(PercentFormatter.string(used))
                            .font(.system(size: 26, weight: .bold, design: .rounded))
                            .monospacedDigit()
                        Text("in use").font(.caption2).foregroundStyle(.secondary)
                    }
                }
                .frame(width: 104, height: 104)

                VStack(alignment: .leading, spacing: 6) {
                    if let memory {
                        memoryRow("Apps", memory.appMemory, color: Theme.brandStart)
                        memoryRow("System (wired)", memory.wired, color: Theme.Category.videos)
                        memoryRow("Compressed", memory.compressed, color: Theme.Category.similar)
                        memoryRow("Cached files", memory.cached, color: Theme.Category.cache)
                        memoryRow("Free", memory.free, color: Theme.Category.photos)
                    } else {
                        Text("Memory statistics are unavailable.").font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
            chart(values: metrics.history.map { ($0.date, $0.memoryUsedFraction) }, color: Theme.brandStart)
            if let process = metrics.process {
                Text("Tidy itself uses \(ByteFormatter.string(process.footprint)).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .cardStyle()
    }

    private func memoryRow(_ title: LocalizedStringKey, _ bytes: UInt64, color: Color) -> some View {
        HStack(spacing: 8) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(title).font(.caption).foregroundStyle(.secondary)
            Spacer(minLength: 4)
            Text(ByteFormatter.string(bytes)).font(.caption.weight(.semibold).monospacedDigit())
        }
    }

    private var pressureBadge: some View {
        let color: Color = switch metrics.pressure {
        case .normal: Theme.Category.photos
        case .warning: Theme.Category.similar
        case .critical: Theme.Category.duplicates
        }
        return Text(metrics.pressure.title)
            .font(.caption.weight(.bold))
            .foregroundStyle(color)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(color.opacity(0.15), in: Capsule())
            .accessibilityLabel("Memory pressure \(metrics.pressure.title)")
    }

    // MARK: CPU

    private var cpuCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Processor", systemImage: "cpu").font(.headline)
                Spacer()
                Text(metrics.systemCPU.map { PercentFormatter.string($0) } ?? "–")
                    .font(.title3.weight(.bold).monospacedDigit())
                    .contentTransition(.numericText())
            }
            chart(values: metrics.history.compactMap { sample in sample.systemCPU.map { (sample.date, $0) } }, color: Theme.Category.screenshots)
            Text("\(ProcessInfo.processInfo.activeProcessorCount) cores active · Tidy is using \(String(format: "%.0f", metrics.process?.cpuPercent ?? 0))% CPU")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .cardStyle()
    }

    private func chart(values: [(Date, Double)], color: Color) -> some View {
        let points = values.map { ChartPoint(date: $0.0, value: $0.1) }
        return Chart(points) { point in
            AreaMark(x: .value("Time", point.date), y: .value("Value", point.value))
                .foregroundStyle(color.opacity(0.15).gradient)
                .interpolationMethod(.monotone)
            LineMark(x: .value("Time", point.date), y: .value("Value", point.value))
                .foregroundStyle(color)
                .lineStyle(StrokeStyle(lineWidth: 2))
                .interpolationMethod(.monotone)
        }
        .chartYScale(domain: 0...1)
        .chartXAxis(.hidden)
        .chartYAxis {
            AxisMarks(values: [0, 0.5, 1]) { value in
                AxisGridLine()
                AxisValueLabel {
                    if let fraction = value.as(Double.self) { Text(PercentFormatter.string(fraction)) }
                }
            }
        }
        .frame(height: 90)
        .accessibilityLabel("Last minute history")
    }

    // MARK: Status

    private var statusGrid: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
            StatTile(
                title: "Temperature",
                value: metrics.thermalState.title,
                systemImage: "thermometer.medium",
                color: metrics.thermalState == .nominal ? Theme.Category.photos : Theme.Category.duplicates,
                caption: metrics.thermalState == .nominal ? String(localized: "Full speed") : String(localized: "iOS may slow down")
            )
            StatTile(
                title: "Low Power Mode",
                value: metrics.isLowPowerMode ? String(localized: "On") : String(localized: "Off"),
                systemImage: "bolt.batteryblock",
                color: metrics.isLowPowerMode ? Theme.Category.similar : Theme.Category.photos,
                caption: metrics.isLowPowerMode ? String(localized: "Limits CPU speed") : nil
            )
            StatTile(
                title: "Battery",
                value: metrics.batteryLevel >= 0 ? PercentFormatter.string(Double(metrics.batteryLevel)) : "–",
                systemImage: "battery.75",
                color: Theme.Category.photos,
                caption: batteryStateText
            )
            StatTile(
                title: "Free storage",
                value: ByteFormatter.string(metrics.storage.availableBytes),
                systemImage: "internaldrive",
                color: Theme.color(forUsage: metrics.storage.usedFraction),
                caption: PercentFormatter.string(metrics.storage.freeFraction) + " " + String(localized: "free")
            )
        }
    }

    private var batteryStateText: String? {
        switch metrics.batteryState {
        case .charging: return String(localized: "Charging")
        case .full: return String(localized: "Full")
        case .unplugged: return String(localized: "On battery")
        default: return nil
        }
    }

    // MARK: Tips

    private var tipsSection: some View {
        VStack(spacing: 10) {
            SectionHeader(title: "Speed-up checklist", subtitle: "Things that genuinely make an iPhone faster")
            ForEach(SpeedTip.all(storageFreeFraction: metrics.storage.freeFraction,
                                 lowPower: metrics.isLowPowerMode,
                                 thermal: metrics.thermalState)) { tip in
                tipRow(tip)
            }
            Button {
                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
            } label: {
                Label("Open Settings", systemImage: "gear")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
        }
    }

    private func tipRow(_ tip: SpeedTip) -> some View {
        HStack(alignment: .top, spacing: 14) {
            IconBadge(systemImage: tip.systemImage, color: tip.isUrgent ? Theme.Category.duplicates : Theme.brandStart, size: 38)
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(tip.title).font(.subheadline.weight(.semibold))
                    if tip.isUrgent {
                        Text("Recommended")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Theme.Category.duplicates, in: Capsule())
                    }
                }
                Text(tip.detail).font(.footnote).foregroundStyle(.secondary)
                if let path = tip.settingsPath {
                    Text(path).font(.caption.weight(.medium)).foregroundStyle(Theme.brandStart)
                }
            }
            Spacer(minLength: 0)
        }
        .cardStyle(padding: 14)
    }

    // MARK: Explainer

    private var explainerCard: some View {
        DisclosureGroup(isExpanded: $showMemoryExplainer) {
            Text("""
            iOS manages memory and CPU automatically. Unused memory is wasted memory, so iOS keeps recently used apps ready in RAM and frees it instantly when needed.

            Apps that promise to "free RAM" or "boost CPU" can only do it by forcing your other apps to close, which makes them reload slowly next time. That makes your phone slower, not faster, so Tidy doesn't do it.

            What really helps: enough free storage, an up-to-date iOS, a cool phone, a healthy battery and an occasional restart. Tidy shows all of these live on this screen.
            """)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .padding(.top, 8)
        } label: {
            Label("Why there’s no “RAM booster”", systemImage: "questionmark.circle")
                .font(.subheadline.weight(.semibold))
        }
        .cardStyle()
    }
}

private struct ChartPoint: Identifiable {
    let date: Date
    let value: Double
    var id: Date { date }
}

struct SpeedTip: Identifiable {
    let id: String
    let systemImage: String
    let title: String
    let detail: String
    let settingsPath: String?
    let isUrgent: Bool

    static func all(storageFreeFraction: Double, lowPower: Bool, thermal: ProcessInfo.ThermalState) -> [SpeedTip] {
        var tips: [SpeedTip] = [
            SpeedTip(
                id: "storage", systemImage: "internaldrive",
                title: String(localized: "Keep at least 10–15% storage free"),
                detail: String(localized: "When storage is nearly full, iOS spends time purging caches and apps launch slower. Use Clean and Compress to free space."),
                settingsPath: nil,
                isUrgent: storageFreeFraction < 0.12
            ),
            SpeedTip(
                id: "restart", systemImage: "arrow.clockwise.circle",
                title: String(localized: "Restart your iPhone weekly"),
                detail: String(localized: "A restart clears stuck background processes and memory leaks in other apps — the only safe way to truly “clear RAM”."),
                settingsPath: String(localized: "Settings › General › Shut Down"),
                isUrgent: false
            ),
            SpeedTip(
                id: "update", systemImage: "arrow.down.app",
                title: String(localized: "Install iOS updates"),
                detail: String(localized: "Updates include performance fixes and security patches."),
                settingsPath: String(localized: "Settings › General › Software Update"),
                isUrgent: false
            ),
            SpeedTip(
                id: "safari", systemImage: "safari",
                title: String(localized: "Clear Safari cache"),
                detail: String(localized: "Website data can grow to several gigabytes. iOS doesn’t let apps clear it for you."),
                settingsPath: String(localized: "Settings › Apps › Safari › Clear History and Website Data"),
                isUrgent: false
            ),
            SpeedTip(
                id: "offload", systemImage: "app.badge.checkmark",
                title: String(localized: "Offload unused apps"),
                detail: String(localized: "Removes apps you don’t use but keeps their data, so you can reinstall any time."),
                settingsPath: String(localized: "Settings › General › iPhone Storage"),
                isUrgent: storageFreeFraction < 0.12
            ),
            SpeedTip(
                id: "refresh", systemImage: "arrow.triangle.2.circlepath",
                title: String(localized: "Limit Background App Refresh"),
                detail: String(localized: "Turning it off for apps that don’t need it saves CPU and battery."),
                settingsPath: String(localized: "Settings › General › Background App Refresh"),
                isUrgent: false
            ),
            SpeedTip(
                id: "battery", systemImage: "battery.100.bolt",
                title: String(localized: "Check Battery Health"),
                detail: String(localized: "An aged battery can make iOS limit peak performance. A battery replacement restores full speed."),
                settingsPath: String(localized: "Settings › Battery › Battery Health"),
                isUrgent: false
            ),
            SpeedTip(
                id: "motion", systemImage: "circle.dotted.circle",
                title: String(localized: "Reduce Motion"),
                detail: String(localized: "Makes older iPhones feel snappier by simplifying animations."),
                settingsPath: String(localized: "Settings › Accessibility › Motion"),
                isUrgent: false
            ),
        ]
        if lowPower {
            tips.insert(SpeedTip(
                id: "lowpower", systemImage: "bolt.batteryblock",
                title: String(localized: "Low Power Mode is on"),
                detail: String(localized: "It saves battery by lowering CPU speed and pausing background tasks. Turn it off when you need full performance."),
                settingsPath: String(localized: "Settings › Battery"),
                isUrgent: true
            ), at: 0)
        }
        if thermal == .serious || thermal == .critical {
            tips.insert(SpeedTip(
                id: "thermal", systemImage: "thermometer.sun",
                title: String(localized: "Let your iPhone cool down"),
                detail: String(localized: "iOS is slowing the processor to protect it. Remove the case, stop charging and close games or the camera."),
                settingsPath: nil,
                isUrgent: true
            ), at: 0)
        }
        return tips.sorted { $0.isUrgent && !$1.isUrgent }
    }
}
