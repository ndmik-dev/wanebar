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
            "Codex   5h  92%  resets today 2:26 pm",
            "Gemini  -     -  Signed out of the Antigravity CLI. Sign in again from T3 Code.",
        ])
    }

    @Test func veniceBalanceLine() {
        let venice = Reading(provider: .venice, plan: nil, windows: [], balance: Balance(usd: 24.428443, diem: 0), fetchedAt: now)
        let lines = Snapshot(readings: [venice]).lines(style: TextStyle(timeZone: TimeZone(identifier: "UTC")!), now: now)
        #expect(lines == ["Venice  USD  $24.42  balance"])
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

    @Test func corruptStateIsEmpty() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("wane-state-\(UUID().uuidString).json")
        try Data("{ nope".utf8).write(to: url)
        #expect(StateStore(url: url).load() == PersistedState())
    }
}
