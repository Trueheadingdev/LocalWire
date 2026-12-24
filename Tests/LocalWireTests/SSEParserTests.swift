// SPDX-License-Identifier: MIT
// Copyright (c) 2026 TrueHeading Digital. See LICENSE.

import Foundation
import Testing
@testable import LocalWire

@Suite struct SSEParserTests {
    @Test func parsesNamedEventsWithCRLF() {
        var p = SSEParser()
        let out = p.feed("retry: 30000\r\nid: 42\r\nevent: ping\r\ndata: {\"uptime\":1}\r\n\r\n")
        #expect(out == [SSEMessage(event: "ping", data: "{\"uptime\":1}", id: "42", retry: 30000)])
    }

    @Test func handlesLFAndCRLineEndings() {
        var p = SSEParser()
        #expect(p.feed("data: a\n\n").map(\.data) == ["a"])
        #expect(p.feed("data: b\r\r").map(\.data) == ["b"])
    }

    @Test func ignoresCommentsAndEmptyEvents() {
        var p = SSEParser()
        #expect(p.feed(":\r\n\r\n: keepalive\n\nevent: ping\n\n").isEmpty)
    }

    @Test func joinsMultiLineData() {
        var p = SSEParser()
        #expect(p.feed("data: one\ndata: two\n\n").first?.data == "one\ntwo")
    }

    @Test func defaultsEventNameToMessage() {
        var p = SSEParser()
        #expect(p.feed("data:x\n\n").first?.event == "message")
    }

    @Test(arguments: ["events-esphome-2026.12.txt", "events-esphome-2026.4.txt", "events-esphome-2025.txt"])
    func byteAtATimeMatchesWholeBuffer(fixture: String) throws {
        let bytes = try Fixture.data(fixture)
        var whole = SSEParser()
        let expected = whole.feed(bytes)
        var trickle = SSEParser()
        var got: [SSEMessage] = []
        for b in bytes { if let m = trickle.feed(byte: b) { got.append(m) } }
        #expect(got == expected)
        #expect(!got.isEmpty)
    }

    @Test(arguments: [String(repeating: "a", count: 200), String(repeating: "data: 1234567890\n", count: 20)])
    func stopsAtTheSizeLimit(flood: String) {
        var p = SSEParser(maxMessageBytes: 100)
        #expect(p.feed(flood).isEmpty)
        #expect(p.isOverflowing)
        #expect(p.feed("\n\ndata: later\n\n").isEmpty)
    }

    @Test func sizeLimitCountsOneMessageNotTheWholeStream() {
        var p = SSEParser(maxMessageBytes: 100)
        #expect(p.feed(String(repeating: "data: 1234567890\n\n", count: 50)).count == 50)
        #expect(!p.isOverflowing)
    }

    @Test func survivesChunkSplitInsideCRLF() {
        var p = SSEParser()
        #expect(p.feed("data: a\r").isEmpty)
        #expect(p.feed("\n\r").map(\.data) == ["a"])
        #expect(p.feed("\ndata: b\r\n\r\n").map(\.data) == ["b"])
    }
}
