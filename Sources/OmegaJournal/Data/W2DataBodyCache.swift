import Foundation

// MARK: - Bounded decrypted-body cache

/// Decrypted bodies by entry id (see `DatabaseManager.resolveBodies`), capped
/// by a byte budget and evicted least-recently-used first. The cache used to
/// keep plaintext AND ciphertext for every entry for the whole session; now a
/// very large journal holds at most `byteBudget` bytes of it, and evicted rows
/// are simply decrypted again on their next read. Same answers, bounded memory.
/// Main actor only (like the connection it caches for).
final class W2DataBodyCache {
    /// Generous for typical journals (thousands of entries fit), bounded for huge ones.
    static let defaultByteBudget = 64 * 1024 * 1024
    /// Per-entry bookkeeping estimate on top of the text and ciphertext bytes.
    static let entryOverhead = 96

    private struct Slot {
        let value: CachedBody
        let cost: Int
        var lastUse: UInt64
    }

    private var slots: [String: Slot] = [:]
    private var clock: UInt64 = 0
    private(set) var totalCost = 0
    /// Evictions since creation (tests, diagnostics).
    private(set) var evictions = 0

    /// Bytes the cache may hold; lowering it trims at once.
    var byteBudget: Int {
        didSet { trimIfNeeded() }
    }

    init(byteBudget: Int = W2DataBodyCache.defaultByteBudget) {
        self.byteBudget = byteBudget
    }

    static func cost(of body: CachedBody) -> Int {
        body.sealed.count + body.body.utf8.count + entryOverhead
    }

    /// Reading a body marks it recently used.
    subscript(id: String) -> CachedBody? {
        get {
            guard slots[id] != nil else { return nil }
            clock += 1
            slots[id]?.lastUse = clock
            return slots[id]?.value
        }
        set {
            if let old = slots.removeValue(forKey: id) { totalCost -= old.cost }
            guard let newValue else { return }
            clock += 1
            let cost = Self.cost(of: newValue)
            slots[id] = Slot(value: newValue, cost: cost, lastUse: clock)
            totalCost += cost
            trimIfNeeded()
        }
    }

    var isEmpty: Bool { slots.isEmpty }
    var count: Int { slots.count }
    func contains(_ id: String) -> Bool { slots[id] != nil }

    func removeAll() {
        slots.removeAll()
        totalCost = 0
    }

    /// Over budget: drop least-recently-used bodies down to 80% of it, so a
    /// steady stream of inserts doesn't sort on every one.
    private func trimIfNeeded() {
        guard totalCost > byteBudget else { return }
        let target = byteBudget / 5 * 4
        for (id, slot) in slots.sorted(by: { $0.value.lastUse < $1.value.lastUse }) {
            guard totalCost > target else { break }
            slots[id] = nil
            totalCost -= slot.cost
            evictions += 1
        }
    }
}
