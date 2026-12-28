import AppKit
import SwiftUI
import WaneCore

/// The Anthropic API credit (SPEC §6.3): its amount and renewal day, and the one-time sign-in.
struct CreditView: View {
    let model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var usd: Double?
    @State private var day: Int
    @State private var copied = false
    @State private var problem: String?

    init(model: AppModel) {
        self.model = model
        _usd = State(initialValue: model.credit?.usd ?? 100)
        _day = State(initialValue: model.credit?.day ?? 1)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Anthropic API credit").font(.title2.weight(.semibold))
                Text("Estimates use cost reports that can lag by hours.").foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Monthly credit").font(.headline).accessibilityAddTraits(.isHeader)
                    Spacer()
                    Link("View billing…", destination: URL(string: "https://platform.claude.com/spending/billing")!).font(.callout)
                }
                .padding(.horizontal, 4)
                VStack(spacing: 0) {
                    HStack {
                        Text("Amount")
                        Spacer()
                        TextField("Monthly credit in US dollars", value: $usd, format: .currency(code: "USD"))
                            .labelsHidden().textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing).frame(width: 96)
                    }
                    .padding(.horizontal, 14).frame(height: 44)
                    Divider().padding(.leading, 14)
                    HStack {
                        Text("Renewal day")
                        Spacer()
                        Picker("Renews on day", selection: $day) {
                            ForEach(1...31, id: \.self) { Text("\($0)").tag($0) }
                        }
                        .labelsHidden().fixedSize()
                    }
                    .padding(.horizontal, 14).frame(height: 44)
                }
                .settingsPanel()
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("Connection").font(.headline).padding(.leading, 4).accessibilityAddTraits(.isHeader)
                VStack(spacing: 0) {
                    step(1, "Check your organization", "Use the one with your credit.") {
                        Button("Open Console…") { NSWorkspace.shared.open(AnthropicProvider.organizationPage) }
                    }
                    Divider().padding(.leading, 42)
                    step(2, "Install the Anthropic CLI", "WaneBar uses ant to read costs.") {
                        Button("Get ant…") {
                            NSWorkspace.shared.open(URL(string: "https://platform.claude.com/docs/en/cli-sdks-libraries/cli/quickstart")!)
                        }
                    }
                    Divider().padding(.leading, 42)
                    step(3, "Sign in from Terminal", "Sign in as an organization admin.") {
                        Button(copied ? "Copied" : "Copy command") {
                            NSPasteboard.general.clearContents()
                            copied = NSPasteboard.general.setString(AnthropicProvider.signInCommand, forType: .string)
                        }
                    }
                    DisclosureGroup("Sign-in command") {
                        Text(AnthropicProvider.signInCommand)
                            .font(.callout.monospaced()).textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 4)
                    }
                    .font(.callout)
                    .padding(.leading, 42).padding(.trailing, 14).padding(.bottom, 12)
                }
                .settingsPanel()
            }
            if let problem {
                Text(problem).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    problem = model.saveCredit(usd: usd ?? 0, day: day)
                    if problem == nil { dismiss() }
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20).frame(width: 440)
        .onChange(of: usd) { problem = nil }
    }

    private func step(_ number: Int, _ title: String, _ note: String, @ViewBuilder action: () -> some View) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "\(number).circle.fill").font(.system(size: 17)).foregroundStyle(.secondary)
                .frame(width: 18).accessibilityLabel("Step \(number)")
            VStack(alignment: .leading, spacing: 2) {
                Text(title).fontWeight(.medium)
                Text(note).font(.callout).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            action().controlSize(.small)
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
    }
}
