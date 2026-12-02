// The training logic behind Exercise and the workout screen, kept pure so the logic tests cover it: the built-in programs,
// which session is next, linear progression (add the increment after every work set hit its target, else
// repeat the weight, and take 10% off after three stalls in a row), warm-up sets, the rest timer, set bubbles'
// tap cycle and the plate math. Bodyweight exercises and holds progress the same way in reps or seconds, and
// the bodyweight test (one max effort of each) sets their baselines and shows how they've grown. Records
// (a set never beaten at its weight and reps) and the estimated one-rep max show how the lifts are going.
import Foundation

enum Training {
    static let smallestPlateKey = "train.smallestPlate"
    // MARK: Units

    /// An Olympic bar: 45 lb, or 20 kg.
    static func barKg(_ unit: BodyWeightUnit) -> Double { unit == .lb ? 45 * UnitFactor.kgPerLb : 20 }
    /// The smallest usual jump on the bar: 5 lb, or 2.5 kg.
    static func stepKg(_ unit: BodyWeightUnit) -> Double { unit == .lb ? 5 * UnitFactor.kgPerLb : 2.5 }
    /// The smallest loadable jump when `smallestPlate` is one plate's displayed weight.
    /// Zero preserves Plate's usual 2.5 lb / 1.25 kg plates.
    static func loadStepKg(_ unit: BodyWeightUnit, smallestPlate: Double = 0) -> Double {
        smallestPlate > 0 ? unit.toKg(smallestPlate * 2) : stepKg(unit)
    }
    /// A weight rounded to the nearest `step` (kg), so warm-ups land on loadable numbers.
    static func snap(_ kg: Double, to step: Double) -> Double {
        guard step > 0 else { return kg }
        return (kg / step).rounded() * step
    }
    /// A barbell weight rounded around the bar, since plates change only the weight above it.
    static func snapBarbell(_ kg: Double, unit: BodyWeightUnit, step: Double, up: Bool = false, down: Bool = false) -> Double {
        let bar = barKg(unit)
        guard step > 0, kg > bar else { return max(kg, bar) }
        let jumps = (kg - bar) / step
        let whole = jumps.rounded()
        let normalized = abs(jumps - whole) <= 1e-6 ? whole : jumps
        let snapped = up ? normalized.rounded(.up) : down ? normalized.rounded(.down) : (normalized + 1e-9).rounded()
        return bar + snapped * step
    }
    /// A load below the bar is snapped normally; bar loads are snapped around the empty bar.
    static func snapWeight(_ kg: Double, unit: BodyWeightUnit, step: Double, up: Bool = false) -> Double {
        kg < barKg(unit) - 0.01 ? snap(kg, to: step) : snapBarbell(kg, unit: unit, step: step, up: up)
    }

