import Foundation
import Observation

public struct ProviderState: Codable, Sendable, Equatable {
    public var lastGood: Reading?
    public var error: FetchError?
    public var lastAttempt: Date?
    public var nextAttempt: Date = .distantPast
    public var failures = 0

    public init(lastGood: Reading? = nil) {
        self.lastGood = lastGood
    }
}

/// Holds every provider's state and decides when to ask (SPEC §4).
@MainActor
@Observable
public final class UsageStore {
    public enum Reason: Sendable {
        case launch, wake, manual, popoverOpened, tick
    }

    public private(set) var states: [Provider: ProviderState] = [:]
    public private(set) var refreshing: Set<Provider> = []
    public private(set) var paused: Set<Provider>
    public private(set) var ledger: NotificationLedger
    public var enabled: Set<Provider> = Set(Provider.allCases)
    public var interval: TimeInterval

    /// Called after each fresh reading with the previous one, for notifications.
    public var onReading: ((_ previous: Reading?, _ current: Reading) -> Void)?
    @ObservationIgnored private var deliveries: [Task<Void, Never>] = []
    /// Pauses this process could not write to the file; they hold here and are written again on each refresh.
    @ObservationIgnored private var unsaved: Set<Provider> = []

    private let providers: [Provider: any UsageProvider]
    private let stateStore: StateStore
    private let now: () -> Date

    public static let retryDelays: [TimeInterval] = [60, 120, 300]

    public init(providers: [any UsageProvider], stateStore: StateStore, interval: TimeInterval,
                now: @escaping () -> Date = Date.init) {
        self.providers = Dictionary(uniqueKeysWithValues: providers.map { ($0.provider, $0) })
        self.stateStore = stateStore
        self.interval = interval
        self.now = now
        let saved = stateStore.load()
        paused = saved.paused
        ledger = saved.ledger
        for provider in Provider.allCases {
            states[provider] = ProviderState(lastGood: saved.lastGood[provider])
            if saved.paused.contains(provider) { states[provider]?.error = .guardTripped }
        }
    }

    /// Asks the providers this reason calls for, concurrently; returns when they have answered.
    public func refresh(_ reason: Reason) async {
        if !unsaved.isEmpty, (try? stateStore.update(now: now()) { $0.paused.formUnion(unsaved) }) != nil {
            unsaved = []
        }
        syncPauses(with: stateStore.load().paused.union(unsaved))
        let time = now()
        let due = providers.keys.filter { provider in
            guard enabled.contains(provider), !paused.contains(provider), !refreshing.contains(provider) else { return false }
            let state = states[provider] ?? ProviderState()
            switch reason {
            case .launch, .wake, .manual: return true
            // A clock set back past the last attempt would leave nextAttempt hours ahead.
            case .tick: return time >= state.nextAttempt || state.lastAttempt.map { time < $0 } == true
            case .popoverOpened:
                // Opening the popover never jumps a scheduled retry after a failure.
                let old = state.lastAttempt.map { time.timeIntervalSince($0) > 60 } ?? true
                return old && (state.error == nil || time >= state.nextAttempt)
            }
        }
        guard !due.isEmpty else { return }
        refreshing.formUnion(due)
        for provider in due { states[provider, default: ProviderState()].lastAttempt = time }

        await withTaskGroup(of: (Provider, Result<Reading, FetchError>).self) { group in
            for provider in due {
                let source = providers[provider]!
                group.addTask { (provider, await source.fetch()) }
            }
            for await (provider, result) in group {
                apply(result, to: provider)
                refreshing.remove(provider)
            }
        }
        save()
    }

