import Foundation
import Testing
@testable import WaneCore

/// A fake home with a bin directory; fake CLIs record their arguments and environment next to themselves.
struct FakeHome {
    let root: URL
    var bin: URL { root.appendingPathComponent("bin") }
    var paths: Paths { Paths(home: root, binaryDirectories: [bin]) }

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("wane-home-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("bin"), withIntermediateDirectories: true)
    }

    @discardableResult
    func install(_ name: String, at dir: URL? = nil, script: String) throws -> URL {
        let dir = dir ?? bin
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(name)
        let recorder = "printf '%s\\n' \"$@\" > \"$0.args\"\nenv | sort > \"$0.env\"\n"
        try ("#!/bin/sh\n" + recorder + script).write(to: url, atomically: true, encoding: .utf8)
        chmod(url.path, 0o755)
        return url
    }

    func write(_ text: String, to relative: String) throws {
        let url = root.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    func recorded(_ binary: URL, _ suffix: String) -> [String] {
        ((try? String(contentsOf: URL(fileURLWithPath: binary.path + "." + suffix), encoding: .utf8)) ?? "")
            .split(separator: "\n").map(String.init)
    }
}

/// The fixture as one JSON line, which is what the CLIs print.
func fixtureLine(_ name: String) throws -> String {
    String(decoding: try JSONSerialization.data(withJSONObject: try fixtureObject(name)), as: UTF8.self)
}

private let initOK = #"{"type":"control_response","response":{"subtype":"success","request_id":"i1","response":{}}}"#

private func claudeScript(usageLine: String, initLine: String = initOK) -> String {
    """
    read first
    case "$first" in *'"subtype":"initialize"'*) ;; *) exit 9 ;; esac
    echo '{"type":"system","subtype":"init"}'
    echo '\(initLine)'
    read second
    case "$second" in *'"subtype":"get_usage"'*) ;; *) exit 9 ;; esac
    cat <<'JSON'
    \(usageLine)
    JSON
    sleep 30

    """
}

@Suite(.serialized) struct ClaudeProviderTests {
    @Test func readsUsageInOrder() async throws {
        let home = try FakeHome()
        let binary = try home.install("claude", script: claudeScript(usageLine: try fixtureLine("claude-get-usage.json")))
        let reading = try await ClaudeProvider(paths: home.paths, timeout: 5).fetch().get()
        #expect(reading.windows.count == 2)
        #expect(home.recorded(binary, "args") == ClaudeProvider.arguments)
        let env = home.recorded(binary, "env").map { String($0.prefix { $0 != "=" }) }
        #expect(Set(env).isSubset(of: ["HOME", "USER", "LOGNAME", "LANG", "TMPDIR", "PATH", "PWD", "SHLVL", "_", "OLDPWD"]))
        #expect(home.recorded(binary, "env").contains("HOME=\(home.root.path)"))
    }

    @Test func initErrorIsExited() async throws {
        let home = try FakeHome()
        let failing = #"{"type":"control_response","response":{"subtype":"error","request_id":"i1","error":"bad"}}"#
        try home.install("claude", script: claudeScript(usageLine: "{}", initLine: failing))
        #expect(await ClaudeProvider(paths: home.paths, timeout: 5).fetch() == .failure(.exited))
    }

    @Test func signedOut() async throws {
        let home = try FakeHome()
        let line = #"{"type":"control_response","response":{"subtype":"error","request_id":"u1","error":"Not logged in. Please run /login"}}"#
        try home.install("claude", script: claudeScript(usageLine: line))
        #expect(await ClaudeProvider(paths: home.paths, timeout: 5).fetch() == .failure(.signedOut))
    }

    @Test func silentCLITimesOut() async throws {
        let home = try FakeHome()
        try home.install("claude", script: "sleep 30\n")
        let started = Date()
        #expect(await ClaudeProvider(paths: home.paths, timeout: 0.5).fetch() == .failure(.timedOut))
        #expect(Date().timeIntervalSince(started) < 3)
    }

    @Test func exitingCLIIsExited() async throws {
        let home = try FakeHome()
        try home.install("claude", script: "exit 1\n")
        #expect(await ClaudeProvider(paths: home.paths, timeout: 5).fetch() == .failure(.exited))
    }

