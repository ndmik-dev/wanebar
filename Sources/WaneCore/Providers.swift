import Foundation

/// Where WaneBar looks (SPEC §3.1). Tests pass temporary roots.
public struct Paths: Sendable {
    public var home: URL
    public var binaryDirectories: [URL]

    public init(home: URL, binaryDirectories: [URL]) {
        self.home = home
        self.binaryDirectories = binaryDirectories
    }

    public static var standard: Paths { standard(home: FileManager.default.homeDirectoryForCurrentUser) }

    /// The usual places first, then where the common installers put a CLI: OpenCode's script,
    /// bun, Volta, an npm prefix in the home folder, and nvm's Node versions, newest first.
    public static func standard(home: URL) -> Paths {
        let nvm = home.appendingPathComponent(".nvm/versions/node")
        let versions = ((try? FileManager.default.contentsOfDirectory(atPath: nvm.path)) ?? [])
            .sorted { $0.compare($1, options: .numeric) == .orderedDescending }
        return Paths(home: home, binaryDirectories: [
            home.appendingPathComponent(".local/bin"),
            URL(fileURLWithPath: "/opt/homebrew/bin"),
            URL(fileURLWithPath: "/usr/local/bin"),
            home.appendingPathComponent(".opencode/bin"),
            home.appendingPathComponent(".bun/bin"),
            home.appendingPathComponent(".volta/bin"),
            home.appendingPathComponent(".npm-global/bin"),
        ] + versions.map { nvm.appendingPathComponent("\($0)/bin") })
    }

    var supportFolder: URL { home.appendingPathComponent("Library/Application Support/WaneBar") }
    var lockDirectory: URL { supportFolder.appendingPathComponent("locks") }
    public var stateFile: URL { supportFolder.appendingPathComponent("state.json") }
    public var accountsFile: URL { supportFolder.appendingPathComponent("accounts.json") }
    /// OpenCode records every folder it runs in as a project in its own database, so all its checks
    /// share this one: a new folder per check would add a row each time (SPEC §3.1).
    var openCodeDirectory: URL { supportFolder.appendingPathComponent("opencode-cwd", isDirectory: true) }

    /// The app used to be called Wane: its folder moves to the new name once, unless the new one
    /// already exists. A failed move leaves both alone; the app then starts from an empty state.
    public func adoptOldSupportFolder() {
        let old = home.appendingPathComponent("Library/Application Support/Wane")
        let files = FileManager.default
        guard files.fileExists(atPath: old.path), !files.fileExists(atPath: supportFolder.path) else { return }
        try? files.moveItem(at: old, to: supportFolder)
    }

    /// First launch checks executables only. Venice requires explicit opt-in.
    public var availableProviders: Set<Provider> {
        let tools: [Provider: String] = [.claude: "claude", .codex: "codex", .gemini: "agy", .opencode: "opencode"]
        return Set(tools.compactMap { binary($0.value) == nil ? nil : $0.key })
    }

