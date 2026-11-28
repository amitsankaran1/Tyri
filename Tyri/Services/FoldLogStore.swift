//
//  FoldLogStore.swift
//  Tyri
//
//  TSK-173 Duo fold log experiment. Off until Amit turns it on in Settings.
//  Samples live in the app container (Application Support/fold-log.jsonl), never in
//  the App Group or the block/list stores, and nothing here touches blocking state.
//  Temporary: remove with the experiment (docs/specs/2026-11-28-duo-fold-log.md).
//

import Foundation
import Combine
import SwiftUI

@MainActor
final class FoldLogStore: ObservableObject {
    static let shared = FoldLogStore()

    private enum Key {
        static let enabled = "foldLog.enabled"
        static let hingeSeen = "foldLog.hingeSeen"
    }

    /// Minimum angle change, and quiet time, before a settled angle is logged.
    static let settleDegrees = 10.0
    static let settleDelay: Duration = .seconds(1)
    /// Hinge and screen updates can arrive just after the app becomes active; wait for them.
    static let resumeDelay: Duration = .milliseconds(750)

    @Published private(set) var isEnabled: Bool
    /// True once this device has reported a hinge. Gates the Settings row.
    @Published private(set) var hingeSeen: Bool
    @Published private(set) var samples: [FoldSample] = []

    private let defaults: UserDefaults
    private let fileURL: URL?
    private let ioQueue = DispatchQueue(label: "name.amitsankaran.Block.fold-log", qos: .utility)

    private var hingeStatus: FoldHingeStatus = .unavailable
    private var hingeAngleDegrees: Double?
    private var screen: FoldScreenInfo?
    // Starts as background so nothing is logged until TyriApp reports the first active phase.
    private var phase: FoldScenePhase = .background
    private var lastLoggedAngle: Double?
    private var settleTask: Task<Void, Never>?
    private var resumeTask: Task<Void, Never>?
    private var resumePending = false

    private init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        isEnabled = defaults.bool(forKey: Key.enabled)
        hingeSeen = defaults.bool(forKey: Key.hingeSeen)
        fileURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("fold-log.jsonl")
        samples = loadAndPrune()
    }

    // MARK: Settings

    func setEnabled(_ enabled: Bool) {
        guard enabled != isEnabled else { return }
        if enabled {
            isEnabled = true
            defaults.set(true, forKey: Key.enabled)
            lastLoggedAngle = hingeAngleDegrees
            record(.logEnabled)
        } else {
            record(.logDisabled)
            isEnabled = false
            defaults.set(false, forKey: Key.enabled)
            settleTask?.cancel()
        }
    }

    func clear() {
        samples = []
        let url = fileURL
        ioQueue.async { if let url { try? FileManager.default.removeItem(at: url) } }
    }

    /// Closes the current foreground span so the summary includes time up to now.
    func noteLogOpened() { record(.logOpened) }

    // MARK: Inputs

    func scenePhaseChanged(_ newPhase: ScenePhase) {
        switch newPhase {
        case .active:
            phase = .active
            resumePending = true
            resumeTask?.cancel()
            resumeTask = Task { [weak self] in
                try? await Task.sleep(for: Self.resumeDelay)
                guard let self, !Task.isCancelled, self.phase == .active else { return }
                self.resumePending = false
                self.lastLoggedAngle = self.hingeAngleDegrees
                self.record(.appActive)
            }
        case .background:
            resumeTask?.cancel()
            settleTask?.cancel()
            let wasPending = resumePending
            resumePending = false
            phase = .background
            // A launch that never settled has no active sample to close.
            if !wasPending { record(.appBackground) }
        case .inactive:
            break
        @unknown default:
            break
        }
    }

    func hingeChanged(status: FoldHingeStatus, angleDegrees: Double?) {
        if status != .unavailable, !hingeSeen {
            hingeSeen = true
            defaults.set(true, forKey: Key.hingeSeen)
        }
        let statusChanged = status != hingeStatus
        hingeStatus = status
        hingeAngleDegrees = angleDegrees
        guard isEnabled, phase == .active, !resumePending else { return }

        if statusChanged {
            settleTask?.cancel()
            lastLoggedAngle = angleDegrees
            record(.hingeStatusChanged)
            return
        }
        settleTask?.cancel()
        settleTask = Task { [weak self] in
            try? await Task.sleep(for: Self.settleDelay)
            guard let self, !Task.isCancelled else { return }
            self.recordSettledAngleIfMoved()
        }
    }

    func screenChanged(_ info: FoldScreenInfo?) {
        let previous = screen
        screen = info
        guard isEnabled, phase == .active, !resumePending, previous != nil, let info else { return }
        // nativeBounds is fixed portrait, so rotation alone does not count as a screen change.
        if previous?.nativeWidth != info.nativeWidth || previous?.nativeHeight != info.nativeHeight {
            record(.screenChanged)
        }
    }

    private func recordSettledAngleIfMoved() {
        guard isEnabled, phase == .active, !resumePending, let angle = hingeAngleDegrees else { return }
        if let last = lastLoggedAngle, abs(angle - last) < Self.settleDegrees { return }
        lastLoggedAngle = angle
        record(.hingeSettled)
    }

    // MARK: Storage

    private func record(_ trigger: FoldTrigger) {
        guard isEnabled else { return }
        let sample = FoldSample(
            timestamp: Date(), trigger: trigger, hingeStatus: hingeStatus,
            hingeAngleDegrees: hingeAngleDegrees.map { $0.rounded() }, screen: screen, scenePhase: phase
        )
        samples.append(sample)
        guard let url = fileURL, var line = try? Self.encoder.encode(sample) else { return }
        line.append(0x0A)
        ioQueue.async { Self.append(line, to: url) }
    }

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.sortedKeys]
        return e
    }()

    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    nonisolated private static func append(_ data: Data, to url: URL) {
        let fm = FileManager.default
        for attempt in 0..<2 {
            do {
                if !fm.fileExists(atPath: url.path) {
                    try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try data.write(to: url, options: .atomic)
                } else {
                    let handle = try FileHandle(forWritingTo: url)
                    defer { try? handle.close() }
                    try handle.seekToEnd()
                    try handle.write(contentsOf: data)
                }
                return
            } catch {
                if attempt == 1 { return } // Best effort: a lost sample must never affect the app.
            }
        }
    }

    private func loadAndPrune() -> [FoldSample] {
        guard let url = fileURL, let data = try? Data(contentsOf: url) else { return [] }
        let decoded = data.split(separator: 0x0A).compactMap { try? Self.decoder.decode(FoldSample.self, from: Data($0)) }
        let kept = FoldLogSummary.pruned(decoded, now: Date())
        if kept.count != decoded.count {
            let encoded = kept.compactMap { try? Self.encoder.encode($0) }
            var out = Data()
            for line in encoded { out.append(line); out.append(0x0A) }
            ioQueue.async { try? out.write(to: url, options: .atomic) }
        }
        return kept
    }
}
