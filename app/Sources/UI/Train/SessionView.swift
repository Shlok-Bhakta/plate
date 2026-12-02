// The workout screen, full screen over the tabs, after LiftLog: each exercise is a compact card with its
// optional warm-ups and a row of set buttons (reps over target on top, the set's weight underneath), then
// Add exercise, the totals and notes, with the rest timer docked at the bottom. Every change saves the workout.
// A finished workout opens here too, for editing. Holds and max efforts open the effort sheet (a timer and a
// count) instead of ticking off with a tap.
import SwiftUI

struct SessionView: View {
    var workoutID: String
    @Environment(Store.self) private var store
    @Environment(\.units) private var units
    @Environment(\.scenePhase) private var phase
    @State private var center = WorkoutCenter.shared
    @State private var weightEdit: WeightTarget?
    @State private var effort: EffortTarget?
    @State private var renaming = false
    @State private var name = ""
    @State private var note = ""
    @State private var confirmDiscard = false
    @State private var confirmFinish = false
    @State private var customExercise = false
    @State private var customName = ""
    @AppStorage(Training.smallestPlateKey) private var smallestPlate = 0.0
    @FocusState private var noteFocused: Bool

    /// Read through the store's observed list, so a tap redraws the screen as soon as it's saved.
    private var workout: Workout? { store.workout(id: workoutID) }

