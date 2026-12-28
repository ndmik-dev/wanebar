import Foundation
import Testing
@testable import WaneCore

private func makeIsolatedDefaults() -> (defaults: UserDefaults, suiteName: String) {
    let suite = "dev.ndmik.wane.tests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defaults.removePersistentDomain(forName: suite)
    return (defaults, suite)
}

@Suite struct OnboardingTests {
    @Test func freshInstallNeedsOnboardingAndPreselectsOnlyDetectedCLIs() throws {
        let home = try FakeHome()
        defer { try? FileManager.default.removeItem(at: home.root) }
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let claude = try home.install("claude", script: "exit 1")
        let codex = try home.install("codex", script: "exit 1")
        try home.install("venice", script: "exit 1")

        let accounts = Accounts()
        let snapshot = FirstLaunchSnapshot.capture(defaults: defaults, paths: home.paths, accounts: accounts, sample: false)
        let plan = OnboardingPolicy.evaluate(snapshot: snapshot, allSources: accounts.sources)

        #expect(plan.needsOnboarding)
        #expect(plan.initialEnabledSources.isEmpty)
        #expect(plan.detectedProviders == [.claude, .codex])

        let draft = OnboardingDraft(detectedProviders: plan.detectedProviders, launchAtLogin: false)
        #expect(draft.hasDetectedCLIs)
        #expect(draft.selectedProviders == [.claude, .codex])
        #expect(!draft.selectedProviders.contains(.venice))
        #expect(!draft.alertsEnabled)
        #expect(!draft.launchAtLogin)

        // Detection inspects executables only and never runs any CLI.
        #expect(!FileManager.default.fileExists(atPath: claude.path + ".args"))
        #expect(!FileManager.default.fileExists(atPath: codex.path + ".args"))
    }

    @Test func freshInstallWithZeroCLIsAllowsRescanAndZeroProviderFinish() throws {
        let home = try FakeHome()
        defer { try? FileManager.default.removeItem(at: home.root) }
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let accounts = Accounts()
        let snapshot = FirstLaunchSnapshot.capture(defaults: defaults, paths: home.paths, accounts: accounts, sample: false)
        let plan = OnboardingPolicy.evaluate(snapshot: snapshot, allSources: accounts.sources)

        #expect(plan.needsOnboarding)
        #expect(plan.detectedProviders.isEmpty)

        var draft = OnboardingDraft(detectedProviders: plan.detectedProviders, launchAtLogin: false)
        #expect(!draft.hasDetectedCLIs)
        #expect(draft.selectedProviders.isEmpty)

        // Finishing with zero providers is valid and records all providers disabled.
        let outcome = OnboardingPolicy.commit(draft: draft, allSources: accounts.sources, currentLaunchAtLogin: false)
        #expect(outcome.enabledSources.isEmpty)
        #expect(Set(outcome.disabledRawValues) == Set(accounts.sources.map(\.rawValue)))
        #expect(!outcome.enableAlerts)
        #expect(!outcome.shouldRequestNotificationPermission)
        #expect(!outcome.shouldStartRefresh)

        OnboardingStorage.persistCompletion(outcome: outcome, notifyRuleRawValue: "off", defaults: defaults)

        let next = FirstLaunchSnapshot.capture(defaults: defaults, paths: home.paths, accounts: accounts, sample: false)
        let nextPlan = OnboardingPolicy.evaluate(snapshot: next, allSources: accounts.sources)
        #expect(!nextPlan.needsOnboarding)
        #expect(nextPlan.initialEnabledSources.isEmpty)

        // Installing a CLI and rescanning preselects it unless manually toggled.
        try home.install("agy", script: "exit 1")
        draft.rescan(detectedProviders: home.paths.availableProviders)
        #expect(draft.hasDetectedCLIs)
        #expect(draft.detectedProviders == [.gemini])
        #expect(draft.selectedProviders == [.gemini])
    }

