// SPDX-License-Identifier: MIT
// Copyright (c) 2026 TrueHeading Digital. See LICENSE.

import Foundation
import Testing
@testable import LocalWire

@Suite(.serialized) struct ClientTests {
    let base = URL(string: "http://garage.local")!
    let door = EntityID(domain: "cover", name: "Garage Door")

    @Test func getsStateWithEncodedPath() async throws {
        let body = try Fixture.data("cover-detail-all.json")
        let session = StubProtocol.session { req in
            req.url?.absoluteString == "http://garage.local/cover/Garage%20Door?detail=all"
                ? .init(status: 200, body: body) : .init(status: 404)
        }
        let client = ESPHomeClient(baseURL: base, session: session)
        let s = try await client.state(of: door, detail: true)
        #expect(CoverState(s)?.position == 0.42)
    }

    @Test func postsCommandsAndQueryValues() async throws {
        let session = StubProtocol.session { _ in .init(status: 200) }
        let client = ESPHomeClient(baseURL: base, username: "u", password: "p", session: session)
        try await client.closeCover(door)
        try await client.setCover(door, position: 1.7)
        try await client.select(EntityID(domain: "select", name: "Security+ protocol"), option: "security+2.0")
        let reqs = StubProtocol.requests
        #expect(reqs.map(\.httpMethod) == ["POST", "POST", "POST"])
        #expect(reqs.map { $0.url!.absoluteString } == [
            "http://garage.local/cover/Garage%20Door/close",
            "http://garage.local/cover/Garage%20Door/set?position=1.0",
            "http://garage.local/select/Security%2B%20protocol/set?option=security%2B2.0",
        ])
        #expect(reqs[0].value(forHTTPHeaderField: "Authorization") == "Basic dTpw")
    }

    @Test func fallsBackToLegacyPathOn404AndRemembers() async throws {
        let session = StubProtocol.session { req in
            req.url!.path.contains("garage_door") ? .init(status: 200) : .init(status: 404)
        }
        let client = ESPHomeClient(baseURL: base, session: session)
        try await client.openCover(door)
        try await client.stopCover(door)
        let paths = StubProtocol.requests.map { $0.url!.absoluteString }
        #expect(paths == [
            "http://garage.local/cover/Garage%20Door/open",
            "http://garage.local/cover/garage_door/open",
            "http://garage.local/cover/garage_door/stop",   // legacy first now
        ])
    }

    @Test func surfacesConflictWithoutRetrying() async throws {
        let session = StubProtocol.session { _ in .init(status: 409) }
        let client = ESPHomeClient(baseURL: base, session: session)
        await #expect(throws: ESPHomeError.http(status: 409, path: "/cover/Garage%20Door/set")) {
            try await client.setCover(door, position: 0.5)
        }
        #expect(StubProtocol.requests.count == 1)
    }

    @Test func keepsBasePathPrefix() async throws {
        let session = StubProtocol.session { _ in .init(status: 200) }
        let client = ESPHomeClient(baseURL: URL(string: "http://proxy.local/dev1/")!, session: session)
        try await client.press(EntityID(domain: "button", name: "Re-sync"))
        #expect(StubProtocol.requests.first?.url?.absoluteString == "http://proxy.local/dev1/button/Re-sync/press")
    }
}

@Suite struct BackoffTests {
    let policy = ESPHomeEventStream.Policy(initialDelay: .seconds(1), maxDelay: .seconds(30))

    @Test func doublesAndCaps() {
        let delays = (1...7).map { ESPHomeEventStream.backoff(failures: $0, policy: policy, serverHint: nil) }
        #expect(delays == [1, 2, 4, 8, 16, 30, 30].map { Duration.seconds($0) })
    }

    @Test func serverHintRaisesTheFloorButIsCapped() {
        // A device may send a long retry: hint; we wait at most 4× the initial delay because of it.
        #expect(ESPHomeEventStream.backoff(failures: 1, policy: policy, serverHint: .seconds(30)) == .seconds(4))
        #expect(ESPHomeEventStream.backoff(failures: 1, policy: policy, serverHint: .milliseconds(500)) == .seconds(1))
    }
}

@Suite struct DiscoveryTests {
    @Test func readsTXTRecord() {
        let d = DiscoveredDevice(name: "garage-a1b2c3", txt: [
            "friendly_name": "Garage Door", "project_name": "vendor.garage", "project_version": "1.2",
            "version": "2026.12.1", "mac": "a1b2c3d4e5f6",
        ])
        #expect(d.host == "garage-a1b2c3.local")
        #expect(d.displayName == "Garage Door")
        #expect(d.baseURL().absoluteString == "http://garage-a1b2c3.local")
        #expect(d.baseURL(port: 8080).absoluteString == "http://garage-a1b2c3.local:8080")
        #expect(DiscoveredDevice(name: "x", txt: ["friendly_name": ""]).displayName == "x")
    }
}
