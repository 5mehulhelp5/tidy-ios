import SwiftUI

enum Theme {
    static let brandStart = Color(red: 0.35, green: 0.27, blue: 0.96)
    static let brandEnd = Color(red: 0.13, green: 0.78, blue: 0.93)

    static let brandGradient = LinearGradient(
        colors: [brandStart, brandEnd],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    static let buttonGradient = LinearGradient(
        colors: [brandStart, Color(red: 0.04, green: 0.41, blue: 0.52)],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    static let cornerRadius: CGFloat = 20
    static let smallCornerRadius: CGFloat = 12
    static let spacing: CGFloat = 16

    enum Category {
        static let duplicates = Color(red: 0.98, green: 0.45, blue: 0.35)
        static let similar = Color(red: 0.99, green: 0.69, blue: 0.20)
        static let screenshots = Color(red: 0.27, green: 0.62, blue: 0.98)
        static let videos = Color(red: 0.69, green: 0.36, blue: 0.96)
        static let photos = Color(red: 0.20, green: 0.78, blue: 0.55)
        static let cache = Color(red: 0.55, green: 0.58, blue: 0.66)
    }

    static func color(for grade: HealthScore.Grade) -> Color {
        switch grade {
        case .excellent: return Color(red: 0.20, green: 0.78, blue: 0.55)
        case .good: return Color(red: 0.27, green: 0.62, blue: 0.98)
        case .fair: return Color(red: 0.99, green: 0.69, blue: 0.20)
        case .poor: return Color(red: 0.98, green: 0.36, blue: 0.36)
        }
    }

    static func color(forUsage fraction: Double) -> Color {
        switch fraction {
        case ..<0.70: return Category.photos
        case 0.70..<0.88: return Category.similar
        default: return Category.duplicates
        }
    }
}

extension View {
    /// Rounded "card" surface that adapts to light and dark mode.
    func cardStyle(padding: CGFloat = Theme.spacing) -> some View {
        self
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous)
                    .fill(Color(.secondarySystemGroupedBackground))
            )
            .overlay(
                RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.05), lineWidth: 1)
            )
    }

    /// Light haptic tick, respecting the user's setting.
    func hapticFeedback<T: Equatable>(_ feedback: SensoryFeedback, trigger: T, enabled: Bool) -> some View {
        sensoryFeedback(feedback, trigger: trigger) { _, _ in enabled }
    }
}
