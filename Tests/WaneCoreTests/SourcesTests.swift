import Foundation
import Testing
@testable import WaneCore

private let personalID = "3fa9c2d1"
private let personal = SourceID(.codex, account: personalID)

private func weekly(_ remaining: Double, account: String? = nil, at date: Date, reset: Date) -> Reading {
    Reading(provider: .codex, account: account, plan: nil, windows: [
        Window(kind: .weekly, remaining: remaining, resetsAt: reset, duration: 7 * 86400),
    ], fetchedAt: date)
}

private func tempState() -> StateStore {
    StateStore(url: FileManager.default.temporaryDirectory.appendingPathComponent("wane-src-\(UUID().uuidString)/state.json"))
}

@Suite struct SourceKeyTests {
    private let now = Date(timeIntervalSince1970: 1_796_040_000)

    @Test func readingKnowsItsSource() {
        #expect(weekly(0.5, at: now, reset: now).source == .codex)
        #expect(weekly(0.5, account: personalID, at: now, reset: now).source == personal)
    }

    @Test func defaultReadingEncodesWithoutAccount() throws {
        let json = String(decoding: try JSONEncoder.wane.encode(weekly(0.5, at: now, reset: now)), as: UTF8.self)
        #expect(!json.contains("account"))
        let extra = String(decoding: try JSONEncoder.wane.encode(weekly(0.5, account: personalID, at: now, reset: now)), as: UTF8.self)
        #expect(extra.contains(#""account":"3fa9c2d1""#))
    }

    /// An earlier build's file: plain provider keys and ledger keys load into the default sources,
    /// and a crossing it already announced is not announced again.
    @Test func oldStateLoadsIntoDefaultSources() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("wane-old-\(UUID().uuidString).json")
        let reset = now.addingTimeInterval(86400)
        let reading = weekly(0.18, at: now, reset: reset)
        let cycle = try #require(reading.windows.first?.cycle)
        let key = "codex/weekly/10080/\(cycle)/0.2"
        let encoded = String(decoding: try JSONEncoder.wane.encode(reading), as: UTF8.self)
        let json = #"{"paused":[],"lastGood":{"codex":"# + encoded + #"},"ledger":{"fired":{"# + "\"\(key)\"" + #":"2026-11-30T12:00:00Z"}}}"#
        try Data(json.utf8).write(to: url)
        let state = StateStore(url: url).load()
        #expect(state.lastGood[.codex] == reading)
        #expect(state.ledger.fired.keys.sorted() == [key])
        let again = state.ledger.events(previous: weekly(0.3, at: now, reset: reset), current: weekly(0.17, at: now, reset: reset),
                                        thresholds: [0.2], now: now, style: TextStyle(), name: "Codex")
        #expect(again.isEmpty)
    }

    @Test func extraSourceRoundTrips() throws {
        let store = tempState()
        let reading = weekly(0.5, account: personalID, at: now, reset: now.addingTimeInterval(86400))
        try store.update(now: now) { $0.lastGood[personal] = reading }
        #expect(store.load().lastGood == [personal: reading])
    }

    /// The same windows in two accounts are two ledger identities, and the title names the account.
    @Test func ledgerKeepsAccountsApart() {
        let reset = now.addingTimeInterval(3 * 86400)
        var ledger = NotificationLedger()
        let work = ledger.events(previous: weekly(0.3, at: now, reset: reset), current: weekly(0.18, at: now, reset: reset),
                                 thresholds: [0.2], now: now, style: TextStyle(), name: "Codex Work")
        #expect(work.map(\.title) == ["Codex Work weekly at 18%"])
        #expect(work.first?.keys.first?.hasPrefix("codex/weekly/10080/") == true)
        work.forEach { ledger.record($0, at: now) }
        let extra = ledger.events(previous: weekly(0.3, account: personalID, at: now, reset: reset),
                                  current: weekly(0.18, account: personalID, at: now, reset: reset),
                                  thresholds: [0.2], now: now, style: TextStyle(), name: "Codex Personal")
        #expect(extra.map(\.title) == ["Codex Personal weekly at 18%"])
        #expect(extra.first?.keys.first?.hasPrefix("codex:3fa9c2d1/weekly/10080/") == true)
    }
}