    @Test func rescanPreservesManualUserChoices() {
        var draft = OnboardingDraft(detectedProviders: [.claude], launchAtLogin: false)
        #expect(draft.selectedProviders == [.claude])

        // User turns Claude off and Venice on manually.
        draft.setSelected(.claude, false)
        draft.setSelected(.venice, true)

        // Codex gets installed; Claude is still installed.
        draft.rescan(detectedProviders: [.claude, .codex])
        #expect(draft.detectedProviders == [.claude, .codex])
        #expect(!draft.selectedProviders.contains(.claude))
        #expect(draft.selectedProviders.contains(.codex))
        #expect(draft.selectedProviders.contains(.venice))

        // If an auto-selected (untoggled) CLI is uninstalled, rescan deselects it.
        draft.rescan(detectedProviders: [.claude])
        #expect(!draft.selectedProviders.contains(.codex))
        #expect(draft.selectedProviders.contains(.venice))
    }

    @Test func existingInstallationWithAllProvidersDisabledIsPreserved() throws {
        let home = try FakeHome()
        defer { try? FileManager.default.removeItem(at: home.root) }
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        try home.install("claude", script: "exit 1")
        let allDisabled = Provider.allCases.map(\.rawValue)
        defaults.set(allDisabled, forKey: OnboardingKeys.disabledProviders)

        let accounts = Accounts()
        let snapshot = FirstLaunchSnapshot.capture(defaults: defaults, paths: home.paths, accounts: accounts, sample: false)
        let plan = OnboardingPolicy.evaluate(snapshot: snapshot, allSources: accounts.sources)

        #expect(!plan.needsOnboarding)
        #expect(plan.initialEnabledSources.isEmpty)
    }

    @Test func existingInstallationWithPartialDisabledOrEmptyDisabledIsPreserved() throws {
        let home = try FakeHome()
        defer { try? FileManager.default.removeItem(at: home.root) }
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let accounts = Accounts()

        defaults.set(["gemini", "venice"], forKey: OnboardingKeys.disabledProviders)
        let partial = OnboardingPolicy.evaluate(
            snapshot: FirstLaunchSnapshot.capture(defaults: defaults, paths: home.paths, accounts: accounts, sample: false),
            allSources: accounts.sources
        )
        #expect(!partial.needsOnboarding)
        #expect(partial.initialEnabledSources == [.claude, .codex, .opencode])

        defaults.set([String](), forKey: OnboardingKeys.disabledProviders)
        let allOn = OnboardingPolicy.evaluate(
            snapshot: FirstLaunchSnapshot.capture(defaults: defaults, paths: home.paths, accounts: accounts, sample: false),
            allSources: accounts.sources
        )
        #expect(!allOn.needsOnboarding)
        #expect(allOn.initialEnabledSources == Set(accounts.sources).subtracting([.anthropic, .krea]))
    }

    /// An update must not greet the owner with two cards that ask for a sign-in.
    @Test func providersThatCameWithAnUpdateStartOffAndStayAsTheOwnerLeavesThem() throws {
        let home = try FakeHome()
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        func enabled() -> Set<SourceID> {
            OnboardingPolicy.evaluate(
                snapshot: FirstLaunchSnapshot.capture(defaults: defaults, paths: home.paths, accounts: Accounts(), sample: false),
                allSources: Accounts().sources
            ).initialEnabledSources
        }
        defaults.set(["gemini"], forKey: OnboardingKeys.disabledProviders)
        #expect(enabled() == [.claude, .codex, .opencode, .venice])
        OnboardingStorage.adopt(defaults: defaults)
        #expect(defaults.stringArray(forKey: OnboardingKeys.disabledProviders) == ["gemini", "anthropic", "krea"])
        #expect(enabled() == [.claude, .codex, .opencode, .venice])
        // Turned on in Settings, it survives the next launch.
        defaults.set(["gemini", "anthropic"], forKey: OnboardingKeys.disabledProviders)
        OnboardingStorage.adopt(defaults: defaults)
        #expect(enabled() == [.claude, .codex, .opencode, .krea, .venice])
    }

    @Test func optInProvidersChosenInSetupStayOn() throws {
        let home = try FakeHome()
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        try home.install("ant", script: "exit 1")
        #expect(home.paths.availableProviders.isEmpty)
        var draft = OnboardingDraft(detectedProviders: [.claude])
        draft.setSelected(.krea, true)
        let outcome = OnboardingPolicy.commit(draft: draft, allSources: Accounts().sources, currentLaunchAtLogin: false)
        OnboardingStorage.persistCompletion(outcome: outcome, notifyRuleRawValue: "off", defaults: defaults)
        OnboardingStorage.adopt(defaults: defaults)
        let plan = OnboardingPolicy.evaluate(
            snapshot: FirstLaunchSnapshot.capture(defaults: defaults, paths: home.paths, accounts: Accounts(), sample: false),
            allSources: Accounts().sources
        )
        #expect(plan.initialEnabledSources == [.claude, .krea])
    }

