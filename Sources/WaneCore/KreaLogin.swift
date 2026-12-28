import Foundation
import Network

/// Connect and Disconnect in Settings (SPEC §3.8): the browser signs in at Krea and hands a one-time
/// code to this Mac; WaneBar never sees a password.
public struct KreaLogin: Sendable {
    public enum Failure: Error, Equatable, Sendable {
        case cancelled, denied, timedOut, failed, notSaved

        public var message: String? {
            switch self {
            case .cancelled: nil
            case .denied: "Krea did not grant access."
            case .timedOut: "The sign-in was not finished in time."
            case .failed: "Krea sign-in failed. Try again."
            case .notSaved: "Could not save the login in Keychain."
            }
        }
    }

    var paths: Paths
    var keychain: KreaKeychain
    var patience: TimeInterval
    var send: HTTP.Send

    public init(paths: Paths = .standard) {
        self.init(paths: paths, security: KreaKeychain(paths: paths).security)
    }

    init(paths: Paths, security: URL, patience: TimeInterval = 300, send: @escaping HTTP.Send = { await HTTP.send($0) }) {
        self.paths = paths
        self.keychain = KreaKeychain(paths: paths, security: security)
        self.patience = patience
        self.send = send
    }

    /// Cancel the task to stop waiting for the browser.
    public func connect(open: @Sendable (URL) async -> Void) async -> Failure? {
        let state = KreaOAuth.random(), verifier = KreaOAuth.random()
        guard let callback = LoopbackCallback(state: state), let port = await callback.start() else { return .failed }
        defer { callback.stop() }
        let redirect = "http://127.0.0.1:\(port)/callback"

        guard let (body, response) = await ask(KreaOAuth.registration(redirect: redirect)),
              [200, 201].contains(response.statusCode),
              let client = JSON.object(body)?["client_id"] as? String else { return Task.isCancelled ? .cancelled : .failed }
        if Task.isCancelled { return .cancelled }
        await open(KreaOAuth.authorization(client: client, redirect: redirect, state: state, verifier: verifier))

        let code: String
        switch await callback.code(within: patience) {
        case .failure(let failure): return failure
        case .success(let value): code = value
        }
        let answer = await ask(KreaOAuth.exchange(code: code, client: client, redirect: redirect, verifier: verifier))
        guard case .success(let tokens) = KreaOAuth.tokens(answer, client: client, refresh: nil, now: Date()) else {
            return Task.isCancelled ? .cancelled : .failed
        }
        let saved = await locked { Task.isCancelled ? false : await keychain.save(tokens, until: .now() + 10) }
        if saved == true { return nil }
        return Task.isCancelled ? .cancelled : .notSaved
    }

    public func disconnect() async -> Bool {
        await locked { await keychain.delete(until: .now() + 10) } == true
    }

    /// A check that is renewing the login must not write the old one back afterwards.
    private func locked(_ body: () async -> Bool) async -> Bool? {
        guard let lock = await ProviderLock.acquire(.krea, in: paths.lockDirectory, until: .now() + 30) else { return nil }
        defer { lock.release() }
        return await body()
    }

    private func ask(_ request: URLRequest) async -> (Data, HTTPURLResponse)? {
        var request = request
        request.timeoutInterval = 20
        return await send(request)
    }
}

/// A web server for one answer, reachable only from this Mac. Anything but the callback with the
/// right `state` gets a 404 and changes nothing.
final class LoopbackCallback: Sendable {
    private typealias Answer = Result<String, KreaLogin.Failure>
    private let state: String
    private let listener: NWListener
    private let queue = DispatchQueue(label: "wane.krea.callback")
    private let answers: AsyncStream<Answer>
    private let answer: AsyncStream<Answer>.Continuation

    init?(state: String) {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        guard let listener = try? NWListener(using: parameters) else { return nil }
        self.listener = listener
        self.state = state
        (answers, answer) = AsyncStream.makeStream(of: Answer.self)
    }

    func start() async -> UInt16? {
        let (states, update) = AsyncStream.makeStream(of: Bool.self)
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready: update.yield(true)
            case .failed, .cancelled: update.yield(false)
            default: break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return connection.cancel() }
            connection.start(queue: queue)
            receive(connection, Data())
        }
        listener.start(queue: queue)
        for await ready in states { return ready ? listener.port?.rawValue : nil }
        return nil
    }

    func stop() {
        listener.cancel()
        answer.finish()
    }

    func code(within patience: TimeInterval) async -> Result<String, KreaLogin.Failure> {
        let timer = Task { [answer] in
            try await Task.sleep(nanoseconds: UInt64(patience * 1e9))
            answer.yield(.failure(.timedOut))
        }
        defer { timer.cancel() }
        for await answer in answers { return answer }
        return .failure(.cancelled)
    }

    private func receive(_ connection: NWConnection, _ earlier: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, isComplete, error in
            guard let self else { return connection.cancel() }
            let request = earlier + (data ?? Data())
            guard let end = request.firstRange(of: Data("\r\n".utf8)) else {
                if isComplete || error != nil || request.count > 8192 { connection.cancel() } else { receive(connection, request) }
                return
            }
            let result = parse(String(decoding: request[..<end.lowerBound], as: UTF8.self))
            let status = result == nil ? "404 Not Found" : "200 OK"
            let text = switch result {
            case .success: "Signed in at Krea. You can close this tab and return to WaneBar."
            case .failure: "Krea did not grant access. You can close this tab."
            case nil: "Not found."
            }
            let reply = "HTTP/1.1 \(status)\r\nContent-Type: text/plain; charset=utf-8\r\nContent-Length: \(text.utf8.count)\r\n"
                + "Cache-Control: no-store\r\nConnection: close\r\n\r\n\(text)"
            connection.send(content: Data(reply.utf8), completion: .contentProcessed { _ in
                connection.cancel()
                if let result { self.answer.yield(result) }
            })
        }
    }

    /// `GET /callback?code=…&state=… HTTP/1.1`
    private func parse(_ line: String) -> Answer? {
        let parts = line.split(separator: " ")
        guard parts.count == 3, parts[0] == "GET", let url = URLComponents(string: "http://127.0.0.1\(parts[1])"),
              url.path == "/callback" else { return nil }
        func value(_ name: String) -> String? { url.queryItems?.first { $0.name == name }?.value }
        guard value("state") == state else { return nil }
        if value("error") != nil { return .failure(.denied) }
        return value("code").map { .success($0) }
    }
}
