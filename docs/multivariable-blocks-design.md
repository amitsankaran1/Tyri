# Multivariable Block Parameters & Location Conditions — Architecture & State Machine Design

Status: **Model 2 selected by Amit (2026-12-08)** — ready for Phase 1 implementation  
Target platform: iOS (Tyri host app `name.amitsankaran.Block` + `TyriMonitor` extension `name.amitsankaran.Block.BlockMonitor`, App Group `group.com.amitsankaran.Block`)

## 1. Goal & Motivating Example

Support **multivariable block parameters** so a block's lifecycle can combine multiple dimensions cleanly and predictably — starting with **Time + Location**, while keeping the schema extensible for future variables (e.g. Wi-Fi, NFC, Focus mode).

**Motivating example:**
> "Start blocking at **4:00 AM** and end at **10:00 AM** *or* **when I leave Home**, whichever comes first."

Design priorities:
1. **Predictable semantics** — no surprise re-locks, no ambiguous precedence between time and location, and plain-English summaries of what a block will do.
2. **Preserve all existing Tyri invariants** (`docs/STATE_MACHINES.md`): `EnforcementTransaction` serialization, independent per-block `ManagedSettingsStore` ownership, backward-compatible `blocks.v2` persistence, and active-block edit protections (`SM-06`).
3. **Reusable Saved Places** — places like "Home" and "Office" are defined once and shared across blocks, mirroring how `AppGroup` ("App Lists") works today.
4. **Honest iOS background architecture** — explicitly account for what `CoreLocation` (`CLMonitor`) can do in the host app vs. what `DeviceActivityMonitor` can do in `TyriMonitor`.

---

## 1.5 Conceptual Framework (Decision: Model 2)

Amit selected **Model 2: Session / Triggers ("Start when X, End when ANY of Y")** on 2026-12-08.

- **Mental model:** Every block is a session with a **Start** and one or more **Ends** (*whichever comes first*). Once an End fires, the session is complete until the next Start.
- **Motivating example:** Start at `4:00 AM` (optionally only if at `Home`). End at `10:00 AM` **or** when leaving `Home` (*whichever comes first*). Returning home at `8:30 AM` does not re-lock.
- **Unified fit with existing Tyri blocks:**
  - `schedule`: Start at `startTime` (with optional start guard, e.g. `At Home`) → End at `endTime` **or** any end trigger (`Leave Home`).
  - `timer`: Start when usage reaches budget → End after lockout duration **or** (future) end triggers.
  - `tag`: Start on NFC tap → End on NFC tap **or** (future) end triggers.
- **Rejected alternative (Model 1: "Block while ALL conditions are true"):** Pure state (`4:00–10:00 AM` AND `At Home`) would re-lock if you return home at `8:30 AM` and does not unify one-shot triggers like usage budgets or NFC tags.

---

## 2. Product Semantics & Predictability Contract

To avoid the confusion of mixing stateful predicates ("am I at Home?") with one-shot events ("I left Home"), multivariable rules separate **Start conditions**, **End conditions**, and **Latching**:

### 2.1 Core Rule Model
For a scheduled block with a time window `[W_start, W_end)` (e.g. `4:00 AM–10:00 AM`):

| Parameter | Default | Example | Meaning |
|---|---|---|---|
| **Time window** | Required for `.schedule` | `4:00 AM – 10:00 AM`, Weekdays | Defines the recurring cycle `[W_start, W_end)` |
| **Start conditions** (`startConditions`, combined with `ALL`) | Empty (always start at `W_start`) | `At Home` (`.inside`) | Optional gate checked when `W_start` begins. If unsatisfied, this window does not activate. |
| **End conditions** (`endConditions`, combined with `ANY` — *"whichever comes first"*) | Empty (end only at `W_end`) | `Leaving Home` (`.onExit`) | Ends the current window early as soon as **any** end condition fires *or* `W_end` is reached. |

### 2.2 Predictable Edge Cases (Using the 4 AM–10 AM + Home Example)

1. **Leave Home at 7:15 AM → ends early (latched for the window):**
   - Leaving Home triggers an early release of the current window (`scheduleReleasedUntil = 10:00 AM`, reusing `ScheduleEnforcement.releaseCurrentWindow`).
   - Shield lifts immediately (unless another independent owner like manual `Block now` is active).
2. **Return Home at 8:30 AM (before 10:00 AM) → does NOT re-lock:**
   - Because the window was already released until `10:00 AM`, returning home to grab forgotten keys will **not** unexpectedly re-lock apps.
   - Tomorrow at `4:00 AM`, the expired release marker is cleared and a fresh window starts normally.
