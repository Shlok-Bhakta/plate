// The workout in progress, across tabs: starting one from a routine, tapping sets (each tap saves the whole
// workout, so it syncs and survives the app being killed), the rest timer's adjustments, the "rest's up"
// notification for when the phone is in a pocket, and finishing. The rest itself is derived from the newest
// done set's time (Training.rest), so nothing about it needs saving.
import SwiftUI
import UserNotifications

/// The guided stretches, on their own or before (`workoutID`) a workout.
struct StretchRequest: Identifiable, Hashable {
    let id = UUID()
    var kind: StretchKind
    var workoutID: String?
}

@Observable
@MainActor
final class WorkoutCenter {
    static let shared = WorkoutCenter()
    nonisolated static let restCategory = "plate.rest"
    nonisolated static let restID = "plate.rest"

    /// The workout shown full screen (in progress, or a finished one being edited).
    var presented: String?
    var stretching: StretchRequest?
    /// The rest (by its start) that was skipped, and seconds added to rests with +30 s.
    private(set) var skippedRest: Int?
    private(set) var addedRest: [Int: Int] = [:]

    private var store: Store { Store.shared }
    private var unit: BodyWeightUnit { Units.current.weight }
    private var smallestPlate: Double { UserDefaults.standard.double(forKey: Training.smallestPlateKey) }

    // MARK: Starting and finishing

    /// Starts the routine's session (or its next one), with the warm-up stretches first when asked.
    func start(_ routine: Routine, session: Int? = nil, stretchFirst: Bool) {
        let index = session ?? Training.nextSession(for: routine, in: store.workouts)
        let w = Training.makeWorkout(routine: routine, session: index, history: store.workouts, unit: unit,
                                     day: Days.today, smallestPlate: smallestPlate)
        begin(w, stretchFirst: stretchFirst)
    }

    /// Starts the bodyweight test: one max effort of each, aiming at the best so far.
    func startTest() {
        begin(Training.testWorkout(history: store.workouts, unit: unit, day: Days.today), stretchFirst: true)
    }

    /// Starts a copy of a past workout, or an empty one.
    func start(copying source: Workout?, name: String = "Workout") {
        let w = source.map { Training.again($0, history: store.workouts, day: Days.today) } ?? Workout(day: Days.today, name: name)
        begin(w, stretchFirst: false)
    }

    func startQuick15(_ kind: Training.Quick15) {
        guard let workout = Training.quick15(kind, unit: unit, day: Days.today) else {
            stretching = StretchRequest(kind: .mobility)
            return
        }
        begin(workout, stretchFirst: false)
    }

    private func begin(_ workout: Workout, stretchFirst: Bool) {
        if let running = store.activeWorkout { finish(running.id, quietly: true) }
        store.save(workout: workout)
        Haptics.medium()
        presented = workout.id
        if stretchFirst { stretching = StretchRequest(kind: .warmUp, workoutID: workout.id) }
        Task { await askForNotifications() }
    }

    /// Ends the workout now. Sets never done stay in it, as not done.
    func finish(_ id: String, quietly: Bool = false) {
        guard var w = store.workout(id: id) else { return }
        if w.endedAt == nil { w.endedAt = max(nowMs(), w.startedAt) }
        store.save(workout: w)
        cancelRestNotification()
        if presented == id { presented = nil }
        guard !quietly else { return }
        Haptics.success()
        let minutes = max(1, w.duration() / 60)
        let records = w.exercises.flatMap(\.workSets).filter(\.isRecord).count + Training.records(in: w, history: store.workouts).count
        let detail = records > 0 ? "\(records) new best\(records == 1 ? "" : "s")"
            : w.volumeKg > 0 ? "\(Training.weightValue(w.volumeKg, unit)) \(unit.symbol) lifted"
            : "\(w.doneWorkSets) sets"
        Toasts.shared.show(ToastModel(symbol: "trophy.fill", text: "\(w.name) done · \(minutes) min · \(detail)",
                                      action: ToastAction(title: "Cool down") { [weak self] in
                                          self?.stretching = StretchRequest(kind: .coolDown, workoutID: w.id)
                                      }))
    }

    /// Deletes a workout, with Undo.
    func delete(_ id: String) {
        if presented == id { presented = nil }
        guard let gone = store.deleteWorkout(id: id) else { return }
        if gone.isActive { cancelRestNotification() }
        Haptics.soft()
        Toasts.shared.show(ToastModel(symbol: "trash.fill", text: "\(gone.isFromHealth ? "Hid" : "Deleted") \(gone.name)",
                                      action: ToastAction { Store.shared.save(workout: gone) }))
    }

    // MARK: During it

    /// Edits a workout and saves it (a finished one keeps its end time).
    func update(_ id: String, _ change: (inout Workout) -> Void) {
        guard var w = store.workout(id: id) else { return }
        change(&w)
        store.save(workout: w)
        if w.isActive { scheduleRest(for: w) }
    }

