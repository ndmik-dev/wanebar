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
        case .anthropic: Color(red: 0xC2 / 255, green: 0xA1 / 255, blue: 0x82 / 255)
        case .krea: Color(red: 0xE2 / 255, green: 0x6D / 255, blue: 0x9F / 255)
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

    // Surfaces and text are opaque, resolved per scheme: semi-transparent fills and
    // vibrant semantic styles let the desktop show through inside the menu bar window.
    private static func hex(_ value: UInt32) -> Color {
        Color(red: Double(value >> 16 & 0xFF) / 255, green: Double(value >> 8 & 0xFF) / 255, blue: Double(value & 0xFF) / 255)
    }
    private static func pick(_ scheme: ColorScheme, _ dark: UInt32, _ light: UInt32) -> Color {
        hex(scheme == .dark ? dark : light)
    }

    static func background(_ s: ColorScheme) -> Color { pick(s, 0x1E1E1E, 0xFFFFFF) }
    static func card(_ s: ColorScheme) -> Color { pick(s, 0x29292B, 0xF5F5F7) }
    static func cardBorder(_ s: ColorScheme) -> Color { pick(s, 0x353538, 0xE5E5EA) }
    static func track(_ s: ColorScheme) -> Color { pick(s, 0x3D3D40, 0xE1E1E6) }
    static func healthyFill(_ s: ColorScheme, increased: Bool) -> Color {
        increased ? pick(s, 0xC7C7CC, 0x636366) : pick(s, 0xB4B4BC, 0x74747D)
    }
    static func tick(_ s: ColorScheme) -> Color { pick(s, 0xE5E5EA, 0x3A3A3C) }
    static func text(_ s: ColorScheme) -> Color { pick(s, 0xF2F2F7, 0x1D1D1F) }
    static func quietValue(_ s: ColorScheme) -> Color { pick(s, 0xD1D1D6, 0x3A3A3C) }
    static func secondary(_ s: ColorScheme) -> Color { pick(s, 0xB8B8C0, 0x585860) }
    static func tertiary(_ s: ColorScheme) -> Color { pick(s, 0xAAAAB3, 0x63636C) }
    static func neutralFill(_ s: ColorScheme) -> Color { pick(s, 0x38383B, 0xE8E8ED) }
    static func lowFill(_ s: ColorScheme) -> Color { pick(s, 0x40341F, 0xF7EBDA) }
    static func errorFill(_ s: ColorScheme) -> Color { pick(s, 0x432826, 0xFBE7E8) }
}

