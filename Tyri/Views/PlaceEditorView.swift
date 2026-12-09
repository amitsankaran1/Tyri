//
//  PlaceEditorView.swift
//  Tyri
//
//  Create or edit a SavedPlace with address search, map preview, and radius selection.
//

import CoreLocation
import MapKit
import SwiftUI

struct PlaceEditorView: View {
    let placeID: UUID
    var isNew: Bool = false
    var onFinish: (() -> Void)? = nil

    @StateObject private var placeStore = PlaceStore.shared
    @StateObject private var blockStore = BlockStore.shared
    @StateObject private var screenTime = ScreenTimeManager.shared
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var addressSummary = ""
    @State private var searchQuery = ""
    @State private var searchResults: [MKMapItem] = []
    @State private var isSearching = false
    @State private var latitude: Double = 37.7749
    @State private var longitude: Double = -122.4194
    @State private var hasCoordinate = false
    @State private var radiusMeters: Double = SavedPlace.defaultRadiusMeters
    @State private var region = MKCoordinateRegion(
        center: CLLocationCoordinate2D(latitude: 37.7749, longitude: -122.4194),
        span: MKCoordinateSpan(latitudeDelta: 0.01, longitudeDelta: 0.01)
    )
    @State private var showDeleteConfirm = false
    @State private var showActiveDeleteAlert = false
    @State private var hasLoaded = false

    static let radiusOptions: [Double] = [100, 150, 250, 500, 1000]

    private var isLockedByActiveBlock: Bool {
        !isNew && placeStore.hasActiveReferencingBlock(
            placeID: placeID,
            blocks: blockStore.blocks,
            screenTime: screenTime
        )
    }

