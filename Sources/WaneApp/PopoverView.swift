import SwiftUI
import WaneCore

/// Colours from the mockup. Colour means attention only; provider colour is a 7 pt dot.
enum Palette {
    static func dot(_ provider: Provider) -> Color {
        switch provider {
        case .claude: Color(red: 0xD9 / 255, green: 0x77 / 255, blue: 0x57 / 255)
        case .codex: Color(red: 0x10 / 255, green: 0xA3 / 255, blue: 0x7F / 255)
        case .gemini: Color(red: 0x7B / 255, green: 0x8C / 255, blue: 0xFF / 255)
        case .opencode: Color(red: 0x32 / 255, green: 0xAD / 255, blue: 0xE6 / 255)
        case .venice: Color(red: 0x8E / 255, green: 0x8E / 255, blue: 0x93 / 255)
        }
    }

    static func level(_ level: Level, _ scheme: ColorScheme) -> Color? {
        switch level {
        case .normal: nil
        case .low: scheme == .dark ? Color(red: 1, green: 0xB3 / 255, blue: 0x40 / 255) : Color(red: 0xC7 / 255, green: 0x78 / 255, blue: 0)
        case .critical: scheme == .dark ? Color(red: 1, green: 0x69 / 255, blue: 0x61 / 255) : Color(red: 0xD7 / 255, green: 0, blue: 0x15 / 255)
        }
    }

    /// Text in the low colour: a darker amber on light backgrounds for contrast.
    static func levelText(_ level: Level, _ scheme: ColorScheme) -> Color? {
        level == .low && scheme == .light ? Color(red: 0xA8 / 255, green: 0x5B / 255, blue: 0) : self.level(level, scheme)
    }

    static func error(_ scheme: ColorScheme) -> Color {
        level(.critical, scheme)!
    }
}

struct PopoverView: View {
    @Bindable var model: AppModel
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            header
            VStack(spacing: 6) {
                ForEach(visibleProviders, id: \.self) { provider in
                    ProviderBlock(model: model, provider: provider)
                }
                if visibleProviders.isEmpty {
                    Text("All providers are off. Turn one on in Settings.")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 11).padding(.vertical, 10)
                }
            }
            .padding(.horizontal, 10)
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
            Text("Wane").font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
            Spacer()
            if let updated = model.updatedAt {
                Text(TextStyle.updated(updated, now: model.now))
                    .font(.system(size: 11)).foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 14).padding(.top, 10).padding(.bottom, 7)
    }

    private var refreshing: Bool { !model.store.refreshing.isEmpty }

    private var footer: some View {
        HStack(spacing: 6) {
            Spacer()
            Button { model.refresh(.manual) } label: {
                Image(systemName: "arrow.clockwise")
                    .rotationEffect(.degrees(refreshing && !reduceMotion ? 360 : 0))
                    .animation(refreshing && !reduceMotion ? .linear(duration: 1).repeatForever(autoreverses: false) : .default,
                               value: refreshing)
                    .opacity(refreshing && reduceMotion ? 0.45 : 1)
                    .frame(width: 26, height: 24)
            }
            .buttonStyle(.borderless)
            .keyboardShortcut("r")
            .help(refreshing ? "Refreshing…" : "Refresh now (⌘R)")

            Menu {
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

    private static let fallbackPlan: [Provider: String] = [.gemini: "Antigravity", .opencode: "Go"]

    private var state: ProviderState { model.store.states[provider] ?? ProviderState() }
    private var stale: Bool { model.store.isStale(provider, at: model.now) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                Circle().fill(Palette.dot(provider)).frame(width: 7, height: 7)
                    .opacity(stale || state.lastGood == nil ? 0.4 : 1)
                Text(provider.name).font(.system(size: 13, weight: .semibold))
                    .opacity(stale || state.lastGood == nil ? 0.6 : 1)
                if let plan = state.lastGood?.plan ?? Self.fallbackPlan[provider] {
                    Text(plan).font(.system(size: 11)).foregroundStyle(.secondary).opacity(0.8)
                }
                Spacer()
                tag
            }
            .frame(height: 18)
            .padding(.bottom, 4)

            if let reading = state.lastGood {
                VStack(spacing: 2) {
                    ForEach(Array(reading.windows.enumerated()), id: \.offset) { _, window in
                        WindowRow(window: window, now: model.now, stale: stale)
                    }
                    if let balance = reading.balance {
                        ValueRow(label: "USD", caption: "Balance", value: TextStyle.money(balance.usd))
                        if balance.diem > 0 {
                            ValueRow(label: "DIEM", caption: "Daily allowance", value: TextStyle.diem(balance.diem))
                        }
                    }
                }
                .opacity(stale ? 0.65 : 1)
            }
            if let error = state.error {
                errorLine(error)
            } else if state.lastGood == nil {
                Text(model.store.refreshing.contains(provider) ? "Asking \(provider.cliName)…" : "Waiting for the first reading.")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 11).padding(.vertical, 8)
        .background {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color.primary.opacity(scheme == .dark ? 0.05 : 0.035))
                .overlay {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(Color.primary.opacity(scheme == .dark ? 0.09 : 0.06), lineWidth: 0.5)
                }
        }
    }

    @ViewBuilder private var tag: some View {
        if stale, let fetched = state.lastGood?.fetchedAt {
            Pill(text: TextStyle.age(fetched, now: model.now), color: .secondary, fill: Color.primary.opacity(0.08))
        } else if let tightest = state.lastGood?.tightest, let color = Palette.level(Level(remaining: tightest.remaining), scheme) {
            let level = Level(remaining: tightest.remaining)
            Pill(text: "Low", color: Palette.levelText(level, scheme) ?? color, fill: color.opacity(scheme == .dark ? 0.18 : 0.12))
        }
    }

    @ViewBuilder private func errorLine(_ error: FetchError) -> some View {
        let message = error.message(for: provider)
        let retrying = state.lastGood != nil && !error.pausesProvider
        let alarming = retrying || error.pausesProvider
        Text(retrying ? "\(message.dropLast(message.hasSuffix(".") ? 1 : 0)). Retrying at \(TextStyle(timeZone: .current).time(state.nextAttempt))." : message)
            .font(.system(size: 11))
            .foregroundStyle(alarming ? Palette.error(scheme) : .primary.opacity(0.75))
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 8).padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(alarming ? Palette.error(scheme).opacity(scheme == .dark ? 0.14 : 0.08) : Color.primary.opacity(0.06)))
            .padding(.top, state.lastGood == nil ? 0 : 6)
    }
}

