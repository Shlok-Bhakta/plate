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
check(near(noWeight.servings(amount: 50, unit: .grams), 1) && near(noWeight.servings(amount: 3, unit: .ounces), 1),
      "no weight: grams and ounces fall back to one serving, never counted as servings")
check(near(noWeight.servings(amount: 2, unit: .portion(0)), 1), "no weight: a portion falls back to one serving")
check(noWeight.normalized(amount: 150, unit: .grams) == (1, .serving) && noWeight.normalized(amount: 2.5, unit: .serving) == (2.5, .serving),
      "normalized keeps servings and drops units that need a weight")
check(yogurt.normalized(amount: 150, unit: .grams) == (150, .grams) && !noWeight.offers(.grams) && yogurt.offers(.ounces),
      "a food with a weight keeps grams")
let rescaled = e1.rescaled(servings: 3)
check(near(rescaled.kcal, 270) && near(rescaled.grams, 510) && rescaled.servings == 3, "rescale entry snapshot")
check(e1.rescaled(servings: 0).servings == 1.5, "non-positive servings are ignored")
check(near(NutritionMath.kcalFromMacros(protein: 30, carbs: 40, fat: 10), 370), "4/4/9")
check(NutritionMath.kcalFromMacros(protein: nil, carbs: nil, fat: nil) == nil, "no macros, no kcal")
let shares = NutritionMath.macroKcalShares(["protein": 25, "carbs": 25, "fat": 0])
check(near(shares.protein, 0.5) && near(shares.fat, 0), "macro kcal shares")

// MARK: Recipe math

let oatsFood = Food(id: "oats", name: "Oats", serving: Serving(amount: 1, unit: "cup", grams: 80),
                    nutrients: ["kcal": 300, "protein": 10, "fiber": 8])
let milkFood = Food(id: "milk", name: "Milk", serving: Serving(amount: 1, unit: "cup", grams: 244),
                    nutrients: ["kcal": 120, "protein": 8, "calcium": 300])
let saltFood = Food(id: "salt", name: "Salt", nutrients: ["sodium": 2300])
// Same numbers as the server's recipes_are_recomputed_on_the_server test: 2 cups oats + 244 g milk, 2 servings.
let milkServings = milkFood.servings(amount: 244, unit: .grams)
check(near(milkServings, 1) && near(RecipeMath.servings(of: milkFood, grams: 122), 0.5), "component grams → servings")
check(RecipeMath.servings(of: saltFood, grams: 5) == nil, "no serving weight: grams can't convert")
let oatsRecipe = RecipeMath.totals([.init(food: oatsFood, servings: 2), .init(food: milkFood, servings: milkServings)], recipeServings: 2)
check(near(oatsRecipe.total["kcal"], 720) && near(oatsRecipe.perServing["kcal"], 360) && near(oatsRecipe.perServing["protein"], 14),
      "per-serving = component totals / servings: \(oatsRecipe.perServing)")
check(near(oatsRecipe.perServing["fiber"], 8) && near(oatsRecipe.perServing["calcium"], 150), "keys known in any component are summed")
check(near(oatsRecipe.totalGrams, 404) && near(oatsRecipe.gramsPerServing, 202), "serving weight when every component has one")
check(oatsRecipe.partial == ["fiber", "calcium"], "missing nutrients propagate as partial: \(oatsRecipe.partial)")
check(oatsRecipe.perServing["fat"] == nil, "unknown in every component stays unknown")
let portionScaled = RecipeMath.totals([.init(food: yogurt, servings: yogurt.servings(amount: 1, unit: .portion(0)))], recipeServings: 1)
check(near(portionScaled.perServing["kcal"], 90 * 245 / 170), "portions scale by weight")
let salted = RecipeMath.totals([.init(food: oatsFood, servings: 1), .init(food: saltFood, servings: 0.25)], recipeServings: 4)
check(salted.gramsPerServing == nil && near(salted.perServing["sodium"], 143.75) && salted.partial.contains("kcal"),
      "a weightless component drops the serving weight and marks kcal partial")
