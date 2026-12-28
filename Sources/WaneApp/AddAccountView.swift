import AppKit
import SwiftUI
import WaneCore

struct AddAccountView: View {
    let model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var provider = Provider.codex
    @State private var folder: URL?
    @State private var label = ""
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Add account").font(.title2.weight(.semibold))
                Text("Track another login without switching accounts.").foregroundStyle(.secondary)
            }
            HStack {
                Text("Provider")
                Spacer()
                Picker("Provider", selection: $provider) {
                    ForEach(Accounts.extraProviders, id: \.self) { item in
                        Text(item.name).tag(item)
                    }
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
            }
            .padding(.horizontal, 14).frame(height: 44).settingsPanel()
            .onChange(of: provider) {
                folder = nil
                problem = nil
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("Account folder").font(.headline).accessibilityAddTraits(.isHeader).padding(.leading, 4)
                HStack {
                    Image(systemName: "folder").foregroundStyle(.secondary).accessibilityHidden(true)
                    Text(folder?.lastPathComponent ?? "No folder selected")
                        .lineLimit(1).truncationMode(.middle).privacySensitive()
                        .help(folder?.path ?? "")
                    Spacer()
                    Button("Choose…", action: chooseFolder).controlSize(.small)
                        .accessibilityLabel("Choose account folder")
                }
                .padding(.horizontal, 14).frame(height: 44).settingsPanel()
                Text(instruction).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 4)
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("Account label").font(.headline).accessibilityAddTraits(.isHeader).padding(.leading, 4)
                TextField("Work or Personal", text: $label)
                    .textFieldStyle(.roundedBorder).accessibilityLabel("Account label")
                    .onChange(of: label) { problem = nil }
            }
            if let problem {
                Text(problem).font(.callout).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Add account") {
                    guard let folder else { return }
                    problem = model.addAccount(provider, folder: folder, label: label)
                    if problem == nil { dismiss() }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(folder == nil || label.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20).frame(width: 440)
    }

    private var instruction: String {
        if provider == .opencode {
            return "Choose the XDG_DATA_HOME folder containing opencode/opencode.db for your other login."
        }
        let variable = Accounts.homeVariable(provider) ?? "profile"
        return "Select the \(variable) folder for your other login."
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.showsHiddenFiles = true
        panel.directoryURL = folder ?? FileManager.default.homeDirectoryForCurrentUser
        panel.message = instruction
        panel.prompt = "Choose"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        folder = url
        problem = nil
    }
}
