import Foundation
import Observation

enum SimilaritySensitivity: String, CaseIterable, Identifiable, Codable {
    case strict, balanced, relaxed
    var id: String { rawValue }

    var title: String {
        switch self {
        case .strict: return String(localized: "Strict")
        case .balanced: return String(localized: "Balanced")
        case .relaxed: return String(localized: "Relaxed")
        }
    }

    /// Max Vision feature-print distance (revision 2, normalized vectors) to call two photos "similar".
    var featurePrintThreshold: Float {
        switch self {
        case .strict: return 0.28
        case .balanced: return 0.38
        case .relaxed: return 0.50
        }
    }

    /// Max dHash Hamming distance (out of 64 bits) used as a fallback similarity signal.
    var similarHashThreshold: Int {
        switch self {
        case .strict: return 6
        case .balanced: return 9
        case .relaxed: return 12
        }
    }

    /// Photos further apart in time than this are never compared for similarity.
    var timeWindow: TimeInterval {
        switch self {
        case .strict: return 60
        case .balanced: return 180
        case .relaxed: return 600
        }
    }
}

/// User preferences, persisted in `UserDefaults`. Observable so SwiftUI updates automatically.
@MainActor
@Observable
final class AppSettings {
    private let defaults: UserDefaults

    var sensitivity: SimilaritySensitivity { didSet { defaults.set(sensitivity.rawValue, forKey: Keys.sensitivity) } }
    var largeVideoThresholdMB: Int { didSet { defaults.set(largeVideoThresholdMB, forKey: Keys.largeVideo) } }
    var imagePreset: ImageCompressionPreset { didSet { defaults.set(imagePreset.rawValue, forKey: Keys.imagePreset) } }
    var imageFormat: ImageOutputFormat { didSet { defaults.set(imageFormat.rawValue, forKey: Keys.imageFormat) } }
    var videoPreset: VideoCompressionPreset { didSet { defaults.set(videoPreset.rawValue, forKey: Keys.videoPreset) } }
    var keepLocation: Bool { didSet { defaults.set(keepLocation, forKey: Keys.keepLocation) } }
    var offerDeleteOriginals: Bool { didSet { defaults.set(offerDeleteOriginals, forKey: Keys.offerDelete) } }
    var hapticsEnabled: Bool { didSet { defaults.set(hapticsEnabled, forKey: Keys.haptics) } }
    var hasCompletedOnboarding: Bool { didSet { defaults.set(hasCompletedOnboarding, forKey: Keys.onboarding) } }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        sensitivity = SimilaritySensitivity(rawValue: defaults.string(forKey: Keys.sensitivity) ?? "") ?? .balanced
        let threshold = defaults.integer(forKey: Keys.largeVideo)
        largeVideoThresholdMB = threshold > 0 ? threshold : 100
        imagePreset = ImageCompressionPreset(rawValue: defaults.string(forKey: Keys.imagePreset) ?? "") ?? .balanced
        imageFormat = ImageOutputFormat(rawValue: defaults.string(forKey: Keys.imageFormat) ?? "") ?? .heic
        videoPreset = VideoCompressionPreset(rawValue: defaults.string(forKey: Keys.videoPreset) ?? "") ?? .balanced
        keepLocation = defaults.object(forKey: Keys.keepLocation) as? Bool ?? true
        offerDeleteOriginals = defaults.object(forKey: Keys.offerDelete) as? Bool ?? true
        hapticsEnabled = defaults.object(forKey: Keys.haptics) as? Bool ?? true
        hasCompletedOnboarding = defaults.bool(forKey: Keys.onboarding)
    }

    var largeVideoThresholdBytes: Int64 { Int64(largeVideoThresholdMB) * 1_000_000 }

    func resetToDefaults() {
        sensitivity = .balanced
        largeVideoThresholdMB = 100
        imagePreset = .balanced
        imageFormat = .heic
        videoPreset = .balanced
        keepLocation = true
        offerDeleteOriginals = true
        hapticsEnabled = true
    }

    private enum Keys {
        static let sensitivity = "settings.sensitivity"
        static let largeVideo = "settings.largeVideoThresholdMB"
        static let imagePreset = "settings.imagePreset"
        static let imageFormat = "settings.imageFormat"
        static let videoPreset = "settings.videoPreset"
        static let keepLocation = "settings.keepLocation"
        static let offerDelete = "settings.offerDeleteOriginals"
        static let haptics = "settings.haptics"
        static let onboarding = "settings.hasCompletedOnboarding"
    }
}
