// SPDX-License-Identifier: MIT
// Copyright (c) 2026 TrueHeading Digital. See LICENSE.

import Foundation
import Testing
@testable import LocalWire

@Suite struct EventTests {
    let door = EntityID(domain: "cover", name: "Garage Door")
    let obstruction = EntityID(domain: "binary_sensor", name: "Obstruction")

    @Test func currentFirmwareFixtureEndsOpenAfterBlockedClose() throws {
        let events = try Fixture.events("events-esphome-2026.12.txt")
        var store = EntityStore()
        var positions: [Double] = []
        for e in events {
            if let s = store.apply(e), s.id == door, let p = CoverState(s)?.position { positions.append(p) }
        }
        #expect(store.device?.title == "Garage Door Opener")
        #expect(store.device?.uptime == 1244)
        let cover = try #require(store[door].flatMap(CoverState.init))
        #expect(cover.operation == .idle)
        #expect(cover.position == 1)
        #expect(cover.isClosed == false)
        #expect(store[obstruction]?.isOn == true)
        #expect(positions.prefix(7) == [0, 0, 0.12, 0.31, 0.55, 0.78, 0.96])
        // The first burst's ?detail=all fields survive later partial updates.
        #expect(store[door]?.fields["assumed_state"] == .bool(false))
        #expect(store[door]?.id.name == "Garage Door")
    }

    @Test func transitionFirmwarePrefersNameID() throws {
        let events = try Fixture.events("events-esphome-2026.4.txt")
        var store = EntityStore()
        events.forEach { store.apply($0) }
        #expect(store[door]?.id.name == "Garage Door")
        #expect(store[door]?.id.path == "/cover/Garage%20Door")
        let wifi = try #require(store[EntityID(domain: "sensor", name: "WiFi Signal %")])
        #expect(wifi.number == 84)
        let cover = try #require(store[door].flatMap(CoverState.init))
        #expect(cover.operation == .closing)
        #expect(cover.position == 0.5)
        // Closing but not yet closed: ESPHome still says OPEN.
        #expect(cover.isClosed == false)
        // The slug keeps the hyphen, as in aioesphomeapi (Konnected's guide shows an underscore).
        #expect(store[EntityID(domain: "button", name: "Pre-close Warning")]?.id.legacyID == "button-pre-close_warning")
    }

    @Test func oldFirmwareWithLegacyIDsAndUnnamedEvents() throws {
        let events = try Fixture.events("events-esphome-2025.txt")
        var store = EntityStore()
        events.forEach { store.apply($0) }
        // Old ids still match a new-format lookup.
        let cover = try #require(store[door].flatMap(CoverState.init))
        #expect(cover.isClosed == true)
        #expect(cover.position == 0)          // no `position` field: falls back to `value`
        #expect(store[EntityID(domain: "light", name: "Garage Light")]?.isOn == true)
        #expect(store[door]?.id.name == nil)  // only the slug is known
    }

    @Test func coverDetailAllDecodes() throws {
        let s = try #require(EntityState(data: try Fixture.data("cover-detail-all.json")))
        let cover = try #require(CoverState(s))
        #expect(cover.position == 0.42)
        #expect(cover.operation == .closing)
        #expect(cover.isMoving)
    }

    @Test func pingWithoutTitleOnlyUpdatesUptime() {
        var store = EntityStore()
        store.apply(.ping(DeviceInfo(title: "A", uptime: 1)))
        store.apply(.ping(DeviceInfo(uptime: 11)))
        #expect(store.device?.title == "A")
        #expect(store.device?.uptime == 11)
    }

    @Test func unknownEventsAreKept() {
        let e = ESPHomeEvent(SSEMessage(event: "sorting_group", data: "{}"))
        if case .other(let m) = e { #expect(m.event == "sorting_group") } else { Issue.record("expected .other") }
    }
}
