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

    /// "Resets today 6:29 am", "Resets Sun 6:29 am"; "Resetting…" once it is past.
    public func resets(at date: Date?, now: Date) -> String? {
        guard let time = resetTime(at: date, now: now) else { return nil }
        if date!.timeIntervalSince(now) <= 0 { return time }
        let relative = time.hasPrefix("Today ") || time.hasPrefix("Tomorrow ")
        return "Resets " + (relative ? time.prefix(1).lowercased() + time.dropFirst() : time)
    }

    /// Whole cents, rounded down: a balance is never shown higher than it is.
    public static func money(_ usd: Double) -> String {
        "$" + grouped(usd)
    }

    public static func diem(_ value: Double) -> String {
        grouped(value)
    }

    private static func grouped(_ value: Double) -> String {
        let cents = value.isFinite ? (max(value, 0) * 100 + 1e-6).rounded(.down) / 100 : 0
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = true
        formatter.groupingSeparator = ","
        formatter.minimumFractionDigits = 2
        formatter.maximumFractionDigits = 2
        return formatter.string(from: NSNumber(value: cents)) ?? "0.00"
    }

    /// The reset alone, for the row's reset column: "Today 6:29 am", "Tomorrow 2:00 am",
    /// "Wed 2:45 am", or the date when more than six days out.
    public func resetTime(at date: Date?, now: Date) -> String? {
        guard let date else { return nil }
        if date.timeIntervalSince(now) <= 0 { return "Resetting…" }
        // Reset times arrive with sub-second jitter (05:59:59.56); show the minute they mean.
        let minute = Date(timeIntervalSince1970: (date.timeIntervalSince1970 / 60).rounded() * 60)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now),
                                           to: calendar.startOfDay(for: minute)).day ?? Int.max
        if days == 0 { return "Today \(time(minute))" }
        if days == 1 { return "Tomorrow \(time(minute))" }
        // A weekday alone is ambiguous more than six days out.
        if minute.timeIntervalSince(now) > 6 * 86400 { return "\(format(minute, "MMM d")) \(time(minute))" }
        return dayTime(minute)
    }

    public static func label(kind: WindowKind, duration: TimeInterval?) -> String {
        switch kind {
        case .session: return "5h"
        case .weekly: return "Week"
        case .monthly: return "Month"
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
