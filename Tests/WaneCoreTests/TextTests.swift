import Foundation
import Testing
@testable import WaneCore

private let utc = TimeZone(identifier: "UTC")!
private let style = TextStyle(timeZone: utc)
// Monday 2026-11-30 12:00 UTC
private let now = Date(timeIntervalSince1970: 1_796_040_000)

@Suite struct RemainingTests {
    @Test func usedPercentConvertsExactly() {
        #expect(Window.remaining(fromUsedPercent: 80) == 0.2)
        #expect(Window.remaining(fromUsedPercent: 95) == 0.05)
        #expect(Window.remaining(fromUsedPercent: 0) == 1)
        #expect(Window.remaining(fromUsedPercent: 140) == 0)
        #expect(Window.remaining(fromUsedPercent: -3) == 1)
        #expect(abs(Window.remaining(fromUsedPercent: 33.333) - 0.66667) < 1e-9)
        #expect(Window.remaining(fromUsedPercent: 0.0001) < 1)
    }

    @Test func fractionIsClamped() {
        #expect(Window.remaining(fraction: 1.2) == 1)
        #expect(Window.remaining(fraction: -0.1) == 0)
        #expect(abs(Window.remaining(fraction: 0.13641457259655) - 0.136415) < 1e-9)
        #expect(Window.remaining(fraction: 0.99999) < 1)
        #expect(Window.remaining(fraction: 0.9999999) < 1)
        #expect(Window.remaining(fraction: 0.0000001) > 0)
    }
}

@Suite struct LevelTests {
    @Test func thresholds() {
        #expect(Level(remaining: Window.remaining(fromUsedPercent: 80)) == .low)
        #expect(Level(remaining: Window.remaining(fromUsedPercent: 95)) == .critical)
        #expect(Level(remaining: 0.21) == .normal)
        #expect(Level(remaining: 0.0501) == .low)
        #expect(Level(remaining: 0) == .critical)
    }

    @Test func atOrBelowUsesEpsilon() {
        #expect(Threshold.isAtOrBelow(1 - 0.8, 0.2))
        #expect(!Threshold.isAtOrBelow(0.2001, 0.2))
    }
}

@Suite struct TextTests {
    @Test func percent() {
        #expect(TextStyle.percent(0.2) == "20%")
        #expect(TextStyle.percent(1 - 0.8) == "20%")
        #expect(TextStyle.percent(0.9999) == "99%")
        #expect(TextStyle.percent(1) == "100%")
        #expect(TextStyle.percent(0) == "0%")
        #expect(TextStyle.percent(0.1364) == "13%")
    }

    /// Always the day and time, even within the next 24 hours.
    @Test func resetsSoonStillShowDayAndTime() {
        #expect(style.resets(at: now.addingTimeInterval(108 * 60), now: now) == "Resets in 1h 48m")
        #expect(style.resetTime(at: now.addingTimeInterval(108 * 60), now: now) == "in 1h 48m")
        // The tooltip keeps the clock time.
        #expect(style.resetsAt(now.addingTimeInterval(108 * 60), now: now) == "Resets today 1:48 pm")
        #expect(style.resetTime(at: now.addingTimeInterval(-5), now: now) == "Resetting…")
        #expect(style.resetTime(at: nil, now: now) == nil)
    }

    /// Under six hours away a countdown reads faster than a clock time; minutes round up.
    @Test func soonResetsCountDown() {
        #expect(style.resetTime(at: now.addingTimeInterval(186 * 60), now: now) == "in 3h 06m")
        #expect(style.resetTime(at: now.addingTimeInterval(12 * 60 + 5), now: now) == "in 13m")
        #expect(style.resetTime(at: now.addingTimeInterval(20), now: now) == "in 1m")
        #expect(style.resetTime(at: now.addingTimeInterval(6 * 3600 - 30), now: now) == "in 6h")
        #expect(style.resetTime(at: now.addingTimeInterval(6 * 3600), now: now) == "Today 6:00 pm")
        #expect(style.resetTime(at: now.addingTimeInterval(4 * 3600), now: now) == "in 4h")
    }

    /// An unused window resets one full window after the fetch, a few seconds after the clock
    /// last ticked; the countdown never shows more than the window holds.
    @Test func countdownNeverExceedsTheWindow() {
        let reset = now.addingTimeInterval(5 * 3600 + 40)
        #expect(style.resetTime(at: reset, now: now, duration: 5 * 3600) == "in 5h")
        #expect(style.resetTime(at: reset, now: now) == "in 5h 01m")
        #expect(style.resetTime(at: now.addingTimeInterval(186 * 60), now: now, duration: 5 * 3600) == "in 3h 06m")
    }

