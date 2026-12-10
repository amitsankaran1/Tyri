//
//  LocationPresence.swift
//  Tyri
//
//  App Group shared ledger of observed SavedPlace presence.
//  Written by the host app (LocationMonitorManager) under EnforcementTransaction;
//  read by both the host app and TyriMonitor.
//

import Foundation

enum PlacePresence: String, Codable, Equatable, Hashable {
    case inside
    case outside
    case unknown
}

struct PlacePresenceRecord: Codable, Equatable {
    var state: PlacePresence
    var updatedAt: Date
    var lastEnterAt: Date?
    var lastExitAt: Date?
    var source: String
}

enum LocationPresenceStore {
    static func record(for placeID: UUID) -> PlacePresenceRecord? {
        guard let data = SharedDefaults.suite.data(forKey: SharedDefaults.Keys.placePresence(placeID: placeID)) else {
            return nil
        }
        return try? JSONDecoder().decode(PlacePresenceRecord.self, from: data)
    }

    static func save(_ record: PlacePresenceRecord, for placeID: UUID) {
        guard let data = try? JSONEncoder().encode(record) else { return }
        SharedDefaults.suite.set(data, forKey: SharedDefaults.Keys.placePresence(placeID: placeID))
    }

    static func remove(for placeID: UUID) {
        SharedDefaults.suite.removeObject(forKey: SharedDefaults.Keys.placePresence(placeID: placeID))
    }

    /// Records a presence observation. Only genuine state transitions
    /// (`.inside -> .outside` or `.outside -> .inside`) stamp `lastExitAt` / `lastEnterAt`
    /// so initial `.unknown -> .outside` reports never falsely trigger `.onExit`.
    @discardableResult
    static func transition(
        placeID: UUID,
        to newState: PlacePresence,
        source: String,
        now: Date = Date()
    ) -> (previous: PlacePresence, current: PlacePresenceRecord) {
        let existing = record(for: placeID)
        let previous = existing?.state ?? .unknown
        var lastEnterAt = existing?.lastEnterAt
        var lastExitAt = existing?.lastExitAt

        if previous == .inside && newState == .outside {
            lastExitAt = now
        } else if previous != .inside && newState == .inside {
            lastEnterAt = now
        }

        let updated = PlacePresenceRecord(
            state: newState,
            updatedAt: now,
            lastEnterAt: lastEnterAt,
            lastExitAt: lastExitAt,
            source: source
        )
        save(updated, for: placeID)
        return (previous, updated)
    }

    static func locationError(for blockID: UUID) -> String? {
        SharedDefaults.suite.string(forKey: SharedDefaults.Keys.locationError(blockID: blockID))
    }

    static func setLocationError(_ message: String?, for blockID: UUID) {
        let key = SharedDefaults.Keys.locationError(blockID: blockID)
        if let message, !message.isEmpty {
            SharedDefaults.suite.set(message, forKey: key)
        } else {
            SharedDefaults.suite.removeObject(forKey: key)
        }
    }
}
