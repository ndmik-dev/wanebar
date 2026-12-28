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

/// Holds every source's state and decides when to ask (SPEC §4). Pauses stay per provider.
@MainActor
@Observable
public final class UsageStore {
    public enum Reason: Sendable {
        case launch, wake, manual, popoverOpened, tick
    }

    public private(set) var states: [SourceID: ProviderState] = [:]
    public private(set) var refreshing: Set<SourceID> = []
    public private(set) var paused: Set<Provider>
    public private(set) var ledger: NotificationLedger
    public var enabled: Set<SourceID> = Set(Provider.allCases.map { SourceID($0) })
    public var interval: TimeInterval {
        didSet {
            for (source, state) in states where state.lastAttempt != nil && !paused.contains(source.provider) {
                guard state.failures == 0 || state.failures > Self.retryDelays.count else { continue }
                states[source]?.nextAttempt = state.nextAttempt.addingTimeInterval(interval - oldValue)
            }
        }
    }
    /// Names the sources in notifications (SPEC §2.1).
    public var accounts = Accounts()

    /// Called after each fresh reading with the previous one, for notifications.
    public var onReading: ((_ previous: Reading?, _ current: Reading) -> Void)?
    @ObservationIgnored private var deliveries: [UUID: Task<Void, Never>] = [:]
    /// Ledger keys handed to `deliver` and not answered yet, so a refresh meanwhile cannot send them twice.
    @ObservationIgnored private var delivering: Set<String> = []
    /// "Back" events that were not delivered, by ledger key, with the reading from before the reset.
    /// Only one step shows a reset, so unlike a low limit the next reading cannot find it again.
    @ObservationIgnored private var undelivered: [String: (previous: Reading, expires: Date)] = [:]
    /// Sources just turned on: their next reading is a silent baseline.
    @ObservationIgnored private var silent: Set<SourceID> = []
    /// Sources set up anew while they were being asked: that answer is dropped and they are asked again.
    @ObservationIgnored private var outdated: Set<SourceID> = []
    /// Pauses this process could not write to the file; they hold here and are written again on each refresh.
    @ObservationIgnored private var unsaved: Set<Provider> = []

    private var providers: [SourceID: any UsageProvider]
    /// The order sources were given in: the sources of one provider are asked in this order.
    private var order: [SourceID]
    private let stateStore: StateStore
    private let now: () -> Date

    public static let retryDelays: [TimeInterval] = [60, 120, 300]

    public init(providers: [any UsageProvider], stateStore: StateStore, interval: TimeInterval,
                now: @escaping () -> Date = Date.init) {
        self.providers = Dictionary(providers.map { ($0.source, $0) }) { first, _ in first }
        order = providers.map(\.source)
        self.stateStore = stateStore
        self.interval = interval
        self.now = now
        let saved = stateStore.load()
        paused = saved.paused
        ledger = saved.ledger
        for source in Set(Provider.allCases.map { SourceID($0) } + order) {
            states[source] = ProviderState(lastGood: saved.lastGood[source])
            if saved.paused.contains(source.provider) { states[source]?.error = .guardTripped }
        }
    }

    /// Turns a source on. What its first reading says is on screen already, so it alerts nothing.
    public func enable(_ source: SourceID) {
        if enabled.insert(source).inserted { silent.insert(source) }
    }

    /// The owner changed what a source is asked with (a sign-in, the credit). Its next answer is a
    /// silent baseline: compared with one from the old settings it could announce a false reset.
    public func settingsChanged(_ source: SourceID) async {
        silent.insert(source)
        if refreshing.contains(source) { outdated.insert(source) } else { await refresh(.manual, only: [source]) }
    }

