// SPDX-License-Identifier: MIT
// Copyright (c) 2026 TrueHeading Digital. See LICENSE.

import Foundation
import os
import Testing
@testable import LocalWire

private let door = EntityID(domain: "cover", name: "Garage Door")
private let doorIsOpen = "event: state\r\ndata: {\"id\":\"cover/Garage Door\",\"state\":\"OPEN\"}\r\n\r\n"

@Suite(.timeLimit(.minutes(1))) struct SignInTests {
    /// Asks for a sign-in until the request has an `Authorization` header.
    private func server(challenge: String, then reply: LoopbackServer.Reply) async throws -> LoopbackServer {
        try await LoopbackServer { request, _ in
            request.lowercased().contains("authorization:") ? reply
                : .init(status: 401, headers: ["WWW-Authenticate": challenge])
        }
    }

    private let digest = #"Digest realm="device", qop="auth", nonce="abc123""#

    @Test func digestSignsInWithoutSendingThePassword() async throws {
        let server = try await self.server(challenge: digest, then: .init())
        defer { server.stop() }
        let client = ESPHomeClient(baseURL: server.url, username: "admin", password: "hunter2")
        try await client.openCover(door)

        let requests = server.requests
        #expect(requests.count == 2)
        #expect(requests.allSatisfy { $0.hasPrefix("POST /cover/Garage%20Door/open ") })
        #expect(requests.last?.contains("Digest ") == true)
        let basic = Data("admin:hunter2".utf8).base64EncodedString()
        #expect(requests.allSatisfy { !$0.contains("hunter2") && !$0.contains(basic) })
    }

    @Test func digestWorksForEvents() async throws {
        let server = try await self.server(challenge: digest, then: .events(doorIsOpen, staysOpen: true))
        defer { server.stop() }
        let client = ESPHomeClient(baseURL: server.url, username: "admin", password: "hunter2")
        var store = EntityStore()
        for await update in client.events() {
            if case .event(let event) = update { store.apply(event); break }
            if case .unauthorized = update { break }
        }
        #expect(store[door]?.state == "OPEN")
    }

    @Test func basicSignsInWhenAsked() async throws {
        let server = try await self.server(challenge: #"Basic realm="device""#, then: .init())
        defer { server.stop() }
        try await ESPHomeClient(baseURL: server.url, username: "u", password: "p").openCover(door)
        #expect(server.requests.first?.contains("dTpw") == false)
        #expect(server.requests.last?.contains("Basic dTpw") == true)
    }

    @Test func digestOnlyRefusesBasic() async throws {
        let server = try await self.server(challenge: #"Basic realm="device""#, then: .init())
        defer { server.stop() }
        let client = ESPHomeClient(baseURL: server.url, username: "u", password: "p", digestOnly: true)
        await #expect(throws: ESPHomeError.http(status: 401, path: "/cover/Garage%20Door/open")) {
            try await client.openCover(door)
        }
        #expect(server.requests.count == 1)
        #expect(server.requests.allSatisfy { !$0.contains("dTpw") })
    }

    @Test func wrongPasswordFailsAfterOneTry() async throws {
        let challenge = digest
        let server = try await LoopbackServer { _, _ in
            .init(status: 401, headers: ["WWW-Authenticate": challenge])
        }
        defer { server.stop() }
        let client = ESPHomeClient(baseURL: server.url, username: "admin", password: "wrong")
        await #expect(throws: ESPHomeError.http(status: 401, path: "/cover/Garage%20Door/open")) {
            try await client.openCover(door)
        }
        #expect(server.requests.count == 2)
        #expect(server.requests.filter { $0.lowercased().contains("authorization:") }.count == 1)
    }

    @Test func withoutAPasswordTheRequestIsSentOnce() async throws {
        let server = try await self.server(challenge: digest, then: .init())
        defer { server.stop() }
        await #expect(throws: ESPHomeError.http(status: 401, path: "/cover/Garage%20Door/open")) {
            try await ESPHomeClient(baseURL: server.url).openCover(door)
        }
        #expect(server.requests.count == 1)
    }

    @Test func eventsStopAfterAWrongPassword() async throws {
        let challenge = digest
        let server = try await LoopbackServer { _, _ in
            .init(status: 401, headers: ["WWW-Authenticate": challenge])
        }
        defer { server.stop() }
        var updates: [ESPHomeEventStream.Update] = []
        for await update in ESPHomeClient(baseURL: server.url, username: "admin", password: "wrong").events() {
            updates.append(update)
        }
        #expect(updates == [.unauthorized(status: 401)])
        #expect(server.requests.count == 2)
    }

    /// The two spellings make two headers, as from a device that offers both types.
    @Test(arguments: [true, false]) func picksDigestWhenBothAreOffered(digestOnly: Bool) async throws {
        let challenge = digest
        let server = try await LoopbackServer { request, _ in
            request.contains("Digest username=") ? .init()
                : .init(status: 401, headers: ["WWW-Authenticate": #"Basic realm="device""#, "www-authenticate": challenge])
        }
        defer { server.stop() }
        try await ESPHomeClient(baseURL: server.url, username: "u", password: "p", digestOnly: digestOnly).openCover(door)
        #expect(server.requests.allSatisfy { !$0.contains("dTpw") })
    }

    /// The device accepts only its newest nonce, and says when the one it got was too old.
    @Test func anExpiredNonceIsNotAWrongPassword() async throws {
        let server = try await LoopbackServer { request, _ in
            if request.contains(#"nonce="new""#) { return .init() }
            let isOld = request.contains(#"nonce="old""#)
            return .init(status: 401, headers: ["WWW-Authenticate": isOld
                ? #"Digest realm="device", qop="auth", nonce="new", stale=true"#
                : #"Digest realm="device", qop="auth", nonce="old""#])
        }
        defer { server.stop() }
        try await ESPHomeClient(baseURL: server.url, username: "u", password: "p").openCover(door)
        #expect(server.requests.count == 3)
    }

    /// "Too old" every time must still end.
    @Test func alwaysStaleGivesUp() async throws {
        let server = try await LoopbackServer { _, number in
            .init(status: 401, headers: ["WWW-Authenticate":
                #"Digest realm="device", qop="auth", nonce="n\#(number)", stale=true"#])
        }
        defer { server.stop() }
        await #expect(throws: ESPHomeError.http(status: 401, path: "/cover/Garage%20Door/open")) {
            try await ESPHomeClient(baseURL: server.url, username: "u", password: "p").openCover(door)
        }
        #expect(server.requests.count <= 5)
    }

    /// Each nonce works once, so the second command can't reuse the first one's.
    @Test func oneClientSignsInAgainForEachCommand() async throws {
        let used = OSAllocatedUnfairLock<Set<String>>(initialState: [])
        let server = try await LoopbackServer { request, number in
            let nonce = request.components(separatedBy: " nonce=\"").dropFirst().first?.prefix { $0 != "\"" }
            if let nonce, used.withLock({ $0.insert(String(nonce)).inserted }) { return .init() }
            return .init(status: 401, headers: ["WWW-Authenticate":
                #"Digest realm="device", qop="auth", nonce="n\#(number)""#])
        }
        defer { server.stop() }
        let client = ESPHomeClient(baseURL: server.url, username: "u", password: "p")
        for _ in 1...3 { try await client.openCover(door) }
        #expect(used.withLock { $0.count } == 3)
    }

    @Test func aCancelledRequestIsNotARefusal() async throws {
        let server = try await LoopbackServer { _, _ in .init(body: "{", staysOpen: true) }
        defer { server.stop() }
        let client = ESPHomeClient(baseURL: server.url, username: "u", password: "p")
        let task = Task { try await client.openCover(door) }
        while server.requests.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        task.cancel()
        do {
            try await task.value
            Issue.record("expected a cancellation")
        } catch {
            #expect(error is CancellationError || (error as? URLError)?.code == .cancelled)
        }
    }

    @Test func onlyTheDeviceGetsThePassword() {
        let delegate = DeviceTaskDelegate(baseURL: URL(string: "http://garage.local")!, username: "u", password: "p")
        func space(_ host: String, port: Int = 80) -> URLProtectionSpace {
            URLProtectionSpace(host: host, port: port, protocol: "http", realm: "x",
                               authenticationMethod: NSURLAuthenticationMethodHTTPBasic)
        }
        #expect(delegate.credential(for: space("garage.local"), tries: 0)?.user == "u")
        #expect(delegate.credential(for: space("other.local"), tries: 0) == nil)
        #expect(delegate.credential(for: space("garage.local", port: 8080), tries: 0) == nil)
        #expect(delegate.credential(for: space("garage.local"), tries: 1) == nil)
    }

    @Test func redirectedCommandIsAnError() async throws {
        let elsewhere = try await LoopbackServer { _, _ in .init() }
        defer { elsewhere.stop() }
        let target = elsewhere.url.absoluteString + "/login"
        let server = try await LoopbackServer { _, _ in .init(status: 302, headers: ["Location": target]) }
        defer { server.stop() }
        await #expect(throws: ESPHomeError.http(status: 302, path: "/cover/Garage%20Door/open")) {
            try await ESPHomeClient(baseURL: server.url).openCover(door)
        }
        #expect(elsewhere.requests.isEmpty)
    }
}

@Suite(.timeLimit(.minutes(1))) struct EventStreamTests {
    private func policy(attempts: Int?, idle: TimeInterval = 30) -> ESPHomeEventStream.Policy {
        .init(initialDelay: .milliseconds(10), maxDelay: .milliseconds(50), idleTimeout: idle, maxAttempts: attempts)
    }

    /// Every update until the stream ends by itself.
    private func updates(from server: LoopbackServer, _ policy: ESPHomeEventStream.Policy) async -> [ESPHomeEventStream.Update] {
        var all: [ESPHomeEventStream.Update] = []
        for await update in ESPHomeClient(baseURL: server.url).events(policy: policy) { all.append(update) }
        return all
    }

    private func gaveUp(_ update: ESPHomeEventStream.Update?) -> Bool {
        if case .disconnected(_, retryIn: nil)? = update { true } else { false }
    }

    @Test(arguments: [401, 403]) func stopsWhenAccessIsRefused(status: Int) async throws {
        let server = try await LoopbackServer { _, _ in .init(status: status) }
        defer { server.stop() }
        #expect(await updates(from: server, policy(attempts: nil)) == [.unauthorized(status: status)])
        #expect(server.requests.count == 1)
    }

    /// A device that accepts and drops every time used to look like a success each time.
    @Test func countsConnectionsThatDropBeforeAnyMessage() async throws {
        let server = try await LoopbackServer { _, _ in .events("") }
        defer { server.stop() }
        let all = await updates(from: server, policy(attempts: 3))
        #expect(server.requests.count == 3)
        #expect(gaveUp(all.last))
    }

    @Test func aWebPageIsNotAnEventStream() async throws {
        let server = try await LoopbackServer { _, _ in
            .init(headers: ["Content-Type": "text/html"], body: "<html>Log in</html>")
        }
        defer { server.stop() }
        let all = await updates(from: server, policy(attempts: 2))
        #expect(!all.contains(.connected))
        #expect(gaveUp(all.last))
    }

    @Test func givesUpOnAnEndlessMessage() async throws {
        let server = try await LoopbackServer { _, _ in
            .events(String(repeating: "a", count: 300 * 1024), staysOpen: true)
        }
        defer { server.stop() }
        let all = await updates(from: server, policy(attempts: 1))
        #expect(all.count == 2)   // connected, then given up
        #expect(gaveUp(all.last))
    }

    @Test func silenceCountsAsDisconnected() async throws {
        let server = try await LoopbackServer { _, _ in .events(doorIsOpen, staysOpen: true) }
        defer { server.stop() }
        let all = await updates(from: server, policy(attempts: 1, idle: 1))
        #expect(all.first == .connected)
        #expect(gaveUp(all.last))
    }

    @Test func reconnectsAndStartsCountingAgain() async throws {
        let server = try await LoopbackServer { _, _ in .events(doorIsOpen) }
        defer { server.stop() }
        var connections = 0
        for await update in ESPHomeClient(baseURL: server.url).events(policy: policy(attempts: 2)) {
            if update == .connected { connections += 1 }
            if connections == 4 { break }   // past `maxAttempts`: each good message resets the count
        }
        #expect(connections == 4)
    }
}