    var body: some View {
        NavigationStack {
            Group {
                if let w = workout {
                    content(w)
                } else {
                    ContentUnavailableView("Workout deleted", systemImage: "trash")
                }
            }
            .background(Palette.background)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbar }
        }
        .onAppear {
            note = workout?.note ?? ""
            if workout?.isActive == true { UIApplication.shared.isIdleTimerDisabled = true }
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            saveNote()
        }
        .onChange(of: phase) { _, now in if now != .active { saveNote() } }
        // A note changed elsewhere (sync, the agent): show it, so leaving doesn't save the old one back.
        .onChange(of: workout?.note) { _, n in if !noteFocused { note = n ?? "" } }
        .sheet(item: $weightEdit) { target in
            WeightEditor(title: target.title, subtitle: target.subtitle, kg: target.kg, stepKg: target.stepKg,
                         scope: target.scope, plates: target.plates) { kg, scope in
                setWeight(kg, target, scope: scope)
            }
        }
        .sheet(item: $effort) { target in
            EffortSheet(title: target.title, subtitle: target.subtitle, kind: target.kind, target: target.target,
                        isMax: target.isMax, capS: target.capS, initial: target.initial) { value in
                center.record(workoutID, exercise: target.exercise, set: target.set, value: value)
            }
        }
        .alert("Rename workout", isPresented: $renaming) {
            TextField("Name", text: $name)
            Button("Save") { center.update(workoutID) { $0.name = name.trimmingCharacters(in: .whitespaces).isEmpty ? $0.name : name } }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Add exercise", isPresented: $customExercise) {
            TextField("Exercise", text: $customName)
            Button("Add") { add(customName) }
            Button("Cancel", role: .cancel) {}
        }
        .toastHost()
    }

    // MARK: Layout

    private func content(_ w: Workout) -> some View {
        let next = w.isActive ? Training.nextUp(w) : nil
        let records = Training.records(in: w, history: store.workouts)
        return ScrollView {
            VStack(alignment: .leading, spacing: Space.m) {
                header(w)
                ForEach(Array(w.exercises.enumerated()), id: \.offset) { i, e in
                    ExerciseCard(workout: w, index: i, exercise: e, unit: units.weight,
                                 nextSet: next?.exercise == i ? next?.set : nil,
                                 records: Set(records.filter { $0.exercise == i }.map(\.set)),
                                 tap: { set in
                                     if e.kind == .hold || e.sets[set].max { effort = EffortTarget(workout: w, exercise: i, set: set) }
                                     else { center.tap(workoutID, exercise: i, set: set) }
                                 },
                                 editWeight: { set in weightEdit = WeightTarget(workout: w, exercise: i, set: set, unit: units.weight) },
                                 change: { change in center.update(workoutID) { change(&$0.exercises[i]) } },
                                 remove: { center.update(workoutID) { _ = $0.exercises.remove(at: i) } },
                                 move: { offset in center.update(workoutID) { w in
                                     let to = i + offset
                                     guard w.exercises.indices.contains(to) else { return }
                                     w.exercises.swapAt(i, to)
                                 } })
                }
                addExercise(w)
                totals(w)
                TextField("Notes: how it felt, cues for next time", text: $note, axis: .vertical)
                    .focused($noteFocused)
                    .lineLimit(2...6)
                    .onSubmit(saveNote)
                    .card(padding: Space.m)
                if !w.isActive { dayPicker(w) }
            }
            .padding(.horizontal, Space.l)
            .padding(.bottom, Space.xl)
        }
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom, spacing: Space.s) {
            if w.isActive, let running = center.rest(for: w) {
                RestBar(rest: running.rest, targetS: running.targetS, next: center.nextLabel(w))
                    .padding(.horizontal, Space.m)
                    .padding(.bottom, Space.xs)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(Motion.smooth, value: center.rest(for: w)?.rest)
    }

    /// "Workout B   12:41" over "3 of 7 work sets" and the progress line. Warm-ups don't count.
    private func header(_ w: Workout) -> some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            HStack(alignment: .firstTextBaseline) {
                Text(w.name).font(.system(.largeTitle, design: .rounded, weight: .bold)).lineLimit(1).minimumScaleFactor(0.7)
                Spacer()
                if w.isActive {
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        Text(Training.clock(w.duration())).numberFont(22, .semibold, relativeTo: .title2)
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("Elapsed \(w.duration() / 60) minutes")
                    }
                }
            }
            HStack(spacing: Space.s) {
                Text("\(w.doneWorkSets) of \(w.workSetCount) work sets")
                if let s = w.stretchS, s > 0 { Text("· stretched \(max(1, s / 60)) min") }
            }
            .font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
            CapsuleBar(fraction: w.workSetCount == 0 ? 0 : Double(w.doneWorkSets) / Double(w.workSetCount), height: 6, fill: Palette.accent)
                .padding(.top, 2)
                .animation(Motion.smooth, value: w.doneWorkSets)
            if w.isActive && w.allSets.allSatisfy({ !$0.isDone }) {
                Text(w.exercises.contains { $0.kind == .weight || $0.kind == .bodyweight && !$0.isMaxEffort }
                     ? "Tap a set when you've done it; tap again for a rep fewer. Hold it for exact reps."
                     : "Tap a set to time it or count it.")
                    .font(.footnote).foregroundStyle(.secondary)
                    .padding(.top, Space.xs)
            }
        }
        .padding(.top, Space.s)
        .padding(.bottom, Space.xs)
    }

    private func addExercise(_ w: Workout) -> some View {
        Menu {
            let used = Set(w.exercises.map { $0.name.lowercased() })
            ExerciseChoices(skipping: used) { add($0) }
            Divider()
            Button { customName = ""; customExercise = true } label: { Label("Other…", systemImage: "character.cursor.ibeam") }
        } label: {
            Label("Add exercise", systemImage: "plus")
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 36)
        }
        .buttonStyle(.glass)
        .tint(Palette.accentInk)
    }

    /// LiftLog's totals card: weight lifted, time, and the latest weigh-in.
    private func totals(_ w: Workout) -> some View {
        let kinds = Set(w.exercises.map(\.kind))
        let reps = w.exercises.filter { $0.kind == .bodyweight }.flatMap(\.workSets).compactMap(\.reps).reduce(0, +)
        let held = w.exercises.filter { $0.kind == .hold }.flatMap(\.workSets).compactMap(\.reps).reduce(0, +)
        return VStack(spacing: Space.s) {
            if kinds.contains(.weight) || w.volumeKg > 0 { totalRow("Weight lifted", Training.weight(w.volumeKg, units.weight)) }
            if kinds.contains(.bodyweight) { totalRow("Bodyweight reps", "\(reps)") }
            if kinds.contains(.hold) { totalRow("Time held", Training.clock(held)) }
            TimelineView(.periodic(from: .now, by: w.isActive ? 1 : 3600)) { _ in
                totalRow("Time", w.allSets.contains(where: \.isDone) || !w.isActive ? Training.clock(w.duration()) : "–")
            }
            if let weight = store.latestWeight {
                totalRow("Body weight", Training.weight(weight.kg, units.weight))
            }
        }
        .card(padding: Space.m)
    }

    private func totalRow(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).font(.subheadline).foregroundStyle(.secondary)
            Spacer()
            Text(value).numberFont(15, .semibold, relativeTo: .subheadline)
        }
        .accessibilityElement(children: .combine)
    }

    private func dayPicker(_ w: Workout) -> some View {
        DatePicker("Day", selection: Binding(get: { Days.date(w.day) }, set: { date in
            let day = Days.key(date)
            center.update(workoutID) { w in
                let shift = Days.between(w.day, day) * 86_400_000
                w.day = day
                w.startedAt += shift
                w.endedAt = w.endedAt.map { $0 + shift }
            }
        }), in: ...Days.now(), displayedComponents: .date)
        .card(padding: Space.m)
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button { center.presented = nil } label: {
                Image(systemName: workout?.isActive == false ? "xmark" : "chevron.down")
            }
            .accessibilityLabel(workout?.isActive == false ? "Close" : "Minimize workout")
        }
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Button { name = workout?.name ?? ""; renaming = true } label: { Label("Rename", systemImage: "pencil") }
                Button { center.stretching = StretchRequest(kind: .warmUp, workoutID: workoutID) } label: {
                    Label("Warm-up stretches", systemImage: "figure.flexibility")
                }
                Button { center.stretching = StretchRequest(kind: .coolDown, workoutID: workoutID) } label: {
                    Label("Cool-down stretches", systemImage: "figure.cooldown")
                }
                if workout?.isActive == false {
                    Button { center.update(workoutID) { $0.endedAt = nil } } label: {
                        Label("Resume workout", systemImage: "play")
                    }
                    .disabled(store.activeWorkout != nil)
                }
                Divider()
                Button(role: .destructive) { confirmDiscard = true } label: {
                    Label(workout?.isActive == true ? "Discard workout" : "Delete workout", systemImage: "trash")
                }
            } label: {
                Image(systemName: "ellipsis")
            }
            .confirmationDialog(workout?.isActive == true ? "Discard this workout?" : "Delete this workout?",
                                isPresented: $confirmDiscard, titleVisibility: .visible) {
                Button(workout?.isActive == true ? "Discard" : "Delete", role: .destructive) { center.delete(workoutID) }
            }
        }
        if workout?.isActive == true {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Finish") {
                    if let w = workout, w.doneWorkSets < w.workSetCount { confirmFinish = true } else { finish() }
                }
                .buttonStyle(.glassProminent)
                .tint(Palette.accent)
                .fontWeight(.semibold)
                .confirmationDialog(finishQuestion, isPresented: $confirmFinish, titleVisibility: .visible) {
                    Button("Finish") { finish() }
                    Button("Keep going", role: .cancel) {}
                } message: {
                    Text("Sets you haven't tapped are saved as not done.")
                }
            }
        }
    }

    private var finishQuestion: String {
        guard let w = workout else { return "Finish?" }
        let left = w.workSetCount - w.doneWorkSets
        return "Finish with \(left) work \(left == 1 ? "set" : "sets") not done?"
    }

    // MARK: Changes

    private func finish() {
        saveNote()
        center.finish(workoutID)
    }

    private func saveNote() {
        guard let w = workout, (w.note ?? "") != note else { return }
        center.update(workoutID) { $0.note = note.isEmpty ? nil : note }
    }

    private func add(_ name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        let history = store.workouts.filter { $0.id != workoutID }
        center.update(workoutID) { $0.exercises.append(Training.adding(trimmed, history: history, unit: units.weight)) }
        Haptics.light()
    }

    private func setWeight(_ kg: Double, _ target: WeightTarget, scope: Training.WeightScope) {
        let unit = units.weight
        center.update(workoutID) { w in
            guard w.exercises.indices.contains(target.exercise) else { return }
            Training.setWeight(kg, in: &w.exercises[target.exercise], from: target.set, scope: scope, unit: unit,
                               smallestPlate: smallestPlate)
        }
    }
}