    /// `wane --resume`, or a pause recorded by an ordinary `wane` run, before the app's first launch.
    @Test func stateWrittenByTheCLIAloneIsNotAnExistingInstall() throws {
        let home = try FakeHome()
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let state = StateStore(url: home.paths.stateFile)
        func plan() -> FirstLaunchPlan {
            OnboardingPolicy.evaluate(
                snapshot: FirstLaunchSnapshot.capture(defaults: defaults, paths: home.paths, accounts: Accounts(), sample: false),
                allSources: Accounts().sources
            )
        }
        try state.update { $0.paused.insert(.gemini) }
        #expect(plan().needsOnboarding)
        #expect(plan().initialEnabledSources.isEmpty)
        try state.resume(.gemini)
        #expect(FileManager.default.fileExists(atPath: state.url.path))
        #expect(plan().needsOnboarding)
        // The marker decides on its own.
        OnboardingStorage.markCompleted(defaults: defaults)
        #expect(!plan().needsOnboarding)
    }

    @Test func existingInstallationsDetectedByFilesOrSavedPreferencesSkipOnboarding() throws {
        let accounts = Accounts()
        // Only the app saves readings and ledger keys.
        let used = PersistedState(lastGood: [.claude: Reading(provider: .claude, plan: nil, windows: [], fetchedAt: Date())])

        // 1. Existing state.json (e.g. 0.1.0 upgrade with no disabledProviders key).
        do {
            let home = try FakeHome()
            defer { try? FileManager.default.removeItem(at: home.root) }
            let (defaults, suite) = makeIsolatedDefaults()
            defer { defaults.removePersistentDomain(forName: suite) }
            try StateStore(url: home.paths.stateFile).save(used)
            let plan = OnboardingPolicy.evaluate(
                snapshot: FirstLaunchSnapshot.capture(defaults: defaults, paths: home.paths, accounts: accounts, sample: false),
                allSources: accounts.sources
            )
            #expect(!plan.needsOnboarding)
            #expect(plan.initialEnabledSources == Set(accounts.sources).subtracting([.anthropic, .krea]))
        }

        // 2. Legacy Wane/ support folder adopted before capture.
        do {
            let home = try FakeHome()
            defer { try? FileManager.default.removeItem(at: home.root) }
            let (defaults, suite) = makeIsolatedDefaults()
            defer { defaults.removePersistentDomain(forName: suite) }
            try StateStore(url: home.root.appendingPathComponent("Library/Application Support/Wane/state.json")).save(used)
            home.paths.adoptOldSupportFolder()
            let plan = OnboardingPolicy.evaluate(
                snapshot: FirstLaunchSnapshot.capture(defaults: defaults, paths: home.paths, accounts: accounts, sample: false),
                allSources: accounts.sources
            )
            #expect(!plan.needsOnboarding)
            #expect(plan.initialEnabledSources == Set(accounts.sources).subtracting([.anthropic, .krea]))
        }

        // 3. Ledger keys alone.
        do {
            let home = try FakeHome()
            defer { try? FileManager.default.removeItem(at: home.root) }
            let (defaults, suite) = makeIsolatedDefaults()
            defer { defaults.removePersistentDomain(forName: suite) }
            try StateStore(url: home.paths.stateFile).update { $0.ledger.fired["gemini/weekly/10080/1/0.2"] = Date() }
            let plan = OnboardingPolicy.evaluate(
                snapshot: FirstLaunchSnapshot.capture(defaults: defaults, paths: home.paths, accounts: accounts, sample: false),
                allSources: accounts.sources
            )
            #expect(!plan.needsOnboarding)
        }

        // 4. Saved notifyRule = "off" alone.
        do {
            let home = try FakeHome()
            defer { try? FileManager.default.removeItem(at: home.root) }
            let (defaults, suite) = makeIsolatedDefaults()
            defer { defaults.removePersistentDomain(forName: suite) }
            defaults.set("off", forKey: OnboardingKeys.notifyRule)
            let plan = OnboardingPolicy.evaluate(
                snapshot: FirstLaunchSnapshot.capture(defaults: defaults, paths: home.paths, accounts: accounts, sample: false),
                allSources: accounts.sources
            )
            #expect(!plan.needsOnboarding)
            #expect(defaults.string(forKey: OnboardingKeys.notifyRule) == "off")
        }

        // 5. Saved accounts.json with extra Codex account.
        do {
            let home = try FakeHome()
            defer { try? FileManager.default.removeItem(at: home.root) }
            let (defaults, suite) = makeIsolatedDefaults()
            defer { defaults.removePersistentDomain(forName: suite) }
            var withExtra = Accounts()
            let folder = home.root.appendingPathComponent(".codex-personal")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try withExtra.add(.codex, home: folder, userHome: home.root)
            try withExtra.save(to: home.paths.accountsFile)
            let loaded = Accounts.load(from: home.paths.accountsFile, userHome: home.root)
            let plan = OnboardingPolicy.evaluate(
                snapshot: FirstLaunchSnapshot.capture(defaults: defaults, paths: home.paths, accounts: loaded, sample: false),
                allSources: loaded.sources
            )
            #expect(!plan.needsOnboarding)
            #expect(plan.initialEnabledSources == Set(loaded.sources).subtracting([.anthropic, .krea]))
        }
    }

