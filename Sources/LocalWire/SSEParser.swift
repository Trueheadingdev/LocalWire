// SPDX-License-Identifier: MIT
// Copyright (c) 2026 TrueHeading Digital. See LICENSE.

import Foundation

/// One Server-Sent Events message.
public struct SSEMessage: Sendable, Equatable {
    /// Event type (`message` when the server sends none).
    public var event: String
    /// The data lines, joined with newlines.
    public var data: String
    /// The last event ID, if sent.
    public var id: String?
    /// The server's reconnect hint, in milliseconds.
    public var retry: Int?

    public init(event: String = "message", data: String, id: String? = nil, retry: Int? = nil) {
        self.event = event; self.data = data; self.id = id; self.retry = retry
    }
}

/// Incremental parser for `text/event-stream` (WHATWG spec): handles `\r\n`, `\n` and `\r`
/// line endings, comment lines (`:`), multi-line `data:`, and bytes split across chunks.
/// A message over `maxMessageBytes` stops the parser, so a broken sender can't fill the memory.
/// ESPHome ends lines with `\r\n` and names its events `state`, `ping` and `log`.
public struct SSEParser: Sendable {
    private var buffer: [UInt8] = []
    private var lastWasCR = false
    private var event = ""
    private var data: [String] = []
    private var hasData = false
    private var id: String?
    private var retry: Int?
    private var dataBytes = 0

    /// Longest message accepted. ESPHome's are a few kilobytes at most.
    public let maxMessageBytes: Int
    /// True once a message passed the limit. The parser then ignores everything; start a new one.
    public private(set) var isOverflowing = false

    public init(maxMessageBytes: Int = 256 * 1024) { self.maxMessageBytes = maxMessageBytes }

    /// Feeds raw bytes; returns every message completed by them.
    public mutating func feed<S: Sequence>(_ bytes: S) -> [SSEMessage] where S.Element == UInt8 {
        var out: [SSEMessage] = []
        for byte in bytes {
            if let message = feed(byte: byte) { out.append(message) }
        }
        return out
    }

    /// Feeds one byte; returns a message when that byte completes one.
    public mutating func feed(byte: UInt8) -> SSEMessage? {
        if isOverflowing { return nil }
        if byte == 0x0A, lastWasCR { lastWasCR = false; return nil }   // \n after \r
        lastWasCR = byte == 0x0D
        if byte == 0x0A || byte == 0x0D { return endLine() }
        buffer.append(byte)
        if buffer.count + dataBytes > maxMessageBytes {
            isOverflowing = true
            buffer = []; data = []
        }
        return nil
    }

    /// Convenience for tests: feeds a string as UTF-8.
    public mutating func feed(_ string: String) -> [SSEMessage] { feed(Array(string.utf8)) }

    private mutating func endLine() -> SSEMessage? {
        defer { buffer.removeAll(keepingCapacity: true) }
        if buffer.isEmpty { return dispatch() }
        let line = String(decoding: buffer, as: UTF8.self)
        if line.hasPrefix(":") { return nil }
        let field: Substring, value: Substring
        if let colon = line.firstIndex(of: ":") {
            field = line[..<colon]
            var v = line[line.index(after: colon)...]
            if v.first == " " { v = v.dropFirst() }
            value = v
        } else {
            field = Substring(line); value = ""
        }
        switch field {
        case "event": event = String(value)
        case "data": data.append(String(value)); hasData = true; dataBytes += buffer.count
        case "id": if !value.contains("\0") { id = String(value) }
        case "retry": if let n = Int(value) { retry = n }
        default: break
        }
        return nil
    }

    private mutating func dispatch() -> SSEMessage? {
        defer { event = ""; data = []; hasData = false; retry = nil; dataBytes = 0 }
        guard hasData else { return nil }
        return SSEMessage(event: event.isEmpty ? "message" : event,
                          data: data.joined(separator: "\n"), id: id, retry: retry)
    }
}
