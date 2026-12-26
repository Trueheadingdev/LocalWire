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
        let client = ESPHomeClient(baseURL: base, session: session)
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
    }

    /// "Gate +" and "Gate %" share the slug `gate__`, and `/cover/door` could be a different door
    /// than `/cover/Bay 2/Door`. So a 404 must never lead to a second try.
    @Test(arguments: [
        (EntityID(domain: "cover", name: "Gate +"), "/cover/Gate%20%2B/open"),
        (EntityID(domain: "cover", name: "Door"), "/cover/Door/open"),
        (EntityID(domain: "cover", name: "Door", device: "Bay 2"), "/cover/Bay%202/Door/open"),
    ])
    func neverTriesAnotherPath(entity: EntityID, path: String) async throws {
        let session = StubProtocol.session { _ in .init(status: 404) }
        let client = ESPHomeClient(baseURL: base, session: session)
        await #expect(throws: ESPHomeError.http(status: 404, path: path)) {
            try await client.openCover(entity)
        }
        await #expect(throws: ESPHomeError.self) { _ = try await client.state(of: entity) }
        #expect(StubProtocol.requests.count == 2)
    }

    /// Asked for `door`, the device answers about "Door".
    @Test func refusesAnAnswerAboutAnotherEntity() async throws {
        let session = StubProtocol.session { _ in
            .init(status: 200, body: Data(#"{"id":"cover-door","name_id":"cover/Door","state":"CLOSED"}"#.utf8))
        }
        let client = ESPHomeClient(baseURL: base, session: session)
        await #expect(throws: ESPHomeError.badResponse(path: "cover/door")) {
            _ = try await client.state(of: EntityID(domain: "cover", name: "door"))
        }
        let state = try await client.state(of: EntityID(domain: "cover", name: "Door"))
        #expect(state.state == "CLOSED")
    }

    /// Asked for Bay 2's door, the device answers without saying which sub-device it means.
    @Test func refusesAnAnswerWithoutTheSubDevice() async throws {
        let session = StubProtocol.session { _ in
            .init(status: 200, body: Data(#"{"id":"cover/Door","state":"CLOSED"}"#.utf8))
        }
        let client = ESPHomeClient(baseURL: base, session: session)
        await #expect(throws: ESPHomeError.badResponse(path: "cover/Bay 2/Door")) {
            _ = try await client.state(of: EntityID(domain: "cover", name: "Door", device: "Bay 2"))
        }
    }

    @Test(arguments: [
        ("cover/Garage Door", "cover-side_door"),
        ("cover/Bay 2/Door", "cover-door"),
        ("cover/Door", "light/Door"),
        ("cover/Door", "light-door"),
        ("cover-door", "cover/Side Door"),
        ("cover-door", "cover/Bay 2/Door"),
    ])
    func refusesAnAnswerThatOnlyHasAnID(asked: String, answered: String) async throws {
        let session = StubProtocol.session { _ in
            .init(status: 200, body: Data(#"{"id":"\#(answered)","state":"CLOSED"}"#.utf8))
        }
        let client = ESPHomeClient(baseURL: base, session: session)
        let entity = try #require(EntityID(asked))
        await #expect(throws: ESPHomeError.badResponse(path: asked)) { _ = try await client.state(of: entity) }
    }

    @Test func acceptsTheMatchingSlug() async throws {
        let session = StubProtocol.session { _ in
            .init(status: 200, body: Data(#"{"id":"cover-garage_door","state":"CLOSED"}"#.utf8))
        }
        let client = ESPHomeClient(baseURL: base, usesLegacyPaths: true, session: session)
        #expect(try await client.state(of: door).state == "CLOSED")
    }

    @Test func readsABinarySensorFromOlderDevices() async throws {
        let session = StubProtocol.session { _ in
            .init(status: 200, body: Data(#"{"id":"binary_sensor-obstruction","state":"ON","value":true}"#.utf8))
        }
        let client = ESPHomeClient(baseURL: base, usesLegacyPaths: true, session: session)
        #expect(try await client.state(of: EntityID(domain: "binary_sensor", name: "Obstruction")).isOn == true)
    }

    /// A router's login page must not count as "command done"; an empty answer does.
    @Test(arguments: ["<!DOCTYPE html><html>Log in</html>", "\u{FEFF}\n <script>location='/login'</script>"])
    func aWebPageIsNotSuccess(page: String) async throws {
        let session = StubProtocol.session { _ in .init(status: 200, body: Data(page.utf8)) }
        let client = ESPHomeClient(baseURL: base, session: session)
        await #expect(throws: ESPHomeError.badResponse(path: "/cover/Garage%20Door/open")) {
            try await client.openCover(door)
        }
    }

    @Test func htmlInsideAStateIsFine() async throws {
        let session = StubProtocol.session { _ in
            .init(status: 200, body: Data(#"{"id":"text_sensor/Page","state":"<html>"}"#.utf8))
        }
        let client = ESPHomeClient(baseURL: base, session: session)
        #expect(try await client.state(of: EntityID(domain: "text_sensor", name: "Page")).state == "<html>")
    }

    @Test func olderDevicesGetLegacyPathsOnRequest() async throws {
        let session = StubProtocol.session { _ in .init(status: 200) }
        let client = ESPHomeClient(baseURL: base, usesLegacyPaths: true, session: session)
        try await client.openCover(door)
        await #expect(throws: ESPHomeError.self) {
            try await client.openCover(EntityID(domain: "cover", name: "Door", device: "Bay 2"))
        }
        #expect(StubProtocol.requests.map { $0.url!.absoluteString } == ["http://garage.local/cover/garage_door/open"])
    }

    /// Each of these could be read as another entity's path.
    @Test(arguments: [
        EntityID(domain: "cover", name: "Bay 2/Door"),
        EntityID(domain: "cover", name: "Door", device: ""),
        EntityID(domain: "cover", name: ""),
        EntityID(domain: "cover", name: ".."),
    ])
    func refusesAmbiguousNames(entity: EntityID) async throws {
        let session = StubProtocol.session { _ in .init(status: 200) }
        let client = ESPHomeClient(baseURL: base, session: session)
        await #expect(throws: ESPHomeError.self) { try await client.openCover(entity) }
        await #expect(throws: ESPHomeError.self) { try await client.perform("Door/open", on: door) }
        #expect(StubProtocol.requests.isEmpty)
    }

    @Test func encodesOddActionsAndIDs() async throws {
        let session = StubProtocol.session { _ in .init(status: 200) }
        let client = ESPHomeClient(baseURL: base, session: session)
        try await client.perform("turn on", on: door, query: [URLQueryItem(name: "a b", value: "c&d")])
        try await client.openCover(try #require(EntityID("cover-garage door")))
        try await client.openCover(EntityID(domain: "odd domain", name: "X"))
        #expect(StubProtocol.requests.map { $0.url!.absoluteString } == [
            "http://garage.local/cover/Garage%20Door/turn%20on?a%20b=c%26d",
            "http://garage.local/cover/garage%20door/open",
            "http://garage.local/odd%20domain/X/open",
        ])
    }

    /// Clamping "not a number" would give 0, which closes the door.
    @Test func refusesValuesThatAreNotNumbers() async throws {
        let session = StubProtocol.session { _ in .init(status: 200) }
        let client = ESPHomeClient(baseURL: base, session: session)
        await #expect(throws: ESPHomeError.self) { try await client.setCover(door, position: .nan) }
        await #expect(throws: ESPHomeError.self) { try await client.set(door, value: .infinity) }
        #expect(StubProtocol.requests.isEmpty)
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
        #expect(d.baseURL()?.absoluteString == "http://garage-a1b2c3.local")
        #expect(d.baseURL(port: 8080)?.absoluteString == "http://garage-a1b2c3.local:8080")
        #expect(DiscoveredDevice(name: "x", txt: ["friendly_name": ""]).displayName == "x")
    }

    @Test(arguments: ["x:y", "a/b", "[", "50%", "two words", "", "user@evil"])
    func oddNamesGiveNoAddress(name: String) {
        #expect(DiscoveredDevice(name: name, txt: [:]).baseURL() == nil)
    }

    @Test(arguments: [-5, 0, 70000]) func oddPortsGiveNoAddress(port: Int) {
        #expect(DiscoveredDevice(name: "garage", txt: [:]).baseURL(port: port) == nil)
    }
}
