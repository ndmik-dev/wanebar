import CryptoKit
import Foundation

/// WaneBar's own login at Krea (SPEC §3.8).
struct KreaTokens: Sendable, Equatable {
    var client: String
    var refresh: String
    /// Empty when both tokens would not fit in one Keychain item: the next check then renews it.
    var access: String
    /// Whole seconds since 1970.
    var expires: Int

    /// `client,expires,refresh,access`; nil when a part holds anything but token characters, so a
    /// token can never break out of the `security` command it is written with.
    var encoded: String? {
        let parts = [client, String(expires), refresh, access]
        guard !client.isEmpty, !refresh.isEmpty,
              parts.allSatisfy({ $0.range(of: #"^[A-Za-z0-9._~+/=-]*$"#, options: .regularExpression) != nil }) else { return nil }
        return parts.joined(separator: ",")
    }

    init(client: String, refresh: String, access: String, expires: Int) {
        (self.client, self.refresh, self.access, self.expires) = (client, refresh, access, expires)
    }

    init?(encoded: String) {
        let parts = encoded.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 4, let expires = Int(parts[1]) else { return nil }
        self.init(client: parts[0], refresh: parts[2], access: parts[3], expires: expires)
        guard self.encoded != nil else { return nil }
    }
}

/// The login as one Keychain item (service `wane`, account `krea`), through `/usr/bin/security` like
/// the Venice key, so the app and the `wane` CLI both read it without a prompt.
struct KreaKeychain: Sendable {
    var paths: Paths
    var security: URL = URL(fileURLWithPath: "/usr/bin/security")

    /// `security -i` cuts a command line at 4096 bytes.
    static let maxCommand = 4000

    func load(until deadline: DispatchTime) async -> KreaTokens? {
        guard let output = await run(["find-generic-password", "-s", "wane", "-a", "krea", "-w"], until: deadline),
              output.exitStatus == 0, !output.overflow else { return nil }
        return KreaTokens(encoded: String(decoding: output.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// The tokens go through stdin, never on a command line. `security -i` reports success either
    /// way, so the item is read back.
    func save(_ tokens: KreaTokens, until deadline: DispatchTime) async -> Bool {
        var tokens = tokens
        func command() -> String? { tokens.encoded.map { "add-generic-password -U -s wane -a krea -w \"\($0)\"" } }
        if let line = command(), line.utf8.count > Self.maxCommand { (tokens.access, tokens.expires) = ("", 0) }
        guard let line = command(), line.utf8.count <= Self.maxCommand else { return false }
        let spec = ProcessSpec(executable: security, arguments: ["-i"], environment: paths.environment(for: security),
                               interactive: true)
        guard let child = try? ChildProcess.launch(spec) else { return false }
        let sent = child.send(line)
        child.closeInput()
        let exited = await child.waitForExit(until: deadline)
        await child.terminate()
        guard sent, exited else { return false }
        return await load(until: deadline) == tokens
    }

    /// True when the item is gone: deleted, or never there (44, `errSecItemNotFound`).
    func delete(until deadline: DispatchTime) async -> Bool {
        let output = await run(["delete-generic-password", "-s", "wane", "-a", "krea"], until: deadline)
        return output.map { [0, 44].contains($0.exitStatus) } ?? false
    }

    private func run(_ arguments: [String], until deadline: DispatchTime) async -> ChildProcess.Collected? {
        let spec = ProcessSpec(executable: security, arguments: arguments, environment: paths.environment(for: security),
                               interactive: false)
        guard let child = try? ChildProcess.launch(spec) else { return nil }
        let output = await child.collect(until: deadline)
        await child.terminate()
        return output
    }
}

/// Krea's OAuth endpoints, from `https://www.krea.ai/.well-known/oauth-authorization-server`.
enum KreaOAuth {
    static let authorize = "https://www.krea.ai/auth/v1/oauth/authorize"
    static let token = URL(string: "https://www.krea.ai/auth/v1/oauth/token")!
    static let register = URL(string: "https://www.krea.ai/auth/v1/oauth/clients/register")!
    static let resource = "https://api.krea.ai/mcp"

    static func registration(redirect: String) -> URLRequest {
        json(register, [
            "client_name": "WaneBar", "redirect_uris": [redirect], "token_endpoint_auth_method": "none",
            "grant_types": ["authorization_code", "refresh_token"], "response_types": ["code"],
        ])
    }

    static func authorization(client: String, redirect: String, state: String, verifier: String) -> URL {
        let challenge = base64url(Data(SHA256.hash(data: Data(verifier.utf8))))
        return URL(string: authorize + "?" + form([
            ("response_type", "code"), ("client_id", client), ("redirect_uri", redirect), ("state", state),
            ("code_challenge", challenge), ("code_challenge_method", "S256"),
            ("scope", "profile email"), ("resource", resource),
        ]))!
    }

    static func exchange(code: String, client: String, redirect: String, verifier: String) -> URLRequest {
        post([("grant_type", "authorization_code"), ("code", code), ("redirect_uri", redirect),
              ("client_id", client), ("code_verifier", verifier), ("resource", resource)])
    }

    static func renewal(_ tokens: KreaTokens) -> URLRequest {
        post([("grant_type", "refresh_token"), ("refresh_token", tokens.refresh), ("client_id", tokens.client),
              ("resource", resource)])
    }

    /// The token endpoint's answer. A renewal without a new refresh token keeps the old one.
    static func tokens(_ answer: (Data, HTTPURLResponse)?, client: String, refresh old: String?,
                       now: Date) -> Result<KreaTokens, FetchError> {
        guard let (body, response) = answer else { return .failure(.timedOut) }
        if [400, 401, 403].contains(response.statusCode) { return .failure(.signedOut) }
        guard response.statusCode == 200 else { return .failure(.exited) }
        guard let object = JSON.object(body), let access = object["access_token"] as? String, !access.isEmpty,
              let refresh = object["refresh_token"] as? String ?? old else { return .failure(.malformed) }
        let lifetime = JSON.number(object["expires_in"]).flatMap { $0 > 0 && $0 < 1e9 ? $0 : nil } ?? 3600
        let tokens = KreaTokens(client: client, refresh: refresh, access: access,
                                expires: Int(now.timeIntervalSince1970 + lifetime))
        return tokens.encoded == nil ? .failure(.malformed) : .success(tokens)
    }

    static func random() -> String {
        var generator = SystemRandomNumberGenerator()
        return base64url(Data((0..<32).map { _ in UInt8.random(in: .min ... .max, using: &generator) }))
    }

    static func json(_ url: URL, _ body: [String: Any]) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        request.httpBody = try? JSONSerialization.data(withJSONObject: body, options: .sortedKeys)
        return request
    }

    private static func post(_ fields: [(String, String)]) -> URLRequest {
        var request = URLRequest(url: token)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = Data(form(fields).utf8)
        return request
    }

    private static func form(_ fields: [(String, String)]) -> String {
        let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return fields.map { "\($0)=\($1.addingPercentEncoding(withAllowedCharacters: unreserved)!)" }.joined(separator: "&")
    }

    private static func base64url(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

public enum KreaParser {
    /// The JSON-RPC reply with this id, from a plain JSON body or an event stream.
    static func reply(_ body: Data, id: Int) -> [String: Any]? {
        if let object = JSON.object(body) { return JSON.int(object["id"]) == id ? object : nil }
        let text = String(decoding: body, as: UTF8.self).replacingOccurrences(of: "\r\n", with: "\n")
        for event in text.components(separatedBy: "\n\n") {
            let data = event.split(separator: "\n").filter { $0.hasPrefix("data:") }.map { $0.dropFirst(5) }.joined(separator: "\n")
            if let object = JSON.object(Data(data.utf8)), JSON.int(object["id"]) == id { return object }
        }
        return nil
    }

    /// The `get_balance` answer: only `plan.{name, monthly_compute_units}` and `compute_units.{total, plan}`.
    static func balance(_ reply: [String: Any], now: Date, renewal: MonthlyRenewal? = nil) -> Result<Reading, FetchError> {
        guard let result = reply["result"] as? [String: Any], result["isError"] as? Bool != true else { return .failure(.exited) }
        let text = (result["content"] as? [[String: Any]])?.lazy.compactMap { $0["text"] as? String }.first
        guard let body = result["structuredContent"] as? [String: Any] ?? text.flatMap({ JSON.object(Data($0.utf8)) }) else {
            return .failure(.malformed)
        }
        // A workspace whose admins keep the balance to themselves.
        if body["balance_visible"] as? Bool == false { return .failure(.noWindows) }
        func amount(_ value: Any?) -> Double? { JSON.number(value).flatMap { $0 >= 0 && $0 < 1e12 ? $0 : nil } }
        let units = body["compute_units"] as? [String: Any]
        guard let total = amount(units?["total"]) else { return .failure(.malformed) }
        let plan = body["plan"] as? [String: Any]
        var windows: [Window] = [], planUnits: Double?
        if let monthly = amount(plan?["monthly_compute_units"]), monthly > 0, let left = amount(units?["plan"]), left <= total {
            let cycle = renewal.map { MonthlyRenewal.cycle(day: $0.day, at: now) }
            windows = [Window(kind: .monthly, remaining: Window.remaining(fraction: left / monthly),
                              resetsAt: cycle?.end, duration: cycle?.duration, dayOnly: cycle == nil ? nil : true)]
            planUnits = left
        }
        return .success(Reading(provider: .krea, plan: capitalised(plan?["name"] as? String), windows: windows,
                                units: total, planUnits: planUnits, fetchedAt: now))
    }
}

/// Krea has no CLI (SPEC §3.8): one call of the MCP tool `get_balance`, with WaneBar's own login.
public struct KreaProvider: UsageProvider {
    public let provider = Provider.krea
    var paths: Paths
    var keychain: KreaKeychain
    var timeout: TimeInterval
    var send: HTTP.Send
    var now: @Sendable () -> Date

    static let endpoint = URL(string: KreaOAuth.resource)!
    static let protocolVersion = "2025-06-18"

    public init(paths: Paths = .standard) {
        self.init(paths: paths, security: KreaKeychain(paths: paths).security)
    }

    init(paths: Paths, security: URL, timeout: TimeInterval = 25, now: @escaping @Sendable () -> Date = Date.init,
         send: @escaping HTTP.Send = { await KreaProvider.send($0) }) {
        self.paths = paths
        self.keychain = KreaKeychain(paths: paths, security: security)
        self.timeout = timeout
        self.now = now
        self.send = send
    }

    /// A server may keep the event stream open after the reply, so reading stops at the reply.
    static func send(_ request: URLRequest, configuration: URLSessionConfiguration = .ephemeral) async -> (Data, HTTPURLResponse)? {
        let id = JSON.object(request.httpBody ?? Data()).flatMap { JSON.int($0["id"]) }
        return await HTTP.send(request, configuration: configuration) { body in
            id.map { KreaParser.reply(body, id: $0) != nil } ?? false
        }
    }

    public func fetch() async -> Result<Reading, FetchError> {
        let deadline = DispatchTime.now() + timeout
        return await withLock(provider, paths: paths, until: deadline) {
            guard var tokens = await keychain.load(until: deadline) else { return .failure(.signedOut) }
            var renewed = false
            if tokens.access.isEmpty || Double(tokens.expires) < now().timeIntervalSince1970 + 60 {
                if let error = await renew(&tokens, until: deadline) { return .failure(error) }
                renewed = true
            }
            let result = await balance(tokens.access, until: deadline)
            guard result == .failure(.signedOut), !renewed else { return result }
            if let error = await renew(&tokens, until: deadline) { return .failure(error) }
            return await balance(tokens.access, until: deadline)
        }
    }

    /// Krea may accept a refresh token only once, so the new pair is saved before it is used.
    private func renew(_ tokens: inout KreaTokens, until deadline: DispatchTime) async -> FetchError? {
        let answer = await ask(KreaOAuth.renewal(tokens), until: deadline)
        switch KreaOAuth.tokens(answer, client: tokens.client, refresh: tokens.refresh, now: now()) {
        case .failure(let error): return error
        case .success(let new):
            tokens = new
            // Its own time and a second try: without the new pair the owner has to sign in again.
            if !(await keychain.save(new, until: .now() + 3)) { _ = await keychain.save(new, until: .now() + 3) }
            return nil
        }
    }

    private func balance(_ access: String, until deadline: DispatchTime) async -> Result<Reading, FetchError> {
        var session: String?
        var version: String?
        func post(_ message: [String: Any]) async -> Result<Data, FetchError> {
            var request = KreaOAuth.json(Self.endpoint, message.merging(["jsonrpc": "2.0"]) { $1 })
            request.setValue("Bearer \(access)", forHTTPHeaderField: "Authorization")
            request.setValue(session, forHTTPHeaderField: "Mcp-Session-Id")
            request.setValue(version, forHTTPHeaderField: "MCP-Protocol-Version")
            guard let (body, response) = await ask(request, until: deadline) else { return .failure(.timedOut) }
            if [401, 403].contains(response.statusCode) { return .failure(.signedOut) }
            guard (200..<300).contains(response.statusCode) else { return .failure(.exited) }
            session = response.value(forHTTPHeaderField: "Mcp-Session-Id") ?? session
            return .success(body)
        }
        let hello: [String: Any] = ["id": 1, "method": "initialize", "params": [
            "protocolVersion": Self.protocolVersion, "capabilities": [String: Any](),
            "clientInfo": ["name": "WaneBar", "version": Wane.version],
        ]]
        switch await post(hello) {
        case .failure(let error): return .failure(error)
        case .success(let body):
            guard let reply = KreaParser.reply(body, id: 1) else { return .failure(.malformed) }
            guard let result = reply["result"] as? [String: Any] else { return .failure(.exited) }
            version = result["protocolVersion"] as? String ?? Self.protocolVersion
        }
        if case .failure(let error) = await post(["method": "notifications/initialized"]) { return .failure(error) }
        let call: [String: Any] = ["id": 2, "method": "tools/call",
                                   "params": ["name": "get_balance", "arguments": [String: Any]()] as [String: Any]]
        return await post(call).flatMap { body in
            guard let reply = KreaParser.reply(body, id: 2) else { return .failure(.malformed) }
            return KreaParser.balance(reply, now: now(), renewal: MonthlyRenewal.load(from: paths.kreaRenewalFile))
        }
    }

    private func ask(_ request: URLRequest, until deadline: DispatchTime) async -> (Data, HTTPURLResponse)? {
        let now = DispatchTime.now()
        guard deadline > now else { return nil }
        var request = request
        request.timeoutInterval = Double(deadline.uptimeNanoseconds - now.uptimeNanoseconds) / 1e9
        return await send(request)
    }
}
