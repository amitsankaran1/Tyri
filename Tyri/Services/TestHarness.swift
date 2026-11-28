//
//  TestHarness.swift
//  Tyri
//
//  Demo-state seeding (BLOCK_SEED_DEMO_STATE=1) and a light launch smoke check
//  (BLOCK_RUN_TEST_HARNESS=1). Compiled out of release builds.
//

#if DEBUG

import Foundation
import FamilyControls
import ManagedSettings
import DeviceActivity

@MainActor
enum TestHarness {

    static var isEnabled: Bool {
        ProcessInfo.processInfo.environment["BLOCK_RUN_TEST_HARNESS"] == "1"
    }

    static var seedDemoState: Bool {
        ProcessInfo.processInfo.environment["BLOCK_SEED_DEMO_STATE"] == "1"
    }

    /// Populate representative groups + blocks so screenshots cover data-rich UI.
    /// Idempotent (wipes prior blocks/groups first). Apps are empty — the Simulator
    /// can't synthesize ApplicationTokens — but the rules, state, and UI are real.
    static func seedDemoStateIfRequested() {
        guard seedDemoState else { return }
        if BlockStore.shared.loadError != nil {
            SharedDefaults.suite.removeObject(forKey: SharedDefaults.Keys.blocks)
            BlockStore.shared.reload()
        }

        if let session = AdHocMonitoring.session { AdHocMonitoring.finish(id: session.id) }
        DebugSimulator.resetAllRuntime()
        VacationMode.end()
        for block in BlockStore.shared.blocks { BlockStore.shared.delete(id: block.id) }
        for group in AppGroupStore.shared.groups { AppGroupStore.shared.delete(id: group.id) }

        AppConfigurationStore.shared.registerTag(identifier: "demo-tag-04A3B2C1")

        // Groups
        let social = AppGroupStore.shared.create(name: "Social media")
        let games = AppGroupStore.shared.create(name: "Games")

        // Schedule block (work hours, weekdays) on Social.
        let work = BlockStore.shared.create(name: "Work focus", type: .schedule)
        if var b = BlockStore.shared.block(id: work.id) {
            b.appGroupIDs = [social.id]
            b.schedule = BlockingSchedule(startHour: 0, startMinute: 0, endHour: 0, endMinute: 0, weekdays: Set(1...7))
            b.cooldownMinutes = 5
            BlockStore.shared.update(b)
        }

        // Timer block on Social.
        let doom = BlockStore.shared.create(name: "Doomscroll guard", type: .timer)
        if var b = BlockStore.shared.block(id: doom.id) {
            b.appGroupIDs = [social.id]
            b.usageLimitMinutes = 30
            b.usageLockMinutes = 180
            b.cooldownMinutes = 5
            BlockStore.shared.update(b)
        }

        // Tag block on Games.
        let gameTag = BlockStore.shared.create(name: "Game break", type: .tag)
        if var b = BlockStore.shared.block(id: gameTag.id) {
            b.appGroupIDs = [games.id]
            BlockStore.shared.update(b)
        }

        BlockStore.shared.flush()
        AppGroupStore.shared.flush()

        #if targetEnvironment(simulator)
        if BlockStatusPresentation.reviewScenario == "unreadable" {
            BlockingActuator.apply(tokens: BlockResolution.tokens(for: doom, groups: [social]), blockID: doom.id)
            SharedDefaults.suite.set(Data("unreadable-fixture".utf8), forKey: SharedDefaults.Keys.blocks)
            BlockStore.shared.reload()
            return
        }
        if BlockStatusPresentation.reviewScenario != nil {
            // Review screenshots use a separate presentation fixture, not fabricated
            // Screen Time authorization or enforcement. Keep the usage editor editable.
            if var block = BlockStore.shared.block(id: work.id) {
                if BlockStatusPresentation.reviewScenario == "scheduled-manual" {
                    let now = Date()
                    let calendar = Calendar.current
                    let tomorrow = calendar.date(byAdding: .day, value: 1, to: now)!
                    let schedule = BlockingSchedule(startHour: 8, endHour: 18,
                                                    weekdays: [calendar.component(.weekday, from: tomorrow)])
                    block.schedule = schedule
                    block.startManualSchedule(until: schedule.nextWindowEnd(at: now, calendar: calendar)!)
                } else {
                    block.schedule = BlockingSchedule()
                }
                BlockStore.shared.update(block)
                BlockStore.shared.flush()
            }
            if let scenario = BlockStatusPresentation.reviewScenario,
               ["adhoc-error", "adhoc-release-wait", "adhoc-pending"].contains(scenario) {
                // Empty-token fixture tests presentation only, not effective shielding.
                var item = AdHocSession(group: social, startedAt: Date(), endsAt: Date().addingTimeInterval(1800))
                if scenario == "adhoc-pending" { item.registered = false }
                try? AdHocMonitoring.save(item)
                if scenario == "adhoc-error" {
                    SharedDefaults.suite.set(
                        "This block has no apps or websites to block. Check its lists.",
                        forKey: SharedDefaults.Keys.shieldError(blockID: item.shieldID)
                    )
                }
                AdHocManager.shared.refresh()
            }
            return
        }
        #endif

        // Make one scheduled block active + one usage lock active for the Home screen.
        BlockingActuator.start(blockID: work.id)
        DebugSimulator.fireUsageThreshold(blockID: doom.id)
        SchedulingManager.shared.refresh()
        UsageLimitManager.shared.refresh()

        print("🌱 Seeded demo state: 2 groups, 3 blocks (1 scheduled + 1 usage-locked), tag registered")
    }

