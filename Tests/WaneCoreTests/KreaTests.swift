import Foundation
import Testing
@testable import WaneCore

private let noon = Date(timeIntervalSince1970: 1_800_000_000)
private let fresh = KreaTokens(client: "client-1", refresh: "refresh-1", access: "access-1", expires: 1_800_003_600)

/// A Keychain in one file: understands the three `security` commands WaneBar uses.
private func fakeSecurity(_ home: FakeHome) throws -> URL {
    try home.install("security", script: #"""
    printf '%s\n' "$*" >> "$0.calls"
    case "$1" in
      -i) read -r line; printf '%s' "$line" | sed 's/.*-w "\(.*\)"$/\1/' > "$0.item" ;;
      find-generic-password) [ -f "$0.item" ] && cat "$0.item" || exit 44 ;;
      delete-generic-password) rm -f "$0.item" ;;
    esac

    """#)
}

/// Krea as WaneBar sees it: the token endpoint, client registration and the MCP server.
private actor FakeKrea {
    var accepted: Set<String> = ["access-1"]
    var refreshable: Set<String> = ["refresh-1"]
    var stream = false
    var balance: Data
    private(set) var log: [String] = []
    private(set) var forms: [String] = []

    init(accepted: Set<String> = ["access-1"], refreshable: Set<String> = ["refresh-1"], stream: Bool = false) throws {
        (self.accepted, self.refreshable, self.stream) = (accepted, refreshable, stream)
        balance = try fixture("krea-balance.json")
    }

    func answer(_ request: URLRequest) -> (Data, HTTPURLResponse)? {
        let body = request.httpBody ?? Data()
        func reply(_ status: Int, _ object: Any?, headers: [String: String] = [:]) -> (Data, HTTPURLResponse) {
            let data = object.map { try! JSONSerialization.data(withJSONObject: $0) } ?? Data()
            return (data, HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!)
        }
        switch request.url {
        case KreaOAuth.register:
            log.append("register")
            return reply(201, ["client_id": "client-9"])
        case KreaOAuth.token:
            let form = String(decoding: body, as: UTF8.self)
            forms.append(form)
            log.append("token")
            let fields = URLComponents(string: "?" + form)!.queryItems!
            let refresh = fields.first { $0.name == "refresh_token" }?.value
            if let refresh, refreshable.remove(refresh) == nil { return reply(400, ["error": "invalid_grant"]) }
            refreshable.insert("refresh-2")
            accepted = ["access-2"]
            return reply(200, ["access_token": "access-2", "refresh_token": "refresh-2", "expires_in": 3600])
        case KreaProvider.endpoint:
            let message = JSON.object(body)!
            let method = message["method"] as! String
            log.append(method)
            let bearer = request.value(forHTTPHeaderField: "Authorization")!.dropFirst("Bearer ".count)
            guard accepted.contains(String(bearer)) else { return reply(401, nil) }
            switch method {
            case "initialize":
                return reply(200, ["jsonrpc": "2.0", "id": 1, "result": ["protocolVersion": "2025-03-26"]], headers: ["Mcp-Session-Id": "s1"])
            case "tools/call":
                guard request.value(forHTTPHeaderField: "Mcp-Session-Id") == "s1",
                      request.value(forHTTPHeaderField: "MCP-Protocol-Version") == "2025-03-26",
                      (message["params"] as? [String: Any])?["name"] as? String == "get_balance" else { return reply(400, nil) }
                let result: [String: Any] = ["jsonrpc": "2.0", "id": 2, "result": [
                    "content": [["type": "text", "text": String(decoding: balance, as: UTF8.self)]]]]
                guard stream else { return reply(200, result) }
                let line = String(decoding: try! JSONSerialization.data(withJSONObject: result), as: UTF8.self)
                let events = "event: message\r\ndata: {\"jsonrpc\":\"2.0\",\"method\":\"notifications/message\"}\r\n\r\nevent: message\r\ndata: \(line)\r\n\r\n"
                return (Data(events.utf8), reply(200, nil).1)
            default: return reply(202, nil)
            }
        default: return nil
        }
    }
}

private func balance(_ object: Any) -> Result<Reading, FetchError> {
    KreaParser.balance(["id": 2, "result": ["structuredContent": object]], now: noon)
}

@Suite struct KreaParserTests {
    @Test func unitsLeftOfTheMonthlyPlan() throws {
        let reading = try balance(try fixtureObject("krea-balance.json")).get()
        #expect(reading.plan == "Individual Pro")
        #expect(reading.windows == [Window(kind: .monthly, remaining: 0.450038, resetsAt: nil, duration: nil)])
        #expect(reading.units == 9100.75)
        #expect(reading.planUnits == 9000.75)
        #expect(reading.extraUnits == 100)
        #expect(Snapshot(readings: [reading]).lines(style: TextStyle(), now: noon).last == "Krea  Units  9,100  compute units")
    }

    @Test func otherShapes() throws {
        let good = try fixtureObject("krea-balance.json")
        #expect(balance(["balance_visible": false]) == .failure(.noWindows))
        #expect(balance(setting(good, ["compute_units", "total"], nil)) == .failure(.malformed))
        #expect(balance(setting(good, ["compute_units", "total"], -1)) == .failure(.malformed))
        // No monthly amount: the units alone, never a bar.
        let free = try balance(setting(good, ["plan", "monthly_compute_units"], 0)).get()
        #expect(free.windows.isEmpty)
        #expect(free.units == 9100.75)
        #expect(free.planUnits == nil)
        #expect(free.extraUnits == nil)
        let planOnly = try balance(setting(good, ["compute_units", "total"], 9000.75)).get()
        #expect(planOnly.extraUnits == nil)
        let inconsistent = try balance(setting(good, ["compute_units", "total"], 100)).get()
        #expect(inconsistent.units == 100)
        #expect(inconsistent.planUnits == nil)
        #expect(inconsistent.windows.isEmpty)
        #expect(KreaParser.balance(["result": ["isError": true]], now: noon) == .failure(.exited))
        #expect(KreaParser.balance(["error": ["code": -32603]], now: noon) == .failure(.exited))
        #expect(KreaParser.balance(["result": ["content": [["text": "hello"]]]], now: noon) == .failure(.malformed))
    }
}

@Suite(.serialized) struct KreaProviderTests {
    private func provider(_ home: FakeHome, _ security: URL, _ krea: FakeKrea) -> KreaProvider {
        KreaProvider(paths: home.paths, security: security, timeout: 10, now: { noon }, send: { await krea.answer($0) })
    }

    @Test func optionalRenewal() async throws {
        let home = try FakeHome()
        let url = home.paths.kreaRenewalFile
        let source = provider(home, try fakeSecurity(home), try FakeKrea())
        #expect(await source.keychain.save(fresh, until: .now() + 5))
        #expect(MonthlyRenewal(day: 0) == nil)
        #expect(MonthlyRenewal(day: 32) == nil)
        let renewal = try #require(MonthlyRenewal(day: 31))
        try renewal.save(to: url)
        #expect(MonthlyRenewal.load(from: url) == renewal)
        let reading = try await source.fetch().get()
        let window = try #require(reading.windows.first)
        #expect(window.dayOnly == true)
        #expect(Snapshot(readings: [reading]).lines(style: TextStyle(), now: noon).first?.contains("estimated reset Jan 31") == true)
        #expect(window.resetsAt == ISO8601DateFormatter().date(from: "2027-01-31T00:00:00Z"))
        #expect(window.duration == TimeInterval(31 * 86400))
        #expect(Pace.shown(for: window, now: noon).even != nil)
        var ledger = NotificationLedger()
        var current = reading
        for threshold in [0.20, 0.05] {
            current.windows[0].remaining = threshold
            let events = ledger.events(previous: reading, current: current, thresholds: [0.20, 0.05], now: noon, style: TextStyle())
            #expect(events.count == 1)
            let event = try #require(events.first)
            #expect(event.body == "Estimated reset Jan 31.")
            ledger.record(event, at: noon)
        }
        try MonthlyRenewal.clear(at: url)
        let cleared = try await source.fetch().get()
        #expect(cleared.windows.first?.resetsAt == nil)
        #expect(cleared.planUnits == reading.planUnits)
        try Data("32".utf8).write(to: url)
        #expect(MonthlyRenewal.load(from: url) == nil)
    }

    @Test func notConnectedAsksNothing() async throws {
        let home = try FakeHome()
        let krea = try FakeKrea()
        #expect(await provider(home, try fakeSecurity(home), krea).fetch() == .failure(.signedOut))
        #expect(await krea.log.isEmpty)
    }

    @Test(arguments: [false, true]) func readsTheBalance(stream: Bool) async throws {
        let home = try FakeHome()
        let security = try fakeSecurity(home)
        let krea = try FakeKrea(stream: stream)
        let provider = provider(home, security, krea)
        #expect(await provider.keychain.save(fresh, until: .now() + 5))
        let reading = try await provider.fetch().get()
        #expect(reading.units == 9100.75)
        #expect(await krea.log == ["initialize", "notifications/initialized", "tools/call"])
        let json = String(decoding: try JSONEncoder().encode(Snapshot(readings: [reading])), as: UTF8.self)
        for secret in [fresh.access, fresh.refresh] {
            #expect(!json.contains(secret))
            #expect(!home.recorded(security, "calls").joined().contains(secret))
        }
    }

    /// An access token past its hour, or one Krea stopped accepting early: renewed once, then saved.
    @Test(arguments: [true, false]) func renewsTheAccessToken(expired: Bool) async throws {
        let home = try FakeHome()
        let krea = try FakeKrea(accepted: [])
        let provider = provider(home, try fakeSecurity(home), krea)
        var old = fresh
        if expired { old.expires = 1_800_000_030 }
        #expect(await provider.keychain.save(old, until: .now() + 5))
        #expect(try await provider.fetch().get().units == 9100.75)
        #expect(await krea.log.filter { $0 == "token" }.count == 1)
        #expect(await provider.keychain.load(until: .now() + 5)
            == KreaTokens(client: "client-1", refresh: "refresh-2", access: "access-2", expires: 1_800_003_600))
    }

    /// Krea may accept a refresh token once, so a write that fails is tried again before it is lost.
    @Test func aFailedSaveIsRepeated() async throws {
        let home = try FakeHome()
        let security = try fakeSecurity(home)
        let provider = provider(home, security, try FakeKrea(accepted: []))
        #expect(await provider.keychain.save(fresh, until: .now() + 5))
        let script = try String(contentsOf: security, encoding: .utf8)
        try script.replacingOccurrences(of: "-i) ", with: "-i) if [ ! -f \"$0.once\" ]; then touch \"$0.once\"; exit 1; fi; ")
            .write(to: security, atomically: false, encoding: .utf8)
        #expect(try await provider.fetch().get().units == 9100.75)
        #expect(await provider.keychain.load(until: .now() + 5)?.refresh == "refresh-2")
    }

    @Test func aRevokedLoginAsksToConnectAgain() async throws {
        let home = try FakeHome()
        let krea = try FakeKrea(accepted: [], refreshable: [])
        let provider = provider(home, try fakeSecurity(home), krea)
        #expect(await provider.keychain.save(fresh, until: .now() + 5))
        #expect(await provider.fetch() == .failure(.signedOut))
        #expect(await krea.log == ["initialize", "token"])
    }

    @Test func noNetwork() async throws {
        let home = try FakeHome()
        let provider = KreaProvider(paths: home.paths, security: try fakeSecurity(home), timeout: 5, now: { noon }, send: { _ in nil })
        #expect(await provider.keychain.save(fresh, until: .now() + 5))
        #expect(await provider.fetch() == .failure(.timedOut))
    }
}

@Suite(.serialized) struct KreaKeychainTests {
    @Test func aLongLoginIsKeptWithoutItsAccessToken() async throws {
        let home = try FakeHome()
        let keychain = KreaKeychain(paths: home.paths, security: try fakeSecurity(home))
        var long = fresh
        long.access = String(repeating: "a", count: 4000)
        #expect(await keychain.save(long, until: .now() + 5))
        #expect(await keychain.load(until: .now() + 5) == KreaTokens(client: "client-1", refresh: "refresh-1", access: "", expires: 0))
    }

    @Test func tokensThatCouldBreakTheCommandAreRefused() async throws {
        let home = try FakeHome()
        let security = try fakeSecurity(home)
        for bad in ["a\" -A", "a\nb", "a,b", "ключ"] {
            var tokens = fresh
            tokens.refresh = bad
            #expect(!(await KreaKeychain(paths: home.paths, security: security).save(tokens, until: .now() + 5)))
        }
        #expect(home.recorded(security, "calls").isEmpty)
    }
}

@Suite(.serialized) struct KreaLoginTests {
    /// Plays the browser: visits the redirect address with these query values.
    private static func visit(_ authorize: URL, path: String? = nil, _ values: (String) -> String) async throws -> Int {
        let items = URLComponents(url: authorize, resolvingAgainstBaseURL: false)!.queryItems!
        func item(_ name: String) -> String { items.first { $0.name == name }!.value! }
        let redirect = path.map { item("redirect_uri").replacingOccurrences(of: "/callback", with: $0) } ?? item("redirect_uri")
        let (_, response) = try await URLSession.shared.data(from: URL(string: "\(redirect)?\(values(item("state")))")!)
        return (response as! HTTPURLResponse).statusCode
    }

    private func login(_ home: FakeHome, _ krea: FakeKrea, patience: TimeInterval = 10) throws -> KreaLogin {
        KreaLogin(paths: home.paths, security: try fakeSecurity(home), patience: patience, send: { await krea.answer($0) })
    }

    @Test func connectSavesALoginThatWorksAndDisconnectRemovesIt() async throws {
        let home = try FakeHome()
        let krea = try FakeKrea()
        let login = try login(home, krea)
        let failure = await login.connect { url in
            // A page on this Mac guessing the address changes nothing.
            #expect((try? await Self.visit(url) { _ in "code=evil&state=guess" }) == 404)
            #expect((try? await Self.visit(url, path: "/other") { "code=evil&state=\($0)" }) == 404)
            #expect((try? await Self.visit(url) { "code=good-1&state=\($0)" }) == 200)
        }
        #expect(failure == nil)
        let form = await krea.forms.first ?? ""
        #expect(form.contains("code=good-1&"))
        #expect(form.contains("client_id=client-9&code_verifier="))
        #expect(form.contains("redirect_uri=http%3A%2F%2F127.0.0.1%3A"))
        #expect(await login.keychain.load(until: .now() + 5)?.refresh == "refresh-2")
        #expect(await login.disconnect())
        #expect(await login.keychain.load(until: .now() + 5) == nil)
    }

    @Test func aDeniedRequest() async throws {
        let home = try FakeHome()
        let login = try login(home, try FakeKrea())
        #expect(await login.connect { _ = try? await Self.visit($0) { "error=access_denied&state=\($0)" } } == .denied)
        #expect(await login.keychain.load(until: .now() + 5) == nil)
    }

    @Test func nobodySignsIn() async throws {
        let home = try FakeHome()
        #expect(await (try login(home, try FakeKrea(), patience: 0.2)).connect { _ in } == .timedOut)
    }

    @Test func cancelStopsWaiting() async throws {
        let home = try FakeHome()
        let login = try login(home, try FakeKrea(), patience: 60)
        let started = Date()
        let task = Task { await login.connect { _ in } }
        try await Task.sleep(nanoseconds: 300_000_000)
        task.cancel()
        #expect(await task.value == .cancelled)
        #expect(Date().timeIntervalSince(started) < 5)
    }

    /// Cancelled when the code is already exchanged but another process holds the lock.
    @Test func cancelWhileWaitingForTheLockSavesNothing() async throws {
        let home = try FakeHome()
        let krea = try FakeKrea()
        let login = try login(home, krea)
        let lock = try #require(await ProviderLock.acquire(.krea, in: home.paths.lockDirectory, until: .now() + 1))
        let task = Task { await login.connect { _ = try? await Self.visit($0) { "code=good-1&state=\($0)" } } }
        while await krea.forms.isEmpty { try await Task.sleep(nanoseconds: 20_000_000) }
        try await Task.sleep(nanoseconds: 200_000_000)
        let started = Date()
        task.cancel()
        #expect(await task.value == .cancelled)
        #expect(Date().timeIntervalSince(started) < 2)
        lock.release()
        #expect(await login.keychain.load(until: .now() + 5) == nil)
    }

    /// A locked Keychain refuses both the delete and the read: the login is still there.
    @Test func disconnectDoesNotClaimWhatItCouldNotDo() async throws {
        let home = try FakeHome()
        let security = try home.install("security", script: "exit 36\n")
        #expect(!(await KreaLogin(paths: home.paths, security: security).disconnect()))
        try home.install("security", script: "exit 44\n")
        #expect(await KreaLogin(paths: home.paths, security: security).disconnect())
    }

    /// RFC 7636, appendix B.
    @Test func challenge() {
        let url = KreaOAuth.authorization(client: "c", redirect: "http://127.0.0.1:1/callback", state: "s",
                                          verifier: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk").absoluteString
        #expect(url.contains("code_challenge=E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM&code_challenge_method=S256"))
    }
}

/// Answers with a complete event and keeps the stream open.
private final class OpenStream: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil,
                                       headerFields: ["Content-Type": "text/event-stream; charset=utf-8"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        // URLSession may hold back the first 512 bytes to sniff the type.
        let events = ": \(String(repeating: "x", count: 2048))\n\nevent: message\ndata: {\"id\":2,\"result\":{}}\n\n"
        client?.urlProtocol(self, didLoad: Data(events.utf8))
    }
    override func stopLoading() {}
}

@Test func anEventStreamIsReadUntilTheReplyNotUntilItCloses() async throws {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [OpenStream.self]
    var request = KreaOAuth.json(KreaProvider.endpoint, ["id": 2, "method": "tools/call"])
    request.timeoutInterval = 5
    let started = Date()
    let answer = try #require(await KreaProvider.send(request, configuration: config))
    #expect(KreaParser.reply(answer.0, id: 2) != nil)
    #expect(Date().timeIntervalSince(started) < 3)
}
