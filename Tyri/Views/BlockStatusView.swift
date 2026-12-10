import SwiftUI
import FamilyControls

/// Presentation only: never changes a block's enforcement or usage budget.
struct BlockStatusPresentation {
    enum State { case blocking, tracking, paused, off, setup, unavailable, checking }
    let state: State
    let detail: String
    var end: Date? = nil
    // Last confirmed iOS threshold; never infer usage from wall time.
    var usedMinutes: Int? = nil
    var limitMinutes: Int? = nil
    var lockStart: Date? = nil
    var lockEnd: Date? = nil

    var title: String {
        switch state {
        case .blocking: return "Blocking on"
        case .tracking: return "Tracking usage"
        case .paused: return "On a break"
        case .off: return "Blocking off"
        case .setup: return "Screen Time access needed"
        case .unavailable: return "Blocking needs attention"
        case .checking: return "Waiting for confirmation"
        }
    }
    var color: Color {
        switch state {
        case .blocking: return .red
        case .tracking: return .blue
        case .paused: return .orange
        case .off, .setup, .unavailable, .checking: return .secondary
        }
    }
    var icon: String {
        switch state {
        case .blocking: return "lock.fill"
        case .tracking: return "hourglass"
        case .paused: return "pause.fill"
        case .off: return "lock.open"
        case .setup, .unavailable: return "exclamationmark.circle"
        case .checking: return "hourglass"
        }
    }

    @MainActor
    static var canDisplayActivity: Bool {
        #if DEBUG && targetEnvironment(simulator)
        if reviewScenario != nil { return true }
        #endif
        return ScreenTimeManager.shared.authorizationStatus == .approved
    }

