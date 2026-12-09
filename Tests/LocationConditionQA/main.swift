import Foundation

var passed = 0
var failed = 0

func check(_ name: String, _ condition: Bool, _ detail: String = "") {
    if condition {
        passed += 1
        print("PASS: \(name)")
    } else {
        failed += 1
        print("FAIL: \(name)\(detail.isEmpty ? "" : " — \(detail)")")
    }
}

func utc(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int) -> Date {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(secondsFromGMT: 0)!
    return cal.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
}

func resetSuite() {
    SharedDefaults.suite.removePersistentDomain(forName: SharedDefaults.qaName)
    ManagedSettingsStore.saved.removeAll()
}

func persist(groups: [AppGroup], places: [SavedPlace], blocks: [BlockRule]) {
    let enc = JSONEncoder()
    SharedDefaults.suite.set(try! enc.encode(groups), forKey: SharedDefaults.Keys.groups)
    SharedDefaults.suite.set(try! enc.encode(places), forKey: SharedDefaults.Keys.places)
    SharedDefaults.suite.set(try! enc.encode(blocks), forKey: SharedDefaults.Keys.blocks)
}

func isShielded(_ blockID: UUID) -> Bool {
    let store = ManagedSettingsStore(named: .init(rawValue: "block.\(blockID.uuidString)"))
    return !(store.shield.applications ?? []).isEmpty
}

let listID = UUID()
let homeID = UUID()
var selection = FamilyActivitySelection()
selection.applicationTokens = [1, 2]
let list = AppGroup(id: listID, name: "Social", selection: selection)
let home = SavedPlace(id: homeID, name: "Home", latitude: 37.7749, longitude: -122.4194, radiusMeters: 150)

// 1. Radius clamping
check("SavedPlace clamps min radius to 100m", SavedPlace(name: "Tiny", latitude: 0, longitude: 0, radiusMeters: 20).radiusMeters == 100)
check("SavedPlace clamps max radius to 1000m", SavedPlace(name: "Huge", latitude: 0, longitude: 0, radiusMeters: 5000).radiusMeters == 1000)

// 2. Legacy BlockRule JSON backward compatibility
do {
    let legacyJSON = """
    {"id":"\(UUID().uuidString)","name":"Legacy","type":"schedule","appGroupIDs":[],"isEnabled":false,"cooldownMinutes":5,"breakMinutes":0,"usageLockMinutes":180,"createdAt":0}
    """.data(using: .utf8)!
    let decoded = try JSONDecoder().decode(BlockRule.self, from: legacyJSON)
    check("Legacy blocks.v2 decodes with empty conditions",
          decoded.startConditions.isEmpty && decoded.endConditions.isEmpty && decoded.startCombinator == .all && decoded.endCombinator == .any)
} catch {
    check("Legacy blocks.v2 decodes with empty conditions", false, "\(error)")
}

// 3. 4 AM–10 AM + Leave Home at 7:15 AM -> releases until 10 AM; return at 8:30 AM does NOT re-lock; next day 4 AM starts fresh
resetSuite()
let morningBlock = BlockRule(
    name: "Morning Home",
    type: .schedule,
    appGroupIDs: [listID],
    schedule: BlockingSchedule(startHour: 4, startMinute: 0, endHour: 10, endMinute: 0, weekdays: [1,2,3,4,5,6,7]),
    endConditions: [.location(placeID: homeID, trigger: .onExit)]
)
persist(groups: [list], places: [home], blocks: [morningBlock])

QAClock.now = utc(2026, 12, 8, 3, 55)
LocationPresenceStore.transition(placeID: homeID, to: .inside, source: "clmonitor", now: QAClock.now)

QAClock.now = utc(2026, 12, 8, 4, 0)
ScheduleEnforcement.reconcile(block: morningBlock, now: QAClock.now)
check("4:00 AM window activates and shields", isShielded(morningBlock.id))

