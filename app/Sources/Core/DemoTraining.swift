// The demo's training (`-PlateDemo YES`): Starting Strength in pounds, five sessions over two weeks with
// steady progress and one missed deadlift rep, so Workout B is next.
import Foundation

extension DemoData {
    static let demoRoutineID = "demo-ss"

    static func routine() -> Routine {
        var r = Training.presets(.lb)[0]
        r.id = demoRoutineID
        r.createdAt = 1_790_000_000_000
        r.updatedAt = r.createdAt
        return r
    }

    static func workouts(today: String) -> [Workout] {
        let routine = routine()
        let lb = UnitFactor.kgPerLb
        // (days ago, session, top weights in lb by exercise, missed reps on the last work set of an exercise)
        let plan: [(ago: Int, session: Int, lbs: [Double], missed: [Int: Int])] = [
            (12, 0, [95, 65, 135, 70], [:]),
            (10, 1, [100, 45, 145, 75], [:]),
            (7, 0, [105, 70, 155, 80], [:]),
            (5, 1, [110, 50, 165, 85], [2: 1]),
            (2, 0, [115, 75, 165, 90], [:]),
        ]
        let lifts: [Workout] = plan.enumerated().map { n, p in
            let day = Days.add(-p.ago, to: today)
            let start = Int(Days.calendar.startOfDay(for: Days.date(day)).timeIntervalSince1970 * 1000) + 17 * 3_600_000 + 40 * 60_000
            var at = start + 6 * 60_000
            var exercises: [WorkoutExercise] = []
            for (i, plan) in routine.sessions[p.session].exercises.enumerated() {
                let kg = p.lbs[i] * lb
                var sets = (plan.warmup ? Training.warmups(workKg: kg, unit: .lb) : [])
                    + (0..<plan.sets).map { _ in WorkoutSet(weightKg: kg, target: plan.reps) }
                for j in sets.indices {
                    sets[j].reps = sets[j].target
                    sets[j].at = at
                    at += sets[j].warmup ? 75_000 : 200_000
                }
                if let missed = p.missed[i] { sets[sets.count - 1].reps = plan.reps - missed }
                exercises.append(WorkoutExercise(name: plan.name, restS: plan.restS, incrementKg: plan.incrementKg, warmup: plan.warmup, sets: sets))
            }
            var w = Workout(id: "demo-workout-\(n)", day: day, name: routine.sessions[p.session].name, routineID: routine.id,
                            session: p.session, startedAt: start, exercises: exercises)
            w.endedAt = at + 60_000
            w.stretchS = n % 2 == 0 ? Stretches.warmUp.reduce(0) { $0 + $1.seconds } : nil
            w.updatedAt = w.endedAt!
            return w
        }
        return lifts + [watch(id: "health-demo-elliptical", day: Days.add(-1, to: today), activity: "Elliptical", name: "Elliptical",
                              hour: 19, minutes: 42, kcal: 458, avg: 137, max: 160),
                        // The Watch also recorded the last lift; Train folds it into that workout's card.
                        watch(id: "health-demo-lift", day: Days.add(-2, to: today), activity: "TraditionalStrengthTraining",
                              name: "Traditional Strength Training", hour: 17, minutes: 50, kcal: 236, avg: 112, max: 141,
                              sameAs: "demo-workout-4")]
    }

    /// An Apple Health copy, as `food health refresh` writes it.
    private static func watch(id: String, day: String, activity: String, name: String, hour: Int, minutes: Int,
                              kcal: Double, avg: Double, max: Double, sameAs: String? = nil) -> Workout {
        let start = Int(Days.calendar.startOfDay(for: Days.date(day)).timeIntervalSince1970 * 1000) + hour * 3_600_000 + 45 * 60_000
        var w = Workout(id: id, day: day, name: name, startedAt: start)
        w.endedAt = start + minutes * 60_000
        w.source = "health"
        w.updatedAt = w.endedAt!
        w.extra = ["activity": .string(activity), "active_kcal": .number(kcal), "avg_hr": .number(avg), "max_hr": .number(max),
                   "recorded_by": .string("Apple Watch")]
        if let sameAs { w.extra["same_as"] = .string(sameAs) }
        return w
    }
}
