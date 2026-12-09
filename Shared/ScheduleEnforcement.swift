import Foundation

/// Shared by foreground recovery, location events, and extension callbacks.
/// Callback delivery order is not schedule state: stopping/replacing a monitor
/// can deliver a stale end.
enum ScheduleEnforcement {
    static func registrationContext(_ schedule: BlockingSchedule) -> String {
        "\(schedule.startHour):\(schedule.startMinute)-\(schedule.endHour):\(schedule.endMinute)|\(schedule.weekdays.sorted())|\(schedule.repeats)"
    }
    static func manualRegistrationContext(end: Date) -> String {
        String(end.timeIntervalSinceReferenceDate)
    }

    static func releaseCurrentWindow(block: BlockRule, reason: String? = nil, now: Date = Date()) {
        guard let transition = EnforcementTransaction.begin() else { return }
        defer { transition.finish() }

        guard block.type == .schedule, let window = block.schedule?.activeWindow(at: now) else { return }
        let defaults = SharedDefaults.suite
        defaults.set(window.end, forKey: SharedDefaults.Keys.scheduleReleasedUntil(blockID: block.id))
        if let reason, !reason.isEmpty {
            defaults.set(reason, forKey: SharedDefaults.Keys.scheduleReleaseReason(blockID: block.id))
        } else {
            defaults.removeObject(forKey: SharedDefaults.Keys.scheduleReleaseReason(blockID: block.id))
        }
    }

    /// Evaluates Model 2 location exit/enter transitions for all matching schedule blocks.
    /// Only a genuine `.inside -> .outside` transition releases an active window for `.onExit`;
    /// returning `.outside -> .inside` never re-locks an already released or suppressed window.
    static func handleLocationTransition(
        placeID: UUID,
        previous: PlacePresence,
        newState: PlacePresence,
        blocks: [BlockRule],
        now: Date = Date(),
        stopMonitoring: Bool = true
    ) {
        guard let transition = EnforcementTransaction.begin() else { return }
        defer { transition.finish() }

        let placeName = SavedPlace.load(id: placeID)?.name ?? "saved place"
        for block in blocks where block.type == .schedule {
            guard block.referencedPlaceIDs.contains(placeID) else { continue }
            if previous == .inside && newState == .outside {
                let hasExitTrigger = block.endConditions.contains(.location(placeID: placeID, trigger: .onExit))
                if hasExitTrigger, let window = block.schedule?.activeWindow(at: now) {
                    let defaults = SharedDefaults.suite
                    let released = (defaults.object(forKey: SharedDefaults.Keys.scheduleReleasedUntil(blockID: block.id)) as? Date).map { $0 > now } ?? false
                    let suppressed = (defaults.object(forKey: SharedDefaults.Keys.scheduleSuppressedUntil(blockID: block.id)) as? Date).map { $0 > now } ?? false
                    let vacationPaused = VacationMode.suppresses(block.id, windowStart: window.start, at: now)
                    if !released && !suppressed && !vacationPaused {
                        releaseCurrentWindow(block: block, reason: "Left \(placeName)", now: now)
                        EnforcementDiagnostics.record("locationExit", blockID: block.id, detail: "Released window until \(window.end) after leaving \(placeName)")
                    }
                }
            }
            reconcile(block: block, now: now, stopMonitoring: stopMonitoring)
        }
    }

    static func reconcile(blockID: UUID, now: Date = Date()) {
        guard let transition = EnforcementTransaction.begin() else { return }
        defer { transition.finish() }

        guard let block = BlockResolution.loadBlock(id: blockID) else { return }
        reconcile(block: block, now: now)
    }