    /// Short presentation-only deadline begins when the sheet opens, after launch.
    static func prepareAdHocReleaseWaitForUIReview() {
        #if targetEnvironment(simulator)
        guard seedDemoState, BlockStatusPresentation.reviewScenario == "adhoc-release-wait",
              var item = AdHocMonitoring.session else { return }
        item.releaseAt = Date().addingTimeInterval(10)
        try? AdHocMonitoring.save(item)
        AdHocManager.shared.refresh(reconcile: false)
        #endif
    }

    /// Exercise actual shared-state recovery, independent of extension delivery.
    private static func runScheduleRegressionChecks() {
        var block = BlockRule(name: "Schedule regression", type: .schedule)
        block.schedule = BlockingSchedule(startHour: 0, endHour: 0, weekdays: Set(1...7))
        let id = block.id
        let suite = SharedDefaults.suite
        BlockStore.shared.insert(block)
        defer {
            BlockingActuator.end(blockID: id)
            suite.removeObject(forKey: SharedDefaults.Keys.scheduleWindowStart(blockID: id))
            suite.removeObject(forKey: SharedDefaults.Keys.scheduleReleasedUntil(blockID: id))
            BlockStore.shared.delete(id: id)
            BlockStore.shared.flush()
        }
        let now = Date()
        let window = block.schedule!.activeWindow(at: now)!
        ScheduleEnforcement.reconcile(blockID: id, now: now)
        precondition(suite.bool(forKey: SharedDefaults.Keys.running(blockID: id)), "Missing callback must recover")
        // A repeated callback / foreground refresh must preserve an active break.
        let breakEnd = now.addingTimeInterval(300)
        suite.set(breakEnd, forKey: SharedDefaults.Keys.breakEnd(blockID: id))
        suite.set(true, forKey: SharedDefaults.Keys.breakUsed(blockID: id))
        ScheduleEnforcement.reconcile(blockID: id, now: now)
        precondition(BreakMonitoring.breakEnd(blockID: id) == breakEnd, "Refresh shortened break")
        precondition(BreakMonitoring.breakUsed(blockID: id), "Refresh reset allowance")
        // Simulate a lost running flag on relaunch, with window identity preserved.
        suite.removeObject(forKey: SharedDefaults.Keys.running(blockID: id))
        ScheduleEnforcement.reconcile(blockID: id, now: now)
        precondition(suite.bool(forKey: SharedDefaults.Keys.running(blockID: id)))
        precondition(BreakMonitoring.breakEnd(blockID: id) == breakEnd)
        ScheduleEnforcement.releaseCurrentWindow(block: block, now: now)
        ScheduleEnforcement.reconcile(blockID: id, now: now)
        ScheduleEnforcement.reconcile(blockID: id, now: now)
        precondition(!suite.bool(forKey: SharedDefaults.Keys.running(blockID: id)), "Early release must survive refresh")
        ScheduleEnforcement.reconcile(blockID: id, now: window.end.addingTimeInterval(1))
        precondition(suite.bool(forKey: SharedDefaults.Keys.running(blockID: id)), "Next window must re-arm")
        precondition(!BreakMonitoring.breakUsed(blockID: id), "Next window gets a fresh break")
        block.schedule = nil
        BlockStore.shared.update(block)
        BlockStore.shared.flush()
        ScheduleEnforcement.reconcile(blockID: id)
        precondition(!suite.bool(forKey: SharedDefaults.Keys.running(blockID: id)), "Removed schedule must clear")
        print("✅ Schedule regression: missing callback, relaunch, break, release, next window, removal passed")
    }

