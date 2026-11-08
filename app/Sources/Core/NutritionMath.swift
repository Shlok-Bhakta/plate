// Serving math, sums and percentages. Pure functions, covered by the logic tests.
import Foundation

enum NutritionMath {
    /// Three decimals, like the server: enough for micrograms of B12 and whole kcal alike.
    static func round3(_ x: Double) -> Double { (x * 1000).rounded() / 1000 }

    /// Every known amount times `factor`. Unknown stays unknown.
    static func scale(_ map: NutrientMap, by factor: Double) -> NutrientMap {
        map.mapValues { round3($0 * factor) }
    }

    /// Sums maps. A key known in any map is known in the result.
    static func sum<S: Sequence>(_ maps: S) -> NutrientMap where S.Element == NutrientMap {
        var out = NutrientMap()
        for map in maps { for (k, v) in map { out[k, default: 0] += v } }
        return out.mapValues(round3)
    }

    /// kcal from macros with 4/4/9 (used by Quick add when kcal is empty).
    static func kcalFromMacros(protein: Double?, carbs: Double?, fat: Double?) -> Double? {
        if protein == nil && carbs == nil && fat == nil { return nil }
        return (protein ?? 0) * 4 + (carbs ?? 0) * 4 + (fat ?? 0) * 9
    }

    /// Each macro's share of kcal (P×4, C×4, F×9), for the stacked preview bar. Sums to 1 when any is known.
    static func macroKcalShares(_ map: NutrientMap) -> (protein: Double, carbs: Double, fat: Double) {
        let p = (map["protein"] ?? 0) * 4, c = (map["carbs"] ?? 0) * 4, f = (map["fat"] ?? 0) * 9
        let total = p + c + f
        guard total > 0 else { return (0, 0, 0) }
        return (p / total, c / total, f / total)
    }

    /// amount / target, or nil without a positive target.
    static func fraction(_ amount: Double?, of target: Double?) -> Double? {
        guard let amount, let target, target > 0 else { return nil }
        return amount / target
    }

    static func percent(_ amount: Double?, of target: Double?) -> Int? {
        fraction(amount, of: target).map { Int(($0 * 100).rounded()) }
    }

    /// Exponentially weighted moving average (DESIGN 4.6 weight trend, alpha 0.1).
    static func ewma(_ values: [Double], alpha: Double = 0.1) -> [Double] {
        var out: [Double] = []
        for v in values { out.append(out.last.map { $0 + alpha * (v - $0) } ?? v) }
        return out
    }

    /// Weekly weight rate from the trend line: the trend change over the last 14 days × 0.5.
    /// `points` are (day key, kg) in any order.
    static func weeklyWeightRate(_ points: [(day: String, kg: Double)]) -> Double? {
        let sorted = points.sorted { $0.day < $1.day }
        guard sorted.count >= 3, let last = sorted.last else { return nil }
        let trend = ewma(sorted.map(\.kg))
        let cutoff = Days.add(-14, to: last.day)
        guard let startIndex = sorted.firstIndex(where: { $0.day >= cutoff }), startIndex < sorted.count - 1 else { return nil }
        return (trend[trend.count - 1] - trend[startIndex]) * 0.5
    }
}

// MARK: - Foods and servings

/// How an amount is expressed in the serving picker.
enum AmountUnit: Hashable, Sendable {
    case serving
    case portion(Int)
    case grams
    case ounces
}

extension Food {
    var servingGrams: Double? { serving.grams.flatMap { $0 > 0 ? $0 : nil } }

    /// "container" or "2 slices".
    var servingName: String {
        serving.amount == 1 ? serving.unit : "\(Fmt.trim(serving.amount)) \(serving.unit)"
    }

    /// The serving label stored on entries: "container (170 g)".
    var servingLabel: String {
        if let g = servingGrams, serving.unit != "g" { return "\(servingName) (\(Fmt.trim(g)) g)" }
        return servingName
    }

