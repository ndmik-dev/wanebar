import Darwin
import Foundation
import Testing
@testable import WaneCore

/// Writes an executable shell script into a fresh temporary directory.
func fakeExecutable(_ body: String, name: String = "fake") throws -> URL {
    let dir = testFolder.appendingPathComponent("wane-test-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let url = dir.appendingPathComponent(name)
    try ("#!/bin/sh\n" + body).write(to: url, atomically: true, encoding: .utf8)
    chmod(url.path, 0o755)
    return url
}

func spec(_ url: URL, interactive: Bool = false, args: [String] = []) -> ProcessSpec {
    ProcessSpec(executable: url, arguments: args,
                environment: ["PATH": "/usr/bin:/bin", "HOME": NSTemporaryDirectory()], interactive: interactive)
}

/// True once no process in the group exists (zombies are reaped by launchd shortly after).
func groupIsGone(_ group: pid_t) async -> Bool {
    for _ in 0..<50 {
        if kill(-group, 0) == -1 && errno == ESRCH { return true }
        try? await Task.sleep(nanoseconds: 20_000_000)
    }
    return false
}

private func soon(_ seconds: TimeInterval) -> DispatchTime { .now() + seconds }

@Suite(.serialized) struct ChildProcessTests {
    /// The app and `wane` ignore SIGTERM to handle it themselves; a CLI must still get the default.
    @Test func childGetsTheDefaultSIGTERMEvenWhenTheParentIgnoresIt() async throws {
        let previous = signal(SIGTERM, SIG_IGN)
        let child = try ChildProcess.launch(spec(try fakeExecutable("exec sleep 30\n")))
        signal(SIGTERM, previous)
        let started = Date()
        await child.terminate(grace: 5)
        #expect(Date().timeIntervalSince(started) < 2)
    }

    @Test func readsLinesAndEOF() async throws {
        let child = try ChildProcess.launch(spec(try fakeExecutable("echo one\nprintf 'two\\n\\n'\nprintf 'half'\n"), interactive: true))
        #expect(await child.nextLine(until: soon(5)) == .line(Data("one".utf8)))
        #expect(await child.nextLine(until: soon(5)) == .line(Data("two".utf8)))
        // The unterminated "half" is not a line.
        #expect(await child.nextLine(until: soon(5)) == .eof)
        await child.terminate(grace: 0.3)
        #expect(await groupIsGone(child.processGroup))
    }

    @Test func hangingChildTimesOutAndIsKilled() async throws {
        let child = try ChildProcess.launch(spec(try fakeExecutable("sleep 60\n")))
        let started = Date()
        #expect(await child.nextLine(until: soon(0.3)) == .timedOut)
        #expect(Date().timeIntervalSince(started) < 1)
        await child.terminate(grace: 0.3)
        #expect(await groupIsGone(child.processGroup))
    }

    @Test func childIgnoringSIGTERMIsKilled() async throws {
        let child = try ChildProcess.launch(spec(try fakeExecutable("trap '' TERM\nwhile true; do sleep 1; done\n")))
        try await Task.sleep(nanoseconds: 100_000_000)
        let started = Date()
        await child.terminate(grace: 0.5)
        #expect(Date().timeIntervalSince(started) < 2)
        #expect(await groupIsGone(child.processGroup))
    }

    @Test func silentExitIsEOF() async throws {
        let child = try ChildProcess.launch(spec(try fakeExecutable("exit 3\n"), interactive: true))
        #expect(await child.nextLine(until: soon(5)) == .eof)
        let collected = await child.collect(until: soon(5))
        #expect(collected?.exitStatus == 3)
        await child.terminate(grace: 0.3)
    }

    @Test func hugeLineIsDroppedAndNextLineStillArrives() async throws {
        // 20 MB without a newline, then a normal line.
        let child = try ChildProcess.launch(spec(try fakeExecutable(
            "head -c 20000000 /dev/zero | tr '\\0' 'x'\necho\necho ok\n"), interactive: true))
        #expect(await child.nextLine(until: soon(10)) == .line(Data("ok".utf8)))
        await child.terminate(grace: 0.3)
    }

    @Test func stderrFloodDoesNotBlockStdout() async throws {
        let child = try ChildProcess.launch(spec(try fakeExecutable(
            "head -c 5000000 /dev/zero | tr '\\0' 'e' >&2\necho reply\n"), interactive: true))
        #expect(await child.nextLine(until: soon(10)) == .line(Data("reply".utf8)))
        #expect(child.stderrText.count <= ChildProcess.stderrTailSize)
        await child.terminate(grace: 0.3)
    }

    @Test func grandchildHoldingThePipeDoesNotHangCollect() async throws {
        let child = try ChildProcess.launch(spec(try fakeExecutable("sleep 30 &\necho '{\"ok\":1}'\nexit 0\n")))
        let started = Date()
        let collected = try #require(await child.collect(until: soon(5)))
        #expect(Date().timeIntervalSince(started) < 2)
        #expect(String(decoding: collected.stdout, as: UTF8.self) == "{\"ok\":1}\n")
        #expect(collected.exitStatus == 0)
        await child.terminate(grace: 0.3)
        #expect(await groupIsGone(child.processGroup))
    }

    @Test func collectTimesOut() async throws {
        let child = try ChildProcess.launch(spec(try fakeExecutable("sleep 30\n")))
        #expect(await child.collect(until: soon(0.3)) == nil)
        await child.terminate(grace: 0.3)
        #expect(await groupIsGone(child.processGroup))
    }

    @Test func collectCapsStdout() async throws {
        let child = try ChildProcess.launch(spec(try fakeExecutable("head -c 6000000 /dev/zero\n")))
        let collected = try #require(await child.collect(until: soon(10)))
        #expect(collected.overflow)
        #expect(collected.stdout.count <= ChildProcess.maxCollected)
        await child.terminate(grace: 0.3)
    }

    @Test func interactiveExchange() async throws {
        // Answers each request only after reading it.
        let script = """
        read first
        echo "got $first"
        read second
        echo "got $second"
        sleep 30
        """
        let child = try ChildProcess.launch(spec(try fakeExecutable(script), interactive: true))
        #expect(await child.nextLine(until: soon(0.2)) == .timedOut)
        #expect(child.send("a"))
        #expect(await child.nextLine(until: soon(5)) == .line(Data("got a".utf8)))
        #expect(child.send("b"))
        #expect(await child.nextLine(until: soon(5)) == .line(Data("got b".utf8)))
        await child.terminate(grace: 0.3)
        #expect(!child.send("c"))
        #expect(await groupIsGone(child.processGroup))
    }

    @Test func sendingToAnExitedChildDoesNotCrash() async throws {
        let child = try ChildProcess.launch(spec(try fakeExecutable("exit 0\n"), interactive: true))
        _ = await child.waitForExit(until: soon(5))
        for _ in 0..<3 { _ = child.send(String(repeating: "x", count: 100_000)) }
        await child.terminate(grace: 0.3)
    }

    @Test func environmentIsExactAndCwdIsEmptyTemp() async throws {
        let child = try ChildProcess.launch(spec(try fakeExecutable("env | sort\npwd\nls -A | wc -l\n")))
        let output = String(decoding: try #require(await child.collect(until: soon(5))).stdout, as: UTF8.self)
        let lines = output.split(separator: "\n").map(String.init)
        #expect(!lines.contains { $0.hasPrefix("USER=") || $0.hasPrefix("ANTHROPIC") || $0.hasPrefix("OPENAI") })
        #expect(lines.contains("PATH=/usr/bin:/bin"))
        #expect(lines.contains { $0.contains("wane-") })
        #expect(lines.last?.trimmingCharacters(in: .whitespaces) == "0")
        let cwd = child.workingDirectory
        await child.terminate(grace: 0.3)
        #expect(!FileManager.default.fileExists(atPath: cwd.path))
    }

    @Test func terminateAllStopsEveryChild() async throws {
        let registry = ChildRegistry()
        let children = try (0..<3).map { _ in try ChildProcess.launch(spec(try fakeExecutable("sleep 30\n")), registry: registry) }
        #expect(Set(registry.livePIDs) == Set(children.map(\.pid)))
        await registry.terminateAll(grace: 0.3)
        for child in children { #expect(await groupIsGone(child.processGroup)) }
        #expect(registry.livePIDs.isEmpty)
    }

    @Test func floodOfShortLinesStillTimesOut() async throws {
        // Endless lines that never match: the deadline must still end the wait.
        let child = try ChildProcess.launch(spec(try fakeExecutable("yes '{\"type\":\"noise\"}'\n"), interactive: true))
        let deadline = soon(0.5)
        var result = LineEvent.eof
        repeat { result = await child.nextLine(until: deadline) } while result != .timedOut && result != .eof
        #expect(result == .timedOut)
        #expect(DispatchTime.now() < deadline + 1)
        await child.terminate(grace: 0.3)
        #expect(await groupIsGone(child.processGroup))
    }

    @Test func secondTerminateWaitsForTheFirst() async throws {
        let child = try ChildProcess.launch(spec(try fakeExecutable("trap '' TERM\nwhile true; do sleep 1; done\n")))
        try await Task.sleep(nanoseconds: 100_000_000)
        async let first: Void = child.terminate(grace: 0.4)
        try await Task.sleep(nanoseconds: 50_000_000)
        await child.terminate(grace: 0.4)
        // The second call returned, so the group must already be gone, not merely signalled.
        #expect(kill(-child.processGroup, 0) == -1)
        await first
    }

    @Test func killAllIsImmediate() async throws {
        let registry = ChildRegistry()
        let child = try ChildProcess.launch(spec(try fakeExecutable("trap '' TERM\nsleep 30\n")), registry: registry)
        registry.killAll()
        #expect(await groupIsGone(child.processGroup))
        await child.terminate(grace: 0.1)
    }

    @Test func persistentDirectoryOutlivesEveryWayAChildEnds() async throws {
        let folder = testFolder.appendingPathComponent("wane-keep-\(UUID().uuidString)/cwd")
        func keep(_ body: String) throws -> ProcessSpec {
            var spec = spec(try fakeExecutable(body))
            spec.persistentDirectory = folder
            return spec
        }
        // Normal exit.
        let child = try ChildProcess.launch(try keep("pwd -P\n"))
        let output = try #require(await child.collect(until: soon(5)))
        #expect(String(decoding: output.stdout, as: UTF8.self).hasSuffix("/cwd\n"))
        await child.terminate(grace: 0.3)
        #expect(FileManager.default.fileExists(atPath: folder.path))
        let mode = try FileManager.default.attributesOfItem(atPath: folder.path)[.posixPermissions] as? Int
        #expect(mode == 0o700)
        // Ctrl-C in the CLI.
        let registry = ChildRegistry()
        let killed = try ChildProcess.launch(try keep("sleep 30\n"), registry: registry)
        registry.killAll()
        #expect(FileManager.default.fileExists(atPath: folder.path))
        await killed.terminate(grace: 0.1)
        // Quitting the app.
        let quitting = ChildRegistry()
        _ = try ChildProcess.launch(try keep("sleep 30\n"), registry: quitting)
        await quitting.terminateAll(grace: 0.3)
        #expect(FileManager.default.fileExists(atPath: folder.path))
        // A binary that cannot start.
        let broken = try keep("")
        try "#!/nonexistent/interpreter\n".write(to: broken.executable, atomically: true, encoding: .utf8)
        chmod(broken.executable.path, 0o755)
        #expect(throws: SpawnError.self) { try ChildProcess.launch(broken) }
        #expect(FileManager.default.fileExists(atPath: folder.path))
    }

    /// Whichever pipe fails, the ones already open are closed and the temporary folder goes.
    @Test(arguments: 1...3) func failedPipeLeavesNothingBehind(failing: Int) throws {
        let root = testFolder.appendingPathComponent("wane-pipe-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var calls = 0
        // Copies of the read ends: they see end of file only once every write end is closed.
        var readers: [Int32] = []
        defer { readers.forEach { close($0) } }
        #expect(throws: SpawnError.failed(EMFILE)) {
            try ChildProcess.launch(spec(try fakeExecutable("exit 0\n"), interactive: true), registry: ChildRegistry(),
                                    temporaryRoot: root) { fds in
                calls += 1
                if calls == failing { errno = EMFILE; return -1 }
                let result = pipe(&fds)
                let copy = dup(fds[0])
                _ = fcntl(copy, F_SETFL, O_NONBLOCK)
                readers.append(copy)
                return result
            }
        }
        #expect(readers.count == failing - 1)
        for reader in readers {
            var byte: UInt8 = 0
            #expect(read(reader, &byte, 1) == 0)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
    }

    @Test func missingExecutable() {
        #expect(throws: SpawnError.notExecutable) {
            try ChildProcess.launch(spec(URL(fileURLWithPath: "/nonexistent/wane-cli")))
        }
    }
}
