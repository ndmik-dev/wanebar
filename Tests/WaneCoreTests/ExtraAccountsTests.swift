import Foundation
import Testing
@testable import WaneCore

private let claudeID = "7c41be09"
private let claudeSide = SourceID(.claude, account: claudeID)

private func tempHome() throws -> URL {
    let url = testFolder.appendingPathComponent("wane-extra-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func makeFolders(_ names: [String], in home: URL) throws {
    for name in names {
        try FileManager.default.createDirectory(at: home.appendingPathComponent(name), withIntermediateDirectories: true)
    }
}

/// Extra accounts beyond Codex: only CLIs with an official, documented per-login home take them.
@Suite struct ExtraAccountRulesTests {
    @Test func onlyCLIsWithAnOfficialHomeTakeExtras() {
        #expect(Accounts.extraProviders == [.claude, .codex, .opencode])
        for provider in Provider.allCases {
            #expect(Accounts.supportsExtra(provider) == Accounts.extraProviders.contains(provider))
        }
        #expect(Accounts.homeVariable(.claude) == "CLAUDE_CONFIG_DIR")
        #expect(Accounts.homeVariable(.codex) == "CODEX_HOME")
        #expect(Accounts.homeVariable(.gemini) == nil)
        #expect(Accounts.homeVariable(.opencode) == "XDG_DATA_HOME")
        #expect(Accounts.homeVariable(.venice) == nil)
        let user = URL(fileURLWithPath: "/Users/kate")
        #expect(Accounts.defaultHome(.claude, userHome: user)?.path == "/Users/kate/.claude")
        #expect(Accounts.defaultHome(.codex, userHome: user)?.path == "/Users/kate/.codex")
        #expect(Accounts.defaultHome(.opencode, userHome: user)?.path == "/Users/kate/.local/share")
        #expect(Accounts.defaultHome(.gemini, userHome: user) == nil)
        #expect(Accounts.defaultHome(.venice, userHome: user) == nil)
    }

    @Test func loadKeepsClaudeAndDropsUnsupportedOrSharedFolders() throws {
        let home = try tempHome()
        try makeFolders([".claude", ".codex", ".claude-side", ".codex-personal"], in: home)
        let url = home.appendingPathComponent("accounts.json")
        try """
        {"defaultLabels": {"claude": "Work", "codex": "Work"},
         "extra": [
          {"id": "\(claudeID)", "provider": "claude", "label": "Personal", "home": "~/.claude-side"},
          {"id": "11111111", "provider": "claude", "label": "Default", "home": "~/.claude"},
          {"id": "22222222", "provider": "claude", "label": "Codex", "home": "~/.codex"},
          {"id": "33333333", "provider": "codex", "label": "Personal", "home": "~/.codex-personal"},
          {"id": "44444444", "provider": "claude", "label": "Shared", "home": "~/.codex-personal"},
          {"id": "55555555", "provider": "codex", "label": "Shared", "home": "~/.claude-side"},
          {"id": "66666666", "provider": "gemini", "label": "Other", "home": "~/.gemini-2"},
          {"id": "88888888", "provider": "venice", "label": "Other", "home": "~/.venice-2"}
         ]}
        """.write(to: url, atomically: true, encoding: .utf8)
        let accounts = Accounts.load(from: url, userHome: home)
        #expect(accounts.extra.map(\.id) == [claudeID, "33333333"])
        #expect(accounts.defaultLabels == [.claude: "Work", .codex: "Work"])
    }

    /// A legacy Codex-only file loads exactly as before.
    @Test func legacyCodexFileIsUnchanged() throws {
        let home = try tempHome()
        try makeFolders([".codex", ".codex-personal"], in: home)
        let url = home.appendingPathComponent("accounts.json")
        try """
        {"defaultLabels": {"codex": "Work"},
         "extra": [{"id": "3fa9c2d1", "provider": "codex", "label": "Personal", "home": "~/.codex-personal"}]}
        """.write(to: url, atomically: true, encoding: .utf8)
        var expected = Accounts()
        expected.defaultLabels[.codex] = "Work"
        expected.extra = [Account(id: "3fa9c2d1", provider: .codex, label: "Personal", home: "~/.codex-personal")]
        let accounts = Accounts.load(from: url, userHome: home)
        #expect(accounts == expected)
        #expect(accounts.sources == [.claude, .codex, SourceID(.codex, account: "3fa9c2d1"), .gemini, .opencode, .anthropic, .krea, .venice])
        #expect(accounts.name(.claude) == "Claude")
    }

    @Test func addClaudeAccount() throws {
        let home = try tempHome()
        try makeFolders([".claude", ".codex", ".claude-side", ".codex-personal", ".claude-third"], in: home)
        var accounts = Accounts()
        #expect(throws: Accounts.AddError.folderInUse) {
            try accounts.add(.claude, home: home.appendingPathComponent(".claude"), userHome: home)
        }
        // Another provider's home is another provider's login: never shared.
        #expect(throws: Accounts.AddError.folderInUse) {
            try accounts.add(.claude, home: home.appendingPathComponent(".codex"), userHome: home)
        }
        let codex = try accounts.add(.codex, home: home.appendingPathComponent(".codex-personal"), userHome: home)
        #expect(throws: Accounts.AddError.folderInUse) {
            try accounts.add(.claude, home: home.appendingPathComponent(".codex-personal"), userHome: home)
        }
        let claude = try accounts.add(.claude, home: home.appendingPathComponent(".claude-side"), userHome: home)
        #expect(claude.provider == .claude)
        #expect(claude.home == "~/.claude-side")
        // Labels are unique per provider, so both can be "Account 2".
        #expect(claude.label == "Account 2" && codex.label == "Account 2")
        #expect(throws: Accounts.AddError.folderInUse) {
            try accounts.add(.codex, home: home.appendingPathComponent(".claude-side"), userHome: home)
        }
        #expect(throws: Accounts.AddError.notAFolder) {
            try accounts.add(.claude, home: home.appendingPathComponent("missing"), userHome: home)
        }
        for provider in [Provider.gemini, .anthropic, .krea, .venice] {
            #expect(throws: Accounts.AddError.unsupportedProvider) {
                try accounts.add(provider, home: home.appendingPathComponent(".claude-third"), userHome: home)
            }
        }
        #expect(accounts.extra.count == 2)
    }

    @Test func claudeOrderNamesAndProviders() {
        var accounts = Accounts()
        accounts.extra = [
            Account(id: "3fa9c2d1", provider: .codex, label: "Personal", home: "~/.codex-personal"),
            Account(id: claudeID, provider: .claude, label: "Personal", home: "~/.claude-side"),
        ]
        let codexSide = SourceID(.codex, account: "3fa9c2d1")
        #expect(accounts.sources == [.claude, claudeSide, .codex, codexSide, .gemini, .opencode, .anthropic, .krea, .venice])
        #expect(accounts.name(claudeSide) == "Claude Personal")
        #expect(accounts.name(.claude) == "Claude")
        accounts.defaultLabels[.claude] = "Work"
        #expect(accounts.name(.claude) == "Claude Work")
        #expect(accounts.providers().map(\.source) == [.claude, claudeSide, .codex, codexSide, .gemini, .opencode, .anthropic, .krea, .venice])
        #expect(SourceID(rawValue: "claude:\(claudeID)") == claudeSide)
        // Same label on another provider is fine; within Claude it is taken.
        let taken = accounts.rename(.claude, to: "personal")
        #expect(!taken)
    }

    @Test func cliLinesAndJSONNameClaudeAccounts() throws {
        var accounts = Accounts()
        accounts.defaultLabels[.claude] = "Work"
        accounts.extra = [Account(id: claudeID, provider: .claude, label: "Personal", home: "~/.claude-side")]
        let now = Date(timeIntervalSince1970: 1_796_040_000)
        let work = Reading(provider: .claude, plan: "Max", windows: [
            Window(kind: .weekly, remaining: 0.04, resetsAt: now.addingTimeInterval(86400), duration: 7 * 86400),
        ], fetchedAt: now)
        var snapshot = Snapshot(readings: [work], errors: [claudeSide: .accountMissing])
        let lines = snapshot.lines(style: TextStyle(), now: now, accounts: accounts)
        #expect(lines.count == 2)
        #expect(lines[0].hasPrefix("Claude Work      Week  4%"))
        #expect(lines[1].hasPrefix("Claude Personal  -"))
        #expect(lines[1].hasSuffix("Account folder not found. Check it in Settings."))
        snapshot.labels = accounts.cliLabels
        let data = try JSONEncoder.waneCLI.encode(snapshot)
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["errors"] as? [String: String] == ["claude:\(claudeID)": "accountMissing"])
        #expect(object["labels"] as? [String: String] == ["claude": "Claude Work", "claude:\(claudeID)": "Claude Personal"])
        #expect(!String(decoding: data, as: UTF8.self).contains("claude-side"))
    }

    /// `labels` appears only with extra accounts, and names only sources that have a label.
    @Test func cliLabelsOnlyWithExtras() {
        var accounts = Accounts()
        accounts.defaultLabels[.claude] = "Work"
        #expect(accounts.cliLabels == nil)
        accounts.extra = [Account(id: claudeID, provider: .claude, label: "Personal", home: "~/a")]
        #expect(accounts.cliLabels == [.claude: "Claude Work", claudeSide: "Claude Personal"])
    }
}

