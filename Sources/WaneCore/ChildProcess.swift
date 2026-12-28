import Darwin
import Foundation

/// What to run (SPEC §1.3, §3.1). The environment is the whole environment: nothing is inherited.
public struct ProcessSpec: Sendable {
    public var executable: URL
    public var arguments: [String]
    public var environment: [String: String]
    /// Pipe stdin so lines can be sent; otherwise stdin is /dev/null.
    public var interactive: Bool
    /// A folder to run in that outlives the child: created if missing, never removed. Nil gives the
    /// child a new temporary one, removed when it ends.
    public var persistentDirectory: URL?

    public init(executable: URL, arguments: [String], environment: [String: String], interactive: Bool,
                persistentDirectory: URL? = nil) {
        self.executable = executable
        self.arguments = arguments
        self.environment = environment
        self.interactive = interactive
        self.persistentDirectory = persistentDirectory
    }
}

public enum LineEvent: Equatable, Sendable {
    case line(Data)
    case eof
    case timedOut
}

public enum SpawnError: Error, Equatable {
    case notExecutable
    /// The app is quitting: no new children.
    case closing
    case failed(Int32)
}

/// One child in its own process group, with stdout read as lines and stderr drained.
public final class ChildProcess: @unchecked Sendable {
    public static let maxLine = 1 << 20
    public static let maxCollected = 4 << 20
    public static let stderrTailSize = 16 << 10

    public let pid: pid_t
    public var processGroup: pid_t { pid }
    public let workingDirectory: URL
    /// The working directory when it is this child's own to remove; nil for a persistent one.
    private let temporaryDirectory: URL?
    private let registry: ChildRegistry

    private let lock = NSLock()
    private let queue = DispatchQueue(label: "wane.child")
    /// Deadlines fire here, so a child flooding stdout cannot hold them back.
    private let timers = DispatchQueue(label: "wane.child.timers")
    /// Only interactive children are read as lines; collected children keep raw, capped stdout.
    private let keepsLines: Bool
    private var stdinFD: Int32
    private var stdoutSource: DispatchSourceRead?
    private var stderrSource: DispatchSourceRead?
    private var exitSource: DispatchSourceProcess?

    // Guarded by `lock`.
    private var partial = Data()
    private var droppingLongLine = false
    private var lines: [Data] = []
    private var queuedBytes = 0
    private var stdoutClosed = false
    private var collected = Data()
    private var collectedOverflow = false
    private var stderrTail = Data()
    private var exitStatus: Int32?
    private var lineWaiter: (id: Int, continuation: CheckedContinuation<LineEvent, Never>)?
    private var exitWaiters: [OnceBox] = []
    private var waiterSerial = 0
    private var terminated = false
    private var termination: Task<Void, Never>?

    public static func launch(_ spec: ProcessSpec, registry: ChildRegistry = .shared) throws -> ChildProcess {
        try launch(spec, registry: registry, temporaryRoot: FileManager.default.temporaryDirectory, openPipe: { pipe(&$0) })
    }

    /// `temporaryRoot` and `openPipe` let tests make a pipe fail and look at what is left behind.
    static func launch(_ spec: ProcessSpec, registry: ChildRegistry, temporaryRoot: URL,
                       openPipe: (inout [Int32]) -> Int32) throws -> ChildProcess {
        guard FileManager.default.isExecutableFile(atPath: spec.executable.path) else { throw SpawnError.notExecutable }
        // Counted from before the spawn until the child is registered, so quitting cannot miss it.
        guard registry.beginLaunch() else { throw SpawnError.closing }
        var registered = false
        defer { if !registered { registry.endLaunch() } }
        let cwd: URL, temporary: URL?
        if let persistent = spec.persistentDirectory {
            try FileManager.default.createDirectory(at: persistent, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            (cwd, temporary) = (persistent, nil)
        } else {
            cwd = temporaryRoot.appendingPathComponent("wane-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: cwd, withIntermediateDirectories: false)
            temporary = cwd
        }

        var stdinPipe: [Int32] = [-1, -1], stdoutPipe: [Int32] = [-1, -1], stderrPipe: [Int32] = [-1, -1]
        func abandon(_ code: Int32) -> SpawnError {
            for fd in stdinPipe + stdoutPipe + stderrPipe where fd >= 0 { close(fd) }
            if let temporary { try? FileManager.default.removeItem(at: temporary) }
            return .failed(code)
        }
        if spec.interactive { guard openPipe(&stdinPipe) == 0 else { throw abandon(errno) } }
        guard openPipe(&stdoutPipe) == 0, openPipe(&stderrPipe) == 0 else { throw abandon(errno) }

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        if spec.interactive {
            posix_spawn_file_actions_adddup2(&actions, stdinPipe[0], 0)
        } else {
            posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        }
        posix_spawn_file_actions_adddup2(&actions, stdoutPipe[1], 1)
        posix_spawn_file_actions_adddup2(&actions, stderrPipe[1], 2)
        #if compiler(>=6.2)
        if #available(macOS 26, *) {
            posix_spawn_file_actions_addchdir(&actions, cwd.path)
        } else {
            posix_spawn_file_actions_addchdir_np(&actions, cwd.path)
        }
        #else
        posix_spawn_file_actions_addchdir_np(&actions, cwd.path)
        #endif

        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        // New process group (pgid = child pid) so the whole tree can be signalled; close every other fd.
        // An ignored or blocked signal survives exec. The parent ignores SIGINT/SIGTERM/SIGHUP to
        // handle them itself, so the child gets the defaults and an empty mask back, or it would
        // sit out `terminate` until SIGKILL.
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT
            | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK))
        posix_spawnattr_setpgroup(&attributes, 0)
        var defaults = sigset_t()
        sigemptyset(&defaults)
        for number in [SIGINT, SIGTERM, SIGHUP, SIGPIPE] { sigaddset(&defaults, number) }
        posix_spawnattr_setsigdefault(&attributes, &defaults)
        var mask = sigset_t()
        sigemptyset(&mask)
        posix_spawnattr_setsigmask(&attributes, &mask)

