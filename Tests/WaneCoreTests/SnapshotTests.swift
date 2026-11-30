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
            "Gemini  -     -  Signed out of the Antigravity CLI. Sign in again from T3 Code.",
        ])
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