private let initOK = #"{"type":"control_response","response":{"subtype":"success","request_id":"i1","response":{}}}"#

private func claudeScript(usageLine: String) -> String {
    """
    read first
    case "$first" in *'"subtype":"initialize"'*) ;; *) exit 9 ;; esac
    echo '\(initOK)'
    read second
    case "$second" in *'"subtype":"get_usage"'*) ;; *) exit 9 ;; esac
    cat <<'JSON'
    \(usageLine)
    JSON
    sleep 30

    """
}

private func usageLine(cost: Double = 0) throws -> String {
    var object = try #require(try fixtureObject("claude-get-usage.json") as? [String: Any])
    var response = try #require(object["response"] as? [String: Any])
    var body = try #require(response["response"] as? [String: Any])
    var session = body["session"] as? [String: Any] ?? [:]
    session["total_cost_usd"] = cost
    body["session"] = session
    response["response"] = body
    object["response"] = response
    return String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self)
}

@Suite(.serialized) struct ClaudeAccountProviderTests {
    private let account = Account(id: claudeID, provider: .claude, label: "Personal", home: "~/.claude-side")

    @Test func defaultSourceRunsWithoutConfigDir() async throws {
        let home = try FakeHome()
        let binary = try home.install("claude", script: claudeScript(usageLine: try usageLine()))
        let provider = ClaudeProvider(paths: home.paths, timeout: 5)
        #expect(provider.source == .claude)
        let reading = try await provider.fetch().get()
        #expect(reading.account == nil)
        #expect(!home.recorded(binary, "env").contains { $0.hasPrefix("CLAUDE_CONFIG_DIR=") })
    }

