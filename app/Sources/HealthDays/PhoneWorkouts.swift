// Apple Health workouts read on the phone, the last week of them, so a walk the Watch just saved shows on Today
// with its energy, heart rate and distance right away. Otherwise it waits for the health server's next upload
// (HealthKit's background delivery is hourly) and the `food health refresh` after it. They're never saved or
// synced: Training.withPhoneWorkouts drops one once the server's copy arrives. Builds without a health server
// have no other source of Health workouts.
//
// Read when Exercise appears, on foreground, on pull to refresh, and when HealthSync's workout observer fires
// with the app open. Needs Health access already asked for (HealthSync, or HealthDaysPush with workouts).
import Foundation
import HealthKit

@MainActor
enum PhoneWorkouts {
    static let days = 7
    private static let health = HKHealthStore()
    private static var reading = false

    static func refresh() async {
        let asked = BuildFeatures.healthServer ? HealthSync.shared.requested : HealthDaysPush.shared.requested
        guard asked, HKHealthStore.isHealthDataAvailable(), !UserDefaults.standard.bool(forKey: "PlateDemo"),
              !reading else { return }
        reading = true
        defer { reading = false }
        let from = Days.date(Days.add(-days, to: Days.today))
        let descriptor = HKSampleQueryDescriptor(predicates: [.workout(HKQuery.predicateForSamples(withStart: from, end: nil))],
                                                 sortDescriptors: [SortDescriptor(\.startDate)])
        do {
            let found = try await descriptor.result(for: health)
            let rows = found.filter { $0.endDate > $0.startDate }.map(row)
            if rows != Store.shared.phoneWorkouts {
                Store.shared.phoneWorkouts = rows
            }
        } catch {
            Breadcrumbs.drop("phone workouts: \(error.localizedDescription)")
        }
    }

    /// A workout row like the server's copy (healthpull.rs): the activity, times, energy, heart rate, distance.
    private static func row(_ w: HKWorkout) -> Workout {
        let activity = String(HealthSync.activityName(w.workoutActivityType).dropFirst("HKWorkoutActivityType".count))
        let ms = { (d: Date) in Int(d.timeIntervalSince1970 * 1000) }
        var out = Workout(id: "phone-" + w.uuid.uuidString.lowercased(), day: Days.key(w.startDate),
                          name: Training.activityTitle(activity), startedAt: ms(w.startDate))
        out.endedAt = ms(w.endDate)
        out.source = "health"
        out.updatedAt = 0 // not a synced row; and the same read twice compares equal
        let stats = { (id: HKQuantityTypeIdentifier) in w.statistics(for: HKQuantityType(id)) }
        let bpm = HKUnit.count().unitDivided(by: .minute())
        let kcal = stats(.activeEnergyBurned)?.sumQuantity()?.doubleValue(for: .kilocalorie())
        let distance = [HKQuantityTypeIdentifier.distanceWalkingRunning, .distanceCycling, .distanceSwimming,
                        .distanceDownhillSnowSports, .distanceWheelchair]
            .lazy.compactMap { stats($0)?.sumQuantity()?.doubleValue(for: .meter()) }.first
        let heart = stats(.heartRate)
        var extra: [String: JSONValue] = ["activity": .string(activity), "recorded_by": .string(w.sourceRevision.source.name)]
        if let kcal { extra["active_kcal"] = .number((kcal * 10).rounded() / 10) }
        if let v = heart?.averageQuantity()?.doubleValue(for: bpm) { extra["avg_hr"] = .number(v.rounded()) }
        if let v = heart?.maximumQuantity()?.doubleValue(for: bpm) { extra["max_hr"] = .number(v.rounded()) }
        if let distance { extra["distance_m"] = .number(distance.rounded()) }
        out.extra = extra
        return out
    }
}
