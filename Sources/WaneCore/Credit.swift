import Foundation

/// The monthly API credit of a Claude plan (SPEC §3.7). No API reports the credit or its renewal, so
/// the owner enters both; the app and the `wane` CLI read them from `credit.json`.
public struct CreditPlan: Codable, Sendable, Equatable {
    public let usd: Double
    /// Day of the month the credit renews; a shorter month renews on its last day.
    public let day: Int

    public init?(usd: Double, day: Int) {
        guard usd >= 0.01, usd < 1e6, (1...31).contains(day) else { return nil }
        self.usd = usd
        self.day = day
    }

    public func cycle(at now: Date) -> DateInterval {
        MonthlyRenewal.cycle(day: day, at: now)
    }
}

public struct MonthlyRenewal: Sendable, Equatable {
    public let day: Int

    public init?(day: Int) {
        guard (1...31).contains(day) else { return nil }
        self.day = day
    }

    public static func load(from url: URL) -> Self? {
        guard let data = try? Data(contentsOf: url),
              let day = try? JSONDecoder().decode(Int.self, from: data) else { return nil }
        return Self(day: day)
    }

    public func save(to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(day).write(to: url, options: .atomic)
    }

    public static func clear(at url: URL) throws {
        do { try FileManager.default.removeItem(at: url) }
        catch CocoaError.fileNoSuchFile {}
    }

    /// The cycle `now` falls in, from midnight UTC of one renewal day to the next.
    static func cycle(day: Int, at now: Date) -> DateInterval {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let month = calendar.date(from: calendar.dateComponents([.year, .month], from: now))!
        let renewals = (-1...1).map { offset in
            let first = calendar.date(byAdding: .month, value: offset, to: month)!
            let last = calendar.range(of: .day, in: .month, for: first)!.count
            return calendar.date(byAdding: .day, value: min(day, last) - 1, to: first)!
        }
        let next = renewals.firstIndex { $0 > now }!
        // Before this month's renewal the cycle began last month; index 0 is always in the past.
        return DateInterval(start: renewals[next - 1], end: renewals[next])
    }
}

extension CreditPlan {
    public static func load(from url: URL) -> CreditPlan? {
        guard let data = try? Data(contentsOf: url),
              let saved = try? JSONDecoder().decode(CreditPlan.self, from: data) else { return nil }
        return CreditPlan(usd: saved.usd, day: saved.day)
    }

    public func save(to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
    }
}

public enum AnthropicParser {
    /// `ant beta:organization:analytics:cost list --format raw`: the cost since the cycle began, in cents.
    /// The answer has no balance, so what is left is an estimate as old as `data_refreshed_at`.
    public static func credit(_ stdout: Data, exitCode: Int32, stderr: String, plan: CreditPlan,
                              now: Date) -> Result<Reading, FetchError> {
        guard exitCode == 0 else {
            // Anthropic answers an individual Console account with a bare 404.
            if stderr.contains("/v1/organizations/analytics/cost"), stderr.contains("404 Not Found"),
               stderr.contains("not_found_error") {
                return .failure(.noOrganization)
            }
            let denied = stderr.contains("permission_error") || stderr.contains("403 Forbidden")
            return .failure(denied || mentionsAuth(stderr) ? .signedOut : .exited)
        }
        guard let object = JSON.object(stdout), let rows = object["data"] as? [[String: Any]],
              object["has_more"] as? Bool != true else { return .failure(.malformed) }
        let cycle = plan.cycle(at: now)
        // An empty answer means "nothing spent" only once the data covers a part of this cycle.
        guard let refreshed = JSON.date(iso: object["data_refreshed_at"]), refreshed > cycle.start else {
            return .failure(.noWindows)
        }
        var cents = 0.0
        for row in rows {
            guard let cost = row["cost"] as? [String: Any], cost["currency"] as? String == "USD",
                  let amount = (cost["amount"] as? String).flatMap(Double.init), amount.isFinite, amount >= 0 else {
                return .failure(.malformed)
            }
            cents += amount
        }
        let left = max(0, plan.usd - cents / 100)
        let window = Window(kind: .monthly, remaining: Window.remaining(fraction: left / plan.usd),
                            resetsAt: cycle.end, duration: cycle.duration, dayOnly: true)
        return .success(Reading(provider: .anthropic, plan: nil, windows: [window],
                                balance: Balance(usd: left, diem: 0, asOf: refreshed), fetchedAt: now))
    }
}

/// The official `ant` CLI with a sign-in of its own (SPEC §3.7), so Claude Code and the SDKs never see it.
public struct AnthropicProvider: UsageProvider {
    public let provider = Provider.anthropic
    var paths: Paths
    var timeout: TimeInterval
    var now: @Sendable () -> Date

    public init(paths: Paths = .standard, timeout: TimeInterval = 20, now: @escaping @Sendable () -> Date = Date.init) {
        self.paths = paths
        self.timeout = timeout
        self.now = now
    }

    /// Where an individual Console account becomes an organization, which the cost report needs.
    public static let organizationPage = URL(string: "https://platform.claude.com/settings/organization")!

    /// What the owner runs once in a terminal. `org:admin` reads the cost report and cannot call a model.
    public static let signInCommand = #"ANTHROPIC_CONFIG_DIR="$HOME/Library/Application Support/WaneBar/ant" ant auth login --scope org:admin --base-url https://api.anthropic.com"#

    static func arguments(since start: Date) -> [String] {
        ["beta:organization:analytics:cost", "list", "--starting-at", start.formatted(.iso8601), "--format", "raw"]
    }

    public func fetch() async -> Result<Reading, FetchError> {
        guard let binary = paths.binary("ant") else { return .failure(.notInstalled) }
        guard let plan = CreditPlan.load(from: paths.creditFile) else { return .failure(.notConfigured) }
        let now = now()
        let environment = paths.environment(for: binary, extra: ["ANTHROPIC_CONFIG_DIR": paths.antDirectory.path])
        let spec = ProcessSpec(executable: binary, arguments: Self.arguments(since: plan.cycle(at: now).start),
                               environment: environment, interactive: false)
        let deadline = DispatchTime.now() + timeout
        return await withChild(provider, spec, paths: paths, until: deadline) { child in
            guard let output = await child.collect(until: deadline) else { return .failure(.timedOut) }
            if output.overflow { return .failure(.malformed) }
            return AnthropicParser.credit(output.stdout, exitCode: output.exitStatus, stderr: output.stderrTail,
                                          plan: plan, now: now)
        }
    }
}
