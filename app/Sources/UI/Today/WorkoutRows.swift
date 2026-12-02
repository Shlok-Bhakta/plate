// A finished workout in Today's Exercise section: name, time, each exercise's work sets grouped by weight
// ("65 lb ⑤⑤⑤", a record starred) and what the Watch recorded of it. Tap to edit; swipe for Again and Delete. An Apple Watch
// workout on its own (the elliptical, a run) gets HealthWorkoutRow: its activity, time, energy and heart rate.
import SwiftUI

struct WorkoutRow: View {
    var workout: Workout
    /// The Apple Watch's recording of the same session, if it made one.
    var watch: Workout?
    @Environment(Store.self) private var store
    @Environment(\.units) private var units
    @State private var confirmDelete = false

    private var center: WorkoutCenter { .shared }

    var body: some View {
        Button { center.presented = workout.id } label: {
            VStack(alignment: .leading, spacing: Space.s) {
                HStack(alignment: .firstTextBaseline) {
                    Text(workout.name).font(.body.weight(.semibold))
                    Spacer()
                    Text(subtitle).font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
                }
                .accessibilityElement(children: .combine)
                let records = Training.records(in: workout, history: store.workouts)
                VStack(spacing: Space.xs) {
                    ForEach(Array(workout.exercises.enumerated()), id: \.offset) { i, exercise in
                        row(exercise, records: Set(records.filter { $0.exercise == i }.map(\.set)))
                    }
                }
                if let watch { WatchLine(workout: watch) }
            }
            .padding(.vertical, Space.xs)
            .contentShape(Rectangle())
            .dayShifted()
        }
        .buttonStyle(.plain)
        .accessibilityHint("Opens it to edit")
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) { confirmDelete = true } label: { Label("Delete", systemImage: "trash") }
        }
        .swipeActions(edge: .leading) {
            Button { center.start(copying: workout) } label: { Label("Again", systemImage: "arrow.clockwise") }
                .tint(Palette.accent)
        }
        .confirmationDialog("Delete \(workout.name)?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { center.delete(workout.id) }
        }
    }

    /// "5:40 PM · 52 min · 4,215 lb"
    private var subtitle: String {
        let start = Date(timeIntervalSince1970: Double(workout.startedAt) / 1000)
        var parts = [start.formatted(date: .omitted, time: .shortened)]
        if workout.endedAt != nil { parts.append("\(max(1, workout.duration() / 60)) min") }
        if workout.volumeKg > 0 { parts.append("\(Training.weightValue(workout.volumeKg, units.weight)) \(units.weight.symbol)") }
        return parts.joined(separator: " · ")
    }

    private func row(_ exercise: WorkoutExercise, records: Set<Int>) -> some View {
        HStack(alignment: .center, spacing: Space.m) {
            VStack(alignment: .leading, spacing: 2) {
                Text(exercise.name).font(.body)
                if !exercise.warmupSets.isEmpty {
                    Text("\(exercise.warmupSets.count) warm-up").font(.caption).foregroundStyle(.tertiary)
                }
            }
            Spacer(minLength: Space.s)
            VStack(alignment: .trailing, spacing: 6) {
                let groups = Training.workGroups(exercise)
                if groups.isEmpty { Text("No sets").font(.subheadline).foregroundStyle(.tertiary) }
                ForEach(Array(groups.enumerated()), id: \.offset) { _, group in
                    HStack(spacing: 4) {
                        Text(label(exercise, group.weightKg))
                            .font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
                            .padding(.trailing, 4)
                        ForEach(group.sets, id: \.self) { i in
                            SetPill(workSet: exercise.sets[i], kind: exercise.kind, isRecord: records.contains(i))
                        }
                    }
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibility(exercise, records: records))
    }

    /// "65 lb", "BW", "hold", or "max" for a max effort.
    private func label(_ e: WorkoutExercise, _ kg: Double) -> String {
        e.isMaxEffort ? "max" : Training.load(kg, e.kind, units.weight)
    }

    private func accessibility(_ e: WorkoutExercise, records: Set<Int>) -> String {
        let sets = Training.workGroups(e).map { g in
            "\(label(e, g.weightKg)): " + g.sets.map { i in
                e.sets[i].reps.map { Training.amount($0, e.kind) + (e.sets[i].isRecord || records.contains(i) ? ", new best" : "") } ?? "not done"
            }.joined(separator: ", ")
        }
        return ([e.name] + sets).joined(separator: ". ")
    }
}

/// "Apple Watch · 230 kcal · avg 118 bpm" under a Plate workout the Watch also recorded.
private struct WatchLine: View {
    var workout: Workout

    var body: some View {
        Label {
            Text((["Apple Watch"] + HealthWorkoutRow.stats(workout).map(\.text)).joined(separator: " · "))
        } icon: {
            Image(systemName: "applewatch")
        }
        .font(.footnote).foregroundStyle(.secondary).monospacedDigit()
    }
}

struct HealthWorkoutRow: View {
    var workout: Workout
    @State private var confirmHide = false

    var body: some View {
        HStack(spacing: Space.m) {
            Image(systemName: Self.symbol(workout.activity))
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 36, height: 36)
                .background(Palette.active, in: .rect(cornerRadius: 10, style: .continuous))
            VStack(alignment: .leading, spacing: 1) {
                HStack(alignment: .firstTextBaseline) {
                    Text(workout.name).font(.body.weight(.semibold)).lineLimit(1)
                    Spacer()
                    if workout.endedAt != nil {
                        Text("\(max(1, (workout.duration() + 30) / 60)) min")
                            .numberFont(17, .semibold, relativeTo: .body)
                    }
                }
                Text(detail).font(.subheadline).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
        }
        .padding(.vertical, 2)
        .dayShifted()
        .accessibilityElement(children: .combine)
        .swipeActions(edge: .trailing) {
            // The phone's own read isn't a row to hide; the server's copy replaces it within the hour.
            if !workout.isFromPhone {
                Button(role: .destructive) { confirmHide = true } label: { Label("Hide", systemImage: "eye.slash") }
            }
        }
        .confirmationDialog("Hide \(workout.name)?", isPresented: $confirmHide, titleVisibility: .visible) {
            Button("Hide", role: .destructive) { WorkoutCenter.shared.delete(workout.id) }
        } message: {
            Text("It stays in Apple Health.")
        }
    }

    /// "7:45 AM · 449 kcal · avg 126 bpm · Apple Watch"
    private var detail: String {
        let start = Date(timeIntervalSince1970: Double(workout.startedAt) / 1000)
        return ([start.formatted(date: .omitted, time: .shortened)] + Self.stats(workout).map(\.text)
                + [workout.recordedBy ?? "Apple Health"]).joined(separator: " · ")
    }

    struct Stat { var value: String; var label: String; var text: String }

    static func stats(_ w: Workout, duration: Bool = false) -> [Stat] {
        var out: [Stat] = []
        if duration, w.endedAt != nil {
            let minutes = max(1, (w.duration() + 30) / 60)
            out.append(Stat(value: "\(minutes) min", label: "Time", text: "\(minutes) min"))
        }
        if let k = w.activeKcal { out.append(Stat(value: Fmt.whole(k), label: "Active kcal", text: "\(Fmt.whole(k)) kcal")) }
        if let hr = w.avgHeartRate { out.append(Stat(value: Fmt.whole(hr), label: "Avg bpm", text: "avg \(Fmt.whole(hr)) bpm")) }
        if let m = w.distanceM, m > 0 {
            let d = Measurement(value: m, unit: UnitLength.meters).formatted(.measurement(width: .abbreviated, usage: .road))
            out.append(Stat(value: d, label: "Distance", text: d))
        }
        return out
    }

    static func symbol(_ activity: String?) -> String {
        switch activity ?? "" {
        case "Elliptical": "figure.elliptical"
        case "Running": "figure.run"
        case "Walking": "figure.walk"
        case "Hiking": "figure.hiking"
        case "Cycling": "figure.outdoor.cycle"
        case "Swimming": "figure.pool.swim"
        case "Rowing": "figure.rower"
        case "TraditionalStrengthTraining": "figure.strengthtraining.traditional"
        case "FunctionalStrengthTraining": "figure.strengthtraining.functional"
        case "HighIntensityIntervalTraining": "figure.highintensity.intervaltraining"
        case "CoreTraining": "figure.core.training"
        case "StairClimbing", "Stairs": "figure.stair.stepper"
        case "Yoga": "figure.yoga"
        case "Pilates": "figure.pilates"
        case "Flexibility": "figure.flexibility"
        case "Cooldown": "figure.cooldown"
        case "Basketball": "figure.basketball"
        case "Soccer": "figure.soccer"
        case "Tennis", "Pickleball": "figure.tennis"
        case "Boxing", "Kickboxing", "MartialArts": "figure.boxing"
        case "JumpRope": "figure.jumprope"
        case "CardioDance", "SocialDance": "figure.dance"
        default: "figure.mixed.cardio"
        }
    }
}
