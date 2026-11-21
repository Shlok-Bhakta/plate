// The hero's rings, inside out: calories as a full ring, the micronutrients as one dash each in their group
// color (Nutrients' colors), the four macros as quarter arcs in their colors, and active energy against the
// 14-day average the calorie goal assumes. The center holds the calorie number and the weigh-in dot. The week
// strip's MiniDayRing is calories, active energy and the weigh-in dot.
import SwiftUI

/// The day's activity and weigh-in, for the hero.
struct DayActivity: Equatable {
    /// Apple Health's active energy, or the day's Watch workouts when Health has no total yet.
    var activeKcal: Double?
    /// What the calorie goal assumes (`basis.active_kcal_avg14`).
    var activeGoal: Double?
    /// The day's weigh-in.
    var weightKg: Double?

    var activeFraction: Double {
        guard let activeKcal else { return 0 }
        return activeKcal / max(activeGoal ?? 500, 1)
    }
}

/// One micronutrient dash: its color and how far it fills.
struct MicroDash: Identifiable, Equatable {
    var key: String
    var group: NutrientGroup
    var isLimit: Bool
    var fraction: Double
    var known: Bool
    var id: String { key }
    var isOver: Bool { isLimit && fraction > 1 }
    /// A target reached, or a limit not passed.
    var isMet: Bool { isLimit ? !isOver : fraction >= 1 }
    var color: Color { isOver ? Palette.over : isLimit ? Palette.limitFill : Palette.group(group) }

    /// Vitamins and minerals that have a target or a limit. A limit fills gray and turns red only past it.
    static func dashes(_ summary: DaySummary, goals: Goals?) -> [MicroDash] {
        Nutrients.detailSections.filter { $0.group == .vitamin || $0.group == .mineral }.flatMap { section in
            section.keys.compactMap { key -> MicroDash? in
                let s = summary.status(key, goals: goals)
                guard s.target != nil else { return nil }
                return MicroDash(key: key, group: section.group, isLimit: s.isLimit, fraction: s.fraction ?? 0,
                                 known: s.amount != nil)
            }
        }
    }

}

/// One arc of a segmented ring.
struct RingSegment: Identifiable, Equatable {
    var id: String
    var color: Color
    var fraction: Double
    var trackOpacity = 0.22

    static func micros(_ dashes: [MicroDash]) -> [RingSegment] {
        dashes.map { RingSegment(id: $0.key, color: $0.color, fraction: $0.fraction, trackOpacity: $0.known ? 0.22 : 0.1) }
    }

    /// Protein, carbs, fat and fiber against their targets (empty without goals).
    static func macros(_ totals: NutrientMap, goals: Goals?) -> [RingSegment] {
        guard let goals else { return [] }
        return ["protein", "carbs", "fat", "fiber"].map { key in
            RingSegment(id: key, color: Palette.fill(key), fraction: NutritionMath.fraction(totals[key] ?? 0, of: goals.target(key)) ?? 0)
        }
    }
}

struct DayRings<Center: View>: View {
    var kcalProgress: Double
    var dashes: [MicroDash]
    var macros: [RingSegment]
    var activity: DayActivity
    var appeared: Bool
    var glow = false
    @ViewBuilder var center: Center
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static var outer: CGFloat { 10 }
    static var macro: CGFloat { 9 }
    static var micro: CGFloat { 7 }
    static var kcal: CGFloat { 17 }
    static var gap: CGFloat { 4 }

    var body: some View {
        ZStack {
            ProgressRing(progress: appeared ? activity.activeFraction : 0, lineWidth: Self.outer,
                         fill: Palette.active, overflow: Palette.activeDeep)
            SegmentRing(segments: macros, lineWidth: Self.macro, gap: 0.02, appeared: appeared)
                .padding(Self.outer + Self.gap)
            SegmentRing(segments: RingSegment.micros(dashes), lineWidth: Self.micro, gap: 0.012, appeared: appeared)
                .padding(Self.outer + Self.macro + 2 * Self.gap)
            ProgressRing(progress: appeared ? kcalProgress : 0, lineWidth: Self.kcal, glow: glow)
                .padding(Self.outer + Self.macro + Self.micro + 3 * Self.gap)
            center
        }
        .animation(Motion.adapt(Motion.log, reduce: reduceMotion), value: kcalProgress)
        .animation(Motion.adapt(Motion.log, reduce: reduceMotion), value: activity)
        .animation(Motion.adapt(Motion.log, reduce: reduceMotion), value: dashes)
        .animation(Motion.adapt(Motion.log, reduce: reduceMotion), value: macros)
    }
}

/// A ring split into equal arcs, each filling along its own length (capped at full).
private struct SegmentRing: View {
    var segments: [RingSegment]
    var lineWidth: CGFloat
    /// Space between arcs, as a fraction of the circle.
    var gap: Double
    var appeared: Bool

    var body: some View {
        let span = 1 / Double(max(segments.count, 1))
        let gap = min(gap, span * 0.3)
        ZStack {
            ForEach(Array(segments.enumerated()), id: \.element.id) { i, seg in
                let start = Double(i) * span + gap / 2
                let length = span - gap
                Circle()
                    .trim(from: start, to: start + length)
                    .stroke(seg.color.opacity(seg.trackOpacity), style: StrokeStyle(lineWidth: lineWidth))
                Circle()
                    .trim(from: start, to: start + length * (appeared ? min(max(seg.fraction, 0), 1) : 0))
                    .stroke(seg.color, style: StrokeStyle(lineWidth: lineWidth))
            }
        }
        .rotationEffect(.degrees(-90))
        .padding(lineWidth / 2)
    }
}

/// The week strip's day: calories inside, active energy outside, and a green dot on days you weighed in.
struct MiniDayRing: View {
    var kcalProgress: Double
    var activeFraction: Double
    var weighed: Bool

    var body: some View {
        ZStack {
            ProgressRing(progress: activeFraction, lineWidth: 2.5, fill: Palette.active, overflow: Palette.activeDeep)
            ProgressRing(progress: kcalProgress, lineWidth: 3)
                .padding(4)
            if weighed { Circle().fill(Palette.fiber).frame(width: 6, height: 6) }
        }
        .frame(width: 30, height: 30)
    }
}

/// The dot in the middle: green with the day's weight when you weighed in that day, a gray ring and "Not weighed"
/// when you didn't.
struct WeighInTag: View {
    var weightKg: Double?
    var isToday: Bool
    @Environment(\.units) private var units

    var body: some View {
        HStack(spacing: 4) {
            if weightKg == nil {
                Circle().strokeBorder(Palette.tertiaryLabel, lineWidth: 1.5).frame(width: 8, height: 8)
            } else {
                Circle().fill(Palette.fiber).frame(width: 8, height: 8)
            }
            Text(weightKg.map { Fmt.bodyWeight($0, units) } ?? (isToday ? "Not weighed today" : "Not weighed"))
                .font(.caption2.weight(.semibold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .foregroundStyle(weightKg == nil ? Palette.secondaryLabel : Palette.fiberInk)
        }
        .padding(.top, 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(weightKg.map { "Weighed in at \(Fmt.bodyWeight($0, units))" } ?? (isToday ? "Not weighed in today" : "Not weighed in"))
    }
}
