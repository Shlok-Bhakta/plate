// The training logic behind Exercise and the workout screen, kept pure so the logic tests cover it: the built-in programs,
// which session is next, linear progression (add the increment after every work set hit its target, else
// repeat the weight), warm-up sets, the rest timer, set bubbles' tap cycle and the plate math.
import Foundation

enum Training {
    // MARK: Units

    /// An Olympic bar: 45 lb, or 20 kg.
    static func barKg(_ unit: BodyWeightUnit) -> Double { unit == .lb ? 45 * UnitFactor.kgPerLb : 20 }
    /// The smallest usual jump on the bar: 5 lb, or 2.5 kg.
    static func stepKg(_ unit: BodyWeightUnit) -> Double { unit == .lb ? 5 * UnitFactor.kgPerLb : 2.5 }
    /// A weight rounded to the nearest `step` (kg), so warm-ups land on loadable numbers.
    static func snap(_ kg: Double, to step: Double) -> Double {
        guard step > 0 else { return kg }
        return (kg / step).rounded() * step
    }
    /// "65" or "62.5": a weight in the display unit, to a tenth.
    static func weightValue(_ kg: Double, _ unit: BodyWeightUnit) -> String {
        Fmt.trim((unit.fromKg(kg) * 10).rounded() / 10)
    }
    static func weight(_ kg: Double, _ unit: BodyWeightUnit) -> String { "\(weightValue(kg, unit)) \(unit.symbol)" }

    /// "4:05", "23:41" or "1:02:10".
    static func clock(_ seconds: Int) -> String {
        let s = max(0, seconds)
        let (h, m, sec) = (s / 3600, (s % 3600) / 60, s % 60)
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%d:%02d", m, sec)
    }

    // MARK: Programs

    /// Starting Strength (A: squat, bench, deadlift; B: squat, press, deadlift) and StrongLifts 5×5, in the
    /// user's units: 5 lb jumps (10 on the deadlift), or 2.5 kg (5 kg).
    static func presets(_ unit: BodyWeightUnit) -> [Routine] {
        let step = stepKg(unit)
        func lift(_ name: String, sets: Int, reps: Int = 5, jumps: Double = 1, rest: Int = 180) -> RoutineExercise {
            RoutineExercise(name: name, sets: sets, reps: reps, restS: rest, incrementKg: step * jumps)
        }
        let ss = Routine(name: "Starting Strength", sessions: [
            RoutineSession(name: "Workout A", exercises: [lift("Squat", sets: 3), lift("Bench Press", sets: 3),
                                                          lift("Deadlift", sets: 1, jumps: 2)]),
            RoutineSession(name: "Workout B", exercises: [lift("Squat", sets: 3), lift("Overhead Press", sets: 3),
                                                          lift("Deadlift", sets: 1, jumps: 2)]),
        ])
        let sl = Routine(name: "StrongLifts 5×5", sessions: [
            RoutineSession(name: "Workout A", exercises: [lift("Squat", sets: 5, rest: 150), lift("Bench Press", sets: 5, rest: 150),
                                                          lift("Barbell Row", sets: 5, rest: 150)]),
            RoutineSession(name: "Workout B", exercises: [lift("Squat", sets: 5, rest: 150), lift("Overhead Press", sets: 5, rest: 150),
                                                          lift("Deadlift", sets: 1, jumps: 2)]),
        ])
        return [ss, sl]
    }

    /// Exercise names offered when adding one (any name works).
    static let commonExercises = [
        "Squat", "Bench Press", "Deadlift", "Overhead Press", "Barbell Row", "Power Clean", "Front Squat",
        "Romanian Deadlift", "Incline Bench Press", "Chin-up", "Pull-up", "Dip", "Lat Pulldown", "Hip Thrust",
        "Lunge", "Leg Press", "Dumbbell Row", "Dumbbell Press", "Curl", "Triceps Extension", "Calf Raise", "Plank",
    ]

