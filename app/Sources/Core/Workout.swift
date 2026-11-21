// Strength training rows (SPEC "workouts" and "routines"): a workout is one session with its exercises
// and sets inside; a routine is the program its sessions rotate through (Starting Strength's A and B).
// Weights are kg like every other stored amount; Units converts where they're shown. Decoding is lenient
// and unknown fields round-trip through `extra`, as for the food rows.
import Foundation

struct WorkoutSet: Codable, Hashable, Sendable {
    var weightKg: Double
    /// nil until the set is done. Fewer than `target` is a missed set.
    var reps: Int?
    var target: Int
    var warmup = false
    /// When it was done (ms). The rest timer counts from the newest one.
    var at: Int?
    var extra: [String: JSONValue] = [:]

    static let known: Set<String> = ["weight_kg", "reps", "target", "warmup", "at"]

    init(weightKg: Double, target: Int, warmup: Bool = false, reps: Int? = nil, at: Int? = nil) {
        self.weightKg = weightKg; self.target = target; self.warmup = warmup; self.reps = reps; self.at = at
    }
    init(from decoder: Decoder) throws {
        let r = try RowReader(decoder)
        weightKg = max(0, r.double("weight_kg") ?? 0)
        reps = r.int("reps").map { max(0, $0) }
        target = max(1, r.int("target") ?? 5)
        warmup = r.bool("warmup") ?? false
        at = r.int("at")
        extra = r.extras(known: WorkoutSet.known)
    }
    func encode(to encoder: Encoder) throws {
        var w = RowWriter(encoder)
        try w.put("weight_kg", weightKg); try w.putOrNull("reps", reps); try w.put("target", target)
        if warmup { try w.put("warmup", warmup) }
        try w.put("at", at)
        try w.extras(extra, known: WorkoutSet.known)
    }

    var isDone: Bool { reps != nil }
    var isMissed: Bool { (reps ?? target) < target }
}

struct WorkoutExercise: Codable, Hashable, Sendable {
    var name: String
    /// Rest after a work set that hit its target; a missed set rests longer (Training.rest).
    var restS: Int = 180
    /// What the next session adds after every work set hit its target.
    var incrementKg: Double?
    /// Warm-ups follow the work weight: changing it works them out again (Training.warmups).
    var warmup = false
    var sets: [WorkoutSet] = []
    var extra: [String: JSONValue] = [:]

    static let known: Set<String> = ["name", "rest_s", "increment_kg", "warmup", "sets"]

    init(name: String, restS: Int = 180, incrementKg: Double? = nil, warmup: Bool = false, sets: [WorkoutSet] = []) {
        self.name = name; self.restS = restS; self.incrementKg = incrementKg; self.warmup = warmup; self.sets = sets
    }
    init(from decoder: Decoder) throws {
        let r = try RowReader(decoder)
        name = r.string("name") ?? "Exercise"
        restS = max(0, r.int("rest_s") ?? 180)
        incrementKg = r.double("increment_kg")
        warmup = r.bool("warmup") ?? false
        sets = r.value("sets") ?? []
        extra = r.extras(known: WorkoutExercise.known)
    }
    func encode(to encoder: Encoder) throws {
        var w = RowWriter(encoder)
        try w.put("name", name); try w.put("rest_s", restS); try w.put("increment_kg", incrementKg)
        if warmup { try w.put("warmup", warmup) }
        try w.put("sets", sets)
        try w.extras(extra, known: WorkoutExercise.known)
    }

    var workSets: [WorkoutSet] { sets.filter { !$0.warmup } }
    var warmupSets: [WorkoutSet] { sets.filter(\.warmup) }
    /// The heaviest work set's weight (the exercise's weight for the session).
    var workWeightKg: Double? { workSets.map(\.weightKg).max() }
    /// Every work set done. Warm-ups are optional, so they don't hold it back.
    var isComplete: Bool {
        let work = workSets.isEmpty ? sets : workSets
        return !work.isEmpty && work.allSatisfy(\.isDone)
    }
}

