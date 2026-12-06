import Foundation

/// Where Wane looks (SPEC §3.1). Tests pass temporary roots.
public struct Paths: Sendable {
    public var home: URL
    public var binaryDirectories: [URL]

    public init(home: URL, binaryDirectories: [URL]) {
        self.home = home
        self.binaryDirectories = binaryDirectories
    }

    public static var standard: Paths {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return Paths(home: home, binaryDirectories: [
            home.appendingPathComponent(".local/bin"),
            URL(fileURLWithPath: "/opt/homebrew/bin"),
            URL(fileURLWithPath: "/usr/local/bin"),
        ])
    }

    var t3: URL { home.appendingPathComponent(".t3") }
    var antigravityTools: URL { t3.appendingPathComponent("tools/antigravity-acp/darwin-arm64") }
    var antigravityProfiles: URL { t3.appendingPathComponent("userdata/providers/antigravity") }
    var antigravityUserSettings: URL { home.appendingPathComponent(".gemini/antigravity-cli/settings.json") }
    var lockDirectory: URL { home.appendingPathComponent("Library/Application Support/Wane/locks") }
    public var stateFile: URL { home.appendingPathComponent("Library/Application Support/Wane/state.json") }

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
    func fetch() async -> Result<Reading, FetchError>
}

/// Takes the provider's cross-process lock, runs `body` with a launched child, and always
/// terminates the child and releases the lock afterwards. Under the lock, a pause recorded by
/// another process stops the call, and a tripped guard is recorded before anyone else can start.
private func withChild(_ provider: Provider, _ spec: ProcessSpec, paths: Paths, until deadline: Date,
                       _ body: (ChildProcess) async -> Result<Reading, FetchError>) async -> Result<Reading, FetchError> {
    await withLock(provider, paths: paths, until: deadline) {
        let child: ChildProcess
        do { child = try ChildProcess.launch(spec) } catch { return .failure(.notInstalled) }
        let result = await body(child)
        await child.terminate()
        return result
    }
}

