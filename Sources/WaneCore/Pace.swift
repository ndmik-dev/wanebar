import Foundation

/// Where a bar would be with even spending (SPEC §5.1): the pace tick. No verdict text.
public struct Pace: Equatable, Sendable {
    /// Remaining fraction if spent evenly since the window started. Nil hides the tick.
    public var even: Double?

    public static let hidden = Pace(even: nil)

    public static func evaluate(_ window: Window, now: Date, stale: Bool = false) -> Pace {
        guard !stale, window.remaining > 0,
              let resetsAt = window.resetsAt, let duration = window.duration, duration > 0 else { return .hidden }
        let left = resetsAt.timeIntervalSince(now)
        guard left > 0 else { return .hidden }
        let elapsed = min(max((duration - left) / duration, 0), 1)
        guard elapsed >= 0.05 else { return .hidden }
        return Pace(even: 1 - elapsed)
    }

    /// Every window with a reset and a duration carries the tick, 5h windows included.
    public static func shown(for window: Window, now: Date, stale: Bool = false) -> Pace {
        evaluate(window, now: now, stale: stale)
    }
}

extension TextStyle {
    /// The reset as a line of its own ("Resets Sun 6:29 am"), for the CLI and notifications.
    public func subline(_ window: Window, now: Date, estimated: Bool = false) -> String {
        if estimated, let date = window.resetsAt, date > now, let label = resetTime(at: date, now: now, dayOnly: true) {
            return "Estimated reset " + label
        }
        return resets(at: window.resetsAt, now: now, dayOnly: window.dayOnly == true) ?? "Reset time unknown"
    }

    public static func tooltip(_ pace: Pace) -> String? {
        pace.even.map { "Even spend would leave \(percent($0)) now." }
    }
}
