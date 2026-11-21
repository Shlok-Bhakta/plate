// The bodyweight card in Trends: each exercise from the bodyweight test (and any other bodyweight exercise
// or hold) as baseline → latest, the change, and a small line of every test. All time, not the range
// picker's window: a baseline is the first test, however long ago. "Test" starts the next one.
import Charts
import SwiftUI

struct BodyweightCard: View {
    var progress: [Training.Progress]
    @Environment(Store.self) private var store

    var body: some View {
        TrendCard(title: "Bodyweight", subtitle: subtitle) {
            Button { WorkoutCenter.shared.startTest() } label: {
                Label("Test", systemImage: "figure.core.training").font(.subheadline.weight(.semibold))
            }
            .buttonStyle(.glass)
            .tint(Palette.accentInk)
            .disabled(store.activeWorkout != nil)
            .accessibilityLabel("Start the bodyweight test")
        } content: {
            VStack(spacing: Space.m) {
                ForEach(progress) { ProgressRow(progress: $0) }
            }
        }
    }

    private var subtitle: String {
        guard let last = Training.lastTest(in: store.workouts) else { return "Best set each session · take the test for a baseline" }
        let age = Days.between(last.day, Days.today)
        let due = age >= Training.testEveryDays ? " · due" : ""
        return "Max efforts since your baseline · last test \(age == 0 ? "today" : "\(age)d ago")\(due)"
    }
}

/// "Push-up   12 → 20   +8   ╱‾"
private struct ProgressRow: View {
    var progress: Training.Progress

    var body: some View {
        let p = progress
        HStack(spacing: Space.m) {
            VStack(alignment: .leading, spacing: 2) {
                Text(p.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                Text(p.points.count == 1 ? "Baseline · \(Days.title(p.baseline.day))"
                     : "\(Training.amount(p.baseline.value, p.kind)) → \(Training.amount(p.latest.value, p.kind)) · best \(Training.amount(p.bestValue, p.kind))")
                    .font(.caption).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
            }
            Spacer(minLength: Space.s)
            if p.points.count > 1 {
                Chart(Array(p.points.enumerated()), id: \.offset) { i, point in
                    LineMark(x: .value("Test", i), y: .value("Best", point.value))
                        .interpolationMethod(.monotone)
                        .foregroundStyle(Palette.accent)
                    PointMark(x: .value("Test", i), y: .value("Best", point.value))
                        .symbolSize(i == p.points.count - 1 ? 30 : 12)
                        .foregroundStyle(Palette.accent)
                }
                .chartXAxis(.hidden)
                .chartYAxis(.hidden)
                .chartYScale(domain: .automatic(includesZero: false))
                .frame(width: 72, height: 30)
                .accessibilityHidden(true)
            }
            Text(change)
                .numberFont(15, .bold, relativeTo: .subheadline)
                .foregroundStyle(p.change > 0 ? Palette.fiberInk : p.change < 0 ? Palette.secondaryLabel : Palette.label)
                .frame(minWidth: 52, alignment: .trailing)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibility)
    }

    /// "+8", "+0:15", "±0", or the baseline itself on the first test.
    private var change: String {
        let p = progress
        if p.points.count == 1 { return Training.amount(p.baseline.value, p.kind) }
        let sign = p.change > 0 ? "+" : p.change < 0 ? "−" : "±"
        return sign + Training.amount(abs(p.change), p.kind)
    }

    private var accessibility: String {
        let p = progress, unit = p.kind == .hold ? "seconds" : "reps"
        if p.points.count == 1 { return "\(p.name), baseline \(p.baseline.value) \(unit)" }
        return "\(p.name), from \(p.baseline.value) to \(p.latest.value) \(unit), best \(p.bestValue)"
    }
}