    @Test func extraAccountRunsWithItsConfigDir() async throws {
        let home = try FakeHome()
        let binary = try home.install("claude", script: claudeScript(usageLine: try usageLine()))
        try makeFolders([".claude-side"], in: home.root)
        let provider = ClaudeProvider(account: account, paths: home.paths, timeout: 5)
        #expect(provider.source == claudeSide)
        let reading = try await provider.fetch().get()
        #expect(reading.source == claudeSide)
        #expect(reading.windows.count == 2)
        let env = home.recorded(binary, "env")
        #expect(env.contains("CLAUDE_CONFIG_DIR=\(home.root.path)/.claude-side"))
        #expect(env.contains("HOME=\(home.root.path)"))
        #expect(home.recorded(binary, "args") == ClaudeProvider.arguments)
    }

    /// A deleted folder, or a file in its place, never falls back to the default login.
    @Test func missingOrNonFolderHomeFailsClosed() async throws {
        let home = try FakeHome()
        let binary = try home.install("claude", script: claudeScript(usageLine: try usageLine()))
        #expect(await ClaudeProvider(account: account, paths: home.paths, timeout: 5).fetch() == .failure(.accountMissing))
        try home.write("not a folder", to: ".claude-side")
        #expect(await ClaudeProvider(account: account, paths: home.paths, timeout: 5).fetch() == .failure(.accountMissing))
        #expect(home.recorded(binary, "args").isEmpty)
    }

