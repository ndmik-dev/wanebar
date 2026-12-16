import Foundation

public struct NotificationEvent: Equatable, Sendable {
    public var title: String
    public var body: String
    /// Ledger keys this event settles; written only after the notification was scheduled.
    public var keys: [String]
}

/// Which notifications already fired (SPEC §7). Keys: `windowIdentity/cycle/threshold` or `…/back`.
public struct NotificationLedger: Codable, Sendable, Equatable {
    public var fired: [String: Date] = [:]

    public init() {}

    public mutating func record(_ event: NotificationEvent, at date: Date) {
        for key in event.keys { fired[key] = date }
    }

    /// Keys live 8 days, monthly ones 32: a crossing must still be known when its cycle resets.
    public mutating func prune(now: Date) {
        fired = fired.filter { key, date in
            now.timeIntervalSince(date) <= (key.contains("/monthly/") ? 32 : 8) * 86400
        }
    }

    /// Notifications for the step from `previous` to `current`. Nothing without a previous reading.
    /// `name` is the source's display name ("Codex Personal"); the provider name by default.
    public func events(previous: Reading?, current: Reading, thresholds: [Double], now: Date,
                       style: TextStyle, name sourceName: String? = nil) -> [NotificationEvent] {
        guard let previous, !thresholds.isEmpty else { return [] }
        var events: [NotificationEvent] = []
        let beforeByID = Dictionary(uniqueKeysWithValues: zip(Self.identities(previous), previous.windows))
        for (id, window) in zip(Self.identities(current), current.windows) {
            guard let before = beforeByID[id] else { continue }
            let name = "\(sourceName ?? current.provider.name) \(Self.windowName(window))"
            let cycle = window.cycle.map(String.init) ?? "none"

            // A crossing needs a known cycle that has not ended yet; otherwise the two readings
            // may belong to different windows (SPEC §7).
            if let cycleNow = window.cycle, cycleNow == before.cycle, let reset = window.resetsAt, reset > now {
                let crossed = thresholds.filter {
                    !Threshold.isAtOrBelow(before.remaining, $0) && Threshold.isAtOrBelow(window.remaining, $0)
                }
                let keys = crossed.map { "\(id)/\(cycle)/\($0)" }.filter { fired[$0] == nil }
                guard let lowest = crossed.min(), fired["\(id)/\(cycle)/\(lowest)"] == nil else { continue }
                events.append(NotificationEvent(title: "\(name) at \(TextStyle.percent(window.remaining))",
                                                body: Self.crossingBody(window, now: now, style: style), keys: keys))
            } else if let newReset = window.resetsAt, let oldReset = before.resetsAt, newReset > oldReset,
                      window.remaining > before.remaining {
                let oldCycle = before.cycle.map(String.init) ?? "none"
                // Any crossing of that cycle counts, also under a rule that has changed since.
                let prefix = "\(id)/\(oldCycle)/"
                let hadCrossed = fired.keys.contains { $0.hasPrefix(prefix) && !$0.hasSuffix("/back") }
                let key = "\(id)/\(oldCycle)/back"
                guard hadCrossed, fired[key] == nil else { continue }
                events.append(NotificationEvent(
                    title: "\(name) window is back",
                    body: "\(TextStyle.percent(window.remaining)) now. It was at \(TextStyle.percent(before.remaining)) before the reset.",
                    keys: [key]))
            }
        }
        return events
    }

    /// `source/kind/duration`, with `#n` for the n-th repeat of the same identity in one reading.
    static func identities(_ reading: Reading) -> [String] {
        var seen: [String: Int] = [:]
        return reading.windows.map { window in
            let base = window.identity(reading.source)
            let count = seen[base, default: 0]
            seen[base] = count + 1
            return count == 0 ? base : "\(base)#\(count)"
        }
    }

    private static func windowName(_ window: Window) -> String {
        switch window.kind {
        case .session: "5h"
        case .weekly: "weekly"
        case .monthly: "monthly"
        case .other: TextStyle.label(kind: .other, duration: window.duration)
        }
    }

    private static func crossingBody(_ window: Window, now: Date, style: TextStyle) -> String {
        (style.resets(at: window.resetsAt, now: now) ?? "Reset time unknown") + "."
    }
}
