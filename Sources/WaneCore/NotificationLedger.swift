import Foundation

public struct NotificationEvent: Equatable, Sendable {
    public var title: String
    public var body: String
    /// Ledger keys this event settles; written only after the notification was scheduled. The first
    /// is the alert itself (the lowest threshold), the rest are thresholds it covers.
    public var keys: [String]
    /// When the window it is about resets, and the event stops being news.
    public var expires: Date
    var isBack: Bool { keys.first?.hasSuffix("/back") == true }
}

/// Which notifications already fired (SPEC §7). Keys: `windowIdentity/cycle/threshold`, the same
/// with `/baseline` for one the first reading was already under or with `/over` once the window was
/// seen above it in a later cycle, or `windowIdentity/cycle/back`.
public struct NotificationLedger: Codable, Sendable, Equatable {
    public var fired: [String: Date] = [:]
    /// Nil in a file from a build that alerted only on a step between two readings: its low windows
    /// may have no key. Optional, so such a file still decodes.
    var hasBaselines: Bool?

    public init() {}

    public mutating func record(_ event: NotificationEvent, at date: Date) {
        for key in event.keys { fired[key] = date }
    }

    /// Keys live 8 days, monthly ones 32, and never less than 8 days past the end of their cycle:
    /// a key dropped early would repeat its alert, and a crossing must be known when its cycle resets.
    public mutating func prune(now: Date) {
        fired = fired.filter { key, date in
            if now.timeIntervalSince(date) <= (key.contains("/monthly/") ? 32 : 8) * 86400 { return true }
            guard let end = Self.cycle(ofKey: key) else { return false }
            return now.timeIntervalSince1970 - Double(end) * 60 <= 8 * 86400
        }
    }

    /// The first reading of a source is silent: what is already low in it counts as known for this
    /// cycle, or the next refresh would announce it a few minutes later.
    public mutating func recordBaseline(_ reading: Reading, thresholds: [Double], now: Date) {
        for (id, window) in zip(Self.identities(reading), reading.windows) {
            guard let cycle = window.cycle, let reset = window.resetsAt, reset > now else { continue }
            for threshold in thresholds where Threshold.isAtOrBelow(window.remaining, threshold) {
                fired["\(id)/\(cycle)/\(threshold)/baseline"] = now
            }
        }
    }

    /// Once after an update from such a build: what its stored readings show as low is not news.
    mutating func adoptBaselines(_ readings: some Sequence<Reading>, thresholds: [Double], now: Date) {
        guard hasBaselines != true else { return }
        hasBaselines = true
        for reading in readings { recordBaseline(reading, thresholds: thresholds, now: now) }
    }

    /// Notes each threshold a window is above in a later cycle than the one that settled it: that
    /// cycle did reset, even if early, and no longer speaks for the current one.
    mutating func noteResets(in reading: Reading, now: Date) {
        for (id, window) in zip(Self.identities(reading), reading.windows) {
            guard let cycle = window.cycle else { continue }
            for key in Array(fired.keys) where key.hasPrefix("\(id)/") {
                guard let other = Self.cycle(ofKey: key), cycle - other > 1, Double(other) * 60 > now.timeIntervalSince1970,
                      let threshold = Double(key.split(separator: "/")[4]),
                      !Threshold.isAtOrBelow(window.remaining, threshold) else { continue }
                let over = "\(id)/\(other)/\(threshold)/over"
                if fired[over] == nil { fired[over] = now }
            }
        }
    }

    /// Minutes since 1970 at which the key's cycle ends; the identity before it has three parts.
    private static func cycle(ofKey key: String) -> Int? {
        let parts = key.split(separator: "/")
        return parts.count > 4 ? Int(parts[3]) : nil
    }

    /// True when the threshold needs no alert in this cycle: it was announced, is being delivered
    /// (`pending`) or was low in the first reading. Another cycle that has not ended also counts,
    /// unless it was seen to reset early: a CLI may move `resetsAt` a little on every call, and
    /// each move must not repeat the alert.
    private func isSettled(_ id: String, cycle: Int, threshold: Double, pending: Set<String>, now: Date) -> Bool {
        pending.union(fired.keys).contains { key in
            guard key.hasPrefix("\(id)/"), let other = Self.cycle(ofKey: key) else { return false }
            let stem = "\(id)/\(other)/\(threshold)"
            guard key == stem || key == "\(stem)/baseline" else { return false }
            return abs(other - cycle) <= 1
                || (Double(other) * 60 > now.timeIntervalSince1970 && fired["\(stem)/over"] == nil)
        }
    }

    /// Notifications for `current`. Nothing without a previous reading of the source.
    /// `name` is the source's display name ("Codex Personal"); the provider name by default.
    /// `pending` are the keys of notifications being delivered, which must not be sent again.
    public func events(previous: Reading?, current: Reading, thresholds: [Double], pending: Set<String> = [], now: Date,
                       style: TextStyle, name sourceName: String? = nil) -> [NotificationEvent] {
        guard let previous, !thresholds.isEmpty else { return [] }
        var events: [NotificationEvent] = []
        let beforeByID = Dictionary(uniqueKeysWithValues: zip(Self.identities(previous), previous.windows))
        for (id, window) in zip(Self.identities(current), current.windows) {
            let name = "\(sourceName ?? current.provider.name) \(Self.windowName(window))"
            // Without a known reset still ahead there is no cycle to alert once in (SPEC §7).
            guard let cycle = window.cycle, let reset = window.resetsAt, reset > now else { continue }

            // By level, not by a step between two readings: a window can reset and run low again
            // while the Mac sleeps.
            let low = thresholds.filter { Threshold.isAtOrBelow(window.remaining, $0) }.sorted()
            if let lowest = low.first, !isSettled(id, cycle: cycle, threshold: lowest, pending: pending, now: now) {
                events.append(NotificationEvent(
                    title: "\(name) at \(TextStyle.percent(window.remaining))",
                    body: Self.crossingBody(window, now: now, style: style),
                    keys: low.map { "\(id)/\(cycle)/\($0)" }.filter { fired[$0] == nil }, expires: reset))
            } else if low.isEmpty, let before = beforeByID[id], let oldReset = before.resetsAt, reset > oldReset,
                      window.remaining > before.remaining {
                let oldCycle = before.cycle.map(String.init) ?? "none"
                // Any crossing of that cycle counts, also under a rule that has changed since.
                let prefix = "\(id)/\(oldCycle)/"
                let hadCrossed = fired.keys.contains { $0.hasPrefix(prefix) && Double($0.dropFirst(prefix.count)) != nil }
                let key = "\(id)/\(oldCycle)/back"
                guard hadCrossed, fired[key] == nil, !pending.contains(key) else { continue }
                events.append(NotificationEvent(
                    title: "\(name) window is back",
                    body: "\(TextStyle.percent(window.remaining)) now. It was at \(TextStyle.percent(before.remaining)) before the reset.",
                    keys: [key], expires: reset))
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
