import Foundation
import Testing
@testable import WaneCore

private func utc(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }
private let noon = utc("2027-01-20T12:00:00Z")
private let plan = CreditPlan(usd: 100, day: 15)!

private func credit(_ object: Any, plan: CreditPlan = plan, now: Date = noon) throws -> Result<Reading, FetchError> {
    AnthropicParser.credit(try encode(object), exitCode: 0, stderr: "", plan: plan, now: now)
}

@Suite struct CreditPlanTests {
    @Test(arguments: [
        (15, "2027-01-20T12:00:00Z", "2027-01-15T00:00:00Z", "2027-02-15T00:00:00Z"),
        (15, "2027-01-14T23:59:59Z", "2026-12-15T00:00:00Z", "2027-01-15T00:00:00Z"),
        (15, "2027-01-15T00:00:00Z", "2027-01-15T00:00:00Z", "2027-02-15T00:00:00Z"),
        (31, "2027-02-10T00:00:00Z", "2027-01-31T00:00:00Z", "2027-02-28T00:00:00Z"),
        (31, "2027-02-28T05:00:00Z", "2027-02-28T00:00:00Z", "2027-03-31T00:00:00Z"),
        (30, "2028-02-29T01:00:00Z", "2028-02-29T00:00:00Z", "2028-03-30T00:00:00Z"),
        (1, "2026-12-31T23:00:00Z", "2026-12-01T00:00:00Z", "2027-01-01T00:00:00Z"),
        (31, "2027-01-01T00:00:00Z", "2026-12-31T00:00:00Z", "2027-01-31T00:00:00Z"),
    ])
    func cycle(day: Int, now: String, start: String, end: String) {
        let cycle = CreditPlan(usd: 100, day: day)!.cycle(at: utc(now))
        #expect(cycle.start == utc(start))
        #expect(cycle.end == utc(end))
    }

    @Test func refusesNonsenseAlsoFromTheFile() throws {
        #expect(CreditPlan(usd: 0, day: 1) == nil)
        #expect(CreditPlan(usd: .nan, day: 1) == nil)
        #expect(CreditPlan(usd: 100, day: 0) == nil)
        #expect(CreditPlan(usd: 100, day: 32) == nil)
        let home = try FakeHome()
        #expect(CreditPlan.load(from: home.paths.creditFile) == nil)
        try plan.save(to: home.paths.creditFile)
        #expect(CreditPlan.load(from: home.paths.creditFile) == plan)
        try #"{"usd":100,"day":45}"#.write(to: home.paths.creditFile, atomically: true, encoding: .utf8)
        #expect(CreditPlan.load(from: home.paths.creditFile) == nil)
    }
}

