import Foundation

/// UserDefaults keys shared between first-launch setup and app preferences.
public enum OnboardingKeys {
    public static let completed = "onboardingCompleted"
    public static let disabledProviders = "disabledProviders"
    /// Providers this installation has had a chance to turn on or off.
    public static let introducedProviders = "introducedProviders"
    public static let notifyRule = "notifyRule"
    public static let intervalMinutes = "intervalMinutes"
}

/// Read-only snapshot of disk and defaults state used to distinguish a fresh install from an existing one.
public struct FirstLaunchSnapshot: Sendable, Equatable {
    let isSampleMode: Bool
    let isExistingInstallation: Bool
    let savedDisabledProviders: [String]?
    let availableProviders: Set<Provider>
    /// Opt-in providers that arrived with an update of an existing installation.
    var newProviders: Set<Provider> = []

    public static func capture(
        defaults: UserDefaults, paths: Paths, accounts: Accounts, sample: Bool
    ) -> FirstLaunchSnapshot {
        if sample {
            return Self(isSampleMode: true, isExistingInstallation: false,
                        savedDisabledProviders: nil, availableProviders: [])
        }
        // Installs older than the marker are known by what only the app writes. A state file alone
        // proves nothing: the `wane` CLI creates one too, but never with readings or ledger keys.
        let keys = [OnboardingKeys.disabledProviders, OnboardingKeys.notifyRule, OnboardingKeys.intervalMinutes]
        let state = StateStore(url: paths.stateFile).load()
        let existing = defaults.bool(forKey: OnboardingKeys.completed)
            || keys.contains { defaults.object(forKey: $0) != nil }
            || !state.lastGood.isEmpty || !state.ledger.fired.isEmpty
            || !accounts.extra.isEmpty || !accounts.defaultLabels.isEmpty
            || FileManager.default.fileExists(atPath: paths.accountsFile.path)
        return Self(isSampleMode: false, isExistingInstallation: existing,
                    savedDisabledProviders: defaults.stringArray(forKey: OnboardingKeys.disabledProviders),
                    availableProviders: existing ? [] : paths.availableProviders,
                    newProviders: existing ? newProviders(defaults) : [])
    }
}

extension FirstLaunchSnapshot {
    /// Builds up to 0.3.2 kept no list; Venice was the only opt-in provider they had.
    static func newProviders(_ defaults: UserDefaults) -> Set<Provider> {
        let introduced = defaults.stringArray(forKey: OnboardingKeys.introducedProviders) ?? [Provider.venice.rawValue]
        return Set(Provider.optIn.filter { !introduced.contains($0.rawValue) })
    }
}

/// Startup decision derived from `FirstLaunchSnapshot`.
public struct FirstLaunchPlan: Sendable, Equatable {
    public var needsOnboarding: Bool
    public var initialEnabledSources: Set<SourceID>
    public var detectedProviders: Set<Provider>
}

/// Editable choices held in memory while first-launch setup is open.
public struct OnboardingDraft: Sendable, Equatable {
    /// Detected CLI providers (filesystem lookup only; the rest is always opt-in).
    public private(set) var detectedProviders: Set<Provider>
    /// Providers the user wants enabled when finishing setup.
    public var selectedProviders: Set<Provider>
    /// Providers explicitly toggled by the user so rescan preserves deliberate choices.
    public private(set) var manuallyToggled: Set<Provider>
    /// Opt-in low limit alerts (defaults to off so macOS never prompts before choice).
    public var alertsEnabled: Bool
    /// Launch at login preference applied only on explicit finish.
    public private(set) var launchAtLogin: Bool
    private var launchAtLoginManuallySet: Bool

    public init(detectedProviders: Set<Provider>, launchAtLogin: Bool = false) {
        let detected = detectedProviders.intersection(Set(Provider.gauged))
        self.detectedProviders = detected
        self.selectedProviders = detected
        self.manuallyToggled = []
        self.alertsEnabled = false
        self.launchAtLogin = launchAtLogin
        self.launchAtLoginManuallySet = false
    }

    public var hasDetectedCLIs: Bool { !detectedProviders.isEmpty }

    public mutating func setSelected(_ provider: Provider, _ on: Bool) {
        manuallyToggled.insert(provider)
        if on {
            selectedProviders.insert(provider)
        } else {
            selectedProviders.remove(provider)
        }
    }

    public mutating func setLaunchAtLogin(_ on: Bool) {
        launchAtLoginManuallySet = true
        launchAtLogin = on
    }