        let argv = ([spec.executable.path] + spec.arguments).map { strdup($0) } + [nil]
        let envp = spec.environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { argv.forEach { free($0) }; envp.forEach { free($0) } }

        var pid: pid_t = 0
        let result = posix_spawn(&pid, spec.executable.path, &actions, &attributes, argv, envp)
        guard result == 0 else { throw abandon(result) }
        for fd in [stdinPipe[0], stdoutPipe[1], stderrPipe[1]] where fd >= 0 { close(fd) }
        if spec.interactive {
            // Writing to a child that already exited must return EPIPE, not kill the app.
            _ = fcntl(stdinPipe[1], F_SETNOSIGPIPE, 1)
        }
        let child = ChildProcess(pid: pid, stdin: stdinPipe[1], stdout: stdoutPipe[0], stderr: stderrPipe[0], cwd: cwd,
                                 temporary: temporary, registry: registry, keepsLines: spec.interactive)
        registry.add(child)
        registered = true
        return child
    }

    private init(pid: pid_t, stdin: Int32, stdout: Int32, stderr: Int32, cwd: URL, temporary: URL?,
                 registry: ChildRegistry, keepsLines: Bool) {
        self.pid = pid
        self.keepsLines = keepsLines
        self.registry = registry
        self.stdinFD = stdin
        self.workingDirectory = cwd
        self.temporaryDirectory = temporary
        for fd in [stdout, stderr] { _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK) }
        stdoutSource = makeReader(stdout) { [weak self] data in self?.receiveStdout(data) }
        stderrSource = makeReader(stderr) { [weak self] data in self?.receiveStderr(data) }
        let exit = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: queue)
        exit.setEventHandler { [weak self] in self?.reap(blocking: false) }
        exitSource = exit
        exit.resume()
        // The child may have exited before the source was armed.
        queue.async { [weak self] in self?.reap(blocking: false) }
    }

    private func makeReader(_ fd: Int32, _ handle: @escaping (Data?) -> Void) -> DispatchSourceRead {
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        var buffer = [UInt8](repeating: 0, count: 64 << 10)
        // One read per event: the source fires again while data is pending, and other work on the queue gets a turn.
        source.setEventHandler {
            let count = read(fd, &buffer, buffer.count)
            if count > 0 { handle(Data(buffer[0..<count])); return }
            if count == 0 || (errno != EAGAIN && errno != EINTR) { handle(nil); source.cancel() }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        return source
    }

    // MARK: Output

    private func receiveStdout(_ data: Data?) {
        lock.lock()
        guard let data else {
            // An unterminated last line is incomplete: it does not count as a line.
            stdoutClosed = true
            partial = Data()
            let waiter = takeLineWaiter()
            lock.unlock()
            waiter?.resume(returning: .eof)
            return
        }
        guard keepsLines else {
            if collected.count + data.count <= Self.maxCollected { collected.append(data) } else { collectedOverflow = true }
            lock.unlock()
            return
        }
        var start = data.startIndex
        while let newline = data[start...].firstIndex(of: 0x0A) {
            let piece = data[start..<newline]
            if droppingLongLine {
                droppingLongLine = false
            } else if partial.count + piece.count <= Self.maxLine {
                let line = partial + piece
                // Bounded queue: lines past the cap are dropped; the caller's deadline still ends the wait.
                if !line.isEmpty && queuedBytes + line.count <= Self.maxCollected {
                    lines.append(line)
                    queuedBytes += line.count
                }
            }
            partial = Data()
            start = data.index(after: newline)
        }
        let rest = data[start...]
        if !droppingLongLine {
            if partial.count + rest.count > Self.maxLine { partial = Data(); droppingLongLine = true } else { partial.append(rest) }
        }
        var delivery: (CheckedContinuation<LineEvent, Never>, Data)?
        if !lines.isEmpty, let waiter = takeLineWaiter() { delivery = (waiter, popLine()) }
        lock.unlock()
        if let (waiter, line) = delivery { waiter.resume(returning: .line(line)) }
    }

    private func receiveStderr(_ data: Data?) {
        guard let data else { return }
        lock.lock()
        stderrTail.append(data)
        if stderrTail.count > Self.stderrTailSize { stderrTail = stderrTail.suffix(Self.stderrTailSize) }
        lock.unlock()
    }

    private func popLine() -> Data {
        let line = lines.removeFirst()
        queuedBytes -= line.count
        return line
    }

    private func takeLineWaiter() -> CheckedContinuation<LineEvent, Never>? {
        defer { lineWaiter = nil }
        return lineWaiter?.continuation
    }

    /// The next complete stdout line, `.eof` once stdout closed, or `.timedOut` at the deadline.
    public func nextLine(until deadline: DispatchTime) async -> LineEvent {
        await withCheckedContinuation { continuation in
            if DispatchTime.now() >= deadline {
                continuation.resume(returning: .timedOut)
                return
            }
            lock.lock()
            if !lines.isEmpty {
                let line = popLine()
                lock.unlock()
                continuation.resume(returning: .line(line))
                return
            }
            if stdoutClosed || terminated {
                lock.unlock()
                continuation.resume(returning: .eof)
                return
            }
            waiterSerial += 1
            let id = waiterSerial
            lineWaiter = (id, continuation)
            lock.unlock()
            timers.asyncAfter(deadline: deadline) { [weak self] in
                guard let self else { return }
                self.lock.lock()
                guard let waiter = self.lineWaiter, waiter.id == id else { self.lock.unlock(); return }
                self.lineWaiter = nil
                self.lock.unlock()
                waiter.continuation.resume(returning: .timedOut)
            }
        }
    }

    /// Writes one line to stdin. False when the child is gone or stdin is not a pipe.
    @discardableResult
    public func send(_ line: String) -> Bool {
        lock.lock()
        let fd = stdinFD
        lock.unlock()
        guard fd >= 0 else { return false }
        var bytes = Array((line + "\n").utf8)
        var offset = 0
        while offset < bytes.count {
            let written = bytes.withUnsafeMutableBytes { write(fd, $0.baseAddress! + offset, $0.count - offset) }
            if written < 0 { if errno == EINTR { continue }; return false }
            offset += written
        }
        return true
    }

    /// The child sees the end of its input.
    func closeInput() {
        let fd = lock.withLock { () -> Int32 in
            defer { stdinFD = -1 }
            return stdinFD
        }
        if fd >= 0 { close(fd) }
    }

    // MARK: Exit

    public struct Collected: Sendable {
        public var stdout: Data
        public var overflow: Bool
        public var exitStatus: Int32
        public var stderrTail: String
    }

    /// Waits for the child to exit (or the deadline), then returns all stdout. Nil on timeout.
    public func collect(until deadline: DispatchTime) async -> Collected? {
        guard await waitForExit(until: deadline) else { return nil }
        // Give the readers a moment to drain what the child wrote just before exiting.
        let drainUntil = DispatchTime.now() + 0.3
        while DispatchTime.now() < drainUntil {
            if lock.withLock({ stdoutClosed }) { break }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return lock.withLock {
            Collected(stdout: collected, overflow: collectedOverflow, exitStatus: exitStatus ?? -1,
                      stderrTail: String(decoding: stderrTail, as: UTF8.self))
        }
    }

    public var stderrText: String {
        lock.lock(); defer { lock.unlock() }
        return String(decoding: stderrTail, as: UTF8.self)
    }

    /// True if the child exited before the deadline.
    public func waitForExit(until deadline: DispatchTime) async -> Bool {
        let exited: Bool = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            lock.lock()
            if exitStatus != nil { lock.unlock(); continuation.resume(returning: true); return }
            let box = OnceBox(continuation)
            exitWaiters.append(box)
            lock.unlock()
            timers.asyncAfter(deadline: deadline) { box.resume(false) }
        }
        return exited
    }

    private func reap(blocking: Bool) {
        var status: Int32 = 0
        let result = waitpid(pid, &status, blocking ? 0 : WNOHANG)
        guard result == pid else { return }
        lock.lock()
        exitStatus = Self.exitCode(status)
        let waiters = exitWaiters
        exitWaiters = []
        lock.unlock()
        exitSource?.cancel()
        waiters.forEach { $0.resume(true) }
    }

    private static func exitCode(_ status: Int32) -> Int32 {
        let signal = status & 0x7F
        return signal == 0 ? (status >> 8) & 0xFF : 128 + signal
    }

    /// SIGTERM to the group, SIGKILL after `grace`, reap, close pipes, remove a temporary working directory.
    /// A second caller waits for the first one to finish.
    public func terminate(grace: TimeInterval = 2) async {
        let task: Task<Void, Never> = lock.withLock {
            if let termination { return termination }
            let fd = stdinFD
            let waiter = takeLineWaiter()
            terminated = true
            stdinFD = -1
            let task = Task { await self.stop(stdin: fd, waiter: waiter, grace: grace) }
            termination = task
            return task
        }
        await task.value
    }

    private func stop(stdin fd: Int32, waiter: CheckedContinuation<LineEvent, Never>?, grace: TimeInterval) async {
        waiter?.resume(returning: .eof)
        if fd >= 0 { close(fd) }

        if !(await waitForExit(until: .now())) {
            kill(-processGroup, SIGTERM)
            if !(await waitForExit(until: .now() + grace)) {
                kill(-processGroup, SIGKILL)
                queue.sync { reap(blocking: true) }
            }
        }
        // Whatever the leader left behind in its group (a grandchild holding a pipe) goes too.
        kill(-processGroup, SIGKILL)
        stdoutSource?.cancel()
        stderrSource?.cancel()
        removeTemporaryDirectory()
        registry.remove(self)
    }

    fileprivate func removeTemporaryDirectory() {
        if let temporaryDirectory { try? FileManager.default.removeItem(at: temporaryDirectory) }
    }
}