check(RecipeMath.totals([.init(food: oatsFood, servings: 0)], recipeServings: 2).total.isEmpty, "zero-serving components are ignored")
check(near(RecipeMath.totals([.init(food: oatsFood, servings: 1)], recipeServings: 0).perServing["kcal"], 300),
      "non-positive recipe servings count as 1, like the server")
let built = RecipeMath.recipe(name: "Overnight oats", parts: [.init(food: oatsFood, servings: 2), .init(food: milkFood, servings: 1)], recipeServings: 2)
check(built.kind == .recipe && built.source == "recipe" && built.recipeServings == 2 && built.id != nil, "recipe row shape")
check(built.components == [Component(foodID: "oats", servings: 2), Component(foodID: "milk", servings: 1)], "components by food id")
check(near(built.kcal, 360) && built.serving.unit == "serving" && near(built.serving.grams, 202), "per-serving nutrients and serving weight")
let builtJSON = try! JSONSerialization.jsonObject(with: JSONEncoder().encode(built)) as! [String: Any]
check(builtJSON["kind"] as? String == "recipe" && builtJSON["recipe_servings"] as? Double == 2
      && (builtJSON["components"] as? [[String: Any]])?.first?["food_id"] as? String == "oats", "recipe wire format")
var edited = built
edited.favorite = true
let rebuilt = RecipeMath.recipe(name: "Oats for 4", parts: [.init(food: oatsFood, servings: 4)], recipeServings: 4, base: edited)
check(rebuilt.id == built.id && rebuilt.favorite && rebuilt.name == "Oats for 4" && near(rebuilt.kcal, 300), "editing keeps identity")
let logged = rebuilt.entry(servings: 1.5, meal: .breakfast, day: "2026-11-08")
check(near(logged.kcal, 450) && near(logged.grams, 120) && logged.foodID == built.id, "a recipe logs like any food")
let demoRecipes = DemoData.recipes
check(demoRecipes.count >= 4 && demoRecipes.allSatisfy { r in
    r.components.allSatisfy { c in DemoData.allFoods.contains { $0.id == c.foodID } } && (r.kcal ?? 0) > 0
}, "demo recipes point at demo foods and have nutrients")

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

// Out-of-order sync responses: the server recomputes goals without changing updated_at, so versions decide
var ooo = LocalDatabase()
var goalsOld = Goals(); goalsOld.updatedAt = 50; goalsOld.version = 12; goalsOld.targets = ["kcal": 2000]
var goalsNew = goalsOld; goalsNew.version = 15; goalsNew.targets = ["kcal": 2200]
ooo.merge(SyncPayload(version: 15, goals: [goalsNew]))
merge = ooo.merge(SyncPayload(version: 12, goals: [goalsOld]))
check(ooo.goals?.kcal == 2200 && !merge.goalsChanged && ooo.version == 15,
      "an older response arriving late can't regress recomputed goals or move the cursor back")
var goalsNewer = goalsNew; goalsNewer.version = 16; goalsNewer.targets = ["kcal": 2300]
ooo.merge(SyncPayload(version: 16, goals: [goalsNewer]))
check(ooo.goals?.kcal == 2300, "a newer server version with the same updated_at is taken")
var oooEntry = Entry(id: "o", day: day, meal: .lunch, name: "v9", nutrients: [:]); oooEntry.updatedAt = 100; oooEntry.version = 9
var oooStale = oooEntry; oooStale.name = "v7"; oooStale.version = 7
ooo.merge(SyncPayload(version: 9, entries: [oooEntry]))
ooo.merge(SyncPayload(version: 7, entries: [oooStale]))
check(ooo.entries["o"]?.name == "v9" && ooo.version == 16, "a lower version of an entry is ignored at the same timestamp")
var oooLocal = oooEntry; oooLocal.name = "local edit"; oooLocal.updatedAt = 300
ooo.put(oooLocal)
var oooServer = oooEntry; oooServer.name = "other device"; oooServer.updatedAt = 200; oooServer.version = 20
ooo.merge(SyncPayload(version: 20, entries: [oooServer]))
check(ooo.entries["o"]?.name == "local edit", "a higher server version still loses to a newer unacknowledged local write")
var oooEcho = oooLocal; oooEcho.version = 21
ooo.merge(SyncPayload(version: 21, entries: [oooEcho]))
check(ooo.entries["o"]?.version == 21, "the server's echo of the local write brings its version")
let tieNoVersion = { () -> Entry in var e = oooEcho; e.name = "unversioned"; e.version = nil; return e }()
ooo.merge(SyncPayload(version: 22, entries: [tieNoVersion]))
check(ooo.entries["o"]?.name == "unversioned", "without a version, LWW by updated_at decides")

