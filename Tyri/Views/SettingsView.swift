import SwiftUI
import FamilyControls

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var config = AppConfigurationStore.shared
    @StateObject private var screenTime = ScreenTimeManager.shared
    @StateObject private var locationMonitor = LocationMonitorManager.shared
    @StateObject private var placeStore = PlaceStore.shared
    @StateObject private var feedback = FeedbackAvailability.shared
    @State private var requesting = false
    @State private var authorizationError: String?
    @State private var showChallenge = false
    #if DEBUG
    @State private var showDebug = false
    #endif

    var body: some View {
        Form {
            Section {
                LabeledContent("Screen Time", value: screenTime.authorizationStatus == .approved ? "Allowed" : "Not allowed")
                if screenTime.authorizationStatus != .approved {
                    Button {
                        Task {
                            requesting = true
                            defer { requesting = false }
                            do { try await screenTime.requestAuthorization() }
                            catch { authorizationError = error.localizedDescription }
                        }
                    } label: {
                        HStack {
                            Text(requesting ? "Requesting access…" : "Allow Screen Time access")
                            if requesting { Spacer(); ProgressView() }
                        }
                    }
                    .disabled(requesting)
                }
                LabeledContent("Location", value: locationMonitor.statusLabel)
                if !locationMonitor.hasAlwaysPreciseLocation {
                    Button("Allow Always Location access") {
                        locationMonitor.requestAccess()
                    }
                }
            } header: { Text("Permissions") } footer: {
                Text("Tyri uses Screen Time to block the apps and websites you choose, and Always Location for location-based block rules.")
            }
            Section {
                NavigationLink { PlaceListView() } label: {
                    LabeledContent("Saved places", value: "\(placeStore.places.count)")
                }
                .accessibilityIdentifier("saved-places-settings")
            } header: { Text("Places") } footer: {
                Text("Define reusable places like Home or Office to end or gate scheduled blocks.")
            }
            Section {
                NavigationLink { TagRegistrationView() } label: {
                    LabeledContent("NFC tag", value: config.isTagRegistered ? "Connected" : "Not connected")
                }
            } header: { Text("Blocking tag") } footer: {
                Text("Scan your tag in Tyri to turn all tag blocks on or off together.")
            }
            if screenTime.authorizationStatus == .approved || !BlockingActuator.persistedOwnerIDs.isEmpty {
                Section {
                    Button { showChallenge = true } label: {
                        Label("Start typing challenge", systemImage: "keyboard")
                    }
                } header: { Text("Emergency Access") } footer: {
                    Text("Complete the passage to clear current blocks without your tag. Schedules and usage limits can activate again.")
                }
            }
            Section {
                LabeledContent("Version", value: version)
                NavigationLink("Blocking diagnostics") { BlockingDiagnosticsView() }
            }
            if feedback.isAvailable {
                Section {
                    NavigationLink { FeedbackSettingsView() } label: {
                        Label("Tester feedback", systemImage: "ladybug")
                    }
                    .accessibilityIdentifier("tester-feedback-settings")
                } footer: {
                    Text("Connect Notion so the bug button can file tickets with screenshots to the Tyri Backlog.")
                }
            }
            #if DEBUG
            Section("Developer") {
                NavigationLink("Debug menu") { DebugMenuView() }
            }
            #endif
        }
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        .sheet(isPresented: $showChallenge) { TypingChallengeView(isPresented: $showChallenge) }
        .alert("Screen Time access failed", isPresented: Binding(
            get: { authorizationError != nil }, set: { if !$0 { authorizationError = nil } }
        )) { Button("OK", role: .cancel) { authorizationError = nil } }
        message: { Text(authorizationError ?? "Please try again.") }
        .onAppear {
            screenTime.checkAuthorizationStatus()
            locationMonitor.refreshAuthorizationStatus()
        }
        #if DEBUG
        .fullScreenCover(isPresented: $showDebug) {
            NavigationStack {
                DebugMenuView().toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("Close") { showDebug = false } }
                }
            }
        }
        .onAppear {
            if ProcessInfo.processInfo.environment["BLOCK_OPEN_DEBUG_MENU"] == "1" { showDebug = true }
        }
        #endif
    }
    private var version: String {
        let info = Bundle.main.infoDictionary ?? [:]
        return "\(info["CFBundleShortVersionString"] as? String ?? "") (\(info["CFBundleVersion"] as? String ?? ""))"
    }
}
