import Foundation
import WaneCore

/// `WANE_SAMPLE=1`: the mockup's numbers, no providers, ⌘1…⌘5 switch the scene (plan 1 Task 10,
/// plan 2 Task 7).
@MainActor
enum SampleData {
    enum Scene: Int, CaseIterable {
        case normal = 1, low, staleAndError, empty, accounts
    }

    private static let personal = SourceID(.codex, account: "3fa9c2d1")

    private static var twoCodex: Accounts {
        var accounts = Accounts()
        accounts.defaultLabels[.codex] = "Work"
        accounts.extra = [Account(id: "3fa9c2d1", provider: .codex, label: "Personal", home: "~/.codex-personal")]
        return accounts
    }

    static let now = Date()
    private static let week: TimeInterval = 7 * 86400
    private static let session: TimeInterval = 5 * 3600

    static func store() -> UsageStore {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("wane-sample-\(UUID().uuidString).json")
        let store = UsageStore(providers: [], stateStore: StateStore(url: url), interval: 300, now: { now })
        store.loadSample(states(geminiWeek: 0.18), paused: [])
        return store
    }

    static func apply(_ scene: Scene, to model: AppModel) {
        let store = model.store
        model.loadSample(scene == .accounts ? twoCodex : Accounts())
        let refill = now.addingTimeInterval(8 * 86400)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        model.setKreaRenewal(scene == .normal ? MonthlyRenewal(day: calendar.component(.day, from: refill)) : nil)
        switch scene {
        case .normal:
            var states = states(geminiWeek: 0.64)
            states[.krea]?.lastGood?.windows = [
                WaneCore.Window(kind: .monthly, remaining: 0.27, resetsAt: refill,
                                duration: 31 * 86400, dayOnly: true),
            ]
            store.loadSample(states, paused: [])
        case .low: store.loadSample(states(geminiWeek: 0.18), paused: [])
        case .staleAndError:
            var states = states(geminiWeek: 0.18)
            states[.codex]?.lastGood?.fetchedAt = now.addingTimeInterval(-47 * 60)
            states[.codex]?.error = .timedOut
            states[.codex]?.nextAttempt = now.addingTimeInterval(4 * 60)
            states[.gemini] = ProviderState()
            states[.gemini]?.error = .signedOut
            states[.anthropic] = ProviderState()
            states[.anthropic]?.error = .noOrganization
            states[.krea] = ProviderState()
            states[.krea]?.error = .signedOut
            store.loadSample(states, paused: [])
        case .empty: store.loadSample([:], paused: [])
        case .accounts:
            var states = states(geminiWeek: 0.64)
            states[.codex] = ProviderState(lastGood: Reading(provider: .codex, plan: "Team", windows: [
                window(.session, 0.32, elapsed: 1 - 146.0 / 300), window(.weekly, 0.04, elapsed: 0.37),
            ], fetchedAt: now.addingTimeInterval(-120)))
            states[personal] = ProviderState(lastGood: Reading(provider: .codex, account: personal.account, plan: "Plus", windows: [
                window(.session, 1.0, elapsed: 1 - 291.0 / 300), window(.weekly, 0.99, elapsed: 0.05),
            ], fetchedAt: now.addingTimeInterval(-120)))
            store.loadSample(states, paused: [])
        }
    }

    private static func window(_ kind: WindowKind, _ remaining: Double, elapsed: Double) -> WaneCore.Window {
        let duration = kind == .weekly ? week : kind == .monthly ? 31 * 86400 : session
        return WaneCore.Window(kind: kind, remaining: remaining, resetsAt: now.addingTimeInterval(duration * (1 - elapsed)),
                      duration: duration)
    }

    private static func states(geminiWeek: Double) -> [SourceID: ProviderState] {
        [
            .claude: ProviderState(lastGood: Reading(provider: .claude, plan: "Max", windows: [
                window(.session, 0.94, elapsed: 1 - 108.0 / 300), window(.weekly, 0.94, elapsed: 0.17),
            ], fetchedAt: now.addingTimeInterval(-120))),
            .codex: ProviderState(lastGood: Reading(provider: .codex, plan: "Team", windows: [
                window(.session, 0.92, elapsed: 1 - 146.0 / 300), window(.weekly, 0.58, elapsed: 0.37),
            ], fetchedAt: now.addingTimeInterval(-120))),
            .gemini: ProviderState(lastGood: Reading(provider: .gemini, plan: "Antigravity", windows: [
                window(.session, 1.0, elapsed: 1 - 186.0 / 300), window(.weekly, geminiWeek, elapsed: 0.57),
            ], fetchedAt: now.addingTimeInterval(-120))),
            .opencode: ProviderState(lastGood: Reading(provider: .opencode, plan: "Go", windows: [
                window(.session, 0.81, elapsed: 1 - 250.0 / 300), window(.weekly, 0.79, elapsed: 0.86),
                window(.monthly, 0.90, elapsed: 0.1),
            ], fetchedAt: now.addingTimeInterval(-120))),
            .anthropic: ProviderState(lastGood: Reading(provider: .anthropic, plan: nil, windows: [
                WaneCore.Window(kind: .monthly, remaining: 0.72, resetsAt: now.addingTimeInterval(18 * 86400),
                                duration: 31 * 86400, dayOnly: true),
            ], balance: Balance(usd: 72.40, diem: 0, asOf: now.addingTimeInterval(-3 * 3600)), fetchedAt: now.addingTimeInterval(-120))),
            .krea: ProviderState(lastGood: Reading(provider: .krea, plan: "Individual Pro", windows: [
                WaneCore.Window(kind: .monthly, remaining: 0.27, resetsAt: nil, duration: nil),
            ], units: 5_650, planUnits: 5_400, fetchedAt: now.addingTimeInterval(-120))),
            .venice: ProviderState(lastGood: Reading(provider: .venice, plan: nil, windows: [],
                                                     balance: Balance(usd: 25, diem: 0), fetchedAt: now.addingTimeInterval(-120))),
        ]
    }
}
