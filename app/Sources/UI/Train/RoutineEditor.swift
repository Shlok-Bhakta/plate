// Routines: pick the one Today's Up next follows, add a built-in program or a blank one, and edit sessions and
// exercises (weights, bodyweight or a hold; sets × reps or seconds, rest, the jump after a good session,
// warm-ups, a first weight, max effort).
import SwiftUI

struct RoutinesSheet: View {
    @Binding var selectedID: String
    @Environment(Store.self) private var store
    @Environment(\.units) private var units
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(store.routines) { r in
                        NavigationLink {
                            RoutineEditView(routine: r)
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(r.name).font(.body.weight(.medium))
                                    Text(r.sessions.map(\.name).joined(separator: ", "))
                                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer()
                                if r.id == current?.id {
                                    Image(systemName: "checkmark").foregroundStyle(Palette.accent).fontWeight(.semibold)
                                }
                            }
                        }
                        .swipeActions(edge: .leading) {
                            Button("Use") { selectedID = r.id }.tint(Palette.accent)
                        }
                        .contextMenu {
                            Button { selectedID = r.id } label: { Label("Follow this routine", systemImage: "checkmark") }
                        }
                    }
                    .onDelete { offsets in
                        for i in offsets { store.deleteRoutine(id: store.routines[i].id) }
                    }
                } footer: {
                    Text("The checked routine is the one Train follows. Swipe right on another to switch.")
                }
                Section("Add") {
                    ForEach(Training.presets(units.weight), id: \.name) { preset in
                        Button { add(preset) } label: { Label(preset.name, systemImage: "plus.circle") }
                    }
                    Button { add(Routine(name: "My routine", sessions: [RoutineSession(name: "Workout A")])) } label: {
                        Label("Blank routine", systemImage: "square.and.pencil")
                    }
                }
            }
            .navigationTitle("Routines")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done", role: .confirm) { dismiss() } }
            }
        }
    }

    private var current: Routine? { store.routine(id: selectedID) ?? store.routines.first }

    private func add(_ r: Routine) {
        store.save(routine: r)
        selectedID = r.id
        Haptics.light()
    }
}

/// One routine, edited in place: changes save as you go.
struct RoutineEditView: View {
    @Environment(Store.self) private var store
    @Environment(\.units) private var units
    @State var routine: Routine
    @State private var addingTo: Int?
    @State private var newName = ""