3. **Already away at window start (e.g., 10:00 PM before getting home):**
   - **Only start if at [Place]** defaults to **OFF** (confirmed by Amit on 2026-12-08).
   - Example: Start at 10:00 PM, End at 10:00 AM or when leaving Home. If you are still out at 10:00 PM, the block starts normally; arriving Home at 11:30 PM keeps it active; leaving Home at 7:15 AM triggers `.onExit` and ends the block. Being already `.outside` at 10:00 PM does **not** trigger an exit because `.onExit` requires a genuine `.inside → .outside` transition during the active window (`lastExitAt >= window.start`).
   - If the user explicitly turns ON **Only start if at [Place]** (`startConditions = [.inside(Home)]`), an unsatisfied or unknown start state suppresses that window (`scheduleSuppressedUntil = window.end`) and shows a recovery warning when permission is missing.
4. **Arrive Home at 5:30 AM after being away at 4:00 AM:**
   - If the 4:00 AM window was suppressed because you weren't at Home at 4:00 AM, arriving at 5:30 AM does **not** retroactively start a missed window (latched per window). *Note: A future v2 "While at Place during Time" mode could support dynamic re-entry if desired, kept separate so v1 stays 100% predictable.*
5. **Independent owners are never weakened:**
   - Leaving Home releases **only** the schedule owner `S` for blocks with that exit condition.
   - Manual `Block now` (`M`), `timer` lockouts (`U`), and other blocks' `ManagedSettingsStore`s remain completely untouched.
6. **Active-block edit protections (`SM-06`):**
   - While a block is logically active, the user **cannot** add an early-end condition, remove a start condition that weakens protection, or delete/shrink/move a `SavedPlace` referenced by that active block (renaming is still allowed).
7. **Location permission revoked or state unknown:**
   - **Never silently bypass an active block** when location becomes unavailable.
   - If a block is already active and location permission is revoked: the block stays active until `W_end` (10:00 AM), and `BlockRecoverySection` (`SM-07`) surfaces an actionable warning ("Always Location access required for leaving Home").
   - If location state is `.unknown` at `W_start`:
     - With no `startConditions`: starts normally on schedule and fires a location warning in `BlockRecoverySection`.
     - With opt-in `startConditions = [.inside(Home)]` (confirmed by Amit on 2026-12-08): **do not start** (skip that window) and **fire a warning** in `BlockRecoverySection` (`SM-07`). Never silently drop an already-active shield if permission is revoked mid-window.

---

## 3. Data Model & Persistence Compatibility

All new shared models live in `Shared/` with target membership in **both** `Tyri` and `TyriMonitor`.

### 3.1 Reusable Saved Places (`Shared/SavedPlace.swift`)
Mirrors `AppGroup` (`Shared/AppGroup.swift`) and `AppGroupStore`:

```swift
struct SavedPlace: Identifiable, Codable, Equatable, Hashable {
    let id: UUID
    var name: String               // e.g. "Home", "Office"
    var latitude: Double
    var longitude: Double
    var radiusMeters: Double       // Clamped to 100...1000m; default 150m
    var addressSummary: String?    // Optional human-readable address
    var createdAt: Date
}
```

- Stored in `SharedDefaults.suite` under `SharedDefaults.Keys.places = "places.v1"`.
- Managed by host-only `@MainActor class PlaceStore: ObservableObject` with the same `loadError` corruption guard and `flush()` semantics as `AppGroupStore` (`SM-02`).

### 3.2 Extensible Multivariable Conditions (`Shared/BlockCondition.swift`)

```swift
enum ConditionCombinator: String, Codable, Equatable, Hashable {
    case all // AND
    case any // OR ("whichever comes first")
}

enum LocationTrigger: String, Codable, Equatable, Hashable {
    case inside   // Presence predicate (for startConditions)
    case outside  // Presence predicate (for startConditions)
    case onExit   // Transition trigger (for endConditions)
    case onEnter  // Transition trigger (for endConditions)
}

enum BlockCondition: Codable, Equatable, Hashable {
    case location(placeID: UUID, trigger: LocationTrigger)
    // Future extensions (no breaking schema change):
    // case wifi(ssid: String, connected: Bool)
    // case nfcTag(tagID: String)
}
```

### 3.3 Backward-Compatible `BlockRule` Additions (`Shared/BlockRule.swift`)
Add optional-decoding properties to `BlockRule` (existing `blocks.v2` records decode cleanly with empty arrays and default combinators — **no migration required**):

```swift
var startConditions: [BlockCondition] = []
var startCombinator: ConditionCombinator = .all
var endConditions: [BlockCondition] = []
var endCombinator: ConditionCombinator = .any
```