    /// Today and tomorrow by the calendar day in the shown time zone, not by 24-hour distance.
    @Test func todayAndTomorrow() {
        #expect(style.resetTime(at: now.addingTimeInterval(11 * 3600 + 59 * 60), now: now) == "Today 11:59 pm")
        #expect(style.resetTime(at: now.addingTimeInterval(12 * 3600), now: now) == "Tomorrow 12:00 am")
        #expect(style.resetTime(at: now.addingTimeInterval(20 * 3600), now: now) == "Tomorrow 8:00 am")
        #expect(style.resets(at: now.addingTimeInterval(20 * 3600), now: now) == "Resets tomorrow 8:00 am")
        #expect(style.resetTime(at: now.addingTimeInterval(36 * 3600), now: now) == "Wed 12:00 am")
        // A reset at 23:59:46 rounds to the next minute, which is tomorrow.
        #expect(style.resetTime(at: now.addingTimeInterval(12 * 3600 - 14), now: now) == "Tomorrow 12:00 am")
    }

    /// The weekday names a day of this Monday-to-Sunday week; anything later shows the date.
    @Test func resetsAfterThisWeekShowTheDate() {
        #expect(style.resetTime(at: now.addingTimeInterval(6 * 86400 + 11 * 3600 + 59 * 60), now: now) == "Sun 11:59 pm")
        #expect(style.resetTime(at: now.addingTimeInterval(6 * 86400 + 12 * 3600), now: now) == "Dec 7 12:00 am")
        #expect(style.resets(at: now.addingTimeInterval(34 * 86400), now: now) == "Resets Jan 3 12:00 pm")
        // From Saturday, Monday is next week even though it is two days away.
        let saturday = now.addingTimeInterval(5 * 86400)
        #expect(style.resetTime(at: saturday.addingTimeInterval(86400), now: saturday) == "Tomorrow 12:00 pm")
        #expect(style.resetTime(at: saturday.addingTimeInterval(2 * 86400), now: saturday) == "Dec 7 12:00 pm")
        // From Sunday, Monday is tomorrow, not a date.
        let sunday = now.addingTimeInterval(6 * 86400)
        #expect(style.resetTime(at: sunday.addingTimeInterval(86400), now: sunday) == "Tomorrow 12:00 pm")
        #expect(style.resetTime(at: sunday.addingTimeInterval(2 * 86400), now: sunday) == "Dec 8 12:00 pm")
    }

    @Test func resetsOnADay() {
        // Sunday 2026-12-06 08:00 UTC
        let sunday = Date(timeIntervalSince1970: 1_796_544_000)
        #expect(style.resets(at: sunday, now: now) == "Resets Sun 8:00 am")
        #expect(style.resets(at: sunday.addingTimeInterval(14 * 3600 + 20 * 60), now: now) == "Resets Sun 10:20 pm")
        #expect(style.resets(at: sunday.addingTimeInterval(-0.44), now: now) == "Resets Sun 8:00 am")
    }

    @Test func resetsPastOrUnknown() {
        #expect(style.resets(at: now.addingTimeInterval(-5), now: now) == "Resetting…")
        #expect(style.resets(at: nil, now: now) == nil)
    }

    @Test func windowLabels() {
        #expect(TextStyle.label(kind: .session, duration: 5 * 3600) == "5h")
        #expect(TextStyle.label(kind: .weekly, duration: 7 * 86400) == "Week")
        #expect(TextStyle.label(kind: .other, duration: 30 * 86400) == "30d")
        #expect(TextStyle.label(kind: .other, duration: 24 * 3600) == "24h")
        #expect(TextStyle.label(kind: .other, duration: 90 * 60) == "90m")
        #expect(TextStyle.label(kind: .other, duration: nil) == "Other")
        #expect(TextStyle.label(kind: .monthly, duration: 31 * 86400) == "Month")
    }

    @Test func updatedAndAge() {
        #expect(TextStyle.updated(now.addingTimeInterval(-30), now: now) == "Updated just now")
        #expect(TextStyle.updated(now.addingTimeInterval(-125), now: now) == "Updated 2m ago")
        #expect(TextStyle.updated(now.addingTimeInterval(-3 * 3600), now: now) == "Updated 3h ago")
        #expect(TextStyle.age(now.addingTimeInterval(-47 * 60), now: now) == "47m old")
        #expect(TextStyle.age(now.addingTimeInterval(-3 * 3600 - 100), now: now) == "3h old")
        #expect(TextStyle.age(now.addingTimeInterval(-2 * 86400), now: now) == "2d old")
        // Dated in the future: the clock was set back, so the age is unknown.
        #expect(TextStyle.updated(now.addingTimeInterval(3600), now: now) == "Update time unknown")
        #expect(TextStyle.age(now.addingTimeInterval(3600), now: now) == "Age unknown")
        #expect(TextStyle.updated(now.addingTimeInterval(30), now: now) == "Updated just now")
    }

    @Test func dayAndTime() {
        let tuesday = Date(timeIntervalSince1970: 1_796_117_400) // Tue 2026-12-01 09:30 UTC
        #expect(style.dayTime(tuesday) == "Tue 9:30 am")
        #expect(style.day(tuesday) == "Tue")
        #expect(style.longDay(tuesday) == "Tuesday")
    }
}