/// Resumes a continuation at most once, from whichever side comes first.
private final class OnceBox: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Bool, Never>?
    init(_ continuation: CheckedContinuation<Bool, Never>) { self.continuation = continuation }
    func resume(_ value: Bool) {
        lock.lock()
        let pending = continuation
        continuation = nil
        lock.unlock()
        pending?.resume(returning: value)
    }
}

/// Every live child, so quitting can stop them all (SPEC §4).
public final class ChildRegistry: @unchecked Sendable {
    public static let shared = ChildRegistry()
    public init() {}
    private let lock = NSLock()
    private var children: [pid_t: ChildProcess] = [:]
    private var launching = 0
    private var closing = false

    func beginLaunch() -> Bool {
        lock.withLock {
            guard !closing else { return false }
            launching += 1
            return true
        }
    }

    func endLaunch() {
        lock.withLock { launching -= 1 }
    }

    /// Registers a launched child and ends its launch. A child that finishes launching after
    /// shutdown began is killed at once.
    func add(_ child: ChildProcess) {
        let late = lock.withLock {
            children[child.pid] = child
            launching -= 1
            return closing
        }
        if late { kill(-child.pid, SIGKILL) }
    }

    func remove(_ child: ChildProcess) {
        lock.lock(); children[child.pid] = nil; lock.unlock()
    }

    public var livePIDs: [pid_t] {
        lock.lock(); defer { lock.unlock() }
        return Array(children.keys)
    }

    /// Immediate SIGKILL to every live group, for an exit that cannot wait (Ctrl-C in the CLI).
    /// A launch under way gets up to a second to register, or its child would outlive the exit.
    public func killAll() {
        lock.withLock { closing = true }
        for _ in 0..<1000 where lock.withLock({ launching > 0 }) { usleep(1000) }
        let all = lock.withLock { Array(children.values) }
        for child in all {
            kill(-child.pid, SIGKILL)
            child.removeTemporaryDirectory()
        }
    }

    /// Refuses new launches, waits for launches in progress to register, then stops every child.
    public func terminateAll(grace: TimeInterval = 2) async {
        lock.withLock { closing = true }
        for _ in 0..<200 where lock.withLock({ launching > 0 }) {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        let all = lock.withLock { Array(children.values) }
        await withTaskGroup(of: Void.self) { group in
            for child in all { group.addTask { await child.terminate(grace: grace) } }
        }
    }
}
