import Foundation

/// Reads only the fields listed in SPEC §3; everything else in a reply is ignored.
enum JSON {
    static func object(_ data: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    static func number(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let double = number.doubleValue
        return double.isFinite ? double : nil
    }

    /// A whole number that fits in Int; nil for fractions, huge values and non-numbers.
    static func int(_ value: Any?) -> Int? {
        guard let double = number(value), double == double.rounded(), abs(double) < 1e15 else { return nil }
        return Int(double)
    }

    /// Dates outside 2000…2200 are treated as missing (1970 placeholders, nonsense values).
    static func plausible(_ date: Date) -> Date? {
        (946_684_800...7_258_118_400).contains(date.timeIntervalSince1970) ? date : nil
    }

    static func date(unix value: Any?) -> Date? {
        number(value).flatMap { plausible(Date(timeIntervalSince1970: $0)) }
    }

    static func date(iso value: Any?) -> Date? {
        isoDate(value).flatMap(plausible)
    }

    private static func isoDate(_ value: Any?) -> Date? {
        guard let text = value as? String else { return nil }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: text) { return date }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        if let date = plain.date(from: text) { return date }
        // More than 3 fractional digits ("…05.565171+00:00"): parse without them, add them back.
        guard let match = text.range(of: #"\.(\d+)"#, options: .regularExpression) else { return nil }
        let digits = text[match].dropFirst()
        guard let base = plain.date(from: text.replacingCharacters(in: match, with: "")),
              let fraction = Double("0." + digits) else { return nil }
        return base.addingTimeInterval(fraction)
    }
}

/// Matches login or authentication failures; the text itself is never stored.
func mentionsAuth(_ text: String) -> Bool {
    let lower = text.lowercased()
    return ["login", "log in", "logged in", "authenticat", "unauthorized", "sign in", "signed out"].contains { lower.contains($0) }
}

/// A plan name is a short word ("max", "team"); anything else (an email, an id, a slug with
/// `_` or `-`) is not shown or stored.
private func capitalised(_ plan: String?) -> String? {
    guard let plan, plan.range(of: #"^[A-Za-z][A-Za-z0-9 ]{0,23}$"#, options: .regularExpression) != nil,
          plan.filter(\.isNumber).count <= 2 else { return nil }
    return plan.prefix(1).uppercased() + plan.dropFirst()
}

// MARK: - Claude

public enum ClaudeParser {
    /// For a `control_response` line with this request id: true on success, false on error; nil for any other line.
    public static func controlResponse(_ line: Data, id: String) -> Bool? {
        guard let object = JSON.object(line), object["type"] as? String == "control_response",
              let response = object["response"] as? [String: Any],
              response["request_id"] as? String == id else { return nil }
        return response["subtype"] as? String == "success"
    }

    public static func usage(_ line: Data, now: Date) -> Result<Reading, FetchError> {
        guard let object = JSON.object(line), let response = object["response"] as? [String: Any] else {
            return .failure(.malformed)
        }
        guard response["subtype"] as? String == "success" else {
            let text = (response["error"] as? String) ?? ""
            return .failure(mentionsAuth(text) ? .signedOut : .exited)
        }
        guard let body = response["response"] as? [String: Any] else { return .failure(.malformed) }
        if let session = body["session"] as? [String: Any], let cost = JSON.number(session["total_cost_usd"]), cost > 0 {
            return .failure(.guardTripped)
        }
        if body["rate_limits_available"] as? Bool == false { return .failure(.noWindows) }
        let limits = body["rate_limits"] as? [String: Any] ?? [:]
        var windows: [Window] = []
        for (key, kind, duration) in [("five_hour", WindowKind.session, 5.0 * 3600), ("seven_day", .weekly, 7.0 * 86400)] {
            guard let window = limits[key] as? [String: Any], let used = JSON.number(window["utilization"]) else { continue }
            windows.append(Window(kind: kind, remaining: Window.remaining(fromUsedPercent: used),
                                  resetsAt: JSON.date(iso: window["resets_at"]), duration: duration))
        }
        guard !windows.isEmpty else { return .failure(.noWindows) }
        let plan = capitalised(body["subscription_type"] as? String)
        return .success(Reading(provider: .claude, plan: plan, windows: windows, fetchedAt: now))
    }
}

// MARK: - Codex

public enum CodexParser {
    public static func replyId(_ line: Data) -> Int? {
        JSON.object(line).flatMap { JSON.int($0["id"]) }
    }

    public static func isError(_ line: Data) -> Bool {
        JSON.object(line)?["error"] is [String: Any]
    }

    public static func rateLimits(_ line: Data, now: Date) -> Result<Reading, FetchError> {
        guard let object = JSON.object(line) else { return .failure(.malformed) }
        if let error = object["error"] as? [String: Any] {
            return .failure(mentionsAuth(error["message"] as? String ?? "") ? .signedOut : .exited)
        }
        guard let result = object["result"] as? [String: Any],
              let limits = result["rateLimits"] as? [String: Any] else { return .failure(.malformed) }
        var windows: [Window] = []
        for key in ["primary", "secondary"] {
            guard let window = limits[key] as? [String: Any], let used = JSON.number(window["usedPercent"]) else { continue }
            let minutes = JSON.number(window["windowDurationMins"]).flatMap { $0 > 0 && $0 < 1e7 ? $0 : nil }
            let kind: WindowKind = minutes == 300 ? .session : minutes == 10080 ? .weekly : .other
            let resetsAt = JSON.date(unix: window["resetsAt"])
            windows.append(Window(kind: kind, remaining: Window.remaining(fromUsedPercent: used),
                                  resetsAt: resetsAt, duration: minutes.map { $0 * 60 }))
        }
        guard !windows.isEmpty else { return .failure(.noWindows) }
        return .success(Reading(provider: .codex, plan: capitalised(limits["planType"] as? String),
                                windows: windows, fetchedAt: now))
    }
}

// MARK: - Antigravity

public enum AntigravityParser {
    /// True when `agy --version` names 1.5.22 or later, the first release with `agy usage`.
    public static func hasUsageCommand(_ versionOutput: String) -> Bool {
        guard let match = versionOutput.range(of: #"\d+\.\d+\.\d+"#, options: .regularExpression) else { return false }
        let parts = versionOutput[match].split(separator: ".").compactMap { Int($0) }
        return parts.count == 3 && !parts.lexicographicallyPrecedes([1, 5, 22])
    }

    public static func usage(_ stdout: Data, exitCode: Int32, stderr: String, now: Date) -> Result<Reading, FetchError> {
        guard let object = JSON.object(stdout) else {
            guard exitCode == 0 else {
                let text = stderr + String(decoding: stdout.suffix(4096), as: UTF8.self)
                return .failure(mentionsAuth(text) || text.lowercased().contains("authentication required") ? .signedOut : .exited)
            }
            return .failure(.malformed)
        }
        // Post-check (SPEC §3.4), before anything else: the CLI confirms zero turns and zero
        // tokens. Missing or non-numeric counters do not confirm it. An error answer that
        // confirms them is an ordinary failure; a successful one must come from `usage`.
        let command = object["command"] as? [String: Any]
        let turns = JSON.number(object["num_turns"])
        let tokens = JSON.number((object["usage"] as? [String: Any])?["total_tokens"])
        guard turns == 0, tokens == 0 else { return .failure(.guardTripped) }
        guard object["status"] as? String == "SUCCESS" else {
            let text = stderr + ((object["error"] as? String) ?? "")
            return .failure(mentionsAuth(text) ? .signedOut : .exited)
        }
        guard command?["name"] as? String == "usage" else { return .failure(.guardTripped) }
        guard exitCode == 0 else { return .failure(.exited) }

        let groups = (command?["data"] as? [String: Any])?["groups"] as? [[String: Any]] ?? []
        let gemini = groups.first { ($0["name"] as? String)?.hasPrefix("Gemini") == true }
        var windows: [Window] = []
        for bucket in gemini?["buckets"] as? [[String: Any]] ?? [] {
            guard let fraction = JSON.number(bucket["remaining_fraction"]) else { continue }
            let (kind, duration): (WindowKind, TimeInterval?) = switch bucket["window"] as? String {
            case "5h": (.session, 5 * 3600)
            case "weekly": (.weekly, 7 * 86400)
            default: (.other, nil)
            }
            let resetsAt = JSON.date(iso: bucket["reset_time"])
            windows.append(Window(kind: kind, remaining: Window.remaining(fraction: fraction),
                                  resetsAt: resetsAt, duration: duration))
        }
        guard !windows.isEmpty else { return .failure(.noWindows) }
        return .success(Reading(provider: .gemini, plan: "Antigravity", windows: windows, fetchedAt: now))
    }
}

// MARK: - OpenCode

public enum OpenCodeParser {
    /// `opencode api experimental.usage.limits`: `data.go.{rolling, weekly, monthly}`, each
    /// `{percent (used, 0–100), limited, resetsAt (ms)}`. `data == null` means not signed in.
    public static func usage(_ stdout: Data, exitCode: Int32, stderr: String, now: Date) -> Result<Reading, FetchError> {
        guard exitCode == 0 else {
            let text = stderr + String(decoding: stdout.suffix(4096), as: UTF8.self)
            return .failure(mentionsAuth(text) || text.lowercased().contains("unauthorized") ? .signedOut : .exited)
        }
        guard let object = JSON.object(stdout), let value = object["data"] else { return .failure(.malformed) }
        if value is NSNull { return .failure(.signedOut) }
        guard let data = value as? [String: Any] else { return .failure(.malformed) }
        let go = data["go"] as? [String: Any] ?? [:]
        var windows: [Window] = []
        for (key, kind) in [("rolling", WindowKind.session), ("weekly", .weekly), ("monthly", .monthly)] {
            guard let meter = go[key] as? [String: Any] else { continue }
            let limited = meter["limited"] as? Bool == true
            let used = JSON.number(meter["percent"])
            guard limited || used != nil else { continue }
            let resetsAt = JSON.number(meter["resetsAt"]).flatMap { JSON.plausible(Date(timeIntervalSince1970: $0 / 1000)) }
            let duration: TimeInterval? = switch kind {
            case .session: 5 * 3600
            case .weekly: 7 * 86400
            default: resetsAt.flatMap(monthBefore)
            }
            let remaining = limited ? 0 : Window.remaining(fromUsedPercent: used!)
            windows.append(Window(kind: kind, remaining: remaining, resetsAt: resetsAt, duration: duration))
        }
        guard !windows.isEmpty else { return .failure(.noWindows) }
        return .success(Reading(provider: .opencode, plan: "Go", windows: windows, fetchedAt: now))
    }

    /// A monthly allowance renews on the same day each month, so its cycle is the calendar month before the reset.
    static func monthBefore(_ reset: Date) -> TimeInterval? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar.date(byAdding: .month, value: -1, to: reset).map { reset.timeIntervalSince($0) }
    }
}

// MARK: - Venice

public enum VeniceParser {
    /// `GET /api/v1/api_keys/rate_limits`: only `data.balances.USD` and `data.balances.DIEM`.
    public static func balance(_ body: Data, status: Int, now: Date) -> Result<Reading, FetchError> {
        guard status != 401, status != 403 else { return .failure(.signedOut) }
        guard status == 200 else { return .failure(.exited) }
        guard let data = JSON.object(body)?["data"] as? [String: Any],
              let balances = data["balances"] as? [String: Any],
              let usd = JSON.number(balances["USD"]), usd >= 0, usd < 1e9 else { return .failure(.malformed) }
        let diem = JSON.number(balances["DIEM"]).flatMap { $0 >= 0 && $0 < 1e9 ? $0 : nil } ?? 0
        return .success(Reading(provider: .venice, plan: nil, windows: [], balance: Balance(usd: usd, diem: diem), fetchedAt: now))
    }
}
