// WAVE 2: replace with DESIGN 4.6 Trends (7/30/90-day range picker, calories, macros, protein streak,
// weight trend, activity, weakest nutrients, nutrient map). `Router.trendsFocus` says which chart a
// health tile asked for. This placeholder shows the last 7 days of calories.
import Charts
import SwiftUI

struct TrendsView: View {
    @Environment(Store.self) private var store

    private var days: [String] { (0..<7).reversed().map { Days.add(-$0, to: Days.today) } }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: Space.l) {
                    calories
                    VStack(spacing: 8) {
                        Image(systemName: "chart.xyaxis.line").font(.system(size: 36, weight: .light)).foregroundStyle(.tertiary)
                        Text("Macros, protein, weight and nutrient trends arrive in the next build.")
                            .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    }
                    .padding(.vertical, 32)
                    .padding(.horizontal, 40)
                }
                .padding(.horizontal, Space.l)
            }
            .background(Palette.background)
            .navigationTitle("Trends")
        }
    }

    private var calories: some View {
        let logged = days.filter { !store.summary(for: $0).isEmpty }
        let avg = logged.isEmpty ? nil : logged.map { store.summary(for: $0).kcal }.reduce(0, +) / Double(logged.count)
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("Calories").font(.headline)
                Spacer()
                Text("avg \(Fmt.kcal(avg))" + (store.goals?.kcal.map { " / \(Fmt.whole($0))" } ?? ""))
                    .numberFont(17, .semibold, relativeTo: .headline)
                    .foregroundStyle(.secondary)
            }
            Chart {
                ForEach(logged, id: \.self) { d in
                    BarMark(x: .value("Day", Days.weekdayLetter(d) + "\u{200B}" + d), y: .value("kcal", store.summary(for: d).kcal))
                        .foregroundStyle(Palette.accent.opacity(d == Days.today ? 1 : 0.55))
                        .clipShape(.rect(cornerRadius: 4))
                }
                if let goal = store.goals?.kcal {
                    RuleMark(y: .value("Goal", goal))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                        .foregroundStyle(.secondary)
                        .annotation(position: .top, alignment: .trailing) {
                            Text("goal").font(.caption2).foregroundStyle(.secondary)
                        }
                }
            }
            .chartXAxis {
                AxisMarks { v in
                    AxisValueLabel {
                        if let s = v.as(String.self) { Text(String(s.prefix(1))).font(.caption2).foregroundStyle(.tertiary) }
                    }
                }
            }
            .chartYAxis {
                AxisMarks(values: .automatic(desiredCount: 3)) { _ in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5)).foregroundStyle(Palette.separator)
                    AxisValueLabel().font(.caption2).foregroundStyle(.tertiary)
                }
            }
            .chartYScale(domain: 0...max(store.goals?.kcal ?? 0, logged.map { store.summary(for: $0).kcal }.max() ?? 0, 1) * 1.1)
            .frame(height: 180)
        }
        .card()
    }
}