// Outbox replay on launch: the cache is saved after a delay, so it can miss a write the outbox holds
var staleCache = LocalDatabase()
var cachedEntry = Entry(id: "c", day: day, meal: .lunch, name: "before", servings: 1, nutrients: ["kcal": 100]); cachedEntry.updatedAt = 100
var cachedFood = Food(id: "cf", name: "Cached food", nutrients: [:]); cachedFood.updatedAt = 100
var doomed = cachedEntry; doomed.id = "d"; doomed.name = "to delete"
var synced = cachedEntry; synced.id = "s"; synced.name = "newer from another device"; synced.updatedAt = 500
staleCache.put(cachedEntry); staleCache.put(cachedFood); staleCache.put(doomed); staleCache.put(synced)
var pending = Outbox()
var editedEntry = cachedEntry; editedEntry.name = "after"; editedEntry.servings = 2; editedEntry.updatedAt = 200
pending.enqueue(.upsert(.entries, editedEntry))
var newEntry = cachedEntry; newEntry.id = "n"; newEntry.name = "new offline"; newEntry.day = "2026-11-07"; newEntry.updatedAt = 210
pending.enqueue(.upsert(.entries, newEntry))
var renamedFood = cachedFood; renamedFood.name = "Renamed"; renamedFood.updatedAt = 220
pending.enqueue(.upsert(.foods, renamedFood))
pending.enqueue(.delete(.entries, id: "d", at: 230))
var olderOutboxed = synced; olderOutboxed.name = "older queued copy"; olderOutboxed.updatedAt = 400
pending.enqueue(.upsert(.entries, olderOutboxed))
var pendingGoals = Goals(); pendingGoals.updatedAt = 240; pendingGoals.overrides = ["protein": 170]
pending.enqueue(.upsert(.goals, pendingGoals))
let replayURL = FileManager.default.temporaryDirectory.appending(path: "plate-replay-\(UUID().uuidString)/outbox.json")
try! pending.save(to: replayURL)
let reloaded = Outbox.load(from: replayURL)
var relaunched = try! JSONDecoder().decode(LocalDatabase.self, from: JSONEncoder().encode(staleCache))
relaunched.replay(reloaded)
try? FileManager.default.removeItem(at: replayURL.deletingLastPathComponent())
check(relaunched.entries["c"]?.name == "after" && relaunched.entries["c"]?.servings == 2 && relaunched.entries["c"]?.updatedAt == 200,
      "a queued edit missing from the cache is applied again on launch")
check(relaunched.entries["n"]?.name == "new offline" && relaunched.foods["cf"]?.name == "Renamed", "queued new rows and food edits too")
check(relaunched.entries["d"]?.deleted == true && relaunched.entries["d"]?.name == "to delete", "a queued delete keeps the known fields")
check(relaunched.entries["s"]?.name == "newer from another device", "a queued write never overrides a newer cached copy")
check(relaunched.goals?.overrides["protein"] == 170, "queued goals")
var nextEdit = relaunched.entries["c"]!; nextEdit.note = "later"; nextEdit.updatedAt = 300
var coalesced = reloaded
coalesced.enqueue(.upsert(.entries, nextEdit))
check(coalesced.items.first(where: { $0.mutation.key == "entries/c" })?.mutation.row.object?["servings"]?.double == 2,
      "a later edit of the row builds on the queued change instead of replacing it with the stale copy")

