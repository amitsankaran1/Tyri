//
//  TyriApp.swift
//  Tyri
//
//  Created by Amit Sankaran on 1/7/26.
//

import SwiftUI
import CoreNFC

@main
struct TyriApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var nfcManager = NFCManager.shared

    init() {
        AppConfigurationStore.migrateLegacyDefaults()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                // TSK-173 Duo fold log experiment; records nothing until turned on in Settings.
                .background(FoldLogProbe().allowsHitTesting(false).accessibilityHidden(true))
                .onChange(of: scenePhase) { phase in
                    ForegroundRecovery.shared.setActive(phase == .active)
                    FoldLogStore.shared.scenePhaseChanged(phase)
                }
                .task {
                    _ = AppGroupStore.shared
                    _ = BlockStore.shared
                    #if DEBUG
                    if ProcessInfo.processInfo.environment["BLOCK_SEED_LEGACY"] == "1" {
                        Migration.seedLegacyForTesting()
                    }
                    #endif
                    Migration.runIfNeeded()
                    BlockStore.shared.reload()
                    AppGroupStore.shared.reload()
                    CooldownManager.shared.restoreActiveCooldownsIfAny()
                    #if DEBUG
                    TestHarness.seedDemoStateIfRequested()
                    TestHarness.runIfEnabled()
                    #endif
                    ForegroundRecovery.shared.start()
                    // onChange does not report the launch phase.
                    if scenePhase == .active { FoldLogStore.shared.scenePhaseChanged(.active) }
                }
        }
    }
}
