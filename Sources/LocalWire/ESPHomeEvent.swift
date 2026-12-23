// SPDX-License-Identifier: MIT
// Copyright (c) 2026 TrueHeading Digital. See LICENSE.

import Foundation

/// What the device says on `/events`.
public enum ESPHomeEvent: Sendable, Equatable {
    /// An entity's state. The first burst after connecting covers every entity.
    case state(EntityState)
    /// Keepalive. The first ping after connecting carries device info (title, comment, …);
    /// later ones only `uptime`.
    case ping(DeviceInfo)
    /// A log line, when the device exposes logs.
    case log(String)
    /// Anything else (`sorting_group`, future event types, unparseable data).
    case other(SSEMessage)

    public init(_ message: SSEMessage) {
        switch message.event {
        case "state", "message":
            if let s = EntityState(data: Data(message.data.utf8)) { self = .state(s) }
            else { self = .other(message) }
        case "ping":
            self = .ping(DeviceInfo(data: Data(message.data.utf8)))
        case "log":
            self = .log(message.data)
        default:
            self = .other(message)
        }
    }
}

/// Device details from the `ping` event.
public struct DeviceInfo: Sendable, Equatable {
    /// Friendly name (or hostname).
    public var title: String?
    /// The `comment` from the device config, if any.
    public var comment: String?
    /// Seconds since the device booted.
    public var uptime: Double?
    /// Every field of the ping payload, including ones not mapped above.
    public var fields: [String: JSONValue]

    public init(title: String? = nil, comment: String? = nil, uptime: Double? = nil, fields: [String: JSONValue] = [:]) {
        self.title = title; self.comment = comment; self.uptime = uptime; self.fields = fields
    }

    init(data: Data) {
        let o: [String: JSONValue]
        if case .object(let obj)? = try? JSONDecoder().decode(JSONValue.self, from: data) { o = obj } else { o = [:] }
        self.init(title: o["title"]?.stringValue, comment: o["comment"]?.stringValue,
                  uptime: o["uptime"]?.doubleValue, fields: o)
    }
}
