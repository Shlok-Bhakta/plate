// The app's single source of truth: an offline-first cache of every synced table, a persisted outbox
// with optimistic writes, a flush with backoff, and a foreground long-poll on /v1/sync.
//
// Views read derived, per-day data (`summary(for:)`), never the raw tables, so a change to one day
// recomputes only that day.
import Foundation
import Observation

enum ConnectionState: Equatable, Sendable {
    /// Long-poll healthy, nothing pending.
    case synced
    /// Reachable, with writes waiting or the first sync in progress.
    case syncing(pending: Int)
    case offline(pending: Int)
    case authFailed
    /// `-PlateDemo YES`: no networking.
    case demo

    /// DESIGN 4.11: no indicator at all when healthy.
    var isHealthy: Bool { self == .synced || self == .demo }
}

/// A one-tap logging suggestion: a food at its default serving, or a past entry at its last-used serving.
struct Pick: Identifiable, Hashable, Sendable {
    enum Kind: Hashable, Sendable { case food(Food), entry(Entry) }
    var kind: Kind
    var id: String {
        switch kind {
        case .food(let f): "f:" + f.listID
        case .entry(let e): "e:" + (e.foodID ?? e.name.lowercased())
        }
    }
    var name: String {
        switch kind { case .food(let f): f.name; case .entry(let e): e.name }
    }
    var kcal: Double? {
        switch kind { case .food(let f): f.kcal; case .entry(let e): e.kcal }
    }
    var foodID: String? {
        switch kind { case .food(let f): f.id; case .entry(let e): e.foodID }
    }
}

@Observable
@MainActor
final class Store {
    // MARK: Observed state

    /// Per-day derived data. Only changed days are recomputed.
    private(set) var summaries: [String: DaySummary] = [:]
    /// Live foods by id.
    private(set) var foods: [String: Food] = [:]
    private(set) var goals: Goals?
    private(set) var healthDays: [String: HealthDay] = [:]
    private(set) var version = 0
    /// Live foods in display order (favorites, then most used, then name).
    private(set) var foodList: [Food] = []
    /// Distinct recent entries (by food or name), newest first; templates for one-tap re-logging.
    private(set) var recentEntries: [Entry] = []

    private(set) var pendingCount = 0
    private(set) var isOnline = true
    private(set) var authFailed = false
    private(set) var lastSyncAt: Date?
    private(set) var isLive = false
    /// True once anything has come from the cache or the server, so Today can drop its placeholder.
    private(set) var hasData = false
    /// Entries that arrived from the server while open, with arrival time (rows highlight briefly).
    private(set) var arrivals: [String: Date] = [:]
    /// Bumped when protein first crosses its goal today; the hero runs its sweep.
    private(set) var proteinCelebration = 0

    let isDemo: Bool
    let api: APIClient?

    // MARK: Internal state

    @ObservationIgnored private var db = LocalDatabase()
    @ObservationIgnored private var outbox = Outbox()
    @ObservationIgnored private var entriesByDay: [String: [String]] = [:]
    @ObservationIgnored private var usage: [String: (count: Int, meals: [Meal: Int], last: Entry)] = [:]
    @ObservationIgnored private var inFlight: Set<UUID> = []
    @ObservationIgnored private var flushing = false
    @ObservationIgnored private var flushBackoff = Backoff()
    @ObservationIgnored private var retryTask: Task<Void, Never>?
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private let directory: URL
    @ObservationIgnored private var cacheURL: URL { directory.appending(path: "cache.json") }
    @ObservationIgnored private var outboxURL: URL { directory.appending(path: "outbox.json") }

    static let shared = Store()