struct PopoverView: View {
    @Bindable var model: AppModel
    @Environment(\.openSettings) private var openSettings
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            header
            if rendering {
                cards.padding(.bottom, 10)
            } else {
                ViewThatFits(in: .vertical) {
                    cards.fixedSize(horizontal: false, vertical: true)
                    ScrollView { cards }
                }
                .frame(maxHeight: max(200, (NSScreen.main?.visibleFrame.height ?? 800) - 110))
                .fixedSize(horizontal: false, vertical: true)
                footer
            }
        }
        .frame(width: 330)
        .background(GeometryReader { WindowFit(height: $0.size.height).frame(width: 0, height: 0) })
        // Opaque on purpose, to the window's edges: over a light desktop the translucent dark
        // material washes out to grey.
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Palette.background(scheme))
        .onAppear {
            model.refresh(.popoverOpened)
            model.refreshLaunchAtLogin()
        }
    }

    /// One card per enabled source, in display order (SPEC §2.1, §6.2).
    private var visibleSources: [SourceID] {
        model.accounts.sources.filter { model.store.enabled.contains($0) }
    }

    // ImageRenderer cannot draw the AppKit-backed menu controls.
    var rendering = false

    private var cards: some View {
        VStack(spacing: 8) {
            ForEach(visibleSources, id: \.self) { source in
                ProviderBlock(model: model, source: source, openSettings: showSettings)
            }
            if visibleSources.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "chart.bar.fill")
                        .font(.system(size: 20)).foregroundStyle(Palette.secondary(scheme))
                        .accessibilityHidden(true)
                    Text("No providers selected").font(.headline).foregroundStyle(Palette.text(scheme))
                    Button(model.needsOnboarding ? "Continue setup…" : "Choose providers…", action: showSettings)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 20)
                .background(Palette.card(scheme), in: RoundedRectangle(cornerRadius: 10))
            }
        }
        .padding(.horizontal, 10)
    }

    private var header: some View {
        HStack {
            Text("WaneBar").font(.system(size: 12, weight: .medium)).foregroundStyle(Palette.secondary(scheme))
            Spacer()
            if refreshing {
                Text("Refreshing…").font(.system(size: 11)).foregroundStyle(Palette.tertiary(scheme))
            } else if visibleSources.contains(where: { model.store.states[$0]?.error != nil || model.store.isStale($0, at: model.now) }) {
                Text("Some limits unavailable").font(.system(size: 11)).foregroundStyle(Palette.secondary(scheme))
            } else if let updated = model.updatedAt {
                Text(TextStyle.updated(updated, now: model.now))
                    .font(.system(size: 11)).foregroundStyle(Palette.tertiary(scheme))
            }
        }
        .padding(.horizontal, 14).padding(.top, 10).padding(.bottom, 7)
    }

    private var refreshing: Bool { !model.store.refreshing.isEmpty }

    private func showSettings() {
        if model.needsOnboarding {
            model.openOnboarding()
            return
        }
        NSApp.activate(ignoringOtherApps: true)
        openSettings()
    }

    private var footer: some View {
        HStack(spacing: 6) {
            Spacer()
            Button { model.refresh(.manual) } label: {
                RefreshIcon(spinning: refreshing && !reduceMotion)
                    .opacity(refreshing && reduceMotion ? 0.45 : 1)
                    .frame(width: 26, height: 24)
            }
            .buttonStyle(.borderless)
            .disabled(visibleSources.isEmpty || refreshing)
            .accessibilityLabel("Refresh limits")
            .keyboardShortcut("r")
            .help(refreshing ? "Refreshing…" : "Refresh now (⌘R)")

            Menu {
                Toggle("Launch at login", isOn: Binding(get: { model.launchAtLogin }, set: { model.setLaunchAtLogin($0) }))
                    .disabled(model.needsOnboarding || model.sample)
                Button("Settings…", action: showSettings)
                .keyboardShortcut(",")
                Divider()
                Button("Quit WaneBar") { NSApp.terminate(nil) }.keyboardShortcut("q")
            } label: {
                Image(systemName: "gearshape").frame(width: 26, height: 24)
            }
            .accessibilityLabel("WaneBar menu")
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .foregroundStyle(Palette.secondary(scheme))
        .padding(.horizontal, 10).padding(.vertical, 6)
    }
}

/// MenuBarExtra grows its window with the content but does not shrink it again; it centres
/// shorter content in the old height and leaves translucent bands above and below.
struct WindowFit: NSViewRepresentable {
    let height: CGFloat

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        let height = height
        DispatchQueue.main.async { [weak view] in
            guard let window = view?.window, height > 0 else { return }
            let content = window.contentRect(forFrameRect: window.frame)
            guard abs(content.height - height) > 0.5 else { return }
            let target = NSRect(x: content.minX, y: content.maxY - height, width: content.width, height: height)
            window.setFrame(window.frameRect(forContentRect: target), display: true)
        }
    }
}

