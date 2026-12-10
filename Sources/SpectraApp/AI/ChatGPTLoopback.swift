import Foundation
import Network

/// A short-lived, loopback-only OAuth callback. It never listens on Wi-Fi or Ethernet.
@MainActor
final class ChatGPTLoopback {
    private var listener: NWListener?
    private var ready: CheckedContinuation<URL, Error>?
    private var callback: CheckedContinuation<URL, Error>?
    private var result: Result<URL, Error>?
    private var connections: [NWConnection] = []
    private var timeout: Task<Void, Never>?
    private var attempt: ChatGPTAuthorizationAttempt?

    func start() async throws -> URL {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        self.listener = listener
        listener.newConnectionHandler = { [weak self] connection in
            Task { @MainActor in self?.accept(connection) }
        }
        listener.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in
                guard let self else { return }
                switch state {
                case .ready:
                    guard let port = self.listener?.port,
                          let url = URL(string: "http://127.0.0.1:\(port.rawValue)/auth/callback") else {
                        self.cancel(); return
                    }
                    self.ready?.resume(returning: url)
                    self.ready = nil
                case .failed:
                    self.cancel()
                default: break
                }
            }
        }
        timeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(180)) } catch { return }
            self?.finish(.failure(ChatGPTAuthError.timedOut))
        }
        return try await withCheckedThrowingContinuation { continuation in
            ready = continuation
            listener.start(queue: .main)
        }
    }

    func prepare(_ attempt: ChatGPTAuthorizationAttempt) { self.attempt = attempt }

    func wait() async throws -> URL {
        if let result { return try result.get() }
        return try await withCheckedThrowingContinuation { callback = $0 }
    }

    func cancel() { finish(.failure(ChatGPTAuthError.cancelled)) }

    private func finish(_ outcome: Result<URL, Error>) {
        guard result == nil else { return }
        result = outcome
        if case .failure(let error) = outcome { ready?.resume(throwing: error) }
        ready = nil
        callback?.resume(with: outcome)
        callback = nil
        timeout?.cancel()
        timeout = nil
        listener?.cancel()
        listener = nil
        for connection in connections { connection.cancel() }
        connections.removeAll()
    }

    private func accept(_ connection: NWConnection) {
        guard connections.count < 8, result == nil else { connection.cancel(); return }
        connections.append(connection)
        connection.start(queue: .main)
        receive(connection, collected: Data())
    }

    private func receive(_ connection: NWConnection, collected: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, complete, error in
            Task { @MainActor in
                guard let self else { connection.cancel(); return }
                let accumulated = collected + (data ?? Data())
                if accumulated.count > 16_384 { self.reply(connection, accepted: false); return }
                if let text = String(data: accumulated, encoding: .utf8), text.contains("\r\n\r\n") {
                    guard let attempt = self.attempt,
                          let url = Self.callbackURL(request: text, redirectURI: attempt.redirectURI) else {
                        self.reply(connection, accepted: false); return
                    }
                    do {
                        _ = try attempt.callback(url)
                        self.reply(connection, accepted: true, outcome: .success(url))
                    } catch ChatGPTAuthError.cancelled {
                        self.reply(connection, accepted: true, outcome: .failure(ChatGPTAuthError.cancelled))
                    } catch {
                        // Unrelated or forged requests do not consume the pending attempt.
                        self.reply(connection, accepted: false)
                    }
                } else if complete || error != nil {
                    self.reply(connection, accepted: false)
                } else {
                    self.receive(connection, collected: accumulated)
                }
            }
        }
    }

    static func callbackURL(request: String, redirectURI: URL) -> URL? {
        let lines = request.components(separatedBy: "\r\n")
        let first = lines.first?.split(separator: " ").map(String.init) ?? []
        guard first.count == 3, first[0] == "GET", first[1].hasPrefix("/auth/callback?"),
              first[2] == "HTTP/1.1", let port = redirectURI.port else { return nil }
        let hosts = lines.dropFirst().filter { $0.lowercased().hasPrefix("host:") }
        guard hosts.count == 1,
              hosts[0].dropFirst(5).trimmingCharacters(in: .whitespaces) == "127.0.0.1:\(port)",
              let url = URL(string: "http://127.0.0.1:\(port)" + first[1]) else { return nil }
        return url
    }

    private func reply(_ connection: NWConnection, accepted: Bool, outcome: Result<URL, Error>? = nil) {
        let body = accepted ? "Return to Spectra to finish connecting your ChatGPT account." : "Invalid sign-in callback."
        let response = "HTTP/1.1 \(accepted ? "200 OK" : "400 Bad Request")\r\nContent-Type: text/plain; charset=utf-8\r\nCache-Control: no-store\r\nConnection: close\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)"
        connection.send(content: Data(response.utf8), completion: .contentProcessed { [weak self] _ in
            Task { @MainActor in
                connection.cancel()
                self?.connections.removeAll { $0 === connection }
                if let outcome { self?.finish(outcome) }
            }
        })
    }
}