    /// Syncs system login-item status on reopen unless the user already chose a value.
    public mutating func syncSystemLaunchAtLogin(_ enabled: Bool) {
        guard !launchAtLoginManuallySet else { return }
        launchAtLogin = enabled
    }

    /// Updates detected CLIs after a rescan while keeping every provider the user manually toggled.
    public mutating func rescan(detectedProviders newDetected: Set<Provider>) {
        let detected = newDetected.intersection(Set(Provider.gauged))
        let added = detected.subtracting(detectedProviders)
        let removed = detectedProviders.subtracting(detected)
        detectedProviders = detected
        for provider in added where !manuallyToggled.contains(provider) {
            selectedProviders.insert(provider)
        }
        for provider in removed where !manuallyToggled.contains(provider) {
            selectedProviders.remove(provider)
        }
    }
}

/// Exact side effects produced when the user explicitly finishes first-launch setup.
public struct OnboardingOutcome: Sendable, Equatable {
    public var enabledSources: Set<SourceID>
    public var disabledRawValues: [String]
    public var enableAlerts: Bool
    public var shouldRequestNotificationPermission: Bool
    public var shouldUpdateLaunchAtLogin: Bool
    public var launchAtLogin: Bool
    public var shouldStartRefresh: Bool
}

public enum OnboardingPolicy {
    public static func evaluate(snapshot: FirstLaunchSnapshot, allSources: [SourceID]) -> FirstLaunchPlan {
        if snapshot.isSampleMode {
            return FirstLaunchPlan(
                needsOnboarding: false,
                initialEnabledSources: Set(allSources),
                detectedProviders: []
            )
        }
        if snapshot.isExistingInstallation {
            let enabled: Set<SourceID>
            if let disabled = snapshot.savedDisabledProviders {
                enabled = Set(allSources).subtracting(disabled.compactMap(SourceID.init(rawValue:)))
            } else {
                enabled = Set(allSources)
            }
            return FirstLaunchPlan(
                needsOnboarding: false,
                initialEnabledSources: enabled.filter { !snapshot.newProviders.contains($0.provider) },
                detectedProviders: []
            )
        }
        let detected = snapshot.availableProviders.intersection(Set(Provider.gauged))
        return FirstLaunchPlan(
            needsOnboarding: true,
            initialEnabledSources: [],
            detectedProviders: detected
        )
    }

    public static func commit(
        draft: OnboardingDraft,
        allSources: [SourceID],
        currentLaunchAtLogin: Bool
    ) -> OnboardingOutcome {
        let enabled = Set(allSources.filter { draft.selectedProviders.contains($0.provider) })
        let disabled = allSources.filter { !enabled.contains($0) }.map(\.rawValue)
        return OnboardingOutcome(
            enabledSources: enabled,
            disabledRawValues: disabled,
            enableAlerts: draft.alertsEnabled,
            shouldRequestNotificationPermission: draft.alertsEnabled && !enabled.isEmpty,
            shouldUpdateLaunchAtLogin: draft.launchAtLogin != currentLaunchAtLogin,
            launchAtLogin: draft.launchAtLogin,
            shouldStartRefresh: !enabled.isEmpty
        )
    }
}

public enum OnboardingStorage {
    public static func persistCompletion(
        outcome: OnboardingOutcome,
        notifyRuleRawValue: String,
        defaults: UserDefaults
    ) {
        defaults.set(outcome.disabledRawValues, forKey: OnboardingKeys.disabledProviders)
        defaults.set(notifyRuleRawValue, forKey: OnboardingKeys.notifyRule)
        markCompleted(defaults: defaults)
    }

    /// For every launch of an existing installation: opt-in providers that came with an update are
    /// saved as off, so only the owner turns them on.
    public static func adopt(defaults: UserDefaults) {
        let new = FirstLaunchSnapshot.newProviders(defaults).map(\.rawValue).sorted()
        if !new.isEmpty {
            let saved = defaults.stringArray(forKey: OnboardingKeys.disabledProviders) ?? []
            defaults.set(saved + new.filter { !saved.contains($0) }, forKey: OnboardingKeys.disabledProviders)
        }
        markCompleted(defaults: defaults)
    }

    /// Also written for an install recognised without the marker, so later launches do not depend
    /// on `state.json` staying readable.
    public static func markCompleted(defaults: UserDefaults) {
        defaults.set(true, forKey: OnboardingKeys.completed)
        defaults.set(Provider.allCases.map(\.rawValue), forKey: OnboardingKeys.introducedProviders)
    }
}