    @MainActor
    static func current(for block: BlockRule) -> Self {
        #if DEBUG && targetEnvironment(simulator)
        if let sample = reviewStatus(for: block) { return sample }
        #endif
        guard canDisplayActivity else {
            return Self(state: .setup, detail: "Allow access in Settings to start this block.")
        }
        let manual = block.isEnabled
        let manualEnd = manual ? block.manualScheduleEnd : nil
        let manualDetail = manualEnd.map { BlockingEndDescription.scheduledManualDetail(end: $0) }
        if ScreenTimeManager.shared.isBlockActive(block),
           let error = SharedDefaults.suite.string(forKey: SharedDefaults.Keys.shieldError(blockID: block.id)) {
            return Self(state: .unavailable, detail: error.isEmpty ? "iOS did not confirm this block. Follow the recovery steps below." : error)
        }
        if let error = SchedulingManager.shared.registrationErrors[block.id] {
            return Self(state: .unavailable, detail: [manualDetail, error.isEmpty ? "Automatic schedule registration failed." : error].compactMap { $0 }.joined(separator: " "))
        }
        if let error = SharedDefaults.suite.string(forKey: SharedDefaults.Keys.usageLockError(blockID: block.id)) {
            return Self(state: .unavailable, detail: error.isEmpty ? "The automatic end could not be registered." : error)
        }
        if block.type == .timer,
           let error = SharedDefaults.suite.string(forKey: SharedDefaults.Keys.usageError(blockID: block.id)) {
            return Self(state: .unavailable, detail: error.isEmpty ? "Usage tracking could not start. Follow the recovery steps below." : error)
        }
        if block.type == .schedule,
           let error = LocationPresenceStore.locationError(for: block.id),
           !ScreenTimeManager.shared.isBlockActive(block) {
            return Self(state: .unavailable, detail: error)
        }
        if BreakMonitoring.isOnBreak(blockID: block.id) {
            return Self(state: .paused, detail: manualDetail ?? "Blocking resumes automatically.", end: BreakMonitoring.breakEnd(blockID: block.id))
        }
        if ScreenTimeManager.shared.isBlockActive(block) {
            let timedEnd = UsageLimitManager.shared.lockEnd(for: block.id) ?? block.schedule?.activeWindow()?.end
            let end = manualEnd ?? (manual ? nil : timedEnd)
            var detail = manualDetail ?? BlockingEndDescription.detail(timedEnd: timedEnd, manual: manual, tag: block.type == .tag)
            if block.type == .schedule && !manual {
                let exitNames = block.endConditions.compactMap { condition -> String? in
                    guard case .location(let placeID, .onExit) = condition else { return nil }
                    return PlaceStore.shared.place(id: placeID)?.name
                }
                if !exitNames.isEmpty {
                    detail += " Or when leaving \(exitNames.joined(separator: ", "))."
                }
                if block.hasLocationConditions && !LocationMonitorManager.shared.hasAlwaysPreciseLocation {
                    detail += " Allow Always Location in Settings for automatic exit."
                }
            }
            if VacationMode.pauses(block.id) {
                detail += " Vacation pauses its automatic blocking after this ends."
            }
            if let wait = CooldownManager.shared.activeCooldown, wait.blockID == block.id {
                detail += " " + (wait.endsAt > Date()
                    ? "Apps stay blocked. You can stop early at \(wait.endsAt.formatted(date: .omitted, time: .shortened))."
                    : "Wait complete. Open this block to stop it early.")
            }
            let lockEnd = block.type == .timer ? UsageLimitManager.shared.lockEnd(for: block.id) : nil
            return Self(state: .blocking, detail: detail, end: end,
                        lockStart: lockEnd?.addingTimeInterval(-Double(block.usageLockMinutes * 60)), lockEnd: lockEnd)
        }
        if VacationMode.pauses(block.id), let plan = VacationMode.pendingPlan() {
            return Self(state: .off, detail: "On vacation · Resumes \(plan.resumeDescription())")
        }
        if block.type == .timer {
            guard ForegroundRecovery.shared.registeredUsageIDs.contains(block.id) else {
                if ForegroundRecovery.shared.isChecking || !ForegroundRecovery.shared.hasChecked {
                    return Self(state: .checking, detail: "Checking usage tracking with Screen Time…")
                }
                return Self(state: .unavailable, detail: "Open this block to check its app lists and save to retry.")
            }
            return Self(state: .tracking, detail: "Counts usage toward your next pause.", usedMinutes: UsageProgress.reported(blockID: block.id), limitMinutes: block.usageLimitMinutes)
        }
        if block.type == .schedule {
            let suite = SharedDefaults.suite
            if let released = suite.object(forKey: SharedDefaults.Keys.scheduleReleasedUntil(blockID: block.id)) as? Date,
               released > Date(),
               let reason = suite.string(forKey: SharedDefaults.Keys.scheduleReleaseReason(blockID: block.id)),
               !reason.isEmpty {
                return Self(state: .off, detail: "Ended early · \(reason)")
            }
            if let suppressed = suite.object(forKey: SharedDefaults.Keys.scheduleSuppressedUntil(blockID: block.id)) as? Date,
               suppressed > Date() {
                return Self(state: .off, detail: "Skipped this window · Start location condition not met")
            }
            if block.hasLocationConditions && !LocationMonitorManager.shared.hasAlwaysPreciseLocation {
                return Self(state: .unavailable, detail: "Always Location access is required for this block's location rule.")
            }
        }
        return Self(state: .off, detail: block.type == .tag ? "Start with your NFC tag" : scheduleSummary(for: block))
    }

    @MainActor
    private static func scheduleSummary(for block: BlockRule) -> String {
        guard let schedule = block.schedule else { return "No schedule set" }
        var parts = [schedule.summary]
        let exitNames = block.endConditions.compactMap { condition -> String? in
            guard case .location(let placeID, .onExit) = condition else { return nil }
            return PlaceStore.shared.place(id: placeID)?.name
        }
        if !exitNames.isEmpty {
            parts.append("Ends on leaving \(exitNames.joined(separator: ", "))")
        }
        return parts.joined(separator: " · ")
    }

    #if DEBUG && targetEnvironment(simulator)
    private static let reviewStart = Date()
    static var reviewScenario: String? {
        guard ProcessInfo.processInfo.environment["BLOCK_SEED_DEMO_STATE"] == "1" else { return nil }
        return ProcessInfo.processInfo.environment["TYRI_UI_REVIEW"]
    }

