import Foundation

/// One login of a provider's CLI (SPEC §2.1): the default home (`account == nil`) or an extra
/// account from `accounts.json`. Raw value `codex`, or `codex:<id>` for an extra account.
public struct SourceID: Hashable, Sendable, Codable, CodingKeyRepresentable, CustomStringConvertible {
    public let provider: Provider
    /// Local id of an extra account, 8 lowercase hex characters; nil for the default home.
    public let account: String?

    public init(_ provider: Provider, account: String? = nil) {
        self.provider = provider
        self.account = account
    }

    public init?(rawValue: String) {
        let parts = rawValue.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        guard let provider = Provider(rawValue: String(parts[0])) else { return nil }
        if parts.count == 1 { self.init(provider); return }
        let account = String(parts[1])
        guard Accounts.isValidID(account) else { return nil }
        self.init(provider, account: account)
    }

    public var rawValue: String { account.map { "\(provider.rawValue):\($0)" } ?? provider.rawValue }
    public var description: String { rawValue }

    public static let claude = SourceID(.claude)
    public static let codex = SourceID(.codex)
    public static let gemini = SourceID(.gemini)
    public static let opencode = SourceID(.opencode)
    public static let anthropic = SourceID(.anthropic)
    public static let krea = SourceID(.krea)
    public static let venice = SourceID(.venice)

    public init(from decoder: Decoder) throws {
        let text = try decoder.singleValueContainer().decode(String.self)
        guard let value = SourceID(rawValue: text) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "unknown source"))
        }
        self = value
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    public var codingKey: CodingKey { Key(stringValue: rawValue) }
    public init?<T: CodingKey>(codingKey: T) { self.init(rawValue: codingKey.stringValue) }

    private struct Key: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }
}

/// An extra account: a provider's CLI run with another home folder.
public struct Account: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var provider: Provider
    public var label: String
    /// The folder passed in the provider's `Accounts.homeVariable`; `~/` stands for the user's home folder.
    public var home: String

    public init(id: String, provider: Provider, label: String, home: String) {
        self.id = id
        self.provider = provider
        self.label = label
        self.home = home
    }

    public var source: SourceID { SourceID(provider, account: id) }

    public func folder(userHome: URL) -> URL {
        if home == "~" { return userHome }
        if home.hasPrefix("~/") { return userHome.appendingPathComponent(String(home.dropFirst(2))) }
        return URL(fileURLWithPath: home)
    }
}

/// The owner's extra accounts and the labels of the default ones, in `accounts.json` (SPEC §2.1).
public struct Accounts: Codable, Sendable, Equatable {
    /// Shown only once the provider has more than one source.
    public var defaultLabels: [Provider: String] = [:]
    public var extra: [Account] = []

    public init() {}

    public enum AddError: Error, Equatable {
        /// The provider's CLI has no official way to keep a second login apart.
        case unsupportedProvider
        case notAFolder
        /// The folder, or the login inside it, is already another source's (default homes included).
        case folderInUse
        /// The folder has no login of that CLI yet (OpenCode: no `opencode/opencode.db`).
        case missingLogin
    }

    /// Providers whose CLI documents a per-login home, in display order. The Antigravity CLI keeps
    /// one login in the OS keyring, and the opt-in providers have one login each.
    public static let extraProviders: [Provider] = [.claude, .codex, .opencode]

    public static func supportsExtra(_ provider: Provider) -> Bool { extraProviders.contains(provider) }

    /// The variable that points the CLI at an extra account's home (SPEC §3.1).
    public static func homeVariable(_ provider: Provider) -> String? {
        switch provider {
        case .claude: "CLAUDE_CONFIG_DIR"
        case .codex: "CODEX_HOME"
        case .opencode: "XDG_DATA_HOME"
        case .gemini, .anthropic, .krea, .venice: nil
        }
    }

