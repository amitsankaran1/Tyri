//
//  FoldLog.swift
//  Tyri
//
//  TSK-173 Duo fold log experiment: sample model and the pure day summary.
//  Foundation only, so Tests/FoldLogQA can compile it with swiftc.
//  Temporary: remove with the experiment (docs/specs/2026-11-28-duo-fold-log.md).
//

import Foundation

enum FoldHingeStatus: String, Codable, Equatable {
    case closed, partiallyOpen, fullyOpen
    /// The system reported a hinge but its status is unknown.
    case unknown
    /// No hinge value: the view is not in a hinge-capable hierarchy or the OS is older than iOS 27.1.
    case unavailable
}

enum FoldDisplay: String, Codable, Equatable {
    case outer, inner, unknown

    init(_ status: FoldHingeStatus) {
        switch status {
        case .closed: self = .outer
        case .partiallyOpen, .fullyOpen: self = .inner
        case .unknown, .unavailable: self = .unknown
        }
    }
}

enum FoldTrigger: String, Codable, Equatable {
    case hingeStatusChanged, hingeSettled, screenChanged
    case appActive, appBackground
    case logEnabled, logDisabled, logOpened
}

enum FoldScenePhase: String, Codable, Equatable {
    case active, inactive, background
}

struct FoldScreenInfo: Codable, Equatable {
    /// `windowScene.screen.bounds` size in points (interface-oriented).
    var width: Double
    var height: Double
    var scale: Double
    /// `nativeBounds` size in pixels (fixed portrait orientation).
    var nativeWidth: Double
    var nativeHeight: Double

    /// Orientation-independent key for grouping the screens seen.
    var sizeKey: String { "\(Int(nativeWidth.rounded()))×\(Int(nativeHeight.rounded())) px" }
}

struct FoldSample: Codable, Equatable {
    var timestamp: Date
    var trigger: FoldTrigger
    var hingeStatus: FoldHingeStatus
    var hingeAngleDegrees: Double?
    var screen: FoldScreenInfo?
    var scenePhase: FoldScenePhase

    var display: FoldDisplay { FoldDisplay(hingeStatus) }

    /// Whether Tyri was frontmost and logging from this sample until the next one.
    var startsObservedSpan: Bool { scenePhase == .active && trigger != .logDisabled }
}

struct FoldScreenSeen: Equatable {
    var sizeKey: String
    var sampleCount: Int
    /// The display most often paired with this screen size, or unknown.
    var usualDisplay: FoldDisplay
}

struct FoldDaySummary: Equatable {
    var sampleCount = 0
    /// Outer↔inner changes captured while Tyri was frontmost.
    var observedFolds = 0
    /// Background → next foreground sample pairs whose display differs.
    var changesWhileAway = 0
    var innerSeconds: TimeInterval = 0
    var outerSeconds: TimeInterval = 0
    /// Foreground time whose display was unknown.
    var unknownSeconds: TimeInterval = 0
    /// Time between the day's first and last sample when Tyri was not frontmost or not logging.
    var notObservedSeconds: TimeInterval = 0
    var screensSeen: [FoldScreenSeen] = []

    var observedSeconds: TimeInterval { innerSeconds + outerSeconds }
    var spanSeconds: TimeInterval { observedSeconds + unknownSeconds + notObservedSeconds }
    /// Share of the day's sampled span with a known display; nil when there is no span.
    var coverage: Double? { spanSeconds > 0 ? observedSeconds / spanSeconds : nil }
}

enum FoldLogSummary {
    /// Sorts by timestamp; equal timestamps keep their original order.
    static func ordered(_ samples: [FoldSample]) -> [FoldSample] {
        samples.enumerated()
            .sorted { $0.element.timestamp == $1.element.timestamp ? $0.offset < $1.offset : $0.element.timestamp < $1.element.timestamp }
            .map(\.element)
    }