    @Test func dismissWithoutExplicitFinishWritesNothingAndReopensOnNextLaunch() throws {
        let home = try FakeHome()
        defer { try? FileManager.default.removeItem(at: home.root) }
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        try home.install("claude", script: "exit 1")
        let accounts = Accounts()

        let first = OnboardingPolicy.evaluate(
            snapshot: FirstLaunchSnapshot.capture(defaults: defaults, paths: home.paths, accounts: accounts, sample: false),
            allSources: accounts.sources
        )
        #expect(first.needsOnboarding)

        // User changes draft toggles, then dismisses without clicking Finish.
        var draft = OnboardingDraft(detectedProviders: first.detectedProviders, launchAtLogin: false)
        draft.setSelected(.venice, true)
        draft.alertsEnabled = true
        draft.setLaunchAtLogin(true)

        // Nothing persisted on dismiss.
        #expect(defaults.object(forKey: OnboardingKeys.completed) == nil)
        #expect(defaults.object(forKey: OnboardingKeys.disabledProviders) == nil)
        #expect(defaults.object(forKey: OnboardingKeys.notifyRule) == nil)

        // Next launch still requires onboarding.
        let relaunch = OnboardingPolicy.evaluate(
            snapshot: FirstLaunchSnapshot.capture(defaults: defaults, paths: home.paths, accounts: accounts, sample: false),
            allSources: accounts.sources
        )
        #expect(relaunch.needsOnboarding)
        #expect(relaunch.initialEnabledSources.isEmpty)
    }

    @Test func explicitFinishCommitsAlertOptInAndLaunchAtLoginAndPersistsChoices() throws {
        let home = try FakeHome()
        defer { try? FileManager.default.removeItem(at: home.root) }
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        try home.install("claude", script: "exit 1")
        try home.install("codex", script: "exit 1")
        let accounts = Accounts()

        var draft = OnboardingDraft(detectedProviders: [.claude, .codex], launchAtLogin: false)
        draft.setSelected(.codex, false)
        draft.setSelected(.venice, true)
        draft.alertsEnabled = true
        draft.setLaunchAtLogin(true)

        let outcome = OnboardingPolicy.commit(draft: draft, allSources: accounts.sources, currentLaunchAtLogin: false)
        #expect(outcome.enabledSources == [.claude, .venice])
        #expect(Set(outcome.disabledRawValues) == ["codex", "gemini", "opencode", "anthropic", "krea"])
        #expect(outcome.enableAlerts)
        #expect(outcome.shouldRequestNotificationPermission)
        #expect(outcome.shouldUpdateLaunchAtLogin)
        #expect(outcome.launchAtLogin)
        #expect(outcome.shouldStartRefresh)

        OnboardingStorage.persistCompletion(outcome: outcome, notifyRuleRawValue: "twentyAndFive", defaults: defaults)
        #expect(defaults.bool(forKey: OnboardingKeys.completed))
        #expect(defaults.string(forKey: OnboardingKeys.notifyRule) == "twentyAndFive")

        let next = OnboardingPolicy.evaluate(
            snapshot: FirstLaunchSnapshot.capture(defaults: defaults, paths: home.paths, accounts: accounts, sample: false),
            allSources: accounts.sources
        )
        #expect(!next.needsOnboarding)
        #expect(next.initialEnabledSources == [.claude, .venice])
    }

