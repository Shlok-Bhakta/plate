// Today's Exercise section, after the meals: the selected day's workouts only (Plate lifts, with the Watch's
// recording of one folded into it, and Apple Watch workouts on their own, read on the phone until the server's
// copy arrives), the workout in progress, and on today the routine's next session with Start, under the last
// few days' newest Watch workout while today has none. No history: aggregates are for the agent
// (`food workout`), and the bodyweight test's progress is in Trends. Picking a program the first time makes it
// a synced routine.
import SwiftUI

struct ExerciseSection: View {
    var day: String
    @Environment(Store.self) private var store
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("train.routine") private var routineID = ""
    @State private var editingRoutines = false
    @State private var pickingProgram = false
    @State private var center = WorkoutCenter.shared

    private var isToday: Bool { day == Days.today }
    private var routine: Routine? { store.routine(id: routineID) ?? store.routines.first }

    var body: some View {
        let all = store.workouts(on: day)
        let watch = Training.watchRecordings(all)
        let folded = Set(watch.values.map(\.id))
        let done = all.filter { !$0.isActive && !folded.contains($0.id) }.sorted { $0.startedAt < $1.startedAt }
        let active = isToday ? store.activeWorkout : nil
        let lifted = done.contains { !$0.isFromHealth && $0.routineID == routine?.id }
        Section {
            header(done)
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 12, leading: Space.l, bottom: 4, trailing: 6))
                .modifier(Sheets(routineID: $routineID, editingRoutines: $editingRoutines, pickingProgram: $pickingProgram))
                .task(id: day) { await PhoneWorkouts.refresh() }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active { Task { await PhoneWorkouts.refresh() } }
                }
            ForEach(done) { w in
                if w.isFromHealth { HealthWorkoutRow(workout: w) } else { WorkoutRow(workout: w, watch: watch[w.id]) }
            }
            if isToday && done.isEmpty && active == nil, let recent = store.recentHealthWorkout(before: day) {
                RecentHealthRow(workout: recent)
            }
            if let active {
                ActiveWorkoutRow(workout: active)
            } else if isToday && !lifted {
                if let routine {
                    UpNextRow(routine: routine)
                        .id(routine.id) // a session picked for one routine doesn't carry over to another
                } else {
                    Button { pickingProgram = true } label: {
                        Label("Pick a program", systemImage: "figure.strengthtraining.traditional")
                            .font(.subheadline.weight(.medium))
                    }
                    .tint(Palette.accentInk)
                }
            }
            if done.isEmpty && active == nil && !isToday {
                Text("No exercise").font(.subheadline).foregroundStyle(.tertiary).dayShifted()
            }
        } footer: {
            if done.contains(where: \.isFromHealth) {
                Text("Apple Watch calories are already in your active energy, so they don't change your calorie goal.")
            }
        }
    }

    /// "Exercise   45 min · 449 kcal   ⋯"
    private func header(_ done: [Workout]) -> some View {
        HStack(spacing: 8) {
            Text("Exercise").font(.headline)
            Spacer(minLength: 8)
            let minutes = done.reduce(0) { $0 + $1.duration() } / 60
            let active = store.activity(for: day).activeKcal
            let parts = (minutes > 0 ? ["\(minutes) min"] : []) + (active.map { ["\(Fmt.whole($0)) kcal"] } ?? [])
            if !parts.isEmpty {
                Text(parts.joined(separator: " · "))
                    .numberFont(17, .semibold, relativeTo: .headline)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("\(minutes) minutes of workouts" + (active.map { ", \(Fmt.whole($0)) active calories" } ?? ""))
            }
            if isToday { menu } else { Color.clear.frame(width: 6, height: 44) }
        }
        .dayShifted()
    }

    private var menu: some View {
        Menu {
            if store.routines.count > 1 {
                Picker("Routine", selection: Binding(get: { routine?.id ?? "" }, set: { routineID = $0 })) {
                    ForEach(store.routines) { r in Text(r.name).tag(r.id) }
                }
            }
            Button { editingRoutines = true } label: { Label("Routines", systemImage: "list.bullet.rectangle") }
            Button { center.start(copying: nil) } label: { Label("Empty workout", systemImage: "plus.square.dashed") }
                .disabled(store.activeWorkout != nil)
            Button { center.startTest() } label: { Label(Training.testName, systemImage: "figure.core.training") }
                .disabled(store.activeWorkout != nil)
            Menu("Quick 15") {
                ForEach(Training.Quick15.allCases) { kind in
                    Button { center.startQuick15(kind) } label: {
                        Label(kind.title, systemImage: kind == .mobility ? "figure.flexibility" : "bolt.heart")
                    }
                    .disabled(store.activeWorkout != nil && kind != .mobility)
                }
            }
            Section("Stretch") {
                ForEach(StretchKind.allCases) { kind in
                    Button { center.stretching = StretchRequest(kind: kind) } label: {
                        Label("\(kind.title) · \(kind.minutesLabel)", systemImage: kind.symbol)
                    }
                }
            }
        } label: {
            Image(systemName: "ellipsis.circle.fill")
                .font(.system(size: 26))
                .symbolRenderingMode(.palette)
                .foregroundStyle(Palette.accentInk, Palette.chip)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("Workout options")
    }
}

