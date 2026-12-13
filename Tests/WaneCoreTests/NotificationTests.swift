import Foundation
import Testing
@testable import WaneCore

@Suite struct NotificationTests {
    private let utc = TimeZone(identifier: "UTC")!
    private let now = Date(timeIntervalSince1970: 1_796_040_000) // Mon 2026-11-30 12:00 UTC
    private let thresholds = [0.20, 0.05]
    private var style: TextStyle { TextStyle(timeZone: utc) }

    private func reading(_ remaining: Double, provider: Provider = .gemini, kind: WindowKind = .weekly,
                         resetsAt: Date? = nil, at date: Date? = nil) -> Reading {
        let duration: TimeInterval = kind == .weekly ? 7 * 86400 : 5 * 3600
        let reset = resetsAt ?? now.addingTimeInterval(3 * 86400 + 0.3)
        return Reading(provider: provider, plan: nil, windows: [
            Window(kind: kind, remaining: remaining, resetsAt: reset, duration: duration),
        ], fetchedAt: date ?? now)
    }

    @Test func noPreviousIsABaseline() {
        var ledger = NotificationLedger()
        #expect(ledger.events(previous: nil, current: reading(0.03), thresholds: thresholds, now: now, style: style).isEmpty)
    }

    @Test func crossingFiresOnce() {
        var ledger = NotificationLedger()
        let events = ledger.events(previous: reading(0.25), current: reading(0.18), thresholds: thresholds, now: now, style: style)
        #expect(events.count == 1)
        #expect(events[0].title == "Gemini weekly at 18%")
        ledger.record(events[0], at: now)
        // The same crossing seen again (another reading in the same cycle) does not repeat.
        #expect(ledger.events(previous: reading(0.25), current: reading(0.17), thresholds: thresholds, now: now, style: style).isEmpty)
        // Going lower within the cycle fires the next threshold.
        let lower = ledger.events(previous: reading(0.17), current: reading(0.04), thresholds: thresholds, now: now, style: style)
        #expect(lower.map(\.title) == ["Gemini weekly at 4%"])
    }

    @Test func jumpOverSeveralThresholdsFiresOneForTheLowest() {
        var ledger = NotificationLedger()
        let events = ledger.events(previous: reading(0.21), current: reading(0.04), thresholds: thresholds, now: now, style: style)
        #expect(events.count == 1)
        #expect(events[0].keys.count == 2)
        ledger.record(events[0], at: now)
        #expect(ledger.events(previous: reading(0.21), current: reading(0.03), thresholds: thresholds, now: now, style: style).isEmpty)
    }

    @Test func claudeResetJitterIsTheSameCycle() {
        var ledger = NotificationLedger()
        let reset = now.addingTimeInterval(86400)
        let first = ledger.events(previous: reading(0.3, provider: .claude, resetsAt: reset.addingTimeInterval(0.56)),
                                  current: reading(0.19, provider: .claude, resetsAt: reset.addingTimeInterval(-0.44)),
                                  thresholds: thresholds, now: now, style: style)
        #expect(first.count == 1)
        ledger.record(first[0], at: now)
        let again = ledger.events(previous: reading(0.3, provider: .claude, resetsAt: reset.addingTimeInterval(0.1)),
                                  current: reading(0.18, provider: .claude, resetsAt: reset),
                                  thresholds: thresholds, now: now, style: style)
        #expect(again.isEmpty)
    }

    /// A crossing notified under "20% and 5%" still earns "back" after a switch to "5% only".
    @Test func backAfterTheRuleChanged() {
        var ledger = NotificationLedger()
        let oldReset = now.addingTimeInterval(600)
        let crossed = ledger.events(previous: reading(0.3, provider: .codex, kind: .session, resetsAt: oldReset),
                                    current: reading(0.15, provider: .codex, kind: .session, resetsAt: oldReset),
                                    thresholds: [0.2, 0.05], now: now, style: style)
        ledger.record(crossed[0], at: now)
        let later = now.addingTimeInterval(900)
        let back = ledger.events(previous: reading(0.15, provider: .codex, kind: .session, resetsAt: oldReset),
                                 current: reading(1, provider: .codex, kind: .session, resetsAt: later.addingTimeInterval(5 * 3600)),
                                 thresholds: [0.05], now: later, style: style)
        #expect(back.map(\.title) == ["Codex 5h window is back"])
    }