    /// "1 medium · 118 g" for list sublines.
    var servingSummary: String {
        let base = serving.unit.first?.isNumber == true && serving.amount == 1 ? serving.unit : "\(Fmt.trim(serving.amount)) \(serving.unit)"
        if let g = servingGrams, serving.unit != "g" { return "\(base) · \(Fmt.grams(g)) g" }
        return base
    }

    func nutrients(servings: Double) -> NutrientMap { NutritionMath.scale(nutrients, by: servings) }

    /// Servings for a weight, when the serving's weight is known.
    func servings(forGrams grams: Double) -> Double? { servingGrams.map { grams / $0 } }

    /// Units the serving picker offers, in DESIGN 4.3 order: serving, portions, grams, ounces.
    var amountUnits: [AmountUnit] {
        var out: [AmountUnit] = [.serving]
        if servingGrams != nil {
            out += portions.indices.filter { portions[$0].grams > 0 }.map { .portion($0) }
            out += [.grams, .ounces]
        }
        return out
    }

    func unitLabel(_ unit: AmountUnit) -> String {
        switch unit {
        case .serving: servingLabel
        case .portion(let i): portions.indices.contains(i) ? portions[i].label : "portion"
        case .grams: "grams"
        case .ounces: "ounces"
        }
    }

    /// Grams in one of `unit`, or nil when unknown.
    func grams(per unit: AmountUnit) -> Double? {
        switch unit {
        case .serving: servingGrams
        case .portion(let i): portions.indices.contains(i) ? portions[i].grams : nil
        case .grams: 1
        case .ounces: 28.349523125
        }
    }

    /// Servings for `amount` of `unit`.
    func servings(amount: Double, unit: AmountUnit) -> Double {
        if unit == .serving { return amount }
        guard let g = grams(per: unit), let per = servingGrams else { return amount }
        return amount * g / per
    }

    /// The amount of `unit` that keeps the same total grams as `servings` (unit changes keep weight).
    func amount(servings: Double, in unit: AmountUnit) -> Double {
        if unit == .serving { return servings }
        guard let g = grams(per: unit), let per = servingGrams, g > 0 else { return servings }
        return servings * per / g
    }

    /// A new entry for `servings` of this food. The food must have an id (save search results first).
    func entry(servings: Double, meal: Meal, day: String, source: String = "app", note: String? = nil) -> Entry {
        let grams = servingGrams.map { NutritionMath.round3($0 * servings) }
        return Entry(day: day, meal: meal, loggedAt: Days.loggedAt(day: day, meal: meal), foodID: id, name: name,
                     brand: brand, servings: NutritionMath.round3(servings), servingLabel: servingLabel, grams: grams,
                     nutrients: nutrients(servings: servings), note: note, source: source)
    }
}

extension Entry {
    /// Scales the snapshot to new servings (SPEC: editing servings scales the snapshot).
    func rescaled(servings newServings: Double) -> Entry {
        guard newServings > 0, newServings.isFinite else { return self }
        let old = servings > 0 ? servings : 1
        let factor = newServings / old
        var e = self
        e.nutrients = NutritionMath.scale(nutrients, by: factor)
        e.servings = NutritionMath.round3(newServings)
        if let g = grams { e.grams = NutritionMath.round3(g * factor) }
        return e
    }

    /// A copy logged again: a new id, on `day` and `meal`, logged now.
    func duplicated(day: String, meal: Meal) -> Entry {
        var e = self
        e.id = UUID().uuidString.lowercased()
        e.day = day
        e.meal = meal
        e.loggedAt = Days.loggedAt(day: day, meal: meal)
        e.updatedAt = nowMs()
        e.deleted = false
        e.version = nil
        e.source = "app"
        e.note = nil
        return e
    }