/// "🚶 Walking · Yesterday · 102 min · 713 kcal": the last few days' newest Watch workout, while today has none.
/// Tapping it goes to that day.
private struct RecentHealthRow: View {
    var workout: Workout
    @Environment(Router.self) private var router

    var body: some View {
        let stats = HealthWorkoutRow.stats(workout, duration: true).filter { $0.label == "Time" || $0.label == "Active kcal" }
        Button { router.day = workout.day } label: {
            Label {
                Text(([workout.name, Days.title(workout.day)] + stats.map(\.text)).joined(separator: " · "))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            } icon: {
                Image(systemName: HealthWorkoutRow.symbol(workout.activity))
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .monospacedDigit()
        }
        .buttonStyle(.plain)
        .dayShifted()
        .accessibilityLabel("\(workout.name), \(Days.title(workout.day))" + stats.map { ", \($0.value) \($0.label)" }.joined())
        .accessibilityHint("Shows that day")
    }
}

/// On the header row only: a modifier on the Section would apply to every row.
private struct Sheets: ViewModifier {
    @Binding var routineID: String
    @Binding var editingRoutines: Bool
    @Binding var pickingProgram: Bool
    @Environment(Store.self) private var store

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $editingRoutines) { RoutinesSheet(selectedID: $routineID) }
            .sheet(isPresented: $pickingProgram) {
                NavigationStack {
                    ScrollView {
                        ProgramPicker { picked in
                            store.save(routine: picked)
                            routineID = picked.id
                            pickingProgram = false
                        }
                        .padding(Space.l)
                    }
                    .background(Palette.background)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("Cancel") { pickingProgram = false } }
                    }
                }
            }
    }
}

// MARK: - Up next

/// The routine's next session at today's weights, an exercise a line ("Squat  115 lb  3×5"), and Start.
private struct UpNextRow: View {
    var routine: Routine
    @Environment(Store.self) private var store
    @Environment(\.units) private var units
    @State private var session: Int?
    @AppStorage(Training.smallestPlateKey) private var smallestPlate = 0.0

    private var center: WorkoutCenter { .shared }
    private var next: Int { Training.nextSession(for: routine, in: store.workouts) }
    private var index: Int { min(session ?? next, max(0, routine.sessions.count - 1)) }

    var body: some View {
        if routine.sessions.isEmpty {
            Text("\(routine.name) has no sessions yet. Add some in Routines.").font(.subheadline).foregroundStyle(.secondary)
        } else {
            let plan = routine.sessions[index]
            VStack(alignment: .leading, spacing: Space.s) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Up next · \(routine.name)").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                        Text(plan.name).font(.title3.weight(.semibold))
                    }
                    Spacer()
                    if routine.sessions.count > 1 {
                        Menu {
                            ForEach(Array(routine.sessions.enumerated()), id: \.offset) { i, s in
                                Button { session = i } label: {
                                    if i == index { Label(s.name, systemImage: "checkmark") } else { Text(s.name) }
                                }
                            }
                            Divider()
                            Toggle("Warm-up stretches first", isOn: Binding(get: { routine.stretch }, set: { on in
                                var r = routine
                                r.stretch = on
                                store.save(routine: r)
                            }))
                        } label: {
                            Text("Change").font(.subheadline.weight(.medium))
                        }
                        .tint(Palette.accentInk)
                    }
                }
                VStack(spacing: 6) {
                    ForEach(Array(plan.exercises.enumerated()), id: \.offset) { _, e in plannedRow(e) }
                }
                if routine.sessions.contains(where: { $0.exercises.contains { $0.kind != .weight } }) { testDue }
                Button {
                    center.start(routine, session: index, stretchFirst: routine.stretch)
                    session = nil
                } label: {
                    Label("Start \(plan.name)", systemImage: "play.fill")
                        .font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 30)
                }
                .buttonStyle(.glassProminent)
                .tint(Palette.accent)
                .padding(.top, Space.xs)
            }
            .padding(.vertical, Space.xs)
        }
    }
}

