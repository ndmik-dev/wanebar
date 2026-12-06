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
    @Test func tickSitsAtEvenSpend() {
        let pace = Pace.evaluate(weekly(remaining: 0.94, elapsed: 0.17), now: now)
        #expect(abs(pace.even! - 0.83) < 0.0001)
    }

    /// Every window with a reset and a duration carries the tick, 5h windows too.
    @Test func sessionWindowsCarryTheTick() {
        let session = Window(kind: .session, remaining: 0.9, resetsAt: now.addingTimeInterval(108 * 60), duration: 5 * 3600)
        let pace = Pace.shown(for: session, now: now)
        #expect(abs(pace.even! - 108.0 / 300) < 0.0001)
        let other = Window(kind: .other, remaining: 0.9, resetsAt: now.addingTimeInterval(10 * 86400), duration: 30 * 86400)
        #expect(Pace.shown(for: other, now: now).even != nil)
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
        let pace = Pace.evaluate(Window(kind: .weekly, remaining: 1, resetsAt: now.addingTimeInterval(1), duration: week), now: now)
        #expect(pace.even != nil && pace.even! < 0.0001)
        // resetsAt further away than the duration: elapsed clamps to 0, too early.
        let far = Window(kind: .weekly, remaining: 0.9, resetsAt: now.addingTimeInterval(week * 2), duration: week)
        #expect(Pace.evaluate(far, now: now) == .hidden)
    }

    /// The line names only the reset day and time: no pace verdict, no run-out estimate.
    @Test func sublinesAreResetTimesOnly() {
        let gemini = weekly(remaining: 0.18, elapsed: 0.57)
        #expect(style.subline(gemini, now: now) == "Resets \(style.dayTime(gemini.resetsAt!))")
        let session = Window(kind: .session, remaining: 0.9, resetsAt: now.addingTimeInterval(108 * 60), duration: 5 * 3600)
        #expect(style.subline(session, now: now) == "Resets today 1:48 pm")
        let unknown = Window(kind: .weekly, remaining: 0.5, resetsAt: nil, duration: week)
        #expect(style.subline(unknown, now: now) == "Reset time unknown")
    }

    @Test func tooltip() {
        let pace = Pace.evaluate(weekly(remaining: 0.18, elapsed: 0.57), now: now)
        #expect(TextStyle.tooltip(pace) == "Even spend would leave 43% now.")
        #expect(TextStyle.tooltip(.hidden) == nil)
    }
}
