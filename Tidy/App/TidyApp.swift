import SwiftUI

@main
struct TidyApp: App {
    @State private var settings = AppSettings()
    @State private var scanStore = ScanStore()
    @State private var metrics = MetricsMonitor()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(settings)
                .environment(scanStore)
                .environment(metrics)
                .tint(Theme.brandStart)
        }
    }
}

struct RootView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(ScanStore.self) private var scanStore
    @Environment(\.scenePhase) private var scenePhase
    @State private var selectedTab: Tab = .home
    @State private var compressionSegment: CompressHubView.Segment = .videos

    enum Tab: Hashable { case home, cleanup, compress, monitor, settings }

    var body: some View {
        TabView(selection: $selectedTab) {
            DashboardView(selectedTab: $selectedTab, compressionSegment: $compressionSegment)
                .tabItem { Label("Home", systemImage: "sparkles") }
                .tag(Tab.home)

            CleanupHubView()
                .tabItem { Label("Clean", systemImage: "wand.and.stars") }
                .tag(Tab.cleanup)

            CompressHubView(segment: $compressionSegment)
                .tabItem { Label("Compress", systemImage: "arrow.down.right.and.arrow.up.left") }
                .tag(Tab.compress)

            PerformanceView()
                .tabItem { Label("Monitor", systemImage: "gauge.with.dots.needle.67percent") }
                .tag(Tab.monitor)

            SettingsView()
                .tabItem { Label("Settings", systemImage: "gearshape") }
                .tag(Tab.settings)
        }
        .fullScreenCover(isPresented: Binding(
            get: { !settings.hasCompletedOnboarding },
            set: { if !$0 { settings.hasCompletedOnboarding = true } }
        )) {
            OnboardingView()
        }
        .task {
            await Task.detached(priority: .utility) { MediaScanner.removeLegacyArchive() }.value
        }
        .task(id: scenePhase) {
            if scenePhase == .active { scanStore.refreshAuthorization() }
        }
    }
}
