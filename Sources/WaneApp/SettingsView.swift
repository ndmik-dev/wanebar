import AppKit
import SwiftUI
import WaneCore

struct SettingsView: View {
    @Bindable var model: AppModel
    @State private var adding = false
    @State private var editing: SourceID?
    @State private var removing: Account?
    @State private var draft = ""
    @State private var labelError: String?
    @State private var settingCredit = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                group("Providers") {
                    ForEach(model.accounts.sources, id: \.self) { source in
                        if source != .claude { Divider().padding(.leading, 34) }
                        sourceRow(source)
                        if source == .krea, model.store.enabled.contains(source) {
                            renewalRow
                        }
                    }
                    Divider().padding(.leading, 34)
                    Button { adding = true } label: {
                        Label("Add account…", systemImage: "plus")
                    }
                    .buttonStyle(.link)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12).padding(.vertical, 10)
                    if let problem = model.accountsError {
                        Text(problem).font(.callout).foregroundStyle(.red).padding(12)
                    }
                }
                group("General") {
                    HStack {
                        Text("Refresh every")
                        Spacer()
                        Picker("Refresh every", selection: $model.intervalMinutes) {
                            ForEach(AppModel.intervals, id: \.self) { Text("\($0) min").tag($0) }
                        }
                        .labelsHidden().pickerStyle(.segmented).fixedSize()
                    }
                    .padding(.horizontal, 14).frame(height: 44)
                    Divider().padding(.leading, 14)
                    HStack {
                        Text("Low limit alerts")
                        Spacer()
                        Picker("Low limit alerts", selection: $model.notifyRule) {
                            ForEach(NotifyRule.allCases, id: \.self) { Text($0.title).tag($0) }
                        }
                        .labelsHidden().fixedSize()
                    }
                    .padding(.horizontal, 14).frame(height: 44)
                    if model.showNotificationWarning {
                        HStack(spacing: 6) {
                            Image(systemName: "bell.slash").accessibilityHidden(true)
                            Text("Notifications are off in macOS.")
                            Spacer()
                            Link("System Settings…", destination: URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=dev.ndmik.wane")!)
                        }
                        .font(.callout)
                        .padding(.horizontal, 14).padding(.bottom, 12)
                    }
                    Divider().padding(.leading, 14)
                    HStack {
                        Text("Launch at login")
                        Spacer()
                        Toggle("Launch at login", isOn: Binding(get: { model.launchAtLogin }, set: { model.setLaunchAtLogin($0) }))
                            .labelsHidden().toggleStyle(.switch).controlSize(.small).disabled(model.sample)
                    }
                    .padding(.horizontal, 14).frame(height: 44)
                    if let error = model.launchAtLoginError {
                        Text(error).font(.callout).foregroundStyle(.secondary).padding(12)
                    }
                }
            }
            .padding(20)
        }
        .frame(width: 440)
        .frame(minHeight: 360, idealHeight: 640, maxHeight: 760)
        .disabled(model.needsOnboarding)
        .onAppear { model.refreshLaunchAtLogin() }
        .overlay {
            if model.needsOnboarding {
                Button("Continue setup…") { model.openOnboarding() }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(nsColor: .windowBackgroundColor))
            }
        }
        .task {
            guard !model.sample else { return }
            await model.notifier.refreshPermission()
            for await _ in NotificationCenter.default.notifications(named: NSApplication.didBecomeActiveNotification) {
                await model.notifier.refreshPermission()
            }
        }
        .sheet(isPresented: $adding) { AddAccountView(model: model) }
        .sheet(isPresented: $settingCredit) { CreditView(model: model) }
        .alert("Stop tracking this account?", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }
        ), presenting: removing) { account in
            Button("Remove", role: .destructive) { model.removeAccount(account.source) }
            Button("Cancel", role: .cancel) {}
        } message: { account in
            Text("\(account.provider.name) \(account.label) will disappear from WaneBar. Your login and folder will stay on this Mac.")
        }
    }

    private func group<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline).padding(.leading, 4).accessibilityAddTraits(.isHeader)
            VStack(spacing: 0, content: content).settingsPanel()
        }
    }

    private var renewalRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Monthly renewal day").font(.callout).foregroundStyle(.secondary)
                Spacer()
                Picker("Krea renewal day", selection: Binding(
                    get: { model.kreaRenewal?.day ?? 0 },
                    set: { model.setKreaRenewal(MonthlyRenewal(day: $0)) }
                )) {
                    Text("Not set").tag(0)
                    Divider()
                    ForEach(1...31, id: \.self) { Text("\($0)").tag($0) }
                }
                .labelsHidden().controlSize(.small).frame(width: 92)
                .help("Set the monthly refill day to estimate the reset date and enable pace and low alerts.")
            }
            if let error = model.renewalError {
                Text(error).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.leading, 34).padding(.trailing, 14).padding(.bottom, 10)
    }

    private func sourceRow(_ source: SourceID) -> some View {
        let name = model.accounts.name(source)
        let state = model.store.states[source]
        let enabled = model.store.enabled.contains(source)
        let account = model.accounts.account(source)
        let plan = state?.lastGood?.plan
        return HStack(spacing: 12) {
            Circle().fill(Palette.dot(source.provider)).frame(width: 8, height: 8)
                .opacity(enabled ? 1 : 0.35).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 7) {
                    Text(name).fontWeight(.medium).lineLimit(1).layoutPriority(1)
                    if enabled, let plan {
                        Text(plan).foregroundStyle(.secondary).font(.callout).lineLimit(1)
                    }
                }
                if enabled, source == .anthropic, state?.error == nil, let credit = model.credit {
                    Text("\(TextStyle.money(credit.usd)) monthly · day \(credit.day)")
                        .font(.callout).monospacedDigit().foregroundStyle(.secondary)
                }
                if enabled, let error = state?.error {
                    Text(message(error, source.provider)).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if source == .krea, let note = model.connectingKrea ? "Continue in your browser." : model.kreaError {
                    Text(note).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            signIn(source, connected: enabled && (state?.lastGood != nil || state?.error != nil) && state?.error != .signedOut)
            if model.accounts.sources(of: source.provider).count > 1 {
                Button {
                    draft = model.accounts.label(source) ?? ""
                    labelError = nil
                    editing = source
                } label: {
                    Image(systemName: "pencil").frame(width: 22, height: 22).contentShape(Rectangle())
                }
                .buttonStyle(.plain).foregroundStyle(.secondary)
                .accessibilityLabel("Edit \(name)").help("Edit account")
                .popover(isPresented: Binding(get: { editing == source }, set: { if !$0 { editing = nil } })) {
                    editor(source, account: account)
                }
            }
            if enabled && model.store.paused.contains(source.provider) {
                Button("Resume") { model.resume(source.provider) }.controlSize(.small)
            }
            Toggle(name, isOn: Binding(get: { model.store.enabled.contains(source) }, set: { model.setEnabled(source, $0) }))
                .labelsHidden().toggleStyle(.switch).controlSize(.small)
        }
        .padding(.horizontal, 14).padding(.vertical, 9).frame(minHeight: 42)
    }

    /// The popover's messages send the owner here; here they name what is missing instead.
    private func message(_ error: FetchError, _ provider: Provider) -> String {
        switch (provider, error) {
        case (.krea, .signedOut): "Not connected."
        case (.anthropic, .signedOut): "Signed out. Edit to reconnect."
        case (.anthropic, .notConfigured): "Monthly credit not set."
        default: error.message(for: provider)
        }
    }

    /// The opt-in providers that need more than a switch: Krea's browser sign-in and the API credit.
    @ViewBuilder private func signIn(_ source: SourceID, connected: Bool) -> some View {
        switch source {
        case .krea where model.connectingKrea:
            Button("Cancel") { model.cancelKrea() }.controlSize(.small)
        case .krea where connected:
            Button("Disconnect") { model.disconnectKrea() }.controlSize(.small)
        case .krea:
            Button("Connect…") { model.connectKrea() }.controlSize(.small)
        case .anthropic:
            Button(model.credit == nil ? "Set up…" : "Edit…") { settingCredit = true }
                .controlSize(.small)
                .accessibilityLabel(model.credit == nil ? "Set up Anthropic API credit" : "Edit Anthropic API credit")
        default:
            EmptyView()
        }
    }

    private func editor(_ source: SourceID, account: Account?) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(account == nil ? "Default \(source.provider.name) account" : "\(source.provider.name) account").font(.headline)
            TextField("Account label", text: $draft).textFieldStyle(.roundedBorder)
                .accessibilityLabel("Account label")
                .onChange(of: draft) { labelError = nil }
                .onSubmit { save(source) }
            Text(account?.home ?? defaultFolder(source.provider)).font(.caption.monospaced()).foregroundStyle(.secondary)
                .privacySensitive().textSelection(.enabled).lineLimit(3).truncationMode(.middle)
            if let labelError { Text(labelError).font(.callout).foregroundStyle(.red) }
            HStack {
                if let account {
                    Button("Remove…", role: .destructive) { editing = nil; removing = account }
                }
                Spacer()
                Button("Cancel") { editing = nil }.keyboardShortcut(.cancelAction)
                Button("Save") { save(source) }.keyboardShortcut(.defaultAction)
                    .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(16).frame(width: 300)
    }

    private func save(_ source: SourceID) {
        if model.rename(source, to: draft) {
            editing = nil
        } else {
            labelError = model.accountsError ?? "Use a unique label with up to 16 letters, digits or spaces."
        }
    }

    private func defaultFolder(_ provider: Provider) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser
        guard let url = Accounts.defaultHome(provider, userHome: home) else { return "Default folder" }
        return (url.path as NSString).abbreviatingWithTildeInPath
    }
}
