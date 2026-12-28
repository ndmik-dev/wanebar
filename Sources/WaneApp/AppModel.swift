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
    /// True on a brand-new installation until the user explicitly finishes first-launch setup.
    private(set) var needsOnboarding: Bool
    /// In-memory choices edited inside first-launch setup before explicit finish.
    var onboardingDraft: OnboardingDraft

    // Sample mode and incomplete onboarding never write the owner's preferences or prompt.
    var notifyRule: NotifyRule {
        didSet {
            guard !sample, !needsOnboarding else { return }
            defaults.set(notifyRule.rawValue, forKey: OnboardingKeys.notifyRule)
            if notifyRule != .off { notifier.requestPermission() }
        }
    }
    var intervalMinutes: Int {
        didSet {
            if !sample && !needsOnboarding {
                defaults.set(intervalMinutes, forKey: OnboardingKeys.intervalMinutes)
            }
            store.interval = TimeInterval(intervalMinutes * 60)
        }
    }

    /// Read back from the system, never assumed (SPEC §6.3).
    private(set) var launchAtLogin: Bool
    private(set) var launchAtLoginError: String?

    @ObservationIgnored private let defaults = UserDefaults.standard
    @ObservationIgnored private let paths = Paths.standard
    let notifier = Notifier()
    var showNotificationWarning: Bool { !needsOnboarding && notifyRule != .off && notifier.permissionDenied }
    @ObservationIgnored var onOpenOnboarding: (() -> Void)?
    @ObservationIgnored var onCloseOnboarding: (() -> Void)?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var wakeObserver: NSObjectProtocol?

    static let intervals = [2, 5, 10, 15]

    init(sample: Bool) {
        self.sample = sample
        if sample {
            notifyRule = .twentyAndFive
            intervalMinutes = 5
            launchAtLogin = false
            needsOnboarding = false
            onboardingDraft = OnboardingDraft(detectedProviders: [.claude, .codex], launchAtLogin: false)
            accounts = Accounts()
            credit = CreditPlan(usd: 100, day: 1)
            store = SampleData.store()
            now = SampleData.now
        } else {
            let disk = StateStore.standard
            let accounts = Accounts.load(from: paths.accountsFile)
            self.accounts = accounts
            credit = CreditPlan.load(from: paths.creditFile)
            kreaRenewal = MonthlyRenewal.load(from: paths.kreaRenewalFile)

            let snapshot = FirstLaunchSnapshot.capture(defaults: defaults, paths: paths, accounts: accounts, sample: false)
            let plan = OnboardingPolicy.evaluate(snapshot: snapshot, allSources: accounts.sources)
            let currentLogin = SMAppService.mainApp.status == .enabled

            needsOnboarding = plan.needsOnboarding
            if !plan.needsOnboarding { OnboardingStorage.adopt(defaults: defaults) }
            launchAtLogin = currentLogin
            onboardingDraft = OnboardingDraft(detectedProviders: plan.detectedProviders, launchAtLogin: currentLogin)

            if plan.needsOnboarding {
                notifyRule = .off
            } else {
                notifyRule = NotifyRule(rawValue: defaults.string(forKey: OnboardingKeys.notifyRule) ?? "") ?? .twentyAndFive
            }
            let saved = defaults.integer(forKey: OnboardingKeys.intervalMinutes)
            let minutes = Self.intervals.contains(saved) ? saved : 5
            intervalMinutes = minutes

            store = UsageStore(providers: accounts.providers(paths: paths), stateStore: disk,
                               interval: TimeInterval(minutes * 60))
            store.accounts = accounts
            store.enabled = plan.initialEnabledSources

            let notifier = notifier
            store.notifications(thresholds: { [weak self] in self?.notifyRule.thresholds ?? [] },
                                deliver: { await notifier.deliver($0) })
        }
    }

    func start() {
        guard !sample, !needsOnboarding, timer == nil else { return }
        if notifyRule != .off && !store.enabled.isEmpty { notifier.requestPermission() }
        startScheduler(triggerLaunchRefresh: !store.enabled.isEmpty)
    }

    private func startScheduler(triggerLaunchRefresh: Bool) {
        guard !sample, timer == nil else { return }
        if triggerLaunchRefresh {
            Task { await store.refresh(.launch) }
        }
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

    func openOnboarding() {
        rescanOnboardingProviders()
        refreshLaunchAtLogin()
        onOpenOnboarding?()
    }

    /// Re-checks installed CLI binaries without running any CLI or touching preferences.
    func rescanOnboardingProviders() {
        guard !sample else { return }
        onboardingDraft.rescan(detectedProviders: paths.availableProviders)
    }

    /// Dismisses first-launch setup without completing it, persisting preferences, prompting, or fetching.
    func dismissOnboarding() {
        onCloseOnboarding?()
    }

    /// Commits first-launch choices on explicit finish, persists them, and starts background checks.
    func completeOnboarding() {
        guard needsOnboarding else {
            onCloseOnboarding?()
            return
        }
        let outcome = OnboardingPolicy.commit(
            draft: onboardingDraft,
            allSources: accounts.sources,
            currentLaunchAtLogin: launchAtLogin
        )
        let chosenRule: NotifyRule = outcome.enableAlerts ? .twentyAndFive : .off
        if !sample {
            OnboardingStorage.persistCompletion(
                outcome: outcome,
                notifyRuleRawValue: chosenRule.rawValue,
                defaults: defaults
            )
        }
        store.enabled = outcome.enabledSources
        // Update notifyRule while needsOnboarding is still true so didSet does not double-write or double-prompt.
        notifyRule = chosenRule
        needsOnboarding = false
        if !sample {
            if outcome.shouldUpdateLaunchAtLogin {
                setLaunchAtLogin(outcome.launchAtLogin)
            }
            if outcome.shouldRequestNotificationPermission {
                notifier.requestPermission()
            }
            startScheduler(triggerLaunchRefresh: outcome.shouldStartRefresh)
        }
        onCloseOnboarding?()
    }

    func refresh(_ reason: UsageStore.Reason, only sources: Set<SourceID>? = nil) {
        now = Date()
        guard !sample, !needsOnboarding else { return }
        Task { await store.refresh(reason, only: sources) }
    }

    /// Lifts a safety pause and asks that provider again, the others keep their schedule.
    func resume(_ provider: Provider) {
        store.resume(provider)
        refresh(.manual, only: Set(accounts.sources(of: provider)))
    }

    func setEnabled(_ source: SourceID, _ on: Bool, settingsChanged: Bool = false) {
        guard !needsOnboarding else { return }
        if on && store.enabled.isEmpty && notifyRule != .off && !sample { notifier.requestPermission() }
        if on { store.enable(source) } else { store.enabled.remove(source) }
        saveDisabled()
        // Enabling a source must never clear a provider-wide safety pause.
        guard on, !store.paused.contains(source.provider) else { return }
        if settingsChanged && !sample {
            Task { await store.settingsChanged(source) }
        } else {
            refresh(.manual, only: [source])
        }
    }

    private func saveDisabled() {
        guard !sample, !needsOnboarding else { return }
        defaults.set(accounts.sources.filter { !store.enabled.contains($0) }.map(\.rawValue),
                     forKey: OnboardingKeys.disabledProviders)
    }

    /// The last change to the accounts that could not be saved; nothing of it was applied.
    private(set) var accountsError: String?

    /// Returns a recovery message if the profile cannot be added and saved.
    func addAccount(_ provider: Provider, folder: URL, label: String) -> String? {
        var next = accounts
        let account: Account
        do {
            account = try next.add(provider, home: folder, userHome: paths.home)
        } catch Accounts.AddError.folderInUse {
            return "That folder is already in use."
        } catch Accounts.AddError.missingLogin {
            return "Choose the parent folder containing opencode/opencode.db."
        } catch {
            return "Choose a folder."
        }
        guard next.rename(account.source, to: label) else {
            return "Use a unique label with up to 16 letters, digits or spaces."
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
                accountsError = "Could not save accounts. Check Application Support permissions and try again."
                return false
            }
        }
        accountsError = nil
        accounts = next
        store.accounts = next
        if !sample { store.setProviders(next.providers(paths: paths)) }
        return true
    }

    // MARK: Sign-ins of the opt-in providers (SPEC §6.3)

    /// The Anthropic API credit from `credit.json`.
    private(set) var credit: CreditPlan?
    /// True while the browser is open for the Krea sign-in.
    private(set) var connectingKrea = false
    private(set) var kreaError: String?
    @ObservationIgnored private var kreaTask: Task<Void, Never>?

    /// Returns a recovery message if the credit cannot be used or saved.
    func saveCredit(usd: Double, day: Int) -> String? {
        guard let next = CreditPlan(usd: usd, day: day) else { return "Enter the monthly credit in US dollars." }
        if !sample {
            do { try next.save(to: paths.creditFile) } catch {
                return "Could not save the credit. Check Application Support permissions and try again."
            }
        }
        credit = next
        setEnabled(.anthropic, true, settingsChanged: true)
        return nil
    }

    private(set) var kreaRenewal: MonthlyRenewal?
    private(set) var renewalError: String?

    func setKreaRenewal(_ renewal: MonthlyRenewal?) {
        if !sample {
            do {
                if let renewal { try renewal.save(to: paths.kreaRenewalFile) }
                else { try MonthlyRenewal.clear(at: paths.kreaRenewalFile) }
            } catch {
                renewalError = "Could not save the renewal day. Check Application Support permissions."
                return
            }
        }
        renewalError = nil
        kreaRenewal = renewal
        if !sample && store.enabled.contains(.krea) {
            Task { await store.settingsChanged(.krea) }
        }
    }

    func connectKrea() {
        guard !sample, !needsOnboarding, !connectingKrea else { return }
        connectingKrea = true
        kreaError = nil
        kreaTask = Task {
            let failure = await KreaLogin(paths: paths).connect { url in
                await MainActor.run { _ = NSWorkspace.shared.open(url) }
            }
            connectingKrea = false
            kreaError = failure?.message
            if failure == nil { setEnabled(.krea, true, settingsChanged: true) }
        }
    }

    func cancelKrea() { kreaTask?.cancel() }

    func disconnectKrea() {
        guard !sample, !connectingKrea else { return }
        setEnabled(.krea, false)
        Task {
            kreaError = await KreaLogin(paths: paths).disconnect() ? nil : "Could not remove the login from Keychain."
        }
    }

    /// Sample scenes bring their own accounts; nothing is saved.
    func loadSample(_ accounts: Accounts) {
        self.accounts = accounts
        store.accounts = accounts
        store.enabled = Set(accounts.sources)
    }

    /// The login item can change in System Settings; read it again whenever a view shows it.
    func refreshLaunchAtLogin() {
        guard !sample else { return }
        let status = SMAppService.mainApp.status
        launchAtLogin = status == .enabled
        if status == .requiresApproval {
            launchAtLoginError = "Approve WaneBar in System Settings → General → Login Items."
        } else if launchAtLoginError?.hasPrefix("Approve") == true {
            launchAtLoginError = nil
        }
        if needsOnboarding {
            onboardingDraft.syncSystemLaunchAtLogin(launchAtLogin)
        }
    }

    func setLaunchAtLogin(_ on: Bool) {
        guard !sample, !needsOnboarding else { return }
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            launchAtLoginError = nil
        } catch {
            launchAtLoginError = on
                ? "Could not enable Launch at Login. Check System Settings → General → Login Items."
                : "Could not disable Launch at Login. Check System Settings → General → Login Items."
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