@Suite struct AnthropicParserTests {
    @Test func subtractsTheCostFromTheCredit() throws {
        let reading = try credit(try fixtureObject("anthropic-cost.json")).get()
        #expect(reading.windows == [Window(kind: .monthly, remaining: 0.72395, resetsAt: utc("2027-02-15T00:00:00Z"), duration: 31 * 86400, dayOnly: true)])
        #expect(abs(reading.balance!.usd - 72.395) < 1e-9)
        #expect(reading.balance?.asOf == utc("2027-01-20T07:02:11Z"))
        let lines = Snapshot(readings: [reading]).lines(style: TextStyle(timeZone: TimeZone(identifier: "UTC")!), now: noon)
        #expect(lines == ["Anthropic API  Month     72%  resets Feb 15",
                          "Anthropic API  USD    $72.39  estimate · 4h old"])
    }

    /// The renewal hour is unknown, so none is shown, in any time zone and however close it is.
    @Test func theRenewalIsADayWithoutAnHour() throws {
        let window = try credit(try fixtureObject("anthropic-cost.json")).get().windows[0]
        #expect(try JSONDecoder().decode(Window.self, from: JSONEncoder().encode(window)) == window)
        for zone in ["Pacific/Honolulu", "UTC", "Pacific/Auckland"] {
            let style = TextStyle(timeZone: TimeZone(identifier: zone)!)
            #expect(style.subline(window, now: utc("2027-02-14T22:00:00Z")) == "Resets Feb 15")
            #expect(style.resetsAt(window.resetsAt, now: noon, dayOnly: true) == "Resets Feb 15")
        }
    }

    /// An empty answer is "nothing spent" only when the data reaches into this cycle.
    @Test func nothingSpentNeedsDataOfThisCycle() throws {
        func empty(_ refreshed: Any) -> [String: Any] { ["data": [Any](), "has_more": false, "data_refreshed_at": refreshed] }
        #expect(try credit(empty("2027-01-20T07:00:00Z")).get().tightest?.remaining == 1)
        #expect(try credit(empty(NSNull())) == .failure(.noWindows))
        #expect(try credit(empty("2027-01-14T23:00:00Z")) == .failure(.noWindows))
        #expect(try credit(empty("2027-01-15T00:00:00Z")) == .failure(.noWindows))
    }

    @Test func spendingPastTheCreditIsZeroLeft() throws {
        let reading = try credit(try fixtureObject("anthropic-cost.json"), plan: CreditPlan(usd: 20, day: 15)!).get()
        #expect(reading.tightest?.remaining == 0)
        #expect(reading.balance?.usd == 0)
    }

    @Test func refusesWhatItCannotCount() throws {
        let good = try fixtureObject("anthropic-cost.json")
        func with(_ cost: [String: Any]) -> Any { setting(good, ["data"], [["cost": cost]]) }
        #expect(try credit(with(["currency": "EUR", "amount": "1"])) == .failure(.malformed))
        #expect(try credit(with(["currency": "USD", "amount": "nan"])) == .failure(.malformed))
        #expect(try credit(with(["currency": "USD", "amount": "-5"])) == .failure(.malformed))
        #expect(try credit(with(["currency": "USD"])) == .failure(.malformed))
        #expect(try credit(setting(good, ["has_more"], true)) == .failure(.malformed))
        #expect(AnthropicParser.credit(Data("no".utf8), exitCode: 0, stderr: "", plan: plan, now: noon) == .failure(.malformed))
    }

    @Test(arguments: [
        ("You aren't logged in. Run: ant auth login", FetchError.signedOut),
        (#"401 Unauthorized {"type":"authentication_error"}"#, .signedOut),
        (#"403 Forbidden {"type":"permission_error","message":"requires org:admin"}"#, .signedOut),
        // An individual Console account has no cost reports: this answer was captured live on 2026-12-28.
        (#"GET "https://api.anthropic.com/v1/organizations/analytics/cost": 404 Not Found {"type":"error","error":{"type":"not_found_error","message":"Not found"}}"#, .noOrganization),
        (#"GET "/other": 404 Not Found {"type":"not_found_error"}"#, .exited),
        ("404 Not Found", .exited),
        ("connection to api.anthropic.com failed", .exited),
    ])
    func failures(stderr: String, error: FetchError) {
        #expect(AnthropicParser.credit(Data(), exitCode: 1, stderr: stderr, plan: plan, now: noon) == .failure(error))
    }
}

@Suite(.serialized) struct AnthropicProviderTests {
    @Test func asksForTheCycleWithItsOwnSignIn() async throws {
        let home = try FakeHome()
        let binary = try home.install("ant", script: "cat <<'JSON'\n\(try fixtureLine("anthropic-cost.json"))\nJSON\n")
        let provider = AnthropicProvider(paths: home.paths, timeout: 5, now: { noon })
        #expect(await provider.fetch() == .failure(.notConfigured))
        #expect(home.recorded(binary, "args").isEmpty)
        try plan.save(to: home.paths.creditFile)
        #expect(try await provider.fetch().get().balance != nil)
        #expect(home.recorded(binary, "args") == ["beta:organization:analytics:cost", "list", "--starting-at",
                                                  "2027-01-15T00:00:00Z", "--format", "raw"])
        #expect(home.recorded(binary, "env").contains("ANTHROPIC_CONFIG_DIR=\(home.root.path)/Library/Application Support/WaneBar/ant"))
    }

    @Test func missingCLI() async throws {
        let home = try FakeHome()
        #expect(await AnthropicProvider(paths: home.paths).fetch() == .failure(.notInstalled))
    }
}

@Suite struct OptInTextTests {
    @Test func theLabelSpeaksThemWithoutABar() {
        var states: [SourceID: ProviderState] = [:]
        states[.anthropic] = ProviderState(lastGood: Reading(provider: .anthropic, plan: nil, windows: [
            Window(kind: .monthly, remaining: 0.72, resetsAt: nil, duration: nil)], fetchedAt: noon))
        let model = MenuBarModel(states: states, enabled: [.anthropic, .krea], stale: [])
        #expect(model.accessibilityLabel == "WaneBar: Anthropic API 72% left")
        #expect(model.bars.count == 4)
        #expect(model.bars.allSatisfy { $0.level == nil })
    }

    /// Without a monthly amount there is no percentage, but the units are known.
    @Test func theLabelSpeaksUnitsWithoutAWindow() {
        let states: [SourceID: ProviderState] = [.krea: ProviderState(lastGood: Reading(
            provider: .krea, plan: nil, windows: [], units: 9_100, fetchedAt: noon))]
        let model = MenuBarModel(states: states, enabled: [.krea], stale: [])
        #expect(model.accessibilityLabel == "WaneBar: Krea 9,100 units")
    }

    @Test func messages() {
        #expect(FetchError.notInstalled.message(for: .anthropic) == "The Anthropic CLI (ant) not found.")
        #expect(FetchError.notConfigured.message(for: .anthropic) == "Set the monthly credit in Settings.")
        #expect(FetchError.noOrganization.message(for: .anthropic) == "Check access to cost reports.")
        // Waiting does not fix it, so the card must not promise a retry.
        #expect(FetchError.noOrganization.retryHint(next: noon.addingTimeInterval(300), now: noon) == nil)
        #expect(FetchError.signedOut.message(for: .krea) == "Connect Krea in Settings.")
        #expect(FetchError.exited.message(for: .krea) == "The Krea API returned an error.")
    }

    /// `state.json` from an earlier build has neither `units` nor `asOf`.
    @Test func earlierReadingsStillLoad() throws {
        let old = #"{"provider":"venice","windows":[],"balance":{"usd":25,"diem":0},"fetchedAt":0}"#
        let reading = try JSONDecoder().decode(Reading.self, from: Data(old.utf8))
        #expect(reading.units == nil)
        #expect(reading.planUnits == nil)
        #expect(reading.balance == Balance(usd: 25, diem: 0))
    }
}

/// Holds its first answer until released, like a CLI that is still running.
private final class Gated: UsageProvider, @unchecked Sendable {
    let provider = Provider.anthropic
    let gate = AsyncStream.makeStream(of: Void.self)
    @MainActor var usd = 50.0
    @MainActor var calls = 0

    func fetch() async -> Result<Reading, FetchError> {
        let (answer, call) = await MainActor.run { calls += 1; return (usd, calls) }
        if call == 1 { for await _ in gate.stream { break } }
        return .success(Reading(provider: .anthropic, plan: nil, windows: [], balance: Balance(usd: answer, diem: 0), fetchedAt: noon))
    }
}

@MainActor @Test func aCreditChangedDuringACheckIsAskedAgain() async throws {
    let home = try FakeHome()
    let provider = Gated()
    let store = UsageStore(providers: [provider], stateStore: StateStore(url: home.paths.stateFile), interval: 300, now: { noon })
    store.enabled = [.anthropic]
    let first = Task { await store.refresh(.manual) }
    while provider.calls == 0 { await Task.yield() }
    provider.usd = 150
    await store.settingsChanged(.anthropic)
    provider.gate.continuation.yield()
    await first.value
    #expect(provider.calls == 2)
    #expect(store.states[.anthropic]?.lastGood?.balance?.usd == 150)
    #expect(store.refreshing.isEmpty)
}
