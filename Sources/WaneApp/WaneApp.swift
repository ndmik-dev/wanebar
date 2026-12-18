import AppKit
import SwiftUI
import WaneCore

@main
struct WaneApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = AppDelegate.model

    var body: some Scene {
        MenuBarExtra {
            PopoverView(model: model)
                .environment(\.locale, Locale(identifier: "en_US"))
                .background(SampleKeys(model: model))
        } label: {
            let bar = model.menuBar
            Image(nsImage: GaugeGlyph.image(bar.bars))
                .accessibilityLabel(bar.accessibilityLabel)
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView(model: model)
                .environment(\.locale, Locale(identifier: "en_US"))
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    static let model = AppModel(sample: ProcessInfo.processInfo.environment["WANE_SAMPLE"] == "1")

    private var termination: DispatchSourceSignal?
    private let onboardingWindow = OnboardingWindowController()

    func applicationDidFinishLaunching(_ notification: Notification) {
        RenderSamples.runIfAsked(Self.model)
        // `kill` and `pkill` (bundle.sh --install) quit like the menu does, so running CLIs are stopped too.
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        // Through the run loop, not this main-queue block: inside it the reply task of
        // applicationShouldTerminate could never start, and the app would hang.
        source.setEventHandler { RunLoop.main.perform { MainActor.assumeIsolated { NSApp.terminate(nil) } } }
        source.resume()
        termination = source

        Self.model.onOpenOnboarding = { [weak self] in
            self?.onboardingWindow.show(model: Self.model)
        }
        Self.model.onCloseOnboarding = { [weak self] in
            self?.onboardingWindow.close()
        }

        if Self.model.needsOnboarding {
            Self.model.openOnboarding()
        } else {
            Self.model.start()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if Self.model.needsOnboarding && !flag {
            Self.model.openOnboarding()
            return false
        }
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    /// Stops any running CLI before the app exits (SPEC §1.3). Always through `terminateAll`, which
    /// also closes the registry and catches a launch that has not registered yet.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        Task {
            await ChildRegistry.shared.terminateAll()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

/// ⌘1…⌘5 switch the sample scene; present only with `WANE_SAMPLE=1`.
private struct SampleKeys: View {
    let model: AppModel

    var body: some View {
        if model.sample {
            ZStack {
                ForEach(SampleData.Scene.allCases, id: \.rawValue) { scene in
                    Button("") { SampleData.apply(scene, to: model) }
                        .keyboardShortcut(KeyEquivalent(Character(String(scene.rawValue))))
                }
            }
            .opacity(0)
            .allowsHitTesting(false)
        }
    }
}
