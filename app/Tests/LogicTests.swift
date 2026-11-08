// Logic tests for the pure Core sources (compiled with Sources/Core/*.swift as main.swift by ios-test.sh):
// serving scaling, nutrient sums, last-writer-wins merging of sync payloads, outbox persistence,
// lenient decoding, day keys and the demo fixture.
import Foundation

var failures = 0
var checks = 0
func check(_ condition: @autoclosure () -> Bool, _ message: String, line: Int = #line) {
    checks += 1
    if !condition() { failures += 1; print("FAIL line \(line): \(message)") }
}
func near(_ a: Double?, _ b: Double, _ eps: Double = 0.001) -> Bool { a.map { abs($0 - b) < eps } ?? false }

// MARK: Serving scaling

let yogurt = Food(id: "y", name: "Greek yogurt", brand: "Fage", serving: Serving(amount: 1, unit: "container", grams: 170),
                  portions: [Portion(label: "1 cup", grams: 245)], nutrients: ["kcal": 90, "protein": 18, "sodium": 65])
check(yogurt.servingLabel == "container (170 g)", "serving label: \(yogurt.servingLabel)")
let e1 = yogurt.entry(servings: 1.5, meal: .breakfast, day: "2026-11-08")
check(near(e1.kcal, 135) && near(e1.nutrients["protein"], 27) && near(e1.grams, 255), "1.5 servings scale kcal, protein and grams")
check(e1.nutrients["fat"] == nil, "unknown stays unknown when scaling")
check(e1.detailLine == "1.5 container · 255 g", "detail line: \(e1.detailLine)")
check(near(yogurt.servings(amount: 340, unit: .grams), 2), "grams → servings")
check(near(yogurt.servings(amount: 1, unit: .portion(0)), 245.0 / 170), "portion → servings by weight")
check(near(yogurt.amount(servings: 2, in: .grams), 340), "unit change keeps grams")
check(near(yogurt.amount(servings: 1, in: .ounces), 170 / 28.349523125), "ounces")
check(yogurt.amountUnits == [.serving, .portion(0), .grams, .ounces], "unit menu order")
let noWeight = Food(id: "n", name: "Mystery", nutrients: ["kcal": 100])
check(noWeight.amountUnits == [.serving], "no gram weight: servings only")
check(near(noWeight.servings(amount: 50, unit: .grams), 50), "no weight: grams fall back to the raw amount")
let rescaled = e1.rescaled(servings: 3)
check(near(rescaled.kcal, 270) && near(rescaled.grams, 510) && rescaled.servings == 3, "rescale entry snapshot")
check(e1.rescaled(servings: 0).servings == 1.5, "non-positive servings are ignored")
check(near(NutritionMath.kcalFromMacros(protein: 30, carbs: 40, fat: 10), 370), "4/4/9")
check(NutritionMath.kcalFromMacros(protein: nil, carbs: nil, fat: nil) == nil, "no macros, no kcal")
let shares = NutritionMath.macroKcalShares(["protein": 25, "carbs": 25, "fat": 0])
check(near(shares.protein, 0.5) && near(shares.fat, 0), "macro kcal shares")

// MARK: Nutrient sums and day summaries

let sum = NutritionMath.sum([["kcal": 100, "protein": 10], ["kcal": 50.5, "fiber": 2], [:]])
check(near(sum["kcal"], 150.5) && near(sum["protein"], 10) && near(sum["fiber"], 2) && sum["fat"] == nil, "sum keeps unknowns unknown")
check(NutritionMath.percent(96, of: 150) == 64 && NutritionMath.percent(5, of: 0) == nil && NutritionMath.percent(nil, of: 10) == nil, "percent of target")

