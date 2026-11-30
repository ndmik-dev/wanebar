import AppKit
import Observation
import ServiceManagement
import WaneCore

/// Notification thresholds the owner picked (SPEC §6.3).
enum NotifyRule: String, CaseIterable {
    case twentyAndFive, fiveOnly, off

    var title: String {
        switch self {
        case .twentyAndFive: "20% and 5%"
        case .fiveOnly: "5% only"
        case .off: "Off"
        }
    }

    var thresholds: [Double] {
        switch self {
        case .twentyAndFive: [0.20, 0.05]
        case .fiveOnly: [0.05]
        case .off: []
        }
    }
}

/// App-wide state: the store, settings in UserDefaults, the refresh timer and the menu bar model.
@MainActor
@Observable
final class AppModel {
    let store: UsageStore
    let sample: Bool
    var now = Date()

    // Sample mode never writes the owner's preferences.
    var compact: Bool { didSet { if !sample { defaults.set(compact, forKey: "compact") } } }
    var numberRule: NumberRule { didSet { if !sample { defaults.set(numberRule.rawValue, forKey: "numberRule") } } }
    var notifyRule: NotifyRule {
        didSet {
            guard !sample else { return }
            defaults.set(notifyRule.rawValue, forKey: "notifyRule")
            if notifyRule != .off { notifier.requestPermission() }
        }
    }
    var intervalMinutes: Int {
        didSet {
            if !sample { defaults.set(intervalMinutes, forKey: "intervalMinutes") }
            store.interval = TimeInterval(intervalMinutes * 60)
        }
    }

    /// Read back from the system, never assumed (SPEC §6.3).
    private(set) var launchAtLogin = SMAppService.mainApp.status == .enabled
    private(set) var launchAtLoginError: String?

    @ObservationIgnored private let defaults = UserDefaults.standard
    @ObservationIgnored private let notifier = Notifier()
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var wakeObserver: NSObjectProtocol?

    static let intervals = [2, 5, 10, 15]

    init(sample: Bool) {
        self.sample = sample
        compact = defaults.bool(forKey: "compact")
        numberRule = NumberRule(rawValue: defaults.string(forKey: "numberRule") ?? "") ?? .atOrBelow20
        notifyRule = NotifyRule(rawValue: defaults.string(forKey: "notifyRule") ?? "") ?? .twentyAndFive
        let saved = defaults.integer(forKey: "intervalMinutes")
        let minutes = Self.intervals.contains(saved) ? saved : 5
        intervalMinutes = minutes
        if sample {
            store = SampleData.store()
            now = SampleData.now
        } else {
            store = UsageStore(providers: [ClaudeProvider(), CodexProvider(), GeminiProvider()],
                               stateStore: .standard, interval: TimeInterval(minutes * 60))
            let disabled = Set((defaults.stringArray(forKey: "disabledProviders") ?? []).compactMap(Provider.init))
            store.enabled = Set(Provider.allCases).subtracting(disabled)
            store.onReading = { [weak self] previous, current in self?.notify(previous: previous, current: current) }
        }
    }

    private func notify(previous: Reading?, current: Reading) {
        let events = store.notificationEvents(previous: previous, current: current, thresholds: notifyRule.thresholds)
        for event in events {
            Task {
                if await notifier.deliver(event) { store.markNotified(event) }
            }
        }
    }

    func start() {
        guard !sample, timer == nil else { return }
        if notifyRule != .off { notifier.requestPermission() }
        Task { await store.refresh(.launch) }
        // A light tick: the store decides who is due; the clock keeps "2m ago" honest.
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.now = Date()
                await self.store.refresh(.tick)
            }
        }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in await self?.store.refresh(.wake) }
        }
    }

    func refresh(_ reason: UsageStore.Reason) {
        now = Date()
        guard !sample else { return }
        Task { await store.refresh(reason) }
    }

    func setEnabled(_ provider: Provider, _ on: Bool) {
        if on { store.enabled.insert(provider) } else { store.enabled.remove(provider) }
        let disabled = Provider.allCases.filter { !store.enabled.contains($0) }.map(\.rawValue)
        defaults.set(disabled, forKey: "disabledProviders")
        if on {
            if store.paused.contains(provider) { store.resume(provider) }
            refresh(.manual)
        }
    }

    /// The login item can change in System Settings; read it again whenever a view shows it.
    func refreshLaunchAtLogin() {
        launchAtLogin = SMAppService.mainApp.status == .enabled
        if SMAppService.mainApp.status == .requiresApproval {
            launchAtLoginError = "Approve Wane in System Settings → General → Login Items."
        }
    }

    func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            launchAtLoginError = nil
        } catch {
            launchAtLoginError = error.localizedDescription
        }
        refreshLaunchAtLogin()
    }

    var staleProviders: Set<Provider> {
        Set(Provider.allCases.filter { store.isStale($0) })
    }

    var menuBar: MenuBarModel {
        MenuBarModel(states: store.states, enabled: store.enabled, stale: staleProviders, rule: numberRule)
    }

    /// The newest reading of any enabled provider.
    var updatedAt: Date? {
        store.enabled.compactMap { store.states[$0]?.lastGood?.fetchedAt }.max()
    }
}
