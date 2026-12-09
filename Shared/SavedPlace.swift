//
//  SavedPlace.swift
//  Tyri
//
//  Reusable geographic place (e.g. Home, Office) shared across blocks.
//  Compiled into BOTH Tyri and TyriMonitor via the synchronized Shared/ folder.
//

import Foundation

struct SavedPlace: Identifiable, Codable, Equatable, Hashable {
    static let minRadiusMeters: Double = 100
    static let maxRadiusMeters: Double = 1000
    static let defaultRadiusMeters: Double = 150

    let id: UUID
    var name: String
    var latitude: Double
    var longitude: Double
    var radiusMeters: Double
    var addressSummary: String?
    var createdAt: Date

    init(
        id: UUID = UUID(),
        name: String,
        latitude: Double,
        longitude: Double,
        radiusMeters: Double = SavedPlace.defaultRadiusMeters,
        addressSummary: String? = nil,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.latitude = latitude
        self.longitude = longitude
        self.radiusMeters = Self.clampedRadius(radiusMeters)
        self.addressSummary = addressSummary
        self.createdAt = createdAt
    }

    static func clampedRadius(_ value: Double) -> Double {
        min(max(value, minRadiusMeters), maxRadiusMeters)
    }

    /// Returns `[]` when no places have been saved yet, or `nil` if persisted data is unreadable.
    static func loadAll() -> [SavedPlace]? {
        guard let data = SharedDefaults.suite.data(forKey: SharedDefaults.Keys.places) else {
            return []
        }
        return try? JSONDecoder().decode([SavedPlace].self, from: data)
    }

    static func load(id: UUID) -> SavedPlace? {
        loadAll()?.first(where: { $0.id == id })
    }
}
