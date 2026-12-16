import AppKit
import SwiftUI
import WaneCore

/// Settings window (SPEC §6.3).
struct SettingsView: View {
    @Bindable var model: AppModel
    @State private var addError: String?

    var body: some View {
        Form {
            Section("Providers") {
                ForEach(Provider.allCases, id: \.self) { provider in
                    sourceRow(SourceID(provider), title: model.accounts.name(SourceID(provider)))
                    if Accounts.supportsExtra(provider) { accounts(of: provider) }
                }
            }
            Section("Behaviour") {
                Picker("Refresh every", selection: $model.intervalMinutes) {
                    ForEach(AppModel.intervals, id: \.self) { Text("\($0) min").tag($0) }
                }
                Picker("Notify", selection: $model.notifyRule) {
                    ForEach(NotifyRule.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Toggle("Launch at login", isOn: Binding(get: { model.launchAtLogin }, set: { model.setLaunchAtLogin($0) }))
                if let error = model.launchAtLoginError {
                    Text(error).font(.caption).foregroundStyle(.red)
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { model.refreshLaunchAtLogin() }
        .frame(width: 420)
        .frame(minHeight: 400, idealHeight: 580, maxHeight: 720)
    }

    private func sourceRow(_ source: SourceID, title: String) -> some View {
        Toggle(isOn: Binding(get: { model.store.enabled.contains(source) }, set: { model.setEnabled(source, $0) })) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(status(source)).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    /// The default account's label (once there are two), each extra account, and the add button.
    @ViewBuilder private func accounts(of provider: Provider) -> some View {
        let extras = model.accounts.extra.filter { $0.provider == provider }
        if !extras.isEmpty {
            LabeledContent("Default label") {
                LabelField(label: model.accounts.label(SourceID(provider)) ?? "", placeholder: "Label") {
                    model.rename(SourceID(provider), to: $0)
                }
            }
            .padding(.leading, 16)
        }
        ForEach(extras) { account in
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    LabelField(label: account.label, placeholder: "Label") { model.rename(account.source, to: $0) }
                        .frame(width: 140)
                    Spacer()
                    Button("Remove") { model.removeAccount(account.source) }
                        .help("Stop tracking this account. Its folder stays on disk.")
                    Toggle("", isOn: Binding(get: { model.store.enabled.contains(account.source) },
                                             set: { model.setEnabled(account.source, $0) }))
                        .labelsHidden()
                        .accessibilityLabel(model.accounts.name(account.source))
                }
                Text(status(account.source)).font(.caption).foregroundStyle(.secondary)
                Text(account.home).font(.caption.monospaced()).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle).help(account.home)
                    .privacySensitive()
            }
            .padding(.leading, 16)
        }
        VStack(alignment: .leading, spacing: 2) {
            Button("Add \(provider.name) account…") { chooseFolder(provider) }
            Text("Choose the signed-in CODEX_HOME folder for your other account.")
                .font(.caption).foregroundStyle(.secondary)
            if let error = addError ?? model.accountsError {
                Text(error).font(.caption).foregroundStyle(.red)
            }
        }
        .padding(.leading, 16)
    }

    private func chooseFolder(_ provider: Provider) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        // Codex homes are dot folders in the home folder.
        panel.showsHiddenFiles = true
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser
        panel.prompt = "Add"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        addError = model.addAccount(url)
    }

    private func status(_ source: SourceID) -> String {
        let provider = source.provider
        var line = switch provider {
        case .claude: "claude get_usage · no tokens"
        case .codex: "codex app-server · no tokens"
        case .gemini: "agy usage · no tokens"
        case .opencode: "opencode usage limits · no tokens"
        case .venice: "api.venice.ai balance · key in Keychain"
        }
        if let plan = model.store.states[source]?.lastGood?.plan, source.account != nil { line = plan }
        guard model.store.enabled.contains(source) else { return line }
        if model.store.paused.contains(provider) { return "\(line) · paused: turning it off and on resumes it" }
        if let error = model.store.states[source]?.error { return "\(line) · \(error.message(for: provider))" }
        return line
    }
}

/// A label that is saved on Return or when focus leaves; a refused one shows the old label again.
private struct LabelField: View {
    let label: String
    let placeholder: String
    let save: (String) -> Bool
    @State private var text = ""
    @State private var refused = false
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .trailing, spacing: 2) {
            TextField(placeholder, text: $text)
                .labelsHidden()
                .accessibilityLabel("Account label")
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .onSubmit(commit)
                .onChange(of: focused) { _, now in if !now { commit() } }
            if refused {
                Text("Letters, digits and spaces, up to 16, not used by another account.")
                    .font(.caption2).foregroundStyle(.red)
            }
        }
        .onAppear { text = label }
        .onChange(of: label) { _, new in text = new }
    }

    private func commit() {
        guard text != label else { refused = false; return }
        refused = !save(text)
        if refused { text = label }
    }
}
