// SPDX-License-Identifier: MIT
// Copyright (c) 2026 TrueHeading Digital. See LICENSE.

import Foundation

/// A loosely typed JSON value. ESPHome's `value` field changes type by domain
/// (bool for binary sensors, number for sensors and covers, string for text sensors).
public enum JSONValue: Sendable, Hashable, Codable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case null
    case array([JSONValue])
    case object([String: JSONValue])

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let n = try? c.decode(Double.self) { self = .number(n) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let a = try? c.decode([JSONValue].self) { self = .array(a) }
        else { self = .object(try c.decode([String: JSONValue].self)) }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .string(let s): try c.encode(s)
        case .number(let n): try c.encode(n)
        case .bool(let b): try c.encode(b)
        case .null: try c.encodeNil()
        case .array(let a): try c.encode(a)
        case .object(let o): try c.encode(o)
        }
    }

    /// The value as a number (numbers, and numeric strings). `nil` for `"NaN"` and infinity,
    /// which ESPHome sends for a sensor or number without a reading yet.
    public var doubleValue: Double? {
        switch self {
        case .number(let n): n.isFinite ? n : nil
        case .bool(let b): b ? 1 : 0
        case .string(let s): Double(s).flatMap { $0.isFinite ? $0 : nil }
        default: nil
        }
    }

    /// The value as a boolean.
    public var boolValue: Bool? {
        switch self {
        case .bool(let b): b
        case .number(let n): n != 0
        case .string(let s): ["on", "true", "1"].contains(s.lowercased()) ? true
            : ["off", "false", "0"].contains(s.lowercased()) ? false : nil
        default: nil
        }
    }

    /// The value as a string.
    public var stringValue: String? {
        switch self {
        case .string(let s): s
        case .number(let n): String(n)
        case .bool(let b): String(b)
        default: nil
        }
    }

    /// A field of an object value.
    public subscript(key: String) -> JSONValue? {
        if case .object(let o) = self { return o[key] }
        return nil
    }
}
