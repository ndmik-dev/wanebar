import Foundation
import Testing
@testable import WaneCore

private let now = Date(timeIntervalSince1970: 1_796_040_000)

@Suite(.serialized) struct StateUpdateTests {
    private func store() -> StateStore {
        StateStore(url: FileManager.default.temporaryDirectory.appendingPathComponent("wane-upd-\(UUID().uuidString)/state.json"))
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

    @Test func twoWindowsWithTheSameIdentityAreMatchedInOrder() {
        let ledger = NotificationLedger()
        let reset = now.addingTimeInterval(86400)
        let events = ledger.events(previous: codex([0.30, 0.04], resetsAt: reset), current: codex([0.18, 0.04], resetsAt: reset),
                                   thresholds: [0.2, 0.05], now: now, style: TextStyle(timeZone: utc))
        #expect(events.count == 1)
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
        let state = StateStore(url: FileManager.default.temporaryDirectory.appendingPathComponent("wane-dl-\(UUID().uuidString)/state.json"))
        let store = UsageStore(providers: [ScriptedProvider(.gemini, [gemini(0.3, clock), gemini(0.18, clock)])],
                               stateStore: state, interval: 300, now: { clock.now })
        store.notifications(thresholds: { [0.2, 0.05] }, deliver: { _ in false })
        await store.refresh(.launch)
        await store.refresh(.manual)
        await store.settleNotifications()
        #expect(store.ledger.fired.isEmpty)
        #expect(state.load().ledger.fired.isEmpty)
    }

    @Test func ledgerOnDiskStopsARepeatAfterRelaunch() async throws {
        let clock = Clock()
        let state = StateStore(url: FileManager.default.temporaryDirectory.appendingPathComponent("wane-dl-\(UUID().uuidString)/state.json"))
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