    /// "1.5 container · 255 g", "1 medium · 118 g", or "Quick add".
    var detailLine: String {
        var parts: [String] = []
        if var label = servingLabel, !label.isEmpty {
            if let r = label.range(of: #" \([\d.,]+ ?g\)$"#, options: .regularExpression) { label.removeSubrange(r) }
            if label == "g" || label == "grams" {
                if grams == nil { parts.append("\(Fmt.trim(servings)) g") }
            } else if label.first?.isNumber == true {
                parts.append(servings == 1 ? label : "\(Fmt.trim(servings)) × \(label)")
            } else {
                parts.append("\(Fmt.trim(servings)) \(label)")
            }
        } else if servings != 1 {
            parts.append("\(Fmt.trim(servings)) servings")
        }
        if let grams, grams > 0 { parts.append("\(Fmt.grams(grams)) g") }
        if parts.isEmpty { return note ?? "" }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Day summaries

/// Everything Today needs for one day, computed once whenever that day's entries change.
struct DaySummary: Sendable, Equatable {
    var day: String
    /// Food entries (water excluded) per meal, ordered by logged_at.
    var meals: [Meal: [Entry]] = [:]
    var mealTotals: [Meal: NutrientMap] = [:]
    /// All entries including water.
    var totals = NutrientMap()
    /// How many food entries carry each nutrient (for "partial data").
    var coverage: [String: Int] = [:]
    var foodEntryCount = 0
    var waterMl: Double = 0
    var firstLoggedAt: Int?
    var lastLoggedAt: Int?

    var kcal: Double { totals["kcal"] ?? 0 }
    var isEmpty: Bool { foodEntryCount == 0 }
    func entries(_ meal: Meal) -> [Entry] { meals[meal] ?? [] }
    func kcal(_ meal: Meal) -> Double { mealTotals[meal]?["kcal"] ?? 0 }
    /// True when some food entry lacks the nutrient.
    func isPartial(_ key: String) -> Bool { (coverage[key] ?? 0) < foodEntryCount }

    init(day: String, entries: [Entry]) {
        self.day = day
        let live = entries.filter { !$0.deleted && $0.day == day }
        totals = NutritionMath.sum(live.map(\.nutrients))
        for entry in live {
            if entry.isWater {
                waterMl += entry.nutrients["water"] ?? 0
                continue
            }
            meals[entry.meal, default: []].append(entry)
            foodEntryCount += 1
            for key in entry.nutrients.keys { coverage[key, default: 0] += 1 }
            firstLoggedAt = min(firstLoggedAt ?? entry.loggedAt, entry.loggedAt)
            lastLoggedAt = max(lastLoggedAt ?? entry.loggedAt, entry.loggedAt)
        }
        for meal in Meal.allCases {
            meals[meal]?.sort { ($0.loggedAt, $0.id) < ($1.loggedAt, $1.id) }
            mealTotals[meal] = NutritionMath.sum((meals[meal] ?? []).map(\.nutrients))
        }
    }

    /// The lowest target nutrients by percent of target that have data in at least `minEntries` entries.
    func lowest(goals: Goals, count: Int = 3, minEntries: Int = 2) -> [(info: NutrientInfo, percent: Int)] {
        let skip: Set<String> = ["kcal", "protein", "carbs", "fat", "water"]
        let candidates = Nutrients.all.compactMap { info -> (NutrientInfo, Int)? in
            guard !skip.contains(info.key), !goals.isLimit(info.key), (coverage[info.key] ?? 0) >= minEntries,
                  let pct = NutritionMath.percent(totals[info.key], of: goals.target(info.key)) else { return nil }
            return (info, pct)
        }
        return candidates.sorted { $0.1 < $1.1 }.prefix(count).filter { $0.1 < 100 }.map { (info: $0.0, percent: $0.1) }
    }

    /// Limit nutrients past their limit.
    func exceededLimits(goals: Goals) -> [(info: NutrientInfo, amount: Double, limit: Double)] {
        goals.limits.compactMap { key in
            guard let info = Nutrients.info(key), let limit = goals.target(key), let amount = totals[key],
                  amount > limit else { return nil }
            return (info: info, amount: amount, limit: limit)
        }
    }
}
