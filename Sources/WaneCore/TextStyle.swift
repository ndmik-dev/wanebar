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

    /// Resets closer than this count down ("in 1h 48m"); later ones show the clock time.
    static let countdown: TimeInterval = 6 * 3600

    /// "Resets in 1h 48m", "Resets today 6:29 am", "Resets Wed 2:45 am"; "Resetting…" once past.
    public func resets(at date: Date?, now: Date, dayOnly: Bool = false) -> String? {
        guard let time = resetTime(at: date, now: now, dayOnly: dayOnly) else { return nil }
        return sentence(time, date: date!, now: now)
    }

    /// Always the clock time, for the row tooltip: "Resets today 6:29 am".
    public func resetsAt(_ date: Date?, now: Date, dayOnly: Bool = false) -> String? {
        guard !dayOnly, let date, let time = clockTime(date, now: now) else {
            return resets(at: date, now: now, dayOnly: dayOnly)
        }
        return sentence(time, date: date, now: now)
    }

    private func sentence(_ time: String, date: Date, now: Date) -> String {
        if date.timeIntervalSince(now) <= 0 { return time }
        let lower = time.hasPrefix("Today ") || time.hasPrefix("Tomorrow ")
        return "Resets " + (lower ? time.prefix(1).lowercased() + time.dropFirst() : time)
    }

    /// "1h 48m", "3h 06m", "13m"; minutes round up so it never reads 0m before the reset.
    static func duration(_ seconds: TimeInterval) -> String {
        let minutes = max(1, Int((seconds / 60).rounded(.up)))
        let hours = minutes / 60, rest = minutes % 60
        if hours == 0 { return "\(rest)m" }
        return rest == 0 ? "\(hours)h" : "\(hours)h \(String(format: "%02d", rest))m"
    }

    /// Whole cents, rounded down: a balance is never shown higher than it is.
    public static func money(_ usd: Double) -> String {
        "$" + grouped(usd)
    }

    public static func diem(_ value: Double) -> String {
        grouped(value)
    }

    /// Whole compute units, rounded down.
    public static func units(_ value: Double) -> String {
        grouped(value, digits: 0)
    }

    /// Says that an amount is worked out from cost data, and how old that data is.
    public static func estimate(_ asOf: Date, now: Date) -> String {
        "Estimate · \(age(asOf, now: now))"
    }

    private static func grouped(_ value: Double, digits: Int = 2) -> String {
        let scale = pow(10, Double(digits))
        let rounded = value.isFinite ? (max(value, 0) * scale + 1e-6).rounded(.down) / scale : 0
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = true
        formatter.groupingSeparator = ","
        formatter.minimumFractionDigits = digits
        formatter.maximumFractionDigits = digits
        return formatter.string(from: NSNumber(value: rounded)) ?? "0"
    }

    /// The reset alone, for the row's reset column: "in 1h 48m" when close, else the clock time.
    /// `duration` caps the countdown: a reset is never more than one window away, even when the
    /// clock last ticked a few seconds before the fetch. `dayOnly` gives the date alone, "Jan 22".
    public func resetTime(at date: Date?, now: Date, duration: TimeInterval? = nil, dayOnly: Bool = false) -> String? {
        guard let date else { return nil }
        let seconds = date.timeIntervalSince(now)
        if seconds <= 0 { return "Resetting…" }
        if dayOnly { return TextStyle(timeZone: TimeZone(identifier: "UTC")!).format(date, "MMM d") }
        if seconds < Self.countdown { return "in \(Self.duration(min(seconds, duration ?? seconds)))" }
        return clockTime(date, now: now)
    }

    /// "Today 6:29 am", "Tomorrow 2:00 am", "Wed 2:45 am" this week, "Dec 21 1:29 am" after it.
    func clockTime(_ date: Date, now: Date) -> String? {
        guard date.timeIntervalSince(now) > 0 else { return nil }
        // Reset times arrive with sub-second jitter (05:59:59.56); show the minute they mean.
        let minute = Date(timeIntervalSince1970: (date.timeIntervalSince1970 / 60).rounded() * 60)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now),
                                           to: calendar.startOfDay(for: minute)).day ?? Int.max
        if days == 0 { return "Today \(time(minute))" }
        if days == 1 { return "Tomorrow \(time(minute))" }
        // A weekday names a day of this Monday-to-Sunday week; anything later shows the date.
        let weekday = calendar.component(.weekday, from: now)
        let daysToSunday = (8 - weekday) % 7
        if days > daysToSunday { return "\(format(minute, "MMM d")) \(time(minute))" }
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
        // More than a minute in the future means the clock was set back (SPEC §4).
        if seconds < -60 { return "Update time unknown" }
        return seconds < 60 ? "Updated just now" : "Updated \(ago(seconds)) ago"
    }

    public static func age(_ date: Date, now: Date) -> String {
        let seconds = now.timeIntervalSince(date)
        return seconds < -60 ? "Age unknown" : "\(ago(seconds)) old"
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
