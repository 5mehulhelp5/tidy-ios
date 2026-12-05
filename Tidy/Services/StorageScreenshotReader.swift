import Foundation
import Vision

struct AppUsageEntry: Identifiable, Sendable {
    let name: String
    /// A nil date represents an explicit “Never Used” label.
    let lastUsed: Date?

    var id: String { name.lowercased() }
}

struct AppUsageReview: Sendable {
    let cutoff: Date
    let recognizedCount: Int
    let candidates: [AppUsageEntry]

    init(entries: [AppUsageEntry], reference: Date = .now, calendar: Calendar = .current) {
        let today = calendar.startOfDay(for: reference)
        let cutoff = calendar.date(byAdding: .month, value: -6, to: today) ?? today
        self.cutoff = cutoff

        // Overlapping screenshots can show an app twice. Prefer its latest known use.
        let latest = Dictionary(entries.map { ($0.id, $0) }, uniquingKeysWith: { first, second in
            (second.lastUsed ?? .distantPast) > (first.lastUsed ?? .distantPast) ? second : first
        })
        recognizedCount = latest.count
        candidates = latest.values.filter { ($0.lastUsed ?? .distantPast) <= cutoff }.sorted { first, second in
            let firstDate = first.lastUsed ?? .distantPast
            let secondDate = second.lastUsed ?? .distantPast
            if firstDate == secondDate { return first.name.localizedStandardCompare(second.name) == .orderedAscending }
            return firstDate < secondDate
        }
    }
}

enum StorageScreenshotReader {
    struct Line {
        let text: String
        let bounds: CGRect
    }

    static func read(_ data: Data, reference: Date) async throws -> [AppUsageEntry] {
        try Task.checkCancellation()
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        // Preserve app names and numeric dates as printed by Settings.
        request.usesLanguageCorrection = false
        try VNImageRequestHandler(data: data).perform([request])
        try Task.checkCancellation()

        let lines = (request.results ?? []).flatMap { observation -> [Line] in
            guard let candidate = observation.topCandidates(1).first else { return [] }
            let parts = candidate.string.split(whereSeparator: \.isNewline)
            if parts.count <= 1 { return [Line(text: candidate.string, bounds: observation.boundingBox)] }
            return parts.compactMap { part in
                guard let box = try? candidate.boundingBox(for: part.startIndex..<part.endIndex) else { return nil }
                return Line(text: String(part), bounds: box.boundingBox)
            }
        }
        return entries(from: lines, reference: reference)
    }

    static func entries(
        from lines: [Line], reference: Date, calendar: Calendar = .current, locale: Locale = .current
    ) -> [AppUsageEntry] {
        let today = calendar.startOfDay(for: reference)
        let formatter = DateFormatter()
        formatter.isLenient = false

        return lines.compactMap { label in
            guard var value = usageValue(in: label.text) else { return nil }
            if value.isEmpty {
                value = lines.filter {
                    let gap = $0.bounds.minX - label.bounds.maxX
                    return gap >= -0.002 && gap <= 0.05
                        && abs($0.bounds.midY - label.bounds.midY) < label.bounds.height / 2
                }.min { $0.bounds.minX < $1.bounds.minX }?.text ?? ""
            }
            value = value.trimmingCharacters(in: .whitespacesAndNewlines)

            let lastUsed: Date?
            switch value.lowercased() {
            case "never", "never used": lastUsed = nil
            case "today": lastUsed = today
            case "yesterday": lastUsed = calendar.date(byAdding: .day, value: -1, to: today) ?? today
            default:
                guard let date = parseDate(value, using: formatter, calendar: calendar, locale: locale),
                      calendar.startOfDay(for: date) <= today else { return nil }
                lastUsed = calendar.startOfDay(for: date)
            }

            // Vision's y axis starts at the bottom. The app name sits on the line above the date.
            let maxGap = min(0.07, max(0.03, label.bounds.height * 3))
            guard let title = lines.filter({ line in
                let gap = line.bounds.midY - label.bounds.midY
                return gap > label.bounds.height / 2 && gap <= maxGap
                    && abs(line.bounds.minX - label.bounds.minX) <= 0.04
            }).min(by: { $0.bounds.midY < $1.bounds.midY }) else { return nil }

            let name = title.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, usageValue(in: name) == nil,
                  name.caseInsensitiveCompare("iPhone Storage") != .orderedSame else { return nil }
            return AppUsageEntry(name: name, lastUsed: lastUsed)
        }
    }

    private static func usageValue(in text: String) -> String? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = text.lowercased()
        if lower == "never used" { return text }
        if lower == "last used" { return "" }
        guard lower.hasPrefix("last used:") || lower.hasPrefix("last used ") else { return nil }
        return String(text.dropFirst("last used".count)).trimmingCharacters(in: CharacterSet(charactersIn: ": "))
    }

    private static func parseDate(_ value: String, using formatter: DateFormatter, calendar: Calendar, locale: Locale) -> Date? {
        formatter.locale = locale
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateStyle = .short
        formatter.timeStyle = .none
        if let date = formatter.date(from: value) { return date }
        for style in [DateFormatter.Style.medium, .long] {
            formatter.dateStyle = style
            if let date = formatter.date(from: value) { return date }
        }

        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        for format in ["MMM d, yyyy", "MMM d yyyy", "d MMM yyyy", "MMMM d, yyyy", "d MMMM yyyy", "yyyy-MM-dd"] {
            formatter.dateFormat = format
            if let date = formatter.date(from: value) { return date }
        }
        return nil
    }
}
