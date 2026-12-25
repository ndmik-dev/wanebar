import Foundation
import Testing
@testable import WaneCore

private let now = Date(timeIntervalSince1970: 1_796_040_000)

@Suite(.serialized) struct StateUpdateTests {
    private func store() -> StateStore {
        StateStore(url: testFolder.appendingPathComponent("wane-upd-\(UUID().uuidString)/state.json"))
    }

    @Test func concurrentUpdatesFromTwoWritersKeepBothChanges() async throws {
        let state = store()
        // Two "processes" (separate StateStore values on one file) each add their own key, many times over.
        await withTaskGroup(of: Void.self) { group in
            for writer in 0..<2 {
                group.addTask {
                    let mine = StateStore(url: state.url)
                    for index in 0..<40 {
                        try? mine.update(now: now) { $0.ledger.fired["w\(writer)-\(index)"] = now }
                    }
                }
            }
        }
        #expect(state.load().ledger.fired.count == 80)
    }

    @Test func resumeOfAProviderThatIsNotPausedWritesNothing() throws {
        let state = store()
        #expect(try state.resume(.gemini) == false)
        #expect(!FileManager.default.fileExists(atPath: state.url.path))
        #expect(!FileManager.default.fileExists(atPath: state.url.appendingPathExtension("pauses").path))
        try state.update { $0.paused = [.gemini, .claude] }
        #expect(try state.resume(.gemini))
        #expect(state.load().paused == [.claude])
    }

    @Test func updatePrunesOldLedgerKeys() throws {
        let state = store()
        try state.update(now: now) { $0.ledger.fired["old"] = now.addingTimeInterval(-9 * 86400); $0.ledger.fired["new"] = now }
        try state.update(now: now) { _ in }
        #expect(Array(state.load().ledger.fired.keys) == ["new"])
    }
}

@Suite struct LedgerGate3Tests {
    private let utc = TimeZone(identifier: "UTC")!

    private func codex(_ remainings: [Double], resetsAt: Date?) -> Reading {
        Reading(provider: .codex, plan: nil, windows: remainings.map {
            Window(kind: .other, remaining: $0, resetsAt: resetsAt, duration: 43200 * 60)
        }, fetchedAt: now)
    }

    @Test func twoWindowsWithTheSameIdentityHaveTheirOwnKeys() {
        let ledger = NotificationLedger()
        let reset = now.addingTimeInterval(86400)
        let events = ledger.events(previous: codex([0.30, 0.04], resetsAt: reset), current: codex([0.18, 0.04], resetsAt: reset),
                                   thresholds: [0.2, 0.05], now: now, style: TextStyle(timeZone: utc))
        #expect(events.map(\.title) == ["Codex 30d at 18%", "Codex 30d at 4%"])
        #expect(Set(events.flatMap(\.keys)).count == events.flatMap(\.keys).count)
    }

    @Test func unknownOrPastResetIsNotACycle() {
        let ledger = NotificationLedger()
        #expect(ledger.events(previous: codex([0.3], resetsAt: nil), current: codex([0.18], resetsAt: nil),
                              thresholds: [0.2], now: now, style: TextStyle(timeZone: utc)).isEmpty)
        let past = now.addingTimeInterval(-60)
        #expect(ledger.events(previous: codex([0.3], resetsAt: past), current: codex([0.18], resetsAt: past),
                              thresholds: [0.2], now: now, style: TextStyle(timeZone: utc)).isEmpty)
    }
}

@MainActor
@Suite struct DeliveryTests {
    private func gemini(_ remaining: Double, _ clock: Clock) -> Result<Reading, FetchError> {
        .success(Reading(provider: .gemini, plan: nil, windows: [
            Window(kind: .weekly, remaining: remaining, resetsAt: clock.now.addingTimeInterval(3 * 86400), duration: 7 * 86400),
        ], fetchedAt: clock.now))
    }

    @Test func failedDeliveryIsNotRecorded() async {
        let clock = Clock()
        let state = StateStore(url: testFolder.appendingPathComponent("wane-dl-\(UUID().uuidString)/state.json"))
        let store = UsageStore(providers: [ScriptedProvider(.gemini, [gemini(0.3, clock), gemini(0.18, clock)])],
                               stateStore: state, interval: 300, now: { clock.now })
        store.notifications(thresholds: { [0.2, 0.05] }, deliver: { _ in false })
        await store.refresh(.launch)
        await store.refresh(.manual)
        await store.settleNotifications()
        #expect(store.ledger.fired.isEmpty)
        #expect(state.load().ledger.fired.isEmpty)
    }

    private func makeStore(_ readings: [Result<Reading, FetchError>], _ clock: Clock) -> UsageStore {
        UsageStore(providers: [ScriptedProvider(.gemini, readings)],
                   stateStore: StateStore(url: testFolder.appendingPathComponent("wane-dl-\(UUID().uuidString)/state.json")),
                   interval: 300, now: { clock.now })
    }