    func binary(_ name: String) -> URL? {
        binaryDirectories.map { $0.appendingPathComponent(name) }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    /// Nothing inherited: exactly these variables (SPEC §3.1).
    func environment(for binary: URL, extra: [String: String] = [:]) -> [String: String] {
        var env = [
            "HOME": home.path,
            "USER": NSUserName(),
            "LOGNAME": NSUserName(),
            "LANG": "en_US.UTF-8",
            "TMPDIR": NSTemporaryDirectory(),
            "PATH": "\(binary.deletingLastPathComponent().path):/usr/bin:/bin:/usr/sbin:/sbin",
        ]
        env.merge(extra) { $1 }
        return env
    }
}

public protocol UsageProvider: Sendable {
    var provider: Provider { get }
    /// Which login this asks; the provider's default home unless it is an extra account.
    var source: SourceID { get }
    func fetch() async -> Result<Reading, FetchError>
}

extension UsageProvider {
    public var source: SourceID { SourceID(provider) }
}

extension Collection where Element == any UsageProvider {
    /// Runs `fetch` for every provider concurrently, and the sources of one provider one after
    /// another (they share its lock, SPEC §2.1). `deliver` sees each answer as it arrives; a source
    /// waiting its turn starts only if `stillWanted` says so then (it may have been turned off).
    func fetchAll(isolation: isolated (any Actor)? = #isolation,
                  stillWanted: (SourceID) -> Bool = { _ in true },
                  skipped: (SourceID) -> Void = { _ in },
                  _ deliver: (SourceID, Result<Reading, FetchError>) async -> Void) async {
        var queues: [Provider: [any UsageProvider]] = [:]
        for source in self { queues[source.provider, default: []].append(source) }
        await withTaskGroup(of: (Provider, SourceID, Result<Reading, FetchError>).self) { group in
            for provider in Array(queues.keys) {
                let next = queues[provider]!.removeFirst()
                group.addTask { (provider, next.source, await next.fetch()) }
            }
            for await (provider, source, result) in group {
                await deliver(source, result)
                while let next = queues[provider]?.first {
                    queues[provider]?.removeFirst()
                    guard stillWanted(next.source) else { skipped(next.source); continue }
                    group.addTask { (provider, next.source, await next.fetch()) }
                    break
                }
            }
        }
    }
}

/// Takes the provider's cross-process lock, runs `body` with a launched child, and always
/// terminates the child and releases the lock afterwards. Under the lock, a pause recorded by
/// another process stops the call, and a tripped guard is recorded before anyone else can start.
private func withChild(_ provider: Provider, _ spec: ProcessSpec, paths: Paths, until deadline: DispatchTime,
                       _ body: (ChildProcess) async -> Result<Reading, FetchError>) async -> Result<Reading, FetchError> {
    await withLock(provider, paths: paths, until: deadline) {
        let child: ChildProcess
        // The binary was found, so a failed start is an error of the CLI, not a missing one.
        do { child = try ChildProcess.launch(spec) } catch { return .failure(.exited) }
        let result = await body(child)
        await child.terminate()
        return result
    }
}

private func withLock(_ provider: Provider, paths: Paths, until deadline: DispatchTime,
                      _ body: () async -> Result<Reading, FetchError>) async -> Result<Reading, FetchError> {
    guard let lock = await ProviderLock.acquire(provider, in: paths.lockDirectory, until: deadline) else {
        return .failure(.timedOut)
    }
    defer { lock.release() }
    let state = StateStore(url: paths.stateFile)
    if state.load().paused.contains(provider) { return .failure(.guardTripped) }
    let result = await body()
    if case .failure(let error) = result, error.pausesProvider {
        try? state.update { $0.paused.insert(provider) }
    }
    return result
}

/// The environment an extra account adds: its home in the provider's `Accounts.homeVariable`.
/// Nil when the account cannot be asked: its folder is gone or is the default home, or the login
/// it must hold is missing or is the default one. The CLI is then not started, so an extra account
/// never falls back to the default login (SPEC §2.1).
func accountEnvironment(_ account: Account?, paths: Paths) -> [String: String]? {
    guard let account else { return [:] }
    let provider = account.provider
    let folder = account.folder(userHome: paths.home)
    guard let variable = Accounts.homeVariable(provider), Accounts.isFolder(folder) else { return nil }
    if let home = Accounts.defaultHome(provider, userHome: paths.home),
       !Accounts.footprint(provider, home: home).isDisjoint(with: Accounts.footprint(provider, home: folder)) {
        return nil
    }
    if let file = Accounts.loginFile(provider, home: folder), !Accounts.isFile(file) { return nil }
    return [variable: folder.path]
}

/// The account's local id on a reading, so it lands under its own source.
private func tagged(_ result: Result<Reading, FetchError>, _ account: Account?) -> Result<Reading, FetchError> {
    result.map { reading in
        var reading = reading
        reading.account = account?.id
        return reading
    }
}

/// Reads lines until `match` returns a value; nil from `match` skips the line.
private func readUntil<T>(_ child: ChildProcess, until deadline: DispatchTime, _ match: (Data) -> T?) async -> Result<T, FetchError> {
    while true {
        switch await child.nextLine(until: deadline) {
        case .line(let line): if let value = match(line) { return .success(value) }
        case .eof: return .failure(.exited)
        case .timedOut: return .failure(.timedOut)
        }
    }
}

// MARK: - Claude (SPEC §3.2)

public struct ClaudeProvider: UsageProvider {
    public let provider = Provider.claude
    /// An extra account (SPEC §2.1), asked with `CLAUDE_CONFIG_DIR`; nil for the CLI's default home.
    let account: Account?
    var paths: Paths
    var timeout: TimeInterval
    var now: @Sendable () -> Date

