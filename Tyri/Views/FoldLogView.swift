//
//  FoldLogView.swift
//  Tyri
//
//  TSK-173 Duo fold log experiment: Settings section and review screen.
//  Temporary: remove with the experiment (docs/specs/2026-11-28-duo-fold-log.md).
//

import SwiftUI

/// Shown in Settings only on devices that have reported a hinge, or once the log has data.
struct FoldLogSettingsSection: View {
    @ObservedObject var store = FoldLogStore.shared

    var body: some View {
        if store.hingeSeen || store.isEnabled || !store.samples.isEmpty {
            Section {
                Toggle("Log fold state", isOn: Binding(get: { store.isEnabled }, set: { store.setEnabled($0) }))
                    .accessibilityIdentifier("fold-log-toggle")
                NavigationLink("Fold log") { FoldLogView() }
                    .accessibilityIdentifier("fold-log-link")
            } header: {
                Text("Fold log (experiment)")
            } footer: {
                Text("Records whether iPhone Duo is folded while Tyri is open and each time you open or leave Tyri. Stays on this iPhone. Does not affect blocking.")
            }
        }
    }
}

struct FoldLogView: View {
    @ObservedObject private var store = FoldLogStore.shared
    @State private var selectedDay = Calendar.current.startOfDay(for: Date())
    @State private var exportURL: URL?
    @State private var confirmClear = false

    private var days: [Date] {
        let today = Calendar.current.startOfDay(for: Date())
        let logged = FoldLogSummary.days(in: store.samples)
        return logged.contains(today) ? logged : [today] + logged
    }

    private var summary: FoldDaySummary { FoldLogSummary.summarize(store.samples, day: selectedDay) }

    private var daySamples: [FoldSample] {
        let interval = FoldLogSummary.dayInterval(containing: selectedDay, calendar: .current)
        return FoldLogSummary.ordered(store.samples)
            .filter { $0.timestamp >= interval.start && $0.timestamp < interval.end }
            .reversed()
    }

    var body: some View {
        let summary = summary
        Form {
            Section {
                Toggle("Log fold state", isOn: Binding(get: { store.isEnabled }, set: { store.setEnabled($0) }))
                    .accessibilityIdentifier("fold-log-review-toggle")
                if days.count > 1 {
                    Picker("Day", selection: $selectedDay) {
                        ForEach(days, id: \.self) { day in
                            Text(day, format: .dateTime.weekday(.abbreviated).month().day()).tag(day)
                        }
                    }
                }
            } footer: {
                Text("Time is counted only while Tyri is open. Time in other apps or with the screen off shows as not observed.")
            }

            Section("Summary") {
                LabeledContent("Folds seen in Tyri", value: "\(summary.observedFolds)")
                LabeledContent("Changed while away", value: "\(summary.changesWhileAway)")
                LabeledContent("Inner display", value: duration(summary.innerSeconds))
                LabeledContent("Outer display", value: duration(summary.outerSeconds))
                if summary.unknownSeconds > 0 {
                    LabeledContent("Unknown display", value: duration(summary.unknownSeconds))
                }
                LabeledContent("Not observed", value: duration(summary.notObservedSeconds))
                LabeledContent("Coverage", value: summary.coverage.map { $0.formatted(.percent.precision(.fractionLength(0))) } ?? "—")
                LabeledContent("Samples", value: "\(summary.sampleCount)")
            }
            .accessibilityIdentifier("fold-log-summary")

            if !summary.screensSeen.isEmpty {
                Section {
                    ForEach(summary.screensSeen, id: \.sizeKey) { seen in
                        LabeledContent(seen.sizeKey, value: "\(seen.sampleCount) · usually \(seen.usualDisplay.rawValue)")
                    }
                } header: { Text("Screens seen") } footer: {
                    Text("Apple does not name the inner and outer displays. Closed hinge means outer.")
                }
            }

            Section {
                if let exportURL {
                    ShareLink("Export day as CSV", item: exportURL)
                }
                Button("Clear log", role: .destructive) { confirmClear = true }
                    .disabled(store.samples.isEmpty)
            }

            Section("Samples") {
                if daySamples.isEmpty {
                    Text("No samples for this day.").foregroundStyle(.secondary)
                }
                ForEach(Array(daySamples.prefix(500).enumerated()), id: \.offset) { _, sample in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(sample.timestamp, format: .dateTime.hour().minute().second())
                            Spacer()
                            Text(sample.display.rawValue).foregroundStyle(.secondary)
                        }
                        Text(detail(sample))
                            .font(.caption.monospaced()).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .navigationTitle("Fold log")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            store.noteLogOpened()
            writeExport()
        }
        .onChange(of: selectedDay) { _ in writeExport() }
        .onChange(of: store.samples.count) { _ in writeExport() }
        .confirmationDialog("Clear the fold log?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Clear log", role: .destructive) { store.clear() }
        } message: {
            Text("Deletes every recorded sample on this iPhone.")
        }
    }

    private func detail(_ s: FoldSample) -> String {
        var parts = [s.trigger.rawValue, s.hingeStatus.rawValue]
        if let angle = s.hingeAngleDegrees { parts.append("\(Int(angle))°") }
        if let screen = s.screen { parts.append("\(Int(screen.width))×\(Int(screen.height)) pt") }
        if s.scenePhase != .active { parts.append(s.scenePhase.rawValue) }
        return parts.joined(separator: " · ")
    }

    private func duration(_ seconds: TimeInterval) -> String {
        let minutes = Int((seconds / 60).rounded())
        return minutes >= 60 ? "\(minutes / 60) h \(minutes % 60) min" : "\(minutes) min"
    }

    private func writeExport() {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("tyri-fold-log-\(formatter.string(from: selectedDay)).csv")
        let csv = FoldLogSummary.csv(store.samples, summary: summary, day: selectedDay)
        do {
            try csv.write(to: url, atomically: true, encoding: .utf8)
            exportURL = url
        } catch {
            exportURL = nil
        }
    }
}
