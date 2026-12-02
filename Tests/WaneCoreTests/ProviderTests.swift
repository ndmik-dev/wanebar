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
}

@Suite(.serialized) struct GeminiProviderTests {
    private let release = "1.5.17-test"
    private let profile = ".t3/userdata/providers/antigravity/abc123"

    private func setUp(_ home: FakeHome, output: String) throws -> URL {
        try home.write(#"{"releaseId":"\#(release)"}"#, to: ".t3/tools/antigravity-acp/darwin-arm64/active.json")
        try home.write(#"{"auth":{}}"#, to: "\(profile)/antigravity-acp/settings.json")
        let dir = home.root.appendingPathComponent(".t3/tools/antigravity-acp/darwin-arm64/versions/\(release)")
        return try home.install("antigravity", at: dir, script: "touch \"$0.ran\"\ncat <<'JSON'\n\(output)\nJSON\n")
    }

    private func ran(_ binary: URL) -> Bool {
        FileManager.default.fileExists(atPath: binary.path + ".ran")
    }

    @Test func readsUsageWithProfileAndForcedSetting() async throws {
        let home = try FakeHome()
        let binary = try setUp(home, output: try fixtureLine("agy-usage.json"))
        let reading = try await GeminiProvider(paths: home.paths, timeout: 5).fetch().get()
        #expect(reading.windows.count == 2)
        #expect(home.recorded(binary, "args") == GeminiProvider.arguments)
        let env = home.recorded(binary, "env")
        #expect(env.contains { $0.hasPrefix("GEMINI_HOME=") && $0.hasSuffix("/" + profile) })
        #expect(!env.contains { $0.hasPrefix("AGY_CLI_FORCE_FILE_TOKEN_STORAGE=") })
    }

    @Test func signedOutAnswerDoesNotPause() async throws {
        let home = try FakeHome()
        _ = try setUp(home, output: try fixtureLine("agy-auth-error.json"))
        #expect(await GeminiProvider(paths: home.paths, timeout: 5).fetch() == .failure(.signedOut))
        #expect(StateStore(url: home.paths.stateFile).load().paused.isEmpty)
    }

    @Test func profileSettingDisablingSlashCommandsBlocksTheCall() async throws {
        let home = try FakeHome()
        let binary = try setUp(home, output: try fixtureLine("agy-usage.json"))
        try home.write(#"{"disableSlashCommands":true}"#, to: "\(profile)/antigravity-acp/settings.json")
        #expect(await GeminiProvider(paths: home.paths, timeout: 5).fetch() == .failure(.slashCommandsDisabled))
        #expect(!ran(binary))
    }

    @Test func userSettingDisablingSlashCommandsBlocksTheCall() async throws {
        let home = try FakeHome()
        let binary = try setUp(home, output: try fixtureLine("agy-usage.json"))
        try home.write(#"{"disableSlashCommands": true}"#, to: ".gemini/antigravity-cli/settings.json")
        #expect(await GeminiProvider(paths: home.paths, timeout: 5).fetch() == .failure(.slashCommandsDisabled))
        #expect(!ran(binary))
    }

    @Test func modelTurnTripsTheGuard() async throws {
        let home = try FakeHome()
        let turned = String(decoding: try JSONSerialization.data(withJSONObject:
            setting(try fixtureObject("agy-usage.json"), ["num_turns"], 1)), as: UTF8.self)
        _ = try setUp(home, output: turned)
        #expect(await GeminiProvider(paths: home.paths, timeout: 5).fetch() == .failure(.guardTripped))
    }

    @Test func missingOrUnsafeInstall() async throws {
        let home = try FakeHome()
        #expect(await GeminiProvider(paths: home.paths, timeout: 5).fetch() == .failure(.notInstalled))
        _ = try setUp(home, output: "{}")
        try home.write(#"{"releaseId":"../../../bin"}"#, to: ".t3/tools/antigravity-acp/darwin-arm64/active.json")
        #expect(await GeminiProvider(paths: home.paths, timeout: 5).fetch() == .failure(.notInstalled))
    }

    @Test func signedOut() async throws {
        let home = try FakeHome()
        try home.write(#"{"releaseId":"\#(release)"}"#, to: ".t3/tools/antigravity-acp/darwin-arm64/active.json")
        try FileManager.default.createDirectory(at: home.root.appendingPathComponent(profile), withIntermediateDirectories: true)
        let dir = home.root.appendingPathComponent(".t3/tools/antigravity-acp/darwin-arm64/versions/\(release)")
        try home.install("antigravity", at: dir, script: "echo \"Error: authentication required. Run 'antigravity' to log in\" >&2\nexit 1\n")
        #expect(await GeminiProvider(paths: home.paths, timeout: 5).fetch() == .failure(.signedOut))
    }
}
