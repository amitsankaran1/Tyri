import Foundation
@MainActor final class ForegroundRecovery {
 static let shared=ForegroundRecovery()
 var isChecking=false
 var hasChecked=true
 var registeredUsageIDs:Set<UUID>=[]
}
struct Schedule {func activeWindow()->DateInterval?{nil};var summary="Schedule"}
enum LocationTrigger { case inside, outside, onExit, onEnter }
enum BlockCondition { case location(placeID: UUID, trigger: LocationTrigger) }
struct SavedPlace { var id: UUID; var name: String }
@MainActor class PlaceStore { static let shared = PlaceStore(); func place(id: UUID) -> SavedPlace? { nil } }
@MainActor class LocationMonitorManager { static let shared = LocationMonitorManager(); var hasAlwaysPreciseLocation = true }
enum LocationPresenceStore { static func locationError(for blockID: UUID) -> String? { nil } }
struct BlockRule {enum Kind{case timer,schedule,tag};var id=UUID();var type:Kind = .timer;var isEnabled=false;var manualScheduleEnd:Date?;var schedule:Schedule?;var startConditions:[BlockCondition]=[];var endConditions:[BlockCondition]=[];var hasLocationConditions:Bool{!startConditions.isEmpty || !endConditions.isEmpty};var usageLimitMinutes:Int?=30;var usageLockMinutes=180}
enum SharedDefaults {static let suite=UserDefaults(suiteName:"tyri-status-\(UUID())")!;enum Keys{static func shieldError(blockID:UUID)->String{"shield.\(blockID)"};static func usageError(blockID:UUID)->String{"usage.\(blockID)"};static func usageLockError(blockID:UUID)->String{"lock.\(blockID)"};static func scheduleReleasedUntil(blockID:UUID)->String{"release.\(blockID)"};static func scheduleReleaseReason(blockID:UUID)->String{"releaseReason.\(blockID)"};static func scheduleSuppressedUntil(blockID:UUID)->String{"suppress.\(blockID)"}}}
@MainActor class ScreenTimeManager {enum Authorization {case approved,denied};static let shared=ScreenTimeManager();var authorizationStatus:Authorization = .approved;var active=false;func isBlockActive(_ b:BlockRule)->Bool{active}}
@MainActor class SchedulingManager {static let shared=SchedulingManager();var registrationErrors:[UUID:String]=[:]}
@MainActor class UsageLimitManager {static let shared=UsageLimitManager();func lockEnd(for id:UUID)->Date?{nil}}
@MainActor class CooldownManager {struct Active{var blockID:UUID;var endsAt:Date};static let shared=CooldownManager();var activeCooldown:Active?}
enum BreakMonitoring {static var paused=false;static func isOnBreak(blockID:UUID)->Bool{paused};static func breakEnd(blockID:UUID)->Date?{Date().addingTimeInterval(300)}}
enum UsageMonitoring {static var registered=true;static func isUsageMonitorActive(for id:UUID)->Bool{registered}}
enum UsageProgress {static func reported(blockID:UUID)->Int?{5};static func step(for limit:Int)->Int{1}}
struct VacationPlan {var resumeAt=Date().addingTimeInterval(86400);func resumeDescription()->String{"Tue, Dec 2, 6:00 AM"}}
enum VacationMode {static var paused:Set<UUID>=[];static func pauses(_ id:UUID,at now:Date=Date())->Bool{paused.contains(id)};static func pendingPlan(now:Date=Date())->VacationPlan?{paused.isEmpty ? nil:VacationPlan()}}
enum BlockingEndDescription {static func scheduledManualDetail(end:Date)->String{"On until deadline"};static func detail(timedEnd:Date?,manual:Bool,tag:Bool)->String{"Active"}}
@main struct Tests {
 @MainActor static func main(){
  let b=BlockRule();var n=0
  ForegroundRecovery.shared.registeredUsageIDs=[b.id]
  func check(_ yes:Bool,_ name:String){precondition(yes,name);n+=1}
  check(BlockStatusPresentation.current(for:b).state == .tracking,"healthy timer remains tracking")
  VacationMode.paused=[b.id]
  let vacation=BlockStatusPresentation.current(for:b)
  check(vacation.state == .off && vacation.detail.contains("On vacation") && vacation.detail.contains("Tue, Dec 2"),"TSK-174 paused timer shows vacation and resume time instead of tracking")
  ScreenTimeManager.shared.active=true
  let finishing=BlockStatusPresentation.current(for:b)
  check(finishing.state == .blocking && finishing.detail.contains("after this ends"),"TSK-174 an activation already under way stays blocking and says vacation follows")
  ScreenTimeManager.shared.active=false
  VacationMode.paused=[]
  ForegroundRecovery.shared.isChecking=true
  check(BlockStatusPresentation.current(for:b).state == .tracking,"routine observation retains a healthy confirmed timer")
  ForegroundRecovery.shared.registeredUsageIDs=[]
  check(BlockStatusPresentation.current(for:b).state == .checking,"initial observation is pending rather than a failure")
  ForegroundRecovery.shared.registeredUsageIDs=[b.id]
  ScreenTimeManager.shared.active=true
  check(BlockStatusPresentation.current(for:b).state == .blocking,"routine observation preserves active blocking presentation")
  ScreenTimeManager.shared.active=false
  ForegroundRecovery.shared.isChecking=false
  ScreenTimeManager.shared.active=true
  for key in [SharedDefaults.Keys.shieldError(blockID:b.id),SharedDefaults.Keys.usageLockError(blockID:b.id),SharedDefaults.Keys.usageError(blockID:b.id)] {
   SharedDefaults.suite.set("",forKey:key)
   let status=BlockStatusPresentation.current(for:b)
   check(status.state == .unavailable && !status.detail.isEmpty,"active owner must expose error and fallback explanation")
   SharedDefaults.suite.removeObject(forKey:key)
  }
  SchedulingManager.shared.registrationErrors[b.id]=""
  check(BlockStatusPresentation.current(for:b).state == .unavailable,"schedule registration error remains visible")
  SchedulingManager.shared.registrationErrors=[:]
  BreakMonitoring.paused=true
  check(BlockStatusPresentation.current(for:b).state == .paused,"healthy break retains paused state")
  ScreenTimeManager.shared.authorizationStatus = .denied
  check(BlockStatusPresentation.current(for:b).state == .setup,"permission recovery takes precedence")
  ScreenTimeManager.shared.authorizationStatus = .approved;ScreenTimeManager.shared.active=false;BreakMonitoring.paused=false;UsageMonitoring.registered=false;ForegroundRecovery.shared.registeredUsageIDs=[]
  check(BlockStatusPresentation.current(for:b).state == .unavailable,"missing monitor requires recovery")
  print("PASS: \(n) production recovery-presentation checks")
 }
}