    static func dayInterval(containing date: Date, calendar: Calendar) -> DateInterval {
        let start = calendar.startOfDay(for: date)
        let end = calendar.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86_400)
        return DateInterval(start: start, end: end)
    }

    /// Summarizes the day containing `day`. Spans that cross midnight are clipped to the day,
    /// so pass samples from neighbouring days too.
    static func summarize(_ samples: [FoldSample], day: Date, calendar: Calendar = .current) -> FoldDaySummary {
        let interval = dayInterval(containing: day, calendar: calendar)
        let all = ordered(samples)
        var summary = FoldDaySummary()

        for (index, sample) in all.enumerated() {
            let inDay = interval.contains(sample.timestamp) && sample.timestamp < interval.end
            if inDay { summary.sampleCount += 1 }
            guard index + 1 < all.count else { continue }
            let next = all[index + 1]

            // Becoming active again means Tyri left without a background sample (killed, crashed
            // or relaunched), so the time before it was not observed.
            let observed = sample.startsObservedSpan && next.trigger != .appActive

            // Transitions are counted on the day the later sample falls on.
            if interval.contains(next.timestamp) && next.timestamp < interval.end,
               sample.display != .unknown, next.display != .unknown, sample.display != next.display {
                if observed {
                    summary.observedFolds += 1
                } else if next.scenePhase == .active {
                    summary.changesWhileAway += 1
                }
            }

            let start = max(sample.timestamp, interval.start)
            let end = min(next.timestamp, interval.end)
            guard end > start else { continue }
            let seconds = end.timeIntervalSince(start)
            if !observed {
                summary.notObservedSeconds += seconds
            } else {
                switch sample.display {
                case .inner: summary.innerSeconds += seconds
                case .outer: summary.outerSeconds += seconds
                case .unknown: summary.unknownSeconds += seconds
                }
            }
        }

        summary.screensSeen = screensSeen(all.filter { interval.contains($0.timestamp) && $0.timestamp < interval.end })
        return summary
    }

    static func screensSeen(_ samples: [FoldSample]) -> [FoldScreenSeen] {
        var counts: [String: (total: Int, displays: [FoldDisplay: Int])] = [:]
        for sample in samples {
            guard let screen = sample.screen else { continue }
            var entry = counts[screen.sizeKey] ?? (0, [:])
            entry.total += 1
            if sample.display != .unknown { entry.displays[sample.display, default: 0] += 1 }
            counts[screen.sizeKey] = entry
        }
        return counts.map { key, value in
            let usual = value.displays.max { a, b in a.value == b.value ? a.key.rawValue > b.key.rawValue : a.value < b.value }?.key ?? .unknown
            return FoldScreenSeen(sizeKey: key, sampleCount: value.total, usualDisplay: usual)
        }
        .sorted { $0.sampleCount == $1.sampleCount ? $0.sizeKey < $1.sizeKey : $0.sampleCount > $1.sampleCount }
    }

    /// Distinct local days that have samples, newest first.
    static func days(in samples: [FoldSample], calendar: Calendar = .current) -> [Date] {
        Array(Set(samples.map { calendar.startOfDay(for: $0.timestamp) })).sorted(by: >)
    }

    /// Drops samples older than `maxAge` and keeps at most `maxCount` of the newest.
    static func pruned(_ samples: [FoldSample], now: Date, maxAge: TimeInterval = 14 * 86_400, maxCount: Int = 20_000) -> [FoldSample] {
        let kept = ordered(samples).filter { now.timeIntervalSince($0.timestamp) <= maxAge }
        return kept.count > maxCount ? Array(kept.suffix(maxCount)) : kept
    }

    static func csv(_ samples: [FoldSample], summary: FoldDaySummary, day: Date, calendar: Calendar = .current) -> String {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        iso.timeZone = calendar.timeZone
        let dayFormatter = DateFormatter()
        dayFormatter.calendar = calendar
        dayFormatter.timeZone = calendar.timeZone
        dayFormatter.dateFormat = "yyyy-MM-dd"
        func minutes(_ s: TimeInterval) -> String { String(format: "%.1f", s / 60) }
        var lines = [
            "# Tyri fold log \(dayFormatter.string(from: day))",
            "# samples=\(summary.sampleCount) observed_folds=\(summary.observedFolds) changes_while_away=\(summary.changesWhileAway)",
            "# inner_min=\(minutes(summary.innerSeconds)) outer_min=\(minutes(summary.outerSeconds)) unknown_min=\(minutes(summary.unknownSeconds)) not_observed_min=\(minutes(summary.notObservedSeconds))",
            "timestamp,trigger,scene_phase,hinge_status,hinge_angle_deg,display,screen_w_pt,screen_h_pt,scale,native_w_px,native_h_px",
        ]
        let interval = dayInterval(containing: day, calendar: calendar)
        for s in ordered(samples) where interval.contains(s.timestamp) && s.timestamp < interval.end {
            let angle = s.hingeAngleDegrees.map { String(format: "%.0f", $0) } ?? ""
            let screen = s.screen.map { "\(fmt($0.width)),\(fmt($0.height)),\(fmt($0.scale)),\(fmt($0.nativeWidth)),\(fmt($0.nativeHeight))" } ?? ",,,,"
            lines.append("\(iso.string(from: s.timestamp)),\(s.trigger.rawValue),\(s.scenePhase.rawValue),\(s.hingeStatus.rawValue),\(angle),\(s.display.rawValue),\(screen)")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private static func fmt(_ value: Double) -> String {
        value == value.rounded() ? String(Int(value)) : String(format: "%.2f", value)
    }
}