    /// The provider's own home, which the default source uses (it runs without `homeVariable`).
    public static func defaultHome(_ provider: Provider, userHome: URL) -> URL? {
        switch provider {
        case .claude: userHome.appendingPathComponent(".claude")
        case .codex: userHome.appendingPathComponent(".codex")
        case .opencode: userHome.appendingPathComponent(".local/share")
        case .gemini, .anthropic, .krea, .venice: nil
        }
    }

    /// The file a home must hold before the CLI is started with it, so a profile without its own
    /// login can never reach the default one. OpenCode keeps its logins in this database.
    public static func loginFile(_ provider: Provider, home: URL) -> URL? {
        provider == .opencode ? home.appendingPathComponent("opencode/opencode.db") : nil
    }

    /// The home and, for OpenCode, its `opencode` folder: either one shared means a shared login.
    static func footprint(_ provider: Provider, home: URL) -> Set<String> {
        var paths: Set<String> = [canonical(home)]
        if let db = loginFile(provider, home: home) {
            paths.insert(canonical(db.deletingLastPathComponent()))
            paths.insert(canonical(db))
            // A hard link can point at the same login under a completely different path.
            if let info = try? FileManager.default.attributesOfItem(atPath: canonical(db)),
               let device = info[.systemNumber], let inode = info[.systemFileNumber] {
                paths.insert("file:\(device):\(inode)")
            }
        }
        return paths
    }

    /// Letters, digits and spaces, 1–16 characters, starting with a letter or digit: never an
    /// email, a path or an id.
    public static func isValidLabel(_ label: String) -> Bool {
        label.range(of: #"^[\p{L}\p{N}][\p{L}\p{N} ]{0,15}$"#, options: .regularExpression) != nil
    }

    static func isValidID(_ id: String) -> Bool {
        id.range(of: "^[0-9a-f]{8}$", options: .regularExpression) != nil
    }

    // MARK: Sources

    /// Display order: providers in their fixed order, each default source first, extras in file order.
    public var sources: [SourceID] {
        Provider.allCases.flatMap(sources(of:))
    }

    public func sources(of provider: Provider) -> [SourceID] {
        [SourceID(provider)] + extra.filter { $0.provider == provider }.map(\.source)
    }

    public func account(_ source: SourceID) -> Account? {
        source.account.flatMap { id in extra.first { $0.id == id && $0.provider == source.provider } }
    }

    public func label(_ source: SourceID) -> String? {
        source.account == nil ? defaultLabels[source.provider] : account(source)?.label
    }

    /// "Codex" while the provider has one source; "Codex Personal" once it has more.
    public func name(_ source: SourceID) -> String {
        let provider = source.provider
        guard sources(of: provider).count > 1, let label = label(source) else { return provider.name }
        return "\(provider.name) \(label)"
    }

    // MARK: Changes

    /// Adds `home` as an extra account named "Account N". A folder already used by any source
    /// (after resolving symlinks) is refused, so two sources never read one login. An
    /// OpenCode data root must already hold its own login database.
    @discardableResult
    public mutating func add(_ provider: Provider, home: URL, userHome: URL) throws -> Account {
        guard Self.supportsExtra(provider) else { throw AddError.unsupportedProvider }
        guard Self.isFolder(home) else { throw AddError.notAFolder }
        guard usedFolders(userHome: userHome).isDisjoint(with: Self.footprint(provider, home: home)) else {
            throw AddError.folderInUse
        }
        if let file = Self.loginFile(provider, home: home), !Self.isFile(file) { throw AddError.missingLogin }

        let taken = Set(labels(of: provider).map { $0.lowercased() })
        let number = (2...).first { !taken.contains("account \($0)") }!
        var id: String
        repeat {
            id = String(format: "%08x", UInt32.random(in: .min ... .max))
        } while extra.contains { $0.id == id }

        let path = home.standardizedFileURL.path
        let root = userHome.standardizedFileURL.path
        let stored = path.hasPrefix(root + "/") ? "~/" + path.dropFirst(root.count + 1) : path
        let account = Account(id: id, provider: provider, label: "Account \(number)", home: String(stored))
        extra.append(account)
        return account
    }

    /// False when the label breaks the rule or another source of the provider has it. An empty
    /// label removes the default source's label; an extra account must keep one.
    @discardableResult
    public mutating func rename(_ source: SourceID, to label: String) -> Bool {
        let label = label.trimmingCharacters(in: .whitespaces)
        if label.isEmpty {
            guard source.account == nil else { return false }
            defaultLabels[source.provider] = nil
            return true
        }
        let others = sources(of: source.provider).filter { $0 != source }.compactMap(self.label)
        guard Self.isValidLabel(label), !others.contains(where: { $0.lowercased() == label.lowercased() }) else { return false }
        if let id = source.account {
            guard let index = extra.firstIndex(where: { $0.id == id }) else { return false }
            extra[index].label = label
        } else {
            defaultLabels[source.provider] = label
        }
        return true
    }

    public mutating func remove(_ source: SourceID) {
        extra.removeAll { $0.source == source }
    }

    static func canonical(_ url: URL) -> String {
        url.standardizedFileURL.resolvingSymlinksInPath().path
    }

    static func isFolder(_ url: URL) -> Bool {
        var isFolder: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder) && isFolder.boolValue
    }