    public init(account: Account? = nil, paths: Paths = .standard, timeout: TimeInterval = 25,
                now: @escaping @Sendable () -> Date = Date.init) {
        self.account = account
        self.paths = paths
        self.timeout = timeout
        self.now = now
    }

    public var source: SourceID { SourceID(provider, account: account?.id) }

    static let arguments = [
        "-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
        "--no-session-persistence", "--safe-mode", "--strict-mcp-config",
        "--settings", #"{"disableAllHooks":true}"#,
    ]
    static let initialize = #"{"type":"control_request","request_id":"i1","request":{"subtype":"initialize"}}"#
    static let getUsage = #"{"type":"control_request","request_id":"u1","request":{"subtype":"get_usage","skip_behaviors":true}}"#

    public func fetch() async -> Result<Reading, FetchError> {
        guard let binary = paths.binary("claude") else { return .failure(.notInstalled) }
        guard let extra = accountEnvironment(account, paths: paths) else { return .failure(.accountMissing) }
        let spec = ProcessSpec(executable: binary, arguments: Self.arguments,
                               environment: paths.environment(for: binary, extra: extra), interactive: true)
        let deadline = DispatchTime.now() + timeout
        let result = await withChild(provider, spec, paths: paths, until: deadline) { child in
            guard child.send(Self.initialize) else { return .failure(.exited) }
            switch await readUntil(child, until: deadline, { ClaudeParser.controlResponse($0, id: "i1") }) {
            case .failure(let error): return .failure(error)
            case .success(false): return .failure(.exited)
            case .success(true): break
            }
            guard child.send(Self.getUsage) else { return .failure(.exited) }
            return await readUntil(child, until: deadline, { ClaudeParser.controlResponse($0, id: "u1") == nil ? nil : $0 })
                .flatMap { ClaudeParser.usage($0, now: now()) }
        }
        return tagged(result, account)
    }
}

// MARK: - Codex (SPEC §3.3)

public struct CodexProvider: UsageProvider {
    public let provider = Provider.codex
    /// An extra account (SPEC §2.1), asked with `CODEX_HOME`; nil for the CLI's default home.
    let account: Account?
    var paths: Paths
    var timeout: TimeInterval
    var now: @Sendable () -> Date

    public init(account: Account? = nil, paths: Paths = .standard, timeout: TimeInterval = 15,
                now: @escaping @Sendable () -> Date = Date.init) {
        self.account = account
        self.paths = paths
        self.timeout = timeout
        self.now = now
    }

    static var initialize: String {
        #"{"id":1,"method":"initialize","params":{"clientInfo":{"name":"wane","version":"\#(Wane.version)"}}}"#
    }
    static let initialized = #"{"method":"initialized"}"#
    static let read = #"{"id":2,"method":"account/rateLimits/read","params":null}"#

    public var source: SourceID { SourceID(provider, account: account?.id) }

