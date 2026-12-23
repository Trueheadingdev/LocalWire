// SPDX-License-Identifier: MIT
// Copyright (c) 2026 TrueHeading Digital. See LICENSE.

import Foundation

/// One entity's state, as returned by `GET /<domain>/<name>` or a `state` event on `/events`.
public struct EntityState: Sendable, Hashable {
    /// Best identifier available: `name_id` if present, then `domain`+`name`, then `id`.
    public let id: EntityID
    /// Human-readable state, e.g. `"OPEN"`, `"ON"`, `"-62.0 dBm"`.
    public let state: String?
    /// Typed value: bool (binary sensors), number (sensors, cover position), string (text sensors).
    public let value: JSONValue?
    /// Every field the device sent, including domain-specific ones
    /// (`current_operation`, `position`, `brightness`, `uom`, …).
    public let fields: [String: JSONValue]

    public init(id: EntityID, state: String?, value: JSONValue?, fields: [String: JSONValue] = [:]) {
        self.id = id
        self.state = state
        self.value = value
        self.fields = fields
    }

    /// Decodes an ESPHome entity JSON object. Returns `nil` if there's no usable identifier.
    public init?(json: [String: JSONValue]) {
        let resolved: EntityID?
        if case .string(let nameID)? = json["name_id"], let id = EntityID(nameID) {
            resolved = id
        } else if case .string(let domain)? = json["domain"], case .string(let name)? = json["name"] {
            // `?detail=all` and the first event burst carry the parts separately; this also
            // disambiguates names that contain "/" and sub-device IDs.
            resolved = EntityID(domain: domain, name: name, device: json["device"]?.stringValue)
        } else if case .string(let raw)? = json["id"] {
            resolved = EntityID(raw)
        } else {
            resolved = nil
        }
        guard let resolved else { return nil }
        self.init(id: resolved, state: json["state"]?.stringValue, value: json["value"], fields: json)
    }

    /// Decodes one entity from a REST response body.
    public init?(data: Data) {
        guard case .object(let o)? = try? JSONDecoder().decode(JSONValue.self, from: data) else { return nil }
        self.init(json: o)
    }

    /// `true`/`false` for on/off style entities (binary sensors, switches, lights).
    public var isOn: Bool? {
        if case .bool(let b)? = value { return b }
        switch state?.uppercased() {
        case "ON": return true
        case "OFF": return false
        default: return nil
        }
    }

    /// The numeric `value`, for sensors, numbers and covers.
    public var number: Double? { value?.doubleValue }

    /// Merges a newer partial update onto this state (later fields win).
    public func merging(_ newer: EntityState) -> EntityState {
        let merged = fields.merging(newer.fields) { _, new in new }
        // Keep the richer ID (one that knows the display name).
        let id = newer.id.name != nil ? newer.id : self.id
        return EntityState(id: id, state: newer.state ?? state, value: newer.value ?? value, fields: merged)
    }
}

/// A cover (garage door, gate, blind) read from an `EntityState`.
public struct CoverState: Sendable, Hashable {
    /// The cover's `current_operation`.
    public enum Operation: String, Sendable {
        case idle = "IDLE", opening = "OPENING", closing = "CLOSING"
    }

    /// 0 = closed, 1 = open. ESPHome sends `position` when the cover supports it; otherwise
    /// `value` carries the same number. Covers without position report 0 or 1.
    public let position: Double?
    /// What the cover is doing now; `nil` if the device doesn't say.
    public let operation: Operation?
    /// ESPHome's `state` is `"CLOSED"` only when fully closed, `"OPEN"` otherwise
    /// (including while closing).
    public let isClosed: Bool?

    public init(position: Double?, operation: Operation?, isClosed: Bool?) {
        self.position = position
        self.operation = operation
        self.isClosed = isClosed
    }

    /// Reads a cover from an entity; `nil` if it isn't a cover.
    public init?(_ entity: EntityState) {
        guard entity.id.domain == "cover" else { return nil }
        let position = entity.fields["position"]?.doubleValue ?? entity.value?.doubleValue
        let op = entity.fields["current_operation"]?.stringValue.flatMap { Operation(rawValue: $0.uppercased()) }
        let closed: Bool? = switch entity.state?.uppercased() {
        case "CLOSED": true
        case "OPEN": false
        default: position.map { $0 <= 0 }
        }
        self.init(position: position.map { min(1, max(0, $0)) }, operation: op, isClosed: closed)
    }

    /// True while opening or closing.
    public var isMoving: Bool { operation == .opening || operation == .closing }
}
