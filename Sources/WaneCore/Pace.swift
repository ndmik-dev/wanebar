import Foundation

/// Whether a window lasts until its reset at the current rate (SPEC §5.1).
public struct Pace: Equatable, Sendable {
    public enum Verdict: Equatable, Sendable {
        case none, under, slightlyAhead
        /// At the rate since the window started, it is empty at this date (always before the reset).
        case runsOut(Date)
    }

    public var verdict: Verdict
    /// Where the bar would be with even spending: the pace tick. Nil hides the tick.
    public var even: Double?

    public static let hidden = Pace(verdict: .none, even: nil)

    public static func evaluate(_ window: Window, now: Date, stale: Bool = false) -> Pace {
        guard !stale, window.remaining > 0,
              let resetsAt = window.resetsAt, let duration = window.duration, duration > 0 else { return .hidden }
        let left = resetsAt.timeIntervalSince(now)
        guard left > 0 else { return .hidden }
        let elapsed = min(max((duration - left) / duration, 0), 1)
        guard elapsed >= 0.05 else { return .hidden }

        let even = 1 - elapsed
        let delta = window.remaining - even
        if delta >= 0 { return Pace(verdict: .under, even: even) }
        if delta > -0.10 { return Pace(verdict: .slightlyAhead, even: even) }
        // Spending faster than even at a constant rate always empties the window before the reset.
        let rate = (1 - window.remaining) / (elapsed * duration)
        let runOut = now.addingTimeInterval(window.remaining / rate)
        return Pace(verdict: .runsOut(min(runOut, resetsAt)), even: even)
    }
}

extension Pace {
    /// The pace a window's row shows: only weekly windows carry one (SPEC §5.1).
    public static func shown(for window: Window, now: Date, stale: Bool = false) -> Pace {
        window.kind == .weekly ? evaluate(window, now: now, stale: stale) : .hidden
    }

    public var runsOut: Bool {
        if case .runsOut = verdict { return true }
        return false
    }
}

extension TextStyle {
    /// A run-out estimate is approximate: shown to the nearest 5 minutes everywhere.
    static func approximate(_ date: Date) -> Date {
        Date(timeIntervalSince1970: (date.timeIntervalSince1970 / 300).rounded() * 300)
    }

    /// The line under a bar: reset time, plus pace for weekly windows. Short enough for one line
    /// at 330 pt: "Runs out ~Wed 4:10 pm · resets Fri".
    public func subline(_ window: Window, pace: Pace, now: Date) -> String {
        let resets = resets(at: window.resetsAt, now: now) ?? "Reset time unknown"
        switch pace.verdict {
        case .none: return resets
        case .under: return "\(resets) · under pace"
        case .slightlyAhead: return "\(resets) · slightly ahead of pace"
        case .runsOut(let date):
            let reset = window.resetsAt.map { " · resets \(day($0))" } ?? ""
            return "Runs out ~\(dayTime(Self.approximate(date)))\(reset)"
        }
    }

    public func subline(_ window: Window, now: Date, stale: Bool = false) -> String {
        subline(window, pace: Pace.shown(for: window, now: now, stale: stale), now: now)
    }

    public static func tooltip(_ pace: Pace) -> String? {
        pace.even.map { "Even spend would leave \(percent($0)) now." }
    }
}