struct ProviderBlock: View {
    let model: AppModel
    let source: SourceID
    let openSettings: () -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.openURL) private var openURL

    private static let fallbackPlan: [Provider: String] = [.gemini: "Antigravity", .opencode: "Go"]

    private var provider: Provider { source.provider }
    private var state: ProviderState { model.store.states[source] ?? ProviderState() }
    private var stale: Bool { model.store.isStale(source, at: model.now) }
    private var waiting: Bool { state.lastGood == nil && state.error == nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                Circle().fill(Palette.dot(provider)).frame(width: 7, height: 7)
                    .opacity(stale || state.lastGood == nil ? 0.4 : 1)
                Text(model.accounts.name(source)).font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.text(scheme))
                    .layoutPriority(0.5)
                    .help(model.accounts.name(source))
                if let plan = state.lastGood?.plan ?? Self.fallbackPlan[provider] {
                    Text(plan).font(.system(size: 11)).foregroundStyle(Palette.secondary(scheme))
                }
                Spacer(minLength: 2)
                if waiting {
                    Text(model.store.refreshing.contains(source) ? "Checking…" : "Waiting")
                        .font(.system(size: 11)).foregroundStyle(Palette.secondary(scheme))
                        .layoutPriority(1)
                } else {
                    tag.layoutPriority(1)
                }
            }
            .lineLimit(1)
            .frame(height: 18)
            .padding(.bottom, waiting ? 0 : 4)

            if let reading = state.lastGood {
                VStack(spacing: 2) {
                    ForEach(Array(reading.windows.enumerated()), id: \.offset) { _, window in
                        WindowRow(window: window, now: model.now, stale: stale, amount: reading.planUnits.map { "\(TextStyle.units($0)) units" })
                    }
                    if let balance = reading.balance {
                        ValueRow(label: "USD", caption: balance.asOf.map { TextStyle.estimate($0, now: model.now) } ?? "Balance",
                                 value: TextStyle.money(balance.usd))
                        if balance.diem > 0 {
                            ValueRow(label: "DIEM", caption: "Daily allowance", value: TextStyle.diem(balance.diem))
                        }
                    }
                    if let units = reading.planUnits, reading.windows.first?.resetsAt != nil {
                        ValueRow(label: "Units", caption: "Monthly plan", value: TextStyle.units(units))
                    }
                    if let extra = reading.extraUnits {
                        ValueRow(label: "Extra", caption: "Additional units", value: TextStyle.units(extra))
                    } else if reading.planUnits == nil, let units = reading.units {
                        ValueRow(label: "Units", caption: "Compute units", value: TextStyle.units(units))
                    }
                }
                .opacity(stale ? 0.92 : 1)
            }
            if let error = state.error {
                errorLine(error)
            }
        }
        .padding(.horizontal, 11).padding(.vertical, 8)
        .background {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Palette.card(scheme))
                .overlay {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(Palette.cardBorder(scheme), lineWidth: 0.5)
                }
        }
    }

    @ViewBuilder private var tag: some View {
        if stale, let fetched = state.lastGood?.fetchedAt {
            Pill(text: TextStyle.age(fetched, now: model.now), color: Palette.secondary(scheme), fill: Palette.neutralFill(scheme))
        } else if let tightest = state.lastGood?.tightest, let color = Palette.level(Level(remaining: tightest.remaining), scheme) {
            let level = Level(remaining: tightest.remaining)
            Pill(text: "Low", color: Palette.levelText(level, scheme) ?? color,
                 fill: level == .critical ? Palette.errorFill(scheme) : Palette.lowFill(scheme))
        }
    }

    @ViewBuilder private func errorLine(_ error: FetchError) -> some View {
        let message = error.message(for: provider)
        let hint = error.retryHint(next: state.nextAttempt, now: model.now)
        let checking = model.store.refreshing.contains(source)
        HStack(spacing: 8) {
            Text(hint != nil && checking ? "Retrying…" : (hint ?? message))
                .font(.system(size: 11))
                .foregroundStyle(error.pausesProvider ? Palette.error(scheme) : Palette.secondary(scheme))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(message)
            if error == .noOrganization {
                action("Console", label: "Check organization settings in Claude Console") { openURL(AnthropicProvider.organizationPage) }
            } else if Self.fixedInSettings(error, provider) {
                action("Open", label: "Open Settings", perform: openSettings)
            }
        }
        .padding(.top, state.lastGood == nil ? 0 : 6)
    }

    /// Errors whose message sends the owner to Settings.
    private static func fixedInSettings(_ error: FetchError, _ provider: Provider) -> Bool {
        switch error {
        case .notConfigured, .accountMissing, .guardTripped: true
        case .signedOut: provider == .krea || provider == .anthropic
        case .notInstalled: provider == .anthropic
        default: false
        }
    }

    private func action(_ title: String, label: String, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Text(title).font(.system(size: 11, weight: .medium)).foregroundStyle(Palette.text(scheme))
                .padding(.horizontal, 9).padding(.vertical, 3)
                .background(Capsule().fill(Palette.neutralFill(scheme)))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .help(label)
    }
}

struct RefreshIcon: View {
    let spinning: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var start = ProcessInfo.processInfo.systemUptime

    nonisolated static func angle(elapsed: TimeInterval) -> Double {
        elapsed.truncatingRemainder(dividingBy: 1) * 360
    }

    var body: some View {
        ZStack {
            if spinning {
                TimelineView(.animation) { _ in
                    let elapsed = ProcessInfo.processInfo.systemUptime - start
                    // Keep the pivot at the circle centre regardless of the arrowhead bounds.
                    Path { path in
                        path.addArc(center: CGPoint(x: 8, y: 8), radius: 5.25,
                                    startAngle: .degrees(-25), endAngle: .degrees(270),
                                    clockwise: false)
                        path.move(to: CGPoint(x: 6, y: 0.75))
                        path.addLine(to: CGPoint(x: 8, y: 2.75))
                        path.addLine(to: CGPoint(x: 6, y: 4.75))
                    }
                    .stroke(style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                    .frame(width: 16, height: 16)
                    .rotationEffect(.degrees(Self.angle(elapsed: elapsed)))
                    .transaction { $0.animation = nil }
                }
            } else {
                Image(systemName: "arrow.clockwise")
            }
        }
        .onChange(of: spinning, initial: true) {
            if spinning { start = ProcessInfo.processInfo.systemUptime }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: spinning)
    }
}

/// A small status tag: "Low", "47m old".
struct Pill: View {
    let text: String
    let color: Color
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
    static let reset: CGFloat = 110
    static let value: CGFloat = 40
    static let gap: CGFloat = 6
    static let height: CGFloat = 21
}

struct WindowRow: View {
    let window: WaneCore.Window
    let now: Date
    let stale: Bool
    /// Krea uses this column for units until a renewal day is set.
    var amount: String?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var level: Level { Level(remaining: window.remaining) }
    private var pace: Pace { Pace.shown(for: window, now: now, stale: stale) }
    private var motion: Animation? { reduceMotion ? nil : .snappy(duration: 0.3, extraBounce: 0) }

