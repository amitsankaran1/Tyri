//
//  BlockStore.swift
//  Tyri
//
//  Persists `[BlockRule]` to the App Group suite. Host-only.
//  (Formerly PresetStore; blocks reference AppGroups instead of embedding apps.)
//

import Foundation
import Combine

@MainActor
class BlockStore: ObservableObject {
    static let shared = BlockStore()

    @Published private(set) var blocks: [BlockRule] = []

    @Published private(set) var loadError: String?

    private let blocksKey = SharedDefaults.Keys.blocks
    private var defaults: UserDefaults { SharedDefaults.suite }
    private var saveTask: Task<Void, Never>?

    private init() {
        load()
    }

    // MARK: - Public API

    func block(id: UUID) -> BlockRule? {
        blocks.first(where: { $0.id == id })
    }

    func blocks(ofType type: BlockType) -> [BlockRule] {
        blocks.filter { $0.type == type }
    }

    @discardableResult
    func create(name: String, type: BlockType = .schedule) -> BlockRule {
        let block = BlockRule(name: name, type: type)
        blocks.append(block)
        save()
        return block
    }

    func insert(_ item: BlockRule) {
        guard loadError == nil else { return }
        guard !blocks.contains(where: { $0.id == item.id }) else { return }
        blocks.append(item)
        flush()
    }

    func update(_ block: BlockRule) {
        guard loadError == nil else { return }
        guard let idx = blocks.firstIndex(where: { $0.id == block.id }) else { return }
        if blocks[idx].isEnabled != block.isEnabled {
            defaults.set(UUID().uuidString, forKey: SharedDefaults.Keys.manualActivation(blockID: block.id))
            defaults.removeObject(forKey: SharedDefaults.Keys.cooldownEnd(blockID: block.id))
            defaults.removeObject(forKey: SharedDefaults.Keys.cooldownActivation(blockID: block.id))
        }
        if defaults.object(forKey: SharedDefaults.Keys.usageLockEnd(blockID: block.id)) != nil {
            defaults.set(block.isEnabled, forKey: "usageLockManual.\(block.id)")
        }
        blocks[idx] = block
        save()
    }

    func delete(id: UUID) {
        guard loadError == nil else { return }
        blocks.removeAll(where: { $0.id == id })
        save()
        defaults.removeObject(forKey: SharedDefaults.Keys.running(blockID: id))
        defaults.removeObject(forKey: SharedDefaults.Keys.scheduleWindowStart(blockID: id))
        defaults.removeObject(forKey: SharedDefaults.Keys.scheduleReleasedUntil(blockID: id))
        defaults.removeObject(forKey: SharedDefaults.Keys.scheduleSuppressedUntil(blockID: id))
        defaults.removeObject(forKey: SharedDefaults.Keys.scheduleReleaseReason(blockID: id))
        defaults.removeObject(forKey: SharedDefaults.Keys.locationError(blockID: id))
        defaults.removeObject(forKey: SharedDefaults.Keys.cooldownEnd(blockID: id))
        defaults.removeObject(forKey: SharedDefaults.Keys.usageLockEnd(blockID: id))
        defaults.removeObject(forKey: SharedDefaults.Keys.usageError(blockID: id))
        defaults.removeObject(forKey: SharedDefaults.Keys.usageLockError(blockID: id))
        defaults.removeObject(forKey: SharedDefaults.Keys.usageGeneration(blockID: id))
        defaults.removeObject(forKey: UsageProgress.key(id))
        defaults.removeObject(forKey: SharedDefaults.Keys.shieldError(blockID: id))
        for event in EnforcementDiagnostics.events {
            defaults.removeObject(forKey: EnforcementDiagnostics.key(event, id))
        }
    }

    func setEnabled(id: UUID, enabled: Bool) {
        guard loadError == nil else { return }
        guard var b = block(id: id) else { return }
        b.isEnabled = enabled
        update(b)
    }

    /// Old saves recorded the flag without a start date. Bound those activations
    /// to the next window end on the first recovery that can read their schedule.
    func boundLegacyManualSchedules(at now: Date) {
        guard loadError == nil else { return }
        var updated = blocks
        for index in updated.indices {
            let block = updated[index]
            guard block.type == .schedule, block.isEnabled(at: now), block.manualScheduleEnd == nil,
                  let end = block.schedule?.nextWindowEnd(at: now) else { continue }
            updated[index].startManualSchedule(until: end)
        }
        guard updated != blocks else { return }
        blocks = updated
        flush()
    }

    /// Replace the whole set (used by migration). Persists synchronously.
    func replaceAll(_ newBlocks: [BlockRule]) {
        guard loadError == nil else { return }
        blocks = newBlocks
        flush()
    }

    // MARK: - Persistence

    private func save() {
        saveTask?.cancel()
        saveTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 300_000_000) // 0.3s debounce
            if !Task.isCancelled { self.persistNow() }
        }
    }

    /// Cancel pending debounced save and flush to disk synchronously, so the
    /// extension and other cross-process readers see fresh state immediately.
    func flush() {
        saveTask?.cancel()
        persistNow()
    }

    func reload() { load() }

    private func persistNow() {
        guard loadError == nil else { return }
        do {
            let data = try JSONEncoder().encode(blocks)
            defaults.set(data, forKey: blocksKey)
        } catch {
            print("❌ Failed to encode blocks: \(error)")
        }
    }

    private func load() {
        guard let data = defaults.data(forKey: blocksKey) else { blocks = []; loadError = nil; return }
        do {
            blocks = try JSONDecoder().decode([BlockRule].self, from: data)
            loadError = nil
        } catch {
            print("❌ Failed to decode blocks: \(error)")
            loadError = "Saved blocks could not be read. Your original data has been kept. Open Settings for diagnostics or Emergency Access. Update Tyri if this data came from a newer version."
        }
    }
}