    /// The cost guard of an extra account pauses Claude as a whole: the pause and the lock are per provider.
    @Test func guardTripInExtraAccountPausesClaude() async throws {
        let home = try FakeHome()
        let binary = try home.install("claude", script: claudeScript(usageLine: try usageLine(cost: 0.0004)))
        try makeFolders([".claude-side"], in: home.root)
        #expect(await ClaudeProvider(account: account, paths: home.paths, timeout: 5).fetch() == .failure(.guardTripped))
        #expect(StateStore(url: home.paths.stateFile).load().paused == [.claude])
        try FileManager.default.removeItem(atPath: binary.path + ".args")
        #expect(await ClaudeProvider(paths: home.paths, timeout: 5).fetch() == .failure(.guardTripped))
        #expect(home.recorded(binary, "args").isEmpty)
    }
}

@MainActor
@Suite struct ClaudeAccountStoreTests {
    private func weekly(_ remaining: Double, account: String?, at date: Date) -> Reading {
        Reading(provider: .claude, account: account, plan: nil, windows: [
            Window(kind: .weekly, remaining: remaining, resetsAt: date.addingTimeInterval(86400), duration: 7 * 86400),
        ], fetchedAt: date)
    }

    @Test func eachClaudeAccountKeepsItsOwnReadingAndError() async {
        let clock = Clock()
        let work = ScriptedProvider(.claude, [.failure(.signedOut)])
        let side = ScriptedProvider(.claude, account: claudeID, [.success(weekly(0.9, account: claudeID, at: clock.now))])
        let state = StateStore(url: testFolder
            .appendingPathComponent("wane-claude-\(UUID().uuidString)/state.json"))
        let store = UsageStore(providers: [work, side], stateStore: state, interval: 300, now: { clock.now })
        store.enabled.insert(claudeSide)
        await store.refresh(.manual)
        #expect(store.states[.claude]?.error == .signedOut)
        #expect(store.states[claudeSide]?.error == nil)
        #expect(store.states[claudeSide]?.lastGood?.windows.first?.remaining == 0.9)
        #expect(state.load().lastGood.keys.map(\.rawValue) == ["claude:\(claudeID)"])
    }

    /// Same windows, same cycle in two Claude accounts: two ledger identities, titles name the account.
    @Test func ledgerKeepsClaudeAccountsApart() {
        let now = Date(timeIntervalSince1970: 1_796_040_000)
        var ledger = NotificationLedger()
        let work = ledger.events(previous: weekly(0.3, account: nil, at: now), current: weekly(0.18, account: nil, at: now),
                                 thresholds: [0.2], now: now, style: TextStyle(), name: "Claude Work")
        work.forEach { ledger.record($0, at: now) }
        let side = ledger.events(previous: weekly(0.3, account: claudeID, at: now), current: weekly(0.18, account: claudeID, at: now),
                                 thresholds: [0.2], now: now, style: TextStyle(), name: "Claude Personal")
        #expect(work.first?.keys.first?.hasPrefix("claude/weekly/10080/") == true)
        #expect(side.map(\.title) == ["Claude Personal weekly at 18%"])
        #expect(side.first?.keys.first?.hasPrefix("claude:\(claudeID)/weekly/10080/") == true)
    }
}

private let openCodeID = "5e0d9a12"
private let openCodeSide = SourceID(.opencode, account: openCodeID)

/// An OpenCode data root (the value of `XDG_DATA_HOME`) with a signed-in database in it.
private func makeOpenCodeRoot(_ relative: String, in home: URL) throws {
    let folder = home.appendingPathComponent(relative).appendingPathComponent("opencode")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data().write(to: folder.appendingPathComponent("opencode.db"))
}