    /// Where an exercise starts with no history: the empty bar, or more for lifts pulled from the floor.
    static func startingKg(_ name: String, _ unit: BodyWeightUnit) -> Double {
        let n = name.lowercased()
        if n.contains("deadlift") && !n.contains("romanian") || n.contains("row") && n.contains("barbell") || n.contains("clean") {
            return unit == .lb ? 95 * UnitFactor.kgPerLb : 40
        }
        return barKg(unit)
    }

    // MARK: What's next

    static func sameExercise(_ a: String, _ b: String) -> Bool {
        a.trimmingCharacters(in: .whitespaces).caseInsensitiveCompare(b.trimmingCharacters(in: .whitespaces)) == .orderedSame
    }

    /// The routine's session after the last one done with it (A, B, A, …).
    static func nextSession(for routine: Routine, in workouts: [Workout]) -> Int {
        guard !routine.sessions.isEmpty else { return 0 }
        let last = workouts.filter { !$0.deleted && $0.routineID == routine.id && $0.session != nil }
            .max { $0.startedAt < $1.startedAt }
        guard let session = last?.session else { return 0 }
        return (session + 1) % routine.sessions.count
    }

    /// The newest session with done work sets of this exercise: its weight, and whether every work set was
    /// done at its target.
    static func lastPerformance(of name: String, in workouts: [Workout], excluding id: String? = nil)
        -> (weightKg: Double, succeeded: Bool, day: String)? {
        for w in workouts.sorted(by: { $0.startedAt > $1.startedAt }) where !w.deleted && w.id != id {
            for e in w.exercises where sameExercise(e.name, name) {
                let work = e.workSets
                guard work.contains(where: \.isDone), let kg = e.workWeightKg else { continue }
                return (kg, work.allSatisfy { $0.isDone && !$0.isMissed }, w.day)
            }
        }
        return nil
    }

    /// Linear progression: last time's weight plus the increment if it all went to plan, else the same weight.
    static func plannedKg(_ exercise: RoutineExercise, history: [Workout], unit: BodyWeightUnit) -> Double {
        guard let last = lastPerformance(of: exercise.name, in: history) else {
            return exercise.weightKg ?? startingKg(exercise.name, unit)
        }
        return last.succeeded ? last.weightKg + exercise.incrementKg : last.weightKg
    }

    /// Starting Strength's warm-ups, for any work weight: the empty bar twice for 5, then 40% for 5, 60% for 3
    /// and 80% for 2, each rounded to a loadable weight and left out when it's no heavier than the one before
    /// or not lighter than the work sets.
    static func warmups(workKg: Double, unit: BodyWeightUnit) -> [WorkoutSet] {
        let bar = barKg(unit), step = stepKg(unit)
        guard workKg >= bar + step - 0.01 else { return [] }
        var sets = [WorkoutSet(weightKg: bar, target: 5, warmup: true), WorkoutSet(weightKg: bar, target: 5, warmup: true)]
        var last = bar
        for (share, reps) in [(0.4, 5), (0.6, 3), (0.8, 2)] {
            let kg = snap(workKg * share, to: step)
            guard kg > last + 0.01, kg < workKg - 0.01 else { continue }
            sets.append(WorkoutSet(weightKg: kg, target: reps, warmup: true))
            last = kg
        }
        return sets
    }

    /// One exercise as planned for today: its warm-ups and work sets.
    static func planned(_ exercise: RoutineExercise, history: [Workout], unit: BodyWeightUnit) -> WorkoutExercise {
        let kg = plannedKg(exercise, history: history, unit: unit)
        let work = (0..<exercise.sets).map { _ in WorkoutSet(weightKg: kg, target: exercise.reps) }
        return WorkoutExercise(name: exercise.name, restS: exercise.restS, incrementKg: exercise.incrementKg, warmup: exercise.warmup,
                               sets: (exercise.warmup ? warmups(workKg: kg, unit: unit) : []) + work)
    }

    static func makeWorkout(routine: Routine, session: Int, history: [Workout], unit: BodyWeightUnit, day: String,
                            now: Int = nowMs()) -> Workout {
        let index = routine.sessions.indices.contains(session) ? session : 0
        let plan = routine.sessions.indices.contains(index) ? routine.sessions[index] : RoutineSession(name: routine.name)
        return Workout(day: day, name: plan.name, routineID: routine.id, session: index, startedAt: now,
                       exercises: plan.exercises.map { planned($0, history: history, unit: unit) })
    }