/// "Squat          65 lb  3×5", "Push-up  BW  3×12", "Plank  3×0:35", and under a lift that's stalled three
/// times, why it's lighter today.
private extension UpNextRow {
    func plannedRow(_ e: RoutineExercise) -> some View {
        let planned = Training.planned(e, history: store.workouts, unit: units.weight, smallestPlate: smallestPlate)
        let target = planned.workSets.first?.target ?? e.reps
        let deload = e.kind == .weight ? Training.deload(of: e.name, in: store.workouts, unit: units.weight,
                                                         smallestPlate: smallestPlate) : nil
        return VStack(alignment: .leading, spacing: 2) {
            plannedLine(e, planned: planned, target: target)
            if let deload {
                Label("Stalled \(deload.stalls)× at \(Training.weight(deload.fromKg, units.weight)) · 10% off to build back up",
                      systemImage: "arrow.down.right")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func plannedLine(_ e: RoutineExercise, planned: WorkoutExercise, target: Int) -> some View {
        HStack(spacing: Space.s) {
            Text(e.name).font(.subheadline)
            Spacer(minLength: Space.s)
            if e.kind != .hold {
                Text(e.max ? "max" : Training.load(planned.workWeightKg ?? 0, e.kind, units.weight))
                    .font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
            }
            Text(e.max ? "\(e.sets)×max" : "\(e.sets)×\(Training.amount(target, e.kind))")
                .numberFont(14, .semibold, relativeTo: .subheadline)
                .foregroundStyle(Palette.accentInk)
                .frame(minWidth: 40, minHeight: 26)
                .background(Palette.accent.opacity(0.16), in: .rect(cornerRadius: 8, style: .continuous))
        }
        .accessibilityElement(children: .combine)
    }
}

/// The bodyweight test, when there's never been one or the last is four weeks old: the baseline everything
/// is measured against, then the check on how it's grown.
private extension UpNextRow {
    @ViewBuilder var testDue: some View {
        let last = Training.lastTest(in: store.workouts)
        let age = last.map { Days.between($0.day, Days.today) } ?? .max
        if age >= Training.testEveryDays {
            Button { center.startTest() } label: {
                Label(last == nil ? "Take the bodyweight test first to set your baseline"
                      : "Bodyweight test due · last one \(age) days ago", systemImage: "figure.core.training")
                    .font(.footnote.weight(.medium))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)
            .foregroundStyle(Palette.accentInk)
            .padding(.top, 2)
        }
    }
}

// MARK: - In progress

private struct ActiveWorkoutRow: View {
    var workout: Workout
    @State private var center = WorkoutCenter.shared

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("In progress").font(.caption.weight(.medium)).foregroundStyle(Palette.accentInk)
                        Text(workout.name).font(.title3.weight(.semibold))
                    }
                    Spacer()
                    Text(Training.clock(workout.duration())).numberFont(20, .semibold, relativeTo: .title3)
                        .foregroundStyle(.secondary)
                }
            }
            CapsuleBar(fraction: workout.workSetCount == 0 ? 0 : Double(workout.doneWorkSets) / Double(workout.workSetCount),
                       height: 6, fill: Palette.accent)
            Text("\(workout.doneWorkSets) of \(workout.workSetCount) work sets").font(.caption).foregroundStyle(.secondary)
            HStack(spacing: Space.m) {
                Button { center.presented = workout.id } label: {
                    Label("Resume", systemImage: "play.fill").font(.headline).frame(maxWidth: .infinity, minHeight: 30)
                }
                .buttonStyle(.glassProminent)
                .tint(Palette.accent)
                Button { center.finish(workout.id) } label: {
                    Text("Finish").font(.headline).frame(minHeight: 30).padding(.horizontal, Space.s)
                }
                .buttonStyle(.glass)
            }
        }
        .padding(.vertical, Space.xs)
    }
}

// MARK: - First run

/// No routine yet: the built-in programs, or start from scratch.
private struct ProgramPicker: View {
    var pick: (Routine) -> Void
    @Environment(\.units) private var units

    var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            Text("Pick a program").font(.system(.title, design: .rounded, weight: .bold))
            Text("Plate works out each session from your last one: a little more weight (or a rep more, or a few seconds longer) when every set hits its target, the same when one doesn't, and 10% off a lift that's stalled three times running.")
                .font(.subheadline).foregroundStyle(.secondary)
            ForEach(Training.presets(units.weight), id: \.name) { preset in
                Button { pick(preset) } label: { programRow(preset) }
                    .buttonStyle(.plain)
            }
            Button {
                pick(Routine(name: "My routine", sessions: [RoutineSession(name: "Workout A")]))
            } label: {
                Label("Start from scratch", systemImage: "square.and.pencil").font(.subheadline.weight(.medium))
            }
            .tint(Palette.accentInk)
            .padding(.top, Space.xs)
        }
    }

    private func programRow(_ r: Routine) -> some View {
        HStack(spacing: Space.m) {
            let bodyweight = r.sessions.allSatisfy { $0.exercises.allSatisfy { $0.kind != .weight } }
            Image(systemName: bodyweight ? "figure.core.training" : "figure.strengthtraining.traditional")
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .background(Palette.accent, in: .rect(cornerRadius: 12, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(r.name).font(.headline)
                Text(r.sessions.map { s in s.exercises.map(\.name).joined(separator: ", ") }.joined(separator: " / "))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
        }
        .padding(Space.m)
        .background(Palette.card, in: .rect(cornerRadius: 18, style: .continuous))
        .contentShape(Rectangle())
    }
}