    @Test func backAfterAResetThatHadCrossed() {
        var ledger = NotificationLedger()
        let oldReset = now.addingTimeInterval(600)
        let crossed = ledger.events(previous: reading(0.08, provider: .codex, kind: .session, resetsAt: oldReset),
                                    current: reading(0.04, provider: .codex, kind: .session, resetsAt: oldReset),
                                    thresholds: thresholds, now: now, style: style)
        ledger.record(crossed[0], at: now)
        let later = now.addingTimeInterval(900)
        let back = ledger.events(previous: reading(0.04, provider: .codex, kind: .session, resetsAt: oldReset),
                                 current: reading(1, provider: .codex, kind: .session, resetsAt: later.addingTimeInterval(5 * 3600)),
                                 thresholds: thresholds, now: later, style: style)
        #expect(back.map(\.title) == ["Codex 5h window is back"])
        #expect(back[0].body == "100% now. It was at 4% before the reset.")
        ledger.record(back[0], at: later)
        #expect(ledger.events(previous: reading(0.04, provider: .codex, kind: .session, resetsAt: oldReset),
                              current: reading(1, provider: .codex, kind: .session, resetsAt: later.addingTimeInterval(5 * 3600)),
                              thresholds: thresholds, now: later, style: style).isEmpty)
    }

    @Test func noBackWithoutAnEarlierCrossing() {
        var ledger = NotificationLedger()
        let events = ledger.events(previous: reading(0.5, provider: .codex, kind: .session, resetsAt: now.addingTimeInterval(60)),
                                   current: reading(1, provider: .codex, kind: .session, resetsAt: now.addingTimeInterval(5 * 3600)),
                                   thresholds: thresholds, now: now, style: style)
        #expect(events.isEmpty)
    }

    @Test func bodies() {
        var ledger = NotificationLedger()
        // No run-out estimate: the body names the reset day and time.
        let reset = now.addingTimeInterval(7 * 86400 * 0.43)
        let events = ledger.events(previous: reading(0.25, resetsAt: reset), current: reading(0.18, resetsAt: reset),
                                   thresholds: thresholds, now: now, style: style)
        #expect(events[0].body == "\(style.resets(at: reset, now: now)!).")
        let session = ledger.events(previous: reading(0.25, kind: .session, resetsAt: now.addingTimeInterval(108 * 60)),
                                    current: reading(0.18, kind: .session, resetsAt: now.addingTimeInterval(108 * 60)),
                                    thresholds: thresholds, now: now, style: style)
        #expect(session[0].title == "Gemini 5h at 18%")
        #expect(session[0].body == "Resets in 1h 48m.")
    }

    @Test func offMeansNothingAndOldKeysArePruned() {
        var ledger = NotificationLedger()
        #expect(ledger.events(previous: reading(0.3), current: reading(0.01), thresholds: [], now: now, style: style).isEmpty)
        ledger.fired["x"] = now.addingTimeInterval(-9 * 86400)
        ledger.fired["y"] = now.addingTimeInterval(-86400)
        ledger.prune(now: now)
        #expect(Array(ledger.fired.keys) == ["y"])
    }

    /// A monthly crossing must still be known at the reset, up to a month later.
    @Test func monthlyKeysLastAMonth() {
        var ledger = NotificationLedger()
        ledger.fired["opencode/monthly/month/123/0.2"] = now.addingTimeInterval(-20 * 86400)
        ledger.fired["opencode/monthly/month/1/0.2"] = now.addingTimeInterval(-33 * 86400)
        ledger.prune(now: now)
        #expect(Array(ledger.fired.keys) == ["opencode/monthly/month/123/0.2"])
    }
}