    /// One tap on a set bubble (Training.tap). Doing a set starts the rest; a record or finishing an exercise's
    /// last set gets a stronger tap.
    func tap(_ id: String, exercise: Int, set: Int) {
        guard let w = store.workout(id: id), w.exercises.indices.contains(exercise),
              w.exercises[exercise].sets.indices.contains(set) else { return }
        let wasDone = w.exercises[exercise].sets[set].isDone
        update(id) { w in
            Training.tap(&w.exercises[exercise].sets[set])
            // A set done again (after clearing it) is a fresh rest.
            if !wasDone { skippedRest = nil }
        }
        guard let after = store.workout(id: id) else { return }
        let record = Training.records(in: after, history: store.workouts).contains(Training.SetRef(exercise: exercise, set: set))
        if !wasDone && (after.exercises[exercise].isComplete || record) { Haptics.success() } else { Haptics.light() }
    }

    /// A set's reps (or a hold's seconds) from the hold timer or the max effort sheet; nil makes it not done.
    func record(_ id: String, exercise: Int, set: Int, value: Int?) {
        guard let w = store.workout(id: id), w.exercises.indices.contains(exercise),
              w.exercises[exercise].sets.indices.contains(set) else { return }
        let wasDone = w.exercises[exercise].sets[set].isDone
        update(id) { w in
            w.exercises[exercise].sets[set].reps = value.map { max(0, $0) }
            w.exercises[exercise].sets[set].at = value == nil ? nil : w.exercises[exercise].sets[set].at ?? nowMs()
            if !wasDone { skippedRest = nil }
        }
        guard value != nil, let after = store.workout(id: id) else { return }
        if after.exercises[exercise].sets[set].isRecord || after.exercises[exercise].isComplete { Haptics.success() } else { Haptics.light() }
    }

    func skipRest(_ rest: Training.Rest) {
        skippedRest = rest.since
        cancelRestNotification()
        Haptics.soft()
    }

    func addRest(_ rest: Training.Rest, seconds: Int = 30) {
        addedRest[rest.since, default: 0] += seconds
        if let w = store.activeWorkout { scheduleRest(for: w) }
        Haptics.light()
    }

    /// The rest still running for a workout: nil once skipped.
    func rest(for w: Workout) -> (rest: Training.Rest, targetS: Int)? {
        guard let rest = Training.rest(w), skippedRest != rest.since else { return nil }
        return (rest, rest.targetS + (addedRest[rest.since] ?? 0))
    }

    /// The bubble the rest is counting toward, as "Squat · 65 lb × 5", "Push-up × 12", "Plank · 0:45" or
    /// "Sit-up · max in 1:00".
    func nextLabel(_ w: Workout) -> String? {
        guard let next = Training.nextUp(w) else { return nil }
        let e = w.exercises[next.exercise], s = e.sets[next.set]
        if s.max { return "\(e.name) · max" + (s.capS.map { " in \(Training.clock($0))" } ?? "") }
        switch e.kind {
        case .weight: return "\(e.name) · \(Training.weight(s.weightKg, unit)) × \(s.target)"
        case .bodyweight: return "\(e.name)" + (s.weightKg > 0.01 ? " · +\(Training.weight(s.weightKg, unit))" : "") + " × \(s.target)"
        case .hold: return "\(e.name) · \(Training.clock(s.target))"
        }
    }

    // MARK: Notifications

    private func askForNotifications() async {
        let center = UNUserNotificationCenter.current()
        if await center.notificationSettings().authorizationStatus == .notDetermined {
            _ = try? await center.requestAuthorization(options: [.alert, .sound])
        }
    }

    /// "Rest's up" at the end of the current rest, replacing any earlier one.
    func scheduleRest(for w: Workout) {
        guard !store.isDemo, let running = rest(for: w) else { return cancelRestNotification() }
        let rest = running.rest
        let fire = Double(rest.since) / 1000 + Double(running.targetS)
        let wait = fire - Date().timeIntervalSince1970
        guard wait > 1 else { return cancelRestNotification() }
        let content = UNMutableNotificationContent()
        content.title = rest.afterMissed ? "Rest's up. You've got this one." : "Rest's up"
        content.body = nextLabel(w).map { "Next: \($0)" } ?? w.name
        content.sound = .default
        content.categoryIdentifier = Self.restCategory
        content.interruptionLevel = .active
        let request = UNNotificationRequest(identifier: Self.restID, content: content,
                                            trigger: UNTimeIntervalNotificationTrigger(timeInterval: wait, repeats: false))
        UNUserNotificationCenter.current().add(request)
    }

    func cancelRestNotification() {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [Self.restID])
        center.removeDeliveredNotifications(withIdentifiers: [Self.restID])
    }

    /// A tapped "Rest's up": back to the workout.
    func openFromNotification() {
        Router.shared.tab = .train
        presented = store.activeWorkout?.id
    }
}