    /// Asks the providers this reason calls for, or only `sources` of them, concurrently; returns
    /// when they have answered.
    public func refresh(_ reason: Reason, only sources: Set<SourceID>? = nil) async {
        if !unsaved.isEmpty, (try? stateStore.update(now: now()) { $0.paused.formUnion(unsaved) }) != nil {
            unsaved = []
        }
        syncPauses(with: stateStore.load().paused.union(unsaved))
        let time = now()
        let due = order.filter { source in
            guard sources?.contains(source) ?? true, enabled.contains(source), !paused.contains(source.provider), !refreshing.contains(source) else { return false }
            let state = states[source] ?? ProviderState()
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
        var again: Set<SourceID> = []
        for source in due { states[source, default: ProviderState()].lastAttempt = time }

        await due.compactMap { providers[$0] }.fetchAll(
            stillWanted: { [self] in providers[$0] != nil && enabled.contains($0) && !paused.contains($0.provider) },
            skipped: { [self] in refreshing.remove($0) }
        ) { source, result in
            if outdated.contains(source) { again.insert(source) } else { apply(result, to: source) }
            refreshing.remove(source)
            outdated.remove(source)
        }
        save()
        if !again.isEmpty { await refresh(.manual, only: again) }
    }

    private func apply(_ result: Result<Reading, FetchError>, to source: SourceID) {
        // An account removed or turned off while it was being asked: its answer has nowhere to go.
        guard providers[source] != nil, enabled.contains(source) else { return }
        let provider = source.provider
        let time = now()
        var state = states[source] ?? ProviderState()
        switch result {
        case .success(let reading):
            let previous = silent.remove(source) == nil ? state.lastGood : nil
            state.lastGood = reading
            state.error = nil
            state.failures = 0
            state.nextAttempt = time.addingTimeInterval(interval)
            states[source] = state
            onReading?(previous, reading)
            return
        case .failure(let error):
            state.error = error
            state.failures += 1
            let delay = state.failures <= Self.retryDelays.count ? Self.retryDelays[state.failures - 1] : interval
            state.nextAttempt = time.addingTimeInterval(delay)
            states[source] = state
            if error.pausesProvider {
                paused.insert(provider)
                do { try stateStore.update(now: time) { $0.paused.insert(provider) } } catch { unsaved.insert(provider) }
            }
            return
        }
    }

    public func resume(_ provider: Provider) {
        _ = try? stateStore.resume(provider, now: now())
        unsaved.remove(provider)
        syncPauses(with: paused.subtracting([provider]))
        save()
    }

    /// The file is the record of pauses (the CLI can add or lift one); this mirrors it on every
    /// source of the provider.
    private func syncPauses(with recorded: Set<Provider>) {
        let sources = Set(states.keys).union(order)
        for source in sources where recorded.contains(source.provider) && !paused.contains(source.provider) {
            states[source, default: ProviderState()].error = .guardTripped
        }
        for source in sources where paused.contains(source.provider) && !recorded.contains(source.provider)
            && states[source]?.error?.pausesProvider == true {
            states[source]?.error = nil
            states[source]?.failures = 0
            states[source]?.nextAttempt = .distantPast
        }
        paused = recorded
    }

    /// A new list of sources after the accounts changed. A removed account's state goes, its late
    /// answer is dropped and its reading leaves the file; a new one starts from what the file has.
    public func setProviders(_ list: [any UsageProvider]) {
        providers = Dictionary(list.map { ($0.source, $0) }) { first, _ in first }
        order = list.map(\.source)
        let saved = stateStore.load()
        for source in Array(states.keys) where source.account != nil && providers[source] == nil {
            states[source] = nil
            refreshing.remove(source)
        }
        for source in order where states[source] == nil {
            states[source] = ProviderState(lastGood: saved.lastGood[source])
            if paused.contains(source.provider) { states[source]?.error = .guardTripped }
        }
        save()
    }

    /// Notifications due for this step (SPEC §7); record each one only after it was scheduled.
    public func notificationEvents(previous: Reading?, current: Reading, thresholds: [Double]) -> [NotificationEvent] {
        ledger.events(previous: previous, current: current, thresholds: thresholds, pending: delivering, now: now(),
                      style: TextStyle(), name: accounts.name(current.source))
    }

    public func markNotified(_ event: NotificationEvent) {
        ledger.record(event, at: now())
        save()
    }

    /// Wires notifications: for each fresh reading, the due events go to `deliver`, and only
    /// the ones it confirms are recorded in the ledger. The others are due again at the next reading.
    public func notifications(thresholds: @escaping @MainActor () -> [Double],
                              deliver: @escaping @MainActor (NotificationEvent) async -> Bool) {
        ledger.adoptBaselines(states.values.compactMap(\.lastGood), thresholds: thresholds(), now: now())
        onReading = { [weak self] previous, current in
            guard let self else { return }
            let rule = thresholds()
            self.ledger.noteResets(in: current, now: self.now())
            guard let previous else {
                // The refresh that brought this reading saves the ledger when it ends.
                self.ledger.recordBaseline(current, thresholds: rule, now: self.now())
                return
            }
            self.send(self.notificationEvents(previous: previous, current: current, thresholds: rule),
                      previous: previous, deliver: deliver)
            self.undelivered = self.undelivered.filter { $0.value.expires > self.now() }
            for (key, missed) in self.undelivered where missed.previous.source == current.source {
                let again = self.notificationEvents(previous: missed.previous, current: current, thresholds: rule)
                self.send(again.filter { $0.keys == [key] }, previous: missed.previous, deliver: deliver)
            }
        }
    }

    private func send(_ events: [NotificationEvent], previous: Reading,
                      deliver: @escaping @MainActor (NotificationEvent) async -> Bool) {
        for event in events {
            delivering.formUnion(event.keys)
            let id = UUID()
            deliveries[id] = Task { @MainActor [weak self] in
                let delivered = await deliver(event)
                guard let self else { return }
                if delivered { self.markNotified(event) }
                if event.isBack { self.undelivered[event.keys[0]] = delivered ? nil : (previous, event.expires) }
                self.delivering.subtract(event.keys)
                self.deliveries[id] = nil
            }
        }
    }

    /// Waits for notifications handed to `deliver` so far (tests).
    public func settleNotifications() async {
        let pending = deliveries.values
        for task in pending { await task.value }
    }

    /// Replaces all state with sample data (the app's `WANE_SAMPLE=1` mode); nothing is saved.
    public func loadSample(_ states: [SourceID: ProviderState], paused: Set<Provider>) {
        self.states = states
        self.paused = paused
    }

    /// Older than twice the interval, and at least 15 minutes (SPEC §4). The UI passes its own
    /// observed clock so the bars dim on time even when nothing else changes.
    public func isStale(_ source: SourceID, at time: Date? = nil) -> Bool {
        guard let fetched = states[source]?.lastGood?.fetchedAt else { return false }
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
            // Readings of extra accounts that are gone (removed here or by another process's list).
            disk.lastGood = disk.lastGood.filter { $0.key.account == nil || providers[$0.key] != nil }
            disk.ledger.fired.merge(ledger.fired) { max($0, $1) }
            disk.ledger.hasBaselines = ledger.hasBaselines ?? disk.ledger.hasBaselines
            merged = disk
        }
        if let merged {
            syncPauses(with: merged.paused.union(unsaved))
            ledger = merged.ledger
        }
    }
}
