import ServiceManagement
import SwiftUI
import UserNotifications

// Task 1 spike: checks the platform pieces in the installed, ad-hoc signed app.
@main
struct WaneApp: App {
    @State private var bars: [GaugeGlyph.Bar] = [.init(level: 1), .init(level: 0.5), .init(level: 0)]

    init() {
        if let dir = ProcessInfo.processInfo.environment["WANE_GLYPH_DUMP"] {
            let sets: [String: [GaugeGlyph.Bar]] = [
                "full-half-empty": [.init(level: 1), .init(level: 0.5), .init(level: 0)],
                "low-stale-none": [.init(level: 0.18), .init(level: 0.6, stale: true), .init(level: nil)],
            ]
            for (name, bars) in sets {
                for scale in [1, 2] {
                    let image = GaugeGlyph.image(bars)
                    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 18 * scale * 8, pixelsHigh: 16 * scale * 8,
                                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
                    // Draw at the real pixel scale, then upscale with no smoothing so pixels stay visible.
                    let small = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 18 * scale, pixelsHigh: 16 * scale,
                                                 bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                 colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
                    NSGraphicsContext.saveGraphicsState()
                    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: small)
                    NSColor.black.setFill(); NSRect(x: 0, y: 0, width: 18 * scale, height: 16 * scale).fill()
                    let white = image.copy() as! NSImage
                    white.isTemplate = false
                    white.lockFocus(); NSColor.white.set(); NSRect(origin: .zero, size: white.size).fill(using: .sourceAtop); white.unlockFocus()
                    white.draw(in: NSRect(x: 0, y: 0, width: 18 * scale, height: 16 * scale))
                    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
                    NSGraphicsContext.current?.imageInterpolation = .none
                    small.draw(in: NSRect(x: 0, y: 0, width: 18 * scale * 8, height: 16 * scale * 8))
                    NSGraphicsContext.restoreGraphicsState()
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(dir)/\(name)@\(scale)x.png"))
                }
            }
            exit(0)
        }
    }

    var body: some Scene {
        MenuBarExtra {
            SpikeView(bars: $bars)
        } label: {
            Image(nsImage: GaugeGlyph.image(bars))
            Text("18%")
        }
        .menuBarExtraStyle(.window)

        Settings {
            Text("Settings window").padding(40)
        }
    }
}

struct SpikeView: View {
    @Binding var bars: [GaugeGlyph.Bar]
    @State private var log: [String] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Wane spike").font(.headline)
            Button("Glyph: 100 / 50 / 0") { bars = [.init(level: 1), .init(level: 0.5), .init(level: 0)] }
            Button("Glyph: 18 / stale 60 / none") { bars = [.init(level: 0.18), .init(level: 0.6, stale: true), .init(level: nil)] }
            Button("Register login item") { registerLogin() }
            Button("Send test notification") { notify() }
            SettingsLink { Text("Settings…") }
            Button("Quit Wane") { NSApp.terminate(nil) }.keyboardShortcut("q")
            Divider()
            ForEach(log, id: \.self) { Text($0).font(.caption).textSelection(.enabled) }
        }
        .padding(14)
        .frame(width: 330, alignment: .leading)
        .onAppear { log.append("login item: \(SMAppService.mainApp.status.label)") }
    }

    private func registerLogin() {
        do { try SMAppService.mainApp.register() } catch { log.append("register error: \(error.localizedDescription)") }
        log.append("login item: \(SMAppService.mainApp.status.label)")
    }

    private func notify() {
        Task { @MainActor in
            let center = UNUserNotificationCenter.current()
            do {
                let granted = try await center.requestAuthorization(options: [.alert, .sound])
                let content = UNMutableNotificationContent()
                content.title = "Gemini weekly at 18%"
                content.body = "Resets Thursday."
                try await center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
                log.append("notification: granted \(granted), added")
            } catch {
                log.append("notification error: \(error.localizedDescription)")
            }
        }
    }
}

extension SMAppService.Status {
    var label: String {
        switch self {
        case .enabled: "enabled"
        case .notRegistered: "not registered"
        case .requiresApproval: "requires approval"
        case .notFound: "not found"
        @unknown default: "unknown"
        }
    }
}
