// SPDX-License-Identifier: MIT
// Copyright (c) 2026 TrueHeading Digital. See LICENSE.

import Foundation

/// Subscribes to an ESPHome device's `GET /events` (Server-Sent Events) and keeps it alive.
///
/// - Reconnects with exponential backoff after errors, device reboots or a closed stream.
/// - Treats 30 s of silence as a dead connection (devices send regular pings).
/// - After each (re)connect the device re-sends every entity's state, so consumers can
///   simply merge `state` events onto what they have.
public struct ESPHomeEventStream: Sendable {
    /// Reconnect and watchdog settings.
    public struct Policy: Sendable {
        /// First retry delay; doubles each failure up to `maxDelay`. The device's `retry:` hint
        /// is used as the minimum when present.
        public var initialDelay: Duration
        /// Longest wait between retries.
        public var maxDelay: Duration
        /// Silence longer than this counts as a dead connection.
        public var idleTimeout: TimeInterval
        /// `nil` retries forever (until the consumer stops iterating).
        public var maxAttempts: Int?

        public init(initialDelay: Duration = .seconds(1), maxDelay: Duration = .seconds(30),
                    idleTimeout: TimeInterval = 30, maxAttempts: Int? = nil) {
            self.initialDelay = initialDelay; self.maxDelay = maxDelay
            self.idleTimeout = idleTimeout; self.maxAttempts = maxAttempts
        }
    }

    /// What `updates()` yields: connection changes and events.
    public enum Update: Sendable, Equatable {
        /// Connected (or reconnected). A burst of every entity's state follows.
        case connected
        case event(ESPHomeEvent)
        /// Lost the connection; the stream will retry after `retryIn` unless attempts ran out.
        case disconnected(reason: String, retryIn: Duration?)
    }

    let url: URL
    let authorization: String?
    let policy: Policy

    public init(url: URL, authorization: String? = nil, policy: Policy = .init()) {
        self.url = url; self.authorization = authorization; self.policy = policy
    }

    /// Connects and yields updates until the consumer stops iterating (or retries run out).
    public func updates() -> AsyncStream<Update> {
        AsyncStream { continuation in
            let task = Task { await run(continuation) }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func run(_ out: AsyncStream<Update>.Continuation) async {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = policy.idleTimeout   // idle time between bytes
        config.timeoutIntervalForResource = 60 * 60 * 24 * 7
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }

        var failures = 0
        var serverRetry: Duration?
        while !Task.isCancelled {
            var reason = "Stream ended"
            do {
                var request = URLRequest(url: url)
                request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                if let authorization { request.setValue(authorization, forHTTPHeaderField: "Authorization") }
                let (bytes, response) = try await session.bytes(for: request)
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard status == 200 else { throw ESPHomeError.http(status: status, path: url.path) }
                out.yield(.connected)
                failures = 0
                var parser = SSEParser()
                for try await byte in bytes {
                    guard let message = parser.feed(byte: byte) else { continue }
                    if let ms = message.retry { serverRetry = .milliseconds(ms) }
                    out.yield(.event(ESPHomeEvent(message)))
                }
            } catch is CancellationError {
                break
            } catch let error as URLError where error.code == .cancelled {
                if Task.isCancelled { break }
                reason = error.localizedDescription
            } catch {
                reason = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
            }
            if Task.isCancelled { break }
            failures += 1
            if let max = policy.maxAttempts, failures >= max {
                out.yield(.disconnected(reason: reason, retryIn: nil))
                break
            }
            let delay = ESPHomeEventStream.backoff(failures: failures, policy: policy, serverHint: serverRetry)
            out.yield(.disconnected(reason: reason, retryIn: delay))
            try? await Task.sleep(for: delay)
        }
        out.finish()
    }

    /// `initialDelay × 2^(failures−1)`, capped at `maxDelay`, never below the server's hint
    /// (Devices can send a long `retry:` hint, which we cap rather than obey blindly:
    /// a garage app should reconnect faster than 30 s after a Wi-Fi blip).
    static func backoff(failures: Int, policy: Policy, serverHint: Duration?) -> Duration {
        let exp = policy.initialDelay * Int(pow(2, Double(max(0, min(failures - 1, 16)))))
        let capped = min(exp, policy.maxDelay)
        guard let serverHint else { return capped }
        return min(max(capped, min(serverHint, policy.initialDelay * 4)), policy.maxDelay)
    }
}
