//
//  LocationMonitorManager.swift
//  Tyri
//
//  Host-app CoreLocation geofence monitor for SavedPlace conditions.
//  Registers one CLCircularRegion per unique referenced SavedPlace (<= 20 system limit),
//  writes PlacePresenceRecord to App Group under EnforcementTransaction, and reconciles
//  matching schedule blocks on genuine enter/exit transitions.
//

import CoreLocation
import Combine
import Foundation
#if canImport(UIKit)
import UIKit
#endif

@MainActor
final class LocationMonitorManager: NSObject, ObservableObject {
    static let shared = LocationMonitorManager()
    static let regionPrefix = "place."
    static let maxMonitoredRegions = 20

    @Published private(set) var authorizationStatus: CLAuthorizationStatus
    @Published private(set) var accuracyAuthorization: CLAccuracyAuthorization
    @Published private(set) var presenceByPlaceID: [UUID: PlacePresenceRecord] = [:]

    private let manager = CLLocationManager()
    private var started = false

    private override init() {
        self.authorizationStatus = manager.authorizationStatus
        self.accuracyAuthorization = manager.accuracyAuthorization
        super.init()
        manager.delegate = self
    }

    var hasAlwaysPreciseLocation: Bool {
        authorizationStatus == .authorizedAlways && accuracyAuthorization == .fullAccuracy
    }

    var statusLabel: String {
        switch authorizationStatus {
        case .authorizedAlways:
            return accuracyAuthorization == .fullAccuracy ? "Always (Precise)" : "Always (Approximate)"
        case .authorizedWhenInUse:
            return "While Using Only"
        case .denied, .restricted:
            return "Not allowed"
        case .notDetermined:
            return "Not set"
        @unknown default:
            return "Unknown"
        }
    }

    func start() {
        guard !started else {
            refreshAuthorizationStatus()
            syncMonitoredPlaces()
            return
        }
        started = true
        refreshAuthorizationStatus()
        loadCachedPresence()
        syncMonitoredPlaces()
    }

    func refreshAuthorizationStatus() {
        authorizationStatus = manager.authorizationStatus
        accuracyAuthorization = manager.accuracyAuthorization
    }

    func requestAccess() {
        refreshAuthorizationStatus()
        switch authorizationStatus {
        case .notDetermined:
            manager.requestWhenInUseAuthorization()
        case .authorizedWhenInUse:
            manager.requestAlwaysAuthorization()
        case .denied, .restricted, .authorizedAlways:
            openSystemSettings()
        @unknown default:
            openSystemSettings()
        }
    }

    func openSystemSettings() {
        #if canImport(UIKit)
        if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
        #endif
    }

    func presence(for placeID: UUID) -> PlacePresence {
        presenceByPlaceID[placeID]?.state ?? LocationPresenceStore.record(for: placeID)?.state ?? .unknown
    }

