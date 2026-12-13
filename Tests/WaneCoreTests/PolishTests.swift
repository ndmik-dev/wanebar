import Darwin
import Foundation
import Testing
@testable import WaneCore

@Suite(.serialized) struct PauseUnderLockTests {
    private func gemini(_ home: FakeHome, output: String) throws -> URL {
        try home.install("agy", script: GeminiProviderTests.agy("cat <<'JSON'\n\(output)\nJSON\n"))
    }

    @Test func pauseRecordedElsewhereStopsTheCallUnderTheLock() async throws {
        let home = try FakeHome()
        let binary = try gemini(home, output: try fixtureLine("agy-usage.json"))
        try StateStore(url: home.paths.stateFile).update { $0.paused.insert(.gemini) }
        #expect(await GeminiProvider(paths: home.paths, timeout: 5).fetch() == .failure(.guardTripped))
        #expect(!FileManager.default.fileExists(atPath: binary.path + ".ran"))
    }

    @Test func trippedGuardIsRecordedBeforeTheLockIsReleased() async throws {
        let home = try FakeHome()
        let turned = String(decoding: try JSONSerialization.data(withJSONObject:
            setting(try fixtureObject("agy-usage.json"), ["num_turns"], 1)), as: UTF8.self)
        _ = try gemini(home, output: turned)
        #expect(await GeminiProvider(paths: home.paths, timeout: 5).fetch() == .failure(.guardTripped))
        #expect(StateStore(url: home.paths.stateFile).load().paused == [.gemini])
    }
}

@MainActor
@Suite struct StoreFollowsRecordedPausesTests {
    @Test func resumeFromTheCLIIsNotUndoneByTheApp() async throws {
        let clock = Clock()
        let state = StateStore(url: FileManager.default.temporaryDirectory.appendingPathComponent("wane-sync-\(UUID().uuidString)/state.json"))
        let ok: Result<Reading, FetchError> = .success(Reading(provider: .gemini, plan: nil, windows: [
            Window(kind: .weekly, remaining: 0.5, resetsAt: nil, duration: nil)], fetchedAt: clock.now))
        let gemini = ScriptedProvider(.gemini, [.failure(.guardTripped), ok])
        let claude = ScriptedProvider(.claude, [ok])
        let store = UsageStore(providers: [gemini, claude], stateStore: state, interval: 300, now: { clock.now })
        await store.refresh(.launch)
        #expect(store.paused == [.gemini])
        #expect(state.load().paused == [.gemini])

        // `wane --resume gemini` while the app is open.
        try state.update { $0.paused.remove(.gemini) }
        clock.advance(400)
        await store.refresh(.manual)
        #expect(gemini.calls == 2)
        #expect(store.paused.isEmpty)
        #expect(state.load().paused.isEmpty)
        #expect(store.states[.gemini]?.error == nil)
    }

    /// A pause that cannot be written (disk full, no permission) still holds in this process.
    @Test func unsavedPauseHolds() async throws {
        let clock = Clock()
        let blocker = FileManager.default.temporaryDirectory.appendingPathComponent("wane-blocker-\(UUID().uuidString)")
        try Data().write(to: blocker)
        let state = StateStore(url: blocker.appendingPathComponent("state.json"))
        let ok: Result<Reading, FetchError> = .success(Reading(provider: .gemini, plan: nil, windows: [
            Window(kind: .weekly, remaining: 0.5, resetsAt: nil, duration: nil)], fetchedAt: clock.now))
        let gemini = ScriptedProvider(.gemini, [.failure(.guardTripped), ok])
        let store = UsageStore(providers: [gemini], stateStore: state, interval: 300, now: { clock.now })
        await store.refresh(.launch)
        clock.advance(400)
        await store.refresh(.manual)
        #expect(gemini.calls == 1)
        #expect(store.paused == [.gemini])
        store.resume(.gemini)
        await store.refresh(.manual)
        #expect(gemini.calls == 2)
    }