private func withLock(_ provider: Provider, paths: Paths, until deadline: Date,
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

/// Reads lines until `match` returns a value; nil from `match` skips the line.
private func readUntil<T>(_ child: ChildProcess, until deadline: Date, _ match: (Data) -> T?) async -> Result<T, FetchError> {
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
    var paths: Paths
    var timeout: TimeInterval
    var now: @Sendable () -> Date

    public init(paths: Paths = .standard, timeout: TimeInterval = 25, now: @escaping @Sendable () -> Date = Date.init) {
        self.paths = paths
        self.timeout = timeout
        self.now = now
    }

    static let arguments = [
        "-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
        "--no-session-persistence", "--safe-mode", "--strict-mcp-config",
        "--settings", #"{"disableAllHooks":true}"#,
    ]
    static let initialize = #"{"type":"control_request","request_id":"i1","request":{"subtype":"initialize"}}"#
    static let getUsage = #"{"type":"control_request","request_id":"u1","request":{"subtype":"get_usage","skip_behaviors":true}}"#

    public func fetch() async -> Result<Reading, FetchError> {
        guard let binary = paths.binary("claude") else { return .failure(.notInstalled) }
        let spec = ProcessSpec(executable: binary, arguments: Self.arguments,
                               environment: paths.environment(for: binary), interactive: true)
        let deadline = Date().addingTimeInterval(timeout)
        return await withChild(provider, spec, paths: paths, until: deadline) { child in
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
    }
}

// MARK: - Codex (SPEC §3.3)

public struct CodexProvider: UsageProvider {
    public let provider = Provider.codex
    var paths: Paths
    var timeout: TimeInterval
    var now: @Sendable () -> Date

    public init(paths: Paths = .standard, timeout: TimeInterval = 15, now: @escaping @Sendable () -> Date = Date.init) {
        self.paths = paths
        self.timeout = timeout
        self.now = now
    }

    static var initialize: String {
        #"{"id":1,"method":"initialize","params":{"clientInfo":{"name":"wane","version":"\#(Wane.version)"}}}"#
    }
    static let initialized = #"{"method":"initialized"}"#
    static let read = #"{"id":2,"method":"account/rateLimits/read","params":null}"#

    public func fetch() async -> Result<Reading, FetchError> {
        guard let binary = paths.binary("codex") else { return .failure(.notInstalled) }
        let spec = ProcessSpec(executable: binary, arguments: ["app-server", "--stdio"],
                               environment: paths.environment(for: binary), interactive: true)
        let deadline = Date().addingTimeInterval(timeout)
        return await withChild(provider, spec, paths: paths, until: deadline) { child in
            guard child.send(Self.initialize) else { return .failure(.exited) }
            switch await readUntil(child, until: deadline, { CodexParser.replyId($0) == 1 ? $0 : nil }) {
            case .failure(let error): return .failure(error)
            case .success(let reply): if CodexParser.isError(reply) { return .failure(.exited) }
            }
            guard child.send(Self.initialized), child.send(Self.read) else { return .failure(.exited) }
            return await readUntil(child, until: deadline, { CodexParser.replyId($0) == 2 ? $0 : nil })
                .flatMap { CodexParser.rateLimits($0, now: now()) }
        }
    }
}

// MARK: - Gemini through Antigravity (SPEC §3.4)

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

    static let arguments = ["-p", "/usage", "--output-format", "json", "--settings", #"{"disableSlashCommands":false}"#]

    public struct Location: Equatable, Sendable {
        public var binary: URL
        public var profile: URL
    }

    public func locate() -> Location? {
        let tools = paths.antigravityTools
        guard let data = try? Data(contentsOf: tools.appendingPathComponent("active.json")),
              let release = JSON.object(data)?["releaseId"] as? String,
              !release.isEmpty, !release.contains("/"), !release.contains("..") else { return nil }
        let binary = tools.appendingPathComponent("versions/\(release)/antigravity")
        guard FileManager.default.isExecutableFile(atPath: binary.path) else { return nil }
        let keys: [URLResourceKey] = [.isDirectoryKey, .contentModificationDateKey]
        let profiles = (try? FileManager.default.contentsOfDirectory(at: paths.antigravityProfiles,
                                                                     includingPropertiesForKeys: keys)) ?? []
        let directories = profiles.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
        let newest = directories.max {
            let a = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let b = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return a < b
        }
        return newest.map { Location(binary: binary, profile: $0) }
    }

    /// Pre-check: any settings file that sets (or might set) `disableSlashCommands`.
    func slashCommandsDisabled(profile: URL) -> Bool {
        [profile.appendingPathComponent("antigravity-acp/settings.json"), paths.antigravityUserSettings].contains { url in
            guard FileManager.default.fileExists(atPath: url.path) else { return false }
            guard let data = try? Data(contentsOf: url) else { return true }
            return AntigravityParser.disablesSlashCommands(data)
        }
    }

    public func fetch() async -> Result<Reading, FetchError> {
        guard let location = locate() else { return .failure(.notInstalled) }
        if slashCommandsDisabled(profile: location.profile) { return .failure(.slashCommandsDisabled) }
        let env = paths.environment(for: location.binary, extra: ["GEMINI_HOME": location.profile.path])
        let spec = ProcessSpec(executable: location.binary, arguments: Self.arguments, environment: env, interactive: false)
        let deadline = Date().addingTimeInterval(timeout)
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
    var paths: Paths
    var timeout: TimeInterval
    var now: @Sendable () -> Date

    public init(paths: Paths = .standard, timeout: TimeInterval = 20, now: @escaping @Sendable () -> Date = Date.init) {
        self.paths = paths
        self.timeout = timeout
        self.now = now
    }

    /// A private server inside the child's process group, so nothing outlives the call.
    static let arguments = ["api", "--standalone", "experimental.usage.limits"]

    public func fetch() async -> Result<Reading, FetchError> {
        guard let binary = paths.binary("opencode") else { return .failure(.notInstalled) }
        let spec = ProcessSpec(executable: binary, arguments: Self.arguments,
                               environment: paths.environment(for: binary), interactive: false)
        let deadline = Date().addingTimeInterval(timeout)
        return await withChild(provider, spec, paths: paths, until: deadline) { child in
            guard let output = await child.collect(until: deadline) else { return .failure(.timedOut) }
            if output.overflow { return .failure(.malformed) }
            return OpenCodeParser.usage(output.stdout, exitCode: output.exitStatus, stderr: output.stderrTail, now: now())
        }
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

    /// Keychain items tried in order, account "venice": Wane's own, then the one agent-sync keeps.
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
        let deadline = Date().addingTimeInterval(timeout)
        return await withLock(provider, paths: paths, until: deadline) {
            guard let key = await apiKey(until: deadline) else { return .failure(.notInstalled) }
            guard let (body, status) = await request(key) else { return .failure(.timedOut) }
            return VeniceParser.balance(body, status: status, now: now())
        }
    }

    /// The key comes back on the child's stdout; it is never on a command line, logged or stored.
    func apiKey(until deadline: Date) async -> String? {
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

    /// The one network request Wane makes itself (SPEC §1.2): no cookies, no cache, no redirects,
    /// at most 1 MB read, nothing stored.
    static func get(_ key: String, timeout: TimeInterval) async -> (Data, Int)? {
        let configuration = URLSessionConfiguration.ephemeral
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
