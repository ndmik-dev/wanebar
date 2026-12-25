import Foundation
import Testing
@testable import WaneCore

private let now = Date(timeIntervalSince1970: 1_796_040_000)

@Suite struct OpenCodeParserTests {
    @Test func fixtureGivesThreeWindowsAsLeft() throws {
        let reading = try OpenCodeParser.usage(fixture("opencode-usage-limits.json"), exitCode: 0, stderr: "", now: now).get()
        #expect(reading.provider == .opencode)
        #expect(reading.plan == "Go")
        #expect(reading.windows.map(\.kind) == [.session, .weekly, .monthly])
        // `percent` is used: 13% used is 87% left.
        #expect(reading.windows[0].remaining == 0.87)
        #expect(reading.windows[0].duration == TimeInterval(5 * 3600))
        #expect(reading.windows[0].resetsAt == Date(timeIntervalSince1970: 1_796_531_357))
        #expect(reading.windows[1].remaining == 0.82)
        #expect(reading.windows[1].duration == TimeInterval(7 * 86400))
        #expect(reading.windows[2].remaining == 0.91)
        #expect(reading.balance == nil)
    }

    /// The month before a 2027-01-03 reset has 31 days.
    @Test func monthlyDurationIsTheCalendarMonthBeforeTheReset() throws {
        let reading = try OpenCodeParser.usage(fixture("opencode-usage-limits.json"), exitCode: 0, stderr: "", now: now).get()
        #expect(reading.windows[2].duration == TimeInterval(31 * 86400))
        #expect(TextStyle.label(kind: .monthly, duration: reading.windows[2].duration) == "Month")
    }

    @Test func limitedMeterIsEmpty() throws {
        let object = setting(try fixtureObject("opencode-usage-limits.json"), ["data", "go", "weekly", "limited"], true)
        let reading = try OpenCodeParser.usage(encode(object), exitCode: 0, stderr: "", now: now).get()
        #expect(reading.windows[1].remaining == 0)
    }

    @Test func notSignedInOrNoGo() throws {
        let signedOut = setting(try fixtureObject("opencode-usage-limits.json"), ["data"], nil)
        #expect(OpenCodeParser.usage(try encode(signedOut), exitCode: 0, stderr: "", now: now) == .failure(.signedOut))
        let noGo = setting(try fixtureObject("opencode-usage-limits.json"), ["data", "go"], nil)
        #expect(OpenCodeParser.usage(try encode(noGo), exitCode: 0, stderr: "", now: now) == .failure(.noWindows))
    }

    @Test func dataThatIsNotAnObjectIsMalformedNotSignedOut() {
        #expect(OpenCodeParser.usage(Data(#"{"data":[]}"#.utf8), exitCode: 0, stderr: "", now: now) == .failure(.malformed))
    }

    @Test func limitedWithoutPercentIsStillEmpty() throws {
        let object = setting(try fixtureObject("opencode-usage-limits.json"), ["data", "go", "weekly", "percent"], nil)
        let limited = setting(object, ["data", "go", "weekly", "limited"], true)
        let reading = try OpenCodeParser.usage(encode(limited), exitCode: 0, stderr: "", now: now).get()
        #expect(reading.windows.map(\.kind) == [.session, .weekly, .monthly])
        #expect(reading.windows[1].remaining == 0)
    }

    @Test func errorsAndJunk() {
        #expect(OpenCodeParser.usage(Data("HTTP 503".utf8), exitCode: 1, stderr: "", now: now) == .failure(.exited))
        #expect(OpenCodeParser.usage(Data(), exitCode: 1, stderr: "Unauthorized: log in", now: now) == .failure(.signedOut))
        #expect(OpenCodeParser.usage(Data("<html>".utf8), exitCode: 0, stderr: "", now: now) == .failure(.malformed))
        let bad = #"{"data":{"go":{"rolling":{"percent":"x","limited":false,"resetsAt":1}}}}"#
        #expect(OpenCodeParser.usage(Data(bad.utf8), exitCode: 0, stderr: "", now: now) == .failure(.noWindows))
    }

