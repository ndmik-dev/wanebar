import Foundation
import Testing
@testable import WaneCore

func fixture(_ name: String) throws -> Data {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures"))
    return try Data(contentsOf: url)
}

func fixtureObject(_ name: String) throws -> [String: Any] {
    try #require(JSONSerialization.jsonObject(with: fixture(name)) as? [String: Any])
}

func encode(_ object: Any) throws -> Data {
    try JSONSerialization.data(withJSONObject: object)
}

/// Sets a value at a key path inside nested dictionaries.
func setting(_ object: [String: Any], _ path: [String], _ value: Any?) -> [String: Any] {
    var copy = object
    guard let first = path.first else { return copy }
    if path.count == 1 {
        copy[first] = value ?? NSNull()
    } else {
        copy[first] = setting(copy[first] as? [String: Any] ?? [:], Array(path.dropFirst()), value)
    }
    return copy
}

private let now = Date(timeIntervalSince1970: 1_796_040_000)

@Suite struct ClaudeParserTests {
    @Test func fixtureGivesTwoWindows() throws {
        let reading = try ClaudeParser.usage(fixture("claude-get-usage.json"), now: now).get()
        #expect(reading.provider == .claude)
        #expect(reading.plan == "Max")
        #expect(reading.windows.count == 2)
        let session = try #require(reading.windows.first { $0.kind == .session })
        #expect(session.remaining == 0.93)
        #expect(session.duration == TimeInterval(5 * 3600))
        // 2026-12-01T01:10:00.050671+00:00
        #expect(abs(session.resetsAt!.timeIntervalSince1970 - 1_796_087_400.050671) < 0.001)
        let week = try #require(reading.windows.first { $0.kind == .weekly })
        #expect(week.remaining == 0.89)
        #expect(week.duration == TimeInterval(7 * 86400))
    }

    @Test func resetsAtWithoutFraction() throws {
        var object = try fixtureObject("claude-get-usage.json")
        object = setting(object, ["response", "response", "rate_limits", "five_hour", "resets_at"], "2026-12-01T01:10:00+00:00")
        let reading = try ClaudeParser.usage(encode(object), now: now).get()
        #expect(reading.windows.first { $0.kind == .session }?.resetsAt == Date(timeIntervalSince1970: 1_796_087_400))
    }

    @Test func unparsableResetIsNil() throws {
        var object = try fixtureObject("claude-get-usage.json")
        object = setting(object, ["response", "response", "rate_limits", "five_hour", "resets_at"], "soon")
        let reading = try ClaudeParser.usage(encode(object), now: now).get()
        #expect(reading.windows.first { $0.kind == .session }?.resetsAt == nil)
    }

    @Test func nullWindowIsLeftOut() throws {
        var object = try fixtureObject("claude-get-usage.json")
        object = setting(object, ["response", "response", "rate_limits", "seven_day"], nil)
        let reading = try ClaudeParser.usage(encode(object), now: now).get()
        #expect(reading.windows.map(\.kind) == [.session])
    }

    @Test func utilizationOutOfRangeIsClamped() throws {
        var object = try fixtureObject("claude-get-usage.json")
        object = setting(object, ["response", "response", "rate_limits", "five_hour", "utilization"], 130)
        object = setting(object, ["response", "response", "rate_limits", "seven_day", "utilization"], -4)
        let reading = try ClaudeParser.usage(encode(object), now: now).get()
        #expect(reading.windows.map(\.remaining) == [0, 1])
    }

    @Test func eightyUsedIsTwentyLeftAndLow() throws {
        var object = try fixtureObject("claude-get-usage.json")
        object = setting(object, ["response", "response", "rate_limits", "seven_day", "utilization"], 80)
        object = setting(object, ["response", "response", "rate_limits", "five_hour", "utilization"], 95)
        let reading = try ClaudeParser.usage(encode(object), now: now).get()
        let week = try #require(reading.windows.first { $0.kind == .weekly })
        #expect(TextStyle.percent(week.remaining) == "20%")
        #expect(Level(remaining: week.remaining) == .low)
        #expect(Level(remaining: reading.windows.first { $0.kind == .session }!.remaining) == .critical)
    }

    @Test func noWindows() throws {
        var object = try fixtureObject("claude-get-usage.json")
        object = setting(object, ["response", "response", "rate_limits_available"], false)
        #expect(ClaudeParser.usage(try encode(object), now: now) == .failure(.noWindows))
        var empty = try fixtureObject("claude-get-usage.json")
        empty = setting(empty, ["response", "response", "rate_limits", "five_hour"], nil)
        empty = setting(empty, ["response", "response", "rate_limits", "seven_day"], nil)
        #expect(ClaudeParser.usage(try encode(empty), now: now) == .failure(.noWindows))
    }