- `init(from decoder:)` uses `decodeIfPresent(...) ?? []` / `?? .all` / `?? .any`.
- Unknown future `BlockCondition` cases (if downgrading) should decode safely or be preserved without corrupting `blocks.v2`.

### 3.4 Shared Location Presence Ledger (`Shared/LocationPresence.swift`)
Because `TyriMonitor` cannot call `CoreLocation`, the host app writes observed presence into `SharedDefaults.suite` under `EnforcementTransaction`:

```swift
enum PlacePresence: String, Codable, Equatable {
    case inside
    case outside
    case unknown
}

struct PlacePresenceRecord: Codable, Equatable {
    var state: PlacePresence
    var updatedAt: Date
    var lastEnterAt: Date?
    var lastExitAt: Date?
    var source: String // "clmonitor", "foreground", "probe"
}
```

- Key: `SharedDefaults.Keys.placePresence(placeID: UUID)` → `"placePresence.<UUID>"`
- Additional per-block schedule key:
  - `SharedDefaults.Keys.scheduleSuppressedUntil(blockID: UUID)` → `"scheduleSuppressedUntil.<UUID>"` (records when a window was skipped due to an unsatisfied `startCondition`, distinct from `scheduleReleasedUntil` so UI can display *"Skipped (away from Home at 4:00 AM)"* vs. *"Ended early (left Home at 7:15 AM)"*).
  - `SharedDefaults.Keys.scheduleReleaseReason(blockID: UUID)` → `"scheduleReleaseReason.<UUID>"` (short structured reason for status card & diagnostics).

---

## 4. App ↔ Extension Architecture (CoreLocation + DeviceActivity)

### 4.1 Platform Constraints
- **`TyriMonitor` (`DeviceActivityMonitor` extension):**
  - Wakes reliably on calendar boundaries (`intervalDidStart` at 4:00 AM, `intervalDidEnd` at 10:00 AM).
  - **Cannot** run `CLMonitor` or query live GPS.
  - **Can** read `places.v1`, `blocks.v2`, and `placePresence.<UUID>` from `group.com.amitsankaran.Block` under `EnforcementTransaction`, and can apply/clear `ManagedSettingsStore` shields.
- **Host app (`Tyri`):**
  - Owns `LocationMonitorManager` backed by iOS `CLMonitor` (`CLMonitor.CircularGeographicCondition`, iOS 17+).
  - With **Always** Location authorization, iOS launches/wakes `Tyri` in the background when a monitored circular region transitions `.satisfied` (enter) or `.unsatisfied` (exit), even if `Tyri` was suspended or terminated by the system.
  - **20-condition system limit:** `LocationMonitorManager` registers **at most one** `CLMonitor` condition per **referenced `SavedPlace.id`** (keyed `"place.<UUID>"`), NOT per block. Multiple blocks referencing "Home" share a single geofence slot.
  - **Minimum radius & latency:** Enforce `radiusMeters >= 100` (default `150m`). iOS typically delivers exit events within 1–3 minutes of leaving the boundary to avoid GPS jitter.
  - **Force-quit limitation:** If the user manually force-quits Tyri from the App Switcher, iOS will not relaunch it for `CLMonitor` events until the user opens Tyri again. Document this clearly in Diagnostics & UI.

### 4.2 End-to-End Sequence Diagram

```mermaid
sequenceDiagram
    participant iOS_DA as iOS DeviceActivity
    participant Ext as TyriMonitor Extension
    participant Group as App Group (SharedDefaults + flock)
    participant iOS_CL as iOS CoreLocation (CLMonitor)
    participant App as Tyri Host App (LocationMonitorManager)

    Note over App,Group: Background setup: monitor "place.<homeID>" (150m)
    iOS_CL-->>App: Initial state: inside Home
    App->>Group: [Transaction] placePresence[Home] = .inside

    Note over iOS_DA,Ext: 4:00 AM — Schedule starts
    iOS_DA->>Ext: intervalDidStart(block.<id>)
    Ext->>Group: [Transaction] Read block + placePresence[Home]
    alt startConditions satisfied (at Home)
        Ext->>Group: running = true, windowStart = 4:00 AM
        Ext->>Ext: BlockingActuator.apply(tokens, blockID)
    else startConditions unsatisfied (away from Home)
        Ext->>Group: scheduleSuppressedUntil = 10:00 AM
        Ext->>Ext: No shield applied
    end

    Note over iOS_CL,App: 7:15 AM — User leaves Home
    iOS_CL->>App: CLMonitor event: Home = .unsatisfied (exit)
    App->>Group: [Transaction] placePresence[Home] = .outside, lastExitAt = 7:15 AM
    App->>Group: Match active blocks with endCondition .onExit(Home)
    App->>Group: scheduleReleasedUntil = 10:00 AM, reason = "left Home"
    App->>App: ScheduleEnforcement.reconcile() → clearShields (if !manualEnabled)

    Note over iOS_CL,App: 8:30 AM — User returns Home early
    iOS_CL->>App: CLMonitor event: Home = .satisfied (enter)
    App->>Group: [Transaction] placePresence[Home] = .inside, lastEnterAt = 8:30 AM
    App->>App: ScheduleEnforcement.reconcile() → sees releasedUntil (10:00 AM) > now → stays unlocked

    Note over iOS_DA,Ext: 10:00 AM — Schedule ends
    iOS_DA->>Ext: intervalDidEnd(block.<id>)
    Ext->>Group: [Transaction] Clear expired release/suppressed markers, running = false
```