/// The hold or max effort the effort sheet records.
struct EffortTarget: Identifiable {
    var id: String { "\(exercise)-\(set)" }
    var exercise: Int
    var set: Int
    var title: String
    var subtitle: String
    var kind: ExerciseKind
    var target: Int
    var isMax: Bool
    var capS: Int?
    var initial: Int?

    init(workout: Workout, exercise: Int, set: Int) {
        let e = workout.exercises[exercise], s = e.sets[set]
        let number = (e.workSets.count > 1 ? e.sets.indices.filter { !e.sets[$0].warmup }.firstIndex(of: set) : nil).map { $0 + 1 }
        self.exercise = exercise
        self.set = set
        title = e.name
        subtitle = s.max ? "Max effort" + (s.capS.map { " in \(Training.clock($0))" } ?? "") : number.map { "Set \($0)" } ?? ""
        kind = e.kind
        target = s.target
        isMax = s.max
        capS = s.capS
        initial = s.reps
    }
}

/// Exercises to add, by what they're measured in: weights, bodyweight and holds.
struct ExerciseChoices: View {
    var skipping: Set<String> = []
    var pick: (String) -> Void

    var body: some View {
        Menu("Weights") { names(Training.commonExercises) }
        Menu("Bodyweight") { names(Training.bodyweightExercises) }
        Menu("Holds") { names(Training.holdExercises) }
    }

