import Darwin
import Foundation

/// What survives a relaunch, in `~/Library/Application Support/WaneBar/state.json` (SPEC §4).
public struct PersistedState: Codable, Sendable, Equatable {
    /// Providers stopped by a tripped guard; they stay stopped until the owner resumes them.
    public var paused: Set<Provider> = []
    /// The last good reading of each source, so the bar is never blank after a relaunch. Keyed by
    /// the raw `SourceID`, so the default sources keep the keys of earlier builds.
    public var lastGood: [SourceID: Reading] = [:]
    public var ledger = NotificationLedger()

    public init(paused: Set<Provider> = [], lastGood: [SourceID: Reading] = [:], ledger: NotificationLedger = NotificationLedger()) {
        self.paused = paused
        self.lastGood = lastGood
        self.ledger = ledger
    }

    /// Each field and each entry on its own, so an unreadable reading (another build, a new
    /// provider) or one bad entry among the pauses never lifts a pause.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let names = (try? container.decodeIfPresent([Lenient<String>].self, forKey: .paused)) ?? []
        paused = Set(names.compactMap { $0.value.flatMap(Provider.init(rawValue:)) })
        let readings = (try? container.decodeIfPresent([String: Lenient<Reading>].self, forKey: .lastGood)) ?? [:]
        lastGood = Dictionary(uniqueKeysWithValues: readings.compactMap { name, entry in
            // A reading filed under another source's key is not trusted.
            SourceID(rawValue: name).flatMap { source in entry.value.flatMap { $0.source == source ? (source, $0) : nil } }
        })
        ledger = (try? container.decodeIfPresent(NotificationLedger.self, forKey: .ledger)) ?? NotificationLedger()
    }
}

/// Any JSON value; `value` is nil when it is not a `T`.
struct Lenient<T: Decodable>: Decodable {
    var value: T?
    init(from decoder: Decoder) throws { value = try? T(from: decoder) }
}

public struct StateStore: Sendable {
    public var url: URL

    public init(url: URL) {
        self.url = url
    }

    public static var standard: StateStore {
        let paths = Paths.standard
        paths.adoptOldSupportFolder()
        return StateStore(url: paths.stateFile)
    }

    public func save(_ state: PersistedState) throws {
        try update { $0 = state }
    }

    private var pauseFile: URL { url.appendingPathExtension("pauses") }

    public func load() -> PersistedState {
        var state = (try? JSONDecoder.wane.decode(PersistedState.self, from: Data(contentsOf: url))) ?? PersistedState()
        if let backup = try? JSONDecoder().decode(Set<Provider>.self, from: Data(contentsOf: pauseFile)) {
            state.paused.formUnion(backup)
        }
        return state
    }

    /// Read, change and write under an exclusive lock shared by the app and the CLI, so neither
    /// loses what the other wrote in between. Old ledger keys are dropped on the way (SPEC §7).
    public func update(now: Date = Date(), _ body: (inout PersistedState) throws -> Void) throws {
        try locked {
            var state = load()
            let previous = state.paused
            try body(&state)
            try write(state, previouslyPaused: previous, now: now)
        }
    }

    /// Lifts a pause. False, with nothing written, when the provider is not paused.
    @discardableResult
    public func resume(_ provider: Provider, now: Date = Date()) throws -> Bool {
        try locked {
            var state = load()
            let previous = state.paused
            guard state.paused.remove(provider) != nil else { return false }
            try write(state, previouslyPaused: previous, now: now)
            return true
        }
    }

    private func locked<T>(_ body: () throws -> T) throws -> T {
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fd = open(directory.appendingPathComponent("state.lock").path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw CocoaError(.fileWriteUnknown) }
        defer { close(fd) }
        while flock(fd, LOCK_EX) != 0 {
            guard errno == EINTR else { throw CocoaError(.fileWriteUnknown) }
        }
        defer { flock(fd, LOCK_UN) }
        return try body()
    }

    /// Call only under the lock.
    private func write(_ state: PersistedState, previouslyPaused previous: Set<Provider>, now: Date) throws {
        var state = state
        state.ledger.prune(now: now)
        // A crash between writes may leave a pause in force, but must never release one.
        let guarded = previous.union(state.paused)
        if !guarded.isEmpty {
            try JSONEncoder().encode(guarded).write(to: pauseFile, options: .atomic)
        }
        try JSONEncoder.wane.encode(state).write(to: url, options: .atomic)
        if guarded != state.paused {
            try JSONEncoder().encode(state.paused).write(to: pauseFile, options: .atomic)
        }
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
        for source in providers.map(\.source) where paused.contains(source.provider) {
            snapshot.errors[source] = .guardTripped
        }
        let tripped = snapshot.errors.filter { $0.value.pausesProvider }.map(\.key.provider)
        return (snapshot, paused.union(tripped))
    }
}
