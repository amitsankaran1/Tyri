//
//  TyriApp.swift
//  Tyri
//
//  Created by Amit Sankaran on 1/7/26.
//

import SwiftUI
import CoreNFC
#if canImport(UIKit)
import UIKit

final class TyriAppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        // Ensure CoreLocation geofence delegate is attached even on cold background
        // launches where SwiftUI WindowGroup.task does not run.
        LocationMonitorManager.shared.start()
        return true
    }
}
#endif

@main
struct TyriApp: App {
    #if canImport(UIKit)
    @UIApplicationDelegateAdaptor(TyriAppDelegate.self) private var appDelegate
    #endif
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var nfcManager = NFCManager.shared

    init() {
        AppConfigurationStore.migrateLegacyDefaults()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .onChange(of: scenePhase) { phase in
                    ForegroundRecovery.shared.setActive(phase == .active)
                    if phase == .active {
                        LocationMonitorManager.shared.syncMonitoredPlaces()
                    }
                }
                .task {
                    _ = AppGroupStore.shared
                    _ = PlaceStore.shared
                    _ = BlockStore.shared
                    #if DEBUG
                    if ProcessInfo.processInfo.environment["BLOCK_SEED_LEGACY"] == "1" {
                        Migration.seedLegacyForTesting()
                    }
                    #endif
                    Migration.runIfNeeded()
                    BlockStore.shared.reload()
                    AppGroupStore.shared.reload()
                    PlaceStore.shared.reload()
                    LocationMonitorManager.shared.start()
                    CooldownManager.shared.restoreActiveCooldownsIfAny()
                    #if DEBUG
                    TestHarness.seedDemoStateIfRequested()
                    TestHarness.runIfEnabled()
                    #endif
                    ForegroundRecovery.shared.start()
                }
        }
    }
}