    private static func reviewStatus(for block: BlockRule) -> Self? {
        guard let scenario = reviewScenario else { return nil }
        // Vacation review uses the production status path with seeded rules.
        if scenario == "vacation" { return nil }
        if scenario == "scheduled-manual", block.type == .schedule {
            // The empty-token fixture demonstrates copy without asserting an iOS shield.
            if block.isEnabled, let end = block.manualScheduleEnd {
                return Self(state: .blocking, detail: BlockingEndDescription.scheduledManualDetail(end: end), end: end)
            }
            return Self(state: .off, detail: block.schedule?.summary ?? "No schedule set")
        }
        if scenario == "attention" {
            return block.type == .timer
                ? Self(state: .unavailable, detail: "Usage tracking is not registered.")
                : Self(state: .off, detail: "Ready when you need it")
        }
        if block.type == .timer && scenario != "off" {
            if scenario == "locked" {
                return Self(state: .blocking, detail: BlockingEndDescription.detail(timedEnd: reviewStart.addingTimeInterval(10680), manual: false, tag: false), end: reviewStart.addingTimeInterval(10680), lockStart: reviewStart.addingTimeInterval(-120), lockEnd: reviewStart.addingTimeInterval(10680))
            }
            return Self(state: .tracking, detail: "Counts usage toward your next pause.", usedMinutes: scenario == "tracking-pending" ? nil : 9, limitMinutes: 30)
        }
        if block.type == .schedule {
            if scenario == "blocking" || scenario == "mixed" {
                return Self(state: .blocking, detail: "Until 5:00 PM")
            }
            if scenario == "break" {
                return Self(state: .paused, detail: "Blocking resumes automatically.", end: reviewStart.addingTimeInterval(300))
            }
        }
        if block.type == .tag && scenario == "mixed" {
            return Self(state: .paused, detail: "Blocking resumes automatically.", end: reviewStart.addingTimeInterval(300))
        }
        return Self(state: .off, detail: block.type == .schedule ? "Weekdays · 9:00 AM–5:00 PM" : block.type == .timer ? "No usage limit running" : "Start with your NFC tag")
    }
    #endif
}

struct UsageProgressView: View {
    let used: Int?
    let limit: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let used {
                HStack(alignment: .firstTextBaseline) {
                    Text("\(used) of \(limit) min used").font(.subheadline.weight(.medium))
                    Spacer(minLength: 8)
                }
                ProgressView(value: Double(used), total: Double(max(1, limit))).tint(.blue)
                    .accessibilityLabel("Usage")
                    .accessibilityValue("At least \(used) of \(limit) minutes used")
                Text("Last reported by iOS · updates about every \(UsageProgress.step(for: limit)) min")
                    .font(.caption2).foregroundStyle(.secondary)
            } else {
                Text("\(limit) min allowance · No usage update from iOS yet")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

struct LockElapsedView: View {
    let start: Date
    let end: Date
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let elapsed = min(max(0, context.date.timeIntervalSince(start)), end.timeIntervalSince(start))
            VStack(alignment: .leading, spacing: 6) {
                Text("Blocked \(Self.clock(elapsed)) of \(Self.clock(end.timeIntervalSince(start)))")
                    .font(.subheadline.weight(.medium)).monospacedDigit()
                    .accessibilityIdentifier("lock-elapsed")
                ProgressView(value: elapsed, total: max(1, end.timeIntervalSince(start))).tint(.red)
                    .accessibilityLabel("Blocked time elapsed")
            }
        }
    }
    private static func clock(_ interval: TimeInterval) -> String {
        let seconds = max(0, Int(interval))
        return String(format: "%02d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
    }
}

struct BlockStatusCard: View {
    let status: BlockStatusPresentation
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(status.title, systemImage: status.icon)
                .font(.title2.bold()).foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("focus-status-title")
            Text(status.detail).font(.subheadline).foregroundStyle(.secondary)
            if let end = status.end, status.state == .paused {
                Text("Resumes in \(end, style: .timer)")
                    .monospacedDigit().font(.subheadline.weight(.medium))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .background(status.color.opacity(0.09), in: RoundedRectangle(cornerRadius: 18))
        .accessibilityElement(children: .contain)
    }
}
