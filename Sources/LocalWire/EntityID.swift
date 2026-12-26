// SPDX-License-Identifier: MIT
// Copyright (c) 2026 TrueHeading Digital. See LICENSE.

import Foundation

/// Identifies one entity on an ESPHome device, across ESPHome's two ID formats.
///
/// - Legacy: SSE `id` is `"cover-garage_door"` (before 2026.8), REST path `/cover/garage_door`
///   (before 2026.7).
/// - New (2026.1.3+ as `name_id`, 2026.8+ as `id`): `"cover/Garage Door"`, REST path `/cover/Garage%20Door`.
///
/// Two IDs are equal only when every part is. `"cover-gate__"` can stand for "Gate +" and for
/// "Gate %", so an ID that is only a slug never equals a named one. To find an entity whichever
/// way the device named it, look it up in an `EntityStore`.
public struct EntityID: Sendable, Hashable, CustomStringConvertible {
    /// ESPHome domain with underscores, e.g. `binary_sensor`.
    public let domain: String
    /// Display name, e.g. `Garage Door`. `nil` when only a legacy ID was seen.
    public let name: String?
    /// Sub-device name, when the device groups entities under sub-devices.
    public let device: String?
    /// Legacy slug, e.g. `garage_door`.
    public let objectID: String

    /// Domains this package recognizes when splitting a legacy ID.
    public static let knownDomains: [String] = [
        "alarm_control_panel", "binary_sensor", "text_sensor", "date_time", "datetime",
        "water_heater", "media_player", "infrared", "climate", "sensor", "switch", "button",
        "light", "fan", "cover", "number", "select", "lock", "valve", "text", "date", "time",
        "event", "update", "siren",
    ].sorted { $0.count > $1.count }

    public init(domain: String, name: String, device: String? = nil) {
        self.domain = domain
        self.name = name
        self.device = device
        self.objectID = EntityID.objectID(for: name)
    }

    private init(domain: String, objectID: String) {
        self.domain = domain
        self.name = nil
        self.device = nil
        self.objectID = objectID
    }

    /// Parses an ID in either format: `"cover/Garage Door"` or `"cover-garage_door"`.
    /// With a second slash, the middle part is the sub-device: `"cover/Bay 2/Door"`.
    ///
    /// A few legacy IDs are ambiguous: `"text-sensor-x"` is read as the `text_sensor` "x", though
    /// it could be a `text` entity with the slug `sensor-x`.
    public init?(_ raw: String) {
        if let slash = raw.firstIndex(of: "/") {
            let domain = String(raw[..<slash])
            let rest = raw[raw.index(after: slash)...]
            guard !domain.isEmpty, !rest.isEmpty else { return nil }
            if let second = rest.firstIndex(of: "/"), second != rest.startIndex,
               rest.index(after: second) != rest.endIndex {
                self.init(domain: domain, name: String(rest[rest.index(after: second)...]),
                          device: String(rest[..<second]))
            } else {
                self.init(domain: domain, name: String(rest))
            }
            return
        }
        for domain in EntityID.knownDomains {
            // ESPHome's docs show `binary_sensor-door`. The form with only hyphens is accepted too.
            for spelling in [domain, domain.replacingOccurrences(of: "_", with: "-")] {
                let prefix = spelling + "-"
                if raw.hasPrefix(prefix), raw.count > prefix.count {
                    self.init(domain: domain, objectID: String(raw.dropFirst(prefix.count)))
                    return
                }
            }
        }
        return nil
    }

    /// Characters a legacy object ID may contain.
    private static let slugCharacters = Set("abcdefghijklmnopqrstuvwxyz0123456789-_")

    /// Builds the legacy object ID for a display name: ASCII letters are lowercased, and each
    /// character a slug can't contain (spaces and accented letters included) becomes one `_`.
    /// `"Pre-close Warning"` → `"pre-close_warning"`, `"Café"` → `"caf_"`.
    ///
    /// Some firmware may write one `_` per byte instead, so legacy IDs of names with accented
    /// letters might not match. Not checked on a device.
    public static func objectID(for name: String) -> String {
        String(name.unicodeScalars.map { scalar in
            let character = Character(scalar)
            let candidate = scalar.isASCII ? Character(character.lowercased()) : character
            return slugCharacters.contains(candidate) ? candidate : "_"
        })
    }

    /// New-format ID string, `"cover/Garage Door"`, or the legacy one if the name is unknown.
    public var description: String {
        if let name { return "\(domain)/\(device.map { "\($0)/" } ?? "")\(name)" }
        return legacyID
    }

    /// `"cover-garage_door"`, `"binary_sensor-obstruction"`
    public var legacyID: String { domain + "-" + objectID }

    /// REST path in the new format, percent-encoded: `/cover/Garage%20Door`.
    /// `nil` when only the legacy ID is known.
    public var path: String? {
        guard let name else { return nil }
        var parts = [EntityID.encode(domain)]
        if let device { parts.append(EntityID.encode(device)) }
        parts.append(EntityID.encode(name))
        return "/" + parts.joined(separator: "/")
    }

    /// REST path in the legacy format: `/cover/garage_door`. Not served from ESPHome 2026.7 on.
    /// It can't name a sub-device.
    public var legacyPath: String { "/\(EntityID.encode(domain))/\(EntityID.encode(objectID))" }

    /// Percent-encodes a path segment. Encodes everything but unreserved characters, so
    /// `+` becomes `%2B` and `%` becomes `%25` (both appear in real entity names).
    static func encode(_ segment: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return segment.addingPercentEncoding(withAllowedCharacters: allowed) ?? segment
    }
}
