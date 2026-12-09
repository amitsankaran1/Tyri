//
//  PlaceListView.swift
//  Tyri
//
//  Manage reusable SavedPlace geofences (e.g. Home, Office) shared across blocks.
//

import SwiftUI

struct PlaceListView: View {
    @StateObject private var placeStore = PlaceStore.shared
    @StateObject private var blockStore = BlockStore.shared
    @StateObject private var locationMonitor = LocationMonitorManager.shared
    @State private var showNewPlace = false

    var body: some View {
        List {
            if let error = placeStore.loadError {
                Section {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .foregroundColor(.orange)
                }
            }

            if !locationMonitor.hasAlwaysPreciseLocation {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Label("Always Location access needed", systemImage: "location.slash")
                            .font(.subheadline.weight(.semibold))
                        Text("Allow Always and Precise Location in Settings so Tyri can detect when you leave a place in the background.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        Button("Allow Location access") {
                            locationMonitor.requestAccess()
                        }
                        .padding(.top, 2)
                    }
                }
            }

            Section {
                if placeStore.places.isEmpty {
                    Text("No saved places yet. Add a place like Home or Office to use location conditions on your blocks.")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                } else {
                    ForEach(placeStore.places) { place in
                        NavigationLink {
                            PlaceEditorView(placeID: place.id)
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(place.name)
                                        .font(.body)
                                    let subtitle = [
                                        place.addressSummary,
                                        "\(Int(place.radiusMeters)) m radius"
                                    ].compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: " · ")
                                    Text(subtitle)
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer()
                                presenceBadge(for: place.id)
                            }
                        }
                    }
                }
            } header: {
                Text("Saved places")
            } footer: {
                let count = blockStore.blocks.filter(\.hasLocationConditions).count
                if count > 0 {
                    Text("Used by \(count) \(count == 1 ? "block" : "blocks"). All blocks referencing a place share one iOS geofence.")
                }
            }
        }
        .navigationTitle("Saved places")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    showNewPlace = true
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityIdentifier("add-place-button")
            }
        }
        .sheet(isPresented: $showNewPlace) {
            NavigationStack {
                PlaceEditorView(placeID: UUID(), isNew: true) {
                    showNewPlace = false
                }
            }
        }
        .onAppear {
            locationMonitor.refreshAuthorizationStatus()
        }
    }

    @ViewBuilder
    private func presenceBadge(for placeID: UUID) -> some View {
        let state = locationMonitor.presence(for: placeID)
        switch state {
        case .inside:
            Text("Inside")
                .font(.caption.weight(.medium))
                .foregroundColor(.green)
        case .outside:
            Text("Outside")
                .font(.caption.weight(.medium))
                .foregroundColor(.secondary)
        case .unknown:
            Text("Unknown")
                .font(.caption)
                .foregroundColor(.secondary)
        }
    }
}