let day = "2026-11-08"
var water = Entry(day: day, meal: .snack, name: "Water", nutrients: ["water": 500])
water.loggedAt = 1
var lunch = Entry(day: day, meal: .lunch, name: "Bowl", nutrients: ["kcal": 700, "protein": 50, "vit_d": 2])
lunch.loggedAt = 3
var lunch2 = Entry(day: day, meal: .lunch, name: "Coke", nutrients: ["kcal": 140, "sodium": 45])
lunch2.loggedAt = 2
var gone = Entry(day: day, meal: .lunch, name: "Deleted", nutrients: ["kcal": 999])
gone.deleted = true
let other = Entry(day: "2026-11-07", meal: .lunch, name: "Other day", nutrients: ["kcal": 1])
let s = DaySummary(day: day, entries: [water, lunch, lunch2, gone, other])
check(near(s.kcal, 840) && near(s.waterMl, 500), "day totals skip tombstones and other days; water counted")
check(s.entries(.lunch).map(\.name) == ["Coke", "Bowl"], "meal rows ordered by logged_at, water hidden")
check(s.entries(.snack).isEmpty && s.foodEntryCount == 2, "water isn't a food entry")
check(near(s.kcal(.lunch), 840) && near(s.kcal(.dinner), 0), "per-meal kcal")
check(s.isPartial("vit_d") && !s.isPartial("kcal"), "partial data when an entry lacks a nutrient")
var goals = Goals()
goals.targets = ["kcal": 2350, "protein": 150, "sodium": 2300, "vit_d": 20, "fiber": 33]
goals.overrides = ["protein": 160]
goals.mealSplit = ["lunch": 0.35]
check(goals.target("protein") == 160, "overrides win")
check(near(goals.mealTarget(.lunch), 822.5) && goals.mealTarget(.dinner) == nil, "meal split target")
check(s.lowest(goals: goals, minEntries: 1).first?.info.key == "vit_d", "lowest target nutrient")
check(s.lowest(goals: goals, minEntries: 2).isEmpty, "needs two entries of data")
goals.targets["sodium"] = 40
check(s.exceededLimits(goals: goals).first?.info.key == "sodium", "exceeded limit")

// MARK: LWW merge of sync payloads

