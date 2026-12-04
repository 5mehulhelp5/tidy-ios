import Foundation

enum ByteFormatter {
    private static let formatter: ByteCountFormatter = {
        let f = ByteCountFormatter()
        f.countStyle = .file
        f.allowedUnits = [.useKB, .useMB, .useGB, .useTB]
        f.isAdaptive = true
        return f
    }()

    private static let lock = NSLock()

    /// Thread-safe "1.2 GB" style formatting.
    static func string(_ bytes: Int64) -> String {
        lock.lock(); defer { lock.unlock() }
        return formatter.string(fromByteCount: max(0, bytes))
    }

    static func string(_ bytes: UInt64) -> String {
        string(Int64(clamping: bytes))
    }
}

enum DurationFormatter {
    /// "0:42", "12:05", "1:02:33"
    static func string(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let total = Int(seconds.rounded())
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0
            ? String(format: "%d:%02d:%02d", h, m, s)
            : String(format: "%d:%02d", m, s)
    }
}

enum PercentFormatter {
    static func string(_ fraction: Double, digits: Int = 0) -> String {
        guard fraction.isFinite else { return "–" }
        return fraction.formatted(.percent.precision(.fractionLength(digits)))
    }
}

extension Int64 {
    var formattedBytes: String { ByteFormatter.string(self) }
}

extension UInt64 {
    var formattedBytes: String { ByteFormatter.string(self) }
}