    init(demo: Bool = UserDefaults.standard.bool(forKey: "PlateDemo")) {
        isDemo = demo
        directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "Plate", directoryHint: .isDirectory)
        if demo {
            api = nil
            db = DemoData.database()
            hasData = true
        } else {
            api = APIClient(baseURL: Secrets.serverURL, token: Secrets.token)
            if let data = try? Data(contentsOf: directory.appending(path: "cache.json")),
               let cached = try? JSONDecoder().decode(LocalDatabase.self, from: data) {
                db = cached
                hasData = true
            }
            outbox = Outbox.load(from: directory.appending(path: "outbox.json"))
        }
        rebuildAll()
    }

    // MARK: - Reading

    /// Screenshot and debug override (`-PlateConnection offline|syncing|auth`).
    var debugConnection: ConnectionState?

    var connection: ConnectionState {
        if let debugConnection { return debugConnection }
        if isDemo { return .demo }
        if authFailed { return .authFailed }
        if !isOnline { return .offline(pending: pendingCount) }
        if pendingCount > 0 || !isLive || lastSyncAt == nil { return .syncing(pending: pendingCount) }
        return .synced
    }

    var serverLabel: String { api?.hostLabel ?? "Demo data" }

    func summary(for day: String) -> DaySummary { summaries[day] ?? DaySummary(day: day, entries: []) }

    func entry(id: String) -> Entry? { db.entries[id].flatMap { $0.deleted ? nil : $0 } }
    func food(id: String?) -> Food? { id.flatMap { foods[$0] } }
    func healthDay(_ day: String) -> HealthDay? { healthDays[day] }

    var favorites: [Food] { foodList.filter(\.favorite) }
    var recipes: [Food] { foodList.filter { $0.kind == .recipe } }
    var myFoods: [Food] { foodList.filter { $0.kind != .recipe } }
    var hasHealth: Bool { !healthDays.isEmpty }

    /// Days that have any food entries, newest first.
    var loggedDays: [String] { summaries.values.filter { !$0.isEmpty }.map(\.day).sorted(by: >) }
    var hasAnyHistory: Bool { !recentEntries.isEmpty }

    /// The latest known weight and its day.
    var latestWeight: (day: String, kg: Double)? {
        healthDays.values.compactMap { h in h.weightKg.map { (h.day, $0) } }.max { $0.0 < $1.0 }
    }

    /// kg per week from the trend line over the last 14 days.
    var weeklyWeightRate: Double? {
        let cutoff = Days.add(-60, to: Days.today)
        return NutritionMath.weeklyWeightRate(healthDays.values.compactMap { h in
            h.day >= cutoff ? h.weightKg.map { (day: h.day, kg: $0) } : nil
        })
    }

    /// Most-logged entries for a meal (weighted toward that meal), as templates, excluding `excluding`.
    func frequent(meal: Meal, limit: Int = 5, excluding: Set<String> = []) -> [Entry] {
        var scored: [(score: Double, entry: Entry)] = []
        for (key, item) in usage where !excluding.contains(key) && item.count >= 2 {
            let atMeal = Double(item.meals[meal] ?? 0)
            let score = atMeal * 3 + Double(item.count)
            if atMeal > 0 && score > 3 { scored.append((score, item.last)) }
        }
        scored.sort { a, b in a.score != b.score ? a.score > b.score : a.entry.name < b.entry.name }
        return scored.prefix(limit).map(\.entry)
    }

    /// The meal on the day before `day` (for "Copy yesterday's lunch").
    func previousMeal(_ meal: Meal, before day: String) -> [Entry] {
        summary(for: Days.add(-1, to: day)).entries(meal)
    }

    func usageKey(_ e: Entry) -> String { e.foodID ?? "n:" + e.name.lowercased() }

    /// How often a food was logged in the last 90 days and when last (Library's "12× · Tue" hint).
    func usage(of foodID: String?) -> (count: Int, lastDay: String)? {
        guard let foodID, let u = usage[foodID] else { return nil }
        return (u.count, u.last.day)
    }

    /// Recipes that use a food as an ingredient.
    func recipes(using foodID: String) -> [Food] {
        recipes.filter { $0.components.contains { $0.foodID == foodID } }
    }

    /// Own foods matching a query, instantly (favorites and frequently logged first).
    func searchLocal(_ query: String, limit: Int = 20) -> [Food] {
        let tokens = query.lowercased().split(separator: " ").map(String.init).filter { !$0.isEmpty }
        guard !tokens.isEmpty else { return [] }
        return foodList.filter { f in
            let hay = (f.name + " " + (f.brand ?? "")).lowercased()
            return tokens.allSatisfy { hay.contains($0) }
        }.prefix(limit).map { $0 }
    }

    // MARK: - Writing (optimistic)

    /// Saves an unsaved search result (id nil) as a food, reusing an existing one with the same source_ref.
    func materialize(_ food: Food) -> Food {
        if let id = food.id, foods[id] != nil { return foods[id]! }
        if let ref = food.sourceRef, let existing = foodList.first(where: { $0.sourceRef == ref }) { return existing }
        var f = food
        if f.id == nil { f.id = UUID().uuidString.lowercased() }
        let now = nowMs()
        if f.createdAt == 0 { f.createdAt = now }
        f.updatedAt = now
        if f.source == nil { f.source = "custom" }
        save(food: f)
        return f
    }

    @discardableResult
    func log(_ food: Food, servings: Double, meal: Meal, day: String, source: String = "app") -> Entry {
        let saved = materialize(food)
        let entry = saved.entry(servings: servings, meal: meal, day: day, source: source)
        write([entry])
        return entry
    }

    /// Re-logs an entry's snapshot (a Recent or Frequent chip, "Again", copy yesterday).
    @discardableResult
    func logAgain(_ entries: [Entry], meal: Meal? = nil, day: String) -> [Entry] {
        let copies = entries.map { $0.duplicated(day: day, meal: meal ?? $0.meal) }
        write(copies)
        return copies
    }

    @discardableResult
    func logQuick(name: String, nutrients: NutrientMap, meal: Meal, day: String) -> Entry {
        let e = Entry(day: day, meal: meal, loggedAt: Days.loggedAt(day: day, meal: meal), name: name,
                      nutrients: nutrients, source: "app")
        write([e])
        return e
    }

    @discardableResult
    func addWater(ml: Double, day: String) -> Entry {
        var e = Entry(day: day, meal: Days.meal(), loggedAt: Days.loggedAt(day: day, meal: Days.meal()), name: "Water",
                      servings: ml, servingLabel: "ml", nutrients: ["water": ml], source: "app")
        e.meal = day == Days.today ? Days.meal() : .snack
        write([e])
        return e
    }

    /// Saves an edited entry (live edits from Entry edit).
    func update(_ entry: Entry) {
        var e = entry
        e.updatedAt = max(nowMs(), (db.entries[entry.id]?.updatedAt ?? 0) + 1)
        write([e], stamp: false)
    }

    func delete(_ ids: [String]) {
        let now = nowMs()
        var touched: Set<String> = []
        for id in ids {
            guard var e = db.entries[id], !e.deleted else { continue }
            e.deleted = true
            e.updatedAt = max(now, e.updatedAt + 1)
            touched.formUnion(db.put(e))
            enqueue(.delete(.entries, id: id, at: e.updatedAt))
        }
        refresh(days: touched)
        afterWrite()
    }

    /// Undo of a delete: the same rows come back with a newer timestamp.
    func restore(_ entries: [Entry]) {
        var copies = entries
        for i in copies.indices { copies[i].deleted = false }
        write(copies)
    }

    func save(food: Food) {
        guard food.id != nil else { return }
        var f = food
        f.updatedAt = max(nowMs(), (foods[f.id!]?.updatedAt ?? 0) + 1)
        db.put(f)
        enqueue(.upsert(.foods, f))
        rebuildFoods()
        afterWrite()
    }

    @discardableResult
    func setFavorite(_ food: Food, _ favorite: Bool) -> Food {
        var f = materialize(food)
        f.favorite = favorite
        save(food: f)
        return foods[f.id ?? ""] ?? f
    }

    func deleteFood(id: String) {
        guard var f = db.foods[id] else { return }
        f.deleted = true
        f.updatedAt = max(nowMs(), f.updatedAt + 1)
        db.put(f)
        enqueue(.delete(.foods, id: id, at: f.updatedAt))
        rebuildFoods()
        afterWrite()
    }

    /// For Settings (wave 2): change mode, plan or overrides; the server recomputes targets.
    func updateGoals(_ change: (inout Goals) -> Void) {
        var g = goals ?? Goals()
        change(&g)
        g.updatedAt = max(nowMs(), (goals?.updatedAt ?? 0) + 1)
        db.goals = g
        goals = g
        enqueue(.upsert(.goals, g))
        afterWrite()
    }

    private func write(_ entries: [Entry], stamp: Bool = true) {
        guard !entries.isEmpty else { return }
        let proteinBefore = summary(for: Days.today).totals["protein"] ?? 0
        var touched: Set<String> = []
        for var e in entries {
            if stamp { e.updatedAt = max(nowMs(), (db.entries[e.id]?.updatedAt ?? 0) + 1) }
            touched.formUnion(db.put(e))
            enqueue(.upsert(.entries, e))
        }
        refresh(days: touched)
        checkProtein(before: proteinBefore)
        afterWrite()
    }

    private func enqueue(_ m: Mutation) {
        guard !isDemo else { return }
        outbox.enqueue(m, protecting: inFlight)
        persistOutbox()
    }

    private func afterWrite() {
        scheduleSave()
        Task { await flush() }
    }

    /// True once per day, the first time protein reaches its goal.
    private(set) var proteinGoalJustHit = false
    private func checkProtein(before: Double) {
        proteinGoalJustHit = false
        guard let target = goals?.target("protein") else { return }
        let after = summary(for: Days.today).totals["protein"] ?? 0
        let key = "proteinCelebratedDay"
        guard before < target, after >= target, UserDefaults.standard.string(forKey: key) != Days.today else { return }
        UserDefaults.standard.set(Days.today, forKey: key)
        proteinGoalJustHit = true
        proteinCelebration += 1
    }

    /// Consecutive days with protein at or above goal, ending today or yesterday.
    var proteinStreak: Int {
        guard let target = goals?.target("protein") else { return 0 }
        var day = Days.today
        if (summary(for: day).totals["protein"] ?? 0) < target { day = Days.add(-1, to: day) }
        var n = 0
        while (summary(for: day).totals["protein"] ?? 0) >= target { n += 1; day = Days.add(-1, to: day) }
        return n
    }

    // MARK: - Network

    /// Called on scenePhase changes: long-poll only while in the foreground.
    func setActive(_ active: Bool) {
        if active {
            startLive()
            Task { await flush() }
        } else {
            stopLive()
            saveNow()
        }
    }

    private func startLive() {
        guard let api, pollTask == nil else { return }
        pollTask = Task { [weak self] in await self?.pollLoop(api) }
    }

    private func stopLive() {
        pollTask?.cancel()
        pollTask = nil
        isLive = false
    }

    private func pollLoop(_ api: APIClient) async {
        var backoff = Backoff(cap: 30)
        var first = true
        while !Task.isCancelled {
            do {
                let payload = try await api.sync(since: version, wait: first ? 0 : 25)
                if Task.isCancelled { break }
                apply(payload)
                first = false
                backoff.reset()
                isOnline = true
                authFailed = false
                isLive = true
                lastSyncAt = Date()
                if !outbox.isEmpty { await flush() }
            } catch is CancellationError {
                break
            } catch APIError.unauthorized {
                authFailed = true
                isLive = false
                try? await Task.sleep(for: .seconds(30))
            } catch {
                isOnline = false
                isLive = false
                try? await Task.sleep(for: .seconds(backoff.next()))
            }
        }
    }

    /// Pull to refresh: one immediate sync plus a flush.
    func syncNow() async {
        guard let api else {
            try? await Task.sleep(for: .milliseconds(400))
            return
        }
        await flush()
        do {
            let payload = try await api.sync(since: version, wait: 0)
            apply(payload)
            isOnline = true
            authFailed = false
            lastSyncAt = Date()
        } catch APIError.unauthorized {
            authFailed = true
        } catch {
            isOnline = false
        }
    }

    func flush() async {
        guard let api, !flushing, !outbox.isEmpty else { return }
        flushing = true
        defer { flushing = false }
        while !outbox.isEmpty {
            let batch = outbox.batch(max: 100)
            let ids = Set(batch.map(\.id))
            inFlight = ids
            do {
                let result = try await api.mutations(batch.map(\.mutation))
                inFlight = []
                outbox.remove(ids)
                persistOutbox()
                flushBackoff.reset()
                isOnline = true
                authFailed = false
                _ = result
            } catch APIError.unauthorized {
                inFlight = []
                authFailed = true
                scheduleRetry()
                return
            } catch let error as APIError where error.isPermanent {
                // A row the server will never accept would block the queue forever; drop it.
                inFlight = []
                outbox.remove(ids)
                persistOutbox()
                print("Plate: dropped \(ids.count) mutations: \(error)")
            } catch {
                inFlight = []
                isOnline = false
                scheduleRetry()
                return
            }
        }
    }

    private func scheduleRetry() {
        retryTask?.cancel()
        let delay = flushBackoff.next()
        retryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            await self?.flush()
        }
    }

    func search(_ query: String) async throws -> [Food] {
        guard let api else {
            try await Task.sleep(for: .milliseconds(350))
            let q = query.lowercased()
            return DemoData.catalog.filter { $0.name.lowercased().contains(q) || ($0.brand ?? "").lowercased().contains(q) }
        }
        return try await api.search(query)
    }

    /// Own foods first (works offline), then the server (OFF cache, then Open Food Facts).
    func lookup(barcode: String) async throws -> Food? {
        if let own = foodList.first(where: { $0.barcode == barcode }) { return own }
        guard let api else {
            try await Task.sleep(for: .milliseconds(600))
            return nil
        }
        let found = try await api.barcode(barcode)
        if let f = found, let id = f.id {
            db.put(f)
            foods[id] = f
            rebuildFoods()
        }
        return found
    }

    func serverSuggestions(meal: Meal, day: String) async -> Suggestions? {
        guard let api else { return nil }
        return try? await api.suggest(meal: meal, day: day)
    }

    // MARK: - Merging and indexes

    private func apply(_ payload: SyncPayload) {
        let wasEmpty = db.version == 0
        let result = db.merge(payload)
        version = db.version
        hasData = true
        if !result.changedDays.isEmpty { refresh(days: result.changedDays) }
        if result.foodsChanged { rebuildFoods() }
        if result.goalsChanged { goals = db.goals }
        if result.healthChanged { healthDays = db.healthDays.filter { !$0.value.deleted } }
        if !wasEmpty && !result.arrivedEntryIDs.isEmpty {
            let now = Date()
            for id in result.arrivedEntryIDs { arrivals[id] = now }
            arrivals = arrivals.filter { now.timeIntervalSince($0.value) < 5 }
        }
        if !result.isEmpty { scheduleSave() }
    }

    /// `-PlateState loading`: show the first-launch placeholder.
    func debugHideData() { hasData = false }

    func isFreshArrival(_ id: String) -> Bool {
        arrivals[id].map { Date().timeIntervalSince($0) < 3 } ?? false
    }

    private func rebuildAll() {
        entriesByDay = [:]
        for e in db.entries.values { entriesByDay[e.day, default: []].append(e.id) }
        var s: [String: DaySummary] = [:]
        for (day, ids) in entriesByDay { s[day] = DaySummary(day: day, entries: ids.compactMap { db.entries[$0] }) }
        summaries = s
        goals = db.goals
        healthDays = db.healthDays.filter { !$0.value.deleted }
        version = db.version
        pendingCount = outbox.count
        rebuildUsage()
        rebuildFoods()
    }

    private func refresh(days: Set<String>) {
        for day in days { entriesByDay[day] = nil }
        // Re-index only the touched days.
        for e in db.entries.values where days.contains(e.day) { entriesByDay[e.day, default: []].append(e.id) }
        var s = summaries
        for day in days { s[day] = DaySummary(day: day, entries: (entriesByDay[day] ?? []).compactMap { db.entries[$0] }) }
        summaries = s
        rebuildUsage()
    }

    private func rebuildUsage() {
        var u: [String: (count: Int, meals: [Meal: Int], last: Entry)] = [:]
        let cutoff = Days.add(-90, to: Days.today)
        for e in db.entries.values where !e.deleted && !e.isWater && e.day >= cutoff {
            let key = usageKey(e)
            var item = u[key] ?? (0, [:], e)
            item.count += 1
            item.meals[e.meal, default: 0] += 1
            if e.loggedAt > item.last.loggedAt { item.last = e }
            u[key] = item
        }
        usage = u
        recentEntries = u.values.map(\.last).sorted { $0.loggedAt > $1.loggedAt }.prefix(30).map { $0 }
    }

    private func rebuildFoods() {
        foods = db.foods.filter { !$0.value.deleted }
        foodList = foods.values.sorted { a, b in
            if a.favorite != b.favorite { return a.favorite }
            let ua = usage[a.id ?? ""]?.count ?? 0, ub = usage[b.id ?? ""]?.count ?? 0
            if ua != ub { return ua > ub }
            return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }
    }

    // MARK: - Persistence

    private func persistOutbox() {
        pendingCount = outbox.count
        guard !isDemo else { return }
        try? outbox.save(to: outboxURL)
    }

    private func scheduleSave() {
        guard !isDemo else { return }
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(800))
            guard !Task.isCancelled else { return }
            self?.saveNow()
        }
    }

    private func saveNow() {
        guard !isDemo else { return }
        let snapshot = db
        let url = cacheURL
        let dir = directory
        Task.detached(priority: .utility) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            if let data = try? JSONEncoder().encode(snapshot) { try? data.write(to: url, options: .atomic) }
        }
    }
}
