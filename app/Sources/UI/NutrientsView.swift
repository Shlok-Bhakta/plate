// WAVE 2: replace with the full DESIGN 4.7 Nutrients detail (target and limit bars with the 100% tick,
// partial-data footnotes, nutrient pages with 30-day history and "Your best sources").
// This stub already lists every nutrient for a day or an entry, grouped as in 4.7.
import SwiftUI

struct NutrientsView: View {
    enum Source: Hashable { case day(String), entry(Entry) }
    var source: Source
    @Environment(Store.self) private var store

    init(day: String) { source = .day(day) }
    init(entry: Entry) { source = .entry(entry) }

    private var totals: NutrientMap {
        switch source {
        case .day(let d): store.summary(for: d).totals
        case .entry(let e): e.nutrients
        }
    }

    private var title: String {
        switch source {
        case .day(let d): "Nutrients · \(Days.title(d))"
        case .entry(let e): e.name
        }
    }

    var body: some View {
        List {
            ForEach(Nutrients.detailSections, id: \.group) { section in
                Section {
                    ForEach(section.keys, id: \.self) { key in
                        NutrientRowStub(key: key, amount: totals[key], goals: store.goals, partial: isPartial(key))
                    }
                } header: {
                    HStack(spacing: 6) {
                        GroupDot(color: Palette.group(section.group))
                        Text(section.group.title)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func isPartial(_ key: String) -> Bool {
        if case .day(let d) = source { return store.summary(for: d).isPartial(key) }
        return false
    }
}

private struct NutrientRowStub: View {
    var key: String
    var amount: Double?
    var goals: Goals?
    var partial: Bool

    var body: some View {
        let info = Nutrients.info(key)
        let target = goals?.target(key)
        let isLimit = goals?.isLimit(key) ?? false
        let fraction = NutritionMath.fraction(amount, of: target)
        let over = isLimit && (fraction ?? 0) > 1
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(info?.name ?? key).foregroundStyle(amount == nil ? .tertiary : .primary)
                Spacer()
                if let target, amount != nil {
                    CapsuleBar(fraction: (fraction ?? 0) * 0.8, height: 6,
                               fill: over ? Palette.over : (isLimit ? Palette.limitFill : Palette.fill(key)))
                        .frame(width: 120)
                    Text(Fmt.percent(NutritionMath.percent(amount, of: target)))
                        .numberFont(15, relativeTo: .subheadline)
                        .frame(width: 44, alignment: .trailing)
                }
            }
            let prefix = partial && amount != nil ? "≥ " : ""
            let tgt = target.map { " / \(Fmt.amountWithUnit($0, key: key))\(isLimit ? " limit" : "")" } ?? ""
            Text(amount == nil ? Fmt.missing : prefix + Fmt.amountWithUnit(amount, key: key) + tgt + (partial && amount != nil ? " · partial data" : ""))
                .font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
        }
        .padding(.vertical, 2)
    }
}