    /// Reconciles CLLocationManager monitored regions so every SavedPlace referenced by
    /// at least one saved BlockRule has exactly one CLCircularRegion ("place.<UUID>").
    func syncMonitoredPlaces() {
        refreshAuthorizationStatus()
        loadCachedPresence()

        let referencedIDs = Set(BlockStore.shared.blocks.flatMap(\.referencedPlaceIDs))
        let placesToMonitor = PlaceStore.shared.places
            .filter { referencedIDs.contains($0.id) }
            .prefix(Self.maxMonitoredRegions)
        let desiredByIdentifier = Dictionary(
            uniqueKeysWithValues: placesToMonitor.map { (Self.regionIdentifier(for: $0.id), $0) }
        )

        // Remove stale or outdated regions. Track stopped identifiers because
        // stopMonitoring(for:) updates monitoredRegions asynchronously.
        var stoppedIdentifiers: Set<String> = []
        for region in manager.monitoredRegions {
            guard region.identifier.hasPrefix(Self.regionPrefix) else { continue }
            guard let place = desiredByIdentifier[region.identifier],
                  let circular = region as? CLCircularRegion else {
                manager.stopMonitoring(for: region)
                stoppedIdentifiers.insert(region.identifier)
                continue
            }
            let sameGeometry = abs(circular.center.latitude - place.latitude) < 1e-6
                && abs(circular.center.longitude - place.longitude) < 1e-6
                && abs(circular.radius - place.radiusMeters) < 1.0
            if !sameGeometry {
                manager.stopMonitoring(for: region)
                stoppedIdentifiers.insert(region.identifier)
            }
        }

        // Only register regions when authorized with Full Accuracy; iOS does not deliver
        // CLCircularRegion events under Reduced Accuracy. Never drop an active shield here.
        let canMonitor = (authorizationStatus == .authorizedAlways || authorizationStatus == .authorizedWhenInUse)
            && accuracyAuthorization == .fullAccuracy
        guard canMonitor else {
            for region in manager.monitoredRegions where region.identifier.hasPrefix(Self.regionPrefix) {
                manager.stopMonitoring(for: region)
            }
            if let transition = EnforcementTransaction.begin() {
                defer { ForegroundRecovery.shared.finish(transition) }
                for id in referencedIDs {
                    let updated = LocationPresenceStore.transition(placeID: id, to: .unknown, source: "auth-unavailable")
                    presenceByPlaceID[id] = updated.current
                }
            }
            return
        }

        guard CLLocationManager.isMonitoringAvailable(for: CLCircularRegion.self) else { return }
        let existingIDs = Set(manager.monitoredRegions.map(\.identifier))

        for (identifier, place) in desiredByIdentifier {
            let region = CLCircularRegion(
                center: CLLocationCoordinate2D(latitude: place.latitude, longitude: place.longitude),
                radius: min(place.radiusMeters, manager.maximumRegionMonitoringDistance),
                identifier: identifier
            )
            region.notifyOnEntry = true
            region.notifyOnExit = true
            if !existingIDs.contains(identifier) || stoppedIdentifiers.contains(identifier) {
                manager.startMonitoring(for: region)
            }
            manager.requestState(for: region)
        }
    }

    // MARK: - Private helpers

    private func loadCachedPresence() {
        var map: [UUID: PlacePresenceRecord] = [:]
        for place in PlaceStore.shared.places {
            if let record = LocationPresenceStore.record(for: place.id) {
                map[place.id] = record
            }
        }
        presenceByPlaceID = map
    }

    private func handleStateChange(for region: CLRegion, newState: PlacePresence, source: String) {
        guard let placeID = Self.placeID(from: region.identifier) else { return }
        guard let transition = EnforcementTransaction.begin() else { return }
        defer { ForegroundRecovery.shared.finish(transition) }

        let blocks = BlockResolution.loadBlocks() ?? BlockStore.shared.blocks
        let result = LocationPresenceStore.transition(placeID: placeID, to: newState, source: source)
        presenceByPlaceID[placeID] = result.current
        if newState == .inside || newState == .outside {
            for block in blocks where block.referencedPlaceIDs.contains(placeID) {
                LocationPresenceStore.setLocationError(nil, for: block.id)
            }
        }
        ScheduleEnforcement.handleLocationTransition(
            placeID: placeID,
            previous: result.previous,
            newState: result.current.state,
            blocks: blocks
        )
        SchedulingManager.shared.refresh()
    }

    static func regionIdentifier(for placeID: UUID) -> String {
        "\(regionPrefix)\(placeID.uuidString)"
    }

    static func placeID(from identifier: String) -> UUID? {
        guard identifier.hasPrefix(regionPrefix) else { return nil }
        return UUID(uuidString: String(identifier.dropFirst(regionPrefix.count)))
    }
}

extension LocationMonitorManager: CLLocationManagerDelegate {
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in
            self.refreshAuthorizationStatus()
            if self.authorizationStatus == .authorizedWhenInUse {
                manager.requestAlwaysAuthorization()
            }
            self.syncMonitoredPlaces()
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didEnterRegion region: CLRegion) {
        Task { @MainActor in
            self.handleStateChange(for: region, newState: .inside, source: "clregion-enter")
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didExitRegion region: CLRegion) {
        Task { @MainActor in
            self.handleStateChange(for: region, newState: .outside, source: "clregion-exit")
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didDetermineState state: CLRegionState, for region: CLRegion) {
        let mapped: PlacePresence
        switch state {
        case .inside: mapped = .inside
        case .outside: mapped = .outside
        case .unknown: mapped = .unknown
        @unknown default: mapped = .unknown
        }
        Task { @MainActor in
            self.handleStateChange(for: region, newState: mapped, source: "clregion-state")
        }
    }
}
