// SPDX-License-Identifier: MIT
// Copyright (c) 2026 TrueHeading Digital. See LICENSE.

import Foundation
import Network

/// A tiny HTTP server on this Mac only (127.0.0.1), for what a stub can't show: sign-in,
/// redirects, dropped connections and silence.
final class LoopbackServer: @unchecked Sendable {
    struct Reply: Sendable {
        var status = 200
        var headers: [String: String] = [:]
        var body = ""
        /// Keep the connection open and silent after the body instead of closing it.
        var staysOpen = false

        static func events(_ body: String, staysOpen: Bool = false) -> Reply {
            Reply(headers: ["Content-Type": "text/event-stream"], body: body, staysOpen: staysOpen)
        }
    }

    private let listener: NWListener
    private let queue = DispatchQueue(label: "LoopbackServer")
    private let lock = NSLock()
    private let handler: @Sendable (_ request: String, _ number: Int) -> Reply
    private var received: [String] = []
    private var connections: [NWConnection] = []

    /// - Parameter handler: gets the raw request (request line and headers) and its number, from 1.
    init(_ handler: @escaping @Sendable (_ request: String, _ number: Int) -> Reply) async throws {
        self.handler = handler
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] in self?.accept($0) }
        let states = AsyncStream<NWListener.State> { continuation in
            listener.stateUpdateHandler = { continuation.yield($0) }
        }
        listener.start(queue: queue)
        for await state in states {
            if case .ready = state { break }
            if case .failed(let error) = state { throw error }
        }
    }

    var url: URL { URL(string: "http://127.0.0.1:\(listener.port?.rawValue ?? 0)")! }
    var requests: [String] { lock.withLock { received } }

    func stop() {
        listener.cancel()
        lock.withLock { connections }.forEach { $0.cancel() }
    }

    private func accept(_ connection: NWConnection) {
        lock.withLock { connections.append(connection) }
        connection.start(queue: queue)
        read(connection, soFar: Data())
    }

    private func read(_ connection: NWConnection, soFar: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isDone, error in
            guard let self else { return }
            let all = soFar + (data ?? Data())
            let text = String(decoding: all, as: UTF8.self)
            if text.contains("\r\n\r\n") {
                self.answer(connection, text)
            } else if isDone || error != nil {
                connection.cancel()
            } else {
                self.read(connection, soFar: all)
            }
        }
    }

    private func answer(_ connection: NWConnection, _ request: String) {
        let number = lock.withLock { received.append(request); return received.count }
        let reply = handler(request, number)
        var head = "HTTP/1.1 \(reply.status) Test\r\nConnection: close\r\n"
        for (name, value) in reply.headers { head += "\(name): \(value)\r\n" }
        connection.send(content: Data((head + "\r\n" + reply.body).utf8), completion: .contentProcessed { _ in
            if !reply.staysOpen { connection.cancel() }
        })
    }
}