@MainActor
@Suite struct SourceStoreTests {
    @Test func accountsHaveTheirOwnStateAndErrors() async {
        let clock = Clock()
        let reset = clock.now.addingTimeInterval(86400)
        let work = ScriptedProvider(.codex, [.failure(.timedOut)])
        let side = ScriptedProvider(.codex, account: personalID, [.success(weekly(0.9, account: personalID, at: clock.now, reset: reset))])
        let store = UsageStore(providers: [work, side], stateStore: tempState(), interval: 300, now: { clock.now })
        store.enabled.insert(personal)
        await store.refresh(.manual)
        #expect(store.states[.codex]?.error == .timedOut)
        #expect(store.states[.codex]?.nextAttempt == clock.now.addingTimeInterval(60))
        #expect(store.states[personal]?.error == nil)
        #expect(store.states[personal]?.lastGood?.windows.first?.remaining == 0.9)
    }

    @Test func disabledAccountIsNotAsked() async {
        let clock = Clock()
        let side = ScriptedProvider(.codex, account: personalID, [.failure(.exited)])
        let store = UsageStore(providers: [side], stateStore: tempState(), interval: 300, now: { clock.now })
        store.enabled.remove(personal)
        await store.refresh(.manual)
        #expect(side.calls == 0)
    }

    /// Two accounts of one provider share its lock, so they are asked in turn; providers still run together.
    @Test func accountsOfOneProviderRunInTurn() async {
        let clock = Clock()
        let reset = clock.now.addingTimeInterval(86400)
        let work = ScriptedProvider(.codex, [.success(weekly(0.5, at: clock.now, reset: reset))])
        let side = ScriptedProvider(.codex, account: personalID, [.success(weekly(0.9, account: personalID, at: clock.now, reset: reset))])
        let claude = ScriptedProvider(.claude, [.success(Reading(provider: .claude, plan: nil, windows: [], fetchedAt: clock.now))])
        work.hold()
        claude.hold()
        let store = UsageStore(providers: [work, side, claude], stateStore: tempState(), interval: 300, now: { clock.now })
        store.enabled.insert(personal)
        let refresh = Task { await store.refresh(.manual) }
        while work.calls == 0 || claude.calls == 0 { await Task.yield() }
        for _ in 0..<50 { await Task.yield() }
        #expect(side.calls == 0)
        work.release()
        while side.calls == 0 { await Task.yield() }
        claude.release()
        await refresh.value
        #expect(store.states[personal]?.lastGood != nil)
    }

    /// Turned off or removed while the account before it is still being asked: never started.
    @Test func accountTurnedOffInTheQueueIsNotStarted() async {
        let clock = Clock()
        let reset = clock.now.addingTimeInterval(86400)
        let work = ScriptedProvider(.codex, [.success(weekly(0.5, at: clock.now, reset: reset))])
        let side = ScriptedProvider(.codex, account: personalID, [.success(weekly(0.9, account: personalID, at: clock.now, reset: reset))])
        work.hold()
        let store = UsageStore(providers: [work, side], stateStore: tempState(), interval: 300, now: { clock.now })
        store.enabled.insert(personal)
        let refresh = Task { await store.refresh(.manual) }
        while work.calls == 0 { await Task.yield() }
        store.enabled.remove(personal)
        work.release()
        await refresh.value
        #expect(side.calls == 0)
        #expect(store.states[personal]?.lastGood == nil)
        #expect(store.refreshing.isEmpty)
    }