    @Test func failedDeliveryIsRetriedOnTheNextRefreshAndSentOnce() async {
        let clock = Clock()
        let store = makeStore([gemini(0.3, clock), gemini(0.18, clock)], clock)
        var attempts: [String] = []
        store.notifications(thresholds: { [0.2, 0.05] }, deliver: { attempts.append($0.title); return attempts.count > 1 })
        for _ in 0..<4 {
            await store.refresh(.manual)
            await store.settleNotifications()
        }
        #expect(attempts == ["Gemini weekly at 18%", "Gemini weekly at 18%"])
        #expect(store.ledger.fired.count == 1)
    }

    /// The reset shows in one step only, so a "back" that failed must be remembered.
    @Test func failedBackIsRetried() async {
        let clock = Clock()
        let reset = clock.now.addingTimeInterval(600)
        func session(_ remaining: Double, _ end: Date) -> Result<Reading, FetchError> {
            .success(Reading(provider: .gemini, plan: nil, windows: [
                Window(kind: .session, remaining: remaining, resetsAt: end, duration: 5 * 3600)], fetchedAt: clock.now))
        }
        let next = reset.addingTimeInterval(5 * 3600)
        let store = makeStore([session(0.3, reset), session(0.04, reset), session(1, next), session(0.99, next)], clock)
        var attempts: [NotificationEvent] = []
        store.notifications(thresholds: { [0.2, 0.05] }, deliver: { attempts.append($0); return attempts.count != 2 })
        for _ in 0..<5 {
            await store.refresh(.manual)
            await store.settleNotifications()
            clock.advance(400)
        }
        #expect(attempts.map(\.title) == ["Gemini 5h at 4%", "Gemini 5h window is back", "Gemini 5h window is back"])
        #expect(attempts.last?.body == "99% now. It was at 4% before the reset.")
    }

    @Test func refreshWhileADeliveryIsPendingDoesNotSendTwice() async {
        let clock = Clock()
        let store = makeStore([gemini(0.3, clock), gemini(0.18, clock)], clock)
        var attempts = 0
        var released = false
        store.notifications(thresholds: { [0.2, 0.05] }, deliver: { _ in
            attempts += 1
            while !released { await Task.yield() }
            return true
        })
        await store.refresh(.manual)
        await store.refresh(.manual)
        while attempts == 0 { await Task.yield() }
        await store.refresh(.manual)
        released = true
        await store.settleNotifications()
        await store.refresh(.manual)
        await store.settleNotifications()
        #expect(attempts == 1)
    }

    /// The first reading after install, and after a source is turned on, alerts nothing: not then
    /// and not at the next refresh.
    @Test func firstReadingAfterInstallOrEnablingIsSilent() async {
        let clock = Clock()
        let store = makeStore([gemini(0.15, clock)], clock)
        var titles: [String] = []
        store.notifications(thresholds: { [0.2, 0.05] }, deliver: { titles.append($0.title); return true })
        await store.refresh(.launch)
        await store.refresh(.manual)
        await store.settleNotifications()
        #expect(titles.isEmpty)

        // Off for a few cycles, then on again while already low.
        let later = Clock()
        let again = makeStore([gemini(0.9, later), gemini(0.15, later), gemini(0.15, later), gemini(0.04, later)], later)
        again.notifications(thresholds: { [0.2, 0.05] }, deliver: { titles.append($0.title); return true })
        await again.refresh(.launch)
        again.enabled.remove(.gemini)
        again.enable(.gemini)
        await again.refresh(.manual)
        await again.refresh(.manual)
        await again.settleNotifications()
        #expect(titles.isEmpty)
        await again.refresh(.manual)
        await again.settleNotifications()
        #expect(titles == ["Gemini weekly at 4%"])
    }

    private func session(_ remaining: Double, resetsIn minutes: Double, _ clock: Clock) -> Result<Reading, FetchError> {
        .success(Reading(provider: .gemini, plan: nil, windows: [
            Window(kind: .session, remaining: remaining, resetsAt: clock.now.addingTimeInterval(minutes * 60), duration: 5 * 3600),
        ], fetchedAt: clock.now))
    }

