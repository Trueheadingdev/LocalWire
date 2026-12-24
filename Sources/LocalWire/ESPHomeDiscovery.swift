// SPDX-License-Identifier: MIT
// Copyright (c) 2026 TrueHeading Digital. See LICENSE.

import Foundation
#if canImport(Network)
import Network
#endif

/// An ESPHome device found on the local network.
public struct DiscoveredDevice: Sendable, Hashable, Identifiable {
    /// The device's hostname (its mDNS service name), e.g. `garage-a1b2c3`.
    public let name: String
    /// The `friendly_name` from the TXT record, if the device sets one.
    public let friendlyName: String?
    /// `project_name` from the firmware, e.g. `vendor.product`. Lets apps filter to one product.
    public let projectName: String?
    /// From `project_version` in the TXT record.
    public let projectVersion: String?
    /// The ESPHome version the firmware was built with.
    public let esphomeVersion: String?
    /// MAC address, as the device reports it.
    public let mac: String?
    /// Every TXT record key, for fields not mapped above.
    public let txt: [String: String]

    /// The mDNS service name, unique on the network.
    public var id: String { name }
    /// `name.local`
    public var host: String { "\(name).local" }
    /// ESPHome's web server listens on port 80 unless the firmware changed it.
    ///
    /// `nil` if the name can't be a hostname or the port isn't valid. Anything on the network
    /// can advertise any name, so don't assume every result is a real ESPHome device.
    public func baseURL(port: Int = 80) -> URL? {
        let allowed = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_")
        guard !name.isEmpty, name.allSatisfy(allowed.contains), (1...65535).contains(port) else { return nil }
        return URL(string: port == 80 ? "http://\(host)" : "http://\(host):\(port)")
    }

    public init(name: String, txt: [String: String]) {
        self.name = name
        self.txt = txt
        friendlyName = txt["friendly_name"].flatMap { $0.isEmpty ? nil : $0 }
        projectName = txt["project_name"]
        projectVersion = txt["project_version"]
        esphomeVersion = txt["version"]
        mac = txt["mac"]
    }

    /// What to show a person: the friendly name, else the service name.
    public var displayName: String { friendlyName ?? name }
}

#if canImport(Network)
/// Browses for ESPHome devices (`_esphomelib._tcp`).
///
/// Devices advertise it when their firmware has ESPHome's native API (`api:`), as most do.
/// One with only `web_server` isn't found this way: ask for its address instead.
///
/// Your app's Info.plist needs `NSLocalNetworkUsageDescription` and
/// `NSBonjourServices` containing `_esphomelib._tcp`.
public final class ESPHomeDiscovery: Sendable {
    /// The Bonjour service ESPHome advertises.
    public static let serviceType = "_esphomelib._tcp"

    public init() {}

    /// The current list of devices, re-sent whenever it changes. Stops when iteration stops.
    ///
    /// - Parameter onProblem: called when browsing can't work right now, for example because
    ///   the person declined local network access. Without it, that looks like an empty network.
    ///   Browsing goes on by itself if the problem clears, except after a fatal error, which
    ///   also ends the stream.
    public func devices(onProblem: (@Sendable (NWError) -> Void)? = nil) -> AsyncStream<[DiscoveredDevice]> {
        AsyncStream { continuation in
            let browser = NWBrowser(for: .bonjourWithTXTRecord(type: Self.serviceType, domain: "local."),
                                    using: .tcp)
            browser.browseResultsChangedHandler = { results, _ in
                let devices = results.compactMap { result -> DiscoveredDevice? in
                    guard case .service(let name, _, _, _) = result.endpoint else { return nil }
                    var txt: [String: String] = [:]
                    if case .bonjour(let record) = result.metadata {
                        for (key, entry) in record {
                            if case .string(let value) = entry { txt[key] = value }
                        }
                    }
                    return DiscoveredDevice(name: name, txt: txt)
                }
                continuation.yield(devices.sorted { $0.displayName < $1.displayName })
            }
            browser.stateUpdateHandler = { state in
                switch state {
                case .waiting(let error):
                    onProblem?(error)
                case .failed(let error):
                    onProblem?(error)
                    continuation.finish()
                default:
                    break
                }
            }
            continuation.onTermination = { _ in browser.cancel() }
            browser.start(queue: .global(qos: .userInitiated))
        }
    }
}
#endif
