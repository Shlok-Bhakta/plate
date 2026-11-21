// DESIGN 4.1 hero card (the day's rings with the center toggle and weigh-in dot, a legend, water, the 2 × 2 macro grid)
// and the week strip.
import SwiftUI

struct HeroCard: View {
    var summary: DaySummary
    var goals: Goals?
    var activity = DayActivity()
    /// The day's water and its goal: the water row sits under the legend, one tap away.
    var water: (ml: Double, goalMl: Double)?
    @Binding var showsEaten: Bool
    /// Changes when protein first crosses its goal today.
    var celebration: Int

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(Router.self) private var router
    @State private var appeared = HeroCard.launchAnimated
    @State private var glow = false
    /// The rings and bars animate from 0 once per launch.
    nonisolated(unsafe) private static var launchAnimated = false

    private var eaten: Double { summary.kcal }
    private var goal: Double? { goals?.kcal }
    private var progress: Double { goal.map { eaten / $0 } ?? 0 }
    private var eatenMode: Bool { showsEaten || goal == nil }
    private var dashes: [MicroDash] { MicroDash.dashes(summary, goals: goals) }

    var body: some View {
        let dashes = dashes
        VStack(spacing: 18) {
            ring(dashes)
            legend(dashes)
            if let water {
                WaterCard(day: summary.day, ml: water.ml, goalMl: water.goalMl)
                    .padding(.horizontal, Space.m)
                    .padding(.vertical, Space.s)
                    .background(Palette.water.opacity(0.08), in: .capsule)
            }
            if let goals {
                MacroGrid(totals: summary.totals, goals: goals, appeared: appeared, celebration: celebration)
            }
        }
        .frame(maxWidth: .infinity)
        .onAppear {
            guard !appeared else { return }
            HeroCard.launchAnimated = true
            withAnimation(Motion.adapt(Motion.launch, reduce: reduceMotion).delay(0.15)) { appeared = true }
        }
        .onChange(of: progress >= 1) { was, now in
            guard now, !was, appeared, !reduceMotion else { return }
            Haptics.light()
            withAnimation(.easeOut(duration: 0.4)) { glow = true }
            withAnimation(.easeIn(duration: 0.4).delay(0.4)) { glow = false }
        }
    }

    private func ring(_ dashes: [MicroDash]) -> some View {
        DayRings(kcalProgress: goal != nil ? progress : 0, dashes: dashes, macros: RingSegment.macros(summary.totals, goals: goals),
                 activity: activity, appeared: appeared, glow: glow) {
            center
        }
        .frame(width: 256, height: 256)
        .contentShape(Circle())
        .onTapGesture {
            guard goal != nil else { return }
            withAnimation(.snappy) { showsEaten.toggle() }
            Haptics.selection()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibility)
        .accessibilityHint(goal == nil ? "" : "Double-tap to switch between remaining and eaten.")
        .accessibilityAddTraits(.isButton)
    }

    private var center: some View {
        let (value, unit) = centerText
        return VStack(spacing: 0) {
            Text(Fmt.whole(appeared ? value : 0))
                .numberFont(46, .bold, relativeTo: .largeTitle)
                .tracking(-0.5)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .rolling(appeared ? value : 0)
            Text(unit)
                .scaledFont(13, .semibold, relativeTo: .footnote)
                .foregroundStyle(.secondary)
            WeighInTag(weightKg: activity.weightKg, isToday: summary.day == Days.today)
        }
        .frame(maxWidth: 124)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }

    private var centerText: (Double, String) {
        guard let goal, !eatenMode else { return (eaten, "kcal eaten") }
        if eaten > goal { return (eaten - goal, "kcal over") }
        return (goal - eaten, eaten == 0 ? "kcal to go" : "kcal left")
    }

