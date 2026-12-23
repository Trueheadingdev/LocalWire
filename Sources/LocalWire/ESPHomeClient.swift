// SPDX-License-Identifier: MIT
// Copyright (c) 2026 TrueHeading Digital. See LICENSE.

import Foundation

/// Errors the client throws besides `URLError` (network problems pass through as-is).
public enum ESPHomeError: Error, Sendable, Equatable {
    /// The device answered with an HTTP error (404 unknown entity/action, 409 unsupported option, …).
    case http(status: Int, path: String)
    /// The response wasn't the JSON entity the API documents.
    case badResponse(path: String)
}

/// REST client for ESPHome's `web_server` API (`/<domain>/<name>[/<action>]`).
///
/// Paths use the new display-name format (`/cover/Garage%20Door`). If a device answers 404,
/// the client retries once with the legacy slug (`/cover/garage_door`) and remembers which
/// format that device speaks. Devices on ESPHome 2026.1.3–2026.6 accept both.
public actor ESPHomeClient {
    /// The device address the client was created with.
    public let baseURL: URL
    private let session: URLSession
    private let authorization: String?
    private var prefersLegacyPaths = false

    /// - Parameters:
    ///   - baseURL: e.g. `http://garage.local`, or the device's IP address.
    ///   - username/password: only if the device's `web_server` has `auth:` set.
    public init(baseURL: URL, username: String? = nil, password: String? = nil,
                session: URLSession = ESPHomeClient.defaultSession) {
        self.baseURL = baseURL
        self.session = session
        if let username, let password {
            authorization = "Basic " + Data("\(username):\(password)".utf8).base64EncodedString()
        } else {
            authorization = nil
        }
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
        return state
    }

    // MARK: Commands

    /// `POST /<domain>/<name>/<action>?<query>`. The low-level call the helpers below use.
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
        try await perform("set", on: number, query: [URLQueryItem(name: "value", value: String(value))])
    }

    // MARK: Events

    /// The live `/events` stream with automatic reconnect. See `ESPHomeEventStream`.
    public nonisolated func events(policy: ESPHomeEventStream.Policy = .init()) -> AsyncStream<ESPHomeEventStream.Update> {
        ESPHomeEventStream(url: baseURL.appending(path: "events"), authorization: authorization,
                           policy: policy).updates()
    }

    // MARK: Transport

    private func send(_ method: String, _ entity: EntityID, action: String?, query: [URLQueryItem]) async throws -> Data {
        let newPath = entity.path
        let order: [String] = if let newPath {
            prefersLegacyPaths ? [entity.legacyPath, newPath] : [newPath, entity.legacyPath]
        } else {
            [entity.legacyPath]
        }
        var lastError: Error = ESPHomeError.badResponse(path: entity.description)
        for (index, path) in order.enumerated() {
            do {
                let data = try await request(method, path: path + (action.map { "/\($0)" } ?? ""), query: query)
                if index > 0 { prefersLegacyPaths = (path == entity.legacyPath) }
                return data
            } catch ESPHomeError.http(404, let p) {
                lastError = ESPHomeError.http(status: 404, path: p)
                continue
            }
        }
        throw lastError
    }

    private func request(_ method: String, path: String, query: [URLQueryItem]) async throws -> Data {
        // Build the URL from an already-encoded path so `%2B`, `%25` survive untouched.
        var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)!
        let basePath = components.percentEncodedPath.hasSuffix("/")
            ? String(components.percentEncodedPath.dropLast()) : components.percentEncodedPath
        components.percentEncodedPath = basePath + path
        if !query.isEmpty {
            components.percentEncodedQueryItems = query.map {
                URLQueryItem(name: $0.name, value: $0.value.map(EntityID.encode))
            }
        }
        var req = URLRequest(url: components.url!)
        req.httpMethod = method
        if let authorization { req.setValue(authorization, forHTTPHeaderField: "Authorization") }
        let (data, response) = try await session.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw ESPHomeError.http(status: status, path: path) }
        return data
    }
}
