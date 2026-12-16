import AppKit
import SwiftUI
import WaneCore

struct SettingsView: View {
    @Bindable var model: AppModel
    @State private var addError: String?
    @State private var editing: SourceID?
    @State private var removing: Account?
    @State private var draft = ""
    @State private var labelError: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                group("Providers") {
                    ForEach(model.accounts.sources, id: \.self) { source in
                        if source != .claude { Divider().padding(.leading, 34) }
                        sourceRow(source)
                    }
                    Divider().padding(.leading, 34)
                    Button(action: chooseFolder) {
                        Label("Add Codex account…", systemImage: "plus")
                    }
                    .buttonStyle(.link)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12).padding(.vertical, 10)
                    if let problem = addError ?? model.accountsError {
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
        .frame(minHeight: 360, idealHeight: 565, maxHeight: 760)
        .onAppear { model.refreshLaunchAtLogin() }
        .task {
            guard !model.sample else { return }
            await model.notifier.refreshPermission()
            for await _ in NotificationCenter.default.notifications(named: NSApplication.didBecomeActiveNotification) {
                await model.notifier.refreshPermission()
            }
        }
        .alert("Stop tracking this account?", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }
        ), presenting: removing) { account in
            Button("Remove", role: .destructive) { model.removeAccount(account.source) }
            Button("Cancel", role: .cancel) {}
        } message: { account in
            Text("Codex \(account.label) will disappear from WaneBar. Your login and folder will stay on this Mac.")
        }
    }

    private func group<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline).padding(.leading, 4).accessibilityAddTraits(.isHeader)
            VStack(spacing: 0, content: content)
                .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.quaternary, lineWidth: 0.5))
        }
    }

    private func sourceRow(_ source: SourceID) -> some View {
        let name = model.accounts.name(source)
        let state = model.store.states[source]
        let enabled = model.store.enabled.contains(source)
        let account = model.accounts.account(source)
        let plan = state?.lastGood?.plan
        return HStack(spacing: 12) {
            Circle().fill(Palette.dot(source.provider)).frame(width: 8, height: 8)
                .opacity(enabled ? 1 : 0.35)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 7) {
                    Text(name).fontWeight(.medium).lineLimit(1).layoutPriority(1)
                    if enabled, let plan {
                        Text(plan).foregroundStyle(.secondary).font(.callout).lineLimit(1)
                    }
                }
                if enabled, let error = state?.error {
                    Text(error.message(for: source.provider)).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            if source.provider == .codex && !model.accounts.extra.isEmpty {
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
                Button("Resume") {
                    model.store.resume(source.provider)
                    model.refresh(.manual)
                }.controlSize(.small)
            }
            Toggle(name, isOn: Binding(get: { model.store.enabled.contains(source) }, set: { model.setEnabled(source, $0) }))
                .labelsHidden().toggleStyle(.switch).controlSize(.small)
        }
        .padding(.horizontal, 14).padding(.vertical, 9).frame(minHeight: 42)
    }

    private func editor(_ source: SourceID, account: Account?) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(account == nil ? "Default Codex account" : "Codex account").font(.headline)
            TextField("Account label", text: $draft).textFieldStyle(.roundedBorder)
                .onSubmit { save(source) }
            Text(account?.home ?? "~/.codex").font(.caption.monospaced()).foregroundStyle(.secondary)
                .privacySensitive().textSelection(.enabled)
            if let labelError { Text(labelError).font(.callout).foregroundStyle(.red) }
            HStack {
                if let account {
                    Button("Remove…", role: .destructive) { editing = nil; removing = account }
                }
                Spacer()
                Button("Cancel") { editing = nil }.keyboardShortcut(.cancelAction)
                Button("Save") { save(source) }.keyboardShortcut(.defaultAction)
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

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.showsHiddenFiles = true
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser
        panel.message = "Choose the CODEX_HOME folder for your other signed-in account."
        panel.prompt = "Add"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        addError = model.addAccount(url)
    }
}
