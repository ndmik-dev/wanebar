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
    /// Extra accounts and labels (SPEC §2.1), kept in `accounts.json` and mirrored to the store.
    private(set) var accounts: Accounts

    // Sample mode never writes the owner's preferences.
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
    @ObservationIgnored private let paths = Paths.standard
    let notifier = Notifier()
    var showNotificationWarning: Bool { notifyRule != .off && notifier.permissionDenied }
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var wakeObserver: NSObjectProtocol?

    static let intervals = [2, 5, 10, 15]

    init(sample: Bool) {
        self.sample = sample
        notifyRule = NotifyRule(rawValue: defaults.string(forKey: "notifyRule") ?? "") ?? .twentyAndFive
        let saved = defaults.integer(forKey: "intervalMinutes")
        let minutes = Self.intervals.contains(saved) ? saved : 5
        intervalMinutes = minutes
        if sample {
            accounts = Accounts()
            store = SampleData.store()
            now = SampleData.now
        } else {
            let disk = StateStore.standard
            let accounts = Accounts.load(from: paths.accountsFile)
            self.accounts = accounts
            store = UsageStore(providers: accounts.providers(paths: paths), stateStore: disk,
                               interval: TimeInterval(minutes * 60))
            store.accounts = accounts
            // Raw source ids; the default sources keep the provider names of earlier builds.
            if let disabled = defaults.stringArray(forKey: "disabledProviders") {
                store.enabled = Set(accounts.sources).subtracting(disabled.compactMap(SourceID.init(rawValue:)))
            } else if !FileManager.default.fileExists(atPath: paths.stateFile.path), accounts.extra.isEmpty {
                let found = paths.availableProviders
                store.enabled = Set(accounts.sources.filter { found.contains($0.provider) })
                saveDisabled()
            } else {
                store.enabled = Set(accounts.sources)
            }
            let notifier = notifier
            store.notifications(thresholds: { [weak self] in self?.notifyRule.thresholds ?? [] },
                                deliver: { await notifier.deliver($0) })
        }
    }

    func start() {
        guard !sample, timer == nil else { return }
        if notifyRule != .off && !store.enabled.isEmpty { notifier.requestPermission() }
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

    func setEnabled(_ source: SourceID, _ on: Bool) {
        if on && store.enabled.isEmpty && notifyRule != .off && !sample { notifier.requestPermission() }
        if on { store.enabled.insert(source) } else { store.enabled.remove(source) }
        saveDisabled()
        if on {
            if store.paused.contains(source.provider) { store.resume(source.provider) }
            refresh(.manual)
        }
    }

    private func saveDisabled() {
        guard !sample else { return }
        defaults.set(accounts.sources.filter { !store.enabled.contains($0) }.map(\.rawValue), forKey: "disabledProviders")
    }

    /// The last change to the accounts that could not be saved; nothing of it was applied.
    private(set) var accountsError: String?

    /// Adds `folder` as a Codex account; the message to show when it cannot be added.
    func addAccount(_ folder: URL) -> String? {
        var next = accounts
        let account: Account
        do {
            account = try next.add(.codex, home: folder, userHome: paths.home)
        } catch Accounts.AddError.folderInUse {
            return "That folder is already used by a Codex account."
        } catch {
            return "Choose a folder."
        }
        guard commit(next) else { return accountsError }
        setEnabled(account.source, true)
        return nil
    }

    func removeAccount(_ source: SourceID) {
        var next = accounts
        next.remove(source)
        guard commit(next) else { return }
        store.enabled.remove(source)
        saveDisabled()
    }

    /// False when the label is refused (SPEC §2.1) or cannot be saved; the field then shows the old one again.
    func rename(_ source: SourceID, to label: String) -> Bool {
        var next = accounts
        guard next.rename(source, to: label) else { return false }
        return commit(next)
    }

    /// Saves first and applies only what was saved, so the app, the CLI and the next launch agree.
    private func commit(_ next: Accounts) -> Bool {
        if !sample {
            do { try next.save(to: paths.accountsFile) } catch {
                accountsError = "Could not save the accounts: \(error.localizedDescription)"
                return false
            }
        }
        accountsError = nil
        accounts = next
        store.accounts = next
        if !sample { store.setProviders(next.providers(paths: paths)) }
        return true
    }

    /// Sample scenes bring their own accounts; nothing is saved.
    func loadSample(_ accounts: Accounts) {
        self.accounts = accounts
        store.accounts = accounts
        store.enabled = Set(accounts.sources)
    }

    /// The login item can change in System Settings; read it again whenever a view shows it.
    func refreshLaunchAtLogin() {
        let status = SMAppService.mainApp.status
        launchAtLogin = status == .enabled
        if status == .requiresApproval {
            launchAtLoginError = "Approve WaneBar in System Settings → General → Login Items."
        } else if launchAtLoginError?.hasPrefix("Approve") == true {
            launchAtLoginError = nil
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

    var staleSources: Set<SourceID> {
        Set(store.states.keys.filter { store.isStale($0, at: now) })
    }

    var menuBar: MenuBarModel {
        MenuBarModel(states: store.states, enabled: store.enabled, stale: staleSources, accounts: accounts)
    }

    /// The newest reading of any enabled provider.
    var updatedAt: Date? {
        store.enabled.compactMap { store.states[$0]?.lastGood?.fetchedAt }.max()
    }
}
