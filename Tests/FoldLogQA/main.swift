import Foundation

var failures = 0
func check(_ condition: @autoclosure () -> Bool, _ message: String, line: Int = #line) {
    if !condition() { failures += 1; print("FAIL line \(line): \(message)") }
}

var utc = Calendar(identifier: .gregorian)
utc.timeZone = TimeZone(identifier: "UTC")!
let day = Date(timeIntervalSince1970: 1795478400) // 2026-11-24 00:00 UTC
func at(_ h: Double, _ m: Double = 0) -> Date { day.addingTimeInterval(h * 3600 + m * 60) }
let outerScreen = FoldScreenInfo(width: 390, height: 844, scale: 3, nativeWidth: 1170, nativeHeight: 2532)
let innerScreen = FoldScreenInfo(width: 744, height: 1000, scale: 3, nativeWidth: 2232, nativeHeight: 3000)
func s(_ t: Date, _ trigger: FoldTrigger, _ status: FoldHingeStatus, _ phase: FoldScenePhase = .active) -> FoldSample {
    let screen: FoldScreenInfo? = status == .closed ? outerScreen : (status == .unavailable ? nil : innerScreen)
    return FoldSample(timestamp: t, trigger: trigger, hingeStatus: status, hingeAngleDegrees: status == .closed ? 0 : 170,
                      screen: screen, scenePhase: phase)
}
func summarize(_ samples: [FoldSample], _ d: Date = day) -> FoldDaySummary { FoldLogSummary.summarize(samples, day: d, calendar: utc) }

// Display mapping.
check(FoldDisplay(.closed) == .outer, "closed is outer")
check(FoldDisplay(.partiallyOpen) == .inner && FoldDisplay(.fullyOpen) == .inner, "open statuses are inner")
check(FoldDisplay(.unknown) == .unknown && FoldDisplay(.unavailable) == .unknown, "no hinge is unknown")

// Empty and single-sample days.
check(summarize([]) == FoldDaySummary(), "empty day is all zero")
check(summarize([]).coverage == nil, "empty day has no coverage")
let single = summarize([s(at(9), .appActive, .closed)])
check(single.sampleCount == 1 && single.observedSeconds == 0 && single.coverage == nil, "single sample has no span")

// Observed time and folds while Tyri is frontmost.
let foreground = summarize([
    s(at(9), .appActive, .closed),
    s(at(9, 10), .hingeStatusChanged, .fullyOpen),
    s(at(9, 30), .hingeStatusChanged, .closed),
    s(at(9, 40), .appBackground, .closed, .background),
])
check(foreground.outerSeconds == 20 * 60, "outer 10 + 10 minutes, got \(foreground.outerSeconds)")
check(foreground.innerSeconds == 20 * 60, "inner 20 minutes, got \(foreground.innerSeconds)")
check(foreground.observedFolds == 2, "two observed folds, got \(foreground.observedFolds)")
check(foreground.changesWhileAway == 0, "no away changes")
check(foreground.notObservedSeconds == 0 && foreground.coverage == 1, "fully covered span")

// Partially open to fully open is not a fold; settled angle samples keep the display.
let partial = summarize([
    s(at(10), .appActive, .partiallyOpen),
    s(at(10, 5), .hingeStatusChanged, .fullyOpen),
    s(at(10, 6), .hingeSettled, .fullyOpen),
    s(at(10, 10), .appBackground, .fullyOpen, .background),
])
check(partial.observedFolds == 0 && partial.innerSeconds == 600, "partial→full is inner, not a fold")

// Background gaps are not observed; a different state on return is a change while away.
let away = summarize([
    s(at(8), .appActive, .closed),
    s(at(8, 15), .appBackground, .closed, .background),
    s(at(12), .appActive, .fullyOpen),
    s(at(12, 30), .appBackground, .fullyOpen, .background),
    s(at(13), .appActive, .fullyOpen),
    s(at(13, 1), .logOpened, .fullyOpen),
])
check(away.observedFolds == 0, "no live folds, got \(away.observedFolds)")
check(away.changesWhileAway == 1, "one change while away, got \(away.changesWhileAway)")
check(away.outerSeconds == 15 * 60 && away.innerSeconds == 31 * 60, "observed outer 15, inner 31")
check(away.notObservedSeconds == (3 * 60 + 45 + 30) * 60, "gaps not observed, got \(away.notObservedSeconds)")
let expectedCoverage = (46.0 * 60) / (46.0 * 60 + 255 * 60)
check(abs((away.coverage ?? 0) - expectedCoverage) < 1e-9, "coverage is observed share of span")

