// SPDX-License-Identifier: MIT
// Copyright (c) 2026 TrueHeading Digital. See LICENSE.

import Foundation

/// One entity's state, as returned by `GET /<domain>/<name>` or a `state` event on `/events`.
public struct EntityState: Sendable, Hashable {
    /// Best identifier available: `domain`+`name` with the sub-device, then `name_id`, then `id`.
    /// (The separate parts come first because a "/" in a name would split the others wrongly.)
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
        let resolved = EntityState.identify(json)
        guard let resolved else { return nil }
        self.init(id: resolved, state: json["state"]?.stringValue, value: json["value"], fields: json)
    }

    private static func identify(_ json: [String: JSONValue]) -> EntityID? {
        let rawIDs = [json["name_id"], json["id"]].compactMap { $0?.stringValue }
        guard let domain = json["domain"]?.stringValue, let name = json["name"]?.stringValue,
              !domain.isEmpty, !name.isEmpty else {
            return rawIDs.lazy.compactMap { EntityID($0) }.first
        }
        if let device = json["device"]?.stringValue, !device.isEmpty {
            return EntityID(domain: domain, name: name, device: device)
        }
        // No `device` field: the ID may still name one, and losing it would mix up two doors.
        if let raw = rawIDs.first(where: { $0.hasPrefix(domain + "/") }) {
            let rest = raw.dropFirst(domain.count + 1)
            if rest != name, rest.hasSuffix("/" + name), rest.count > name.count + 1 {
                return EntityID(domain: domain, name: name, device: String(rest.dropLast(name.count + 1)))
            }
        }
        return EntityID(domain: domain, name: name)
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

    /// Fields that describe one moment together. Keeping an old one next to a new one could show
    /// a door as closed that has just opened.
    private static let readingFields = ["state", "value", "position", "current_operation"]

    /// Merges a newer partial update onto this state (later fields win). A new reading replaces
    /// the old one whole: what it leaves out is unknown, not unchanged.
    public func merging(_ newer: EntityState) -> EntityState {
        var kept = fields
        let isReading = newer.state != nil || newer.value != nil
            || EntityState.readingFields.contains { newer.fields[$0] != nil }
        if isReading { EntityState.readingFields.forEach { kept[$0] = nil } }
        let merged = kept.merging(newer.fields) { _, new in new }
        // Keep the richer ID (one that knows the display name).
        let id = newer.id.name != nil ? newer.id : self.id
        return EntityState(id: id, state: isReading ? newer.state : state,
                           value: isReading ? newer.value : value, fields: merged)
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
    /// `true` only if the device says `"CLOSED"` and nothing else it sent disagrees. `false` while
    /// open or moving. `nil` if it can't be told: show that as unknown, never as closed.
    public let isClosed: Bool?
    /// The device only guesses the position (ESPHome's `assumed_state`), so even `isClosed` is a
    /// guess. Only known if the device has sent its detail fields.
    public let isAssumed: Bool

    public init(position: Double?, operation: Operation?, isClosed: Bool?, isAssumed: Bool = false) {
        self.isAssumed = isAssumed
        self.position = position
        self.operation = operation
        self.isClosed = isClosed
    }

    /// Reads a cover from an entity; `nil` if it isn't a cover.
    public init?(_ entity: EntityState) {
        guard entity.id.domain == "cover" else { return nil }
        func number(_ value: JSONValue?) -> Double? {
            if case .bool? = value { nil } else { value?.doubleValue }   // `false` isn't "at 0"
        }
        let position = number(entity.fields["position"]) ?? number(entity.value)
        let sentOperation = entity.fields["current_operation"]
        let op = sentOperation?.stringValue.flatMap { Operation(rawValue: $0.uppercased()) }
        let isAtRest = op == .idle || sentOperation == nil
        let sentNumbers = [entity.fields["position"], entity.value].compactMap { $0 }
        let closed: Bool? = switch entity.state?.uppercased() {
        case _ where op == .opening || op == .closing: false
        case "OPEN": false
        case "CLOSED": isAtRest && sentNumbers.allSatisfy { number($0) == 0 } ? true : nil
        default: (position ?? 0) > 0 ? false : nil
        }
        self.init(position: position.map { min(1, max(0, $0)) }, operation: op, isClosed: closed,
                  isAssumed: entity.fields["assumed_state"]?.boolValue == true)
    }

    /// True while opening or closing. `false` doesn't prove the cover stands still: `operation` is
    /// `nil` if the device doesn't say.
    public var isMoving: Bool { operation == .opening || operation == .closing }
}
