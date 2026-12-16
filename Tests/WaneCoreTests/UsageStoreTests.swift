import Foundation
import Testing
@testable import WaneCore

/// A provider whose answers the test scripts, and which can be held mid-fetch.
final class ScriptedProvider: UsageProvider, @unchecked Sendable {
    let provider: Provider
    let source: SourceID
    private let lock = NSLock()
    private var results: [Result<Reading, FetchError>]
    private var gate: CheckedContinuation<Void, Never>?
    private var holding = false
    private var count = 0

    init(_ provider: Provider, account: String? = nil, _ results: [Result<Reading, FetchError>]) {
        self.provider = provider
        self.source = SourceID(provider, account: account)
        self.results = results
    }

    var calls: Int { lock.withLock { count } }

    func hold() { lock.withLock { holding = true } }

    func release() {
        let pending = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            holding = false
            defer { gate = nil }
            return gate
        }
        pending?.resume()
    }

    func fetch() async -> Result<Reading, FetchError> {
        let wait = lock.withLock { count += 1; return holding }
        if wait { await withCheckedContinuation { continuation in lock.withLock { gate = continuation } } }
        return lock.withLock { results.count > 1 ? results.removeFirst() : results[0] }
    }
}

@MainActor
final class Clock {
    var now = Date(timeIntervalSince1970: 1_796_040_000)
    func advance(_ seconds: TimeInterval) { now = now.addingTimeInterval(seconds) }
}

@MainActor
private func reading(_ provider: Provider, _ remaining: Double, at date: Date) -> Result<Reading, FetchError> {
    .success(Reading(provider: provider, plan: nil, windows: [
        Window(kind: .weekly, remaining: remaining, resetsAt: date.addingTimeInterval(86400), duration: 7 * 86400),
    ], fetchedAt: date))
}

private func tempStore() -> StateStore {
    StateStore(url: FileManager.default.temporaryDirectory.appendingPathComponent("wane-store-\(UUID().uuidString)/state.json"))
}

@MainActor
@Suite struct UsageStoreTests {
    private func makeStore(_ providers: [ScriptedProvider], clock: Clock, state: StateStore = tempStore()) -> UsageStore {
        UsageStore(providers: providers, stateStore: state, interval: 300, now: { clock.now })
    }

    @Test func corruptCacheKeepsThePauseUntilResume() async throws {
        let disk = tempStore()
        try disk.update { $0.paused.insert(.gemini) }
        try Data("{".utf8).write(to: disk.url)
        let fake = ScriptedProvider(.gemini, [.failure(.signedOut)])
        let store = makeStore([fake], clock: Clock(), state: disk)
        await store.refresh(.manual)
        #expect(fake.calls == 0)
        #expect(store.paused == [.gemini])
        store.resume(.gemini)
        #expect(disk.load().paused.isEmpty)
        await store.refresh(.manual)
        #expect(fake.calls == 1)
    }

    @Test func intervalChangePreservesRetryAndReschedulesSuccess() async {
        let clock = Clock()
        let ok = ScriptedProvider(.codex, [reading(.codex, 0.7, at: clock.now)])
        let retry = ScriptedProvider(.claude, [.failure(.timedOut)])
        let store = makeStore([ok, retry], clock: clock)
        store.interval = 900
        await store.refresh(.launch)
        store.interval = 120
        clock.advance(60)
        await store.refresh(.tick)
        #expect(retry.calls == 2)
        #expect(ok.calls == 1)
        clock.advance(60)
        await store.refresh(.tick)
        #expect(ok.calls == 2)
        store.interval = 900
        clock.advance(130)
        await store.refresh(.tick)
        #expect(ok.calls == 2)
    }