    /// Light launch smoke check: verify the stores round-trip and resolution works.
    static func runIfEnabled() {
        guard isEnabled else { return }
        if ProcessInfo.processInfo.environment["TYRI_QA_LIFECYCLE"] == "1" {
            runLifecycleDiagnostics()
        }
        runScheduleRegressionChecks()
        let g = AppGroupStore.shared.create(name: "Harness group")
        let b = BlockStore.shared.create(name: "Harness block", type: .schedule)
        var bb = BlockStore.shared.block(id: b.id)!
        bb.appGroupIDs = [g.id]
        BlockStore.shared.update(bb)
        BlockStore.shared.flush()
        AppGroupStore.shared.flush()

        let resolvedBlock = BlockResolution.loadBlock(id: b.id)
        let groupsLoaded = BlockResolution.loadGroups()?.contains { $0.id == g.id } == true
        let ok = resolvedBlock?.appGroupIDs == [g.id] && groupsLoaded

        BlockStore.shared.delete(id: b.id)
        AppGroupStore.shared.delete(id: g.id)
        BlockStore.shared.flush()
        AppGroupStore.shared.flush()

        print(ok ? "✅ TestHarness: store round-trip + resolution OK" : "❌ TestHarness: round-trip FAILED")
    }

    /// Opt-in QA probes: real managers and persisted state, with a typed website
    /// so no synthetic/private application tokens are needed. Not an OS shield test.
    private static func runLifecycleDiagnostics() {
        var observations: [String] = []
        func record(_ message: String) { observations.append(message); print(message) }
        defer {
            let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("lifecycle-qa.txt")
            try? observations.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
        }
        let group = AppGroup(name: "QA website", blockedWebDomains: ["example.com"])
        AppGroupStore.shared.insert(group)
        var block = BlockRule(name: "QA lifecycle", type: .timer)
        block.appGroupIDs = [group.id]
        block.isEnabled = true
        BlockStore.shared.insert(block)
        let suite = SharedDefaults.suite
        let store = ManagedSettingsStore(named: BlockingActuator.appsStoreName(for: block.id, chunk: 0))
        defer {
            CooldownManager.shared.cancel()
            BreakMonitoring.resetAllowance(blockID: block.id)
            UsageMonitoring.stopLockout(for: block.id)
            BlockingActuator.clearShields(blockID: block.id)
            BlockStore.shared.delete(id: block.id)
            AppGroupStore.shared.delete(id: group.id)
            BlockStore.shared.flush()
            AppGroupStore.shared.flush()
        }
        BlockingActuator.apply(tokens: BlockResolution.tokens(for: block, groups: [group]), blockID: block.id)
        record("QA baseline website setting present: \(store.webContent.blockedByFilter != nil)")
        suite.set(Date().addingTimeInterval(-1), forKey: SharedDefaults.Keys.usageLockEnd(blockID: block.id))
        UsageLimitManager.shared.reconcileExpiredLocks()
        record("QA manual-after-usage-expiry: enabled=\(BlockStore.shared.block(id: block.id)!.isEnabled), websiteSettingPresent=\(store.webContent.blockedByFilter != nil)")

        block.type = .schedule
        block.isEnabled = false
        block.schedule = BlockingSchedule(startHour: 0, endHour: 0, weekdays: Set(1...7))
        BlockStore.shared.update(block)
        BlockStore.shared.flush()
        ScheduleEnforcement.reconcile(block: block)
        record("QA new schedule before stale cooldown: running=\(suite.bool(forKey: SharedDefaults.Keys.running(blockID: block.id)))")
        suite.set(Date().addingTimeInterval(-86400), forKey: SharedDefaults.Keys.cooldownEnd(blockID: block.id))
        CooldownManager.shared.restoreActiveCooldownsIfAny()
        record("QA new schedule after stale cooldown: running=\(suite.bool(forKey: SharedDefaults.Keys.running(blockID: block.id))), releasedUntil=\(String(describing: suite.object(forKey: SharedDefaults.Keys.scheduleReleasedUntil(blockID: block.id))))")
        precondition(suite.bool(forKey: SharedDefaults.Keys.running(blockID: block.id)), "Old cooldown released a new activation")
        CooldownManager.shared.start(for: block.id, minutes: 1)
        suite.set(Date().addingTimeInterval(-1), forKey: SharedDefaults.Keys.cooldownEnd(blockID: block.id))
        CooldownManager.shared.restoreActiveCooldownsIfAny()
        precondition(suite.bool(forKey: SharedDefaults.Keys.running(blockID: block.id)), "Reopening released block without explicit confirmation")
        CooldownManager.shared.complete()
        precondition(!suite.bool(forKey: SharedDefaults.Keys.running(blockID: block.id)), "Valid completed cooldown must allow explicit release")
        record("QA cooldown assertions passed: stale activation, relaunch, explicit release")
        suite.removeObject(forKey: SharedDefaults.Keys.scheduleReleasedUntil(blockID: block.id))
        ScheduleEnforcement.reconcile(block: block)
        BreakMonitoring.startBreak(blockID: block.id, minutes: 5)
        let registered = DeviceActivityCenter().schedule(for: BreakMonitoring.breakActivityName(for: block.id))
        record("QA five-minute break: end=\(String(describing: BreakMonitoring.breakEnd(blockID: block.id))), registeredEnd=\(String(describing: registered?.intervalEnd))")
        suite.removeObject(forKey: SharedDefaults.Keys.scheduleWindowStart(blockID: block.id))
    }
}

#endif
