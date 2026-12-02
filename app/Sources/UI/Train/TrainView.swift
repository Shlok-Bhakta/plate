// The dedicated training home: today's next or active session, one-tap short work, routine and plate
// settings, recent sessions and the same lift-progress view used by Trends. Today keeps only a compact link.
import SwiftUI

struct TrainView: View {
    @Environment(Store.self) private var store
    @Environment(\.units) private var units
    @AppStorage("train.routine") private var routineID = ""
    @AppStorage(Training.smallestPlateKey) private var smallestPlate = 0.0
    @State private var editingRoutines = false
    @State private var center = WorkoutCenter.shared

    private var recent: [Workout] {
        store.workouts.filter { !$0.deleted && !$0.isActive }.sorted { $0.startedAt > $1.startedAt }
    }
    private var routine: Routine? { store.routine(id: routineID) ?? store.routines.first }

    var body: some View {
        NavigationStack {
            List {
                ExerciseSection(day: Days.today)
                quick15
                settings
                bodyweightTest
                let lifts = Training.liftProgress(in: store.workouts)
                if !lifts.isEmpty {
                    Section("Lift progress") { StrengthCard(lifts: lifts) }
                }
                Section("Recent workouts") {
                    ForEach(recent.prefix(8)) { workout in
                        if workout.isFromHealth { HealthWorkoutRow(workout: workout) }
                        else { WorkoutRow(workout: workout, watch: nil) }
                    }
                    if recent.isEmpty { Text("Your completed workouts will appear here.").foregroundStyle(.secondary) }
                }
            }
            .navigationTitle("Train")
            .sheet(isPresented: $editingRoutines) { RoutinesSheet(selectedID: $routineID) }
        }
    }

    private var quick15: some View {
        Section {
            ForEach(Training.Quick15.allCases) { kind in
                Button { center.startQuick15(kind) } label: {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(kind.title).foregroundStyle(.primary)
                            Text(quickDetail(kind)).font(.caption).foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: kind == .mobility ? "figure.flexibility" : "bolt.heart")
                            .foregroundStyle(Palette.accentInk)
                    }
                }
                .disabled(store.activeWorkout != nil && kind != .mobility)
            }
        } header: { Text("Quick 15") }
    }

    private func quickDetail(_ kind: Training.Quick15) -> String {
        switch kind {
        case .pushups: "One max set"
        case .plank: "One longest hold"
        case .goblet: "Dumbbell practice · 3×8"
        case .bodyweight: "Incline push-ups, squats, reverse lunges, calf raises, wall sit and dead hang"
        case .mobility: "Standing-only flow for hips, ankles, hamstrings and upper back"
        }
    }

    private var settings: some View {
        Section {
            Button { editingRoutines = true } label: {
                LabeledContent {
                    Text("Rest, accessory, sessions").font(.caption).foregroundStyle(.secondary)
                } label: { Label("Routine settings", systemImage: "list.bullet.rectangle") }
            }
            .tint(.primary)
            LabeledContent("Smallest plates") {
                Picker("Smallest plates", selection: $smallestPlate) {
                    Text(units.weight == .lb ? "2.5 lb" : "1.25 kg").tag(0.0)
                    Text(units.weight == .lb ? "5 lb" : "2.5 kg").tag(units.weight == .lb ? 5.0 : 2.5)
                }
                .pickerStyle(.segmented)
                .frame(width: 150)
            }
            if routine?.name.localizedCaseInsensitiveContains("Starting Strength") == true {
                Toggle("Lat pulldown accessory", isOn: Binding(get: { hasPulldown }, set: setPulldown))
                    .tint(Palette.accent)
            }
        } header: { Text("Training settings") }
          footer: { Text("Open Routine settings to change rest times or remove the pulldown accessory.") }
    }

    private var hasPulldown: Bool {
        routine?.sessions.contains { $0.exercises.contains { Training.sameExercise($0.name, "Lat Pulldown") } } == true
    }

    private func setPulldown(_ on: Bool) {
        guard var routine else { return }
        for i in routine.sessions.indices {
            routine.sessions[i].exercises.removeAll { Training.sameExercise($0.name, "Lat Pulldown") }
            if on {
                var pull = RoutineExercise(name: "Lat Pulldown", sets: 3, reps: 8, restS: 90,
                                           incrementKg: Training.stepKg(units.weight))
                pull.warmup = false
                routine.sessions[i].exercises.append(pull)
            }
        }
        store.save(routine: routine)
    }

    private var bodyweightTest: some View {
        Section {
            Button { center.startTest() } label: {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(Training.testName).foregroundStyle(.primary)
                        if let last = Training.lastTest(in: store.workouts) {
                            Text("Last taken \(Days.title(last.day))").font(.caption).foregroundStyle(.secondary)
                        } else {
                            Text("Set your baseline").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                } icon: { Image(systemName: "figure.core.training").foregroundStyle(Palette.accentInk) }
            }
            .disabled(store.activeWorkout != nil)
        } header: { Text("Check-in") }
    }
}

/// Today's compact exercise total and destination into Train; detailed workout controls live in the tab.
struct ExerciseSummarySection: View {
    var day: String
    @Environment(Store.self) private var store
    @Environment(Router.self) private var router

    var body: some View {
        let workouts = store.workouts(on: day).filter { !$0.deleted }
        let folded = Set(Training.watchRecordings(workouts).values.map(\.id))
        let minutes = workouts.filter { !$0.isActive && !folded.contains($0.id) }.reduce(0) { $0 + $1.duration() } / 60
        let kcal = store.activity(for: day).activeKcal
        Section {
            Button {
                router.tab = .train
            } label: {
                HStack(spacing: Space.m) {
                    Image(systemName: "figure.strengthtraining.traditional")
                        .font(.system(size: 20, weight: .semibold)).foregroundStyle(Palette.accentInk)
                        .frame(width: 40, height: 40).background(Palette.chip, in: .circle)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Exercise").font(.headline).foregroundStyle(.primary)
                        Text(detail(workouts, minutes: minutes, kcal: kcal))
                            .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                    Spacer()
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Opens the Train tab")
        }
    }

    private func detail(_ workouts: [Workout], minutes: Int, kcal: Double?) -> String {
        var parts: [String] = []
        if let active = workouts.first(where: \.isActive) { parts.append("\(active.name) in progress") }
        else if let names = workouts.filter({ !$0.isFromHealth }).map(\.name).nilIfEmpty { parts.append(names.joined(separator: ", ")) }
        if minutes > 0 { parts.append("\(minutes) min") }
        if let kcal { parts.append("\(Fmt.whole(kcal)) active kcal") }
        return parts.isEmpty ? "Up next, Quick 15, mobility and routines" : parts.joined(separator: " · ")
    }
}

private extension Array {
    var nilIfEmpty: Self? { isEmpty ? nil : self }
}