    @ViewBuilder private func names(_ list: [String]) -> some View {
        ForEach(list.filter { !skipping.contains($0.lowercased()) }, id: \.self) { name in Button(name) { pick(name) } }
    }
}

/// The set whose weight the editor changes, and what it offers to change with it.
struct WeightTarget: Identifiable {
    var id: String { "\(exercise)-\(set)" }
    var exercise: Int
    var set: Int
    var title: String
    var subtitle: String
    var kg: Double
    var stepKg: Double
    var scope: Training.WeightScope
    /// A bar's plates; bodyweight's added load has none.
    var plates = true

    init(workout: Workout, exercise: Int, set: Int, unit: BodyWeightUnit) {
        let e = workout.exercises[exercise]
        let s = e.sets.indices.contains(set) ? e.sets[set] : WorkoutSet(weightKg: e.workWeightKg ?? 0, target: 5)
        let siblings = e.sets.indices.filter { e.sets[$0].warmup == s.warmup }
        let number = (siblings.firstIndex(of: set) ?? 0) + 1
        self.exercise = exercise
        self.set = set
        title = e.name
        subtitle = (s.warmup ? "Warm-up \(number)" : "Set \(number)") + (e.kind == .bodyweight ? " · added weight" : "")
        plates = e.kind == .weight && !Training.isMachine(e.name)
        kg = s.weightKg
        stepKg = e.incrementKg.flatMap { $0 > 0 ? $0 : nil } ?? Training.stepKg(unit)
        scope = s.warmup || s.isDone ? .set : .remaining
    }
}

// MARK: - Exercise card

private struct ExerciseCard: View {
    var workout: Workout
    var index: Int
    var exercise: WorkoutExercise
    var unit: BodyWeightUnit
    /// The set the rest is counting toward, when it's in this exercise.
    var nextSet: Int?
    /// Its sets that are records.
    var records: Set<Int> = []
    var tap: (Int) -> Void
    var editWeight: (Int) -> Void
    var change: ((inout WorkoutExercise) -> Void) -> Void
    var remove: () -> Void
    var move: (Int) -> Void
    @AppStorage(Training.smallestPlateKey) private var smallestPlate = 0.0