// Reset: the server's database is behind ours (SPEC "Server notes")
var ahead = LocalDatabase()
var keptFood = Food(id: "kept", name: "Server copy older", nutrients: ["kcal": 1]); keptFood.updatedAt = 100
var serverFood = keptFood; serverFood.name = "server"; serverFood.updatedAt = 50
var onlyLocal = Food(id: "local-only", name: "Only here", nutrients: [:]); onlyLocal.updatedAt = 10
var localRecipe = Food(id: "local-recipe", kind: .recipe, name: "Recipe", nutrients: [:]); localRecipe.updatedAt = 5
localRecipe.components = [Component(foodID: "local-only", servings: 1)]
var serverNewer = Food(id: "srv", name: "server newer", nutrients: [:]); serverNewer.updatedAt = 500
var localOlder = serverNewer; localOlder.name = "local older"; localOlder.updatedAt = 400
var goneHere = Food(id: "gone", name: "deleted here only", nutrients: [:]); goneHere.updatedAt = 7; goneHere.deleted = true
for f in [keptFood, onlyLocal, localRecipe, localOlder, goneHere] { ahead.put(f) }
var localEntry = Entry(id: "le", day: day, meal: .lunch, foodID: "local-only", name: "entry", nutrients: [:]); localEntry.updatedAt = 1
ahead.put(localEntry)
ahead.merge(SyncPayload(version: 900))
let resetJSON = #"{"version":40,"reset":true,"foods":[]}"#
check(try! JSONDecoder().decode(SyncPayload.self, from: Data(resetJSON.utf8)).reset, "reset decodes")
check(!(try! JSONDecoder().decode(SyncPayload.self, from: Data(#"{"version":3}"#.utf8))).reset, "reset defaults to false")
let resend = ahead.reset(to: SyncPayload(version: 40, reset: true, foods: [serverFood, serverNewer]))
check(ahead.version == 40, "a reset takes the server's version, so the next poll isn't ahead again")
check(ahead.foods["kept"]?.name == "Server copy older" && ahead.foods["srv"]?.name == "server newer" && ahead.foods["gone"] == nil,
      "local rows newer than the snapshot are kept, older ones lose, local-only tombstones are dropped")
check(resend.map(\.key) == ["foods/local-only", "foods/kept", "foods/local-recipe", "entries/le"],
      "re-sends rows missing from or older in the snapshot, ingredients before recipes before entries: \(resend.map(\.key))")
check(resend.allSatisfy { $0.op == "upsert" } && ahead.entries["le"] != nil, "re-sent as upserts, kept locally")
var restoredCopy = ahead.foods["kept"]!; restoredCopy.version = 41
ahead.merge(SyncPayload(version: 41, foods: [restoredCopy]))
check(ahead.foods["kept"]?.version == 41, "rows kept over a reset forget the old server's version, so the restored one's lower numbers apply")

// ids: the server kept an existing food for one we sent
var merging = LocalDatabase()
var dupFood = Food(id: "dup", name: "Banana", nutrients: ["kcal": 105], sourceRef: "usda:1"); dupFood.updatedAt = 10
var usesDup = Food(id: "r1", kind: .recipe, name: "Smoothie", nutrients: [:]); usesDup.updatedAt = 10
usesDup.components = [Component(foodID: "dup", servings: 1), Component(foodID: "milk", servings: 1)]
merging.put(dupFood); merging.put(usesDup)
merging.put(Entry(id: "de", day: day, meal: .snack, foodID: "dup", name: "Banana", nutrients: ["kcal": 105]))
let resent = merging.redirectFood("dup", to: "orig")
check(merging.entries["de"]?.foodID == "orig", "entries point at the stored food")
check(resent.map(\.id) == ["r1"] && merging.foods["r1"]?.components.map(\.foodID) == ["orig", "milk"]
      && (merging.foods["r1"]?.updatedAt ?? 0) > 10, "recipes are repointed and returned to send again")
check(merging.foods["dup"]?.deleted == true && merging.mergedTarget(of: "dup") == "orig" && !merging.isDeletedFood("dup"),
      "the local duplicate becomes a redirecting tombstone, not a deleted food")
check(merging.redirectFood("orig", to: "orig").isEmpty, "same id: nothing to do")
merging.forget(table: "entries", id: "de")
merging.forget(table: "foods", id: "r1")
check(merging.entries["de"] == nil && merging.foods["r1"] == nil, "a refused row is dropped so a full sync restores the server's copy")

// A deleted food stays deleted (a stale Food detail must not save it again)
var tomb = LocalDatabase()
var deletedFood = Food(id: "del", name: "Old", nutrients: [:]); deletedFood.deleted = true
tomb.put(deletedFood)
let serverMergeTomb = try! JSONDecoder().decode(Food.self, from: Data(#"{"id":"m","deleted":true,"updated_at":5,"merged_into":"keep"}"#.utf8))
tomb.merge(SyncPayload(version: 1, foods: [serverMergeTomb]))
check(tomb.isDeletedFood("del") && !tomb.isDeletedFood("m") && !tomb.isDeletedFood("unknown") && !tomb.isDeletedFood(nil),
      "deleted vs merged vs unknown foods")
check(tomb.mergedTarget(of: "m") == "keep" && tomb.mergedTarget(of: "del") == nil, "merge tombstones redirect")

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
// Coalescing keeps the queued write's place
var ordered = Outbox()
var ea = row; ea.id = "a"
var eb = row; eb.id = "b"
ordered.enqueue(.upsert(.entries, ea))
ordered.enqueue(.upsert(.entries, eb))
ea.name = "a edited"
ordered.enqueue(.upsert(.entries, ea))
check(ordered.items.map(\.mutation.key) == ["entries/a", "entries/b"] && ordered.items[0].mutation.row.object?["name"]?.string == "a edited",
      "a coalesced write replaces the queued one in place")
var ingredient = Food(id: "ing", name: "Oats", nutrients: [:])
var recipe = Food(id: "rec", kind: .recipe, name: "Porridge", nutrients: [:])
var deps = Outbox()
deps.enqueue(.upsert(.foods, ingredient))
recipe.components = [Component(foodID: "ing", servings: 1)]
deps.enqueue(.upsert(.foods, recipe))
ingredient.name = "Rolled oats"
deps.enqueue(.upsert(.foods, ingredient))
check(deps.items.map(\.mutation.key) == ["foods/ing", "foods/rec"], "an edited ingredient still goes out before its recipe")
var later = Outbox()
let plainRecipe = Food(id: "rec", kind: .recipe, name: "Porridge", nutrients: [:])
later.enqueue(.upsert(.foods, plainRecipe))
later.enqueue(.upsert(.foods, ingredient))
later.enqueue(.upsert(.foods, recipe))
check(later.items.map(\.mutation.key) == ["foods/ing", "foods/rec"], "a recipe that now uses a newer queued food moves behind it")
var bulk = Outbox()
bulk.enqueue(.upsert(.entries, ea))
bulk.enqueue(contentsOf: [.upsert(.entries, ea), .upsert(.entries, eb)])
check(bulk.items.map(\.mutation.key) == ["entries/a", "entries/b"], "bulk re-sends skip rows already queued")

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
let huge = try! JSONDecoder().decode(Entry.self, from: Data(#"{"id":"h","day":"2026-11-08","name":"x","updated_at":1e300,"logged_at":-9.3e18,"version":9.2e18,"nutrients":{}}"#.utf8))
check(huge.updatedAt == 0 && huge.loggedAt == 0 && huge.version == nil, "out-of-range integers read as unknown instead of trapping")
check(Int(saturating: 1e300) == .max && Int(saturating: -1e300) == .min && Int(saturating: .nan) == 0 && Int(saturating: 2.9) == 2,
      "saturating conversion")
check(NutritionMath.percent(1e300, of: 1) == .max, "a huge percent clamps")

// MARK: Days and formatting

let noonChicago = Days.date("2026-11-08")
check(Days.key(noonChicago) == "2026-11-08", "day key round trip")
check(Days.add(1, to: "2026-11-01") == "2026-11-02" && Days.add(-1, to: "2026-03-08") == "2026-03-07", "day arithmetic across DST")
check(Days.weekStart("2026-11-08") == "2026-11-02", "weeks start Monday")
let lateMar7 = Days.calendar.date(from: DateComponents(year: 2026, month: 3, day: 7, hour: 23, minute: 30))!
let lateMar7Ms = Int(lateMar7.timeIntervalSince1970) * 1000 + 123
let movedMs = Days.moving(loggedAt: lateMar7Ms, to: "2026-03-08")
let movedDate = Date(timeIntervalSince1970: Double(movedMs) / 1000)
let movedParts = Days.calendar.dateComponents([.hour, .minute], from: movedDate)
check(Days.key(movedDate) == "2026-03-08" && movedParts.hour == 23 && movedParts.minute == 30 && movedMs % 1000 == 123
      && movedMs - lateMar7Ms == 23 * 3_600_000, "moving an entry across DST keeps its wall-clock time on the new day")
check(Days.key(Date(timeIntervalSince1970: Double(Days.moving(loggedAt: movedMs, to: "2026-11-01")) / 1000)) == "2026-11-01"
      && Days.moving(loggedAt: 0, to: "2026-03-08") == 0, "moving across the fall change; unknown stays unknown")
check(Days.title("2026-11-07", today: "2026-11-08") == "Yesterday" && Days.title("2026-11-06", today: "2026-11-08") == "Fri, Nov 6", "titles")
func at(_ h: Int, _ m: Int) -> Date { Days.calendar.date(bySettingHour: h, minute: m, second: 0, of: noonChicago)! }
check(Days.meal(at: at(10, 29)) == .breakfast && Days.meal(at: at(10, 30)) == .lunch && Days.meal(at: at(14, 59)) == .lunch
      && Days.meal(at: at(20, 59)) == .dinner && Days.meal(at: at(21, 0)) == .snack, "meal from time of day")
check(Fmt.trim(1.5) == "1.5" && Fmt.trim(2) == "2" && Fmt.servings(1.5) == "1½", "trim and fractions")
check(Fmt.kcal(nil) == "–", "missing is an en dash")
check(!Fmt.trim(1e20).isEmpty && !Fmt.servings(1e20).isEmpty && !Fmt.servings(-1e19).isEmpty && Fmt.trim(.infinity) == "–"
      && Fmt.servings(.nan) == "–", "huge and non-finite amounts format without trapping")
let realNow = Days.now
Days.now = { Days.date("2026-11-08").addingTimeInterval(11.99 * 3600) }
let beforeMidnight = Days.today
Days.now = { Days.date("2026-11-08").addingTimeInterval(12.01 * 3600) }
check(beforeMidnight == "2026-11-08" && Days.today == "2026-11-09", "today follows the clock across midnight (not cached)")
Days.now = realNow

// MARK: Trends math

check(TrendRange.week.days(endingAt: "2026-11-08") == ["2026-11-02", "2026-11-03", "2026-11-04", "2026-11-05",
                                                      "2026-11-06", "2026-11-07", "2026-11-08"], "7-day range, oldest first")
check(TrendRange.quarter.days(endingAt: "2026-11-08").count == 90 && TrendRange.quarter.days(endingAt: "2026-11-08").first == "2026-08-11", "90-day range")
check(near(TrendMath.mean([1, nil, 3]), 2) && TrendMath.mean([nil, nil]) == nil, "mean skips unknowns")

func trendDay(_ d: String, _ n: [NutrientMap]) -> DaySummary {
    DaySummary(day: d, entries: n.enumerated().map { i, m in var e = Entry(day: d, meal: .lunch, name: "x\(i)", nutrients: m); e.loggedAt = i; return e })
}
var tg = Goals()
tg.targets = ["kcal": 2000, "protein": 150, "vit_d": 20, "potassium": 3400, "iron": 8, "fiber": 30, "sodium": 2300, "vit_c": 90]
tg.limits = ["sodium"]
let week = [
    trendDay("2026-11-01", [["kcal": 2000, "protein": 100, "vit_d": 2, "potassium": 1700, "iron": 8, "sodium": 3000, "fiber": 30], ["kcal": 100]]),
    trendDay("2026-11-02", []),
    trendDay("2026-11-03", [["kcal": 1800, "protein": 160, "vit_d": 6, "potassium": 3400, "iron": 12, "sodium": 1500, "fiber": 15]]),
    trendDay("2026-11-04", [["kcal": 1500, "protein": 120, "potassium": 1700, "iron": 4, "sodium": 2000, "fiber": 30, "vit_c": 10]]),
]
let vitD = TrendMath.average("vit_d", over: week, goals: tg)
check(vitD?.daysWithData == 2 && near(vitD?.average, 4) && near(vitD?.fraction, 0.2) && vitD?.partialDays == 1,
      "averages count only days with data, empty days and missing days don't drag them to zero")
check(TrendMath.average("vit_c", over: week, goals: tg)?.daysWithData == 1 && TrendMath.average("zinc", over: week, goals: tg) == nil, "no target, no average")
let weak = TrendMath.weakest(week, goals: tg, count: 3, minDays: 2)
check(weak.map(\.key) == ["vit_d", "potassium", "fiber"], "weakest ranks by average % of target, skips 1-day data, macros and limits: \(weak.map(\.key))")
check(!weak.contains { $0.key == "sodium" || $0.key == "protein" }, "limits and protein aren't weakest candidates")
let lim = TrendMath.limits(week, goals: tg)
check(lim.count == 1 && lim[0].key == "sodium" && lim[0].daysOver == 1 && near(lim[0].average, 6500.0 / 3), "limits average separately, counting days over")
check([0.1, 0.25, 0.49, 0.5, 0.99, 1, 1.4].map(TrendMath.heatBucket) == [0, 1, 1, 2, 2, 3, 3], "heatmap buckets")
let heat = TrendMath.heatmapKeys(week, goals: tg, count: 3)
check(heat == ["vit_d", "potassium", "fiber"], "heatmap rows: most often below target, then lowest; no limits, macros or 1-day data: \(heat)")
check(TrendMath.dayFraction(week[1], "vit_d", target: 20) == nil && TrendMath.dayFraction(week[3], "vit_d", target: 20) == nil
      && near(TrendMath.dayFraction(week[2], "vit_d", target: 20), 0.3), "day fraction is nil without data")
check(TrendMath.chunks(Array(1...10), size: 4) == [[1, 2], [3, 4, 5, 6], [7, 8, 9, 10]], "weeks end on the last day")
let split = TrendMath.macroSplit(week)
check(near(split.protein, 1) && near(split.fat, 0), "macro split without carbs or fat is all protein")
let split2 = TrendMath.macroSplit([trendDay("2026-11-05", [["protein": 25, "carbs": 25]]), trendDay("2026-11-06", [["fat": 400.0 / 9]]), trendDay("2026-11-07", [])])
check(near(split2.protein, 1.0 / 6) && near(split2.carbs, 1.0 / 6) && near(split2.fat, 2.0 / 3), "macro split weighs days by kcal: \(split2)")
let wt = TrendMath.weightTrend([(day: "2026-11-03", kg: 72), (day: "2026-11-01", kg: 74), (day: "2026-11-02", kg: 73)])
check(wt.map(\.day) == ["2026-11-01", "2026-11-02", "2026-11-03"] && near(wt[0].trend, 74) && near(wt[1].trend, 73.9)
      && near(wt[2].trend, 73.71), "weight trend: sorted, EWMA seeded with the first weigh-in")
check(near(NutritionMath.ewma([10, 20], alpha: 0.5).last, 15), "ewma alpha")

// MARK: Nutrient detail

var eggs1 = Entry(day: day, meal: .breakfast, foodID: "egg", name: "Eggs", nutrients: ["kcal": 180, "vit_d": 2, "sodium": 180])
eggs1.loggedAt = 1
var eggs2 = Entry(day: day, meal: .dinner, foodID: "egg", name: "Eggs", nutrients: ["kcal": 90, "vit_d": 1, "sodium": 90])
eggs2.loggedAt = 5
var salmon = Entry(day: day, meal: .lunch, foodID: "sal", name: "Salmon", nutrients: ["kcal": 280, "vit_d": 17, "sodium": 2400])
salmon.loggedAt = 3
var quick = Entry(day: day, meal: .snack, name: "Quick add", nutrients: ["kcal": 200, "protein": 10])
quick.loggedAt = 4
let detailDay = DaySummary(day: day, entries: [eggs1, eggs2, salmon, quick, water])
let vd = detailDay.status("vit_d", goals: tg)
check(near(vd.amount, 20) && vd.missing == 1 && vd.entryCount == 4 && vd.isPartial && vd.isMet && !vd.isOver, "partial data: ≥ amount with a missing count")
let na = detailDay.status("sodium", goals: tg)
check(na.isLimit && na.isOver && near(na.excess, 370) && !na.isMet, "a limit past its limit")
let zn = detailDay.status("zinc", goals: tg)
check(zn.amount == nil && zn.fraction == nil && !zn.isPartial, "unknown is not zero")
var wg = Goals(); wg.waterMl = 2000
check(near(detailDay.status("water", goals: wg).amount, 500) && near(detailDay.status("water", goals: wg).target, 2000), "water uses water entries and water_ml")
check(detailDay.foodEntries.map(\.name) == ["Eggs", "Salmon", "Eggs", "Quick add"], "food entries in meal order")
let src = TrendMath.topSources(detailDay.foodEntries, key: "vit_d")
check(src.map(\.name) == ["Salmon", "Eggs"] && src[1].entries == 2 && near(src[1].amount, 3) && near(src[0].share, 0.85), "top sources grouped by food")
check(TrendMath.topSources(detailDay.foodEntries, key: "zinc").isEmpty, "no sources for an unknown nutrient")
let best = TrendMath.bestSources([Food(id: "a", name: "Salmon", nutrients: ["kcal": 280, "vit_d": 17]),
                                  Food(id: "b", name: "Milk", nutrients: ["kcal": 122, "vit_d": 2.9]),
                                  Food(id: "c", name: "Tea", nutrients: ["kcal": 2, "vit_d": 1]),
                                  Food(id: "d", name: "Rice", nutrients: ["kcal": 205])], key: "vit_d")
check(best.map(\.food.name) == ["Salmon", "Milk"] && near(best[0].per100kcal, 17.0 / 2.8), "best sources per 100 kcal skip near-zero kcal foods")

// MARK: Demo fixture

let demo = DemoData.database(today: "2026-11-08")
let days = Set(demo.liveEntries.map(\.day))
check(days.count >= 70 && days.count <= 90 && days.contains("2026-11-08") && !days.contains("2026-10-30"), "90 days with gaps")
check(DaySummary(day: "2026-11-07", entries: Array(demo.entries.values)).entries(.dinner).isEmpty == false, "yesterday has a dinner")
check(demo.goals?.basis?.tdee != nil && demo.healthDays.count == 120 && demo.foods.values.contains { $0.kind == .recipe }, "goals, health days, recipes")

print("\(checks - failures)/\(checks) checks passed")
if failures > 0 { exit(1) }
print("logic tests ok")