// Leave Home at 7:15 AM
QAClock.now = utc(2026, 12, 8, 7, 15)
let exitRes = LocationPresenceStore.transition(placeID: homeID, to: .outside, source: "clmonitor", now: QAClock.now)
ScheduleEnforcement.handleLocationTransition(placeID: homeID, previous: exitRes.previous, newState: exitRes.current.state, blocks: [morningBlock], now: QAClock.now)
check("7:15 AM leaving Home clears shield", !isShielded(morningBlock.id))
check("7:15 AM sets release reason", SharedDefaults.suite.string(forKey: SharedDefaults.Keys.scheduleReleaseReason(blockID: morningBlock.id)) == "Left Home")

// Return Home at 8:30 AM -> must NOT re-lock
QAClock.now = utc(2026, 12, 8, 8, 30)
let returnRes = LocationPresenceStore.transition(placeID: homeID, to: .inside, source: "clmonitor", now: QAClock.now)
ScheduleEnforcement.handleLocationTransition(placeID: homeID, previous: returnRes.previous, newState: returnRes.current.state, blocks: [morningBlock], now: QAClock.now)
check("8:30 AM returning Home stays unlocked (no re-lock)", !isShielded(morningBlock.id))

// Next day 4:00 AM -> fresh window activates
QAClock.now = utc(2026, 12, 9, 4, 0)
ScheduleEnforcement.reconcile(block: morningBlock, now: QAClock.now)
check("Next day 4:00 AM starts fresh and shields", isShielded(morningBlock.id))

// 4. Overnight 10 PM–10 AM: start while away at 10 PM, arrive Home at 11:30 PM, leave at 7:15 AM -> ends on morning exit
resetSuite()
let overnightBlock = BlockRule(
    name: "Night to Leave",
    type: .schedule,
    appGroupIDs: [listID],
    schedule: BlockingSchedule(startHour: 22, startMinute: 0, endHour: 10, endMinute: 0, weekdays: [1,2,3,4,5,6,7]),
    endConditions: [.location(placeID: homeID, trigger: .onExit)]
)
persist(groups: [list], places: [home], blocks: [overnightBlock])

// Already outside at 9:30 PM
QAClock.now = utc(2026, 12, 8, 21, 30)
LocationPresenceStore.transition(placeID: homeID, to: .outside, source: "clmonitor", now: QAClock.now)

// 10:00 PM -> starts even though outside
QAClock.now = utc(2026, 12, 8, 22, 0)
ScheduleEnforcement.reconcile(block: overnightBlock, now: QAClock.now)
check("10:00 PM overnight block starts while away", isShielded(overnightBlock.id))

// 11:30 PM -> arrive Home, block stays shielded
QAClock.now = utc(2026, 12, 8, 23, 30)
let arriveRes = LocationPresenceStore.transition(placeID: homeID, to: .inside, source: "clmonitor", now: QAClock.now)
ScheduleEnforcement.handleLocationTransition(placeID: homeID, previous: arriveRes.previous, newState: arriveRes.current.state, blocks: [overnightBlock], now: QAClock.now)
check("11:30 PM arriving Home keeps overnight block shielded", isShielded(overnightBlock.id))

// 7:15 AM next morning -> leave Home, block ends early
QAClock.now = utc(2026, 12, 9, 7, 15)
let morningExit = LocationPresenceStore.transition(placeID: homeID, to: .outside, source: "clmonitor", now: QAClock.now)
ScheduleEnforcement.handleLocationTransition(placeID: homeID, previous: morningExit.previous, newState: morningExit.current.state, blocks: [overnightBlock], now: QAClock.now)
check("7:15 AM leaving Home ends overnight block early", !isShielded(overnightBlock.id))

// 5. Initial .unknown -> .outside report must NOT falsely trigger .onExit
resetSuite()
persist(groups: [list], places: [home], blocks: [morningBlock])
QAClock.now = utc(2026, 12, 8, 5, 0)
ScheduleEnforcement.reconcile(block: morningBlock, now: QAClock.now)
check("5:00 AM active before initial unknown->outside", isShielded(morningBlock.id))
let initOutside = LocationPresenceStore.transition(placeID: homeID, to: .outside, source: "clmonitor", now: QAClock.now)
ScheduleEnforcement.handleLocationTransition(placeID: homeID, previous: initOutside.previous, newState: initOutside.current.state, blocks: [morningBlock], now: QAClock.now)
check("Initial unknown->outside does not falsely trigger onExit", isShielded(morningBlock.id))