    /// The monthly cycle length changes from month to month; its identity must not.
    @Test func monthlyIdentityIgnoresDuration() {
        let a = Window(kind: .monthly, remaining: 0.5, resetsAt: now, duration: 30 * 86400)
        let b = Window(kind: .monthly, remaining: 0.5, resetsAt: now, duration: 31 * 86400)
        #expect(a.identity(.opencode) == b.identity(.opencode))
        #expect(a.identity(.opencode) == "opencode/monthly/month")
    }
}

@Suite struct VeniceParserTests {
    @Test func fixtureGivesABalance() throws {
        let reading = try VeniceParser.balance(fixture("venice-rate-limits.json"), status: 200, now: now).get()
        #expect(reading.provider == .venice)
        #expect(reading.windows.isEmpty)
        #expect(reading.balance == Balance(usd: 25, diem: 0))
        #expect(reading.tightest == nil)
    }

    @Test func statusAndJunk() throws {
        #expect(VeniceParser.balance(Data(), status: 401, now: now) == .failure(.signedOut))
        #expect(VeniceParser.balance(Data(), status: 403, now: now) == .failure(.signedOut))
        #expect(VeniceParser.balance(Data(), status: 500, now: now) == .failure(.exited))
        #expect(VeniceParser.balance(Data("nope".utf8), status: 200, now: now) == .failure(.malformed))
        let noUSD = setting(try fixtureObject("venice-rate-limits.json"), ["data", "balances", "USD"], nil)
        #expect(VeniceParser.balance(try encode(noUSD), status: 200, now: now) == .failure(.malformed))
        let negative = setting(try fixtureObject("venice-rate-limits.json"), ["data", "balances", "USD"], -3)
        #expect(VeniceParser.balance(try encode(negative), status: 200, now: now) == .failure(.malformed))
    }

    @Test func money() {
        #expect(TextStyle.money(12.345678) == "$12.34")
        #expect(TextStyle.money(0) == "$0.00")
        #expect(TextStyle.money(1234.5) == "$1,234.50")
        #expect(TextStyle.diem(12.5) == "12.50")
    }
}

@Suite(.serialized) struct NewProviderProcessTests {
    @Test func openCodeAsksAPrivateServer() async throws {
        let home = try FakeHome()
        let body = try fixtureLine("opencode-usage-limits.json")
        let binary = try home.install("opencode", script: "cat <<'JSON'\n\(body)\nJSON\n")
        let reading = try await OpenCodeProvider(paths: home.paths, timeout: 5).fetch().get()
        #expect(reading.windows.count == 3)
        #expect(home.recorded(binary, "args") == ["api", "--standalone", "experimental.usage.limits"])
    }

