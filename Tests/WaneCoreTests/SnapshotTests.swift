import Foundation
import Testing
@testable import WaneCore

@Suite struct SnapshotTests {
    private let now = Date(timeIntervalSince1970: 1_796_040_000)

    @Test func alignedLinesWithErrors() {
        let reading = Reading(provider: .codex, plan: "Team", windows: [
            Window(kind: .session, remaining: 0.92, resetsAt: now.addingTimeInterval(146 * 60), duration: 5 * 3600),
        ], fetchedAt: now)
        let snapshot = Snapshot(readings: [reading], errors: [.gemini: .signedOut, .claude: .timedOut])
        let lines = snapshot.lines(style: TextStyle(timeZone: TimeZone(identifier: "UTC")!), now: now)
        #expect(lines == [
            "Claude  -     -  The Claude CLI did not answer in time.",
            "Codex   5h  92%  resets in 2h 26m",
            "Gemini  -     -  Signed out of the Antigravity CLI. Sign in again by running agy.",
        ])
    }

    @Test func veniceBalanceLine() {
        let venice = Reading(provider: .venice, plan: nil, windows: [], balance: Balance(usd: 25, diem: 0), fetchedAt: now)
        let lines = Snapshot(readings: [venice]).lines(style: TextStyle(timeZone: TimeZone(identifier: "UTC")!), now: now)
        #expect(lines == ["Venice  USD  $25.00  balance"])
    }

    @Test func jsonHasCodesNotRawOutput() throws {
        let snapshot = Snapshot(readings: [], errors: [.gemini: .guardTripped])
        let json = String(decoding: try JSONEncoder().encode(snapshot), as: UTF8.self)
        #expect(json.contains(#""gemini":"guardTripped""#))
    }

    @Test func fetchRunsProvidersConcurrentlyAndKeepsOrder() async {
        struct Slow: UsageProvider {
            let provider: Provider
            let result: Result<Reading, FetchError>
            func fetch() async -> Result<Reading, FetchError> {
                try? await Task.sleep(nanoseconds: 300_000_000)
                return result
            }
        }
        let stamp = Date()
        let providers: [any UsageProvider] = [
            Slow(provider: .gemini, result: .success(Reading(provider: .gemini, plan: nil, windows: [], fetchedAt: stamp))),
            Slow(provider: .claude, result: .success(Reading(provider: .claude, plan: nil, windows: [], fetchedAt: stamp))),
            Slow(provider: .codex, result: .failure(.exited)),
        ]
        let started = Date()
        let snapshot = await Snapshot.fetch(providers)
        #expect(Date().timeIntervalSince(started) < 0.8)
        #expect(snapshot.readings.map(\.provider) == [.claude, .gemini])
        #expect(snapshot.errors == [.codex: .exited])
    }
}

/// Counts how often it was asked.
final class CountingProvider: UsageProvider, @unchecked Sendable {
    let provider: Provider
    let result: Result<Reading, FetchError>
    private let lock = NSLock()
    private var count = 0
    var calls: Int { lock.withLock { count } }

    init(_ provider: Provider, _ result: Result<Reading, FetchError>) {
        self.provider = provider
        self.result = result
    }

    func fetch() async -> Result<Reading, FetchError> {
        lock.withLock { count += 1 }
        return result
    }
}

@Suite struct PauseTests {
    @Test func trippedProviderIsNotAskedAgainAcrossRuns() async throws {
        let store = StateStore(url: FileManager.default.temporaryDirectory
            .appendingPathComponent("wane-state-\(UUID().uuidString)/state.json"))
        let gemini = CountingProvider(.gemini, .failure(.guardTripped))
        let codex = CountingProvider(.codex, .failure(.exited))

        // First run: the guard trips and the pause is saved.
        let (first, paused) = await Snapshot.fetch([gemini, codex], paused: store.load().paused)
        try store.save(PersistedState(paused: paused))
        #expect(first.errors[.gemini] == .guardTripped)
        #expect(gemini.calls == 1)

        // A later run (new process, fresh state load) does not start Gemini.
        let (second, stillPaused) = await Snapshot.fetch([gemini, codex], paused: store.load().paused)
        #expect(gemini.calls == 1)
        #expect(codex.calls == 2)
        #expect(second.errors[.gemini] == .guardTripped)
        #expect(stillPaused == [.gemini])
    }

    @Test func unreadableFieldDoesNotLiftAPause() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("wane-state-\(UUID().uuidString).json")
        let json = #"{"paused":["gemini","later"],"lastGood":42,"ledger":{"fired":{"k":"2026-11-30T12:00:00Z"}}}"#
        try Data(json.utf8).write(to: url)
        let state = StateStore(url: url).load()
        #expect(state.paused == [.gemini])
        #expect(state.lastGood.isEmpty)
        #expect(state.ledger.fired.keys.sorted() == ["k"])
    }

    /// One bad entry drops only itself: a null among the pauses, an unknown or unreadable reading.
    @Test func unreadableEntryDropsOnlyItself() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("wane-state-\(UUID().uuidString).json")
        let reading = Reading(provider: .claude, plan: "Max", windows: [
            Window(kind: .weekly, remaining: 0.5, resetsAt: nil, duration: nil)], fetchedAt: Date(timeIntervalSince1970: 1_800_000_000))
        let claude = String(decoding: try JSONEncoder.wane.encode(reading), as: UTF8.self)
        let json = #"{"paused":["gemini",null,7,"claude"],"lastGood":{"claude":"# + claude + #","zed":"# + claude + #","codex":42}}"#
        try Data(json.utf8).write(to: url)
        let state = StateStore(url: url).load()
        #expect(state.paused == [.gemini, .claude])
        #expect(state.lastGood == [.claude: reading])
    }

    @Test func corruptStateIsEmpty() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("wane-state-\(UUID().uuidString).json")
        try Data("{ nope".utf8).write(to: url)
        #expect(StateStore(url: url).load() == PersistedState())
    }
}