    var body: some View {
        Form {
            Section {
                TextField("Name", text: $routine.name)
                Toggle("Warm-up stretches first", isOn: $routine.stretch).tint(Palette.accent)
            } footer: {
                Text("Sessions rotate in order: after Workout A comes Workout B, then A again.")
            }
            ForEach(routine.sessions.indices, id: \.self) { s in
                Section {
                    TextField("Session name", text: $routine.sessions[s].name).font(.headline)
                    ForEach(routine.sessions[s].exercises.indices, id: \.self) { e in
                        NavigationLink {
                            RoutineExerciseEditor(exercise: $routine.sessions[s].exercises[e])
                        } label: {
                            exerciseRow(routine.sessions[s].exercises[e])
                        }
                    }
                    .onDelete { routine.sessions[s].exercises.remove(atOffsets: $0) }
                    .onMove { routine.sessions[s].exercises.move(fromOffsets: $0, toOffset: $1) }
                    Menu {
                        ExerciseChoices { addExercise($0, to: s) }
                        Divider()
                        Button("Other…") { newName = ""; addingTo = s }
                    } label: {
                        Label("Add exercise", systemImage: "plus")
                    }
                } footer: {
                    if routine.sessions.count > 1 {
                        Button("Remove \(routine.sessions[s].name)", role: .destructive) { routine.sessions.remove(at: s) }
                            .font(.footnote)
                    }
                }
            }
            Section {
                Button {
                    let letter = Character(UnicodeScalar(UInt8(65 + min(routine.sessions.count, 25))))
                    routine.sessions.append(RoutineSession(name: "Workout \(letter)"))
                } label: {
                    Label("Add session", systemImage: "plus.rectangle.on.rectangle")
                }
            }
        }
        .navigationTitle(routine.name.isEmpty ? "Routine" : routine.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { EditButton() }
        .onChange(of: routine) { _, r in
            guard let live = store.routine(id: r.id), !Self.same(live, r) else { return }
            store.save(routine: r)
        }
        // A change made elsewhere (Up next's stretch toggle, another device): show it rather than save over it.
        .onChange(of: store.routine(id: routine.id)) { _, live in
            if let live, !Self.same(live, routine) { routine = live }
        }
        .alert("Add exercise", isPresented: Binding(get: { addingTo != nil }, set: { if !$0 { addingTo = nil } })) {
            TextField("Exercise", text: $newName)
            Button("Add") { if let s = addingTo { addExercise(newName, to: s) } }
            Button("Cancel", role: .cancel) {}
        }
    }

    /// The same routine apart from when it was saved.
    private static func same(_ a: Routine, _ b: Routine) -> Bool {
        var b = b
        b.updatedAt = a.updatedAt
        b.version = a.version
        return a == b
    }

    private func exerciseRow(_ e: RoutineExercise) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(e.name)
                Text(detail(e)).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Text(e.max ? "\(e.sets)×max" : "\(e.sets)×\(Training.amount(e.reps, e.kind))").monospacedDigit().foregroundStyle(.secondary)
        }
    }

    /// "rest 3:00 · +5 lb · warm-ups", "bodyweight · rest 1:30 · +1 rep", "hold · rest 1:00 · +5 s"
    private func detail(_ e: RoutineExercise) -> String {
        let rest = "rest \(Training.clock(e.restS))"
        switch e.kind {
        case .weight: return "\(rest) · +\(Training.weight(e.incrementKg, units.weight))\(e.warmup ? " · warm-ups" : "")"
        case .bodyweight: return "bodyweight · \(rest)" + (e.max ? " · max effort" : " · +\(e.increment) rep\(e.increment == 1 ? "" : "s")")
        case .hold: return "hold · \(rest)" + (e.max ? " · max effort" : " · +\(e.increment) s")
        }
    }

    private func addExercise(_ name: String, to session: Int) {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, routine.sessions.indices.contains(session) else { return }
        let lower = trimmed.lowercased()
        switch Training.kind(of: trimmed, history: store.workouts) {
        case .weight:
            let jumps = lower.contains("deadlift") && !lower.contains("romanian") ? 2.0 : 1.0
            routine.sessions[session].exercises.append(RoutineExercise(name: trimmed, incrementKg: Training.stepKg(units.weight) * jumps))
        case .bodyweight:
            routine.sessions[session].exercises.append(RoutineExercise(name: trimmed, kind: .bodyweight, reps: 10, increment: 1))
        case .hold:
            routine.sessions[session].exercises.append(RoutineExercise(name: trimmed, kind: .hold, reps: 30, increment: 5, restS: 60))
        }
    }
}

struct RoutineExerciseEditor: View {
    @Binding var exercise: RoutineExercise
    @Environment(\.units) private var units
    @State private var startText = ""

    private var unit: BodyWeightUnit { units.weight }

