// Routines: pick the one Today's Up next follows, add a built-in program or a blank one, and edit sessions and
// exercises (sets × reps, rest, the jump after a good session, warm-ups, a first weight).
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
                        ForEach(Training.commonExercises, id: \.self) { name in Button(name) { addExercise(name, to: s) } }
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
                Text("rest \(Training.clock(e.restS)) · +\(Training.weight(e.incrementKg, units.weight))\(e.warmup ? " · warm-ups" : "")")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Text("\(e.sets)×\(e.reps)").monospacedDigit().foregroundStyle(.secondary)
        }
    }

    private func addExercise(_ name: String, to session: Int) {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, routine.sessions.indices.contains(session) else { return }
        let lower = trimmed.lowercased()
        let jumps = lower.contains("deadlift") && !lower.contains("romanian") ? 2.0 : 1.0
        routine.sessions[session].exercises.append(RoutineExercise(name: trimmed, incrementKg: Training.stepKg(units.weight) * jumps))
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
                Stepper("\(exercise.sets) set\(exercise.sets == 1 ? "" : "s")", value: $exercise.sets, in: 1...10)
                Stepper("\(exercise.reps) rep\(exercise.reps == 1 ? "" : "s") per set", value: $exercise.reps, in: 1...30)
                Toggle("Warm-up sets", isOn: $exercise.warmup).tint(Palette.accent)
            } footer: {
                Text("Warm-ups are the empty bar twice for 5, then about 40%, 60% and 80% of the work weight.")
            }
            Section {
                Picker("Rest", selection: $exercise.restS) {
                    ForEach([60, 90, 120, 150, 180, 240, 300], id: \.self) { s in Text(Training.clock(s)).tag(s) }
                }
                Stepper(value: Binding(get: { unit.fromKg(exercise.incrementKg) },
                                       set: { exercise.incrementKg = unit.toKg(max(0, $0)) }),
                        in: 0...50, step: unit == .lb ? 2.5 : 1.25) {
                    LabeledContent("Add after a good session", value: Training.weight(exercise.incrementKg, unit))
                }
            } footer: {
                Text("A missed set rests 2 minutes longer, and the next session repeats the weight.")
            }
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
        .navigationTitle(exercise.name)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { startText = exercise.weightKg.map { Training.weightValue($0, unit) } ?? "" }
    }
}