    static func isFile(_ url: URL) -> Bool {
        (try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
    }

    /// Every provider's default home and every extra account's folder, after resolving symlinks:
    /// two sources never share a folder, whichever CLIs they belong to (SPEC §2.1).
    private func usedFolders(userHome: URL) -> Set<String> {
        var used = Set<String>()
        for provider in Self.extraProviders {
            if let home = Self.defaultHome(provider, userHome: userHome) { used.formUnion(Self.footprint(provider, home: home)) }
        }
        for account in extra { used.formUnion(Self.footprint(account.provider, home: account.folder(userHome: userHome))) }
        return used
    }

    private func labels(of provider: Provider) -> [String] {
        sources(of: provider).compactMap(label)
    }

    // MARK: File

    /// A missing or unreadable file means no extra accounts. An entry whose folder is already used
    /// (the default home, a symlink to it, an earlier entry) is dropped, so one login never shows twice.
    public static func load(from url: URL, userHome: URL = FileManager.default.homeDirectoryForCurrentUser) -> Accounts {
        guard let data = try? Data(contentsOf: url),
              var accounts = try? JSONDecoder().decode(Accounts.self, from: data) else { return Accounts() }
        let listed = accounts.extra
        accounts.extra = []
        for account in listed
        where accounts.usedFolders(userHome: userHome).isDisjoint(with: footprint(account.provider, home: account.folder(userHome: userHome))) {
            accounts.extra.append(account)
        }
        return accounts
    }

    /// Source names for `wane --json` (SPEC §8): only when extra accounts exist, and only for
    /// sources that have a label.
    public var cliLabels: [SourceID: String]? {
        guard !extra.isEmpty else { return nil }
        return Dictionary(uniqueKeysWithValues: sources.filter { label($0) != nil }.map { ($0, name($0)) })
    }

    public func save(to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: url, options: .atomic)
    }

    private enum CodingKeys: String, CodingKey { case defaultLabels, extra }

    /// Each entry on its own: a bad one is dropped, the rest are kept.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let names = (try? container.decodeIfPresent([String: Lenient<String>].self, forKey: .defaultLabels)) ?? [:]
        for (name, entry) in names {
            guard let provider = Provider(rawValue: name), let label = entry.value, Self.isValidLabel(label) else { continue }
            defaultLabels[provider] = label
        }
        let entries = (try? container.decodeIfPresent([Lenient<Account>].self, forKey: .extra)) ?? []
        for case let account? in entries.map(\.value) {
            let taken = self.labels(of: account.provider).map { $0.lowercased() }
            guard Self.supportsExtra(account.provider), Self.isValidID(account.id), Self.isValidLabel(account.label),
                  !account.home.isEmpty, !extra.contains(where: { $0.id == account.id }),
                  !taken.contains(account.label.lowercased()) else { continue }
            extra.append(account)
        }
    }
}
