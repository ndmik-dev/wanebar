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
                .background(SampleKeys(model: model))
        } label: {
            let bar = model.menuBar
            Image(nsImage: GaugeGlyph.image(bar.bars))
                .accessibilityLabel(bar.accessibilityLabel)
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView(model: model)
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    static let model = AppModel(sample: ProcessInfo.processInfo.environment["WANE_SAMPLE"] == "1")

    private var termination: DispatchSourceSignal?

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
        Self.model.start()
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

/// ⌘1…⌘4 switch the sample scene; present only with `WANE_SAMPLE=1`.
private struct SampleKeys: View {
    let model: AppModel

    var body: some View {
        if model.sample {
            ZStack {
                ForEach(SampleData.Scene.allCases, id: \.rawValue) { scene in
                    Button("") { SampleData.apply(scene, to: model.store) }
                        .keyboardShortcut(KeyEquivalent(Character(String(scene.rawValue))))
                }
            }
            .opacity(0)
            .allowsHitTesting(false)
        }
    }
}