    /// A build that alerted only on a step between two readings left low windows without a key.
    @Test func updateDoesNotAnnounceWhatWasAlreadyLow() async throws {
        let clock = Clock()
        let state = StateStore(url: testFolder.appendingPathComponent("wane-dl-\(UUID().uuidString)/state.json"))
        try FileManager.default.createDirectory(at: state.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let stored = String(decoding: try JSONEncoder.wane.encode(try session(0.15, resetsIn: 200, clock).get()), as: UTF8.self)
        try Data((#"{"paused":[],"ledger":{"fired":{}},"lastGood":{"gemini":"# + stored + "}}").utf8).write(to: state.url)
        var titles: [String] = []
        let store = UsageStore(providers: [ScriptedProvider(.gemini, [session(0.15, resetsIn: 200, clock), session(0.04, resetsIn: 200, clock)])],
                               stateStore: state, interval: 300, now: { clock.now })
        store.notifications(thresholds: { [0.2, 0.05] }, deliver: { titles.append($0.title); return true })
        await store.refresh(.launch)
        await store.settleNotifications()
        #expect(titles.isEmpty)
        await store.refresh(.manual)
        await store.settleNotifications()
        #expect(titles == ["Gemini 5h at 4%"])
    }

    /// Only the update is silent: an alert that failed before a quit is still due after it.
    @Test func failedAlertIsStillDueAfterARelaunch() async {
        let clock = Clock()
        let state = StateStore(url: testFolder.appendingPathComponent("wane-dl-\(UUID().uuidString)/state.json"))
        var titles: [String] = []
        for delivers in [false, true] {
            let store = UsageStore(providers: [ScriptedProvider(.gemini, [session(delivers ? 0.15 : 0.3, resetsIn: 200, clock),
                                                                          session(0.15, resetsIn: 200, clock)])],
                                   stateStore: state, interval: 300, now: { clock.now })
            store.notifications(thresholds: { [0.2, 0.05] }, deliver: { titles.append($0.title); return delivers })
            for _ in 0..<2 {
                await store.refresh(.manual)
                await store.settleNotifications()
            }
        }
        #expect(titles == ["Gemini 5h at 15%", "Gemini 5h at 15%"])
    }

    @Test func movingResetTimeKeepsTheFirstReadingSilent() async {
        let clock = Clock()
        let store = makeStore([session(0.15, resetsIn: 200, clock), session(0.15, resetsIn: 202, clock),
                               session(0.14, resetsIn: 204, clock)], clock)
        var titles: [String] = []
        store.notifications(thresholds: { [0.2, 0.05] }, deliver: { titles.append($0.title); return true })
        for _ in 0..<3 {
            await store.refresh(.manual)
            await store.settleNotifications()
        }
        #expect(titles.isEmpty)
    }

    /// An early reset, seen as the window above the threshold with a later reset, ends that silence.
    @Test func lowAfterAnEarlyResetAlertsDespiteTheBaseline() async {
        let clock = Clock()
        let store = makeStore([session(0.15, resetsIn: 200, clock), session(1, resetsIn: 300, clock),
                               session(0.12, resetsIn: 300, clock)], clock)
        var titles: [String] = []
        store.notifications(thresholds: { [0.2, 0.05] }, deliver: { titles.append($0.title); return true })
        for _ in 0..<4 {
            await store.refresh(.manual)
            await store.settleNotifications()
        }
        #expect(titles == ["Gemini 5h at 12%"])
    }

    @Test func movingResetTimeDuringADeliveryDoesNotSendTwice() async {
        let clock = Clock()
        let store = makeStore([session(0.3, resetsIn: 200, clock), session(0.18, resetsIn: 200, clock),
                               session(0.18, resetsIn: 202, clock)], clock)
        var attempts = 0
        var released = false
        store.notifications(thresholds: { [0.2, 0.05] }, deliver: { _ in
            attempts += 1
            while !released { await Task.yield() }
            return true
        })
        await store.refresh(.manual)
        await store.refresh(.manual)
        while attempts == 0 { await Task.yield() }
        await store.refresh(.manual)
        released = true
        await store.settleNotifications()
        #expect(attempts == 1)
    }

    @Test func ledgerOnDiskStopsARepeatAfterRelaunch() async throws {
        let clock = Clock()
        let state = StateStore(url: testFolder.appendingPathComponent("wane-dl-\(UUID().uuidString)/state.json"))
        var delivered: [String] = []
        let first = UsageStore(providers: [ScriptedProvider(.gemini, [gemini(0.3, clock), gemini(0.18, clock)])],
                               stateStore: state, interval: 300, now: { clock.now })
        first.notifications(thresholds: { [0.2, 0.05] }, deliver: { delivered.append($0.title); return true })
        await first.refresh(.launch)
        await first.refresh(.manual)
        await first.settleNotifications()
        #expect(delivered == ["Gemini weekly at 18%"])

        // The same crossing again after a relaunch: previous 30% (a stale last reading) and now 18%.
        try state.update(now: clock.now) { $0.lastGood[.gemini] = try gemini(0.3, clock).get() }
        let second = UsageStore(providers: [ScriptedProvider(.gemini, [gemini(0.18, clock)])],
                                stateStore: state, interval: 300, now: { clock.now })
        second.notifications(thresholds: { [0.2, 0.05] }, deliver: { delivered.append($0.title); return true })
        await second.refresh(.launch)
        await second.settleNotifications()
        #expect(delivered == ["Gemini weekly at 18%"])
    }
}