    public func fetch() async -> Result<Reading, FetchError> {
        guard let binary = paths.binary("codex") else { return .failure(.notInstalled) }
        guard let extra = accountEnvironment(account, paths: paths) else { return .failure(.accountMissing) }
        let spec = ProcessSpec(executable: binary, arguments: ["app-server", "--stdio"],
                               environment: paths.environment(for: binary, extra: extra), interactive: true)
        let deadline = DispatchTime.now() + timeout
        let result = await withChild(provider, spec, paths: paths, until: deadline) { child in
            guard child.send(Self.initialize) else { return .failure(.exited) }
            switch await readUntil(child, until: deadline, { CodexParser.replyId($0) == 1 ? $0 : nil }) {
            case .failure(let error): return .failure(error)
            case .success(let reply): if CodexParser.isError(reply) { return .failure(.exited) }
            }
            guard child.send(Self.initialized), child.send(Self.read) else { return .failure(.exited) }
            return await readUntil(child, until: deadline, { CodexParser.replyId($0) == 2 ? $0 : nil })
                .flatMap { CodexParser.rateLimits($0, now: now()) }
        }
        return tagged(result, account)
    }
}

// MARK: - Gemini through the Antigravity CLI (SPEC §3.4)

public struct GeminiProvider: UsageProvider {
    public let provider = Provider.gemini
    var paths: Paths
    var timeout: TimeInterval
    var now: @Sendable () -> Date

    public init(paths: Paths = .standard, timeout: TimeInterval = 60, now: @escaping @Sendable () -> Date = Date.init) {
        self.paths = paths
        self.timeout = timeout
        self.now = now
    }

    /// A subcommand that takes no prompt, so it cannot become a model turn (SPEC §3.4).
    static let arguments = ["usage", "--json"]

    public func fetch() async -> Result<Reading, FetchError> {
        guard let binary = paths.binary("agy") else { return .failure(.notInstalled) }
        let environment = paths.environment(for: binary)
        let deadline = DispatchTime.now() + timeout
        // An older CLI has no `usage` subcommand and might read the word as a prompt.
        let check = ProcessSpec(executable: binary, arguments: ["--version"], environment: environment, interactive: false)
        guard let versionChild = try? ChildProcess.launch(check) else { return .failure(.exited) }
        let version = await versionChild.collect(until: deadline)
        await versionChild.terminate()
        guard let version else { return .failure(.timedOut) }
        guard version.exitStatus == 0, !version.overflow,
              AntigravityParser.hasUsageCommand(String(decoding: version.stdout, as: UTF8.self)) else {
            return .failure(.outdated)
        }
        let spec = ProcessSpec(executable: binary, arguments: Self.arguments, environment: environment, interactive: false)
        return await withChild(provider, spec, paths: paths, until: deadline) { child in
            guard let output = await child.collect(until: deadline) else { return .failure(.timedOut) }
            if output.overflow { return .failure(.malformed) }
            return AntigravityParser.usage(output.stdout, exitCode: output.exitStatus, stderr: output.stderrTail, now: now())
        }
    }
}

// MARK: - OpenCode Go (SPEC §3.5)

public struct OpenCodeProvider: UsageProvider {
    public let provider = Provider.opencode
    /// An extra profile (SPEC §2.1): another data root, asked with `XDG_DATA_HOME`, which moves the
    /// database that holds OpenCode's logins. Nil for the CLI's default data folder.
    let account: Account?
    var paths: Paths
    var timeout: TimeInterval
    var now: @Sendable () -> Date

    public init(account: Account? = nil, paths: Paths = .standard, timeout: TimeInterval = 20,
                now: @escaping @Sendable () -> Date = Date.init) {
        self.account = account
        self.paths = paths
        self.timeout = timeout
        self.now = now
    }

    public var source: SourceID { SourceID(provider, account: account?.id) }

    /// A private server inside the child's process group, so nothing outlives the call.
    static let arguments = ["api", "--standalone", "experimental.usage.limits"]

    public func fetch() async -> Result<Reading, FetchError> {
        guard let binary = paths.binary("opencode") else { return .failure(.notInstalled) }
        guard let extra = accountEnvironment(account, paths: paths) else { return .failure(.accountMissing) }
        let spec = ProcessSpec(executable: binary, arguments: Self.arguments,
                               environment: paths.environment(for: binary, extra: extra), interactive: false,
                               persistentDirectory: paths.openCodeDirectory)
        let deadline = DispatchTime.now() + timeout
        let result = await withChild(provider, spec, paths: paths, until: deadline) { child in
            guard let output = await child.collect(until: deadline) else { return .failure(.timedOut) }
            if output.overflow { return .failure(.malformed) }
            return OpenCodeParser.usage(output.stdout, exitCode: output.exitStatus, stderr: output.stderrTail, now: now())
        }
        return tagged(result, account)
    }
}

// MARK: - Venice balance (SPEC §3.6)

public struct VeniceProvider: UsageProvider {
    public let provider = Provider.venice
    /// Body and HTTP status, or nil when the request did not complete.
    public typealias Request = @Sendable (_ key: String) async -> (Data, Int)?