struct Workout: Codable, Hashable, Identifiable, Sendable {
    var id: String
    /// The local day it started, in the server's time zone.
    var day: String
    var name: String
    var routineID: String?
    /// Which of the routine's sessions this was (0 is A).
    var session: Int?
    var startedAt: Int
    /// nil while it's in progress.
    var endedAt: Int?
    /// Seconds of guided stretching done with it.
    var stretchS: Int?
    var note: String?
    /// app | agent
    var source: String?
    var exercises: [WorkoutExercise] = []
    var updatedAt: Int
    var deleted = false
    var version: Int?
    var extra: [String: JSONValue] = [:]

    static let known: Set<String> = ["id", "day", "name", "routine_id", "session", "started_at", "ended_at", "stretch_s",
                                     "note", "source", "exercises", "updated_at", "deleted", "version"]

    init(id: String = UUID().uuidString.lowercased(), day: String, name: String, routineID: String? = nil,
         session: Int? = nil, startedAt: Int = nowMs(), exercises: [WorkoutExercise] = []) {
        self.id = id; self.day = day; self.name = name; self.routineID = routineID; self.session = session
        self.startedAt = startedAt; self.exercises = exercises; source = "app"
        updatedAt = nowMs()
    }
    init(from decoder: Decoder) throws {
        let r = try RowReader(decoder)
        id = r.string("id") ?? UUID().uuidString.lowercased()
        day = r.string("day") ?? ""
        name = r.string("name") ?? "Workout"
        routineID = r.string("routine_id").flatMap { $0.isEmpty ? nil : $0 }
        session = r.int("session")
        startedAt = r.int("started_at") ?? r.int("updated_at") ?? 0
        endedAt = r.int("ended_at")
        stretchS = r.int("stretch_s")
        note = r.string("note")
        source = r.string("source")
        exercises = r.value("exercises") ?? []
        updatedAt = r.int("updated_at") ?? 0
        deleted = r.bool("deleted") ?? false
        version = r.int("version")
        extra = r.extras(known: Workout.known)
    }
    func encode(to encoder: Encoder) throws {
        var w = RowWriter(encoder)
        try w.put("id", id); try w.put("day", day); try w.put("name", name); try w.putOrNull("routine_id", routineID)
        try w.put("session", session); try w.put("started_at", startedAt); try w.putOrNull("ended_at", endedAt)
        try w.put("stretch_s", stretchS); try w.put("note", note); try w.put("source", source)
        try w.put("exercises", exercises)
        try w.put("updated_at", updatedAt); try w.put("deleted", deleted); try w.put("version", version)
        try w.extras(extra, known: Workout.known)
    }

    var isActive: Bool { endedAt == nil }
    var allSets: [WorkoutSet] { exercises.flatMap(\.sets) }
    /// Progress counts work sets only: warm-ups are optional, so "3 of 7" means the prescribed work.
    var doneWorkSets: Int { exercises.flatMap(\.workSets).filter(\.isDone).count }
    var workSetCount: Int { exercises.flatMap(\.workSets).count }
    /// kg × reps over the done work sets.
    var volumeKg: Double {
        exercises.flatMap(\.workSets).reduce(0) { $0 + $1.weightKg * Double($1.reps ?? 0) }
    }
    /// Seconds from start to finish (or to now while it's running).
    func duration(now: Int = nowMs()) -> Int { max(0, ((endedAt ?? now) - startedAt) / 1000) }

    // An Apple Watch workout copied from the health server by `food health refresh` (SPEC "workouts"):
    // read-only, for showing. Its energy is already in the day's Health active energy, so nothing adds it.
    var isFromHealth: Bool { source == "health" }
    /// The HealthKit activity without its prefix, such as "Elliptical" or "TraditionalStrengthTraining".
    var activity: String? { extra["activity"]?.string }
    var activeKcal: Double? { extra["active_kcal"]?.double }
    var avgHeartRate: Double? { extra["avg_hr"]?.double }
    var maxHeartRate: Double? { extra["max_hr"]?.double }
    var distanceM: Double? { extra["distance_m"]?.double }
    /// The app or Watch that recorded it ("Shlok’s Apple Watch"), and a gym machine it paired with.
    var recordedBy: String? { extra["recorded_by"]?.string }
    var device: String? { extra["device"]?.string }
    /// The Plate workout this is the Watch's recording of, as the server last saw it.
    var sameAs: String? { extra["same_as"]?.string }
}

// MARK: - Routines