    /// Machines use weight stacks rather than an Olympic bar and plates.
    static func isMachine(_ name: String) -> Bool { sameExercise(name, "Lat Pulldown") }
    /// "65" or "62.5": a weight in the display unit, to a tenth.
    static func weightValue(_ kg: Double, _ unit: BodyWeightUnit) -> String {
        Fmt.trim((unit.fromKg(kg) * 10).rounded() / 10)
    }
    static func weight(_ kg: Double, _ unit: BodyWeightUnit) -> String { "\(weightValue(kg, unit)) \(unit.symbol)" }
    /// A set's load as shown: "65 lb", or for bodyweight "BW" ("BW +10 lb" with a vest). Holds have none.
    static func load(_ kg: Double, _ kind: ExerciseKind, _ unit: BodyWeightUnit) -> String {
        switch kind {
        case .weight: weight(kg, unit)
        case .bodyweight: kg > 0.01 ? "BW +\(weight(kg, unit))" : "BW"
        case .hold: "hold"
        }
    }
    /// Reps as a number, a hold's seconds as "0:45".
    static func amount(_ n: Int, _ kind: ExerciseKind) -> String { kind == .hold ? clock(n) : "\(n)" }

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
        var pull = lift("Lat Pulldown", sets: 3, reps: 8, rest: 90)
        pull.warmup = false
        let ss = Routine(name: "Starting Strength", sessions: [
            RoutineSession(name: "Workout A", exercises: [lift("Squat", sets: 3, rest: 120), lift("Bench Press", sets: 3, rest: 90),
                                                          lift("Deadlift", sets: 1, jumps: 2, rest: 120), pull]),
            RoutineSession(name: "Workout B", exercises: [lift("Squat", sets: 3, rest: 120), lift("Overhead Press", sets: 3, rest: 90),
                                                          lift("Deadlift", sets: 1, jumps: 2, rest: 120), pull]),
        ])
        let sl = Routine(name: "StrongLifts 5×5", sessions: [
            RoutineSession(name: "Workout A", exercises: [lift("Squat", sets: 5, rest: 150), lift("Bench Press", sets: 5, rest: 150),
                                                          lift("Barbell Row", sets: 5, rest: 150)]),
            RoutineSession(name: "Workout B", exercises: [lift("Squat", sets: 5, rest: 150), lift("Overhead Press", sets: 5, rest: 150),
                                                          lift("Deadlift", sets: 1, jumps: 2)]),
        ])
        return [ss, sl, bodyweight]
    }

    /// No equipment: push-ups every session, legs and core alternating, each set's reps (or seconds) going up
    /// by the increment once every set hits them.
    static var bodyweight: Routine {
        func reps(_ name: String, _ reps: Int, by: Int = 1) -> RoutineExercise {
            RoutineExercise(name: name, kind: .bodyweight, reps: reps, increment: by)
        }
        func hold(_ name: String, _ seconds: Int, sets: Int = 3) -> RoutineExercise {
            RoutineExercise(name: name, kind: .hold, sets: sets, reps: seconds, increment: 5, restS: 60)
        }
        return Routine(name: "Bodyweight", sessions: [
            RoutineSession(name: "Workout A", exercises: [reps("Push-up", 8), reps("Air Squat", 15, by: 2),
                                                          reps("Calf Raise", 15, by: 2), hold("Wall Sit", 30)]),
            RoutineSession(name: "Workout B", exercises: [reps("Incline Push-up", 10), reps("Reverse Lunge", 10),
                                                          hold("Dead Hang", 20, sets: 2), hold("Wall Sit", 30)]),
        ])
    }

    /// The bodyweight test, every few weeks: as many push-ups as you can in one go, sit-ups and squats in a
    /// minute, and the longest plank. The first one is the baseline; each after it shows how far you've come.
    static let baseline: [RoutineExercise] = [
        RoutineExercise(name: "Push-up", kind: .bodyweight, sets: 1, reps: 1, increment: 0, restS: 120, max: true),
        RoutineExercise(name: "Sit-up", kind: .bodyweight, sets: 1, reps: 1, increment: 0, restS: 120, max: true, capS: 60),
        RoutineExercise(name: "Air Squat", kind: .bodyweight, sets: 1, reps: 1, increment: 0, restS: 120, max: true, capS: 60),
        RoutineExercise(name: "Plank", kind: .hold, sets: 1, reps: 1, increment: 0, restS: 120, max: true),
    ]
    static let testName = "Bodyweight test"
    /// How long until the test is worth taking again.
    static let testEveryDays = 28

    /// Short optional sessions available from Today.
    static func quick15(_ kind: Quick15, unit: BodyWeightUnit, day: String, now: Int = nowMs()) -> Workout? {
        switch kind {
        case .pushups:
            return Workout(day: day, name: "Quick 15 · Push-ups", startedAt: now,
                           exercises: [WorkoutExercise(name: "Push-up", kind: .bodyweight, restS: 60,
                                                       sets: [WorkoutSet(weightKg: 0, target: 0, max: true)])])
        case .plank:
            return Workout(day: day, name: "Quick 15 · Plank", startedAt: now,
                           exercises: [WorkoutExercise(name: "Plank", kind: .hold, restS: 60,
                                                       sets: [WorkoutSet(weightKg: 0, target: 0, max: true)])])
        case .goblet:
            let kg = unit == .lb ? unit.toKg(20) : 10
            return Workout(day: day, name: "Quick 15 · Goblet squat", startedAt: now,
                           exercises: [WorkoutExercise(name: "Goblet Squat", restS: 60, incrementKg: stepKg(unit),
                                                       sets: (0..<3).map { _ in WorkoutSet(weightKg: kg, target: 8) })])
        case .bodyweight:
            func reps(_ name: String, _ count: Int, sets: Int = 3) -> WorkoutExercise {
                WorkoutExercise(name: name, kind: .bodyweight, restS: 45,
                                sets: (0..<sets).map { _ in WorkoutSet(weightKg: 0, target: count) })
            }
            return Workout(day: day, name: "Quick 15 · Bodyweight", startedAt: now, exercises: [
                reps("Incline Push-up", 10), reps("Air Squat", 15), reps("Reverse Lunge", 8), reps("Calf Raise", 15),
                WorkoutExercise(name: "Wall Sit", kind: .hold, restS: 45,
                                sets: [WorkoutSet(weightKg: 0, target: 30)]),
                WorkoutExercise(name: "Dead Hang", kind: .hold, restS: 60,
                                sets: [WorkoutSet(weightKg: 0, target: 20)]),
            ])
        case .mobility: return nil
        }
    }

    enum Quick15: String, CaseIterable, Identifiable, Sendable {
        case pushups, plank, goblet, bodyweight, mobility
        var id: String { rawValue }
        var title: String { switch self { case .pushups: "Max push-ups"; case .plank: "Plank"; case .goblet: "Goblet squat · 3×8"; case .bodyweight: "Bodyweight circuit"; case .mobility: "Standing mobility · 10–15 min" } }
    }

    static func testWorkout(history: [Workout], unit: BodyWeightUnit, day: String, now: Int = nowMs()) -> Workout {
        Workout(day: day, name: testName, startedAt: now, exercises: baseline.map { planned($0, history: history, unit: unit) })
    }

    /// The newest workout with a max effort done, so Up next can say when the test is due.
    static func lastTest(in workouts: [Workout]) -> Workout? {
        workouts.filter { w in !w.deleted && sameExercise(w.name, testName)
            && w.exercises.contains { $0.workSets.contains { $0.max && $0.isDone } } }
            .max { $0.startedAt < $1.startedAt }
    }

    /// Exercise names offered when adding one (any name works).
    static let commonExercises = [
        "Squat", "Bench Press", "Deadlift", "Overhead Press", "Barbell Row", "Power Clean", "Front Squat",
        "Romanian Deadlift", "Incline Bench Press", "Lat Pulldown", "Hip Thrust", "Leg Press", "Dumbbell Row",
        "Dumbbell Press", "Curl", "Triceps Extension", "Calf Raise",
    ]
    static let bodyweightExercises = [
        "Push-up", "Incline Push-up", "Sit-up", "Air Squat", "Lunge", "Reverse Lunge", "Calf Raise", "Glute Bridge", "Leg Raise", "Crunch", "Burpee", "Pike Push-up",
        "Pull-up", "Chin-up", "Dip", "Inverted Row", "Step-up", "Superman",
    ]
    static let holdExercises = ["Plank", "Side Plank", "Hollow Hold", "Wall Sit", "Dead Hang", "Glute Bridge Hold"]

    /// What a name is measured in: how it was last done, else the lists above, else a bar.
    static func kind(of name: String, history: [Workout] = []) -> ExerciseKind {
        for w in history.sorted(by: { $0.startedAt > $1.startedAt }) where !w.deleted {
            if let e = w.exercises.first(where: { sameExercise($0.name, name) }) { return e.kind }
        }
        if holdExercises.contains(where: { sameExercise($0, name) }) { return .hold }
        if bodyweightExercises.contains(where: { sameExercise($0, name) }) { return .bodyweight }
        return .weight
    }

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
            for e in w.exercises where sameExercise(e.name, name) && e.kind == .weight {
                let work = e.workSets
                guard work.contains(where: \.isDone), let kg = e.workWeightKg else { continue }
                return (kg, work.allSatisfy { $0.isDone && !$0.isMissed }, w.day)
            }
        }
        return nil
    }

    /// Linear progression: last time's weight plus the increment if it all went to plan, else the same weight,
    /// or a deload after it's stalled there three sessions running.
    static func plannedKg(_ exercise: RoutineExercise, history: [Workout], unit: BodyWeightUnit, smallestPlate: Double = 0) -> Double {
        let machine = isMachine(exercise.name)
        guard let last = lastPerformance(of: exercise.name, in: history) else {
            let kg = exercise.weightKg ?? startingKg(exercise.name, unit)
            return machine ? kg : snapWeight(kg, unit: unit, step: loadStepKg(unit, smallestPlate: smallestPlate))
        }
        if let deload = deload(of: exercise.name, in: history, unit: unit, smallestPlate: smallestPlate,
                               step: machine ? exercise.incrementKg : nil, barbell: !machine) { return deload.toKg }
        guard last.succeeded else { return last.weightKg }
        let next = last.weightKg + exercise.incrementKg
        return machine ? next : snapWeight(next, unit: unit, step: loadStepKg(unit, smallestPlate: smallestPlate), up: exercise.incrementKg > 0)
    }

    /// Sessions in a row that missed a work set, newest first, at the newest session's weight: Starting
    /// Strength's sign of a stall.
    static let stallsBeforeDeload = 3
    /// What a deload keeps of the stalled weight.
    static let deloadShare = 0.9

    static func stalls(of name: String, in workouts: [Workout]) -> (count: Int, weightKg: Double)? {
        var stalled: (count: Int, weightKg: Double)?
        for w in workouts.sorted(by: { $0.startedAt > $1.startedAt }) where !w.deleted && !w.isFromHealth {
            guard let e = w.exercises.first(where: { sameExercise($0.name, name) && $0.kind == .weight
                && $0.workSets.contains(where: \.isDone) }), let kg = e.workWeightKg else { continue }
            let missed = !e.workSets.allSatisfy { $0.isDone && !$0.isMissed }
            guard let newest = stalled else {
                stalled = (missed ? 1 : 0, kg)
                if !missed { break }
                continue
            }
            guard missed, abs(kg - newest.weightKg) < 0.01 else { break }
            stalled?.count += 1
        }
        return stalled
    }

    struct Deload: Equatable, Sendable {
        var fromKg: Double
        var toKg: Double
        var stalls: Int
    }

    /// Three sessions stuck at a weight: 10% off, rounded to a loadable weight and at least one jump lighter
    /// (never under the empty bar for a lift on one), to build back up through it.
    static func deload(of name: String, in workouts: [Workout], unit: BodyWeightUnit, smallestPlate: Double = 0,
                       step customStep: Double? = nil, barbell: Bool = true) -> Deload? {
        guard let stuck = stalls(of: name, in: workouts), stuck.count >= stallsBeforeDeload else { return nil }
        let kg = stuck.weightKg, step = customStep ?? loadStepKg(unit, smallestPlate: smallestPlate), bar = barKg(unit)
        var to = barbell && kg >= bar - 0.01
            ? min(snapBarbell(kg * deloadShare, unit: unit, step: step),
                  snapBarbell(kg - step, unit: unit, step: step, down: true))
            : min(snap(kg * deloadShare, to: step), kg - step)
        if barbell && kg >= bar - 0.01 { to = max(to, bar) }
        guard to > 0.01, to < kg - 0.01 else { return nil }
        return Deload(fromKg: kg, toKg: to, stalls: stuck.count)
    }

    /// The newest session with done sets of a bodyweight exercise or hold, max efforts aside: its reps (or
    /// seconds) per set, its load, and whether every set got them.
    static func lastTarget(of name: String, kind: ExerciseKind, in workouts: [Workout], excluding id: String? = nil)
        -> (target: Int, weightKg: Double, succeeded: Bool)? {
        for w in workouts.sorted(by: { $0.startedAt > $1.startedAt }) where !w.deleted && w.id != id {
            for e in w.exercises where sameExercise(e.name, name) && e.kind == kind && !e.isMaxEffort {
                let work = e.workSets.filter { !$0.max }
                guard work.contains(where: \.isDone), let target = work.map(\.target).max() else { continue }
                return (target, e.workWeightKg ?? 0, work.allSatisfy { $0.isDone && !$0.isMissed })
            }
        }
        return nil
    }

    /// The best done max effort of an exercise measured this way: with the same time limit when `anyLimit` is
    /// off, so a two-minute effort isn't the one-minute test's mark.
    static func best(of name: String, kind: ExerciseKind, in workouts: [Workout], capS: Int? = nil, anyLimit: Bool = false) -> Int? {
        workouts.filter { !$0.deleted }
            .flatMap { $0.exercises.filter { sameExercise($0.name, name) && $0.kind == kind }.flatMap(\.workSets) }
            .filter { $0.max && (anyLimit || $0.capS == capS) }
            .compactMap(\.reps).max()
    }

    /// The reps (or seconds) a bodyweight set plans for: one more increment after a session where every set got
    /// them, the same after one that didn't. The first time, 60% of the best max effort (holds to 5 s), so a
    /// test sets the starting point; with neither, the routine's number. A max effort aims at the best.
    static func plannedTarget(_ e: RoutineExercise, history: [Workout]) -> Int {
        if e.max { return best(of: e.name, kind: e.kind, in: history, capS: e.capS) ?? 0 }
        if let last = lastTarget(of: e.name, kind: e.kind, in: history) { return last.succeeded ? last.target + e.increment : last.target }
        if let best = best(of: e.name, kind: e.kind, in: history, anyLimit: true), best > 0 {
            let start = Double(best) * 0.6
            return e.kind == .hold ? Swift.max(5, Int((start / 5).rounded()) * 5) : Swift.max(1, Int(start.rounded()))
        }
        return e.reps
    }

    /// Starting Strength's warm-ups, for any work weight: the empty bar twice for 5, then 40% for 5, 60% for 3
    /// and 80% for 2, each rounded to a loadable weight and left out when it's no heavier than the one before
    /// or not lighter than the work sets.
    static func warmups(workKg: Double, unit: BodyWeightUnit, smallestPlate: Double = 0) -> [WorkoutSet] {
        let bar = barKg(unit), step = loadStepKg(unit, smallestPlate: smallestPlate)
        guard workKg >= bar + step - 0.01 else { return [] }
        var sets = [WorkoutSet(weightKg: bar, target: 5, warmup: true), WorkoutSet(weightKg: bar, target: 5, warmup: true)]
        var last = bar
        for (share, reps) in [(0.4, 5), (0.6, 3), (0.8, 2)] {
            let kg = snapBarbell(workKg * share, unit: unit, step: step)
            guard kg > last + 0.01, kg < workKg - 0.01 else { continue }
            sets.append(WorkoutSet(weightKg: kg, target: reps, warmup: true))
            last = kg
        }
        return sets
    }

    /// One exercise as planned for today: its warm-ups and work sets.
    static func planned(_ exercise: RoutineExercise, history: [Workout], unit: BodyWeightUnit, smallestPlate: Double = 0) -> WorkoutExercise {
        if exercise.kind != .weight {
            let target = plannedTarget(exercise, history: history)
            let kg = exercise.kind == .hold || exercise.max ? 0 : lastTarget(of: exercise.name, kind: exercise.kind, in: history)?.weightKg ?? exercise.weightKg ?? 0
            let sets = (0..<exercise.sets).map { _ in
                WorkoutSet(weightKg: kg, target: target, max: exercise.max, capS: exercise.max ? exercise.capS : nil)
            }
            return WorkoutExercise(name: exercise.name, kind: exercise.kind, restS: exercise.restS, sets: sets)
        }
        let kg = plannedKg(exercise, history: history, unit: unit, smallestPlate: smallestPlate)
        let work = (0..<exercise.sets).map { _ in WorkoutSet(weightKg: kg, target: exercise.reps) }
        let barbell = !isMachine(exercise.name)
        return WorkoutExercise(name: exercise.name, restS: exercise.restS, incrementKg: exercise.incrementKg,
                               warmup: barbell && exercise.warmup,
                               sets: (barbell && exercise.warmup ? warmups(workKg: kg, unit: unit, smallestPlate: smallestPlate) : []) + work)
    }

    static func makeWorkout(routine: Routine, session: Int, history: [Workout], unit: BodyWeightUnit, day: String,
                            smallestPlate: Double = 0, now: Int = nowMs()) -> Workout {
        let index = routine.sessions.indices.contains(session) ? session : 0
        let plan = routine.sessions.indices.contains(index) ? routine.sessions[index] : RoutineSession(name: routine.name)
        return Workout(day: day, name: plan.name, routineID: routine.id, session: index, startedAt: now,
                       exercises: plan.exercises.map { planned($0, history: history, unit: unit, smallestPlate: smallestPlate) })
    }

    /// The same exercises and weights again, with nothing done yet. Max efforts aim at the best so far.
    static func again(_ workout: Workout, history: [Workout] = [], day: String, now: Int = nowMs()) -> Workout {
        var exercises = workout.exercises
        for i in exercises.indices {
            let e = exercises[i]
            for j in e.sets.indices {
                exercises[i].sets[j].reps = nil; exercises[i].sets[j].at = nil
                if e.sets[j].max { exercises[i].sets[j].target = best(of: e.name, kind: e.kind, in: history, capS: e.sets[j].capS) ?? 0 }
            }
        }
        return Workout(day: day, name: workout.name, startedAt: now, exercises: exercises)
    }

    /// A new exercise added during a workout: the last weight used for it, or where it starts.
    static func adding(_ name: String, history: [Workout], unit: BodyWeightUnit, sets: Int = 3, reps: Int = 5) -> WorkoutExercise {
        let kind = kind(of: name, history: history)
        if kind != .weight {
            let first = RoutineExercise(name: name, kind: kind, sets: sets, reps: kind == .hold ? 30 : 10, increment: 0)
            var e = planned(first, history: history, unit: unit)
            e.restS = kind == .hold ? 60 : 90
            return e
        }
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
    static func setWeight(_ kg: Double, in e: inout WorkoutExercise, from index: Int, scope: WeightScope, unit: BodyWeightUnit,
                          smallestPlate: Double = 0) {
        guard e.sets.indices.contains(index) else { return }
        let warmup = e.sets[index].warmup
        let oldTop = e.workWeightKg
        let generated = oldTop.map { warmups(workKg: $0, unit: unit, smallestPlate: smallestPlate) } ?? []
        let warmupsWereGenerated = e.warmupSets == generated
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
        if warmup { e.warmup = false }
        if !warmup && e.warmup && warmupsWereGenerated && !e.warmupSets.contains(where: \.isDone), let top = e.workWeightKg {
            e.sets = warmups(workKg: top, unit: unit, smallestPlate: smallestPlate) + e.sets.filter { !$0.warmup }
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

    // MARK: Records and strength

    /// Epley's estimated one-rep max, w × (1 + reps/30), or the weight itself for a single. Past 12 reps the
    /// guess is too rough to count.
    static let e1RMMaxReps = 12
    static func e1RM(_ kg: Double, reps: Int) -> Double? {
        guard kg > 0.01, (1...e1RMMaxReps).contains(reps) else { return nil }
        return reps == 1 ? kg : kg * (1 + Double(reps) / 30)
    }

    /// A set of a workout, by its exercise's index and its own.
    struct SetRef: Hashable, Sendable { var exercise: Int; var set: Int }

    /// The done work sets of a lifting exercise that are records: never beaten before, which is no earlier set
    /// (before this workout, or before it in this one) with as much weight for as many reps or more. A lift's
    /// first session is its baseline, not a record, and so is anything under 80% of the heaviest it's been,
    /// so ten reps with the empty bar don't count. A heavier weight or more reps at one is always a record.
    static func records(in w: Workout, history: [Workout]) -> Set<SetRef> {
        let earlier = history.filter { !$0.deleted && !$0.isFromHealth && $0.id != w.id && $0.startedAt < w.startedAt }
        var done: [String: [(kg: Double, reps: Int)]] = [:]
        var out: Set<SetRef> = []
        for (i, e) in w.exercises.enumerated() where e.kind == .weight {
            let key = e.name.trimmingCharacters(in: .whitespaces).lowercased()
            if done[key] == nil { done[key] = earlier.flatMap { liftedSets(of: e.name, in: $0) } }
            for (j, s) in e.sets.enumerated() where !s.warmup && s.isDone {
                guard let reps = s.reps, reps > 0, s.weightKg > 0.01 else { continue }
                let before = done[key] ?? []
                let heaviest = before.map(\.kg).max() ?? 0
                if !before.isEmpty, s.weightKg >= heaviest * 0.8 - 0.01,
                   !before.contains(where: { $0.kg >= s.weightKg - 0.01 && $0.reps >= reps }) {
                    out.insert(SetRef(exercise: i, set: j))
                }
                done[key, default: []].append((s.weightKg, reps))
            }
        }
        return out
    }

    /// Days with exercise done: a Plate workout with a done set, or an Apple Watch workout.
    static func workoutDays(_ workouts: [Workout]) -> Set<String> {
        Set(workouts.filter { !$0.deleted && ($0.isFromHealth || $0.allSets.contains(where: \.isDone)) }.map(\.day))
    }

    /// The done work sets with weight and reps of one lift in a workout.
    private static func liftedSets(of name: String, in w: Workout) -> [(kg: Double, reps: Int)] {
        w.exercises.filter { sameExercise($0.name, name) && $0.kind == .weight }.flatMap(\.workSets)
            .compactMap { s in s.reps.flatMap { $0 > 0 && s.weightKg > 0.01 ? (s.weightKg, $0) : nil } }
    }

    /// A lift over time, for Trends and `food workout progress`: each session's best estimated one-rep max,
    /// oldest first, and where it stands against body weight.
    struct LiftProgress: Hashable, Identifiable, Sendable {
        var name: String
        var id: String { name.trimmingCharacters(in: .whitespaces).lowercased() }
        var points: [Point]
        struct Point: Hashable, Sendable { var day: String; var e1RMKg: Double; var weightKg: Double; var reps: Int }
        var first: Point { points[0] }
        var latest: Point { points[points.count - 1] }
        var bestKg: Double { points.map(\.e1RMKg).max() ?? 0 }
        var changeKg: Double { latest.e1RMKg - first.e1RMKg }
        /// The best estimated max over a body weight, as "1.4" times.
        func perBodyweight(_ kg: Double?) -> Double? { kg.flatMap { $0 > 20 ? bestKg / $0 : nil } }
    }

    /// Every lift with a done work set of 12 reps or fewer, the most-trained first (then the latest).
    static func liftProgress(in workouts: [Workout]) -> [LiftProgress] {
        var byName: [String: LiftProgress] = [:]
        var lastAt: [String: Int] = [:]
        for w in workouts.filter({ !$0.deleted && !$0.isFromHealth }).sorted(by: { $0.startedAt < $1.startedAt }) {
            var seen: [String: LiftProgress.Point] = [:]
            var names: [String: String] = [:]
            for e in w.exercises where e.kind == .weight {
                let key = e.name.trimmingCharacters(in: .whitespaces).lowercased()
                for s in e.workSets where s.isDone {
                    guard let reps = s.reps, let max = e1RM(s.weightKg, reps: reps), max > (seen[key]?.e1RMKg ?? 0) else { continue }
                    seen[key] = .init(day: w.day, e1RMKg: max, weightKg: s.weightKg, reps: reps)
                    names[key] = names[key] ?? e.name.trimmingCharacters(in: .whitespaces)
                }
            }
            for (key, point) in seen {
                byName[key, default: LiftProgress(name: names[key] ?? key, points: [])].points.append(point)
                lastAt[key] = w.startedAt
            }
        }
        return byName.values.sorted { a, b in
            a.points.count != b.points.count ? a.points.count > b.points.count : (lastAt[a.id] ?? 0) > (lastAt[b.id] ?? 0)
        }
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

    /// What a day shows: the synced rows (a hidden Health copy is a deleted one, so it isn't) and the workouts the
    /// phone read from HealthKit itself (PhoneWorkouts) that the server hasn't copied in yet, so a walk shows when
    /// the Watch saves it rather than after the next upload and `food health refresh`. A phone workout that
    /// overlaps a synced Health copy, hidden or not, is that copy; of two phone workouts that overlap (the Watch
    /// and another app recording the same walk), the Watch's is kept. Newest first (in the given order without any).
    static func withPhoneWorkouts(_ synced: [Workout], phone: [Workout]) -> [Workout] {
        var out = synced.filter { !$0.deleted }
        guard !phone.isEmpty else { return out }
        var health = synced.filter(\.isFromHealth)
        let watchFirst = phone.enumerated().sorted { a, b in
            let (ra, rb) = ((a.element.recordedBy ?? "").contains("Watch"), (b.element.recordedBy ?? "").contains("Watch"))
            return ra != rb ? ra : a.offset < b.offset
        }.map(\.element)
        for p in watchFirst where !health.contains(where: { overlaps($0, p) }) {
            health.append(p)
            out.append(p)
        }
        return out.sorted { $0.startedAt > $1.startedAt }
    }

    /// Two sessions sharing more than half the shorter one's time.
    static func overlaps(_ a: Workout, _ b: Workout) -> Bool {
        let (aEnd, bEnd) = (a.endedAt ?? a.startedAt, b.endedAt ?? b.startedAt)
        return (min(aEnd, bEnd) - max(a.startedAt, b.startedAt)) * 2 > min(aEnd - a.startedAt, bEnd - b.startedAt)
    }

    /// The newest Apple Health workout in the `days` before `day` that isn't the Watch's recording of a Plate
    /// workout, for Today's Exercise before anything's done: a walk yesterday shouldn't vanish at midnight.
    static func recentHealthWorkout(before day: String, in workouts: [Workout], days: Int = 3) -> Workout? {
        let from = Days.add(-days, to: day)
        let recordings = Set(watchRecordings(workouts).values.map(\.id))
        return workouts.filter { $0.isFromHealth && !$0.deleted && $0.day < day && $0.day >= from && !recordings.contains($0.id) }
            .max { $0.startedAt < $1.startedAt }
    }

    /// "TraditionalStrengthTraining" -> "Traditional Strength Training", as the server names Health workouts.
    static func activityTitle(_ activity: String) -> String {
        switch activity {
        case "": return "Workout"
        case "HighIntensityIntervalTraining": return "HIIT"
        default: break
        }
        var out = ""
        for (i, c) in activity.enumerated() {
            if i > 0 && c.isUppercase { out.append(" ") }
            out.append(c)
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

    /// The same for an exercise's work sets, by their index in it (so a record can be marked).
    static func workGroups(_ e: WorkoutExercise) -> [(weightKg: Double, sets: [Int])] {
        var out: [(weightKg: Double, sets: [Int])] = []
        for i in e.sets.indices where !e.sets[i].warmup {
            let kg = e.sets[i].weightKg
            if let last = out.last, abs(last.weightKg - kg) < 0.01 { out[out.count - 1].sets.append(i) }
            else { out.append((kg, [i])) }
        }
        return out
    }

    /// The plates for one side of the bar, heaviest first, in the display unit, and whatever can't be made
    /// with them. nil when the weight is under the bar.
    static func platesPerSide(_ kg: Double, unit: BodyWeightUnit, smallestPlate: Double = 0) -> (plates: [Double], left: Double)? {
        let bar = unit.fromKg(barKg(unit))
        var side = (unit.fromKg(kg) - bar) / 2
        guard side > -0.01 else { return nil }
        var plates: [Double] = []
        let available = (unit == .lb ? [45, 35, 25, 10, 5, 2.5] : [25, 20, 15, 10, 5, 2.5, 1.25])
            .filter { smallestPlate <= 0 || $0 >= smallestPlate - 0.01 }
        for p in available {
            while side >= p - 0.01 { plates.append(p); side -= p }
        }
        return (plates, max(0, side))
    }

    /// A set's at-a-glance loading instruction: "Empty bar" or "Per side: 45 + 10 + 2.5".
    /// Only plates at or above the configured smallest plate are named.
    static func plateBreakdown(_ kg: Double, unit: BodyWeightUnit, smallestPlate: Double = 0) -> String? {
        guard let load = platesPerSide(kg, unit: unit, smallestPlate: smallestPlate) else { return nil }
        guard !load.plates.isEmpty else {
            return load.left > 0.01 ? "Per side: \(Fmt.trim(load.left)) unavailable" : "Empty bar"
        }
        let plates = load.plates.map(Fmt.trim).joined(separator: " + ")
        return "Per side: \(plates)" + (load.left > 0.01 ? " (\(Fmt.trim(load.left)) unavailable)" : "")
    }

    /// A bodyweight exercise or hold over time, for Trends and `food workout progress`: each session's best set,
    /// oldest first. Once it's been tested, only the tests count, so a training day's easier sets don't look
    /// like a drop.
    struct Progress: Hashable, Identifiable, Sendable {
        var name: String
        var kind: ExerciseKind
        var id: String { kind.rawValue + ":" + name.trimmingCharacters(in: .whitespaces).lowercased() }
        var points: [Point]
        struct Point: Hashable, Sendable { var day: String; var value: Int; var test: Bool }
        var baseline: Point { points[0] }
        var latest: Point { points[points.count - 1] }
        var bestValue: Int { points.map(\.value).max() ?? 0 }
        var change: Int { latest.value - baseline.value }
        var isTested: Bool { points.contains(where: \.test) }
    }

    /// Every bodyweight exercise and hold with a done set, the test's in its order first, then the rest by name.
    static func progress(in workouts: [Workout]) -> [Progress] {
        var byName: [String: (name: String, kind: ExerciseKind, points: [Progress.Point])] = [:]
        for w in workouts.filter({ !$0.deleted && !$0.isFromHealth }).sorted(by: { $0.startedAt < $1.startedAt }) {
            var seen: [String: Progress.Point] = [:]
            for e in w.exercises where e.kind != .weight {
                let done = e.workSets.filter(\.isDone)
                let test = done.contains(where: \.max)
                // A test's point is its max efforts, not a regular set alongside them.
                guard let top = done.filter({ $0.max || !test }).compactMap(\.reps).max() else { continue }
                let key = e.kind.rawValue + ":" + e.name.trimmingCharacters(in: .whitespaces).lowercased()
                let point = Progress.Point(day: w.day, value: top, test: test)
                if let old = seen[key], (old.test && !point.test) || (old.test == point.test && old.value >= point.value) { continue }
                seen[key] = point
                if byName[key] == nil { byName[key] = (e.name, e.kind, []) }
            }
            for (key, point) in seen { byName[key]?.points.append(point) }
        }
        let order = baseline.map { $0.name.lowercased() }
        return byName.values.compactMap { entry -> Progress? in
            let tests = entry.points.filter(\.test)
            let points = tests.isEmpty ? entry.points : tests
            return points.isEmpty ? nil : Progress(name: entry.name, kind: entry.kind, points: points)
        }
        .sorted { a, b in
            let (i, j) = (order.firstIndex(of: a.name.lowercased()) ?? .max, order.firstIndex(of: b.name.lowercased()) ?? .max)
            return i != j ? i < j : a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }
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