---

## 5. State Machine Extensions (Extends `docs/STATE_MACHINES.md`)

### 5.1 Updated Global Ownership Formula
Extending `docs/STATE_MACHINES.md`:
- `M = isEnabled(at: now)` (manual/tag owner)
- `S = current calendar window W exists && !released(W) && !suppressed(W) && !vacationPaused(W)`
- `U = future usageLockEnd`
- `B = future breakEnd`
- Intended protection remains **`(M || S || U) && !B`**.

### 5.2 Machine 2 Extension: Schedule + Condition Transitions

| State / Event | Guard | Transition / Side Effects |
|---|---|---|
| Outside window → `4:00 AM` (`intervalDidStart` / foreground reconcile) | Window `W` active; no release/suppression/vacation | Evaluate `startConditions` against `PlacePresenceRecord`. If satisfied → `running = true`, `windowStart = W.start`, apply shield. If unsatisfied → `scheduleSuppressedUntil = W.end`, no shield. |
| Active in `W` → `CLMonitor` exit for `P` | Block has `.location(P, .onExit)` in `endConditions`; `W` active and unreleased | Persist `placePresence[P] = .outside`; set `scheduleReleasedUntil = W.end` + release reason; call `ScheduleEnforcement.reconcile`; clear shield unless `M` is active. |
| Released in `W` → `CLMonitor` enter for `P` | `scheduleReleasedUntil > now` | Persist `placePresence[P] = .inside`; reconcile preserves released state (no re-lock). |
| Suppressed in `W` → `CLMonitor` enter for `P` | `scheduleSuppressedUntil > now` | Persist `placePresence[P] = .inside`; reconcile preserves suppressed state for `W`. |
| Any state in `W` → `10:00 AM` (`intervalDidEnd` / foreground) | `now >= W.end` | Clear `running`, `windowStart`, expired `scheduleReleasedUntil` / `scheduleSuppressedUntil`; preserve `M` if enabled. |
| Active in `W` → User tries to add `.onExit` or edit/delete `P` | `isBlockActive == true` | Blocked by active-edit guard (`SM-06`). |
| Inactive → Place `P` deleted | No active referencing block | Remove `P` from `PlaceStore` (flushed), detach `P` from referencing blocks' conditions, stop `CLMonitor` condition `"place.<P>"` (mirrors `SM-02`). |
| Foreground launch / recovery | Location permission `.authorizedAlways` | Reconcile `CLMonitor` registered conditions against all `SavedPlace`s referenced by saved blocks; remove orphaned conditions; reconcile schedules against current presence. |

### 5.3 Interleaving & Failure Invariants
- **Serialized under `EnforcementTransaction`:** `CLMonitor` event handler in `Tyri` and `intervalDidStart`/`intervalDidEnd` in `TyriMonitor` both acquire the App Group `flock` lease before reading/writing `placePresence`, `scheduleReleasedUntil`, or shields (`SM-01`).
- **Stale/duplicate exit events:** `CLMonitor` can redeliver `.unsatisfied` on app relaunch or monitor restart. Checking `window.start <= now < window.end` and only triggering `.onExit` on a **state transition** (`.inside` → `.outside`) or verifying `lastExitAt >= window.start` prevents a stale exit from yesterday from releasing today's 4:00 AM window!
  - **Key invariant:** An `.onExit` end condition only releases window `W` when the observed transition occurred **during `W`** (`lastExitAt >= W.start && lastExitAt < W.end`), or when transitioning `.inside → .outside` while `W` is active.