    /// The same exercises and weights again, with nothing done yet.
    static func again(_ workout: Workout, day: String, now: Int = nowMs()) -> Workout {
        var exercises = workout.exercises
        for i in exercises.indices {
            for j in exercises[i].sets.indices { exercises[i].sets[j].reps = nil; exercises[i].sets[j].at = nil }
        }
        return Workout(day: day, name: workout.name, startedAt: now, exercises: exercises)
    }

    /// A new exercise added during a workout: the last weight used for it, or where it starts.
    static func adding(_ name: String, history: [Workout], unit: BodyWeightUnit, sets: Int = 3, reps: Int = 5) -> WorkoutExercise {
        let kg = lastPerformance(of: name, in: history).map(\.weightKg) ?? startingKg(name, unit)
        return WorkoutExercise(name: name, incrementKg: stepKg(unit),
                               sets: (0..<sets).map { _ in WorkoutSet(weightKg: kg, target: reps) })
    }

    // MARK: During a workout

    /// LiftLog's set button: tap an empty set to do it at its target, tap again to take a rep off, and past 1
    /// it's empty again. 0 reps is never a tap away (only the set's Reps menu sets it), so tapping a set that
    /// looks untouched can't quietly save a failed one. Taking reps off keeps the time it was done, so the rest
    /// timer doesn't restart. A warm-up just ticks on and off.
    static func tap(_ set: inout WorkoutSet, now: Int = nowMs()) {
        if set.warmup && set.isDone { set.reps = nil; set.at = nil; return }
        switch set.reps {
        case nil: set.reps = set.target; set.at = now
        case let r? where r > 1: set.reps = r - 1
        default: set.reps = nil; set.at = nil
        }
    }

    /// The newest done set (it starts the rest timer).
    static func lastDone(_ w: Workout) -> (exercise: Int, set: Int, at: Int)? {
        var best: (Int, Int, Int)?
        for (i, e) in w.exercises.enumerated() {
            for (j, s) in e.sets.enumerated() {
                if let at = s.at, s.isDone, at >= (best?.2 ?? .min) { best = (i, j, at) }
            }
        }
        return best.map { (exercise: $0.0, set: $0.1, at: $0.2) }
    }

    /// The first set not done yet, in order. Warm-ups are optional: one left behind a set already done in its
    /// exercise was skipped, so it isn't next.
    static func nextUp(_ w: Workout) -> (exercise: Int, set: Int)? {
        for (i, e) in w.exercises.enumerated() {
            let lastDone = e.sets.lastIndex(where: \.isDone) ?? -1
            if let j = e.sets.indices.first(where: { !e.sets[$0].isDone && !(e.sets[$0].warmup && $0 < lastDone) }) {
                return (i, j)
            }
        }
        return nil
    }

    /// Which sets a new weight applies to (the weight editor's This set / Remaining / All sets).
    enum WeightScope: String, CaseIterable, Identifiable, Sendable {
        case set, remaining, all
        var id: String { rawValue }
        var title: String {
            switch self { case .set: "This set"; case .remaining: "Remaining"; case .all: "All sets" }
        }
    }

    /// A new weight for one set, for it and the work sets after it that aren't done, or for every work set.
    /// Changing a work set's weight before any warm-up is done works the warm-ups out again for the heaviest.
    static func setWeight(_ kg: Double, in e: inout WorkoutExercise, from index: Int, scope: WeightScope, unit: BodyWeightUnit) {
        guard e.sets.indices.contains(index) else { return }
        let warmup = e.sets[index].warmup
        switch scope {
        case .set:
            e.sets[index].weightKg = kg
        case .remaining:
            for i in e.sets.indices where i == index || i > index && e.sets[i].warmup == warmup && !e.sets[i].isDone {
                e.sets[i].weightKg = kg
            }
        case .all:
            for i in e.sets.indices where e.sets[i].warmup == warmup { e.sets[i].weightKg = kg }
        }
        if !warmup && e.warmup && !e.warmupSets.contains(where: \.isDone), let top = e.workWeightKg {
            e.sets = warmups(workKg: top, unit: unit) + e.sets.filter { !$0.warmup }
        }
    }

