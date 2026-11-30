import SwiftUI
import WaneCore

/// Colours from the mockup. Colour means attention only; provider colour is a 7 pt dot.
enum Palette {
    static func dot(_ provider: Provider) -> Color {
        switch provider {
        case .claude: Color(red: 0xD9 / 255, green: 0x77 / 255, blue: 0x57 / 255)
        case .codex: Color(red: 0x10 / 255, green: 0xA3 / 255, blue: 0x7F / 255)
        case .gemini: Color(red: 0x7B / 255, green: 0x8C / 255, blue: 0xFF / 255)
        }
    }

    static func level(_ level: Level, _ scheme: ColorScheme) -> Color? {
        switch level {
        case .normal: nil
        case .low: scheme == .dark ? Color(red: 1, green: 0xB3 / 255, blue: 0x40 / 255) : Color(red: 0xC7 / 255, green: 0x78 / 255, blue: 0)
        case .critical: scheme == .dark ? Color(red: 1, green: 0x69 / 255, blue: 0x61 / 255) : Color(red: 0xD7 / 255, green: 0, blue: 0x15 / 255)
        }
    }

    static func error(_ scheme: ColorScheme) -> Color {
        level(.critical, scheme)!
    }
}

struct PopoverView: View {
    @Bindable var model: AppModel
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(spacing: 0) {
            header
            ForEach(Array(visibleProviders.enumerated()), id: \.element) { index, provider in
                if index > 0 { Divider().opacity(0.6) }
                ProviderBlock(model: model, provider: provider)
            }
            if visibleProviders.isEmpty {
                Text("All providers are off. Turn one on in Settings.")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14).padding(.vertical, 12)
            }
            Divider().opacity(0.6)
            footer
        }
        .frame(width: 330)
        .onAppear {
            model.refresh(.popoverOpened)
            model.refreshLaunchAtLogin()
        }
    }

    private var visibleProviders: [Provider] {
        Provider.allCases.filter { model.store.enabled.contains($0) }
    }

    private var header: some View {
        HStack {
            Text("Wane").font(.system(size: 13, weight: .semibold))
            Spacer()
            if let updated = model.updatedAt {
                Text(TextStyle.updated(updated, now: model.now))
                    .font(.system(size: 11.5)).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 6)
    }

    private var footer: some View {
        HStack(spacing: 6) {
            Spacer()
            Button { model.refresh(.manual) } label: {
                Group {
                    if model.store.refreshing.isEmpty {
                        Image(systemName: "arrow.clockwise")
                    } else {
                        ProgressView().controlSize(.mini)
                    }
                }
                .frame(width: 26, height: 24)
            }
            .buttonStyle(.borderless)
            .keyboardShortcut("r")
            .help("Refresh now (⌘R)")

            Menu {
                Toggle("Compact mode", isOn: $model.compact)
                Toggle("Launch at login", isOn: Binding(get: { model.launchAtLogin }, set: { model.setLaunchAtLogin($0) }))
                SettingsLink { Text("Settings…") }.keyboardShortcut(",")
                Divider()
                Button("Quit Wane") { NSApp.terminate(nil) }.keyboardShortcut("q")
            } label: {
                Image(systemName: "gearshape").frame(width: 26, height: 24)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 10).padding(.vertical, 6)
    }
}

struct ProviderBlock: View {
    let model: AppModel
    let provider: Provider
    @Environment(\.colorScheme) private var scheme

    private var state: ProviderState { model.store.states[provider] ?? ProviderState() }
    private var stale: Bool { model.store.isStale(provider, at: model.now) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Circle().fill(Palette.dot(provider)).frame(width: 7, height: 7)
                    .opacity(stale || state.lastGood == nil ? 0.4 : 1)
                    .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
                Text(provider.name).font(.system(size: 13, weight: .semibold))
                    .opacity(stale || state.lastGood == nil ? 0.6 : 1)
                if let plan = state.lastGood?.plan ?? (provider == .gemini ? "Antigravity" : nil) {
                    Text(plan).font(.system(size: 11)).foregroundStyle(.secondary).opacity(0.8)
                }
                Spacer()
                tag
            }
            .padding(.bottom, 7)

            if let reading = state.lastGood {
                ForEach(Array(reading.windows.enumerated()), id: \.offset) { _, window in
                    WindowRow(window: window, now: model.now, stale: stale, compact: model.compact)
                }
                .opacity(stale ? 0.45 : 1)
            }
            if let error = state.error {
                errorLine(error)
            } else if state.lastGood == nil {
                Text(model.store.refreshing.contains(provider) ? "Asking \(provider.cliName)…" : "Waiting for the first reading.")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 14).padding(.top, 9).padding(.bottom, 11)
    }

    @ViewBuilder private var tag: some View {
        if stale, let fetched = state.lastGood?.fetchedAt {
            Text(TextStyle.age(fetched, now: model.now)).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
        } else if let tightest = state.lastGood?.tightest, let color = Palette.level(Level(remaining: tightest.remaining), scheme) {
            Text("Low").font(.system(size: 11, weight: .semibold)).foregroundStyle(color)
        }
    }

    @ViewBuilder private func errorLine(_ error: FetchError) -> some View {
        let message = error.message(for: provider)
        if state.lastGood != nil && !error.pausesProvider {
            Text("\(message.dropLast(message.hasSuffix(".") ? 1 : 0)). Retrying at \(TextStyle(timeZone: .current).time(state.nextAttempt)).")
                .font(.system(size: 11.5)).foregroundStyle(Palette.error(scheme))
                .padding(.top, 6)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            Text(message)
                .font(.system(size: 12))
                .foregroundStyle(error.pausesProvider ? Palette.error(scheme) : .primary)
                .opacity(error.pausesProvider ? 1 : 0.75)
                .padding(.top, state.lastGood == nil ? 0 : 6)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct WindowRow: View {
    let window: WaneCore.Window
    let now: Date
    let stale: Bool
    let compact: Bool
    @Environment(\.colorScheme) private var scheme

    private var level: Level { Level(remaining: window.remaining) }
    /// Evaluated once per row: text, colour and the tick all follow the same verdict.
    private var pace: Pace { Pace.shown(for: window, now: now, stale: stale) }

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 10) {
                Text(TextStyle.label(kind: window.kind, duration: window.duration))
                    .font(.system(size: 11.5)).foregroundStyle(.secondary)
                    .frame(width: 44, alignment: .leading)
                bar
                Text(TextStyle.percent(window.remaining))
                    .font(.system(size: 12.5, weight: .semibold)).monospacedDigit()
                    .foregroundStyle(Palette.level(level, scheme) ?? .primary)
                    .frame(width: 38, alignment: .trailing)
            }
            if !compact {
                let pace = pace
                Text(TextStyle().subline(window, pace: pace, now: now))
                    .font(.system(size: 11)).monospacedDigit()
                    .foregroundStyle(pace.runsOut ? (Palette.level(.low, scheme) ?? .secondary) : .secondary)
                    .opacity(pace.runsOut ? 1 : 0.8)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 54)
            }
        }
        .padding(.vertical, 4)
    }

    private var bar: some View {
        let pace = pace
        return
        GeometryReader { geometry in
            let width = geometry.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(Color.gray.opacity(0.22))
                Capsule().fill(Palette.level(level, scheme) ?? .primary)
                    .frame(width: max(window.remaining > 0 ? 3 : 0, width * window.remaining))
            }
            .frame(height: 5)
            .frame(maxHeight: .infinity)
            .overlay(alignment: .leading) {
                if let even = pace.even {
                    RoundedRectangle(cornerRadius: 1).fill(Color.primary.opacity(0.55))
                        .frame(width: 1.5, height: 11)
                        .offset(x: width * even - 0.75)
                }
            }
        }
        .frame(height: 11)
        .help(TextStyle.tooltip(pace) ?? "")
    }
}