/// A small status tag: "Low", "47m old".
struct Pill<Style: ShapeStyle>: View {
    let text: String
    let color: Style
    let fill: Color

    var body: some View {
        Text(text).font(.system(size: 10, weight: .semibold)).foregroundStyle(color)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(Capsule().fill(fill))
    }
}

/// One line per window (SPEC §6.2): label · bar · reset day and time · percent.
enum RowGrid {
    static let label: CGFloat = 38
    static let reset: CGFloat = 104
    static let value: CGFloat = 34
    static let gap: CGFloat = 6
    static let height: CGFloat = 20
}

struct WindowRow: View {
    let window: WaneCore.Window
    let now: Date
    let stale: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var level: Level { Level(remaining: window.remaining) }
    private var pace: Pace { Pace.shown(for: window, now: now, stale: stale) }
    private var motion: Animation? { reduceMotion ? nil : .snappy(duration: 0.3, extraBounce: 0) }

    var body: some View {
        HStack(spacing: RowGrid.gap) {
            Text(TextStyle.label(kind: window.kind, duration: window.duration))
                .font(.system(size: 11.5)).foregroundStyle(.secondary)
                .frame(width: RowGrid.label, alignment: .leading)
            bar
            Text(TextStyle().resetTime(at: window.resetsAt, now: now) ?? "—")
                .font(.system(size: 10.5)).monospacedDigit()
                .foregroundStyle(.secondary).opacity(contrast == .increased ? 0.9 : 0.78)
                .lineLimit(1)
                .frame(width: RowGrid.reset, alignment: .trailing)
                .help(TextStyle().resets(at: window.resetsAt, now: now) ?? "Reset time unknown")
            percent
        }
        .frame(height: RowGrid.height)
    }

    /// Healthy values stay quiet so a low one stands out.
    private var percent: some View {
        let alert = Palette.levelText(level, scheme)
        return Text(TextStyle.percent(window.remaining))
            .font(.system(size: alert == nil ? 12 : 12.5, weight: alert == nil ? .medium : .semibold)).monospacedDigit()
            .foregroundStyle(alert ?? Color.primary.opacity(0.82))
            .contentTransition(reduceMotion ? .identity : .numericText(value: window.remaining))
            .animation(motion, value: window.remaining)
            .lineLimit(1)
            .frame(width: RowGrid.value, alignment: .trailing)
    }

    private var fill: Color {
        if let color = Palette.level(level, scheme) { return color }
        let opacity = contrast == .increased ? 0.65 : (scheme == .dark ? 0.52 : 0.40)
        return Color.primary.opacity(opacity)
    }

    private var bar: some View {
        let pace = pace
        return GeometryReader { geometry in
            let width = geometry.size.width
            let tick = pace.even.map { min(max(width * $0, 2), width - 2) }
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(scheme == .dark ? 0.14 : 0.10)).frame(height: 6)
                Capsule().fill(fill)
                    .frame(width: max(window.remaining > 0 ? 3 : 0, width * window.remaining), height: 6)
                    .animation(motion, value: window.remaining)
                if let tick {
                    // Cut a gap around the tick through track and fill, so it reads over either.
                    Capsule().frame(width: 3.5, height: 8).offset(x: tick - 1.75).blendMode(.destinationOut)
                }
            }
            .frame(width: width, height: 8)
            .compositingGroup()
            .overlay(alignment: .leading) {
                if let tick {
                    Capsule().fill(Color.primary.opacity(0.85)).frame(width: 1.5, height: 9).offset(x: tick - 0.75)
                }
            }
            .frame(maxHeight: .infinity)
        }
        .frame(height: 11)
        .help(TextStyle.tooltip(pace) ?? "")
    }
}

/// A money row (Venice): no bar, since a balance has no maximum.
struct ValueRow: View {
    let label: String
    let caption: String
    let value: String

    var body: some View {
        HStack(spacing: RowGrid.gap) {
            Text(label).font(.system(size: 11.5)).foregroundStyle(.secondary)
                .frame(width: RowGrid.label, alignment: .leading)
            Text(caption).font(.system(size: 10.5)).foregroundStyle(.secondary).opacity(0.78)
            Spacer(minLength: 0)
            Text(value).font(.system(size: 13, weight: .semibold)).monospacedDigit().lineLimit(1)
        }
        .frame(height: RowGrid.height)
    }
}
