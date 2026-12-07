import Foundation
import Testing
@testable import WaneCore

@Suite struct MenuBarModelTests {
    private let now = Date(timeIntervalSince1970: 1_796_040_000)

    private func state(_ provider: Provider, _ remainings: Double...) -> ProviderState {
        ProviderState(lastGood: Reading(provider: provider, plan: nil, windows: remainings.map {
            Window(kind: .weekly, remaining: $0, resetsAt: nil, duration: nil)
        }, fetchedAt: now))
    }

    private var states: [Provider: ProviderState] {
        [.claude: state(.claude, 0.94, 0.97), .codex: state(.codex, 0.92, 0.58), .gemini: state(.gemini, 0.96, 0.18)]
    }

    @Test func barsUseTightestWindowInFixedOrder() {
        var all = states
        all[.opencode] = state(.opencode, 0.87, 0.82)
        let model = MenuBarModel(states: all, enabled: Set(Provider.allCases), stale: [])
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

    @Test func nothingKnown() {
        let model = MenuBarModel(states: [:], enabled: Set(Provider.allCases), stale: [])
        #expect(model.bars == [GaugeBar(level: nil), GaugeBar(level: nil), GaugeBar(level: nil), GaugeBar(level: nil)])
        #expect(model.accessibilityLabel == "WaneBar: no limits known yet")
    }
}