    /// Seconds to rest after a set: a minute after a warm-up, the exercise's rest after a work set at its
    /// target, and two minutes more after a missed one.
    static func restS(after set: WorkoutSet, in exercise: WorkoutExercise) -> Int {
        if set.warmup { return 60 }
        return exercise.restS + (set.isMissed ? 120 : 0)
    }

    struct Rest: Equatable, Sendable {
        /// When the rest began (ms): the newest done set.
        var since: Int
        var targetS: Int
        var afterMissed: Bool
    }

    /// The rest running now, or nil when nothing is done yet, everything is, or the workout ended.
    static func rest(_ w: Workout) -> Rest? {
        guard w.isActive, nextUp(w) != nil, let last = lastDone(w) else { return nil }
        let e = w.exercises[last.exercise], s = e.sets[last.set]
        return Rest(since: last.at, targetS: restS(after: s, in: e), afterMissed: !s.warmup && s.isMissed)
    }

    // MARK: Showing it

    /// Sets grouped by weight in order, as the history card shows them: "45 lb ⑤ · 65 lb ⑤⑤".
    /// Apple Health copies that recorded a Plate workout, by that workout's id, so the two show as one card:
    /// the server's `same_as`, or (for a pull that ran before the Plate workout existed) any time overlap.
    static func watchRecordings(_ workouts: [Workout], now: Int = nowMs()) -> [String: Workout] {
        let logged = workouts.filter { !$0.isFromHealth && !$0.deleted }
        let ids = Set(logged.map(\.id))
        var out: [String: Workout] = [:]
        for h in workouts where h.isFromHealth && !h.deleted {
            let end = h.endedAt ?? h.startedAt
            let twin = h.sameAs.flatMap { ids.contains($0) ? $0 : nil }
                ?? logged.first { min(end, $0.endedAt ?? now) > max(h.startedAt, $0.startedAt) }?.id
            if let twin, out[twin] == nil { out[twin] = h }
        }
        return out
    }

    static func groups(_ sets: [WorkoutSet]) -> [(weightKg: Double, sets: [WorkoutSet])] {
        var out: [(weightKg: Double, sets: [WorkoutSet])] = []
        for s in sets {
            if let last = out.last, abs(last.weightKg - s.weightKg) < 0.01 { out[out.count - 1].sets.append(s) }
            else { out.append((s.weightKg, [s])) }
        }
        return out
    }

    /// The plates for one side of the bar, heaviest first, in the display unit, and whatever can't be made
    /// with them. nil when the weight is under the bar.
    static func platesPerSide(_ kg: Double, unit: BodyWeightUnit) -> (plates: [Double], left: Double)? {
        let bar = unit.fromKg(barKg(unit))
        var side = (unit.fromKg(kg) - bar) / 2
        guard side > -0.01 else { return nil }
        var plates: [Double] = []
        for p in unit == .lb ? [45, 35, 25, 10, 5, 2.5] : [25, 20, 15, 10, 5, 2.5, 1.25] {
            while side >= p - 0.01 { plates.append(p); side -= p }
        }
        return (plates, max(0, side))
    }

    /// The top work set of each session with this exercise, oldest first (for its chart).
    static func history(of name: String, in workouts: [Workout]) -> [(day: String, weightKg: Double, reps: Int)] {
        workouts.filter { !$0.deleted }.sorted { $0.startedAt < $1.startedAt }.compactMap { w in
            let sets = w.exercises.filter { sameExercise($0.name, name) }.flatMap(\.workSets).filter(\.isDone)
            guard let top = sets.max(by: { ($0.weightKg, $0.reps ?? 0) < ($1.weightKg, $1.reps ?? 0) }) else { return nil }
            return (w.day, top.weightKg, top.reps ?? 0)
        }
    }
}