    private func apply(_ result: Result<Reading, FetchError>, to provider: Provider) {
        let time = now()
        var state = states[provider] ?? ProviderState()
        switch result {
        case .success(let reading):
            let previous = state.lastGood
            state.lastGood = reading
            state.error = nil
            state.failures = 0
            state.nextAttempt = time.addingTimeInterval(interval)
            states[provider] = state
            onReading?(previous, reading)
            return
        case .failure(let error):
            state.error = error
            state.failures += 1
            let delay = state.failures <= Self.retryDelays.count ? Self.retryDelays[state.failures - 1] : interval
            state.nextAttempt = time.addingTimeInterval(delay)
            states[provider] = state
            if error.pausesProvider {
                paused.insert(provider)
                do { try stateStore.update(now: time) { $0.paused.insert(provider) } } catch { unsaved.insert(provider) }
            }
            return
        }
    }

    public func resume(_ provider: Provider) {
        unsaved.remove(provider)
        try? stateStore.update(now: now()) { $0.paused.remove(provider) }
        syncPauses(with: paused.subtracting([provider]))
        save()
    }

    /// The file is the record of pauses (the CLI can add or lift one); this mirrors it.
    private func syncPauses(with recorded: Set<Provider>) {
        for provider in recorded.subtracting(paused) {
            states[provider, default: ProviderState()].error = .guardTripped
        }
        for provider in paused.subtracting(recorded) where states[provider]?.error?.pausesProvider == true {
            states[provider]?.error = nil
            states[provider]?.failures = 0
            states[provider]?.nextAttempt = .distantPast
        }
        paused = recorded
    }

    /// Notifications due for this step (SPEC §7); record each one only after it was scheduled.
    public func notificationEvents(previous: Reading?, current: Reading, thresholds: [Double]) -> [NotificationEvent] {
        ledger.events(previous: previous, current: current, thresholds: thresholds, now: now(), style: TextStyle())
    }

    public func markNotified(_ event: NotificationEvent) {
        ledger.record(event, at: now())
        save()
    }

    /// Wires notifications: for each fresh reading, the due events go to `deliver`, and only
    /// the ones it confirms are recorded in the ledger.
    public func notifications(thresholds: @escaping @MainActor () -> [Double],
                              deliver: @escaping @MainActor (NotificationEvent) async -> Bool) {
        onReading = { [weak self] previous, current in
            guard let self else { return }
            for event in self.notificationEvents(previous: previous, current: current, thresholds: thresholds()) {
                self.deliveries.append(Task { @MainActor [weak self] in
                    if await deliver(event) { self?.markNotified(event) }
                })
            }
        }
    }

    /// Waits for notifications handed to `deliver` so far (tests).
    public func settleNotifications() async {
        let pending = deliveries
        deliveries = []
        for task in pending { await task.value }
    }

    /// Replaces all state with sample data (the app's `WANE_SAMPLE=1` mode); nothing is saved.
    public func loadSample(_ states: [Provider: ProviderState], paused: Set<Provider>) {
        self.states = states
        self.paused = paused
    }

    /// Older than twice the interval, and at least 15 minutes (SPEC §4). The UI passes its own
    /// observed clock so the bars dim on time even when nothing else changes.
    public func isStale(_ provider: Provider, at time: Date? = nil) -> Bool {
        guard let fetched = states[provider]?.lastGood?.fetchedAt else { return false }
        let age = (time ?? now()).timeIntervalSince(fetched)
        // A reading from the future means the clock was set back: its age is unknown.
        return age > max(2 * interval, 15 * 60) || age < -60
    }

    /// Merges into the file under its lock: ledger keys from either side are kept and this
    /// process's readings replace older ones and ones dated in the future. Pauses are left as recorded there.
    private func save() {
        let lastGood = states.compactMapValues(\.lastGood)
        let time = now()
        var merged: PersistedState?
        try? stateStore.update(now: time) { disk in
            // A reading from the future (the clock was set back) is no newer than anything.
            disk.lastGood.merge(lastGood) { old, new in
                new.fetchedAt >= old.fetchedAt || old.fetchedAt > time.addingTimeInterval(60) ? new : old
            }
            disk.ledger.fired.merge(ledger.fired) { max($0, $1) }
            merged = disk
        }
        if let merged {
            syncPauses(with: merged.paused.union(unsaved))
            ledger = merged.ledger
        }
    }
}