/// OpenCode keeps its logins in the database under `$XDG_DATA_HOME/opencode/` (opencode.ai/docs/cli/providers,
/// "Storage"); an extra profile is another data root, never `opencode auth switch`.
@Suite struct OpenCodeAccountRulesTests {
    @Test func refuseLinkedOpenCodeDatabases() throws {
        let home = try tempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        try makeOpenCodeRoot("work", in: home)
        try makeFolders(["alias/opencode", "copy/opencode"], in: home)
        let original = home.appendingPathComponent("work/opencode/opencode.db")
        try FileManager.default.createSymbolicLink(at: home.appendingPathComponent("alias/opencode/opencode.db"),
                                                   withDestinationURL: original)
        try FileManager.default.linkItem(at: original, to: home.appendingPathComponent("copy/opencode/opencode.db"))
        var accounts = Accounts()
        try accounts.add(.opencode, home: home.appendingPathComponent("work"), userHome: home)
        for name in ["alias", "copy"] {
            #expect(throws: Accounts.AddError.folderInUse) {
                try accounts.add(.opencode, home: home.appendingPathComponent(name), userHome: home)
            }
        }
    }

    @Test func addRequiresASignedInDataRoot() throws {
        let home = try tempHome()
        try makeOpenCodeRoot(".local/share", in: home)
        try makeOpenCodeRoot(".opencode-side", in: home)
        try makeFolders([".opencode-empty", ".opencode-dir/opencode/opencode.db"], in: home)
        try FileManager.default.createSymbolicLink(at: home.appendingPathComponent(".opencode-alias"),
                                                   withDestinationURL: home.appendingPathComponent(".local/share"))
        try makeFolders([".opencode-inner"], in: home)
        try FileManager.default.createSymbolicLink(at: home.appendingPathComponent(".opencode-inner/opencode"),
                                                   withDestinationURL: home.appendingPathComponent(".local/share/opencode"))
        var accounts = Accounts()
        for used in [".local/share", ".opencode-alias", ".opencode-inner", ".local/share/opencode"] {
            #expect(throws: Accounts.AddError.folderInUse) {
                try accounts.add(.opencode, home: home.appendingPathComponent(used), userHome: home)
            }
        }
        for empty in [".opencode-empty", ".opencode-dir"] {
            #expect(throws: Accounts.AddError.missingLogin) {
                try accounts.add(.opencode, home: home.appendingPathComponent(empty), userHome: home)
            }
        }
        let added = try accounts.add(.opencode, home: home.appendingPathComponent(".opencode-side"), userHome: home)
        #expect(added.provider == .opencode && added.home == "~/.opencode-side" && added.label == "Account 2")
        // The same folder cannot be another CLI's home either.
        #expect(throws: Accounts.AddError.folderInUse) {
            try accounts.add(.claude, home: home.appendingPathComponent(".opencode-side"), userHome: home)
        }
        #expect(throws: Accounts.AddError.folderInUse) {
            try accounts.add(.codex, home: home.appendingPathComponent(".opencode-side/opencode"), userHome: home)
        }
    }

    @Test func loadDropsProfilesThatShareTheDefaultData() throws {
        let home = try tempHome()
        try makeOpenCodeRoot(".local/share", in: home)
        try makeFolders([".opencode-inner"], in: home)
        try FileManager.default.createSymbolicLink(at: home.appendingPathComponent(".opencode-inner/opencode"),
                                                   withDestinationURL: home.appendingPathComponent(".local/share/opencode"))
        let url = home.appendingPathComponent("accounts.json")
        try """
        {"extra": [
          {"id": "11111111", "provider": "opencode", "label": "Default", "home": "~/.local/share"},
          {"id": "22222222", "provider": "opencode", "label": "Inner", "home": "~/.opencode-inner"},
          {"id": "\(openCodeID)", "provider": "opencode", "label": "Side", "home": "~/.opencode-side"}
        ]}
        """.write(to: url, atomically: true, encoding: .utf8)
        let accounts = Accounts.load(from: url, userHome: home)
        #expect(accounts.extra.map(\.id) == [openCodeID])
        #expect(accounts.sources.filter { $0.provider == .opencode } == [.opencode, openCodeSide])
        #expect(accounts.name(openCodeSide) == "OpenCode Side")
        #expect(accounts.providers().map(\.source).suffix(5) == [.opencode, openCodeSide, .anthropic, .krea, .venice])
    }
}