    var body: some View {
        Form {
            Section {
                TextField("Exercise", text: $exercise.name)
                Picker("Measured in", selection: Binding(get: { exercise.kind }, set: { kind in
                    exercise.kind = kind
                    if kind != .weight { exercise.warmup = false }
                    if kind == .hold { exercise.capS = nil }
                    if kind == .hold && exercise.reps < 10 { exercise.reps = 30; exercise.increment = 5 }
                })) {
                    ForEach(ExerciseKind.allCases) { Text($0.title).tag($0) }
                }
            } footer: {
                if exercise.kind == .hold { Text("Seconds held, like a plank.") }
                else if exercise.kind == .bodyweight { Text("Reps of your own weight. You can add weight to a set during the workout.") }
            }
            if exercise.kind == .weight {
                Section {
                    Stepper("\(exercise.sets) set\(exercise.sets == 1 ? "" : "s")", value: $exercise.sets, in: 1...10)
                    Stepper("\(exercise.reps) rep\(exercise.reps == 1 ? "" : "s") per set", value: $exercise.reps, in: 1...30)
                    Toggle("Warm-up sets", isOn: $exercise.warmup).tint(Palette.accent)
                } footer: {
                    Text("Warm-ups are the empty bar twice for 5, then about 40%, 60% and 80% of the work weight.")
                }
            } else {
                bodyweight
            }
            Section {
                Picker("Rest", selection: $exercise.restS) {
                    ForEach([30, 45, 60, 90, 120, 150, 180, 240, 300], id: \.self) { s in Text(Training.clock(s)).tag(s) }
                }
                if exercise.kind == .weight {
                    Stepper(value: Binding(get: { unit.fromKg(exercise.incrementKg) },
                                           set: { exercise.incrementKg = unit.toKg(max(0, $0)) }),
                            in: 0...50, step: unit == .lb ? 2.5 : 1.25) {
                        LabeledContent("Add after a good session", value: Training.weight(exercise.incrementKg, unit))
                    }
                } else if !exercise.max {
                    Stepper(value: $exercise.increment, in: 0...(exercise.kind == .hold ? 60 : 10), step: exercise.kind == .hold ? 5 : 1) {
                        LabeledContent("Add after a good session",
                                       value: exercise.kind == .hold ? "\(exercise.increment) s" : "\(exercise.increment) rep\(exercise.increment == 1 ? "" : "s")")
                    }
                }
            } footer: {
                Text(exercise.kind == .weight ? "A missed set rests 2 minutes longer, and the next session repeats the weight."
                     : "A missed set rests 2 minutes longer, and the next session repeats the same number.")
            }
            if exercise.kind == .weight { firstWeight }
        }
        .navigationTitle(exercise.name)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { startText = exercise.weightKg.map { Training.weightValue($0, unit) } ?? "" }
    }

    /// Sets, reps (or seconds) per set, and max effort, for a bodyweight exercise or a hold.
    @ViewBuilder private var bodyweight: some View {
        let hold = exercise.kind == .hold
        Section {
            Stepper("\(exercise.sets) set\(exercise.sets == 1 ? "" : "s")", value: $exercise.sets, in: 1...10)
            Toggle("Max effort", isOn: $exercise.max).tint(Palette.accent)
            if exercise.max {
                if !hold {
                    Picker("Time limit", selection: Binding(get: { exercise.capS ?? 0 }, set: { exercise.capS = $0 > 0 ? $0 : nil })) {
                        Text("None").tag(0)
                        ForEach([30, 60, 120], id: \.self) { s in Text(Training.clock(s)).tag(s) }
                    }
                }
            } else if hold {
                Stepper(value: $exercise.reps, in: 5...600, step: 5) {
                    LabeledContent("Hold each set", value: Training.clock(exercise.reps))
                }
            } else {
                Stepper("\(exercise.reps) rep\(exercise.reps == 1 ? "" : "s") per set", value: $exercise.reps, in: 1...100)
            }
        } footer: {
            Text(exercise.max ? "As many as you can each set, aiming at your best so far. Max efforts are what Trends charts."
                 : "Until you've done it once, the first session starts at 60% of your best max effort, if you have one.")
        }
    }

    private var firstWeight: some View {
        Section {
            HStack {
                TextField("Empty bar", text: $startText)
                    .keyboardType(.decimalPad)
                    .onChange(of: startText) { _, t in exercise.weightKg = Fmt.parse(t).map(unit.toKg) }
                Text(unit.symbol).foregroundStyle(.secondary)
            }
        } header: {
            Text("First weight")
        } footer: {
            Text("Used until you've done this exercise once; after that each session follows from the last.")
        }
    }
}