struct RoutineExercise: Codable, Hashable, Sendable {
    var name: String
    var sets: Int = 3
    var reps: Int = 5
    var restS: Int = 180
    var incrementKg: Double = UnitFactor.kgPerLb * 5
    /// Warm-up sets before the work sets (Training.warmups).
    var warmup = true
    /// The first session's weight, before there's any history.
    var weightKg: Double?
    var extra: [String: JSONValue] = [:]

    static let known: Set<String> = ["name", "sets", "reps", "rest_s", "increment_kg", "warmup", "weight_kg"]

    init(name: String, sets: Int = 3, reps: Int = 5, restS: Int = 180, incrementKg: Double, warmup: Bool = true,
         weightKg: Double? = nil) {
        self.name = name; self.sets = sets; self.reps = reps; self.restS = restS; self.incrementKg = incrementKg
        self.warmup = warmup; self.weightKg = weightKg
    }
    init(from decoder: Decoder) throws {
        let r = try RowReader(decoder)
        name = r.string("name") ?? "Exercise"
        sets = min(20, max(1, r.int("sets") ?? 3))
        reps = min(100, max(1, r.int("reps") ?? 5))
        restS = max(0, r.int("rest_s") ?? 180)
        incrementKg = max(0, r.double("increment_kg") ?? UnitFactor.kgPerLb * 5)
        warmup = r.bool("warmup") ?? true
        weightKg = r.double("weight_kg")
        extra = r.extras(known: RoutineExercise.known)
    }
    func encode(to encoder: Encoder) throws {
        var w = RowWriter(encoder)
        try w.put("name", name); try w.put("sets", sets); try w.put("reps", reps); try w.put("rest_s", restS)
        try w.put("increment_kg", incrementKg); try w.put("warmup", warmup); try w.put("weight_kg", weightKg)
        try w.extras(extra, known: RoutineExercise.known)
    }
}

struct RoutineSession: Codable, Hashable, Sendable {
    var name: String
    var exercises: [RoutineExercise] = []
    var extra: [String: JSONValue] = [:]

    static let known: Set<String> = ["name", "exercises"]

    init(name: String, exercises: [RoutineExercise] = []) { self.name = name; self.exercises = exercises }
    init(from decoder: Decoder) throws {
        let r = try RowReader(decoder)
        name = r.string("name") ?? "Workout"
        exercises = r.value("exercises") ?? []
        extra = r.extras(known: RoutineSession.known)
    }
    func encode(to encoder: Encoder) throws {
        var w = RowWriter(encoder)
        try w.put("name", name); try w.put("exercises", exercises)
        try w.extras(extra, known: RoutineSession.known)
    }
}

struct Routine: Codable, Hashable, Identifiable, Sendable {
    var id: String
    var name: String
    var sessions: [RoutineSession] = []
    /// Offer the warm-up stretches before each session.
    var stretch = true
    var createdAt = 0
    var updatedAt = 0
    var deleted = false
    var version: Int?
    var extra: [String: JSONValue] = [:]

    static let known: Set<String> = ["id", "name", "sessions", "stretch", "created_at", "updated_at", "deleted", "version"]

    init(id: String = UUID().uuidString.lowercased(), name: String, sessions: [RoutineSession], stretch: Bool = true) {
        self.id = id; self.name = name; self.sessions = sessions; self.stretch = stretch
        createdAt = nowMs(); updatedAt = createdAt
    }
    init(from decoder: Decoder) throws {
        let r = try RowReader(decoder)
        id = r.string("id") ?? UUID().uuidString.lowercased()
        name = r.string("name") ?? "Routine"
        sessions = r.value("sessions") ?? []
        stretch = r.bool("stretch") ?? true
        createdAt = r.int("created_at") ?? 0
        updatedAt = r.int("updated_at") ?? 0
        deleted = r.bool("deleted") ?? false
        version = r.int("version")
        extra = r.extras(known: Routine.known)
    }
    func encode(to encoder: Encoder) throws {
        var w = RowWriter(encoder)
        try w.put("id", id); try w.put("name", name); try w.put("sessions", sessions); try w.put("stretch", stretch)
        try w.put("created_at", createdAt); try w.put("updated_at", updatedAt)
        try w.put("deleted", deleted); try w.put("version", version)
        try w.extras(extra, known: Routine.known)
    }
}