@Suite(.serialized) struct OpenCodeAccountProviderTests {
    private let account = Account(id: openCodeID, provider: .opencode, label: "Side", home: "~/.opencode-side")

    private func install(_ home: FakeHome) throws -> URL {
        let body = try fixtureLine("opencode-usage-limits.json")
        return try home.install("opencode", script: "cat <<'JSON'\n\(body)\nJSON\n")
    }

    @Test func defaultSourceRunsWithoutDataHome() async throws {
        let home = try FakeHome()
        let binary = try install(home)
        let reading = try await OpenCodeProvider(paths: home.paths, timeout: 5).fetch().get()
        #expect(reading.account == nil)
        #expect(!home.recorded(binary, "env").contains { $0.hasPrefix("XDG_") })
    }

    @Test func extraProfileRunsWithItsDataHome() async throws {
        let home = try FakeHome()
        let binary = try install(home)
        try makeOpenCodeRoot(".opencode-side", in: home.root)
        let provider = OpenCodeProvider(account: account, paths: home.paths, timeout: 5)
        #expect(provider.source == openCodeSide)
        let reading = try await provider.fetch().get()
        #expect(reading.source == openCodeSide)
        #expect(reading.windows.count == 3)
        let env = home.recorded(binary, "env")
        #expect(env.contains("XDG_DATA_HOME=\(home.root.path)/.opencode-side"))
        #expect(env.filter { $0.hasPrefix("XDG_") }.count == 1)
        #expect(!env.contains { $0.hasPrefix("OPENCODE_") })
        #expect(home.recorded(binary, "args") == OpenCodeProvider.arguments)
    }

    /// No data root, no database, a folder in place of the database, or a database that is the
    /// default one through a symlink: the CLI is not started, so it never answers for the default login.
    @Test func profileWithoutItsOwnDatabaseFailsClosed() async throws {
        let home = try FakeHome()
        let binary = try install(home)
        let provider = OpenCodeProvider(account: account, paths: home.paths, timeout: 5)
        #expect(await provider.fetch() == .failure(.accountMissing))
        try makeFolders([".opencode-side/opencode"], in: home.root)
        #expect(await provider.fetch() == .failure(.accountMissing))
        try makeFolders([".opencode-side/opencode/opencode.db"], in: home.root)
        #expect(await provider.fetch() == .failure(.accountMissing))
        try FileManager.default.removeItem(at: home.root.appendingPathComponent(".opencode-side/opencode"))
        try makeOpenCodeRoot(".local/share", in: home.root)
        try FileManager.default.createSymbolicLink(at: home.root.appendingPathComponent(".opencode-side/opencode"),
                                                   withDestinationURL: home.root.appendingPathComponent(".local/share/opencode"))
        #expect(await provider.fetch() == .failure(.accountMissing))
        #expect(home.recorded(binary, "args").isEmpty)
    }

    /// A Claude or Codex home that turned into the default one after loading never runs either.
    @Test func homeThatIsTheDefaultFailsClosed() async throws {
        let home = try FakeHome()
        let claude = try home.install("claude", script: "exit 0\n")
        try makeFolders([".claude"], in: home.root)
        try FileManager.default.createSymbolicLink(at: home.root.appendingPathComponent(".claude-side"),
                                                   withDestinationURL: home.root.appendingPathComponent(".claude"))
        let side = Account(id: claudeID, provider: .claude, label: "Personal", home: "~/.claude-side")
        #expect(await ClaudeProvider(account: side, paths: home.paths, timeout: 5).fetch() == .failure(.accountMissing))
        #expect(home.recorded(claude, "args").isEmpty)
    }
}