    @Test func failureKeepsLastGoodAndOthersStillAnswer() async {
        let clock = Clock()
        let claude = ScriptedProvider(.claude, [reading(.claude, 0.9, at: clock.now), .failure(.timedOut)])
        let codex = ScriptedProvider(.codex, [reading(.codex, 0.5, at: clock.now)])
        let store = makeStore([claude, codex], clock: clock)
        await store.refresh(.manual)
        clock.advance(400)
        await store.refresh(.manual)
        #expect(store.states[.claude]?.lastGood?.windows.first?.remaining == 0.9)
        #expect(store.states[.claude]?.error == .timedOut)
        #expect(store.states[.codex]?.error == nil)
        #expect(store.states[.codex]?.lastGood != nil)
    }

    @Test func backoffAfterFailures() async {
        let clock = Clock()
        let claude = ScriptedProvider(.claude, [.failure(.exited)])
        let store = makeStore([claude], clock: clock)
        store.interval = 900
        let start = clock.now
        await store.refresh(.launch)
        #expect(store.states[.claude]?.nextAttempt == start.addingTimeInterval(60))
        clock.now = start.addingTimeInterval(60)
        await store.refresh(.tick)
        #expect(store.states[.claude]?.nextAttempt == clock.now.addingTimeInterval(120))
        clock.advance(120)
        await store.refresh(.tick)
        #expect(store.states[.claude]?.nextAttempt == clock.now.addingTimeInterval(300))
        clock.advance(300)
        await store.refresh(.tick)
        // After the third retry: back to the normal interval.
        #expect(store.states[.claude]?.nextAttempt == clock.now.addingTimeInterval(900))
        #expect(claude.calls == 4)
    }

    @Test func tickAsksOnlyDueProviders() async {
        let clock = Clock()
        let claude = ScriptedProvider(.claude, [reading(.claude, 0.9, at: clock.now)])
        let store = makeStore([claude], clock: clock)
        await store.refresh(.launch)
        clock.advance(100)
        await store.refresh(.tick)
        #expect(claude.calls == 1)
        clock.advance(200)
        await store.refresh(.tick)
        #expect(claude.calls == 2)
    }

    @Test func popoverRefreshesOnlyWhenOlderThanAMinute() async {
        let clock = Clock()
        let claude = ScriptedProvider(.claude, [reading(.claude, 0.9, at: clock.now)])
        let store = makeStore([claude], clock: clock)
        await store.refresh(.launch)
        clock.advance(30)
        await store.refresh(.popoverOpened)
        #expect(claude.calls == 1)
        clock.advance(40)
        await store.refresh(.popoverOpened)
        #expect(claude.calls == 2)
    }

    @Test func oneRequestInFlightPerProvider() async {
        let clock = Clock()
        let claude = ScriptedProvider(.claude, [reading(.claude, 0.9, at: clock.now)])
        claude.hold()
        let store = makeStore([claude], clock: clock)
        let first = Task { await store.refresh(.manual) }
        while claude.calls == 0 { await Task.yield() }
        #expect(store.refreshing == [.claude])
        await store.refresh(.manual)
        await store.refresh(.wake)
        #expect(claude.calls == 1)
        claude.release()
        await first.value
        #expect(store.refreshing.isEmpty)
    }

    @Test func staleAfterTwiceTheIntervalOrFifteenMinutes() async {
        let clock = Clock()
        let claude = ScriptedProvider(.claude, [reading(.claude, 0.9, at: clock.now), .failure(.exited)])
        let store = makeStore([claude], clock: clock)
        await store.refresh(.launch)
        clock.advance(15 * 60)
        #expect(!store.isStale(.claude))
        clock.advance(1)
        #expect(store.isStale(.claude))
    }

    /// The clock set back by hours: the schedule must not wait for the old future time,
    /// and a reading "from the future" is not fresh.
    @Test func clockSetBackKeepsRefreshingAndDimsTheReading() async {
        let clock = Clock()
        let claude = ScriptedProvider(.claude, [reading(.claude, 0.9, at: clock.now), reading(.claude, 0.8, at: clock.now)])
        let store = makeStore([claude], clock: clock)
        await store.refresh(.launch)
        clock.advance(-3 * 3600)
        #expect(store.isStale(.claude))
        await store.refresh(.tick)
        #expect(claude.calls == 2)
    }

