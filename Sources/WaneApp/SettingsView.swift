import SwiftUI
import WaneCore

/// Settings window (SPEC §6.3).
struct SettingsView: View {
    @Bindable var model: AppModel

    var body: some View {
        Form {
            Section("Providers") {
                ForEach(Provider.allCases, id: \.self) { provider in
                    Toggle(isOn: Binding(get: { model.store.enabled.contains(provider) },
                                         set: { model.setEnabled(provider, $0) })) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(provider.name)
                            Text(status(provider)).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            Section("Behaviour") {
                Picker("Refresh every", selection: $model.intervalMinutes) {
                    ForEach(AppModel.intervals, id: \.self) { Text("\($0) min").tag($0) }
                }
                Picker("Show number in menu bar", selection: $model.numberRule) {
                    ForEach(NumberRule.allCases, id: \.self) { Text($0.title).tag($0) }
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
        .fixedSize(horizontal: false, vertical: true)
    }

    private func status(_ provider: Provider) -> String {
        let source = switch provider {
        case .claude: "claude get_usage · no tokens"
        case .codex: "codex app-server · no tokens"
        case .gemini: "agy /usage · T3 profile" + (GeminiProvider().locate().map { " \($0.profile.lastPathComponent.prefix(8))" } ?? "")
        }
        guard model.store.enabled.contains(provider) else { return source }
        if model.store.paused.contains(provider) { return "\(source) · paused: turning it off and on resumes it" }
        if let error = model.store.states[provider]?.error { return "\(source) · \(error.message(for: provider))" }
        return source
    }
}
