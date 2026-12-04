import SwiftUI

struct SettingsView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(ScanStore.self) private var scanStore
    @Environment(\.openURL) private var openURL

    @State private var cacheBytes: Int64?
    @State private var isClearingCache = false
    @State private var showResetConfirmation = false
    @State private var toast: String?

    private let cacheService = AppCacheService()

    var body: some View {
        @Bindable var settings = settings
        NavigationStack {
            Form {
                Section {
                    Picker("Similar photo matching", selection: $settings.sensitivity) {
                        ForEach(SimilaritySensitivity.allCases) { Text($0.title).tag($0) }
                    }
                    Picker("Large video threshold", selection: $settings.largeVideoThresholdMB) {
                        ForEach([50, 100, 250, 500], id: \.self) { Text("\($0) MB").tag($0) }
                    }
                } header: {
                    Text("Smart Scan")
                } footer: {
                    Text("Strict finds only near-identical shots. Relaxed also groups photos taken a few minutes apart. Changes apply to the next scan.")
                }

                Section("Compression") {
                    Picker("Photo quality", selection: $settings.imagePreset) {
                        ForEach(ImageCompressionPreset.allCases) { Text($0.title).tag($0) }
                    }
                    Picker("Photo format", selection: $settings.imageFormat) {
                        ForEach(ImageOutputFormat.allCases) { Text($0.title).tag($0) }
                    }
                    Picker("Video quality", selection: $settings.videoPreset) {
                        ForEach(VideoCompressionPreset.allCases) { Text($0.title).tag($0) }
                    }
                    Toggle("Keep location data", isOn: $settings.keepLocation)
                    Toggle("Offer to delete originals", isOn: $settings.offerDeleteOriginals)
                }

                Section {
                    HStack {
                        Label("Tidy cache & temp files", systemImage: "externaldrive.badge.minus")
                        Spacer()
                        if let cacheBytes {
                            Text(ByteFormatter.string(cacheBytes)).foregroundStyle(.secondary).monospacedDigit()
                        } else {
                            ProgressView().controlSize(.small)
                        }
                    }
                    Button {
                        clearCache()
                    } label: {
                        HStack {
                            Text("Clear Tidy cache")
                            if isClearingCache { Spacer(); ProgressView().controlSize(.small) }
                        }
                    }
                    .disabled(isClearingCache)
                } header: {
                    Text("Storage")
                } footer: {
                    Text("This clears Tidy’s cache and temporary files.")
                }

                Section("iOS update storage") {
                    Text("iOS manages System Data and its own caches. In Settings → General → iPhone Storage, look for a downloaded iOS update. If one is listed, tap it and choose Delete Update to remove the downloaded installer.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Link("Apple’s update storage instructions", destination: URL(string: "https://support.apple.com/en-us/108905")!)
                }

                Section("General") {
                    Toggle("Haptic feedback", isOn: $settings.hapticsEnabled)
                    Button("Manage photo access") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                    }
                    Button("Show welcome screens again") {
                        settings.hasCompletedOnboarding = false
                    }
                    Button("Reset settings", role: .destructive) {
                        showResetConfirmation = true
                    }
                }

                Section("Privacy") {
                    Label {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("100% on-device").font(.subheadline.weight(.semibold))
                            Text("Tidy has no servers, accounts, analytics or ads. Photos never leave your iPhone.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: "lock.shield.fill").foregroundStyle(Theme.Category.photos)
                    }
                }

                Section {
                    LabeledContent("Version", value: appVersion)
                    LabeledContent("Photo access", value: accessDescription)
                } footer: {
                    Text("Made with care. Deleted items can be recovered from Photos › Recently Deleted for 30 days.")
                }
            }
            .navigationTitle("Settings")
            .task { cacheBytes = await cacheService.measure() }
            .overlay(alignment: .top) { ToastView(message: $toast) }
            .confirmationDialog("Reset all settings to their defaults?", isPresented: $showResetConfirmation, titleVisibility: .visible) {
                Button("Reset", role: .destructive) { settings.resetToDefaults() }
            }
        }
    }

    private var appVersion: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
        return "\(version) (\(build))"
    }

    private var accessDescription: String {
        switch scanStore.authorization {
        case .authorized: return String(localized: "Full access")
        case .limited: return String(localized: "Selected photos")
        case .denied, .restricted: return String(localized: "Not allowed")
        case .notDetermined: return String(localized: "Not asked yet")
        @unknown default: return String(localized: "Unknown")
        }
    }

    private func clearCache() {
        isClearingCache = true
        Task {
            let freed = await cacheService.clear()
            PhotoLibraryService.shared.imageManager.stopCachingImagesForAllAssets()
            cacheBytes = await cacheService.measure()
            isClearingCache = false
            toast = String(localized: "Cleared \(ByteFormatter.string(freed))")
        }
    }
}
