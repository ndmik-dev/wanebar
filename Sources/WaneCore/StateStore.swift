import Darwin
import Foundation

/// What survives a relaunch, in `~/Library/Application Support/Wane/state.json` (SPEC §4).
public struct PersistedState: Codable, Sendable, Equatable {
    /// Providers stopped by a tripped guard; they stay stopped until the owner resumes them.
    public var paused: Set<Provider> = []
    /// The last good reading of each provider, so the bar is never blank after a relaunch.
    public var lastGood: [Provider: Reading] = [:]
    public var ledger = NotificationLedger()

    public init(paused: Set<Provider> = [], lastGood: [Provider: Reading] = [:], ledger: NotificationLedger = NotificationLedger()) {
        self.paused = paused
        self.lastGood = lastGood
        self.ledger = ledger
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        paused = try container.decodeIfPresent(Set<Provider>.self, forKey: .paused) ?? []
        lastGood = try container.decodeIfPresent([Provider: Reading].self, forKey: .lastGood) ?? [:]
        ledger = try container.decodeIfPresent(NotificationLedger.self, forKey: .ledger) ?? NotificationLedger()
    }
}

public struct StateStore: Sendable {
    public var url: URL

    public init(url: URL) {
        self.url = url
    }

    public static var standard: StateStore {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return StateStore(url: support.appendingPathComponent("Wane/state.json"))
    }

    /// A missing or unreadable file is an empty state; it is replaced on the next save.
    public func load() -> PersistedState {
        guard let data = try? Data(contentsOf: url),
              let state = try? JSONDecoder.wane.decode(PersistedState.self, from: data) else { return PersistedState() }
        return state
    }

    /// Read, change and write under an exclusive lock shared by the app and the CLI, so neither
    /// loses what the other wrote in between. Old ledger keys are dropped on the way (SPEC §7).
    public func update(now: Date = Date(), _ body: (inout PersistedState) throws -> Void) throws {
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fd = open(directory.appendingPathComponent("state.lock").path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw CocoaError(.fileWriteUnknown) }
        defer { close(fd) }
        while flock(fd, LOCK_EX) != 0 {
            guard errno == EINTR else { throw CocoaError(.fileWriteUnknown) }
        }
        defer { flock(fd, LOCK_UN) }
        var state = load()
        try body(&state)
        state.ledger.prune(now: now)
        try save(state)
    }

    public func save(_ state: PersistedState) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder.wane.encode(state).write(to: url, options: .atomic)
    }
}

extension JSONEncoder {
    static var wane: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }
}

extension JSONEncoder {
    public static var waneCLI: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }
}

extension JSONDecoder {
    static var wane: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}

extension Snapshot {
    /// Asks every provider that is not paused; a paused one reports `guardTripped` without running.
    /// Returns the snapshot and the paused set including any guard that tripped now.
    public static func fetch(_ providers: [any UsageProvider], paused: Set<Provider>) async -> (Snapshot, Set<Provider>) {
        var snapshot = await fetch(providers.filter { !paused.contains($0.provider) })
        for provider in paused where providers.contains(where: { $0.provider == provider }) {
            snapshot.errors[provider] = .guardTripped
        }
        let tripped = snapshot.errors.filter { $0.value.pausesProvider }.map(\.key)
        return (snapshot, paused.union(tripped))
    }
}
