// Number formatting rules (DESIGN 2.3): thousands separators, whole kcal and mg, grams with one
// decimal under 10, whole percentages, and an en dash for missing values.
import Foundation

enum Fmt {
    static let missing = "–"

    private static func number(_ x: Double, decimals: Int) -> String {
        x.formatted(.number.precision(.fractionLength(0...decimals)).grouping(.automatic))
    }

    /// "1,240"
    static func whole(_ x: Double) -> String { number(x.rounded(), decimals: 0) }
    static func kcal(_ x: Double?) -> String { x.map(whole) ?? missing }

    /// One decimal under 10, none above: "9.5", "96".
    static func grams(_ x: Double) -> String {
        abs(x) < 10 ? number((x * 10).rounded() / 10, decimals: 1) : whole(x)
    }

    /// A nutrient amount in its own unit, without the unit.
    static func amount(_ x: Double?, unit: String) -> String {
        guard let x else { return missing }
        switch unit {
        case "kcal", "mg", "ml": return whole(x)
        case "ug": return abs(x) < 10 ? number((x * 10).rounded() / 10, decimals: 1) : whole(x)
        default: return grams(x)
        }
    }

    /// "96 g", "2,640 mg", "12 µg".
    static func amountWithUnit(_ x: Double?, key: String) -> String {
        guard let info = Nutrients.info(key) else { return x.map { grams($0) } ?? missing }
        guard let x else { return missing }
        return "\(amount(x, unit: info.unit)) \(info.displayUnit)"
    }

    static func percent(_ p: Int?) -> String { p.map { "\($0)%" } ?? missing }

    /// Liters with two decimals: "1.25"; the target uses one: "3.0".
    static func liters(_ ml: Double, decimals: Int = 2) -> String {
        (ml / 1000).formatted(.number.precision(.fractionLength(decimals)))
    }

    /// Servings and other amounts without trailing zeros: 1, 1.5, 0.25.
    static func trim(_ x: Double) -> String {
        guard x.isFinite else { return missing }
        let r = (x * 100).rounded() / 100
        if r == r.rounded(), abs(r) < 1e15 { return String(Int(r)) }
        return r.formatted(.number.precision(.fractionLength(0...2)).grouping(.never).locale(Locale(identifier: "en_US_POSIX")))
    }

    /// "1.5" written as a friendly fraction where one fits: ½, 1½, ¼.
    static func servings(_ x: Double) -> String {
        guard x.isFinite, abs(x) < 1e15 else { return trim(x) }
        let whole = Int(x.rounded(.down))
        let frac = x - Double(whole)
        let glyph: String? = switch (frac * 100).rounded() {
        case 25: "¼"
        case 50: "½"
        case 75: "¾"
        default: nil
        }
        guard let glyph else { return trim(x) }
        return whole == 0 ? glyph : "\(whole)\(glyph)"
    }
}