    static func reconcile(block: BlockRule, now: Date = Date(), stopMonitoring: Bool = true) {
        guard let transition = EnforcementTransaction.begin() else { return }
        defer { transition.finish() }

        guard block.type == .schedule else { return }
        let defaults = SharedDefaults.suite
        let runningKey = SharedDefaults.Keys.running(blockID: block.id)
        let windowKey = SharedDefaults.Keys.scheduleWindowStart(blockID: block.id)
        let releaseKey = SharedDefaults.Keys.scheduleReleasedUntil(blockID: block.id)
        let releaseReasonKey = SharedDefaults.Keys.scheduleReleaseReason(blockID: block.id)
        let suppressedKey = SharedDefaults.Keys.scheduleSuppressedUntil(blockID: block.id)

        let window = block.schedule?.activeWindow(at: now)
        let releasedUntil = defaults.object(forKey: releaseKey) as? Date
        if let releasedUntil, releasedUntil <= now {
            defaults.removeObject(forKey: releaseKey)
            defaults.removeObject(forKey: releaseReasonKey)
        }
        let suppressedUntil = defaults.object(forKey: suppressedKey) as? Date
        if let suppressedUntil, suppressedUntil <= now {
            defaults.removeObject(forKey: suppressedKey)
            LocationPresenceStore.setLocationError(nil, for: block.id)
        }

        let isReleased = (defaults.object(forKey: releaseKey) as? Date).map { $0 > now } ?? false
        let isSuppressed = (defaults.object(forKey: suppressedKey) as? Date).map { $0 > now } ?? false

        // Vacation suppresses windows that begin after the pause; it never lifts
        // an activation that was already under way.
        let paused = window.map { VacationMode.suppresses(block.id, windowStart: $0.start, at: now) } ?? false

        if let window, !isReleased, !isSuppressed, !paused {
            let previousStart = defaults.object(forKey: windowKey) as? Date
            let isNewWindow = previousStart != window.start &&
                !(previousStart == nil && defaults.bool(forKey: runningKey))

            // Evaluate optional startConditions only when entering a new window.
            // Never re-evaluate mid-window so revoking location cannot drop an active shield.
            if isNewWindow && !block.startConditions.isEmpty {
                let evaluation = evaluateStartConditions(block)
                if !evaluation.satisfied {
                    defaults.set(window.end, forKey: suppressedKey)
                    LocationPresenceStore.setLocationError(evaluation.warning, for: block.id)
                    clearScheduleProjection(block: block, now: now, stopMonitoring: stopMonitoring)
                    return
                }
                LocationPresenceStore.setLocationError(nil, for: block.id)
            }

            // Adopt an existing activation on upgrade without cancelling its break.
            if isNewWindow {
                BreakMonitoring.resetAllowance(blockID: block.id, stopMonitoring: stopMonitoring)
            }
            defaults.set(window.start, forKey: windowKey)
            defaults.set(true, forKey: runningKey)
            if !BreakMonitoring.isOnBreak(blockID: block.id) {
                if let tokens = BlockResolution.tokens(forBlockID: block.id) {
                    BlockingActuator.apply(tokens: tokens, blockID: block.id)
                }
            }
        } else {
            clearScheduleProjection(block: block, now: now, stopMonitoring: stopMonitoring)
        }
    }

    private static func clearScheduleProjection(block: BlockRule, now: Date, stopMonitoring: Bool) {
        let defaults = SharedDefaults.suite
        let runningKey = SharedDefaults.Keys.running(blockID: block.id)
        let windowKey = SharedDefaults.Keys.scheduleWindowStart(blockID: block.id)
        if defaults.bool(forKey: runningKey) || defaults.object(forKey: windowKey) != nil {
            BreakMonitoring.resetAllowance(blockID: block.id, stopMonitoring: stopMonitoring)
        }
        defaults.removeObject(forKey: runningKey)
        defaults.removeObject(forKey: windowKey)
        // Ending a schedule must not lift an independent manual activation.
        if block.isEnabled(at: now) {
            if !BreakMonitoring.isOnBreak(blockID: block.id) {
                if let tokens = BlockResolution.tokens(forBlockID: block.id) {
                    BlockingActuator.apply(tokens: tokens, blockID: block.id)
                }
            }
        } else {
            if block.manualScheduleEnd != nil &&
                (BreakMonitoring.breakEnd(blockID: block.id) != nil || BreakMonitoring.pendingEnd(blockID: block.id) != nil) {
                BreakMonitoring.resetAllowance(blockID: block.id, stopMonitoring: stopMonitoring)
            }
            BlockingActuator.clearShields(blockID: block.id)
        }
    }

    private static func evaluateStartConditions(_ block: BlockRule) -> (satisfied: Bool, warning: String?) {
        var results: [Bool] = []
        var warnings: [String] = []

        for condition in block.startConditions {
            switch condition {
            case .location(let placeID, let trigger):
                let placeName = SavedPlace.load(id: placeID)?.name ?? "saved place"
                let state = LocationPresenceStore.record(for: placeID)?.state ?? .unknown
                switch trigger {
                case .inside:
                    if state == .unknown {
                        results.append(false)
                        warnings.append("Location is unknown for \(placeName). Allow Always Location in Settings to use this start condition.")
                    } else {
                        results.append(state == .inside)
                    }
                case .outside:
                    if state == .unknown {
                        results.append(false)
                        warnings.append("Location is unknown for \(placeName). Allow Always Location in Settings to use this start condition.")
                    } else {
                        results.append(state == .outside)
                    }
                case .onEnter, .onExit:
                    results.append(true)
                }
            }
        }

        let satisfied: Bool
        switch block.startCombinator {
        case .all: satisfied = results.allSatisfy { $0 }
        case .any: satisfied = results.contains(true)
        }
        return (satisfied, satisfied ? nil : warnings.first)
    }
}
