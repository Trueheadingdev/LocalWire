// SPDX-License-Identifier: MIT
// Copyright (c) 2026 TrueHeading Digital. See LICENSE.

import Testing
@testable import LocalWire

@Suite struct EntityIDTests {
    @Test func parsesNewFormat() throws {
        let id = try #require(EntityID("cover/Garage Door"))
        #expect(id.domain == "cover")
        #expect(id.name == "Garage Door")
        #expect(id.objectID == "garage_door")
        #expect(id.path == "/cover/Garage%20Door")
        #expect(id.legacyPath == "/cover/garage_door")
        #expect(id.legacyID == "cover-garage_door")
    }

    @Test func parsesLegacyFormatWithMultiWordDomains() throws {
        // As in ESPHome's docs up to 2025.
        let documented = try #require(EntityID("binary_sensor-living_room_status"))
        #expect(documented.domain == "binary_sensor")
        #expect(documented.objectID == "living_room_status")
        #expect(documented.legacyID == "binary_sensor-living_room_status")
        #expect(EntityID("text_sensor-page")?.domain == "text_sensor")

        let a = try #require(EntityID("binary-sensor-zone_1"))
        #expect(a.domain == "binary_sensor")
        #expect(a.objectID == "zone_1")
        #expect(a.name == nil)
        #expect(a.path == nil)

        let b = try #require(EntityID("alarm-control-panel-house_alarm"))
        #expect(b.domain == "alarm_control_panel")
        #expect(b.objectID == "house_alarm")

        let c = try #require(EntityID("text-sensor-device_id"))
        #expect(c.domain == "text_sensor")
    }

    /// A slug can stand for several names, so it proves nothing.
    @Test func onlyIdenticalIDsAreEqual() {
        #expect(EntityID("cover/Garage Door") == EntityID(domain: "cover", name: "Garage Door"))
        #expect(EntityID("cover-garage_door") != EntityID("cover/Garage Door"))
        #expect(EntityID("cover/Gate +") != EntityID("cover/Gate %"))
        #expect(EntityID("cover-garage_door") != EntityID("light-garage_door"))
    }

    @Test(arguments: [
        ("Garage Door", "garage_door"),
        ("Security+ protocol", "security__protocol"),
        ("WiFi Signal %", "wifi_signal__"),
        // A hyphen survives; "+" and "%" don't.
        ("Pre-close Warning", "pre-close_warning"),
        ("Zone 1", "zone_1"),
        ("Café", "caf_"), // one "_" per character, not per byte
    ])
    func buildsLegacyObjectID(name: String, expected: String) {
        #expect(EntityID.objectID(for: name) == expected)
    }

    @Test func percentEncodesReservedCharacters() {
        #expect(EntityID(domain: "select", name: "Security+ protocol").path == "/select/Security%2B%20protocol")
        #expect(EntityID(domain: "sensor", name: "WiFi Signal %").path == "/sensor/WiFi%20Signal%20%25")
        #expect(EntityID(domain: "sensor", name: "Temp", device: "Bay 2").path == "/sensor/Bay%202/Temp")
    }

    @Test func parsesSubDevices() throws {
        let id = try #require(EntityID("cover/Bay 2/Door"))
        #expect(id.device == "Bay 2")
        #expect(id.name == "Door")
        #expect(id == EntityID(domain: "cover", name: "Door", device: "Bay 2"))
        #expect(id != EntityID(domain: "cover", name: "Door"))
        #expect(EntityID(id.description) == id)
    }

    @Test func rejectsGarbage() {
        #expect(EntityID("") == nil)
        #expect(EntityID("nonsense") == nil)
        #expect(EntityID("cover/") == nil)
    }
}
