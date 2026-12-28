import Foundation

public enum Provider: String, CaseIterable, Codable, Sendable {
    case claude, codex, gemini, opencode, anthropic, krea, venice

    public var name: String {
        switch self {
        case .claude: "Claude"
        case .codex: "Codex"
        case .gemini: "Gemini"
        case .opencode: "OpenCode"
        case .anthropic: "Anthropic API"
        case .krea: "Krea"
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
        case .anthropic: "the Anthropic CLI"
        case .krea: "the Krea API"
        case .venice: "the Venice API"
        }
    }

    /// The coding limits: one bar each in the menu bar glyph.
    public static let gauged: [Provider] = [.claude, .codex, .gemini, .opencode]

    /// Needs a key or a sign-in made for WaneBar, so it stays off until the owner turns it on (SPEC §6.3).
    public static let optIn: [Provider] = allCases.filter { !gauged.contains($0) }
}

public enum WindowKind: String, Codable, Sendable {
    case session, weekly, monthly, other
}

public struct Window: Codable, Sendable, Equatable {
    private enum CodingKeys: String, CodingKey { case kind, remaining, resetsAt, duration, dayOnly }
    public var kind: WindowKind
    /// Fraction left, 0…1.
    public var remaining: Double
    public var resetsAt: Date?
    public var duration: TimeInterval?
    /// True when only the (UTC) day of `resetsAt` is known: no hour and no countdown is shown.
    public var dayOnly: Bool?

    public init(kind: WindowKind, remaining: Double, resetsAt: Date?, duration: TimeInterval?, dayOnly: Bool? = nil) {
        self.kind = kind
        self.remaining = Window.remaining(fraction: remaining)
        self.resetsAt = resetsAt
        self.duration = duration
        self.dayOnly = dayOnly
    }

    /// Values read back from `state.json` go through the same checks as values from a CLI.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let duration = try container.decodeIfPresent(Double.self, forKey: .duration)
        self.init(kind: try container.decode(WindowKind.self, forKey: .kind),
                  remaining: try container.decode(Double.self, forKey: .remaining),
                  resetsAt: try container.decodeIfPresent(Date.self, forKey: .resetsAt).flatMap(JSON.plausible),
                  duration: duration.flatMap { $0 > 0 && $0 < 1e9 ? $0 : nil },
                  dayOnly: try container.decodeIfPresent(Bool.self, forKey: .dayOnly))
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

    /// Stable across readings: `source/kind/durationMinutes` (SPEC §2); the default source
    /// is the bare provider name, as in earlier builds.
    public func identity(_ source: SourceID) -> String {
        // A month is 28 to 31 days; the cycle length must not change the identity.
        if kind == .monthly { return "\(source.rawValue)/monthly/month" }
        let minutes = duration.flatMap { Int(exactly: ($0 / 60).rounded()) }.map(String.init) ?? "unknown"
        return "\(source.rawValue)/\(kind.rawValue)/\(minutes)"
    }

    /// `resetsAt` rounded to the nearest minute: Claude's value jitters by fractions of a second.
    public var cycle: Int? {
        resetsAt.flatMap { Int(exactly: ($0.timeIntervalSince1970 / 60).rounded()) }
    }
}

/// Money left: Venice's prepaid balance, or the estimate of the Anthropic API credit.
public struct Balance: Codable, Sendable, Equatable {
    public var usd: Double
    /// Venice's daily DIEM allowance; shown only when not zero.
    public var diem: Double
    /// Set when `usd` is an estimate: the time its cost data was last updated.
    public var asOf: Date?

    public init(usd: Double, diem: Double, asOf: Date? = nil) {
        self.usd = usd
        self.diem = diem
        self.asOf = asOf
    }
}

public struct Reading: Codable, Sendable, Equatable {
    public var provider: Provider
    /// The extra account this reading came from (SPEC §2.1); nil for the CLI's default home.
    public var account: String?
    public var plan: String?
    public var windows: [Window]
    public var balance: Balance?
    /// Krea's compute units left, purchased ones included.
    public var units: Double?
    /// The part of `units` that belongs to the plan's month; set together with the monthly window.
    public var planUnits: Double?
    public var fetchedAt: Date