// Unknown hinge counts as unknown time and never as a fold.
let unknown = summarize([
    s(at(14), .appActive, .unavailable),
    s(at(14, 10), .hingeStatusChanged, .closed),
    s(at(14, 20), .hingeStatusChanged, .unknown),
    s(at(14, 25), .hingeStatusChanged, .fullyOpen),
    s(at(14, 30), .logOpened, .fullyOpen),
])
check(unknown.unknownSeconds == 15 * 60, "unknown 15 minutes, got \(unknown.unknownSeconds)")
check(unknown.outerSeconds == 10 * 60 && unknown.innerSeconds == 5 * 60, "known spans counted")
check(unknown.observedFolds == 0, "folds through unknown are not counted")
check(unknown.coverage == 0.5, "unknown time lowers coverage")

// Disabling the log stops observation; re-enabling with a different state is a change while away.
let disabled = summarize([
    s(at(15), .logEnabled, .closed),
    s(at(15, 10), .logDisabled, .closed),
    s(at(16), .logEnabled, .fullyOpen),
    s(at(16, 10), .logOpened, .fullyOpen),
])
check(disabled.outerSeconds == 600 && disabled.innerSeconds == 600, "enabled spans counted")
check(disabled.notObservedSeconds == 50 * 60, "disabled span not observed")
check(disabled.changesWhileAway == 1 && disabled.observedFolds == 0, "change across disabled gap is away")

// A relaunch without a background sample (killed or crashed) is not observed time.
let relaunch = summarize([
    s(at(17), .appActive, .closed),
    s(at(17, 5), .logOpened, .closed),
    s(at(17, 30), .appActive, .fullyOpen),
    s(at(17, 35), .appBackground, .fullyOpen, .background),
])
check(relaunch.outerSeconds == 300 && relaunch.innerSeconds == 300, "only live spans counted, got \(relaunch.outerSeconds)/\(relaunch.innerSeconds)")
check(relaunch.notObservedSeconds == 25 * 60, "gap before relaunch not observed")
check(relaunch.observedFolds == 0 && relaunch.changesWhileAway == 1, "change across relaunch is away")

// Spans crossing midnight are split; the fold belongs to the day of the later sample.
let lateNight = [
    s(at(23, 50), .appActive, .closed),
    s(at(24, 10), .hingeStatusChanged, .fullyOpen),
    s(at(24, 20), .appBackground, .fullyOpen, .background),
]
let first = summarize(lateNight)
let second = summarize(lateNight, at(30))
check(first.outerSeconds == 600 && first.observedFolds == 0 && first.sampleCount == 1, "first day keeps 10 outer minutes")
check(second.outerSeconds == 600 && second.innerSeconds == 600, "next day gets the rest")
check(second.observedFolds == 1 && second.sampleCount == 2, "fold counted on the later day")

// Unsorted input with equal timestamps keeps insertion order.
let tie = summarize([
    s(at(11, 10), .appBackground, .fullyOpen, .background),
    s(at(11), .appActive, .closed),
    s(at(11), .hingeStatusChanged, .fullyOpen),
])
check(tie.innerSeconds == 600 && tie.outerSeconds == 0 && tie.observedFolds == 1, "sorted with stable ties")

// Screens seen group by native size and report the usual display.
let screens = foreground.screensSeen
check(screens.count == 2, "two screen sizes")
check(screens.first(where: { $0.sizeKey == "1170×2532 px" })?.usualDisplay == .outer, "small screen is outer")
check(screens.first(where: { $0.sizeKey == "2232×3000 px" })?.usualDisplay == .inner, "large screen is inner")

// Pruning drops old samples and keeps the newest when over the cap.
let now = at(24 * 20)
let old = s(now.addingTimeInterval(-15 * 86_400), .appActive, .closed)
let recent = (0..<5).map { s(now.addingTimeInterval(Double(-$0) * 60), .hingeSettled, .fullyOpen) }
let pruned = FoldLogSummary.pruned([old] + recent, now: now, maxCount: 3)
check(pruned.count == 3 && pruned.allSatisfy { $0.timestamp > now.addingTimeInterval(-300) }, "prune keeps 3 newest recent samples")
check(FoldLogSummary.pruned([old], now: now).isEmpty, "15-day-old sample is dropped")

// CSV has the summary header, a column row and one row per sample on the day.
let csv = FoldLogSummary.csv(lateNight, summary: first, day: day, calendar: utc).split(separator: "\n")
check(csv.first == "# Tyri fold log 2026-11-24", "csv title, got \(csv.first ?? "")")
check(csv.count == 5, "3 header lines, column row and 1 sample, got \(csv.count)")
check(csv.last?.contains(",appActive,active,closed,0,outer,390,844,3,1170,2532") == true, "csv sample row, got \(csv.last ?? "")")

// Samples round-trip through the stored JSON form.
let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
let sample = s(at(9), .hingeSettled, .partiallyOpen)
check((try? decoder.decode(FoldSample.self, from: encoder.encode(sample))) == sample, "JSON round-trip")

if failures > 0 { print("FoldLogQA: \(failures) failure(s)"); exit(1) }
print("PASS: fold log summary, folds vs away changes, coverage, midnight split, pruning, CSV and storage round-trip")
