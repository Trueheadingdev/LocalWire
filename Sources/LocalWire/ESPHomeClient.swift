// SPDX-License-Identifier: MIT
// Copyright (c) 2026 TrueHeading Digital. See LICENSE.

import Foundation

/// Errors the client throws besides `URLError` (network problems pass through as-is).
public enum ESPHomeError: Error, Sendable, Equatable {
    /// The device answered with an HTTP error (404 unknown entity/action, 409 unsupported option, …).
    case http(status: Int, path: String)
    /// The response wasn't the JSON entity the API documents.
    case badResponse(path: String)
    /// The caller asked for something that can't be sent, such as a position that isn't a
    /// number or a name that could address another entity.
    case invalidValue(String)
}

extension ESPHomeError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .http(let status, let path): "The device answered HTTP \(status) for \(path)."
        case .badResponse(let path): "The answer for \(path) isn't what ESPHome sends."
        case .invalidValue(let what): "Can't send this value: \(what)."
        }
    }
}

/// REST client for ESPHome's `web_server` API (`/<domain>/<name>[/<action>]`).
///
/// Paths use the display-name format (`/cover/Garage%20Door`), which ESPHome serves from 2026.1.3
/// on. Older devices only know slugs (`/cover/garage_door`) and need `usesLegacyPaths: true`.
///
/// The client never tries the other format by itself after a 404. Different names can share one
/// slug, so a second try could move another door than the one asked for.
public actor ESPHomeClient {
    /// The device address the client was created with.
    public let baseURL: URL
    private let session: URLSession
    private let username: String?
    private let password: String?
    private let taskDelegate: DeviceTaskDelegate
    private let digestOnly: Bool
    private let usesLegacyPaths: Bool

    /// - Parameters:
    ///   - baseURL: e.g. `http://garage.local`, or the device's IP address.
    ///   - username/password: only if the device's `web_server` has `auth:` set. Both
    ///     `type: basic` and `type: digest` work.
    ///   - digestOnly: refuse `type: basic`, which sends the password in readable form. Set it
    ///     when your device uses `type: digest`; otherwise an impostor at its address could ask
    ///     for the readable form.
    ///   - usesLegacyPaths: for devices before ESPHome 2026.1.3. `DiscoveredDevice.esphomeVersion`
    ///     tells the version. Names that share a slug, such as "Gate +" and "Gate %", can't be
    ///     told apart on such a device, and sub-devices can't be reached.
    ///   - session: for reading and commands. `events()` always uses its own.
    public init(baseURL: URL, username: String? = nil, password: String? = nil,
                digestOnly: Bool = false, usesLegacyPaths: Bool = false,
                session: URLSession = ESPHomeClient.defaultSession) {
        self.baseURL = baseURL
        self.session = session
        self.username = username
        self.password = password
        self.digestOnly = digestOnly
        self.usesLegacyPaths = usesLegacyPaths
        taskDelegate = DeviceTaskDelegate(baseURL: baseURL, username: username, password: password,
                                          digestOnly: digestOnly)
    }

    /// No caching, no cookies, short timeouts: the device is on the local network.
    public static let defaultSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 10
        config.waitsForConnectivity = false
        return URLSession(configuration: config)
    }()

    // MARK: Reading

    /// `GET /<domain>/<name>`. Pass `detail: true` for `?detail=all` (adds name, icon, options, uom…).
    public func state(of entity: EntityID, detail: Bool = false) async throws -> EntityState {
        let data = try await send("GET", entity, action: nil,
                                  query: detail ? [URLQueryItem(name: "detail", value: "all")] : [])
        guard let state = EntityState(data: data) else {
            throw ESPHomeError.badResponse(path: entity.description)
        }
        guard ESPHomeClient.isAnswer(state.id, about: entity) else {
            throw ESPHomeError.badResponse(path: entity.description)
        }
        return state
    }

    /// Firmware that also accepts slugs may answer `/cover/door` with the state of "Door".
    /// An answer without the sub-device could be the main device's door of the same name.
    private static func isAnswer(_ answer: EntityID, about asked: EntityID) -> Bool {
        if answer.name != nil, asked.name != nil { return answer == asked }
        // One of them is only a slug, which can't name a sub-device.
        return answer.legacyID == asked.legacyID && asked.device == nil && answer.device == nil
    }

    // MARK: Commands

    /// `POST /<domain>/<name>/<action>?<query>`. The low-level call the helpers below use.
    ///
    /// Success means the device accepted the command, not that anything moved: follow `events()`.
    /// After a timeout the command may still have run, so check the state before sending it again.
    public func perform(_ action: String, on entity: EntityID, query: [URLQueryItem] = []) async throws {
        _ = try await send("POST", entity, action: action, query: query)
    }

    /// Opens a cover (garage door, gate, blind).
    public func openCover(_ cover: EntityID) async throws { try await perform("open", on: cover) }
    /// Closes a cover. Garage openers may warn (lights, beeps) before moving.
    public func closeCover(_ cover: EntityID) async throws { try await perform("close", on: cover) }
    /// Stops a moving cover where it is.
    public func stopCover(_ cover: EntityID) async throws { try await perform("stop", on: cover) }
    /// Opens a closed cover, closes an open one, or stops a moving one (device-defined).
    public func toggleCover(_ cover: EntityID) async throws { try await perform("toggle", on: cover) }
    /// 0 = closed, 1 = open. ESPHome answers 409 if the cover doesn't support position.
    public func setCover(_ cover: EntityID, position: Double) async throws {
        // Without this, "not a number" would be clamped to 0 and close the door.
        guard position.isFinite else { throw ESPHomeError.invalidValue("position \(position)") }
        try await perform("set", on: cover,
                          query: [URLQueryItem(name: "position", value: String(min(1, max(0, position))))])
    }

    /// Works for `light`, `switch` and `fan`.
    public func turnOn(_ entity: EntityID) async throws { try await perform("turn_on", on: entity) }
    /// Turns off a light, switch or fan.
    public func turnOff(_ entity: EntityID) async throws { try await perform("turn_off", on: entity) }
    /// Toggles a light, switch or fan.
    public func toggle(_ entity: EntityID) async throws { try await perform("toggle", on: entity) }

    /// Light with brightness 0…255.
    public func turnOn(light: EntityID, brightness: Int) async throws {
        try await perform("turn_on", on: light,
                          query: [URLQueryItem(name: "brightness", value: String(min(255, max(0, brightness))))])
    }

    /// Presses a button entity.
    public func press(_ button: EntityID) async throws { try await perform("press", on: button) }
    /// Locks a lock entity.
    public func lock(_ lock: EntityID) async throws { try await perform("lock", on: lock) }
    /// Unlocks a lock entity.
    public func unlock(_ lock: EntityID) async throws { try await perform("unlock", on: lock) }
    /// Chooses an option on a select entity.
    public func select(_ select: EntityID, option: String) async throws {
        try await perform("set", on: select, query: [URLQueryItem(name: "option", value: option)])
    }
    /// Sets a number entity to `value`.
    public func set(_ number: EntityID, value: Double) async throws {
        guard value.isFinite else { throw ESPHomeError.invalidValue("value \(value)") }
        try await perform("set", on: number, query: [URLQueryItem(name: "value", value: String(value))])
    }

    // MARK: Events

    /// The live `/events` stream with automatic reconnect. See `ESPHomeEventStream`.
    public nonisolated func events(policy: ESPHomeEventStream.Policy = .init()) -> AsyncStream<ESPHomeEventStream.Update> {
        ESPHomeEventStream(url: baseURL.appending(path: "events"), username: username,
                           password: password, digestOnly: digestOnly, policy: policy).updates()
    }

    // MARK: Transport

    private func send(_ method: String, _ entity: EntityID, action: String?, query: [URLQueryItem]) async throws -> Data {
        var path = try self.path(for: entity)
        if let action {
            try ESPHomeClient.checkSegment(action, "action")
            path += "/" + EntityID.encode(action)
        }
        return try await request(method, path: path, query: query)
    }

    /// The one path that means this entity on this device. Throws rather than guess.
    private func path(for entity: EntityID) throws -> String {
        try ESPHomeClient.checkSegment(entity.domain, "domain")
        if let name = entity.name { try ESPHomeClient.checkSegment(name, "name") }
        if let device = entity.device { try ESPHomeClient.checkSegment(device, "device") }
        // An ID without a name was given, or sent by the device, as a slug.
        guard usesLegacyPaths || entity.name == nil else { return entity.path ?? entity.legacyPath }
        guard entity.device == nil else {
            // `/cover/door` could be another door.
            throw ESPHomeError.invalidValue("\(entity) has no legacy path")
        }
        try ESPHomeClient.checkSegment(entity.objectID, "ID")
        return entity.legacyPath
    }

    /// Refuses text that could shift the parts of a path and so address something else. Whether
    /// devices split a path before or after decoding `%2F` hasn't been tried on one.
    private static func checkSegment(_ text: String, _ what: String) throws {
        guard !text.isEmpty, text != ".", text != "..", !text.contains("/") else {
            throw ESPHomeError.invalidValue("\(what) \"\(text)\"")
        }
    }

    private func request(_ method: String, path: String, query: [URLQueryItem]) async throws -> Data {
        // Build the URL from an already-encoded path so `%2B`, `%25` survive untouched.
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
            throw URLError(.badURL)
        }
        let basePath = components.percentEncodedPath.hasSuffix("/")
            ? String(components.percentEncodedPath.dropLast()) : components.percentEncodedPath
        components.percentEncodedPath = basePath + path
        if !query.isEmpty {
            components.percentEncodedQueryItems = query.map {
                URLQueryItem(name: EntityID.encode($0.name), value: $0.value.map(EntityID.encode))
            }
        }
        guard let url = components.url else { throw URLError(.badURL) }
        var req = URLRequest(url: url)
        req.httpMethod = method
        let delegate = taskDelegate.forNewRequest()
        let data: Data, response: URLResponse
        do {
            (data, response) = try await session.data(for: req, delegate: delegate)
        } catch {
            if let status = delegate.refusedStatus { throw ESPHomeError.http(status: status, path: path) }
            throw error
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw ESPHomeError.http(status: status, path: path) }
        // Something else may answer at this address, such as a router's login page. The type alone
        // says little: small web servers may label an empty answer as HTML.
        let start = String(decoding: data.prefix(1024), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines.union(["\u{FEFF}"]))
        guard !start.hasPrefix("<") else {
            throw ESPHomeError.badResponse(path: path)
        }
        return data
    }
}