    private let workColumns = [GridItem(.adaptive(minimum: 62, maximum: 76), spacing: Space.s, alignment: .leading)]

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            HStack(alignment: .center, spacing: Space.s) {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 6) {
                        Text(exercise.name).font(.headline)
                        if exercise.isComplete {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(Palette.accent)
                                .transition(.scale.combined(with: .opacity))
                                .accessibilityLabel("Done")
                        }
                    }
                    Text(scheme).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
                Spacer(minLength: 0)
                menu
            }
            if !exercise.warmupSets.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 6) {
                        Text("Warm-up").font(.caption.weight(.medium)).foregroundStyle(.tertiary)
                        ForEach(indices(warmup: true), id: \.self) { i in
                            VStack(spacing: 3) {
                                WarmupChip(workSet: exercise.sets[i], weight: Training.weightValue(exercise.sets[i].weightKg, unit)) { tap(i) }
                                    .contextMenu { setMenu(i) }
                                if !Training.isMachine(exercise.name) { PlateBreakdownLabel(kg: exercise.sets[i].weightKg, unit: unit) }
                            }
                        }
                    }
                    .padding(.horizontal, Space.m)
                }
                .scrollIndicators(.hidden)
                .padding(.horizontal, -Space.m)
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Warm-ups, optional")
            }
            LazyVGrid(columns: workColumns, alignment: .leading, spacing: Space.s) {
                ForEach(indices(warmup: false), id: \.self) { i in
                    let s = exercise.sets[i]
                    let label = bottomLabel(s)
                    VStack(spacing: 3) {
                        SetButton(workSet: s, kind: exercise.kind, isNext: nextSet == i, isRecord: records.contains(i),
                                  weight: label.value, unit: label.unit,
                                  tap: { tap(i) }, editWeight: exercise.kind == .hold || s.max ? nil : { editWeight(i) })
                            .contextMenu { setMenu(i) }
                        if exercise.kind == .weight && !Training.isMachine(exercise.name) { PlateBreakdownLabel(kg: s.weightKg, unit: unit) }
                    }
                }
            }
        }
        .card(padding: Space.m)
        .animation(Motion.smooth, value: exercise.isComplete)
    }

    /// Under a set button: its weight, "BW" or the load added, "hold", or a max effort's limit.
    private func bottomLabel(_ s: WorkoutSet) -> (value: String, unit: String) {
        if s.max { return (s.capS.map { "in \(Training.clock($0))" } ?? "max", "") }
        switch exercise.kind {
        case .weight: return (Training.weightValue(s.weightKg, unit), unit.symbol)
        case .bodyweight: return s.weightKg > 0.01 ? ("+" + Training.weightValue(s.weightKg, unit), unit.symbol) : ("BW", "")
        case .hold: return ("hold", "")
        }
    }

    /// "3×5 · 65 lb · rest 3:00", "3×12 · bodyweight · rest 1:30", "3 × 0:30 hold", or "max in 1:00 · best 40".
    private var scheme: String {
        let work = exercise.workSets
        let reps = Set(work.map(\.target))
        var parts: [String]
        if exercise.isMaxEffort {
            let cap = work.first?.capS
            parts = ["max" + (cap.map { " in \(Training.clock($0))" } ?? " effort")]
            if let best = reps.max(), best > 0 { parts.append("best \(Training.amount(best, exercise.kind))") }
            return parts.joined(separator: " · ")
        }
        switch exercise.kind {
        case .weight:
            parts = [reps.count == 1 ? "\(work.count)×\(reps.first!)" : "\(work.count) sets"]
            if let kg = exercise.workWeightKg { parts.append(Training.weight(kg, unit)) }
        case .bodyweight:
            parts = [reps.count == 1 ? "\(work.count)×\(reps.first!)" : "\(work.count) sets",
                     Training.load(exercise.workWeightKg ?? 0, .bodyweight, unit).replacingOccurrences(of: "BW", with: "bodyweight")]
        case .hold:
            parts = [reps.count == 1 ? "\(work.count) × \(Training.clock(reps.first!)) hold" : "\(work.count) holds"]
        }
        parts.append("rest \(Training.clock(exercise.restS))")
        return parts.joined(separator: " · ")
    }

    private func indices(warmup: Bool) -> [Int] { exercise.sets.indices.filter { exercise.sets[$0].warmup == warmup } }

    @ViewBuilder private func setMenu(_ i: Int) -> some View {
        let s = exercise.sets[i]
        if exercise.kind == .hold || s.max {
            Button { tap(i) } label: { Label(exercise.kind == .hold ? "Time or enter it" : "Count it", systemImage: "timer") }
        } else {
            if s.warmup {
                Menu("Warm-up reps") {
                    ForEach(1...10, id: \.self) { r in
                        Button { change { $0.sets[i].target = r; $0.sets[i].reps = nil; $0.sets[i].at = nil } } label: {
                            if s.target == r { Label("\(r)", systemImage: "checkmark") } else { Text("\(r)") }
                        }
                    }
                }
            }
            Menu("Reps") {
                ForEach(0...max(s.target + 5, 10), id: \.self) { r in
                    Button { change { $0.sets[i].reps = r; if $0.sets[i].at == nil { $0.sets[i].at = nowMs() } } } label: {
                        if s.reps == r { Label("\(r)", systemImage: "checkmark") } else { Text("\(r)") }
                    }
                }
            }
            Button { editWeight(i) } label: {
                Label(exercise.kind == .bodyweight ? "Added weight" : "Weight", systemImage: "scalemass")
            }
        }
        if s.isDone {
            Button { change { $0.sets[i].reps = nil; $0.sets[i].at = nil } } label: {
                Label("Not done", systemImage: "arrow.uturn.backward")
            }
        }
        Button(role: .destructive) { change {
            let removedWarmup = $0.sets[i].warmup
            _ = $0.sets.remove(at: i)
            if removedWarmup { $0.warmup = false }
        } } label: { Label("Remove set", systemImage: "minus.circle") }
    }

    private var menu: some View {
        Menu {
            Button { change { e in
                let last = e.workSets.last
                e.sets.append(WorkoutSet(weightKg: last?.weightKg ?? e.workWeightKg ?? 0, target: last?.target ?? 5,
                                         max: last?.max ?? false, capS: last?.capS))
            } } label: { Label("Add set", systemImage: "plus.circle") }
            if !exercise.isMaxEffort {
                Menu {
                    let choices = exercise.kind == .hold ? [15, 20, 30, 45, 60, 90] : exercise.kind == .bodyweight ? [5, 8, 10, 12, 15, 20, 25] : [3, 5, 8, 10, 12]
                    ForEach(choices, id: \.self) { n in
                        Button(exercise.kind == .hold ? Training.clock(n) : "\(n) reps") {
                            change { e in for i in e.sets.indices where !e.sets[i].warmup { e.sets[i].target = n } }
                        }
                    }
                } label: { Label(exercise.kind == .hold ? "Time per set" : "Reps per set", systemImage: "number") }
            }
            Menu {
                ForEach([30, 45, 60, 90, 120, 180, 240, 300], id: \.self) { s in
                    Button { change { $0.restS = s } } label: {
                        if exercise.restS == s { Label(Training.clock(s), systemImage: "checkmark") } else { Text(Training.clock(s)) }
                    }
                }
            } label: { Label("Rest", systemImage: "timer") }
            if exercise.kind == .weight && !Training.isMachine(exercise.name) && exercise.warmupSets.isEmpty {
                Button { change { e in e.warmup = true; e.sets = Training.warmups(workKg: e.workWeightKg ?? 0, unit: unit, smallestPlate: smallestPlate) + e.sets } } label: {
                    Label("Add warm-up sets", systemImage: "flame")
                }
            } else if !exercise.warmupSets.isEmpty && !exercise.warmupSets.contains(where: \.isDone) {
                Button { change { e in e.warmup = false; e.sets.removeAll(where: \.warmup) } } label: { Label("Remove warm-ups", systemImage: "flame.slash") }
            }
            Divider()
            if index > 0 { Button { move(-1) } label: { Label("Move up", systemImage: "arrow.up") } }
            if index < workout.exercises.count - 1 { Button { move(1) } label: { Label("Move down", systemImage: "arrow.down") } }
            Button(role: .destructive, action: remove) { Label("Remove exercise", systemImage: "trash") }
        } label: {
            Image(systemName: "ellipsis").font(.system(size: 17, weight: .semibold)).foregroundStyle(.secondary)
                .frame(width: 36, height: 36).contentShape(Rectangle())
        }
        .accessibilityLabel("\(exercise.name) options")
    }
}

