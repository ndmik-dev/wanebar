import Foundation

public enum Provider: String, CaseIterable, Codable, Sendable {
    case claude, codex, gemini, opencode, venice

    public var name: String {
        switch self {
        case .claude: "Claude"
        case .codex: "Codex"
        case .gemini: "Gemini"
        case .opencode: "OpenCode"
        case .venice: "Venice"
        }
    }

    /// The CLI WaneBar asks, as used in messages ("<CLI> not found.").
    public var cliName: String {
        switch self {
        case .claude: "the Claude CLI"
        case .codex: "the Codex CLI"
        case .gemini: "the Antigravity CLI"
        case .opencode: "the OpenCode CLI"
        case .venice: "the Venice API"
        }
    }

    /// Providers with limit windows: one bar each in the menu bar glyph. Venice has only a balance.
    public static let gauged: [Provider] = [.claude, .codex, .gemini, .opencode]
}

public enum WindowKind: String, Codable, Sendable {
    case session, weekly, monthly, other
}

public struct Window: Codable, Sendable, Equatable {
    private enum CodingKeys: String, CodingKey { case kind, remaining, resetsAt, duration }
    public var kind: WindowKind
    /// Fraction left, 0…1.
    public var remaining: Double
    public var resetsAt: Date?
    public var duration: TimeInterval?

    public init(kind: WindowKind, remaining: Double, resetsAt: Date?, duration: TimeInterval?) {
        self.kind = kind
        self.remaining = Window.remaining(fraction: remaining)
        self.resetsAt = resetsAt
        self.duration = duration
    }

    /// Values read back from `state.json` go through the same checks as values from a CLI.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let duration = try container.decodeIfPresent(Double.self, forKey: .duration)
        self.init(kind: try container.decode(WindowKind.self, forKey: .kind),
                  remaining: try container.decode(Double.self, forKey: .remaining),
                  resetsAt: try container.decodeIfPresent(Date.self, forKey: .resetsAt).flatMap(JSON.plausible),
                  duration: duration.flatMap { $0 > 0 && $0 < 1e9 ? $0 : nil })
    }

    /// `(100 - used) / 100`, clamped and rounded to 6 decimals, so 80% used is exactly 0.2 left.
    public static func remaining(fromUsedPercent used: Double) -> Double {
        normalised((100 - min(max(used, 0), 100)) / 100)
    }

    public static func remaining(fraction: Double) -> Double {
        normalised(min(max(fraction, 0), 1))
    }

    /// Rounding removes float noise but never turns "almost full" into full or "almost empty" into empty.
    private static func normalised(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        let rounded = (value * 1_000_000).rounded() / 1_000_000
        if value > 0 && value < 1 { return min(max(rounded, 0.000001), 0.999999) }
        return rounded
    }

    /// Stable across readings: `provider/kind/durationMinutes` (SPEC §2).
    public func identity(_ provider: Provider) -> String {
        // A month is 28 to 31 days; the cycle length must not change the identity.
        if kind == .monthly { return "\(provider.rawValue)/monthly/month" }
        let minutes = duration.flatMap { Int(exactly: ($0 / 60).rounded()) }.map(String.init) ?? "unknown"
        return "\(provider.rawValue)/\(kind.rawValue)/\(minutes)"
    }

    /// `resetsAt` rounded to the nearest minute: Claude's value jitters by fractions of a second.
    public var cycle: Int? {
        resetsAt.flatMap { Int(exactly: ($0.timeIntervalSince1970 / 60).rounded()) }
    }
}

/// A prepaid account balance (Venice): money left, no maximum, so never a bar.
public struct Balance: Codable, Sendable, Equatable {
    public var usd: Double
    /// Venice's daily DIEM allowance; shown only when not zero.
    public var diem: Double

    public init(usd: Double, diem: Double) {
        self.usd = usd
        self.diem = diem
    }
}

public struct Reading: Codable, Sendable, Equatable {
    public var provider: Provider
    public var plan: String?
    public var windows: [Window]
    public var balance: Balance?
    public var fetchedAt: Date

    public init(provider: Provider, plan: String?, windows: [Window], balance: Balance? = nil, fetchedAt: Date) {
        self.provider = provider
        self.plan = plan
        self.balance = balance
        // Session first, then weekly, monthly, then anything else, whatever order the CLI used.
        let order: [WindowKind: Int] = [.session: 0, .weekly: 1, .monthly: 2, .other: 3]
        self.windows = windows.enumerated()
            .sorted { (order[$0.element.kind]!, $0.offset) < (order[$1.element.kind]!, $1.offset) }
            .map(\.element)
        self.fetchedAt = fetchedAt
    }

    /// The window with the least left.
    public var tightest: Window? {
        windows.min { $0.remaining < $1.remaining }
    }
}

public enum FetchError: String, Codable, Error, Sendable, Equatable {
    case notInstalled, signedOut, timedOut, exited, malformed, noWindows
    case slashCommandsDisabled, guardTripped
    /// Antigravity ended without the answer that proves no model turn ran (timeout, text, overflow).
    case unconfirmed

    /// Fixed message per code (SPEC §6.2); raw CLI output never reaches the UI.
    public func message(for provider: Provider) -> String {
        let cli = provider.cliName.prefix(1).uppercased() + provider.cliName.dropFirst()
        switch self {
        case .notInstalled where provider == .venice: return "No Venice API key in Keychain."
        case .notInstalled: return "\(cli) not found."
        case .signedOut where provider == .venice: return "Venice did not accept the API key."
        case .signedOut:
            if provider == .gemini { return "Signed out of the Antigravity CLI. Sign in again by running agy." }
            return "Signed out of \(provider.cliName). Sign in again from \(provider.cliName)."
        case .timedOut: return "\(cli) did not answer in time."
        case .exited: return "\(cli) returned an error."
        case .malformed: return "\(cli) returned something WaneBar cannot read."
        case .noWindows: return "\(cli) reported no limits."
        case .slashCommandsDisabled:
            return "Slash commands are off in Antigravity settings, so /usage would reach the model. Not asking."
        // One text for both: after a relaunch a pause is only "paused", whatever caused it.
        case .guardTripped, .unconfirmed:
            return "Paused: \(provider.cliName) may have used the model for a quota check. Turn it back on in Settings."
        }
    }

    /// Errors that stop further calls until the owner acts.
    public var pausesProvider: Bool { self == .guardTripped || self == .unconfirmed }
}

public enum Level: Sendable, Equatable {
    case normal, low, critical

    public init(remaining: Double) {
        if Threshold.isAtOrBelow(remaining, Threshold.critical) { self = .critical }
        else if Threshold.isAtOrBelow(remaining, Threshold.low) { self = .low }
        else { self = .normal }
    }
}

public enum Threshold {
    public static let low = 0.20
    public static let critical = 0.05
    static let epsilon = 1e-6

    public static func isAtOrBelow(_ remaining: Double, _ threshold: Double) -> Bool {
        remaining <= threshold + epsilon
    }
}
