import Darwin
import Foundation
import Testing
@testable import WaneCore

private let now = Date(timeIntervalSince1970: 1_796_040_000)

@Suite struct CachedReadingValidationTests {
    @Test func corruptValuesAreNormalisedOnLoad() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("wane-state-\(UUID().uuidString).json")
        let json = """
        {"paused":[],"lastGood":{"claude":{"provider":"claude","plan":"Max","fetchedAt":"2026-11-30T12:00:00Z","windows":[
          {"kind":"weekly","remaining":2,"duration":604800,"resetsAt":"2026-12-03T00:00:00Z"},
          {"kind":"session","remaining":1e100,"duration":1e100,"resetsAt":"9999-01-01T00:00:00Z"},
          {"kind":"other","remaining":-5}]}}}
        """
        try Data(json.utf8).write(to: url)
        let reading = try #require(StateStore(url: url).load().lastGood[.claude])
        #expect(reading.windows.map(\.remaining) == [1, 1, 0])
        #expect(reading.windows.map(\.duration) == [604800, nil, nil])
        #expect(reading.windows[1].resetsAt == nil)
        #expect(TextStyle.percent(reading.windows[0].remaining) == "100%")
        _ = MenuBarModel(states: [.claude: ProviderState(lastGood: reading)], enabled: [.claude], stale: [])
    }

    @Test func percentNeverTraps() {
        #expect(TextStyle.percent(1e100) == "100%")
        #expect(TextStyle.percent(-3) == "0%")
        #expect(TextStyle.percent(.nan) == "0%")
    }
}

@Suite struct PlanSanitisingTests {
    @Test func identifierLikePlansAreDropped() throws {
        var claude = try fixtureObject("claude-get-usage.json")
        claude = setting(claude, ["response", "response", "subscription_type"], "someone@example.com")
        #expect(try ClaudeParser.usage(encode(claude), now: now).get().plan == nil)
        var codex = try fixtureObject("codex-rate-limits.json")
        codex = setting(codex, ["result", "rateLimits", "planType"], "org-3fa85f64-5717-4562-b3fc-2c963f66afa6")
        #expect(try CodexParser.rateLimits(encode(codex), now: now).get().plan == nil)
        // A short id (an org or workspace slug) is not a plan either.
        for slug in ["org_westcoast", "ws-acme", "team_42"] {
            codex = setting(codex, ["result", "rateLimits", "planType"], slug)
            #expect(try CodexParser.rateLimits(encode(codex), now: now).get().plan == nil)
        }
        codex = setting(codex, ["result", "rateLimits", "planType"], "enterprise")
        #expect(try CodexParser.rateLimits(encode(codex), now: now).get().plan == "Enterprise")
    }
}

@Suite(.serialized) struct ProviderLockTests {
    @Test func secondHolderWaitsThenTimesOut() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("wane-locks-\(UUID().uuidString)")
        let first = try #require(await ProviderLock.acquire(.gemini, in: dir, until: Date().addingTimeInterval(1)))
        let started = Date()
        let second = await ProviderLock.acquire(.gemini, in: dir, until: Date().addingTimeInterval(0.4))
        #expect(second == nil)
        #expect(Date().timeIntervalSince(started) >= 0.35)
        // Another provider is independent.
        #expect(await ProviderLock.acquire(.codex, in: dir, until: Date().addingTimeInterval(0.2)) != nil)
        first.release()
        #expect(await ProviderLock.acquire(.gemini, in: dir, until: Date().addingTimeInterval(0.4)) != nil)
    }

    @Test func providerWaitsForAnotherProcessHoldingTheLock() async throws {
        let home = try FakeHome()
        try home.install("claude", script: "touch \"$0.ran\"\nsleep 30\n")
        let lock = try #require(await ProviderLock.acquire(.claude, in: home.paths.lockDirectory, until: Date().addingTimeInterval(1)))
        #expect(await ClaudeProvider(paths: home.paths, timeout: 0.5).fetch() == .failure(.timedOut))
        #expect(!FileManager.default.fileExists(atPath: home.bin.appendingPathComponent("claude.ran").path))
        lock.release()
    }
}

@Suite(.serialized) struct RegistryClosingTests {
    @Test func closedRegistryRefusesLaunches() async throws {
        let registry = ChildRegistry()
        let running = try ChildProcess.launch(spec(try fakeExecutable("sleep 30\n")), registry: registry)
        await registry.terminateAll(grace: 0.3)
        #expect(await groupIsGone(running.processGroup))
        #expect(throws: SpawnError.closing) {
            try ChildProcess.launch(spec(try fakeExecutable("sleep 30\n")), registry: registry)
        }
    }
}

@MainActor
@Suite struct StoreGate2Tests {
    private func tempState() -> StateStore {
        StateStore(url: FileManager.default.temporaryDirectory.appendingPathComponent("wane-store-\(UUID().uuidString)/state.json"))
    }

    @Test func pauseWrittenByAnotherProcessIsHonouredAndKept() async throws {
        let clock = Clock()
        let state = tempState()
        let gemini = ScriptedProvider(.gemini, [.success(Reading(provider: .gemini, plan: nil, windows: [
            Window(kind: .weekly, remaining: 0.5, resetsAt: nil, duration: nil)], fetchedAt: clock.now))])
        let store = UsageStore(providers: [gemini], stateStore: state, interval: 300, now: { clock.now })
        // The CLI trips the guard while the app is running.
        try state.save(PersistedState(paused: [.gemini]))
        await store.refresh(.manual)
        #expect(gemini.calls == 0)
        #expect(store.paused == [.gemini])
        #expect(state.load().paused == [.gemini])
    }

    @Test func tripIsSavedBeforeSlowSiblingsFinish() async throws {
        let clock = Clock()
        let state = tempState()
        let gemini = ScriptedProvider(.gemini, [.failure(.guardTripped)])
        let codex = ScriptedProvider(.codex, [.failure(.exited)])
        codex.hold()
        let store = UsageStore(providers: [gemini, codex], stateStore: state, interval: 300, now: { clock.now })
        let refresh = Task { await store.refresh(.manual) }
        while store.paused.isEmpty { await Task.yield() }
        #expect(state.load().paused == [.gemini])
        codex.release()
        await refresh.value
    }

    @Test func popoverRespectsBackoff() async {
        let clock = Clock()
        let claude = ScriptedProvider(.claude, [.failure(.exited)])
        let store = UsageStore(providers: [claude], stateStore: tempState(), interval: 300, now: { clock.now })
        await store.refresh(.launch)          // failure 1: retry in 60 s
        clock.advance(60)
        await store.refresh(.tick)            // failure 2: retry in 120 s
        clock.advance(61)
        await store.refresh(.popoverOpened)   // too early for the retry
        #expect(claude.calls == 2)
        clock.advance(60)
        await store.refresh(.popoverOpened)
        #expect(claude.calls == 3)
    }
}
