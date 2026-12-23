// SPDX-License-Identifier: MIT
// Copyright (c) 2026 TrueHeading Digital. See LICENSE.

import Foundation
import LocalWire
import Testing

/// The README's examples, kept here so they always compile against the current API.
/// They talk to real devices, so they're compiled but never run.
enum ReadmeExamples {
    /// Read one entity, once.
    static func readState() async throws {
        let client = ESPHomeClient(baseURL: URL(string: "http://garage.local")!)
        let door = try await client.state(of: EntityID(domain: "cover", name: "Garage Door"))
        if let cover = CoverState(door) {
            print(cover.isClosed == true ? "closed" : "open", cover.position ?? 0)
        }
    }

    /// Open a garage door and follow it live.
    static func openAndFollow() async throws {
        let client = ESPHomeClient(baseURL: URL(string: "http://garage.local")!)
        let door = EntityID(domain: "cover", name: "Garage Door")
        try await client.openCover(door)

        var store = EntityStore()
        for await update in client.events() {
            guard case .event(let event) = update, let entity = store.apply(event) else { continue }
            if entity.id == door, let cover = CoverState(entity) {
                print(cover.operation ?? .idle, cover.position ?? 0)   // OPENING 0.31 …
                if cover.operation == .idle { break }
            }
        }
    }

    /// A light with brightness, on a device that has `web_server` auth set.
    static func lightWithAuth() async throws {
        let client = ESPHomeClient(baseURL: URL(string: "http://porch.local")!,
                                   username: "admin", password: "from-your-keychain")
        try await client.turnOn(light: EntityID(domain: "light", name: "Porch Light"), brightness: 128)
    }

    /// Find devices on the network (iOS needs the local network permission).
    static func discover() async {
        for await devices in ESPHomeDiscovery().devices() {
            for d in devices { print(d.displayName, d.baseURL(), d.esphomeVersion ?? "?") }
            break
        }
    }

    /// Tell an unknown entity apart from a network problem.
    static func handleErrors() async {
        let client = ESPHomeClient(baseURL: URL(string: "http://garage.local")!)
        do {
            try await client.press(EntityID(domain: "button", name: "Restart"))
        } catch ESPHomeError.http(let status, let path) {
            print("Device said \(status) for \(path)")   // 404: no such entity or action
        } catch {
            print("Couldn't reach the device: \(error.localizedDescription)")
        }
    }
}

@Test func readmeExamplesCompile() {
    // Referencing them is enough: if the API changes, this file stops compiling.
    _ = [ReadmeExamples.readState, ReadmeExamples.openAndFollow, ReadmeExamples.lightWithAuth] as [() async throws -> Void]
    _ = [ReadmeExamples.discover, ReadmeExamples.handleErrors] as [() async -> Void]
}