    @Test func launchAtLoginSyncRespectsManualToggle() {
        var draft = OnboardingDraft(detectedProviders: [.claude], launchAtLogin: false)
        draft.syncSystemLaunchAtLogin(true)
        #expect(draft.launchAtLogin)

        draft.setLaunchAtLogin(false)
        draft.syncSystemLaunchAtLogin(true)
        #expect(!draft.launchAtLogin)

        let unchanged = OnboardingPolicy.commit(draft: draft, allSources: Accounts().sources, currentLaunchAtLogin: false)
        #expect(!unchanged.shouldUpdateLaunchAtLogin)

        let changed = OnboardingPolicy.commit(draft: draft, allSources: Accounts().sources, currentLaunchAtLogin: true)
        #expect(changed.shouldUpdateLaunchAtLogin)
        #expect(!changed.launchAtLogin)
    }

    @Test func sampleModeIsCompletelyIsolatedFromDefaultsAndOnboarding() throws {
        let home = try FakeHome()
        defer { try? FileManager.default.removeItem(at: home.root) }
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let accounts = Accounts()
        let snapshot = FirstLaunchSnapshot.capture(defaults: defaults, paths: home.paths, accounts: accounts, sample: true)
        let plan = OnboardingPolicy.evaluate(snapshot: snapshot, allSources: accounts.sources)

        #expect(!plan.needsOnboarding)
        #expect(defaults.object(forKey: OnboardingKeys.completed) == nil)
        #expect(defaults.object(forKey: OnboardingKeys.disabledProviders) == nil)
        #expect(defaults.object(forKey: OnboardingKeys.notifyRule) == nil)
    }

    @MainActor
    @Test func noProviderFetchesBeforeExplicitFinishAndOnlySelectedFetchAfter() async throws {
        let home = try FakeHome()
        defer { try? FileManager.default.removeItem(at: home.root) }
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        try home.install("claude", script: "exit 1")
        try home.install("codex", script: "exit 1")

        let clock = Clock()
        let okClaude: Result<Reading, FetchError> = .success(Reading(provider: .claude, plan: "Pro", windows: [
            Window(kind: .session, remaining: 0.8, resetsAt: clock.now.addingTimeInterval(3600), duration: 5 * 3600),
        ], fetchedAt: clock.now))
        let okCodex: Result<Reading, FetchError> = .success(Reading(provider: .codex, plan: "Plus", windows: [
            Window(kind: .weekly, remaining: 0.7, resetsAt: clock.now.addingTimeInterval(86400), duration: 7 * 86400),
        ], fetchedAt: clock.now))

        let claude = ScriptedProvider(.claude, [okClaude])
        let codex = ScriptedProvider(.codex, [okCodex])
        let store = UsageStore(
            providers: [claude, codex],
            stateStore: StateStore(url: home.paths.stateFile),
            interval: 300,
            now: { clock.now }
        )

        let accounts = Accounts()
        let plan = OnboardingPolicy.evaluate(
            snapshot: FirstLaunchSnapshot.capture(defaults: defaults, paths: home.paths, accounts: accounts, sample: false),
            allSources: accounts.sources
        )
        #expect(plan.needsOnboarding)
        store.enabled = plan.initialEnabledSources

        // Even if refresh is triggered before finish, zero providers run.
        await store.refresh(.launch)
        await store.refresh(.popoverOpened)
        await store.refresh(.tick)
        #expect(claude.calls == 0)
        #expect(codex.calls == 0)

        // User chooses Claude only and explicitly finishes.
        var draft = OnboardingDraft(detectedProviders: plan.detectedProviders, launchAtLogin: false)
        draft.setSelected(.codex, false)
        let outcome = OnboardingPolicy.commit(draft: draft, allSources: accounts.sources, currentLaunchAtLogin: false)
        store.enabled = outcome.enabledSources

        await store.refresh(.launch)
        #expect(claude.calls == 1)
        #expect(codex.calls == 0)
    }
}