// MARK: - Rest timer

/// Docked at the bottom while resting, after LiftLog: the countdown big, what's next, +30 s and skip, and a
/// progress line. At zero it turns green, taps the hand, and counts up how far over the rest has run.
struct RestBar: View {
    var rest: Training.Rest
    var targetS: Int
    var next: String?
    private var center: WorkoutCenter { .shared }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let elapsed = max(0, Int(context.date.timeIntervalSince1970) - rest.since / 1000)
            RestBarContent(elapsed: elapsed, targetS: targetS, afterMissed: rest.afterMissed, next: next,
                           add: { center.addRest(rest) }, skip: { center.skipRest(rest) })
        }
    }
}

private struct RestBarContent: View {
    var elapsed: Int
    var targetS: Int
    var afterMissed: Bool
    var next: String?
    var add: () -> Void
    var skip: () -> Void

    private var done: Bool { elapsed >= targetS }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            HStack(spacing: Space.m) {
                Text(done ? "+" + Training.clock(elapsed - targetS) : Training.clock(targetS - elapsed))
                    .numberFont(34, .semibold, relativeTo: .largeTitle)
                    .foregroundStyle(done ? Palette.fiberInk : .primary)
                    .contentTransition(.numericText(countsDown: !done))
                    .animation(.snappy, value: elapsed)
                VStack(alignment: .leading, spacing: 1) {
                    Text(done ? "Rest's up" : afterMissed ? "Longer rest" : "Resting")
                        .scaledFont(12, .bold, relativeTo: .caption).tracking(0.8).textCase(.uppercase)
                        .foregroundStyle(done ? Palette.fiberInk : .secondary)
                    if let next { Text(next).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                }
                Spacer(minLength: 0)
                if !done {
                    Button(action: add) { Text("+30").font(.subheadline.weight(.semibold)).monospacedDigit() }
                        .buttonStyle(.glass)
                        .accessibilityLabel("Add 30 seconds")
                }
                Button(action: skip) { Image(systemName: done ? "xmark" : "forward.end.fill").font(.system(size: 14, weight: .semibold)) }
                    .buttonStyle(.glass)
                    .buttonBorderShape(.circle)
                    .accessibilityLabel(done ? "Dismiss" : "Skip rest")
            }
            CapsuleBar(fraction: targetS == 0 ? 1 : min(1, Double(elapsed) / Double(targetS)), height: 4,
                       fill: done ? Palette.fiber : Palette.accent)
        }
        .padding(.horizontal, Space.l)
        .padding(.vertical, Space.m)
        .glassEffect(.regular, in: .rect(cornerRadius: Space.cardRadius, style: .continuous))
        .sensoryFeedback(.success, trigger: done) { old, new in !old && new }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(done ? "Rest's up" : "Resting, \(targetS - elapsed) seconds left")
    }
}