    /// After the clock is set back, a reading dated in the future must not beat a fresh one on disk.
    @Test func futureReadingOnDiskLosesToAFreshOne() async throws {
        let clock = Clock()
        let state = StateStore(url: FileManager.default.temporaryDirectory.appendingPathComponent("wane-fut-\(UUID().uuidString)/state.json"))
        let window = Window(kind: .weekly, remaining: 0.9, resetsAt: nil, duration: nil)
        try state.update { $0.lastGood[.claude] = Reading(provider: .claude, plan: nil, windows: [window],
                                                           fetchedAt: clock.now.addingTimeInterval(3600)) }
        let fresh = Reading(provider: .claude, plan: nil, windows: [Window(kind: .weekly, remaining: 0.4, resetsAt: nil, duration: nil)],
                            fetchedAt: clock.now)
        let store = UsageStore(providers: [ScriptedProvider(.claude, [.success(fresh)])], stateStore: state, interval: 300,
                               now: { clock.now })
        await store.refresh(.launch)
        #expect(state.load().lastGood[.claude] == fresh)
    }

    @Test func resumeClearsAPause() async throws {
        let clock = Clock()
        let state = StateStore(url: FileManager.default.temporaryDirectory.appendingPathComponent("wane-unc-\(UUID().uuidString)/state.json"))
        let ok: Result<Reading, FetchError> = .success(Reading(provider: .gemini, plan: nil, windows: [
            Window(kind: .weekly, remaining: 0.5, resetsAt: nil, duration: nil)], fetchedAt: clock.now))
        let gemini = ScriptedProvider(.gemini, [.failure(.guardTripped), ok])
        let store = UsageStore(providers: [gemini], stateStore: state, interval: 300, now: { clock.now })
        await store.refresh(.launch)
        #expect(store.paused == [.gemini])
        store.resume(.gemini)
        #expect(store.states[.gemini]?.error == nil)
        await store.refresh(.manual)
        #expect(gemini.calls == 2)
    }

    @Test func staleUsesTheGivenClock() async {
        let clock = Clock()
        let claude = ScriptedProvider(.claude, [.success(Reading(provider: .claude, plan: nil, windows: [
            Window(kind: .weekly, remaining: 0.5, resetsAt: nil, duration: nil)], fetchedAt: clock.now))])
        let store = UsageStore(providers: [claude], stateStore: StateStore(url: FileManager.default.temporaryDirectory
            .appendingPathComponent("wane-st-\(UUID().uuidString).json")), interval: 300, now: { clock.now })
        await store.refresh(.launch)
        #expect(!store.isStale(.claude))
        #expect(store.isStale(.claude, at: clock.now.addingTimeInterval(16 * 60)))
    }
}

@Suite(.serialized) struct LateLaunchTests {
    @Test func childRegisteredAfterShutdownBeganIsKilled() async throws {
        let registry = ChildRegistry()
        // A launch that started before Ctrl-C and registers after it.
        #expect(registry.beginLaunch())
        let child = try ChildProcess.launch(spec(try fakeExecutable("sleep 30\n")))
        registry.killAll()
        registry.add(child)
        #expect(await groupIsGone(child.processGroup))
        await child.terminate(grace: 0.1)
    }

    /// Ctrl-C in `wane` exits right after `killAll`, so it must wait for a launch under way.
    @Test func killAllWaitsForALaunchUnderWay() async throws {
        let registry = ChildRegistry()
        #expect(registry.beginLaunch())
        let child = try ChildProcess.launch(spec(try fakeExecutable("sleep 30\n")))
        let added = Flag()
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) {
            added.set()
            registry.add(child)
        }
        registry.killAll()
        #expect(added.value)
        #expect(await groupIsGone(child.processGroup))
        await child.terminate(grace: 0.1)
    }
}

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var raised = false
    var value: Bool { lock.withLock { raised } }
    func set() { lock.withLock { raised = true } }
}
