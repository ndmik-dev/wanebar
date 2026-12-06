import Foundation
import WaneCore

/// `WANE_SAMPLE=1`: the mockup's numbers, no providers, ⌘1…⌘4 switch the scene (plan Task 10).
@MainActor
enum SampleData {
    enum Scene: Int, CaseIterable {
        case normal = 1, low, staleAndError, empty
    }

    static let now = Date()
    private static let week: TimeInterval = 7 * 86400
    private static let session: TimeInterval = 5 * 3600

    static func store() -> UsageStore {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("wane-sample-\(UUID().uuidString).json")
        let store = UsageStore(providers: [], stateStore: StateStore(url: url), interval: 300, now: { now })
        apply(.low, to: store)
        return store
    }

    static func apply(_ scene: Scene, to store: UsageStore) {
        switch scene {
        case .normal: store.loadSample(states(geminiWeek: 0.64), paused: [])
        case .low: store.loadSample(states(geminiWeek: 0.18), paused: [])
        case .staleAndError:
            var states = states(geminiWeek: 0.18)
            states[.codex]?.lastGood?.fetchedAt = now.addingTimeInterval(-47 * 60)
            states[.codex]?.error = .timedOut
            states[.codex]?.nextAttempt = now.addingTimeInterval(4 * 60)
            states[.gemini] = ProviderState()
            states[.gemini]?.error = .signedOut
            store.loadSample(states, paused: [])
        case .empty: store.loadSample([:], paused: [])
        }
    }

    private static func window(_ kind: WindowKind, _ remaining: Double, elapsed: Double) -> WaneCore.Window {
        let duration = kind == .weekly ? week : kind == .monthly ? 31 * 86400 : session
        return WaneCore.Window(kind: kind, remaining: remaining, resetsAt: now.addingTimeInterval(duration * (1 - elapsed)),
                      duration: duration)
    }

    private static func states(geminiWeek: Double) -> [Provider: ProviderState] {
        [
            .claude: ProviderState(lastGood: Reading(provider: .claude, plan: "Max", windows: [
                window(.session, 0.94, elapsed: 1 - 108.0 / 300), window(.weekly, 0.94, elapsed: 0.17),
            ], fetchedAt: now.addingTimeInterval(-120))),
            .codex: ProviderState(lastGood: Reading(provider: .codex, plan: "Team", windows: [
                window(.session, 0.92, elapsed: 1 - 146.0 / 300), window(.weekly, 0.58, elapsed: 0.37),
            ], fetchedAt: now.addingTimeInterval(-120))),
            .gemini: ProviderState(lastGood: Reading(provider: .gemini, plan: "Antigravity", windows: [
                window(.session, 0.96, elapsed: 1 - 186.0 / 300), window(.weekly, geminiWeek, elapsed: 0.57),
            ], fetchedAt: now.addingTimeInterval(-120))),
            .opencode: ProviderState(lastGood: Reading(provider: .opencode, plan: "Go", windows: [
                window(.session, 0.81, elapsed: 1 - 250.0 / 300), window(.weekly, 0.79, elapsed: 0.86),
                window(.monthly, 0.90, elapsed: 0.1),
            ], fetchedAt: now.addingTimeInterval(-120))),
            .venice: ProviderState(lastGood: Reading(provider: .venice, plan: nil, windows: [],
                                                     balance: Balance(usd: 24.428443, diem: 0), fetchedAt: now.addingTimeInterval(-120))),
        ]
    }
}