    /// OpenCode files every working directory as a project, so all checks must share one (SPEC §3.1).
    @Test func openCodeAlwaysRunsInTheSameEmptyFolder() async throws {
        let home = try FakeHome()
        try home.install("opencode", script: "pwd -P >> \"$0.cwds\"\nls -A >> \"$0.found\"\nexit 1\n")
        for _ in 0..<2 { #expect(await OpenCodeProvider(paths: home.paths, timeout: 5).fetch() == .failure(.exited)) }
        let cwds = home.recorded(home.bin.appendingPathComponent("opencode"), "cwds")
        #expect(cwds.count == 2)
        #expect(Set(cwds).count == 1)
        #expect(cwds.first?.hasSuffix("/Library/Application Support/WaneBar/opencode-cwd") == true)
        #expect(home.recorded(home.bin.appendingPathComponent("opencode"), "found").isEmpty)
        #expect(FileManager.default.fileExists(atPath: home.paths.openCodeDirectory.path))
    }

    /// The Venice pause and lock must live under the given paths, like every other provider's.
    @Test func everyProviderGetsTheGivenPaths() throws {
        let home = try FakeHome()
        let venice = try #require(Accounts().providers(paths: home.paths).compactMap { $0 as? VeniceProvider }.first)
        #expect(venice.paths.home == home.root)
    }

    @Test func silentOpenCodeTimesOut() async throws {
        let home = try FakeHome()
        try home.install("opencode", script: "sleep 30\n")
        let started = Date()
        #expect(await OpenCodeProvider(paths: home.paths, timeout: 0.5).fetch() == .failure(.timedOut))
        #expect(Date().timeIntervalSince(started) < 3)
    }

    /// Found but cannot start (a broken interpreter line, a wrong architecture): an error, not "not found".
    @Test func binaryThatCannotStartIsAnError() async throws {
        let home = try FakeHome()
        let url = home.bin.appendingPathComponent("opencode")
        try "#!/nonexistent/interpreter\n".write(to: url, atomically: true, encoding: .utf8)
        chmod(url.path, 0o755)
        #expect(await OpenCodeProvider(paths: home.paths, timeout: 5).fetch() == .failure(.exited))
    }

    @Test func openCodeMissing() async throws {
        let home = try FakeHome()
        #expect(await OpenCodeProvider(paths: home.paths, timeout: 5).fetch() == .failure(.notInstalled))
    }

    @Test func veniceReadsTheKeyFromKeychainAndNeverPassesItOnACommandLine() async throws {
        let home = try FakeHome()
        let security = try home.install("security", script: """
        case "$*" in *"-s wane -a venice -w"*) exit 44 ;; *"-s agent-sync -a venice -w"*) echo 'k-123' ;; *) exit 9 ;; esac

        """)
        let body = try fixture("venice-rate-limits.json")
        let seen = Recorder()
        let provider = VeniceProvider(paths: home.paths, security: security, timeout: 5, request: { key in
            await seen.set(key)
            return (body, 200)
        })
        let reading = try await provider.fetch().get()
        #expect(reading.balance?.usd == 25)
        #expect(await seen.value == "k-123")
        #expect(home.recorded(security, "args") == ["find-generic-password", "-s", "agent-sync", "-a", "venice", "-w"])
        let json = String(decoding: try JSONEncoder().encode(Snapshot(readings: [reading])), as: UTF8.self)
        #expect(!json.contains("k-123"))
    }

    @Test func veniceWithoutAKeyIsNotInstalled() async throws {
        let home = try FakeHome()
        let security = try home.install("security", script: "exit 44\n")
        let provider = VeniceProvider(paths: home.paths, security: security, timeout: 5, request: { _ in
            Issue.record("no request without a key"); return nil
        })
        #expect(await provider.fetch() == .failure(.notInstalled))
    }

    @Test func veniceNetworkFailureIsTimedOut() async throws {
        let home = try FakeHome()
        let security = try home.install("security", script: "echo k\n")
        let provider = VeniceProvider(paths: home.paths, security: security, timeout: 5, request: { _ in nil })
        #expect(await provider.fetch() == .failure(.timedOut))
    }
}

@Suite struct VeniceRequestTests {
    /// A redirect would be a second request of Wane's own (SPEC §1.2): refused, the 3xx is the answer.
    @Test func redirectsAreRefused() async {
        let response = HTTPURLResponse(url: VeniceProvider.endpoint, statusCode: 302, httpVersion: nil, headerFields: nil)!
        let next = URLRequest(url: URL(string: "https://example.com/")!)
        let task = URLSession.shared.dataTask(with: VeniceProvider.endpoint)
        let followed = await NoRedirects().urlSession(URLSession.shared, task: task, willPerformHTTPRedirection: response,
                                                      newRequest: next)
        #expect(followed == nil)
        #expect(VeniceParser.balance(Data(), status: 302, now: now) == .failure(.exited))
    }
}

@Suite struct OldStateTests {
    /// state.json written before balances existed still loads.
    @Test func readingWithoutBalanceDecodes() throws {
        let json = #"{"provider":"claude","plan":"Max","windows":[],"fetchedAt":0}"#
        let reading = try JSONDecoder().decode(Reading.self, from: Data(json.utf8))
        #expect(reading.balance == nil)
        #expect(reading.provider == .claude)
    }
}

private actor Recorder {
    var value: String?
    func set(_ value: String) { self.value = value }
}
