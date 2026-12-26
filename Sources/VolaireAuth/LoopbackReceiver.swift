import Foundation
import Network

/// A one-shot HTTP listener on 127.0.0.1 with a port chosen by the system.
struct LoopbackReceiver: Sendable {
    typealias Interpreter = @Sendable (_ query: String) -> AuthorizationCallback?

    private static let path = "/auth/callback"
    private static let maximumRequest = 16 * 1024

    let port: UInt16
    private let listener: NWListener
    private let callbacks: AsyncThrowingStream<AuthorizationCallback, any Error>

    var redirectURI: String { "http://127.0.0.1:\(port)\(Self.path)" }

    static func start(_ interpret: @escaping Interpreter) async throws -> LoopbackReceiver {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        guard let listener = try? NWListener(using: parameters)
        else { throw PlanSignInError.callbackUnavailable }

        let queue = DispatchQueue(label: "app.volaire.auth.callback")
        let (callbacks, results) = AsyncThrowingStream<AuthorizationCallback, any Error>.makeStream()
        let (states, stateChanges) = AsyncStream<NWListener.State>.makeStream()
        listener.stateUpdateHandler = { state in
            stateChanges.yield(state)
            if case .failed = state { results.finish(throwing: PlanSignInError.callbackUnavailable) }
        }
        listener.newConnectionHandler = { [weak listener] connection in
            guard let port = listener?.port?.rawValue else { return connection.cancel() }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + 10) { connection.cancel() }
            receive(connection, Data()) { request in
                guard let query = callbackQuery(request, port: port), let callback = interpret(query)
                else { return false }
                results.yield(callback)
                results.finish()
                return true
            }
        }
        listener.start(queue: queue)

        for await state in states {
            switch state {
            case .ready:
                guard let port = listener.port?.rawValue else { break }
                return LoopbackReceiver(port: port, listener: listener, callbacks: callbacks)
            case .setup: continue
            default: break
            }
            break
        }
        listener.cancel()
        try Task.checkCancellation()
        throw PlanSignInError.callbackUnavailable
    }

    func stop() { listener.cancel() }

    func callback(within timeout: Duration) async throws -> AuthorizationCallback {
        try await withThrowingTaskGroup(of: AuthorizationCallback.self) { group in
            group.addTask {
                for try await callback in callbacks { return callback }
                throw CancellationError()
            }
            group.addTask {
                try await Task.sleep(for: timeout)
                throw PlanSignInError.timedOut
            }
            defer { group.cancelAll() }
            return try await group.next()!
        }
    }

    private static func receive(
        _ connection: NWConnection, _ buffer: Data, accept: @escaping @Sendable (Data) -> Bool
    ) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { data, _, ended, error in
            let buffer = buffer + (data ?? Data())
            if buffer.range(of: Data("\r\n\r\n".utf8)) != nil {
                connection.send(content: response(accepted: accept(buffer)), completion: .contentProcessed { _ in
                    connection.cancel()
                })
            } else if ended || error != nil || buffer.count > maximumRequest {
                connection.cancel()
            } else {
                receive(connection, buffer, accept: accept)
            }
        }
    }

    /// Returns the query of a well-formed callback request. The Host check stops a web page
    /// from reaching the port through a rebound DNS name.
    static func callbackQuery(_ request: Data, port: UInt16) -> String? {
        let lines = String(decoding: request, as: UTF8.self).components(separatedBy: "\r\n")
        let hosts = lines.dropFirst().prefix { !$0.isEmpty }
            .filter { $0.lowercased().hasPrefix("host:") }
            .map { $0.dropFirst(5).trimmingCharacters(in: .whitespaces) }
        let start = lines[0].components(separatedBy: " ")
        guard hosts == ["127.0.0.1:\(port)"], start.count == 3, start[0] == "GET",
              start[2].hasPrefix("HTTP/1."), start[1].hasPrefix(path + "?")
        else { return nil }
        return String(start[1].dropFirst(path.count + 1))
    }

    /// The page cannot claim success because the code has not been exchanged yet.
    private static func response(accepted: Bool) -> Data {
        let body = accepted
            ? "<!doctype html><meta charset=utf-8><title>Volaire</title><p>Return to Volaire to finish signing in. You can close this tab."
            : "<!doctype html><meta charset=utf-8><title>Volaire</title><p>Not found."
        return Data("""
        HTTP/1.1 \(accepted ? "200 OK" : "404 Not Found")\r
        Content-Type: text/html; charset=utf-8\r
        Content-Length: \(body.utf8.count)\r
        Cache-Control: no-store\r
        Referrer-Policy: no-referrer\r
        Content-Security-Policy: default-src 'none'\r
        Connection: close\r
        \r
        \(body)
        """.utf8)
    }
}
