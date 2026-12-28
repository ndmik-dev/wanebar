import Foundation

/// One bar of the menu bar glyph (SPEC §6.1).
public struct GaugeBar: Equatable, Sendable {
    /// Remaining fraction of the provider's tightest window; nil = no reading or disabled.
    public var level: Double?
    public var stale = false

    public init(level: Double?, stale: Bool = false) {
        self.level = level
        self.stale = stale
    }
}

/// What the menu bar item shows: one bar per gauged provider and their spoken label. No number: a single
/// percentage could not say whose limit it is; the popover has the exact values.
public struct MenuBarModel: Equatable, Sendable {
    public var bars: [GaugeBar]
    public var accessibilityLabel: String

    /// A provider with several enabled sources keeps one bar: the least left among them, drawn
    /// as stale when any of them is stale or still unknown (SPEC §6.1).
    public init(states: [SourceID: ProviderState], enabled: Set<SourceID>, stale: Set<SourceID>,
                accounts: Accounts = Accounts()) {
        var spoken: [String] = []
        var known = false
        bars = Provider.gauged.map { provider in
            let sources = accounts.sources(of: provider).filter(enabled.contains)
            var least: Double?
            var doubtful = false
            for source in sources {
                guard let tightest = states[source]?.lastGood?.tightest else {
                    spoken.append("\(accounts.name(source)) unknown")
                    doubtful = true
                    continue
                }
                known = true
                spoken.append("\(accounts.name(source)) \(TextStyle.percent(tightest.remaining))")
                least = min(least ?? tightest.remaining, tightest.remaining)
                if stale.contains(source) { doubtful = true }
            }
            return GaugeBar(level: least, stale: least != nil && doubtful)
        }
        for source in [SourceID.anthropic, .krea] where enabled.contains(source) {
            guard let reading = states[source]?.lastGood else { continue }
            let left = reading.tightest.map { TextStyle.percent($0.remaining) } ?? reading.units.map { "\(TextStyle.units($0)) units" }
            guard let left else { continue }
            known = true
            spoken.append("\(source.provider.name) \(left)")
        }
        // "left" goes after the last known percentage: "Claude 94%, Codex 58%, Gemini 18% left".
        if let index = spoken.lastIndex(where: { $0.hasSuffix("%") }) { spoken[index] += " left" }
        if enabled.contains(.venice), let balance = states[.venice]?.lastGood?.balance {
            known = true
            spoken.append("Venice \(TextStyle.money(balance.usd))")
        }
        accessibilityLabel = known ? "WaneBar: " + spoken.joined(separator: ", ") : "WaneBar: no limits known yet"
    }
}