    /// One column per ring: calories against the goal, micronutrients met, active energy.
    private func legend(_ dashes: [MicroDash]) -> some View {
        HStack(alignment: .top, spacing: 0) {
            legendItem("Calories", Palette.accent,
                       goal.map { "\(Fmt.whole(eaten)) / \(Fmt.whole($0))" } ?? "\(Fmt.whole(eaten))")
            Button { router.todayPath.append(.nutrients(day: summary.day)) } label: {
                legendItem("Micros", Palette.vitamin,
                           dashes.isEmpty ? Fmt.missing : "\(dashes.filter(\.isMet).count) / \(dashes.count)", chevron: true)
            }
            .buttonStyle(.plain)
            .accessibilityHint("Opens Nutrients")
            legendItem("Active", Palette.active,
                       activity.activeKcal.map { "\(Fmt.whole($0)) kcal" } ?? Fmt.missing)
        }
    }

    private func legendItem(_ label: String, _ color: Color, _ value: String, chevron: Bool = false) -> some View {
        VStack(spacing: 2) {
            HStack(spacing: 5) {
                Circle().fill(color).frame(width: 7, height: 7)
                Text(label).font(.caption.weight(.medium)).foregroundStyle(.secondary)
                if chevron { Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(.tertiary) }
            }
            Text(value)
                .numberFont(15, .semibold, relativeTo: .subheadline)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .contentTransition(.numericText())
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var accessibility: String {
        var parts: [String] = []
        if let goal {
            let left = goal - eaten
            let state = left >= 0 ? "\(Fmt.whole(left)) left" : "\(Fmt.whole(-left)) over"
            parts.append("Calories, \(Fmt.whole(eaten)) of \(Fmt.whole(goal)) eaten, \(state)")
        } else {
            parts.append("\(Fmt.whole(eaten)) calories eaten. Goals sync from the server")
        }
        if let k = activity.activeKcal { parts.append("\(Fmt.whole(k)) active calories") }
        parts.append(activity.weightKg == nil ? "not weighed in" : "weighed in")
        return parts.joined(separator: ". ")
    }
}

/// The 2 × 2 macro grid: label in ink, 8 pt bar in fill, "96 / 150 g".
struct MacroGrid: View {
    var totals: NutrientMap
    var goals: Goals
    var appeared: Bool
    var celebration: Int

    var body: some View {
        Grid(horizontalSpacing: 16, verticalSpacing: 14) {
            GridRow {
                MacroCell(key: "protein", amount: totals["protein"], target: goals.target("protein"), index: 0,
                          appeared: appeared, celebration: celebration)
                MacroCell(key: "carbs", amount: totals["carbs"], target: goals.target("carbs"), index: 1,
                          appeared: appeared, celebration: 0)
            }
            GridRow {
                MacroCell(key: "fat", amount: totals["fat"], target: goals.target("fat"), index: 2,
                          appeared: appeared, celebration: 0)
                MacroCell(key: "fiber", amount: totals["fiber"], target: goals.target("fiber"), index: 3,
                          appeared: appeared, celebration: 0)
            }
        }
    }
}

struct MacroCell: View {
    var key: String
    var amount: Double?
    var target: Double?
    var index: Int
    var appeared: Bool
    var celebration: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var sweep: CGFloat = -1
    @State private var seal = false

    private var fraction: Double { NutritionMath.fraction(amount ?? 0, of: target) ?? 0 }
    private var met: Bool { fraction >= 1 }
    private var name: String { key == "carbs" ? "Carbs" : (Nutrients.info(key)?.name ?? key) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(name)
                .scaledFont(15, .semibold, relativeTo: .subheadline)
                .foregroundStyle(Palette.ink(key))
            CapsuleBar(fraction: appeared ? fraction : 0, height: 8, fill: Palette.fill(key))
                .overlay { sweepHighlight }
                .clipShape(Capsule())
                .animation(Motion.adapt(Motion.launch, reduce: reduceMotion).delay(appeared ? Double(index) * 0.06 : 0),
                           value: appeared)
                .animation(Motion.adapt(Motion.log, reduce: reduceMotion), value: fraction)
            HStack(spacing: 4) {
                Text(TwoTone(Fmt.grams(amount ?? 0), target.map { " / \(Fmt.grams($0)) g" } ?? " g"))
                    .numberFont(15, .medium, relativeTo: .subheadline)
                    .contentTransition(.numericText(value: amount ?? 0))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                if met {
                    Image(systemName: key == "protein" && seal ? "checkmark.seal.fill" : "checkmark")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(Palette.ink(key))
                        .symbolEffect(.bounce, value: seal)
                        .transition(.scale.combined(with: .opacity))
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(name), \(Fmt.grams(amount ?? 0)) of \(target.map(Fmt.grams) ?? "no goal") grams"
                            + (target != nil ? ", \(Int(saturating: (fraction * 100).rounded())) percent" : ""))
        .onChange(of: celebration) { _, _ in celebrate() }
    }

    /// DESIGN 6 "protein moment": a 24 pt white sweep at 30% across the bar over 0.7 s, then the seal.
    private var sweepHighlight: some View {
        GeometryReader { g in
            LinearGradient(colors: [.white.opacity(0), .white.opacity(0.3), .white.opacity(0)],
                           startPoint: .leading, endPoint: .trailing)
                .frame(width: 24)
                .offset(x: sweep * (g.size.width + 24) - 24)
                .opacity(sweep > -1 && sweep < 1 ? 1 : 0)
        }
        .allowsHitTesting(false)
    }

    private func celebrate() {
        guard key == "protein", celebration > 0 else { return }
        if reduceMotion { seal = true; return }
        sweep = 0
        withAnimation(.easeInOut(duration: 0.7).delay(0.3)) { sweep = 0.999 }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(1000))
            sweep = -1
            withAnimation(.bouncy) { seal = true }
        }
    }
}

// MARK: - Week strip

struct WeekStrip: View {
    @Binding var day: String
    var today: String
    @Environment(Store.self) private var store
    @State private var position: String?

