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
        let model = MenuBarModel(states: states, enabled: Set(Provider.allCases), stale: [], rule: .atOrBelow20)
        #expect(model.bars == [GaugeBar(level: 0.94), GaugeBar(level: 0.58), GaugeBar(level: 0.18)])
        #expect(model.number == "18%")
        #expect(model.accessibilityLabel == "Wane: Claude 94%, Codex 58%, Gemini 18% left")
    }

    @Test func numberRules() {
        let all = Set(Provider.allCases)
        #expect(MenuBarModel(states: states, enabled: all, stale: [], rule: .atOrBelow10).number == nil)
        #expect(MenuBarModel(states: states, enabled: all, stale: [], rule: .never).number == nil)
        #expect(MenuBarModel(states: states, enabled: all, stale: [], rule: .always).number == "18%")
        var exact = states
        exact[.gemini] = state(.gemini, 1 - 0.8)
        #expect(MenuBarModel(states: exact, enabled: all, stale: [], rule: .atOrBelow20).number == "20%")
    }

    @Test func disabledMissingAndStale() {
        var partial = states
        partial[.codex] = ProviderState()
        let model = MenuBarModel(states: partial, enabled: [.claude, .codex], stale: [.claude], rule: .always)
        #expect(model.bars == [GaugeBar(level: 0.94, stale: true), GaugeBar(level: nil), GaugeBar(level: nil)])
        // Gemini is disabled, so its 18% does not drive the number.
        #expect(model.number == "94%")
        #expect(model.accessibilityLabel == "Wane: Claude 94% left, Codex unknown")
    }

    @Test func nothingKnown() {
        let model = MenuBarModel(states: [:], enabled: Set(Provider.allCases), stale: [], rule: .always)
        #expect(model.bars == [GaugeBar(level: nil), GaugeBar(level: nil), GaugeBar(level: nil)])
        #expect(model.number == nil)
        #expect(model.accessibilityLabel == "Wane: no limits known yet")
    }
}
