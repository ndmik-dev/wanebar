import Foundation
import Testing
@testable import WaneCore

private func tempFolder() throws -> URL {
    let url = testFolder.appendingPathComponent("wane-accounts-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

@Suite struct AccountsTests {
    @Test func sourceRawValues() {
        #expect(SourceID.codex.rawValue == "codex")
        #expect(SourceID(.codex, account: "3fa9c2d1").rawValue == "codex:3fa9c2d1")
        #expect(SourceID(rawValue: "codex:3fa9c2d1") == SourceID(.codex, account: "3fa9c2d1"))
        #expect(SourceID(rawValue: "gemini") == .gemini)
        #expect(SourceID(rawValue: "codex:") == nil)
        #expect(SourceID(rawValue: "codex:Bad!") == nil)
        #expect(SourceID(rawValue: "nobody") == nil)
    }

    @Test func labelRule() {
        #expect(Accounts.isValidLabel("Personal"))
        #expect(Accounts.isValidLabel("Work 2"))
        #expect(!Accounts.isValidLabel(""))
        #expect(!Accounts.isValidLabel(" Work"))
        #expect(!Accounts.isValidLabel("ben.carter@example.com"))
        #expect(!Accounts.isValidLabel("~/.codex"))
        #expect(!Accounts.isValidLabel("Seventeen chars xx"))
    }

    @Test func missingOrCorruptFileMeansNoExtras() throws {
        let folder = try tempFolder()
        let url = folder.appendingPathComponent("accounts.json")
        #expect(Accounts.load(from: url, userHome: url.deletingLastPathComponent()) == Accounts())
        try "{not json".write(to: url, atomically: true, encoding: .utf8)
        #expect(Accounts.load(from: url, userHome: url.deletingLastPathComponent()) == Accounts())
    }

    @Test func badEntriesAreDroppedOneByOne() throws {
        let url = try tempFolder().appendingPathComponent("accounts.json")
        try """
        {"defaultLabels": {"codex": "Work", "claude": "ben@example.com", "nobody": "X"},
         "extra": [
          {"id": "3fa9c2d1", "provider": "codex", "label": "Personal", "home": "~/.codex-personal"},
          {"id": "3fa9c2d1", "provider": "codex", "label": "Again", "home": "~/.codex-again"},
          {"id": "aaaaaaaa", "provider": "codex", "label": "ben@example.com", "home": "~/.codex-mail"},
          {"id": "bbbbbbbb", "provider": "gemini", "label": "Other", "home": "~/.gemini-2"},
          {"id": "cccccccc", "provider": "codex", "label": "Empty", "home": ""},
          {"id": "dddddddd", "provider": "codex", "label": "personal", "home": "~/.codex-dup-label"},
          {"id": "eeeeeeee", "provider": "nobody", "label": "X", "home": "~/x"},
          17,
          {"id": "ffffffff", "provider": "codex", "label": "Spare", "home": "~/.codex-spare"}
         ]}
        """.write(to: url, atomically: true, encoding: .utf8)
        let accounts = Accounts.load(from: url, userHome: url.deletingLastPathComponent())
        #expect(accounts.defaultLabels == [.codex: "Work"])
        #expect(accounts.extra.map(\.id) == ["3fa9c2d1", "ffffffff"])
    }

    /// A hand-edited file cannot show one login twice: the default home, a symlink to it, or a
    /// folder already listed are dropped.
    @Test func loadDropsFoldersAlreadyUsed() throws {
        let home = try tempFolder()
        for name in [".codex", ".codex-personal"] {
            try FileManager.default.createDirectory(at: home.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        try FileManager.default.createSymbolicLink(at: home.appendingPathComponent("alias"),
                                                   withDestinationURL: home.appendingPathComponent(".codex"))
        let url = home.appendingPathComponent("accounts.json")
        try """
        {"extra": [
          {"id": "11111111", "provider": "codex", "label": "Same", "home": "~/.codex"},
          {"id": "22222222", "provider": "codex", "label": "Alias", "home": "~/alias"},
          {"id": "33333333", "provider": "codex", "label": "Personal", "home": "~/.codex-personal"},
          {"id": "44444444", "provider": "codex", "label": "Again", "home": "~/.codex-personal/"}
        ]}
        """.write(to: url, atomically: true, encoding: .utf8)
        #expect(Accounts.load(from: url, userHome: home).extra.map(\.id) == ["33333333"])
    }

    @Test func roundTrip() throws {
        let url = try tempFolder().appendingPathComponent("accounts.json")
        var accounts = Accounts()
        accounts.defaultLabels[.codex] = "Work"
        accounts.extra = [Account(id: "3fa9c2d1", provider: .codex, label: "Personal", home: "~/.codex-personal")]
        try accounts.save(to: url)
        #expect(Accounts.load(from: url, userHome: url.deletingLastPathComponent()) == accounts)
    }

    @Test func orderAndNames() {
        var accounts = Accounts()
        #expect(accounts.sources == [.claude, .codex, .gemini, .opencode, .anthropic, .krea, .venice])
        #expect(accounts.name(.codex) == "Codex")
        accounts.extra = [
            Account(id: "11111111", provider: .codex, label: "Personal", home: "~/a"),
            Account(id: "22222222", provider: .codex, label: "Side", home: "~/b"),
        ]
        let personal = SourceID(.codex, account: "11111111")
        #expect(accounts.sources == [.claude, .codex, personal, SourceID(.codex, account: "22222222"), .gemini, .opencode, .anthropic, .krea, .venice])
        #expect(accounts.name(.codex) == "Codex")
        #expect(accounts.name(personal) == "Codex Personal")
        accounts.defaultLabels[.codex] = "Work"
        #expect(accounts.name(.codex) == "Codex Work")
        #expect(accounts.name(.claude) == "Claude")
        // A label set while the provider has one source stays hidden.
        accounts.extra = []
        #expect(accounts.name(.codex) == "Codex")
        #expect(accounts.name(personal) == "Codex")
    }

    @Test func addRejectsUsedFoldersAndLabels() throws {
        let home = try tempFolder()
        for name in [".codex", ".codex-personal", ".codex-side"] {
            try FileManager.default.createDirectory(at: home.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        try FileManager.default.createSymbolicLink(at: home.appendingPathComponent("link"),
                                                   withDestinationURL: home.appendingPathComponent(".codex-personal"))
        var accounts = Accounts()
        #expect(throws: Accounts.AddError.folderInUse) {
            try accounts.add(.codex, home: home.appendingPathComponent(".codex"), userHome: home)
        }
        let added = try accounts.add(.codex, home: home.appendingPathComponent(".codex-personal"), userHome: home)
        #expect(added.label == "Account 2")
        #expect(added.home == "~/.codex-personal")
        #expect(added.id.range(of: "^[0-9a-f]{8}$", options: .regularExpression) != nil)
        #expect(throws: Accounts.AddError.folderInUse) {
            try accounts.add(.codex, home: home.appendingPathComponent("link"), userHome: home)
        }
        let second = try accounts.add(.codex, home: home.appendingPathComponent(".codex-side"), userHome: home)
        #expect(second.label == "Account 3")
        #expect(throws: Accounts.AddError.unsupportedProvider) {
            try accounts.add(.gemini, home: home.appendingPathComponent(".codex-side"), userHome: home)
        }
        #expect(throws: Accounts.AddError.notAFolder) {
            try accounts.add(.codex, home: home.appendingPathComponent("missing"), userHome: home)
        }
    }

    @Test func renameChecksTheRule() {
        var accounts = Accounts()
        accounts.extra = [Account(id: "11111111", provider: .codex, label: "Account 2", home: "~/a")]
        let source = SourceID(.codex, account: "11111111")
        let trimmed = accounts.rename(source, to: "  Personal ")
        #expect(trimmed)
        #expect(accounts.name(source) == "Codex Personal")
        let email = accounts.rename(source, to: "ben@example.com")
        let taken = accounts.rename(.codex, to: "personal")
        #expect(!email && !taken)
        let work = accounts.rename(.codex, to: "Work")
        #expect(work)
        #expect(accounts.name(.codex) == "Codex Work")
        let cleared = accounts.rename(.codex, to: "")
        let emptyExtra = accounts.rename(source, to: "")
        #expect(cleared && !emptyExtra)
        #expect(accounts.defaultLabels[.codex] == nil)
    }

    @Test func homeExpandsTilde() {
        let account = Account(id: "11111111", provider: .codex, label: "A", home: "~/.codex-personal")
        #expect(account.folder(userHome: URL(fileURLWithPath: "/Users/kate")).path == "/Users/kate/.codex-personal")
        let absolute = Account(id: "11111111", provider: .codex, label: "A", home: "/Volumes/x/codex")
        #expect(absolute.folder(userHome: URL(fileURLWithPath: "/Users/kate")).path == "/Volumes/x/codex")
    }
}