var db = LocalDatabase()
var row = Entry(id: "e", day: day, meal: .lunch, name: "new", nutrients: ["kcal": 10])
row.updatedAt = 200
var merge = db.merge(SyncPayload(version: 5, entries: [row]))
check(db.entries["e"]?.name == "new" && db.version == 5 && merge.arrivedEntryIDs == ["e"], "first row arrives")
var older = row
older.name = "old"; older.updatedAt = 100
merge = db.merge(SyncPayload(version: 4, entries: [older]))
check(db.entries["e"]?.name == "new" && db.version == 5 && merge.changedDays.isEmpty, "older write ignored, version never goes back")
var tie = row
tie.name = "tie"
db.merge(SyncPayload(version: 6, entries: [tie]))
check(db.entries["e"]?.name == "tie", "tie goes to the incoming row, like the server")
var moved = tie
moved.day = "2026-11-09"; moved.updatedAt = 300
merge = db.merge(SyncPayload(version: 7, entries: [moved]))
check(merge.changedDays == [day, "2026-11-09"], "moving a day touches both days")
let sparse = try! JSONDecoder().decode(Entry.self, from: Data(#"{"id":"e","deleted":true,"updated_at":400,"version":8}"#.utf8))
db.merge(SyncPayload(version: 8, entries: [sparse]))
check(db.entries["e"]?.deleted == true && db.entries["e"]?.name == "tie" && db.entries["e"]?.updatedAt == 400, "sparse tombstone keeps known fields")
var stale = moved
stale.deleted = false; stale.updatedAt = 350
db.merge(SyncPayload(version: 9, entries: [stale]))
check(db.entries["e"]?.deleted == true, "a stale copy can't resurrect a tombstone")
var g1 = Goals(); g1.updatedAt = 10; g1.targets = ["kcal": 2000]
var g2 = Goals(); g2.updatedAt = 5; g2.targets = ["kcal": 1500]
db.merge(SyncPayload(version: 10, goals: [g1]))
merge = db.merge(SyncPayload(version: 11, goals: [g2]))
check(db.goals?.kcal == 2000 && !merge.goalsChanged, "goals LWW")
let unsaved = Food(id: nil, name: "catalog", nutrients: [:])
db.merge(SyncPayload(version: 12, foods: [unsaved]))
check(db.foods.isEmpty, "foods without ids are ignored")
var local = row
local.id = "local"; local.updatedAt = 900
db.put(local)
var server = local
server.updatedAt = 800; server.name = "server"
db.merge(SyncPayload(version: 13, entries: [server]))
check(db.entries["local"]?.updatedAt == 900, "a newer optimistic local write survives an older server copy")

// Cache round trip
let cacheData = try! JSONEncoder().encode(db)
let restored = try! JSONDecoder().decode(LocalDatabase.self, from: cacheData)
check(restored.version == db.version && restored.entries.count == db.entries.count && restored.goals?.kcal == 2000, "cache round trip")

// MARK: Outbox persistence

var outbox = Outbox()
let m1 = Mutation.upsert(.entries, row)
outbox.enqueue(m1)
var row2 = row; row2.name = "edit"
outbox.enqueue(Mutation.upsert(.entries, row2))
check(outbox.count == 1, "a newer write to the same row replaces the queued one")
let inFlight = Set(outbox.items.map(\.id))
var row3 = row; row3.name = "edit again"
outbox.enqueue(Mutation.upsert(.entries, row3), protecting: inFlight)
check(outbox.count == 2, "an in-flight write is kept, so the newer one still goes out")
outbox.enqueue(Mutation.delete(.foods, id: "f1", at: 5))
check(outbox.items.last?.mutation.key == "foods/f1" && outbox.items.last?.mutation.op == "delete", "delete mutation")
let url = FileManager.default.temporaryDirectory.appending(path: "plate-test-\(UUID().uuidString)/outbox.json")
try! outbox.save(to: url)
var loaded = Outbox.load(from: url)
check(loaded.items == outbox.items, "outbox survives a restart")
loaded.remove(inFlight)
check(loaded.count == 2 && !loaded.items.contains { inFlight.contains($0.id) }, "remove flushed items")
check(Outbox.load(from: url.deletingLastPathComponent().appending(path: "missing.json")).isEmpty, "missing file is an empty outbox")
try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
let wire = try! JSONSerialization.jsonObject(with: JSONEncoder().encode(["mutations": [m1]])) as! [String: Any]
let first = (wire["mutations"] as! [[String: Any]])[0]
check(first["table"] as? String == "entries" && first["op"] as? String == "upsert"
      && (first["row"] as? [String: Any])?["id"] as? String == "e", "mutation wire shape")
var backoff = Backoff(cap: 8)
check([backoff.next(), backoff.next(), backoff.next(), backoff.next(), backoff.next()] == [1, 2, 4, 8, 8], "backoff doubles to the cap")

// MARK: Lenient decoding and unknown fields

let json = #"{"id":"f","name":"Oats","nutrients":{"kcal":150,"protein":"x","fat":-1,"iron":1.8},"serving":{"amount":0.5,"unit":"cup","grams":40},"photo_url":"https://x","favorite":1,"version":3}"#
let food = try! JSONDecoder().decode(Food.self, from: Data(json.utf8))
check(food.nutrients == ["kcal": 150, "iron": 1.8], "bad nutrient values dropped")
check(food.favorite && food.version == 3 && food.servingName == "0.5 cup", "lenient fields")
let back = try! JSONSerialization.jsonObject(with: JSONEncoder().encode(food)) as! [String: Any]
check(back["photo_url"] as? String == "https://x", "unknown fields round-trip")
let payload = try! JSONDecoder().decode(SyncPayload.self, from: Data(#"{"version":42,"entries":[{"id":"a","day":"2026-11-08","meal":"brunch","name":"x","nutrients":{}}],"health_days":[{"id":"2026-11-08","day":"2026-11-08","weight_kg":72.1,"steps":null}]}"#.utf8))
check(payload.version == 42 && payload.entries.first?.meal == .snack && payload.foods.isEmpty, "payload with missing tables and an unknown meal")
check(payload.healthDays.first?.weightKg == 72.1 && payload.healthDays.first?.steps == nil, "health day nulls")

// MARK: Days and formatting

let noonChicago = Days.date("2026-11-08")
check(Days.key(noonChicago) == "2026-11-08", "day key round trip")
check(Days.add(1, to: "2026-11-01") == "2026-11-02" && Days.add(-1, to: "2026-03-08") == "2026-03-07", "day arithmetic across DST")
check(Days.weekStart("2026-11-08") == "2026-11-02", "weeks start Monday")
check(Days.title("2026-11-07", today: "2026-11-08") == "Yesterday" && Days.title("2026-11-06", today: "2026-11-08") == "Fri, Nov 6", "titles")
func at(_ h: Int, _ m: Int) -> Date { Days.calendar.date(bySettingHour: h, minute: m, second: 0, of: noonChicago)! }
check(Days.meal(at: at(10, 29)) == .breakfast && Days.meal(at: at(10, 30)) == .lunch && Days.meal(at: at(14, 59)) == .lunch
      && Days.meal(at: at(20, 59)) == .dinner && Days.meal(at: at(21, 0)) == .snack, "meal from time of day")
check(Fmt.trim(1.5) == "1.5" && Fmt.trim(2) == "2" && Fmt.servings(1.5) == "1½", "trim and fractions")
check(Fmt.kcal(nil) == "–", "missing is an en dash")

// MARK: Demo fixture

let demo = DemoData.database(today: "2026-11-08")
let days = Set(demo.liveEntries.map(\.day))
check(days.count >= 12 && days.contains("2026-11-08") && !days.contains("2026-10-30"), "about 14 days with one gap")
check(DaySummary(day: "2026-11-07", entries: Array(demo.entries.values)).entries(.dinner).isEmpty == false, "yesterday has a dinner")
check(demo.goals?.basis?.tdee != nil && demo.healthDays.count == 30 && demo.foods.values.contains { $0.kind == .recipe }, "goals, health days, recipes")

print("\(checks - failures)/\(checks) checks passed")
if failures > 0 { exit(1) }
print("logic tests ok")