// 6. Opt-in start guard (.inside): unknown at start -> fire warning and do NOT start
resetSuite()
let guardedBlock = BlockRule(
    name: "Guarded Home",
    type: .schedule,
    appGroupIDs: [listID],
    schedule: BlockingSchedule(startHour: 4, startMinute: 0, endHour: 10, endMinute: 0, weekdays: [1,2,3,4,5,6,7]),
    startConditions: [.location(placeID: homeID, trigger: .inside)],
    endConditions: [.location(placeID: homeID, trigger: .onExit)]
)
persist(groups: [list], places: [home], blocks: [guardedBlock])
QAClock.now = utc(2026, 12, 8, 4, 0)
ScheduleEnforcement.reconcile(block: guardedBlock, now: QAClock.now)
check("Guarded block with unknown location does NOT start", !isShielded(guardedBlock.id))
check("Guarded block with unknown location fires warning", LocationPresenceStore.locationError(for: guardedBlock.id) != nil)

// Arriving at 5:30 AM does NOT retroactively start suppressed window
QAClock.now = utc(2026, 12, 8, 5, 30)
let lateArrive = LocationPresenceStore.transition(placeID: homeID, to: .inside, source: "clmonitor", now: QAClock.now)
ScheduleEnforcement.handleLocationTransition(placeID: homeID, previous: lateArrive.previous, newState: lateArrive.current.state, blocks: [guardedBlock], now: QAClock.now)
check("Arriving later in suppressed window does not retroactively start", !isShielded(guardedBlock.id))

// Next day 4:00 AM while inside -> starts cleanly and clears warning; revoking to unknown mid-window keeps shield
QAClock.now = utc(2026, 12, 9, 4, 0)
ScheduleEnforcement.reconcile(block: guardedBlock, now: QAClock.now)
check("Guarded block starts when inside Home and clears warning",
      isShielded(guardedBlock.id) && LocationPresenceStore.locationError(for: guardedBlock.id) == nil)
QAClock.now = utc(2026, 12, 9, 6, 0)
LocationPresenceStore.transition(placeID: homeID, to: .unknown, source: "auth-revoked", now: QAClock.now)
ScheduleEnforcement.reconcile(block: guardedBlock, now: QAClock.now)
check("Revoking location to unknown mid-window never drops active shield", isShielded(guardedBlock.id))

// 7. Independent manual Block now survives location exit
resetSuite()
let manualAndSchedule = BlockRule(
    name: "Manual + Schedule",
    type: .schedule,
    appGroupIDs: [listID],
    isEnabled: true,
    schedule: BlockingSchedule(startHour: 4, startMinute: 0, endHour: 10, endMinute: 0, weekdays: [1,2,3,4,5,6,7]),
    endConditions: [.location(placeID: homeID, trigger: .onExit)]
)
persist(groups: [list], places: [home], blocks: [manualAndSchedule])
QAClock.now = utc(2026, 12, 8, 4, 0)
LocationPresenceStore.transition(placeID: homeID, to: .inside, source: "clmonitor", now: QAClock.now)
ScheduleEnforcement.reconcile(block: manualAndSchedule, now: QAClock.now)
QAClock.now = utc(2026, 12, 8, 7, 15)
let mExit = LocationPresenceStore.transition(placeID: homeID, to: .outside, source: "clmonitor", now: QAClock.now)
ScheduleEnforcement.handleLocationTransition(placeID: homeID, previous: mExit.previous, newState: mExit.current.state, blocks: [manualAndSchedule], now: QAClock.now)
check("Independent manual Block now survives location exit", isShielded(manualAndSchedule.id))

print("RESULT: \(passed)/\(passed + failed) location condition checks passed, \(failed) failed")
if failed > 0 { exit(1) }