    @Test func notInstalled() async throws {
        let home = try FakeHome()
        #expect(await ClaudeProvider(paths: home.paths, timeout: 5).fetch() == .failure(.notInstalled))
    }
}

@Suite(.serialized) struct CodexProviderTests {
    @Test func silentAppServerTimesOut() async throws {
        let home = try FakeHome()
        try home.install("codex", script: "sleep 30\n")
        let started = Date()
        #expect(await CodexProvider(paths: home.paths, timeout: 0.5).fetch() == .failure(.timedOut))
        #expect(Date().timeIntervalSince(started) < 3)
    }

    private func script(initReply: String = #"{"id":1,"result":{"userAgent":"x"}}"#, reply: String) -> String {
        """
        read init
        case "$init" in *'"method":"initialize"'*) ;; *) exit 9 ;; esac
        case "$init" in *jsonrpc*) exit 8 ;; esac
        echo '{"method":"remoteControl/status/changed","params":{}}'
        echo '\(initReply)'
        read initialized
        case "$initialized" in *'"method":"initialized"'*) ;; *) exit 9 ;; esac
        read request
        case "$request" in *'account/rateLimits/read'*) ;; *) exit 9 ;; esac
        echo '{"method":"account/rateLimits/updated","params":{}}'
        cat <<'JSON'
        \(reply)
        JSON
        sleep 30

        """
    }

    @Test func readsRateLimits() async throws {
        let home = try FakeHome()
        let binary = try home.install("codex", script: script(reply: try fixtureLine("codex-rate-limits.json")))
        let reading = try await CodexProvider(paths: home.paths, timeout: 5).fetch().get()
        #expect(reading.plan == "Team")
        #expect(home.recorded(binary, "args") == ["app-server", "--stdio"])
    }

