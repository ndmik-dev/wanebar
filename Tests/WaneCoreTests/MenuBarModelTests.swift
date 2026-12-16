import Foundation
import Testing
@testable import WaneCore

@Suite struct MenuBarModelTests {
    private let now = Date(timeIntervalSince1970: 1_796_040_000)

    private func state(_ provider: Provider, account: String? = nil, _ remainings: Double...) -> ProviderState {
        ProviderState(lastGood: Reading(provider: provider, account: account, plan: nil, windows: remainings.map {
            Window(kind: .weekly, remaining: $0, resetsAt: nil, duration: nil)
        }, fetchedAt: now))
    }

    private var states: [SourceID: ProviderState] {
        [.claude: state(.claude, 0.94, 0.97), .codex: state(.codex, 0.92, 0.58), .gemini: state(.gemini, 0.96, 0.18)]
    }

    @Test func barsUseTightestWindowInFixedOrder() {
        var all = states
        all[.opencode] = state(.opencode, 0.87, 0.82)
        let model = MenuBarModel(states: all, enabled: Set(Accounts().sources), stale: [])
        #expect(model.bars == [GaugeBar(level: 0.94), GaugeBar(level: 0.58), GaugeBar(level: 0.18), GaugeBar(level: 0.82)])
        #expect(model.accessibilityLabel == "WaneBar: Claude 94%, Codex 58%, Gemini 18%, OpenCode 82% left")
    }

    /// Venice has a balance, not a fraction: no bar, but the label speaks it.
    @Test func veniceIsSpokenNotDrawn() {
        var all = states
        all[.venice] = ProviderState(lastGood: Reading(provider: .venice, plan: nil, windows: [],
                                                       balance: Balance(usd: 25, diem: 0), fetchedAt: now))
        let model = MenuBarModel(states: all, enabled: [.claude, .venice], stale: [])
        #expect(model.bars.count == 4)
        #expect(model.accessibilityLabel == "WaneBar: Claude 94% left, Venice $25.00")
    }

    @Test func disabledMissingAndStale() {
        var partial = states
        partial[.codex] = ProviderState()
        let model = MenuBarModel(states: partial, enabled: [.claude, .codex], stale: [.claude])
        #expect(model.bars == [GaugeBar(level: 0.94, stale: true), GaugeBar(level: nil), GaugeBar(level: nil), GaugeBar(level: nil)])
        #expect(model.accessibilityLabel == "WaneBar: Claude 94% left, Codex unknown")
    }

    private var twoCodex: Accounts {
        var accounts = Accounts()
        accounts.defaultLabels[.codex] = "Work"
        accounts.extra = [Account(id: "3fa9c2d1", provider: .codex, label: "Personal", home: "~/.codex-personal")]
        return accounts
    }
    private let personal = SourceID(.codex, account: "3fa9c2d1")

    /// The bar answers "is anything running low?": the least left across the accounts.
    @Test func severalAccountsShowTheLeast() {
        var all = states
        all[.codex] = state(.codex, 0.32, 0.04)
        all[personal] = state(.codex, account: "3fa9c2d1", 1.0, 0.99)
        let model = MenuBarModel(states: all, enabled: [.claude, .codex, personal], stale: [], accounts: twoCodex)
        #expect(model.bars[1] == GaugeBar(level: 0.04))
        #expect(model.accessibilityLabel == "WaneBar: Claude 94%, Codex Work 4%, Codex Personal 99% left")
    }

    @Test func oneAccountUnknownOrStaleDimsTheBar() {
        var all = states
        all[personal] = state(.codex, account: "3fa9c2d1", 1.0, 0.99)
        let unknown = MenuBarModel(states: all.merging([.codex: ProviderState()]) { $1 }, enabled: [.codex, personal],
                                   stale: [], accounts: twoCodex)
        #expect(unknown.bars[1] == GaugeBar(level: 0.99, stale: true))
        #expect(unknown.accessibilityLabel == "WaneBar: Codex Work unknown, Codex Personal 99% left")
        let stale = MenuBarModel(states: all, enabled: [.codex, personal], stale: [personal], accounts: twoCodex)
        #expect(stale.bars[1] == GaugeBar(level: 0.58, stale: true))
    }

    @Test func disabledAccountDoesNotCount() {
        var all = states
        all[personal] = state(.codex, account: "3fa9c2d1", 0.01)
        let model = MenuBarModel(states: all, enabled: [.codex], stale: [], accounts: twoCodex)
        #expect(model.bars[1] == GaugeBar(level: 0.58))
        #expect(model.accessibilityLabel == "WaneBar: Codex Work 58% left")
    }

    @Test func nothingKnown() {
        let model = MenuBarModel(states: [:], enabled: Set(Accounts().sources), stale: [])
        #expect(model.bars == [GaugeBar(level: nil), GaugeBar(level: nil), GaugeBar(level: nil), GaugeBar(level: nil)])
        #expect(model.accessibilityLabel == "WaneBar: no limits known yet")
    }
}