    @Test func disabledProviderIsNotAsked() async {
        let clock = Clock()
        let claude = ScriptedProvider(.claude, [reading(.claude, 0.9, at: clock.now)])
        let store = makeStore([claude], clock: clock)
        store.enabled = []
        await store.refresh(.manual)
        #expect(claude.calls == 0)
    }

    @Test func persistsReadingsAndPausesAcrossRelaunch() async throws {
        let clock = Clock()
        let state = tempStore()
        let claude = ScriptedProvider(.claude, [reading(.claude, 0.42, at: clock.now)])
        let gemini = ScriptedProvider(.gemini, [.failure(.guardTripped)])
        let first = makeStore([claude, gemini], clock: clock, state: state)
        await first.refresh(.launch)
        #expect(first.paused == [.gemini])

        let again = ScriptedProvider(.gemini, [reading(.gemini, 1, at: clock.now)])
        let second = makeStore([ScriptedProvider(.claude, [.failure(.exited)]), again], clock: clock, state: state)
        #expect(second.states[.claude]?.lastGood?.windows.first?.remaining == 0.42)
        await second.refresh(.manual)
        #expect(again.calls == 0)
        #expect(second.states[.gemini]?.error == .guardTripped)
        second.resume(.gemini)
        await second.refresh(.manual)
        #expect(again.calls == 1)
        #expect(second.paused.isEmpty)
    }

    @Test func stateFileHoldsNoRawOutputOrAccountData() async throws {
        let clock = Clock()
        let state = tempStore()
        let claude = ScriptedProvider(.claude, [ClaudeParser.usage(try fixture("claude-get-usage.json"), now: clock.now)])
        let codex = ScriptedProvider(.codex, [CodexParser.rateLimits(try fixture("codex-rate-limits.json"), now: clock.now)])
        let store = makeStore([claude, codex], clock: clock, state: state)
        await store.refresh(.launch)
        let text = try String(contentsOf: state.url, encoding: .utf8)
        for banned in ["account", "email", "org", "RateLimitResetCredit", "00000000-0000"] {
            #expect(!text.contains(banned), "\(banned) leaked")
        }
        #expect(text.contains("\"claude\""))
    }
}

@MainActor
@Suite struct StoreNotificationTests {
    @Test func ledgerSurvivesRelaunchSoNothingRepeats() async throws {
        let clock = Clock()
        let state = StateStore(url: FileManager.default.temporaryDirectory.appendingPathComponent("wane-store-\(UUID().uuidString)/state.json"))
        let reset = clock.now.addingTimeInterval(3 * 86400)
        func gemini(_ remaining: Double) -> Result<Reading, FetchError> {
            .success(Reading(provider: .gemini, plan: nil, windows: [
                Window(kind: .weekly, remaining: remaining, resetsAt: reset, duration: 7 * 86400)], fetchedAt: clock.now))
        }
        var fired: [String] = []
        let first = UsageStore(providers: [ScriptedProvider(.gemini, [gemini(0.3), gemini(0.18)])], stateStore: state,
                               interval: 300, now: { clock.now })
        first.onReading = { previous, current in
            for event in first.notificationEvents(previous: previous, current: current, thresholds: [0.2, 0.05]) {
                fired.append(event.title)
                first.markNotified(event)
            }
        }
        await first.refresh(.launch)
        await first.refresh(.manual)
        #expect(fired == ["Gemini weekly at 18%"])

        // Relaunch: the previous reading (18%) and the ledger come from disk.
        let second = UsageStore(providers: [ScriptedProvider(.gemini, [gemini(0.17)])], stateStore: state,
                                interval: 300, now: { clock.now })
        second.onReading = { previous, current in
            fired += second.notificationEvents(previous: previous, current: current, thresholds: [0.2, 0.05]).map(\.title)
        }
        await second.refresh(.launch)
        #expect(fired == ["Gemini weekly at 18%"])
    }
}
