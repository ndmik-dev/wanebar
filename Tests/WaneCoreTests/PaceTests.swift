import Foundation
import Testing
@testable import WaneCore

private let utc = TimeZone(identifier: "UTC")!
private let style = TextStyle(timeZone: utc)
private let week: TimeInterval = 7 * 86400
// Monday 2026-11-30 12:00 UTC
private let now = Date(timeIntervalSince1970: 1_796_040_000)

/// A weekly window that started `elapsed` of the way through.
private func weekly(remaining: Double, elapsed: Double) -> Window {
    Window(kind: .weekly, remaining: remaining, resetsAt: now.addingTimeInterval(week * (1 - elapsed)), duration: week)
}

@Suite struct PaceTests {
    @Test func mockupClaudeIsUnderPace() {
        let pace = Pace.evaluate(weekly(remaining: 0.94, elapsed: 0.17), now: now)
        #expect(pace.verdict == .under)
        #expect(abs(pace.even! - 0.83) < 0.0001)
    }

    @Test func mockupCodexIsSlightlyAhead() {
        let pace = Pace.evaluate(weekly(remaining: 0.58, elapsed: 0.37), now: now)
        #expect(pace.verdict == .slightlyAhead)
    }

    @Test func mockupGeminiRunsOutBeforeReset() {
        let window = weekly(remaining: 0.18, elapsed: 0.57)
        let pace = Pace.evaluate(window, now: now)
        guard case .runsOut(let date) = pace.verdict else { Issue.record("expected runsOut, got \(pace.verdict)"); return }
        // used 0.82 over 0.57 weeks; 0.18 more lasts 0.18 / (0.82 / 0.57) weeks, about 21 h.
        #expect(abs(date.timeIntervalSince(now) - 0.18 / (0.82 / (0.57 * week))) < 300)
        #expect(date < window.resetsAt!)
    }

    /// At a constant rate, spending faster than even always runs out before the reset
    /// (r >= 1 - e is exactly the condition to last), so 10 points behind is always a run-out date.
    @Test func farBehindAlwaysRunsOutBeforeReset() {
        for e in stride(from: 0.06, through: 0.99, by: 0.03) {
            for r in stride(from: 0.01, through: 0.99, by: 0.02) where r - (1 - e) < -0.1 - 1e-9 {
                let window = weekly(remaining: r, elapsed: e)
                guard case .runsOut(let date) = Pace.evaluate(window, now: now).verdict else {
                    Issue.record("r \(r) e \(e) did not run out"); return
                }
                #expect(date > now && date <= window.resetsAt!)
            }
        }
    }

    @Test func nothingToJudge() {
        #expect(Pace.evaluate(weekly(remaining: 0.5, elapsed: 0.04), now: now) == .hidden)
        #expect(Pace.evaluate(weekly(remaining: 0.5, elapsed: 0), now: now) == .hidden)
        #expect(Pace.evaluate(weekly(remaining: 0, elapsed: 0.5), now: now) == .hidden)
        #expect(Pace.evaluate(weekly(remaining: 0.5, elapsed: 0.5), now: now, stale: true) == .hidden)
        let past = Window(kind: .weekly, remaining: 0.5, resetsAt: now.addingTimeInterval(-1), duration: week)
        #expect(Pace.evaluate(past, now: now) == .hidden)
        let zero = Window(kind: .weekly, remaining: 0.5, resetsAt: now.addingTimeInterval(100), duration: 0)
        #expect(Pace.evaluate(zero, now: now) == .hidden)
        let unknown = Window(kind: .weekly, remaining: 0.5, resetsAt: nil, duration: week)
        #expect(Pace.evaluate(unknown, now: now) == .hidden)
        let noDuration = Window(kind: .weekly, remaining: 0.5, resetsAt: now.addingTimeInterval(100), duration: nil)
        #expect(Pace.evaluate(noDuration, now: now) == .hidden)
    }

    @Test func fullAtEndAndResetFarAway() {
        // remaining 1 at elapsed 1 (reset in a second): under pace, no NaN.
        let pace = Pace.evaluate(Window(kind: .weekly, remaining: 1, resetsAt: now.addingTimeInterval(1), duration: week), now: now)
        #expect(pace.verdict == .under)
        // resetsAt further away than the duration: elapsed clamps to 0, too early.
        let far = Window(kind: .weekly, remaining: 0.9, resetsAt: now.addingTimeInterval(week * 2), duration: week)
        #expect(Pace.evaluate(far, now: now) == .hidden)
    }

    @Test func sublines() {
        let claude = weekly(remaining: 0.94, elapsed: 0.17)
        #expect(style.subline(claude, now: now).hasSuffix(" · under pace"))
        #expect(style.subline(claude, now: now).hasPrefix("Resets "))
        let gemini = weekly(remaining: 0.18, elapsed: 0.57)
        let text = style.subline(gemini, now: now)
        #expect(text.hasPrefix("Runs out ~"))
        #expect(text.hasSuffix(" · resets \(style.day(gemini.resetsAt!))"))
        // One line at 330 pt: the longest form stays short.
        #expect(text.count <= 36)
        let session = Window(kind: .session, remaining: 0.9, resetsAt: now.addingTimeInterval(108 * 60), duration: 5 * 3600)
        #expect(style.subline(session, now: now) == "Resets in 1h 48m")
        #expect(style.subline(weekly(remaining: 0.5, elapsed: 0.5), now: now, stale: true).hasSuffix("pace") == false)
    }

    @Test func tooltip() {
        let pace = Pace.evaluate(weekly(remaining: 0.18, elapsed: 0.57), now: now)
        #expect(TextStyle.tooltip(pace) == "Even spend would leave 43% now.")
        #expect(TextStyle.tooltip(.hidden) == nil)
    }
}