    @Test func initErrorIsExited() async throws {
        let home = try FakeHome()
        try home.install("codex", script: script(initReply: #"{"id":1,"error":{"message":"nope"}}"#, reply: "{}"))
        #expect(await CodexProvider(paths: home.paths, timeout: 5).fetch() == .failure(.exited))
    }

    @Test func signedOut() async throws {
        let home = try FakeHome()
        try home.install("codex", script: script(reply: #"{"id":2,"error":{"message":"Not logged in. Run codex login."}}"#))
        #expect(await CodexProvider(paths: home.paths, timeout: 5).fetch() == .failure(.signedOut))
    }

    /// A home whose copied token went stale answers 401 (seen 2026-12-16).
    @Test func unauthorizedIsSignedOut() async throws {
        let home = try FakeHome()
        let message = "failed to fetch codex rate limits: GET https://chatgpt.com/backend-api/wham/usage failed: 401 Unauthorized"
        try home.install("codex", script: script(reply: #"{"id":2,"error":{"message":"\#(message)"}}"#))
        #expect(await CodexProvider(paths: home.paths, timeout: 5).fetch() == .failure(.signedOut))
    }

    @Test func defaultSourceRunsWithoutCodexHome() async throws {
        let home = try FakeHome()
        let binary = try home.install("codex", script: script(reply: try fixtureLine("codex-rate-limits.json")))
        let reading = try await CodexProvider(paths: home.paths, timeout: 5).fetch().get()
        #expect(reading.account == nil)
        #expect(!home.recorded(binary, "env").contains { $0.hasPrefix("CODEX_HOME=") })
    }

    @Test func extraAccountRunsWithItsHome() async throws {
        let home = try FakeHome()
        let binary = try home.install("codex", script: script(reply: try fixtureLine("codex-rate-limits.json")))
        try FileManager.default.createDirectory(at: home.root.appendingPathComponent(".codex-personal"), withIntermediateDirectories: true)
        let account = Account(id: "3fa9c2d1", provider: .codex, label: "Personal", home: "~/.codex-personal")
        let provider = CodexProvider(account: account, paths: home.paths, timeout: 5)
        #expect(provider.source == SourceID(.codex, account: "3fa9c2d1"))
        let reading = try await provider.fetch().get()
        #expect(reading.source == provider.source)
        #expect(home.recorded(binary, "env").contains("CODEX_HOME=\(home.root.path)/.codex-personal"))
    }

    /// A deleted folder never falls back to the default login: the CLI is not started.
    @Test func missingAccountFolder() async throws {
        let home = try FakeHome()
        let binary = try home.install("codex", script: script(reply: try fixtureLine("codex-rate-limits.json")))
        let account = Account(id: "3fa9c2d1", provider: .codex, label: "Personal", home: "~/.codex-gone")
        #expect(await CodexProvider(account: account, paths: home.paths, timeout: 5).fetch() == .failure(.accountMissing))
        #expect(home.recorded(binary, "args").isEmpty)
    }

    @Test func accountsMakeOneCodexProviderEach() {
        var accounts = Accounts()
        accounts.extra = [Account(id: "3fa9c2d1", provider: .codex, label: "Personal", home: "~/.codex-personal")]
        #expect(accounts.providers().map(\.source) == [.claude, .codex, SourceID(.codex, account: "3fa9c2d1"), .gemini, .opencode, .venice])
    }
}

@Suite(.serialized) struct GeminiProviderTests {
    /// A fake `agy`: `--version` prints `version`, anything else runs `script`.
    static func agy(version: String = "1.5.30", _ script: String) -> String {
        "if [ \"$1\" = --version ]; then echo '\(version)'; exit 0; fi\ntouch \"$0.ran\"\n" + script
    }

    /// The standalone Antigravity CLI, `agy`, in one of the usual binary directories.
    private func setUp(_ home: FakeHome, version: String = "1.5.30", output: String) throws -> URL {
        try home.install("agy", script: Self.agy(version: version, "cat <<'JSON'\n\(output)\nJSON\n"))
    }

    private func ran(_ binary: URL) -> Bool {
        FileManager.default.fileExists(atPath: binary.path + ".ran")
    }

    @Test func readsUsageThroughTheSubcommandAndNoProfile() async throws {
        let home = try FakeHome()
        let binary = try setUp(home, output: try fixtureLine("agy-usage.json"))
        let reading = try await GeminiProvider(paths: home.paths, timeout: 5).fetch().get()
        #expect(reading.windows.count == 2)
        #expect(GeminiProvider.arguments == ["usage", "--json"])
        #expect(home.recorded(binary, "args") == GeminiProvider.arguments)
        let env = home.recorded(binary, "env")
        #expect(!env.contains { $0.hasPrefix("GEMINI_HOME=") })
        #expect(!env.contains { $0.hasPrefix("AGY_CLI_FORCE_FILE_TOKEN_STORAGE=") })
    }

    /// Before 1.5.22 there is no `usage` subcommand, and the word might be taken as a prompt.
    @Test func olderCLIIsNeverAsked() async throws {
        let home = try FakeHome()
        let binary = try setUp(home, version: "1.5.21", output: try fixtureLine("agy-usage.json"))
        #expect(await GeminiProvider(paths: home.paths, timeout: 5).fetch() == .failure(.outdated))
        #expect(!ran(binary))
        #expect(!FetchError.outdated.pausesProvider)
    }

    @Test func unreadableVersionIsNeverAsked() async throws {
        let home = try FakeHome()
        let binary = try setUp(home, version: "antigravity dev build", output: try fixtureLine("agy-usage.json"))
        #expect(await GeminiProvider(paths: home.paths, timeout: 5).fetch() == .failure(.outdated))
        #expect(!ran(binary))
    }

    /// The copy bundled with T3 Code is never used, even when it is the only one.
    @Test func ignoresTheT3BundledCopy() async throws {
        let home = try FakeHome()
        try home.write(#"{"releaseId":"1.5.17"}"#, to: ".t3/tools/antigravity-acp/darwin-arm64/active.json")
        let dir = home.root.appendingPathComponent(".t3/tools/antigravity-acp/darwin-arm64/versions/1.5.17")
        let bundled = try home.install("antigravity", at: dir, script: "touch \"$0.ran\"\n")
        #expect(await GeminiProvider(paths: home.paths, timeout: 5).fetch() == .failure(.notInstalled))
        #expect(!ran(bundled))
    }

    @Test func signedOutAnswerDoesNotPause() async throws {
        let home = try FakeHome()
        _ = try setUp(home, output: try fixtureLine("agy-auth-error.json"))
        #expect(await GeminiProvider(paths: home.paths, timeout: 5).fetch() == .failure(.signedOut))
        #expect(StateStore(url: home.paths.stateFile).load().paused.isEmpty)
    }

    /// `agy usage` takes no prompt, so a settings file no longer matters.
    @Test func slashCommandSettingDoesNotMatter() async throws {
        let home = try FakeHome()
        _ = try setUp(home, output: try fixtureLine("agy-usage.json"))
        try home.write(#"{"disableSlashCommands": true}"#, to: ".gemini/antigravity-cli/settings.json")
        #expect(await GeminiProvider(paths: home.paths, timeout: 5).fetch().map(\.windows.count) == .success(2))
    }

    @Test func modelTurnTripsTheGuard() async throws {
        let home = try FakeHome()
        let turned = String(decoding: try JSONSerialization.data(withJSONObject:
            setting(try fixtureObject("agy-usage.json"), ["num_turns"], 1)), as: UTF8.self)
        _ = try setUp(home, output: turned)
        #expect(await GeminiProvider(paths: home.paths, timeout: 5).fetch() == .failure(.guardTripped))
    }

    @Test func missingInstall() async throws {
        let home = try FakeHome()
        #expect(await GeminiProvider(paths: home.paths, timeout: 5).fetch() == .failure(.notInstalled))
    }

    /// A hang (a network stall, a sleep in the middle) is an ordinary error: no prompt was sent.
    @Test func timeoutDoesNotPause() async throws {
        let home = try FakeHome()
        try home.install("agy", script: Self.agy("sleep 5\n"))
        #expect(await GeminiProvider(paths: home.paths, timeout: 0.5).fetch() == .failure(.timedOut))
        #expect(StateStore(url: home.paths.stateFile).load().paused.isEmpty)
    }

    @Test func textReplyIsMalformed() async throws {
        let home = try FakeHome()
        try home.install("agy", script: Self.agy("echo 'Here is your usage summary.'\n"))
        #expect(await GeminiProvider(paths: home.paths, timeout: 5).fetch() == .failure(.malformed))
    }

    @Test func overflowIsMalformed() async throws {
        let home = try FakeHome()
        try home.install("agy", script: Self.agy("head -c 5000000 /dev/zero | tr '\\0' a\n"))
        #expect(await GeminiProvider(paths: home.paths, timeout: 10).fetch() == .failure(.malformed))
    }

    @Test func crashWithoutOutputIsAnOrdinaryError() async throws {
        let home = try FakeHome()
        try home.install("agy", script: Self.agy("echo 'dyld: library not loaded' >&2\nexit 1\n"))
        #expect(await GeminiProvider(paths: home.paths, timeout: 5).fetch() == .failure(.exited))
    }

    @Test func signedOut() async throws {
        let home = try FakeHome()
        try home.install("agy", script: Self.agy("echo \"Error: authentication required. Run 'agy' to log in\" >&2\nexit 1\n"))
        #expect(await GeminiProvider(paths: home.paths, timeout: 5).fetch() == .failure(.signedOut))
    }
}

@Suite struct BinaryLookupTests {
    @Test func usualInstallersAreFound() throws {
        let home = try FakeHome()
        for version in ["v9.11.2", "v22.3.0", "v20.1.0"] {
            try FileManager.default.createDirectory(at: home.root.appendingPathComponent(".nvm/versions/node/\(version)/bin"),
                                                    withIntermediateDirectories: true)
        }
        let dirs = Paths.standard(home: home.root).binaryDirectories.map(\.path)
        let root = home.root.path
        #expect(Array(dirs.prefix(3)) == ["\(root)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin"])
        for dir in [".opencode/bin", ".bun/bin", ".volta/bin", ".npm-global/bin"] {
            #expect(dirs.contains("\(root)/\(dir)"))
        }
        // The newest Node first, compared as numbers.
        let nvm = dirs.filter { $0.contains("/.nvm/") }
        #expect(nvm == ["v22.3.0", "v20.1.0", "v9.11.2"].map { "\(root)/.nvm/versions/node/\($0)/bin" })
    }
}
