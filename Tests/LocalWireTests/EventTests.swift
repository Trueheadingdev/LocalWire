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

    /// After the first burst, events carry only `id`. They must update the same entity.
    @Test func laterEventsUpdateTheSameSubDeviceEntity() throws {
        let store = Self.store([
            #"{"domain":"cover","name":"Door","device":"Bay 1","id":"cover/Bay 1/Door","state":"CLOSED"}"#,
            #"{"domain":"cover","name":"Door","device":"Bay 2","id":"cover/Bay 2/Door","state":"CLOSED"}"#,
            #"{"id":"cover/Bay 2/Door","state":"OPEN"}"#,
        ])
        #expect(store.entities.count == 2)
        #expect(store[EntityID(domain: "cover", name: "Door", device: "Bay 2")]?.state == "OPEN")
        #expect(store[EntityID(domain: "cover", name: "Door", device: "Bay 1")]?.state == "CLOSED")
    }

    private static let closedDoor =
        #"{"domain":"cover","name":"Garage Door","id":"cover/Garage Door","state":"CLOSED","value":0,"position":0,"current_operation":"IDLE"}"#

    /// None of these may leave the earlier "closed" standing.
    @Test(arguments: [
        #"{"id":"cover/Garage Door","position":0.5,"current_operation":"OPENING"}"#,
        #"{"id":"cover/Garage Door","state":null,"position":0.5}"#,
        #"{"id":"cover/Garage Door","state":null}"#,
        #"{"id":"cover/Garage Door","current_operation":"OPENING"}"#,
        #"{"id":"cover/Garage Door","value":1}"#,
        #"{"id":"cover/Garage Door","state":"OPEN"}"#,
    ])
    func aPartialUpdateNeverKeepsAnOldClosed(update: String) throws {
        let before = try #require(Self.store([Self.closedDoor])[door].flatMap { CoverState($0) })
        #expect(before.isClosed == true)
        let after = try #require(Self.store([Self.closedDoor, update])[door])
        #expect(CoverState(after)?.isClosed != true)
        #expect(CoverState(after)?.position != 0)
        #expect(after.id == door)
    }

    @Test func anUpdateWithoutAReadingKeepsTheState() throws {
        let store = Self.store([Self.closedDoor, #"{"id":"cover/Garage Door","icon":"x"}"#])
        #expect(store[door].flatMap { CoverState($0) }?.isClosed == true)
    }

    @Test(arguments: [
        (#""state":"CLOSED""#, true),
        (#""state":"CLOSED","position":0,"current_operation":"IDLE""#, true),
        (#""state":"OPEN","position":0,"current_operation":"IDLE""#, false),
        (#""state":"CLOSED","position":0,"current_operation":"OPENING""#, false),
        (#""current_operation":"CLOSING""#, false),
        (#""position":0.4"#, false),
        (#""state":"CLOSED","position":0.42"#, nil),
        (#""state":"CLOSED","position":"NaN","value":0"#, nil),
        (#""state":"CLOSED","position":null"#, nil),
        (#""state":"CLOSED","position":0,"value":1"#, nil),
        (#""state":"CLOSED","position":0,"current_operation":"STUCK""#, nil),
        (#""state":"UNKNOWN","position":0"#, nil),
        (#""state":null,"position":0"#, nil),
        (#""state":null,"position":-1"#, nil),
        (#""value":false"#, nil),
        (#""icon":"x""#, nil),
    ] as [(String, Bool?)])
    func closedOnlyWhenTheDeviceClearlySaysSo(fields: String, expected: Bool?) throws {
        let entity = try #require(EntityState(data: Data(#"{"id":"cover/Garage Door",\#(fields)}"#.utf8)))
        #expect(try #require(CoverState(entity)).isClosed == expected)
    }

    @Test func saysWhenTheDeviceOnlyGuesses() throws {
        let json = #"{"id":"cover/Garage Door","state":"CLOSED","assumed_state":true}"#
        let entity = try #require(EntityState(data: Data(json.utf8)))
        #expect(CoverState(entity)?.isAssumed == true)
    }

    /// A change can arrive before the event that says the name.
    @Test func anEarlyUnnamedEventLeavesNoSecondDoor() throws {
        let store = Self.store([
            #"{"id":"cover-door","state":"CLOSED"}"#,
            #"{"domain":"cover","name":"Door","id":"cover-door","state":"CLOSED"}"#,
            #"{"id":"cover-door","state":"OPEN"}"#,
        ])
        #expect(store.all(in: "cover").map(\.state) == ["OPEN"])
        #expect(store[try #require(EntityID("cover-door"))]?.state == "OPEN")
    }

    /// Read as "Door" of "Bay 2" at first, until the device says that "Bay 2/Door" is the name.
    @Test func aNameWithASlashReplacesTheFirstGuess() {
        let store = Self.store([
            #"{"name_id":"cover/Bay 2/Door","id":"cover-bay_2_door","state":"CLOSED"}"#,
            #"{"domain":"cover","name":"Bay 2/Door","name_id":"cover/Bay 2/Door","id":"cover-bay_2_door","state":"CLOSED"}"#,
            #"{"name_id":"cover/Bay 2/Door","id":"cover-bay_2_door","state":"OPEN"}"#,
        ])
        #expect(store.all(in: "cover").map(\.state) == ["OPEN"])
        #expect(store[EntityID(domain: "cover", name: "Bay 2/Door")]?.state == "OPEN")
    }

    /// `sensor/In/Out` looks like a sub-device; the first burst says it isn't.
    @Test func slashInANameIsNotASubDevice() throws {
        let store = Self.store([
            #"{"domain":"sensor","name":"In/Out","name_id":"sensor/In/Out","id":"sensor-in_out","state":"1"}"#,
            #"{"name_id":"sensor/In/Out","id":"sensor-in_out","state":"2"}"#,
        ])
        #expect(store.entities.count == 1)
        #expect(store[EntityID(domain: "sensor", name: "In/Out")]?.state == "2")
    }

    /// Both have the slug `gate__`.
    @Test func similarNamesStayApart() {
        let store = Self.store([
            #"{"domain":"cover","name":"Gate +","id":"cover/Gate +","state":"OPEN"}"#,
            #"{"domain":"cover","name":"Gate %","id":"cover/Gate %","state":"CLOSED"}"#,
        ])
        #expect(store[EntityID(domain: "cover", name: "Gate +")]?.state == "OPEN")
        #expect(store[EntityID(domain: "cover", name: "Gate %")]?.state == "CLOSED")
        #expect(EntityID("cover-gate__").flatMap { store[$0] } == nil)   // could be either
        #expect(store[EntityID(domain: "cover", name: "Gate -")] == nil)
    }

    /// Before 2026.1.3, later events may carry only the slug.
    @Test func slugOnlyUpdatesReachTheRightEntity() {
        let store = Self.store([
            #"{"domain":"cover","name":"Door","device":"Bay 2","id":"cover-door","state":"CLOSED"}"#,
            #"{"id":"cover-door","state":"OPEN"}"#,
        ])
        #expect(store.entities.count == 1)
        #expect(store[EntityID(domain: "cover", name: "Door", device: "Bay 2")]?.state == "OPEN")
    }

    /// One of the two doors changed, but not which: neither may keep saying "CLOSED".
    @Test func anUpdateThatFitsTwoEntitiesClearsBoth() {
        let store = Self.store([
            #"{"domain":"cover","name":"Door","device":"Bay 1","id":"cover-door","state":"CLOSED"}"#,
            #"{"domain":"cover","name":"Door","device":"Bay 2","id":"cover-door","state":"CLOSED"}"#,
            #"{"id":"cover-door","state":"OPEN"}"#,
        ])
        #expect(store.entities.isEmpty)
    }

    /// The unnamed "CLOSED" was about "Gate %", which hadn't said its name yet.
    @Test func aLateSecondOwnerClearsTheFirst() {
        let store = Self.store([
            #"{"domain":"cover","name":"Gate +","id":"cover-gate__","state":"OPEN"}"#,
            #"{"id":"cover-gate__","state":"CLOSED"}"#,
            #"{"domain":"cover","name":"Gate %","id":"cover-gate__","state":"CLOSED"}"#,
        ])
        #expect(store[EntityID(domain: "cover", name: "Gate +")] == nil)
        #expect(store[EntityID(domain: "cover", name: "Gate %")]?.state == "CLOSED")
    }

    /// Same slug, but the update's `name_id` left no doubt.
    @Test func aClearUpdateSurvivesASecondOwner() {
        let store = Self.store([
            #"{"domain":"cover","name":"Gate +","name_id":"cover/Gate +","id":"cover-gate__","state":"OPEN"}"#,
            #"{"name_id":"cover/Gate +","id":"cover-gate__","state":"CLOSED"}"#,
            #"{"domain":"cover","name":"Gate %","name_id":"cover/Gate %","id":"cover-gate__","state":"OPEN"}"#,
        ])
        #expect(store[EntityID(domain: "cover", name: "Gate +")]?.state == "CLOSED")
    }

    /// Without a `device` field, the ID still says which sub-device it is.
    @Test func findsTheSubDeviceInTheID() {
        let store = Self.store([
            #"{"domain":"cover","name":"Door","id":"cover/Door","state":"CLOSED"}"#,
            #"{"domain":"cover","name":"Door","id":"cover/Bay 2/Door","state":"OPEN"}"#,
        ])
        #expect(store[EntityID(domain: "cover", name: "Door")]?.state == "CLOSED")
        #expect(store[EntityID(domain: "cover", name: "Door", device: "Bay 2")]?.state == "OPEN")
    }

    @Test func missingReadingsAreNotNumbers() {
        #expect(JSONValue.string("NaN").doubleValue == nil)
        #expect(JSONValue.string("inf").doubleValue == nil)
        #expect(JSONValue.string("21.5").doubleValue == 21.5)
    }

    private static func store(_ states: [String]) -> EntityStore {
        var store = EntityStore()
        for json in states { store.apply(ESPHomeEvent(SSEMessage(event: "state", data: json))) }
        return store
    }

    @Test func unknownEventsAreKept() {
        let e = ESPHomeEvent(SSEMessage(event: "sorting_group", data: "{}"))
        if case .other(let m) = e { #expect(m.event == "sorting_group") } else { Issue.record("expected .other") }
    }
}