    @Test func removedAccountLeavesStateAndFile() async throws {
        let clock = Clock()
        let reset = clock.now.addingTimeInterval(86400)
        let state = tempState()
        let work = ScriptedProvider(.codex, [.success(weekly(0.5, at: clock.now, reset: reset))])
        let side = ScriptedProvider(.codex, account: personalID, [.success(weekly(0.9, account: personalID, at: clock.now, reset: reset))])
        let store = UsageStore(providers: [work, side], stateStore: state, interval: 300, now: { clock.now })
        store.enabled.insert(personal)
        await store.refresh(.manual)
        #expect(state.load().lastGood[personal] != nil)

        // Removed while its next fetch runs: the late answer is dropped.
        side.hold()
        clock.advance(400)
        let refresh = Task { await store.refresh(.manual) }
        while side.calls < 2 { await Task.yield() }
        store.setProviders([work])
        side.release()
        await refresh.value
        #expect(store.states[personal] == nil)
        #expect(state.load().lastGood[personal] == nil)
        #expect(state.load().lastGood[.codex] != nil)
    }
}

@Suite struct SourceSnapshotTests {
    private let now = Date(timeIntervalSince1970: 1_796_040_000)
    private let utc = TextStyle(timeZone: TimeZone(identifier: "UTC")!)

    private var accounts: Accounts {
        var accounts = Accounts()
        accounts.defaultLabels[.codex] = "Work"
        accounts.extra = [Account(id: personalID, provider: .codex, label: "Personal", home: "~/.codex-personal")]
        return accounts
    }

    @Test func linesNameEachAccount() {
        let session = { (remaining: Double, account: String?) in
            Reading(provider: .codex, account: account, plan: nil, windows: [
                Window(kind: .session, remaining: remaining, resetsAt: self.now.addingTimeInterval(146 * 60), duration: 5 * 3600),
            ], fetchedAt: self.now)
        }
        let snapshot = Snapshot(readings: [session(0.32, nil), session(1, personalID)], errors: [.gemini: .signedOut])
        #expect(snapshot.lines(style: utc, now: now, accounts: accounts) == [
            "Codex Work      5h   32%  resets in 2h 26m",
            "Codex Personal  5h  100%  resets in 2h 26m",
            "Gemini          -      -  Signed out of the Antigravity CLI. Sign in again by running agy.",
        ])
    }

    @Test func accountErrorIsItsOwnLine() {
        let snapshot = Snapshot(readings: [], errors: [personal: .accountMissing])
        #expect(snapshot.lines(style: utc, now: now, accounts: accounts) == [
            "Codex Personal  -  -  Account folder not found. Check it in Settings.",
        ])
    }

    @Test func jsonCarriesAccountAndLabels() throws {
        let reading = Reading(provider: .codex, account: personalID, plan: "Plus", windows: [], fetchedAt: now)
        let snapshot = Snapshot(readings: [reading], errors: [.codex: .timedOut],
                                labels: [.codex: "Codex Work", personal: "Codex Personal"])
        let json = String(decoding: try JSONEncoder.waneCLI.encode(snapshot), as: UTF8.self)
        #expect(json.contains(#""account" : "3fa9c2d1""#))
        #expect(json.contains(#""codex:3fa9c2d1" : "Codex Personal""#))
        #expect(json.contains(#""codex" : "timedOut""#))
        let plain = String(decoding: try JSONEncoder.waneCLI.encode(Snapshot(readings: [], errors: [.codex: .timedOut])), as: UTF8.self)
        #expect(!plain.contains("labels"))
    }

    @Test func pausedProviderPausesEveryAccount() async {
        let work = CountingProvider(.gemini, .failure(.exited))
        let side = ScriptedProvider(.codex, account: personalID, [.failure(.exited)])
        let (snapshot, _) = await Snapshot.fetch([work, side], paused: [.codex])
        #expect(snapshot.errors[personal] == .guardTripped)
        #expect(side.calls == 0)
    }
}