    public init(provider: Provider, account: String? = nil, plan: String?, windows: [Window], balance: Balance? = nil,
                units: Double? = nil, planUnits: Double? = nil, fetchedAt: Date) {
        self.provider = provider
        self.account = account
        self.plan = plan
        self.balance = balance
        self.units = units
        self.planUnits = planUnits
        // Session first, then weekly, monthly, then anything else, whatever order the CLI used.
        let order: [WindowKind: Int] = [.session: 0, .weekly: 1, .monthly: 2, .other: 3]
        self.windows = windows.enumerated()
            .sorted { (order[$0.element.kind]!, $0.offset) < (order[$1.element.kind]!, $1.offset) }
            .map(\.element)
        self.fetchedAt = fetchedAt
    }

    public var source: SourceID { SourceID(provider, account: account) }

    /// Units on top of the plan's month (purchased or free); nil below one whole unit.
    public var extraUnits: Double? {
        guard let units, let planUnits, units - planUnits >= 1 else { return nil }
        return units - planUnits
    }

    /// The window with the least left.
    public var tightest: Window? {
        windows.min { $0.remaining < $1.remaining }
    }
}

public enum FetchError: String, Codable, Error, Sendable, Equatable {
    case notInstalled, signedOut, timedOut, exited, malformed, noWindows
    case guardTripped
    /// The Antigravity CLI predates `agy usage` (1.5.22), or its version cannot be read.
    case outdated
    /// An extra account's home folder does not exist (SPEC §3.3).
    case accountMissing
    /// The API credit's amount and renewal day are not set (SPEC §3.7).
    case notConfigured
    /// The Console account is an individual one, which has no cost reports (SPEC §3.7).
    case noOrganization

    public func retryHint(next: Date, now: Date) -> String? {
        guard self == .timedOut || self == .exited else { return nil }
        let minutes = ceil(next.timeIntervalSince(now) / 60)
        guard minutes > 0 else { return "Temporarily unavailable · retry shortly" }
        return "Temporarily unavailable · retry in \(Int(minutes)) min"
    }

    /// Fixed message per code (SPEC §6.2); raw CLI output never reaches the UI.
    public func message(for provider: Provider) -> String {
        let cli = provider.cliName.prefix(1).uppercased() + provider.cliName.dropFirst()
        switch self {
        case .notInstalled where provider == .venice: return "No Venice API key in Keychain."
        case .notInstalled where provider == .anthropic: return "The Anthropic CLI (ant) not found."
        case .notInstalled: return "\(cli) not found."
        case .signedOut where provider == .venice: return "Venice did not accept the API key."
        case .signedOut where provider == .krea: return "Connect Krea in Settings."
        case .signedOut where provider == .anthropic: return "Sign in to the Anthropic CLI. Settings has the command."
        case .signedOut:
            if provider == .gemini { return "Run agy to sign in again." }
            return "Sign in again using \(provider.cliName)."
        case .timedOut: return "\(provider.name) timed out."
        case .exited: return "\(cli) returned an error."
        case .malformed: return "\(cli) returned something WaneBar cannot read."
        case .noWindows where provider == .anthropic: return "No cost data for this cycle yet."
        case .noWindows where provider == .krea: return "This Krea workspace hides its balance."
        case .noWindows: return "\(cli) reported no limits."
        case .outdated: return "\(cli) is too old to report quota. Update it to 1.5.22 or later."
        case .accountMissing: return "Account folder not found. Check it in Settings."
        case .notConfigured: return "Set the monthly credit in Settings."
        case .noOrganization: return "Check access to cost reports."
        case .guardTripped:
            return "Paused: \(provider.cliName) may have used the model for a quota check. Choose Resume in Settings."
        }
    }

    /// Errors that stop further calls until the owner acts.
    public var pausesProvider: Bool { self == .guardTripped }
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