    @Test func errorsAndAuth() throws {
        let error: [String: Any] = ["type": "control_response",
                                    "response": ["subtype": "error", "request_id": "u1", "error": "Something broke"]]
        #expect(ClaudeParser.usage(try encode(error), now: now) == .failure(.exited))
        let auth = setting(error, ["response", "error"], "Not logged in · Please run /login")
        #expect(ClaudeParser.usage(try encode(auth), now: now) == .failure(.signedOut))
        #expect(ClaudeParser.usage(Data("not json".utf8), now: now) == .failure(.malformed))
    }

    @Test func costTripsTheGuard() throws {
        var object = try fixtureObject("claude-get-usage.json")
        object = setting(object, ["response", "response", "session", "total_cost_usd"], 0.0004)
        #expect(ClaudeParser.usage(try encode(object), now: now) == .failure(.guardTripped))
    }

    @Test func matchesControlResponses() {
        let initOK = Data(#"{"type":"control_response","response":{"subtype":"success","request_id":"i1","response":{}}}"#.utf8)
        let other = Data(#"{"type":"system","subtype":"init"}"#.utf8)
        #expect(ClaudeParser.controlResponse(initOK, id: "i1") == true)
        #expect(ClaudeParser.controlResponse(initOK, id: "u1") == nil)
        #expect(ClaudeParser.controlResponse(other, id: "i1") == nil)
        let initError = Data(#"{"type":"control_response","response":{"subtype":"error","request_id":"i1","error":"x"}}"#.utf8)
        #expect(ClaudeParser.controlResponse(initError, id: "i1") == false)
    }
}

@Suite struct CodexParserTests {
    @Test func fixtureGivesTwoWindows() throws {
        let reading = try CodexParser.rateLimits(fixture("codex-rate-limits.json"), now: now).get()
        #expect(reading.plan == "Team")
        let session = try #require(reading.windows.first { $0.kind == .session })
        #expect(session.remaining == 0.79)
        #expect(session.resetsAt == Date(timeIntervalSince1970: 1_796_087_808))
        #expect(session.duration == TimeInterval(300 * 60))
        let week = try #require(reading.windows.first { $0.kind == .weekly })
        #expect(week.remaining == 0.43)
        #expect(week.duration == TimeInterval(10080 * 60))
    }

    @Test func unknownDurationIsOther() throws {
        var object = try fixtureObject("codex-rate-limits.json")
        object = setting(object, ["result", "rateLimits", "secondary", "windowDurationMins"], 43200)
        let reading = try CodexParser.rateLimits(encode(object), now: now).get()
        let other = try #require(reading.windows.first { $0.kind == .other })
        #expect(TextStyle.label(kind: other.kind, duration: other.duration) == "30d")
    }

    @Test func nullWindowsAndNoWindows() throws {
        var object = try fixtureObject("codex-rate-limits.json")
        object = setting(object, ["result", "rateLimits", "primary"], nil)
        #expect(try CodexParser.rateLimits(encode(object), now: now).get().windows.map(\.kind) == [.weekly])
        object = setting(object, ["result", "rateLimits", "secondary"], nil)
        #expect(CodexParser.rateLimits(try encode(object), now: now) == .failure(.noWindows))
    }

    @Test func errors() throws {
        let error: [String: Any] = ["id": 2, "error": ["code": -32600, "message": "boom"]]
        #expect(CodexParser.rateLimits(try encode(error), now: now) == .failure(.exited))
        let auth: [String: Any] = ["id": 2, "error": ["code": -32600, "message": "not logged in; run codex login"]]
        #expect(CodexParser.rateLimits(try encode(auth), now: now) == .failure(.signedOut))
        #expect(CodexParser.rateLimits(Data("{}".utf8), now: now) == .failure(.malformed))
    }

    @Test func absurdNumbersDoNotCrashOrMislabel() throws {
        var object = try fixtureObject("codex-rate-limits.json")
        object = setting(object, ["result", "rateLimits", "primary", "windowDurationMins"], 1e20)
        object = setting(object, ["result", "rateLimits", "secondary", "windowDurationMins"], 300.5)
        let reading = try CodexParser.rateLimits(encode(object), now: now).get()
        #expect(reading.windows.allSatisfy { $0.kind == .other })
        #expect(CodexParser.replyId(Data(#"{"id":1e20,"result":{}}"#.utf8)) == nil)
        #expect(CodexParser.replyId(Data(#"{"id":1.5,"result":{}}"#.utf8)) == nil)
        object = setting(object, ["result", "rateLimits", "primary", "resetsAt"], 1e300)
        _ = CodexParser.rateLimits(try encode(object), now: now)
    }

    @Test func replyId() {
        #expect(CodexParser.replyId(Data(#"{"id":1,"result":{}}"#.utf8)) == 1)
        #expect(CodexParser.replyId(Data(#"{"method":"remoteControl/status/changed","params":{}}"#.utf8)) == nil)
        #expect(CodexParser.replyId(Data("garbage".utf8)) == nil)
        #expect(CodexParser.isError(Data(#"{"id":1,"error":{"message":"x"}}"#.utf8)))
    }
}

@Suite struct AntigravityParserTests {
    @Test func fixtureGivesGeminiWindowsOnly() throws {
        let reading = try AntigravityParser.usage(fixture("agy-usage.json"), exitCode: 0, stderr: "", now: now).get()
        #expect(reading.plan == "Antigravity")
        #expect(reading.windows.map(\.kind) == [.session, .weekly])
        let week = try #require(reading.windows.first { $0.kind == .weekly })
        #expect(TextStyle.percent(week.remaining) == "13%")
        #expect(week.resetsAt == ISO8601DateFormatter().date(from: "2026-12-03T10:29:30Z"))
        #expect(TextStyle.percent(reading.windows.first { $0.kind == .session }!.remaining) == "89%")
    }

    @Test func resetIn1970IsNil() throws {
        var object = try fixtureObject("agy-usage.json")
        var data = object["command"] as! [String: Any]
        var inner = data["data"] as! [String: Any]
        var groups = inner["groups"] as! [[String: Any]]
        var buckets = groups[0]["buckets"] as! [[String: Any]]
        buckets[0]["reset_time"] = "1970-01-01T00:00:00Z"
        buckets[1]["remaining_fraction"] = NSNull()
        groups[0]["buckets"] = buckets
        inner["groups"] = groups
        data["data"] = inner
        object["command"] = data
        let reading = try AntigravityParser.usage(encode(object), exitCode: 0, stderr: "", now: now).get()
        #expect(reading.windows.count == 1)
        #expect(reading.windows[0].resetsAt == nil)
    }

    @Test func noGeminiGroupIsNoWindows() throws {
        var object = try fixtureObject("agy-usage.json")
        var data = object["command"] as! [String: Any]
        var inner = data["data"] as! [String: Any]
        inner["groups"] = (inner["groups"] as! [[String: Any]]).filter { ($0["name"] as? String)?.hasPrefix("Gemini") == false }
        data["data"] = inner
        object["command"] = data
        #expect(AntigravityParser.usage(try encode(object), exitCode: 0, stderr: "", now: now) == .failure(.noWindows))
    }

    @Test func guardTrips() throws {
        let base = try fixtureObject("agy-usage.json")
        let turned = setting(base, ["num_turns"], 1)
        #expect(AntigravityParser.usage(try encode(turned), exitCode: 0, stderr: "", now: now) == .failure(.guardTripped))
        let tokens = setting(base, ["usage", "total_tokens"], 12)
        #expect(AntigravityParser.usage(try encode(tokens), exitCode: 0, stderr: "", now: now) == .failure(.guardTripped))
        let otherCommand = setting(base, ["command", "name"], "help")
        #expect(AntigravityParser.usage(try encode(otherCommand), exitCode: 0, stderr: "", now: now) == .failure(.guardTripped))
        var noCommand = base
        noCommand["command"] = nil
        #expect(AntigravityParser.usage(try encode(noCommand), exitCode: 0, stderr: "", now: now) == .failure(.guardTripped))
    }

    @Test func unconfirmedCountersTripTheGuard() throws {
        let base = try fixtureObject("agy-usage.json")
        var missingTurns = base
        missingTurns["num_turns"] = nil
        #expect(AntigravityParser.usage(try encode(missingTurns), exitCode: 0, stderr: "", now: now) == .failure(.guardTripped))
        let nullTokens = setting(base, ["usage", "total_tokens"], nil)
        #expect(AntigravityParser.usage(try encode(nullTokens), exitCode: 0, stderr: "", now: now) == .failure(.guardTripped))
        let textTurns = setting(base, ["num_turns"], "0")
        #expect(AntigravityParser.usage(try encode(textTurns), exitCode: 0, stderr: "", now: now) == .failure(.guardTripped))
    }

    @Test func turnReportedWithFailingExitStillTripsTheGuard() throws {
        let turned = setting(try fixtureObject("agy-usage.json"), ["num_turns"], 1)
        #expect(AntigravityParser.usage(try encode(turned), exitCode: 1, stderr: "", now: now) == .failure(.guardTripped))
    }

    @Test func errorAnswerWithZeroCountersIsAnErrorNotATrip() throws {
        let auth = try fixtureObject("agy-auth-error.json")
        let loginPrompt = "Authentication required. Please visit the URL to log in:\n  https://accounts.google.com/o/oauth2/auth"
        #expect(AntigravityParser.usage(try encode(auth), exitCode: 1, stderr: loginPrompt, now: now) == .failure(.signedOut))
        #expect(AntigravityParser.usage(try encode(auth), exitCode: 1, stderr: "", now: now) == .failure(.signedOut))
        let network = setting(auth, ["error"], #"retrieving quota summary: Post "https://daily-cloudcode-pa.googleapis.com/v1internal:retrieveUserQuotaSummary": dial tcp: lookup daily-cloudcode-pa.googleapis.com: no such host"#)
        #expect(AntigravityParser.usage(try encode(network), exitCode: 1, stderr: "", now: now) == .failure(.exited))
    }

    @Test func errorAnswerWithUnconfirmedCountersStillTripsTheGuard() throws {
        let auth = try fixtureObject("agy-auth-error.json")
        let turned = setting(auth, ["num_turns"], 1)
        #expect(AntigravityParser.usage(try encode(turned), exitCode: 1, stderr: "", now: now) == .failure(.guardTripped))
        let tokens = setting(auth, ["usage", "total_tokens"], 40)
        #expect(AntigravityParser.usage(try encode(tokens), exitCode: 1, stderr: "", now: now) == .failure(.guardTripped))
        var missingTurns = auth
        missingTurns["num_turns"] = nil
        #expect(AntigravityParser.usage(try encode(missingTurns), exitCode: 1, stderr: "", now: now) == .failure(.guardTripped))
        var noUsage = auth
        noUsage["usage"] = nil
        #expect(AntigravityParser.usage(try encode(noUsage), exitCode: 1, stderr: "", now: now) == .failure(.guardTripped))
    }

    @Test func almostFullIsNotHundred() throws {
        var object = try fixtureObject("agy-usage.json")
        var command = object["command"] as! [String: Any]
        var data = command["data"] as! [String: Any]
        var groups = data["groups"] as! [[String: Any]]
        var buckets = groups[0]["buckets"] as! [[String: Any]]
        buckets[0]["remaining_fraction"] = 0.99999
        buckets[1]["remaining_fraction"] = 0.000001
        groups[0]["buckets"] = buckets; data["groups"] = groups; command["data"] = data; object["command"] = command
        let reading = try AntigravityParser.usage(encode(object), exitCode: 0, stderr: "", now: now).get()
        #expect(TextStyle.percent(reading.windows.first { $0.kind == .weekly }!.remaining) == "99%")
        #expect(reading.windows.first { $0.kind == .session }!.remaining > 0)
    }

    @Test func failures() throws {
        #expect(AntigravityParser.usage(Data(), exitCode: 1, stderr: "Error: authentication required. Run 'antigravity' to log in", now: now) == .failure(.signedOut))
        #expect(AntigravityParser.usage(Data(), exitCode: 2, stderr: "panic", now: now) == .failure(.exited))
        // `agy usage` takes no prompt, so text instead of JSON is only unreadable.
        #expect(AntigravityParser.usage(Data("oops".utf8), exitCode: 0, stderr: "", now: now) == .failure(.malformed))
        let failed = setting(try fixtureObject("agy-usage.json"), ["status"], "ERROR")
        #expect(AntigravityParser.usage(try encode(failed), exitCode: 0, stderr: "", now: now) == .failure(.exited))
    }

    @Test func usageCommandNeedsVersion1_5_22() {
        #expect(AntigravityParser.hasUsageCommand("1.5.22"))
        #expect(AntigravityParser.hasUsageCommand("1.5.30\n"))
        #expect(AntigravityParser.hasUsageCommand("agy version 1.10.0"))
        #expect(AntigravityParser.hasUsageCommand("2.0.0"))
        #expect(!AntigravityParser.hasUsageCommand("1.5.21"))
        #expect(!AntigravityParser.hasUsageCommand("1.4.99"))
        #expect(!AntigravityParser.hasUsageCommand("0.9.0"))
        #expect(!AntigravityParser.hasUsageCommand("dev"))
        #expect(!AntigravityParser.hasUsageCommand(""))
    }
}

@Suite struct PrivacyTests {
    @Test func readingsCarryNoAccountData() throws {
        let readings = [
            try ClaudeParser.usage(fixture("claude-get-usage.json"), now: now).get(),
            try CodexParser.rateLimits(fixture("codex-rate-limits.json"), now: now).get(),
            try AntigravityParser.usage(fixture("agy-usage.json"), exitCode: 0, stderr: "", now: now).get(),
        ]
        let text = String(decoding: try JSONEncoder().encode(readings), as: UTF8.self)
        for banned in ["accountId", "account", "email", "org", "RateLimitResetCredit", "00000000-0000"] {
            #expect(!text.contains(banned), "\(banned) leaked")
        }
    }
}
