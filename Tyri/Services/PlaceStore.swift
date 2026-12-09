//
//  PlaceStore.swift
//  Tyri
//
//  Persists `[SavedPlace]` (reusable geographic places) to the App Group suite. Host-only.
//

import Foundation
import Combine

@MainActor
final class PlaceStore: ObservableObject {
    static let shared = PlaceStore()

    @Published private(set) var places: [SavedPlace] = []
    @Published private(set) var loadError: String?

    private let placesKey = SharedDefaults.Keys.places
    private var defaults: UserDefaults { SharedDefaults.suite }
    private var saveTask: Task<Void, Never>?

    private init() {
        load()
    }

    // MARK: - Public API

    func place(id: UUID) -> SavedPlace? {
        places.first(where: { $0.id == id })
    }

    func insert(_ item: SavedPlace) {
        guard loadError == nil else { return }
        guard !places.contains(where: { $0.id == item.id }) else { return }
        var clamped = item
        clamped.radiusMeters = SavedPlace.clampedRadius(item.radiusMeters)
        places.append(clamped)
        flush()
        LocationMonitorManager.shared.syncMonitoredPlaces()
    }

    func update(_ place: SavedPlace, blockStore: BlockStore = .shared, screenTime: ScreenTimeManager = .shared) {
        guard loadError == nil else { return }
        guard let transition = EnforcementTransaction.begin() else { return }
        defer { ForegroundRecovery.shared.finish(transition) }

        guard let idx = places.firstIndex(where: { $0.id == place.id }) else { return }
        var updated = place
        updated.radiusMeters = SavedPlace.clampedRadius(place.radiusMeters)
        // Store-level SM-06 guard: while any referencing block is active, only renaming is allowed.
        if hasActiveReferencingBlock(placeID: place.id, blocks: blockStore.blocks, screenTime: screenTime) {
            let existing = places[idx]
            updated.latitude = existing.latitude
            updated.longitude = existing.longitude
            updated.radiusMeters = existing.radiusMeters
            updated.addressSummary = existing.addressSummary
        }
        places[idx] = updated
        flush()
        LocationMonitorManager.shared.syncMonitoredPlaces()
    }

    /// Deletes a saved place only when no referencing block is currently active.
    /// Detaches references from inactive blocks and flushes before stopping monitoring (SM-02).
    @discardableResult
    func delete(id: UUID, blockStore: BlockStore = .shared, screenTime: ScreenTimeManager = .shared) -> Bool {
        guard loadError == nil, blockStore.loadError == nil else { return false }
        guard let transition = EnforcementTransaction.begin() else { return false }
        defer { ForegroundRecovery.shared.finish(transition) }

        guard !hasActiveReferencingBlock(placeID: id, blocks: blockStore.blocks, screenTime: screenTime) else {
            return false
        }
        for var block in blockStore.blocks where block.referencedPlaceIDs.contains(id) {
            block.startConditions.removeAll { $0.placeID == id }
            block.endConditions.removeAll { $0.placeID == id }
            LocationPresenceStore.setLocationError(nil, for: block.id)
            blockStore.update(block)
        }
        blockStore.flush()
        places.removeAll(where: { $0.id == id })
        flush()
        LocationPresenceStore.remove(for: id)
        LocationMonitorManager.shared.syncMonitoredPlaces()
        return true
    }

    func blockCount(for placeID: UUID, in blocks: [BlockRule]) -> Int {
        blocks.filter { $0.referencedPlaceIDs.contains(placeID) }.count
    }

    func hasActiveReferencingBlock(
        placeID: UUID,
        blocks: [BlockRule],
        screenTime: ScreenTimeManager = .shared
    ) -> Bool {
        blocks.contains { $0.referencedPlaceIDs.contains(placeID) && screenTime.isBlockActive($0) }
    }

    // MARK: - Persistence

    func flush() {
        saveTask?.cancel()
        persistNow()
    }

    func reload() {
        load()
    }

    private func persistNow() {
        guard loadError == nil else { return }
        do {
            let data = try JSONEncoder().encode(places)
            defaults.set(data, forKey: placesKey)
        } catch {
            print("❌ Failed to encode places: \(error)")
        }
    }

    private func load() {
        guard let data = defaults.data(forKey: placesKey) else {
            places = []
            loadError = nil
            return
        }
        do {
            places = try JSONDecoder().decode([SavedPlace].self, from: data)
            loadError = nil
        } catch {
            print("❌ Failed to decode places: \(error)")
            loadError = "Saved places could not be read. Your original data has been kept."
        }
    }
}
