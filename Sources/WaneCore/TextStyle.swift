import Foundation

/// Interface text (SPEC §5.2). Dates use the injected time zone, US English, "8:00 am".
public struct TextStyle: Sendable {
    public var timeZone: TimeZone

    public init(timeZone: TimeZone = .current) {
        self.timeZone = timeZone
    }

    public static func percent(_ remaining: Double) -> String {
        let clamped = remaining.isFinite ? min(max(remaining, 0), 1) : 0
        return "\(Int((clamped * 100 + 1e-6).rounded(.down)))%"
    }

    public func resets(at date: Date?, now: Date) -> String? {
        guard let date else { return nil }
        let seconds = date.timeIntervalSince(now)
        if seconds <= 0 { return "Resetting…" }
        if seconds < 24 * 3600 { return "Resets in \(Self.duration(seconds))" }
        // Reset times arrive with sub-second jitter (05:59:59.56); show the minute they mean.
        return "Resets \(dayTime(Date(timeIntervalSince1970: (date.timeIntervalSince1970 / 60).rounded() * 60)))"
    }

    /// "1h 48m", "3h 06m", "13m"; minutes round up so it never reads 0m before the reset.
    static func duration(_ seconds: TimeInterval) -> String {
        let minutes = max(1, Int((seconds / 60).rounded(.up)))
        let hours = minutes / 60, rest = minutes % 60
        return hours > 0 ? "\(hours)h \(String(format: "%02d", rest))m" : "\(rest)m"
    }

    public static func label(kind: WindowKind, duration: TimeInterval?) -> String {
        switch kind {
        case .session: return "5h"
        case .weekly: return "Week"
        case .other:
            guard let duration, duration > 0, let minutes = Int(exactly: (duration / 60).rounded()),
                  minutes < 1_000_000 else { return "Other" }
            if minutes % 1440 == 0 && minutes > 1440 { return "\(minutes / 1440)d" }
            if minutes % 60 == 0 { return "\(minutes / 60)h" }
            return "\(minutes)m"
        }
    }

    public static func updated(_ date: Date, now: Date) -> String {
        let seconds = now.timeIntervalSince(date)
        return seconds < 60 ? "Updated just now" : "Updated \(ago(seconds)) ago"
    }

    public static func age(_ date: Date, now: Date) -> String {
        "\(ago(now.timeIntervalSince(date))) old"
    }

    private static func ago(_ seconds: TimeInterval) -> String {
        let minutes = max(1, Int(seconds / 60))
        if minutes < 60 { return "\(minutes)m" }
        if minutes < 1440 { return "\(minutes / 60)h" }
        return "\(minutes / 1440)d"
    }

    public func dayTime(_ date: Date) -> String {
        "\(day(date)) \(time(date))"
    }

    public func time(_ date: Date) -> String {
        format(date, "h:mm a")
    }

    public func day(_ date: Date) -> String {
        format(date, "EEE")
    }

    public func longDay(_ date: Date) -> String {
        format(date, "EEEE")
    }

    private func format(_ date: Date, _ pattern: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = pattern
        formatter.amSymbol = "am"
        formatter.pmSymbol = "pm"
        return formatter.string(from: date)
    }
}
