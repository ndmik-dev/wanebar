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

/// What the menu bar item shows: three bars and their spoken label. No number: a single
/// percentage could not say whose limit it is; the popover has the exact values.
public struct MenuBarModel: Equatable, Sendable {
    public var bars: [GaugeBar]
    public var accessibilityLabel: String

    public init(states: [Provider: ProviderState], enabled: Set<Provider>, stale: Set<Provider>) {
        var spoken: [String] = []
        var known = false
        bars = Provider.allCases.map { provider in
            guard enabled.contains(provider) else { return GaugeBar(level: nil) }
            guard let tightest = states[provider]?.lastGood?.tightest else {
                spoken.append("\(provider.name) unknown")
                return GaugeBar(level: nil)
            }
            known = true
            spoken.append("\(provider.name) \(TextStyle.percent(tightest.remaining))")
            return GaugeBar(level: tightest.remaining, stale: stale.contains(provider))
        }
        if !known {
            accessibilityLabel = "Wane: no limits known yet"
        } else {
            // "left" goes after the last known percentage: "Claude 94%, Codex 58%, Gemini 18% left".
            if let index = spoken.lastIndex(where: { $0.hasSuffix("%") }) { spoken[index] += " left" }
            accessibilityLabel = "Wane: " + spoken.joined(separator: ", ")
        }
    }
}