    /// 26 weeks back through the current week.
    private var weeks: [String] {
        let current = Days.weekStart(today)
        return (0...26).reversed().map { Days.add(-7 * $0, to: current) }
    }

    var body: some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 0) {
                ForEach(weeks, id: \.self) { start in
                    HStack(spacing: 0) {
                        ForEach(Days.week(start), id: \.self) { d in
                            DayColumn(day: d, selected: d == day, isToday: d == today, isFuture: d > today,
                                      progress: progress(d), activity: d > today ? DayActivity() : store.activity(for: d)) {
                                guard d <= today, d != day else { return }
                                day = d
                            }
                            .frame(maxWidth: .infinity)
                        }
                    }
                    .padding(.horizontal, 12)
                    .containerRelativeFrame(.horizontal)
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: $position)
        .scrollIndicators(.hidden)
        .onAppear { position = Days.weekStart(day) }
        .onChange(of: day) { _, d in
            let start = Days.weekStart(d)
            if position != start { withAnimation(.smooth) { position = start } }
        }
        .sensoryFeedback(.selection, trigger: position)
    }

    private func progress(_ d: String) -> Double {
        guard let goal = store.goals?.kcal else { return 0 }
        return store.summary(for: d).kcal / goal
    }
}

private struct DayColumn: View {
    var day: String
    var selected: Bool
    var isToday: Bool
    var isFuture: Bool
    var progress: Double
    var activity: DayActivity
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Text(Days.weekdayLetter(day)).font(.caption).foregroundStyle(.secondary)
                ZStack {
                    Circle().fill(selected ? Palette.accent : .clear)
                    Text("\(Days.dayNumber(day))")
                        .numberFont(17, .medium, relativeTo: .body)
                        .foregroundStyle(selected ? Color.white : (isToday ? Palette.accentInk : Color.primary))
                }
                .frame(width: 36, height: 36)
                MiniDayRing(kcalProgress: isFuture ? 0 : progress, activeFraction: activity.activeFraction,
                            weighed: activity.weightKg != nil)
            }
            .frame(width: 44)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(isFuture ? 0.3 : 1)
        .disabled(isFuture)
        .accessibilityLabel("\(Days.title(day)), \(Int(saturating: (progress * 100).rounded())) percent of calories"
                            + (activity.activeKcal.map { ", \(Fmt.whole($0)) active calories" } ?? "")
                            + (activity.weightKg != nil ? ", weighed in" : ""))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
