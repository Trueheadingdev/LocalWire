// SPDX-License-Identifier: MIT
// Copyright (c) 2026 TrueHeading Digital. See LICENSE.

import Foundation

/// The latest state of every entity seen on one device. Merge `state` events into it.
///
/// Start with a new store on every `.connected`: the device then sends everything again, and
/// entities it no longer has disappear. After `.disconnected` the states here are only what was
/// last seen, so don't show them as current.
public struct EntityStore: Sendable, Equatable {
    /// Latest merged state per entity.
    public private(set) var entities: [EntityID: EntityState] = [:]
    /// Device details from the last `ping`.
    public private(set) var device: DeviceInfo?
    /// Which entities use a raw ID. The first burst after connecting says which entity is which;
    /// later events may carry only the raw ID.
    private var owners: [String: Set<EntityID>] = [:]
    /// Entities that came with their own domain and name, rather than being read from a raw ID.
    private var confirmed: Set<EntityID> = []
    /// The raw ID by which an entity's latest update found it, if the update didn't say its name.
    private var updatedByRawID: [EntityID: String] = [:]

    public init() {}

    /// Applies one event. Returns the entity's new state, if there is one.
    ///
    /// `nil` can also mean that states were removed, so look your entity up again after each event
    /// instead of keeping the last one returned.
    ///
    /// If an event could belong to several entities, none of them is up to date anymore, so all
    /// of them are removed: no state is better than a wrong "closed".
    @discardableResult
    public mutating func apply(_ event: ESPHomeEvent) -> EntityState? {
        switch event {
        case .state(let update):
            guard let id = owner(of: update) else { return nil }
            let known = EntityState(id: id, state: update.state, value: update.value, fields: update.fields)
            let merged = entities[id].map { $0.merging(known) } ?? known
            entities[id] = merged
            return merged
        case .ping(let info):
            if info.title != nil { device = info }
            else if var d = device { d.uptime = info.uptime; device = d }
            return nil
        default:
            return nil
        }
    }

    /// The entity an update is about, or `nil` if that can't be told.
    private mutating func owner(of update: EntityState) -> EntityID? {
        let nameID = update.fields["name_id"]?.stringValue
        let rawIDs = [nameID, update.fields["id"]?.stringValue].compactMap { $0 }
        var id = update.id
        let saysItsName = update.fields["domain"] != nil && update.fields["name"] != nil
        if !saysItsName, let raw = rawIDs.first, let known = owners[raw] {
            guard known.count == 1, let only = known.first else {
                for claimant in known { entities[claimant] = nil }
                return nil
            }
            id = only
            updatedByRawID[id] = raw
        }
        if saysItsName {
            // An earlier event may have had only a raw ID, read as a slug or a sub-device. That
            // guess would stay behind as a second door with an old state.
            confirmed.insert(id)
            updatedByRawID[id] = nil
            for raw in rawIDs {
                guard let guess = EntityID(raw), guess != id, !confirmed.contains(guess) else { continue }
                owners[raw]?.remove(guess)
                entities[guess] = nil
            }
        }
        if id.name != nil {
            for raw in rawIDs where owners[raw, default: []].insert(id).inserted {
                // Another entity uses this raw ID too, so its latest update may have been about
                // this one.
                for other in owners[raw, default: []] where other != id && updatedByRawID[other] == raw {
                    entities[other] = nil
                }
            }
        }
        return id
    }

    /// The latest state of one entity, if seen. Also finds an entity the device named only by its
    /// slug (`cover-garage_door`), or the reverse, unless more than one entity fits.
    /// A device that never sends names can't show which of two similar names, or
    /// which sub-device, a slug stands for.
    public subscript(id: EntityID) -> EntityState? {
        if let exact = entities[id] { return exact }
        let fits = entities.keys.filter {
            $0.domain == id.domain && $0.objectID == id.objectID && id.device == nil
                && ($0.name == nil || id.name == nil)
        }
        return fits.count == 1 ? entities[fits[0]] : nil
    }

    /// Entities of one domain, e.g. every `cover`.
    public func all(in domain: String) -> [EntityState] {
        entities.values.filter { $0.id.domain == domain }.sorted { $0.id.description < $1.id.description }
    }
}
