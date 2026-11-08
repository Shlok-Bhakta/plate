// The pure half of sync: the local copy of every synced table, last-writer-wins merging, and the
// persisted outbox. No networking or UI here, so the logic tests can cover it on the Mac.
import Foundation

/// Last writer wins by `updated_at`; ties go to the incoming row (the server applies ties too).
enum LWW {
    static func incomingWins(incoming: Int, local: Int?) -> Bool {
        guard let local else { return true }
        return incoming >= local
    }
}

struct MergeResult: Sendable {
    var changedDays: Set<String> = []
    /// Live entries that weren't in the cache before (agent rows animate in).
    var arrivedEntryIDs: Set<String> = []
    var foodsChanged = false
    var goalsChanged = false
    var healthChanged = false
    var isEmpty: Bool { changedDays.isEmpty && !foodsChanged && !goalsChanged && !healthChanged }
}

/// Every synced row, tombstones included (so a stale copy can't resurrect a deleted row).
struct LocalDatabase: Codable, Sendable {
    var version = 0
    var foods: [String: Food] = [:]
    var entries: [String: Entry] = [:]
    var goals: Goals?
    var healthDays: [String: HealthDay] = [:]

    init() {}

    // Stored as arrays so the file reads like the sync payload.
    private enum CodingKeys: String, CodingKey { case version, foods, entries, goals, healthDays = "health_days" }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = (try? c.decode(Int.self, forKey: .version)) ?? 0
        let f = (try? c.decode([Food].self, forKey: .foods)) ?? []
        foods = Dictionary(f.compactMap { food in food.id.map { ($0, food) } }, uniquingKeysWith: { a, b in a.updatedAt >= b.updatedAt ? a : b })
        let e = (try? c.decode([Entry].self, forKey: .entries)) ?? []
        entries = Dictionary(e.map { ($0.id, $0) }, uniquingKeysWith: { a, b in a.updatedAt >= b.updatedAt ? a : b })
        goals = try? c.decodeIfPresent(Goals.self, forKey: .goals)
        let h = (try? c.decode([HealthDay].self, forKey: .healthDays)) ?? []
        healthDays = Dictionary(h.map { ($0.id, $0) }, uniquingKeysWith: { a, b in a.updatedAt >= b.updatedAt ? a : b })
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(version, forKey: .version)
        try c.encode(Array(foods.values), forKey: .foods)
        try c.encode(Array(entries.values), forKey: .entries)
        try c.encodeIfPresent(goals, forKey: .goals)
        try c.encode(Array(healthDays.values), forKey: .healthDays)
    }

    /// Applies a sync payload with last-writer-wins per row, and advances `version`.
    @discardableResult
    mutating func merge(_ payload: SyncPayload) -> MergeResult {
        var result = MergeResult()
        for food in payload.foods {
            guard let id = food.id else { continue }
            if LWW.incomingWins(incoming: food.updatedAt, local: foods[id]?.updatedAt) {
                if foods[id] != food { foods[id] = food; result.foodsChanged = true }
            }
        }
        for entry in payload.entries {
            let local = entries[entry.id]
            guard LWW.incomingWins(incoming: entry.updatedAt, local: local?.updatedAt) else { continue }
            if local == entry { continue }
            if let local, !local.day.isEmpty { result.changedDays.insert(local.day) }
            if !entry.day.isEmpty { result.changedDays.insert(entry.day) }
            if !entry.deleted && (local == nil || local!.deleted) { result.arrivedEntryIDs.insert(entry.id) }
            // A sparse tombstone keeps the fields we knew, so the row can still be shown in undo.
            if entry.deleted, var known = local {
                known.deleted = true
                known.updatedAt = entry.updatedAt
                known.version = entry.version
                entries[entry.id] = known
            } else {
                entries[entry.id] = entry
            }
        }
        for g in payload.goals where g.id == "current" {
            if LWW.incomingWins(incoming: g.updatedAt, local: goals?.updatedAt), goals != g {
                goals = g
                result.goalsChanged = true
            }
        }
        for h in payload.healthDays {
            if LWW.incomingWins(incoming: h.updatedAt, local: healthDays[h.id]?.updatedAt), healthDays[h.id] != h {
                healthDays[h.id] = h
                result.healthChanged = true
            }
        }
        version = max(version, payload.version)
        return result
    }

    /// Applies a local write (optimistic). Returns the days it touched.
    @discardableResult
    mutating func put(_ entry: Entry) -> Set<String> {
        var days: Set<String> = [entry.day]
        if let old = entries[entry.id] { days.insert(old.day) }
        entries[entry.id] = entry
        return days
    }

    mutating func put(_ food: Food) {
        guard let id = food.id else { return }
        foods[id] = food
    }

    var liveEntries: [Entry] { entries.values.filter { !$0.deleted } }
    var liveFoods: [Food] { foods.values.filter { !$0.deleted } }
}

// MARK: - Outbox

struct OutboxItem: Codable, Hashable, Sendable, Identifiable {
    var id: UUID
    var mutation: Mutation
    var createdAt: Int
}

/// Mutations waiting for `POST /v1/mutations`, persisted so nothing is lost if the app is killed.
struct Outbox: Codable, Sendable {
    var items: [OutboxItem] = []

    init() {}

    var isEmpty: Bool { items.isEmpty }
    var count: Int { items.count }

    /// Adds a mutation. An older queued write to the same row is dropped (each mutation carries the
    /// whole row), unless it's in flight, in which case both are kept so the newer one still goes out.
    mutating func enqueue(_ mutation: Mutation, protecting inFlight: Set<UUID> = []) {
        let key = mutation.key
        items.removeAll { $0.mutation.key == key && !inFlight.contains($0.id) }
        items.append(OutboxItem(id: UUID(), mutation: mutation, createdAt: nowMs()))
    }

    func batch(max: Int = 100) -> [OutboxItem] { Array(items.prefix(max)) }

    mutating func remove(_ ids: Set<UUID>) { items.removeAll { ids.contains($0.id) } }

    static func load(from url: URL) -> Outbox {
        guard let data = try? Data(contentsOf: url),
              let outbox = try? JSONDecoder().decode(Outbox.self, from: data) else { return Outbox() }
        return outbox
    }

    func save(to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
    }
}

/// Retry delays for flushes and the long-poll: 1, 2, 4 … seconds, capped.
struct Backoff: Sendable {
    var failures = 0
    var cap: Double = 60
    mutating func next() -> Double {
        failures += 1
        return min(cap, pow(2, Double(failures - 1)))
    }
    mutating func reset() { failures = 0 }
}
