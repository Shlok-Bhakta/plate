// The strength card in Trends: each lift's estimated one-rep max (Epley, from the best set of 12 reps or
// fewer each session) from its first session to its latest, the change, a small line of every session, and
// the best against your latest weigh-in. All time, like the bodyweight card; the most-trained lifts first.
import Charts
import SwiftUI

struct StrengthCard: View {
    var lifts: [Training.LiftProgress]
    @Environment(Store.self) private var store

    /// The main lifts fit; anything trained less is in `food workout progress`.
    static let shown = 5

    var body: some View {
        TrendCard(title: "Strength", subtitle: "Estimated one-rep max · best set each session") {
            EmptyView()
        } content: {
            VStack(spacing: Space.m) {
                ForEach(lifts.prefix(Self.shown)) { LiftRow(lift: $0, bodyKg: store.latestWeight?.kg) }
            }
        }
    }
}

/// "Squat   225 → 262 lb · 1.6× BW   ╱‾   +37"
private struct LiftRow: View {
    var lift: Training.LiftProgress
    var bodyKg: Double?
    @Environment(\.units) private var units

    var body: some View {
        let l = lift
        HStack(spacing: Space.m) {
            VStack(alignment: .leading, spacing: 2) {
                Text(l.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                Text(caption).font(.caption).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
            }
            Spacer(minLength: Space.s)
            if l.points.count > 1 {
                Chart(Array(l.points.enumerated()), id: \.offset) { i, point in
                    LineMark(x: .value("Session", i), y: .value("Max", point.e1RMKg))
                        .interpolationMethod(.monotone)
                        .foregroundStyle(Palette.accent)
                    if i == l.points.count - 1 {
                        PointMark(x: .value("Session", i), y: .value("Max", point.e1RMKg))
                            .symbolSize(30)
                            .foregroundStyle(Palette.accent)
                    }
                }
                .chartXAxis(.hidden)
                .chartYAxis(.hidden)
                .chartYScale(domain: .automatic(includesZero: false))
                .frame(width: 72, height: 30)
                .accessibilityHidden(true)
            }
            Text(l.points.count == 1 ? whole(l.latest.e1RMKg) : change)
                .numberFont(15, .bold, relativeTo: .subheadline)
                .foregroundStyle(l.points.count > 1 && l.changeKg > 0.01 ? Palette.fiberInk : Palette.label)
                .frame(minWidth: 52, alignment: .trailing)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibility)
    }

    /// "225 → 262 lb · 1.6× BW", or "First session · Nov 20" with one. An estimate, so whole numbers.
    private var caption: String {
        let l = lift
        let ratio = l.perBodyweight(bodyKg).map { " · \(Fmt.trim(($0 * 10).rounded() / 10))× BW" } ?? ""
        if l.points.count == 1 { return "First session · \(Days.title(l.first.day))" + ratio }
        return "\(whole(l.first.e1RMKg)) → \(whole(l.latest.e1RMKg)) \(units.weight.symbol)" + ratio
    }

    private func whole(_ kg: Double) -> String { Fmt.trim(units.weight.fromKg(kg).rounded()) }

    /// "+37", "−10" or "±0", in the display unit.
    private var change: String {
        let v = (units.weight.fromKg(lift.changeKg)).rounded()
        return (v > 0 ? "+" : v < 0 ? "−" : "±") + Fmt.trim(abs(v))
    }

    private var accessibility: String {
        let l = lift, unit = units.weight.symbol
        let ratio = l.perBodyweight(bodyKg).map { String(format: ", %.1f times body weight", $0) } ?? ""
        if l.points.count == 1 { return "\(l.name), estimated max \(whole(l.latest.e1RMKg)) \(unit)\(ratio)" }
        return "\(l.name), estimated max from \(whole(l.first.e1RMKg)) to \(whole(l.latest.e1RMKg)) \(unit)\(ratio)"
    }
}
