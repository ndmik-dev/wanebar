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
        VStack(alignment: .leading, spacing: 16) {
            Text("Add account").font(.title2.weight(.semibold))
            Picker("Provider", selection: $provider) {
                ForEach(Accounts.extraProviders, id: \.self) { item in
                    Text(item.name).tag(item)
                }
            }
            .pickerStyle(.segmented).labelsHidden()
            .onChange(of: provider) {
                folder = nil
                problem = nil
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("Account folder").font(.headline)
                Text(instruction).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Image(systemName: "folder").foregroundStyle(.secondary)
                    Text(folder?.lastPathComponent ?? "No folder selected")
                        .lineLimit(1).truncationMode(.middle).privacySensitive()
                        .help(folder?.path ?? "")
                    Spacer()
                    Button("Choose…", action: chooseFolder)
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Label").font(.headline)
                TextField("Work or Personal", text: $label)
                    .textFieldStyle(.roundedBorder)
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
        .padding(22).frame(width: 390)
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
