import Darwin
import Foundation

/// One request per provider across processes (SPEC §1.3): the app and the `wane` CLI take the
/// same `flock` before starting a provider's CLI.
public final class ProviderLock: @unchecked Sendable {
    private let lock = NSLock()
    private var fd: Int32

    private init(fd: Int32) {
        self.fd = fd
    }

    /// Waits for the lock until the deadline; nil if another holder keeps it that long or the task is cancelled.
    public static func acquire(_ provider: Provider, in directory: URL, until deadline: DispatchTime) async -> ProviderLock? {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let path = directory.appendingPathComponent("\(provider.rawValue).lock").path
        let fd = open(path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return nil }
        while true {
            if flock(fd, LOCK_EX | LOCK_NB) == 0 { return ProviderLock(fd: fd) }
            guard errno == EWOULDBLOCK || errno == EINTR, DispatchTime.now() < deadline, !Task.isCancelled else { close(fd); return nil }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
    }

    public func release() {
        let held = lock.withLock { () -> Int32 in
            defer { fd = -1 }
            return fd
        }
        guard held >= 0 else { return }
        flock(held, LOCK_UN)
        close(held)
    }

    deinit { release() }
}