    var body: some View {
        HStack(spacing: RowGrid.gap) {
            Text(TextStyle.label(kind: window.kind, duration: window.duration))
                .font(.system(size: 11.5)).foregroundStyle(Palette.secondary(scheme))
                .frame(width: RowGrid.label, alignment: .leading)
            bar
            Text(resetLabel)
                .font(.system(size: 11)).monospacedDigit()
                .foregroundStyle(contrast == .increased ? Palette.text(scheme) : Palette.secondary(scheme))
                .lineLimit(1)
                .frame(width: RowGrid.reset, alignment: .trailing)
                .help(resetDescription)
            percent
        }
        .frame(height: RowGrid.height)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(TextStyle.label(kind: window.kind, duration: window.duration))
        .accessibilityValue(accessibleValue)
    }

    private var resetLabel: String {
        guard let date = TextStyle().resetTime(at: window.resetsAt, now: now, duration: window.duration,
                                              dayOnly: window.dayOnly == true) else { return amount ?? "—" }
        return amount != nil && (window.resetsAt ?? now) > now ? "≈ " + date : date
    }

    private var resetDescription: String {
        if amount != nil, window.resetsAt == nil { return "Set the renewal day in Settings to estimate the reset date." }
        if amount != nil { return TextStyle().subline(window, now: now, estimated: true) }
        return TextStyle().resetsAt(window.resetsAt, now: now, dayOnly: window.dayOnly == true) ?? "Reset time unknown"
    }

    private var accessibleValue: String {
        [TextStyle.percent(window.remaining) + " remaining", amount, resetDescription, TextStyle.tooltip(pace)]
            .compactMap { $0 }.joined(separator: ". ")
    }

    /// Healthy values stay quiet so a low one stands out.
    private var percent: some View {
        let alert = Palette.levelText(level, scheme)
        return Text(TextStyle.percent(window.remaining))
            .font(.system(size: alert == nil ? 12 : 12.5, weight: alert == nil ? .medium : .semibold)).monospacedDigit()
            .foregroundStyle(alert ?? Palette.quietValue(scheme))
            .contentTransition(reduceMotion ? .identity : .numericText(value: window.remaining))
            .animation(motion, value: window.remaining)
            .lineLimit(1)
            .frame(width: RowGrid.value, alignment: .trailing)
    }

    private var fill: Color {
        Palette.level(level, scheme) ?? Palette.healthyFill(scheme, increased: contrast == .increased)
    }

    private var bar: some View {
        let pace = pace
        return GeometryReader { geometry in
            let width = geometry.size.width
            let tick = pace.even.map { min(max(width * $0, 2), width - 2) }
            ZStack(alignment: .leading) {
                Capsule().fill(Palette.track(scheme)).frame(height: 6)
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
                    Capsule().fill(Palette.tick(scheme)).frame(width: 1.5, height: 9).offset(x: tick - 0.75)
                }
            }
            .frame(maxHeight: .infinity)
        }
        .frame(height: 11)
        .help(TextStyle.tooltip(pace) ?? "")
    }
}

/// An amount without a bar: money or compute units, as quiet as a healthy percentage.
struct ValueRow: View {
    let label: String
    let caption: String
    let value: String
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: RowGrid.gap) {
            Text(label).font(.system(size: 11.5)).foregroundStyle(Palette.secondary(scheme))
                .frame(width: RowGrid.label, alignment: .leading)
            Text(caption).font(.system(size: 11)).monospacedDigit().foregroundStyle(Palette.secondary(scheme))
            Spacer(minLength: 0)
            Text(value).font(.system(size: 12, weight: .medium)).monospacedDigit().lineLimit(1)
                .foregroundStyle(Palette.quietValue(scheme))
        }
        .frame(height: RowGrid.height)
        .accessibilityElement(children: .combine)
    }
}
