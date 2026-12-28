import AppKit
import SwiftUI
import WaneCore

struct OnboardingView: View {
    @Bindable var model: AppModel
    private var draft: OnboardingDraft { model.onboardingDraft }

    private var providers: [Provider] { draft.hasDetectedCLIs ? Provider.allCases : Provider.optIn }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable().frame(width: 56, height: 56).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Welcome to WaneBar").font(.title2.weight(.semibold))
                    Text("Choose which limits and balances to track.").foregroundStyle(.secondary)
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Providers").font(.headline).accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button { model.rescanOnboardingProviders() } label: {
                        Label("Check again", systemImage: "arrow.clockwise")
                    }
                    .font(.callout).buttonStyle(.borderless)
                    .help("Look for newly installed CLIs")
                }
                .padding(.horizontal, 4)
                VStack(spacing: 0) {
                    ForEach(providers, id: \.self) { provider in
                        if provider != providers.first { Divider().padding(.leading, 32) }
                        providerRow(provider)
                    }
                }
                .settingsPanel()
                if !draft.hasDetectedCLIs {
                    Text("No CLIs found. Install and sign in to Claude Code, Codex, Antigravity or OpenCode, then click Check again.")
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 4)
                }
            }

            VStack(spacing: 0) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Low limit alerts").fontWeight(.medium)
                        Text("At 20% and 5% remaining, then on reset.").font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Toggle("Low limit alerts", isOn: $model.onboardingDraft.alertsEnabled)
                        .labelsHidden().toggleStyle(.switch).controlSize(.small)
                }
                .padding(.horizontal, 14).padding(.vertical, 10)
                Divider().padding(.leading, 14)
                HStack {
                    Text("Launch at login").fontWeight(.medium)
                    Spacer()
                    Toggle("Launch at login", isOn: Binding(
                        get: { draft.launchAtLogin },
                        set: { model.onboardingDraft.setLaunchAtLogin($0) }
                    ))
                    .labelsHidden().toggleStyle(.switch).controlSize(.small)
                }
                .padding(.horizontal, 14).padding(.vertical, 10)
            }
            .settingsPanel()

            HStack {
                Button("Not now") { model.dismissOnboarding() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button(draft.selectedProviders.isEmpty ? "Finish without providers" : "Start WaneBar") {
                    model.completeOnboarding()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22).frame(width: 440)
    }

    private func providerRow(_ provider: Provider) -> some View {
        let available = draft.detectedProviders.contains(provider) || Provider.optIn.contains(provider)
        let label = switch provider {
        case .claude: "Claude Code"
        case .opencode: "OpenCode Go"
        default: provider.name
        }
        let note: String? = switch provider {
        case .gemini: "Antigravity"
        case .anthropic: "Set up in Settings"
        case .krea: "Connect in Settings"
        case .venice: "Requires a Keychain API key"
        default: nil
        }
        return HStack(spacing: 10) {
            Circle().fill(Palette.dot(provider)).frame(width: 8, height: 8)
                .opacity(available ? 1 : 0.35).accessibilityHidden(true)
            Text(label).fontWeight(.medium)
            if let note {
                Text(note).font(.callout).foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            if available || draft.selectedProviders.contains(provider) {
                Toggle(label, isOn: Binding(
                    get: { draft.selectedProviders.contains(provider) },
                    set: { model.onboardingDraft.setSelected(provider, $0) }
                ))
                .labelsHidden().toggleStyle(.switch).controlSize(.small)
            } else {
                Text("CLI not found").font(.callout).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 14).frame(minHeight: 40)
    }
}

extension View {
    func settingsPanel() -> some View {
        background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.quaternary, lineWidth: 0.5))
    }
}

/// Manages the native macOS window for first-launch setup so it opens reliably in an LSUIElement
/// menu bar app on macOS 14+ without SwiftUI Window scene auto-launch or restoration surprises.
@MainActor
final class OnboardingWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?

    func show(model: AppModel) {
        if let existing = window {
            NSApp.activate(ignoringOtherApps: true)
            existing.makeKeyAndOrderFront(nil)
            return
        }
        let controller = NSHostingController(rootView: OnboardingView(model: model).environment(\.locale, Locale(identifier: "en_US")))
        controller.sizingOptions = [.preferredContentSize, .intrinsicContentSize]

        let window = NSWindow(contentViewController: controller)
        window.title = "WaneBar Setup"
        window.titleVisibility = .hidden
        window.styleMask = [.titled, .closable]
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.isRestorable = false
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()

        self.window = window
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func close() {
        window?.close()
    }

    func windowWillClose(_ notification: Notification) {
        window = nil
    }
}