- **Permission & Entitlements (`Info.plist`):**
  - Add `NSLocationWhenInUseUsageDescription` and `NSLocationAlwaysAndWhenInUseUsageDescription` to `Tyri/Info.plist`.
  - Enable `Location updates` background mode only if needed — note that `CLMonitor` geofencing wakes the app in the background with `Always` authorization **without** requiring continuous `UIBackgroundModes: location` battery drain.
  - Surface permission gaps (`.denied`, `.restricted`, `.authorizedWhenInUse`, reduced accuracy / approximate location) in `BlockRecoverySection` (`SM-07`) with clear instructions and a deep link to iOS Settings.

---

## 6. UX & UI Design

### 6.1 Saved Places Management
- New **Places** list (accessible from Settings and inline from the Block Editor's condition picker, parallel to App Lists):
  - List of `SavedPlace`s showing name, address summary, radius (`150m`), and live status pill (`Inside` / `Outside` / `Location off`).
  - **Place Editor** (`PlaceEditorView`):
    - Name field (`"Home"`, `"Office"`, etc.)
    - Address search (`MKLocalSearch`) + draggable map pin (`MapKit`)
    - Radius selector (`100m`, `150m`, `250m`, `500m`) with circular overlay preview on the map
    - Active-block lock banner if any referencing block is currently active

### 6.2 Block Editor (`BlockEditorView`)
Keep simple schedule blocks uncluttered while making multivariable parameters natural:
- Under the **Schedule** section, add a **Location** (or **Conditions**) subsection:
  - **End early**: Picker/row → `None` or `When leaving [Place]` (with `+ Add Place` shortcut).
  - **Start condition** (optional): Toggle `"Only start if at [Place]"` (default **OFF**).
- **Live Plain-English Summary** right below the controls:
  - e.g. *"Weekdays 4:00–10:00 AM · Ends at 10:00 AM or when you leave Home, whichever comes first."*
- **Status Card (`BlockStatusView`)**:
  - Active: `"Active until 10:00 AM or leaving Home"`
  - Released early: `"Ended early — left Home at 7:15 AM"`
  - Suppressed: `"Skipped today — away from Home at 4:00 AM"`
  - Needs attention: `"Always Location required for Home"` → opens Settings

---

## 7. Verification & Implementation Plan

### Phase 1: Shared Models, Enforcement Logic & Deterministic QA (no UI/CoreLocation yet)
- Add `Shared/SavedPlace.swift`, `Shared/BlockCondition.swift`, `Shared/LocationPresence.swift`.
- Extend `Shared/BlockRule.swift` (backward-compatible `Codable`), `Shared/SharedDefaults.swift`, and `Shared/ScheduleEnforcement.swift`.
- Add `Tests/LocationConditionQA/run.py` (picked up automatically by `bash scripts/check.sh`) testing:
  - 4 AM–10 AM + leave Home at 7:15 AM → releases until 10:00 AM
  - Return Home at 8:30 AM → stays released (no re-lock)
  - Next day 4:00 AM → fresh window activates
  - Stale exit from yesterday (`lastExitAt < window.start`) cannot release today's window
  - Away at 4:00 AM with `.inside` start condition → window suppressed; returning at 5:30 AM does not retroactively start
  - Independent manual `Block now` survives location exit
  - Legacy `blocks.v2` JSON decodes cleanly with empty conditions
  - Active-block edit guard rejects adding exit condition or mutating referenced `SavedPlace`

### Phase 2: Host Location Monitoring & Recovery
- Add `Tyri/Services/PlaceStore.swift` and `Tyri/Services/LocationMonitorManager.swift` (`CLMonitor`).
- Add `NSLocationWhenInUseUsageDescription` and `NSLocationAlwaysAndWhenInUseUsageDescription` to `Tyri/Info.plist`.
- Wire `LocationMonitorManager` into app launch (`TyriApp`) and `ForegroundRecovery` (reconcile registered conditions, handle permission changes, expose `BlockRecoverySection` warnings).
- Add `PlaceStore` deletion/edit guards mirroring `SM-02` and `SM-06`.

### Phase 3: UI, Simulator Tests & Physical Device Acceptance
- Build `PlaceListView`, `PlaceEditorView` (MapKit + `MKLocalSearch`), and `BlockEditorView` Conditions UI + status/summary strings.
- Add UI tests in `TyriUITests` with fixture places + inspect screenshots.
- **Physical device acceptance** (required — simulator cannot prove background geofence wake-up or Screen Time shield clearing):
  1. Grant Always + Precise Location, save "Home" (150m).
  2. Configure a schedule window + "End when leaving Home".
  3. Confirm shield applies at window start, background-suspend Tyri, physically leave the 150m radius, and verify Tyri wakes and clears the shield without opening the app.
  4. Return within the window and verify it does **not** re-lock.
