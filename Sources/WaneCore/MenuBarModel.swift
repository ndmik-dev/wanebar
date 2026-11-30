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

public enum NumberRule: String, CaseIterable, Codable, Sendable {
    case atOrBelow10, atOrBelow20, always, never

    public var title: String {
        switch self {
        case .atOrBelow10: "At 10% or less"
        case .atOrBelow20: "At 20% or less"
        case .always: "Always"
        case .never: "Never"
        }
    }
}

/// What the menu bar item shows: three bars, an optional number, and its spoken label.
public struct MenuBarModel: Equatable, Sendable {
    public var bars: [GaugeBar]
    public var number: String?
    public var accessibilityLabel: String

    public init(states: [Provider: ProviderState], enabled: Set<Provider>, stale: Set<Provider>, rule: NumberRule) {
        var spoken: [String] = []
        var lowest: Double?
        bars = Provider.allCases.map { provider in
            guard enabled.contains(provider) else { return GaugeBar(level: nil) }
            guard let tightest = states[provider]?.lastGood?.tightest else {
                spoken.append("\(provider.name) unknown")
                return GaugeBar(level: nil)
            }
            spoken.append("\(provider.name) \(TextStyle.percent(tightest.remaining))")
            lowest = min(lowest ?? 1, tightest.remaining)
            return GaugeBar(level: tightest.remaining, stale: stale.contains(provider))
        }
        let show: Bool = switch rule {
        case .always: lowest != nil
        case .never: false
        case .atOrBelow20: lowest.map { Threshold.isAtOrBelow($0, 0.20) } ?? false
        case .atOrBelow10: lowest.map { Threshold.isAtOrBelow($0, 0.10) } ?? false
        }
        number = show ? lowest.map(TextStyle.percent) : nil
        if lowest == nil {
            accessibilityLabel = "Wane: no limits known yet"
        } else {
            // "left" goes after the last known percentage: "Claude 94%, Codex 58%, Gemini 18% left".
            if let index = spoken.lastIndex(where: { $0.hasSuffix("%") }) { spoken[index] += " left" }
            accessibilityLabel = "Wane: " + spoken.joined(separator: ", ")
        }
    }
}
