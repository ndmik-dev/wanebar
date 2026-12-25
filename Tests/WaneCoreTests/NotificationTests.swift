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

    /// 90% → the window resets while the Mac sleeps → 15%: no two readings straddle 20%.
    @Test func lowAfterAnUnseenResetFires() {
        var ledger = NotificationLedger()
        let before = reading(0.9, provider: .codex, kind: .session, resetsAt: now.addingTimeInterval(-3600))
        let after = reading(0.15, provider: .codex, kind: .session, resetsAt: now.addingTimeInterval(7200))
        let events = ledger.events(previous: before, current: after, thresholds: thresholds, now: now, style: style)
        #expect(events.map(\.title) == ["Codex 5h at 15%"])
        ledger.record(events[0], at: now)
        #expect(ledger.events(previous: after, current: after, thresholds: thresholds, now: now, style: style).isEmpty)
    }

    /// Low again after a reset is a low limit, not good news, and one message is enough.
    @Test func lowInTheNewCycleWinsOverBack() {
        var ledger = NotificationLedger()
        let oldReset = now.addingTimeInterval(-3600)
        let before = reading(0.04, provider: .codex, kind: .session, resetsAt: oldReset)
        ledger.fired["codex/session/300/\(before.windows[0].cycle!)/0.05"] = now.addingTimeInterval(-7200)
        let events = ledger.events(previous: before,
                                   current: reading(0.15, provider: .codex, kind: .session, resetsAt: now.addingTimeInterval(7200)),
                                   thresholds: thresholds, now: now, style: style)
        #expect(events.map(\.title) == ["Codex 5h at 15%"])
    }

    /// What the first reading was already under stays silent for that cycle; anything lower does not.
    @Test func baselineSilencesOnlyWhatItSaw() {
        var ledger = NotificationLedger()
        let first = reading(0.15)
        ledger.recordBaseline(first, thresholds: thresholds, now: now)
        #expect(ledger.events(previous: first, current: reading(0.14), thresholds: thresholds, now: now, style: style).isEmpty)
        let lower = ledger.events(previous: reading(0.14), current: reading(0.04), thresholds: thresholds, now: now, style: style)
        #expect(lower.map(\.title) == ["Gemini weekly at 4%"])
        // Nothing was announced, so the reset is not announced either.
        let later = now.addingTimeInterval(4 * 86400)
        #expect(ledger.events(previous: first, current: reading(1, resetsAt: later.addingTimeInterval(7 * 86400)),
                              thresholds: thresholds, now: later, style: style).isEmpty)
        // The next cycle is not covered.
        #expect(ledger.events(previous: first, current: reading(0.1, resetsAt: later.addingTimeInterval(7 * 86400)),
                              thresholds: thresholds, now: later, style: style).count == 1)
    }

    /// A reset time that moves on every call would otherwise make a new cycle, and an alert, each time.
    @Test func movingResetTimeDoesNotRepeatTheAlert() {
        var ledger = NotificationLedger()
        func session(_ remaining: Double, _ minutes: Double) -> Reading {
            reading(remaining, kind: .session, resetsAt: now.addingTimeInterval(minutes * 60))
        }
        let events = ledger.events(previous: session(0.3, 300), current: session(0.18, 300), thresholds: thresholds, now: now, style: style)
        ledger.record(events[0], at: now)
        let soon = now.addingTimeInterval(300)
        #expect(ledger.events(previous: session(0.18, 300), current: session(0.17, 305), thresholds: thresholds, now: soon, style: style).isEmpty)
        // A window seen above the threshold did reset early: a cycle of its own.
        let back = ledger.events(previous: session(0.17, 300), current: session(1, 600), thresholds: thresholds, now: soon, style: style)
        #expect(back.map(\.title) == ["Gemini 5h window is back"])
        ledger.noteResets(in: session(1, 600), now: soon)
        #expect(ledger.events(previous: session(1, 600), current: session(0.1, 600), thresholds: thresholds, now: soon, style: style).count == 1)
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

    /// A 30-day window outlives the 8 days: its key stays while the cycle runs, or the alert repeats.
    @Test func keysOutliveTheirCycle() {
        var ledger = NotificationLedger()
        func key(_ end: Date) -> String { "codex/other/43200/\(Int(end.timeIntervalSince1970 / 60))/0.2" }
        let running = key(now.addingTimeInterval(5 * 86400)), ended = key(now.addingTimeInterval(-9 * 86400))
        ledger.fired[running] = now.addingTimeInterval(-20 * 86400)
        ledger.fired[ended] = now.addingTimeInterval(-20 * 86400)
        ledger.prune(now: now)
        #expect(Array(ledger.fired.keys) == [running])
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
