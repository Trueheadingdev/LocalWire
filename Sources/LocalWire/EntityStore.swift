// SPDX-License-Identifier: MIT
// Copyright (c) 2026 TrueHeading Digital. See LICENSE.

import Foundation

/// The latest state of every entity seen on one device. Merge `state` events into it.
public struct EntityStore: Sendable, Equatable {
    /// Latest merged state per entity.
    public private(set) var entities: [EntityID: EntityState] = [:]
    /// Device details from the last `ping`.
    public private(set) var device: DeviceInfo?

    public init() {}

    /// Applies one event. Returns the entity that changed, if any.
    @discardableResult
    public mutating func apply(_ event: ESPHomeEvent) -> EntityState? {
        switch event {
        case .state(let s):
            let merged = entities[s.id].map { $0.merging(s) } ?? s
            entities[s.id] = merged
            return merged
        case .ping(let info):
            if info.title != nil { device = info }
            else if var d = device { d.uptime = info.uptime; device = d }
            return nil
        default:
            return nil
        }
    }

    /// The latest state of one entity, if seen.
    public subscript(id: EntityID) -> EntityState? { entities[id] }

    /// Entities of one domain, e.g. every `cover`.
    public func all(in domain: String) -> [EntityState] {
        entities.values.filter { $0.id.domain == domain }.sorted { $0.id.description < $1.id.description }
    }
}
