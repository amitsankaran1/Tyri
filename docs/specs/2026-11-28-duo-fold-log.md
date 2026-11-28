# Duo fold log experiment (TSK-173)

Status: **approved by Amit on 2026-11-28 with changes: skip the widget; logging is off until Amit turns it on.** Implemented on this branch.
Task: [TSK-173 Test logging Duo fold state through a day](https://app.notion.com/p/42416e0e0e3a81f0828ef6dee2e164d3)

## Question this answers

Can Tyri, using only the documented hinge and scene APIs, capture enough of a normal day's fold changes and inner vs outer time on Amit's iPhone Duo for a later inner/outer usage split to be meaningful? Amit decides go or no-go from one day's log and his own recollection.

This is a temporary logging experiment. It is not a Screen Time, DeviceActivity, pickup-count or per-app feature, and it ships no inner/outer split.

## What exists today (source at `6491f24`)

- No code reads hinge state, `windowScene.screen` or `UIScreen`. Duo layout adaptation comes from SwiftUI size classes and layout, not from a display identity.
- There is no widget extension. Targets are `Tyri` (app) and `TyriMonitor` (DeviceActivity monitor).
- `DebugLog` and `DebugMenuView` are `#if DEBUG` only, so they are compiled out of the Release builds that internal TestFlight delivers. The experiment cannot rely on them.
- `BlockingDiagnosticsView` (Settings → Blocking diagnostics) is the existing Release-visible pattern for an on-device report with `ShareLink` export.
- App and monitor deployment target is iOS 16. Hinge APIs need iOS 27.1, so every use is behind `if #available(iOS 27.1, *)`.

## Design

### Sample

One record per observation, appended to the log:

| Field | Source / meaning |
| --- | --- |
| `timestamp` | `Date()` at capture |
| `trigger` | `hingeStatusChanged`, `hingeSettled`, `screenChanged`, `appActive`, `appBackground`, `logOpened` |
| `hingeStatus` | `closed`, `partiallyOpen`, `fullyOpen`, or `unavailable` when the hinge value is nil |
| `hingeAngleDegrees` | from the live angle in radians, rounded to 1°; nil when unavailable |
| `display` | derived: `outer` when closed, `inner` when partially or fully open, `unknown` when unavailable |
| `screenBounds` | `view.window?.windowScene?.screen.bounds` size in points, plus `scale` and `nativeBounds` size |
| `scenePhase` | active / inactive / background at capture |

`UIScreen.main` is never read or stored. Apple does not name inner vs outer, so the screen fields are recorded as raw evidence; the hinge status is the primary signal and screen bounds are a cross-check.

### Capture points

1. **Foreground, live.** An invisible probe view behind the app root carries a `UIHingeInteraction` (iOS 27.1+; UIKit was chosen so one view reports both hinge and `windowScene.screen`). It records a sample when the status changes, and one `hingeSettled` sample when the angle has stopped moving for 1 second and differs from the last logged angle by at least 10°. That keeps the log readable while the hinge streams updates.
2. **Screen change.** The probe reads its window scene's screen on layout and records `screenChanged` when the screen's `nativeBounds` size changes (folding resizes and moves the existing scene; rotation alone does not count).
3. **App open and leave.** On `scenePhase` becoming `.background`, record the current state. On `.active`, wait 0.75 s for hinge and screen updates to arrive, then record `appActive`. Comparing the background sample with the next active sample shows when the fold state changed while Tyri was away, without knowing when or how many times.
4. **Widget.** Not built (Amit, 2026-11-28; see "Widget finding" below).
5. **Switch.** Nothing is recorded until Amit turns on Settings → Fold log (experiment) → Log fold state. Turning it on or off records `logEnabled` / `logDisabled`; opening the log screen records `logOpened` so the summary includes time up to now.

The probe has no visible UI, does not change layout and does not touch blocking, NFC, cooldown, Emergency Access or store code.

### Storage

- A new `FoldLogStore` in `Tyri/Services/` (app target only, nothing in `Shared/` or `TyriMonitor`).
- Append-only JSON Lines file in the app container's Application Support directory, `fold-log.jsonl`. It is not in the App Group and not in `UserDefaults`, so it cannot affect saved blocks, lists, migration or the monitor.
- Writes on a serial background queue. A write failure is ignored after one retry; the log is best-effort and must never block the UI.
- Capped at 14 days or 20,000 samples, whichever comes first; older lines are dropped on launch.
- Settings → Fold log has **Clear log**.

### Review screen

Settings gains a **Fold log (experiment)** section with the **Log fold state** switch (off by default) and a link to the log. It is shown only once the hinge value has been non-nil on this device (or the log already has data), so non-Duo iPhones show nothing.

The screen shows, for a chosen day (default today):

- **Observed folds:** transitions between `outer` and `inner` captured while Tyri was frontmost.
- **Changes while away:** background → active pairs whose display differs. Each implies at least one fold that was not seen live.
- **Observed time:** inner and outer time, counted only between consecutive samples while Tyri was active. Time in the background is shown as **Not observed**, never attributed to a display.
- **Coverage:** observed time as a share of the time between the day's first and last sample.
- **Screen sizes seen:** each distinct screen bounds size with its sample count and the hinge status most often paired with it, so Amit can confirm which size is the outer display.
- The raw sample list, newest first.
- **Export** via `ShareLink`: a CSV of all samples for the chosen day, plus the summary as a header comment.

### Summary rules (testable without a device)

The summary is a pure function from `[FoldSample]` to `FoldDaySummary` in its own file so the deterministic harness can compile it with `swiftc`, like `UsageProgress`.

- Samples sort by timestamp; equal timestamps keep insertion order.
- An observed span runs from a sample with `scenePhase == active` to the next sample. It counts toward that sample's `display` unless the next sample is `appBackground`, in which case it counts only up to that sample's timestamp.
- From `appBackground` or `logDisabled` to the next sample is not observed.
- A span that ends at an `appActive` sample is not observed: Tyri left without a background sample (killed, crashed or relaunched).
- A display change across a not-observed span is a change while away, when the later sample is in the foreground.
- A `display` of `unknown` adds to Not observed, not to inner or outer.
- Spans crossing midnight are split at local midnight.
- An observed fold is consecutive active samples whose display differs (`outer`↔`inner`). `partiallyOpen` and `fullyOpen` are both inner and are not a fold.

## Widget finding

Adding a widget means a new WidgetKit extension target, bundle ID, App Group entitlement, provisioning profile and App Store Connect signing changes. That is a larger delivery change than the logger. Apple documents hinge state only for views in a live, hinge-capable view hierarchy (the value is nil otherwise). It documents no hinge or active-display access for app extensions or background execution, and a widget timeline provider has no window scene. This spec records that as the finding and does not build a widget. If Amit wants empirical confirmation, a follow-up spike can add a throwaway widget on a separate branch.

## Unchanged

Blocking, NFC, cooldowns, breaks, Emergency Access, vacation mode, schedules, usage limits, saved-data continuity, the App Group, `TyriMonitor`, entitlements, bundle IDs and Duo layout behavior. No new permissions or Info.plist keys.

## Checks

- `bash scripts/check.sh`, with a new `Tests/FoldLogQA` harness that covers the summary rules above: fold counting, background gaps, unknown hinge, midnight split, partially vs fully open, and empty and single-sample days.
- Simulator build and existing UI tests on iPhone 18 Pro (iOS 27.2) to confirm nothing changes on non-Duo devices and the Settings row stays hidden.
- If Xcode 27.2 has an iPhone Duo simulator, a captioned screenshot of the log screen after simulated folds. Otherwise that is recorded as a simulator limitation.
- Physical Duo acceptance via internal TestFlight: the one-day run in the task page.

## Rollout and removal

The logger ships in an internal TestFlight candidate after the PR is approved and merged. A follow-up task removes the logger and its file before the next App Store submission, or replaces it with product work if the decision is go.

## Decisions (Amit, 2026-11-28)

1. Spec approved.
2. Skip the widget.
3. Amit enables the experiment himself: logging is off by default behind the Settings switch, shown only on Duo hardware, and removed with the follow-up task before the next App Store submission.