    var paths: Paths
    var security: URL
    var timeout: TimeInterval
    var request: Request
    var now: @Sendable () -> Date

    /// Keychain items tried in order, account "venice": WaneBar's own (service `wane`, like the CLI), then the one agent-sync keeps.
    static let keychainServices = ["wane", "agent-sync"]
    static let endpoint = URL(string: "https://api.venice.ai/api/v1/api_keys/rate_limits")!

    public init(paths: Paths = .standard, security: URL = URL(fileURLWithPath: "/usr/bin/security"),
                timeout: TimeInterval = 15, now: @escaping @Sendable () -> Date = Date.init,
                request: Request? = nil) {
        self.paths = paths
        self.security = security
        self.timeout = timeout
        self.now = now
        self.request = request ?? { key in await Self.get(key, timeout: timeout) }
    }

    public func fetch() async -> Result<Reading, FetchError> {
        let deadline = DispatchTime.now() + timeout
        return await withLock(provider, paths: paths, until: deadline) {
            guard let key = await apiKey(until: deadline) else { return .failure(.notInstalled) }
            guard let (body, status) = await request(key) else { return .failure(.timedOut) }
            return VeniceParser.balance(body, status: status, now: now())
        }
    }

    /// The key comes back on the child's stdout; it is never on a command line, logged or stored.
    func apiKey(until deadline: DispatchTime) async -> String? {
        for service in Self.keychainServices {
            let spec = ProcessSpec(executable: security,
                                   arguments: ["find-generic-password", "-s", service, "-a", "venice", "-w"],
                                   environment: paths.environment(for: security), interactive: false)
            guard let child = try? ChildProcess.launch(spec) else { return nil }
            let output = await child.collect(until: deadline)
            await child.terminate()
            guard let output, output.exitStatus == 0, !output.overflow else { continue }
            let key = String(decoding: output.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            if !key.isEmpty, !key.contains(where: \.isWhitespace) { return key }
        }
        return nil
    }

    /// The one network request WaneBar makes itself (SPEC §1.2): no cookies, no cache, no redirects,
    /// at most 1 MB read, nothing stored.
    static func get(_ key: String, timeout: TimeInterval,
                    configuration: URLSessionConfiguration = .ephemeral) async -> (Data, Int)? {
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        let session = URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: endpoint)
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        guard let (bytes, response) = try? await session.bytes(for: request),
              let http = response as? HTTPURLResponse else { return nil }
        var data = Data()
        do {
            for try await byte in bytes {
                data.append(byte)
                // Too big for a balance: keep the status, drop the body (the parser then says malformed).
                if data.count > 1 << 20 { return (Data(), http.statusCode) }
            }
        } catch { return nil }
        return (data, http.statusCode)
    }
}

/// Answers a redirect with the 3xx itself instead of a second request.
final class NoRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        nil
    }
}

extension Accounts {
    /// One provider per source, in display order: the default ones, then one per extra account.
    public func providers(paths: Paths = .standard) -> [any UsageProvider] {
        Provider.allCases.flatMap { provider -> [any UsageProvider] in
            let accounts = extra.filter { $0.provider == provider }
            switch provider {
            case .claude: return [ClaudeProvider(paths: paths)] + accounts.map { ClaudeProvider(account: $0, paths: paths) }
            case .codex: return [CodexProvider(paths: paths)] + accounts.map { CodexProvider(account: $0, paths: paths) }
            case .gemini: return [GeminiProvider(paths: paths)]
            case .opencode: return [OpenCodeProvider(paths: paths)] + accounts.map { OpenCodeProvider(account: $0, paths: paths) }
            case .venice: return [VeniceProvider(paths: paths)]
            }
        }
    }
}