    private var canSave: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && hasCoordinate
            && placeStore.loadError == nil
    }

    private struct MapPinItem: Identifiable {
        let id = UUID()
        let coordinate: CLLocationCoordinate2D
    }

    var body: some View {
        Form {
            if isLockedByActiveBlock {
                Section {
                    Label("An active block uses this place. You can rename it, but you cannot move, resize, or delete it while the block runs.", systemImage: "lock.fill")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }

            Section("Name") {
                TextField("Place name (e.g. Home)", text: $name)
                    .textInputAutocapitalization(.words)
                    .accessibilityIdentifier("place-name-field")
            }

            Section("Location") {
                HStack {
                    TextField("Search address or place", text: $searchQuery)
                        .submitLabel(.search)
                        .onSubmit { runSearch() }
                        .disabled(isLockedByActiveBlock)
                        .accessibilityIdentifier("place-search-field")
                    if isSearching {
                        ProgressView()
                    } else if !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Button("Search") { runSearch() }
                            .disabled(isLockedByActiveBlock)
                    }
                }

                if !searchResults.isEmpty {
                    ForEach(Array(searchResults.enumerated()), id: \.offset) { _, item in
                        Button {
                            selectMapItem(item)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.name ?? "Selected location")
                                    .foregroundColor(.primary)
                                if let title = formattedAddress(for: item.placemark), !title.isEmpty {
                                    Text(title)
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                }
                            }
                        }
                        .disabled(isLockedByActiveBlock)
                    }
                }

                if hasCoordinate {
                    Map(coordinateRegion: $region, annotationItems: [MapPinItem(coordinate: CLLocationCoordinate2D(latitude: latitude, longitude: longitude))]) { pin in
                        MapMarker(coordinate: pin.coordinate, tint: .accentColor)
                    }
                    .frame(height: 180)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                    .disabled(true)

                    if !addressSummary.isEmpty {
                        Text(addressSummary)
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                } else {
                    Text("Search for an address above to set this place's location.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }

            Section {
                Picker("Radius", selection: $radiusMeters) {
                    ForEach(Self.radiusOptions, id: \.self) { meters in
                        Text("\(Int(meters)) m").tag(meters)
                    }
                }
                .disabled(isLockedByActiveBlock)
            } header: {
                Text("Boundary")
            } footer: {
                Text("iOS geofencing works best at 150 m or larger. Exit events usually fire within 1–3 minutes of leaving the boundary.")
            }

            Section {
                Button("Save place", action: save)
                    .disabled(!canSave)
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("save-place-button")
            }

            if !isNew {
                Section {
                    Button(role: .destructive) {
                        if isLockedByActiveBlock {
                            showActiveDeleteAlert = true
                        } else {
                            showDeleteConfirm = true
                        }
                    } label: {
                        Label("Delete place", systemImage: "trash")
                    }
                }
            }
        }
        .navigationTitle(isNew ? "New place" : "Edit place")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { finish() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") { save() }
                    .disabled(!canSave)
            }
        }
        .alert("Delete place?", isPresented: $showDeleteConfirm) {
            Button("Delete", role: .destructive) { deletePlace() }
            Button("Cancel", role: .cancel) {}
        } message: {
            let count = placeStore.blockCount(for: placeID, in: blockStore.blocks)
            if count > 0 {
                Text("This removes the location condition from \(count) \(count == 1 ? "block" : "blocks").")
            } else {
                Text("This saved place will be removed.")
            }
        }
        .alert("Place is in use", isPresented: $showActiveDeleteAlert) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Stop the active block that uses this place before deleting it.")
        }
        .onAppear { loadIfNeeded() }
    }

    private func loadIfNeeded() {
        guard !hasLoaded else { return }
        hasLoaded = true
        if let existing = placeStore.place(id: placeID) {
            name = existing.name
            addressSummary = existing.addressSummary ?? ""
            latitude = existing.latitude
            longitude = existing.longitude
            radiusMeters = existing.radiusMeters
            hasCoordinate = true
            region = MKCoordinateRegion(
                center: CLLocationCoordinate2D(latitude: latitude, longitude: longitude),
                span: MKCoordinateSpan(latitudeDelta: 0.008, longitudeDelta: 0.008)
            )
        }
    }

    private func runSearch() {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return }
        isSearching = true
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = query
        let search = MKLocalSearch(request: request)
        search.start { response, _ in
            Task { @MainActor in
                isSearching = false
                searchResults = Array((response?.mapItems ?? []).prefix(5))
            }
        }
    }

    private func selectMapItem(_ item: MKMapItem) {
        let coord = item.placemark.coordinate
        latitude = coord.latitude
        longitude = coord.longitude
        hasCoordinate = true
        addressSummary = formattedAddress(for: item.placemark) ?? item.name ?? ""
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, let itemName = item.name {
            name = itemName
        }
        region = MKCoordinateRegion(
            center: coord,
            span: MKCoordinateSpan(latitudeDelta: 0.008, longitudeDelta: 0.008)
        )
        searchResults = []
    }

    private func formattedAddress(for placemark: MKPlacemark) -> String? {
        let parts = [placemark.subThoroughfare, placemark.thoroughfare, placemark.locality, placemark.administrativeArea]
            .compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    private func save() {
        guard canSave else { return }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let summary = addressSummary.trimmingCharacters(in: .whitespacesAndNewlines)
        if var existing = placeStore.place(id: placeID) {
            existing.name = trimmedName
            if !isLockedByActiveBlock {
                existing.latitude = latitude
                existing.longitude = longitude
                existing.radiusMeters = SavedPlace.clampedRadius(radiusMeters)
                existing.addressSummary = summary.isEmpty ? nil : summary
            }
            placeStore.update(existing)
        } else {
            let place = SavedPlace(
                id: placeID,
                name: trimmedName,
                latitude: latitude,
                longitude: longitude,
                radiusMeters: SavedPlace.clampedRadius(radiusMeters),
                addressSummary: summary.isEmpty ? nil : summary
            )
            placeStore.insert(place)
        }
        finish()
    }

    private func deletePlace() {
        if placeStore.delete(id: placeID) {
            finish()
        } else {
            showActiveDeleteAlert = true
        }
    }

    private func finish() {
        if let onFinish { onFinish() } else { dismiss() }
    }
}