/// The bottom accessory while a workout runs: its name, clock and rest; tapping opens it.
struct WorkoutBar: View {
    var workout: Workout
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement
    @State private var center = WorkoutCenter.shared

    var body: some View {
        Button { center.presented = workout.id } label: {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                HStack(spacing: 10) {
                    ZStack {
                        Circle().fill(Palette.accent)
                        Image(systemName: "figure.strengthtraining.traditional").font(.system(size: 14, weight: .bold)).foregroundStyle(.white)
                    }
                    .frame(width: 30, height: 30)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(workout.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                        if placement != .inline { Text(status(context.date)).font(.caption).foregroundStyle(.secondary).monospacedDigit() }
                    }
                    Spacer(minLength: 0)
                    Text(Training.clock(workout.duration())).font(.subheadline.weight(.semibold)).monospacedDigit()
                }
                .padding(.horizontal, 8)
                .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(workout.name) in progress. Opens it.")
    }

    private func status(_ now: Date) -> String {
        guard let running = center.rest(for: workout) else { return "\(workout.doneWorkSets) of \(workout.workSetCount) work sets" }
        let left = running.targetS - (Int(now.timeIntervalSince1970) - running.rest.since / 1000)
        return left > 0 ? "Rest \(Training.clock(left))" : "Rest's up"
    }
}
