// Location history: records where the phone goes and sends it to a separate location server (LocationSecrets).
// Only builds with LocationSecrets.swift run it (BuildFeatures.locationServer).
//
// It uses iOS's two low-power services, never continuous GPS: significant changes (a point after a move of
// roughly 500 m, at most about every 5 minutes) and visits (arriving at and leaving a place). With Always
// access iOS launches the app for both, even after it was closed, so neither needs the `location` background mode.
import CoreLocation
import Observation
import UIKit

@MainActor @Observable
final class LocationTracker: NSObject {
    static let shared = LocationTracker()

    enum Access { case notAsked, whenInUse, always, denied }

    private(set) var access: Access = .notAsked
    private(set) var precise = true
    /// Whether the user wants tracking. Until they've said so it follows Always access, which they can only
    /// have given by turning this on: right after a restart UserDefaults can't be read yet, and reading that as
    /// "off" would stop tracking.
    private(set) var wanted = false
    private(set) var pending = 0
    private(set) var lastPoint: Date?
    private(set) var lastUpload: Date?
    private(set) var problem: String?

    @ObservationIgnored private let manager = CLLocationManager()
    @ObservationIgnored private let queue = LocationQueue(
        url: URL.applicationSupportDirectory.appending(path: "Plate", directoryHint: .isDirectory).appending(path: "location-queue.json"))
    @ObservationIgnored private var started = false
    @ObservationIgnored private var monitoring = false
    @ObservationIgnored private var askingForAlways = false
    @ObservationIgnored private var flushing = false

    private enum Key {
        static let wanted = "locationWanted"
        static let askedAlways = "locationAskedAlways"
        static let lastPoint = "locationLastPoint"
        static let lastUpload = "locationLastUpload"
        static let lastStatus = "locationLastStatus"
    }
    private var defaults: UserDefaults { .standard }

    var on: Bool { wanted && access == .always }

    /// Call during launch: iOS hands over the event it launched the app for as soon as the delegate is set and
    /// monitoring starts again. Setting the delegate also reports the current access.
    func start() {
        guard BuildFeatures.locationServer, !started else { return }
        started = true
        lastPoint = defaults.object(forKey: Key.lastPoint) as? Date
        lastUpload = defaults.object(forKey: Key.lastUpload) as? Date
        pending = queue.events.count
        manager.delegate = self
        refresh()
    }

    // MARK: The switch

    func setWanted(_ on: Bool) {
        defaults.set(on, forKey: Key.wanted)
        if on { askForAccess() }
        refresh()
    }

    /// iOS asks in two steps: While Using first, then Always. It shows each question once; after that only
    /// iOS Settings can change the answer.
    private func askForAccess() {
        switch manager.authorizationStatus {
        case .notDetermined:
            askingForAlways = true
            manager.requestWhenInUseAuthorization()
        case .authorizedWhenInUse where !defaults.bool(forKey: Key.askedAlways):
            requestAlways()
        case .authorizedAlways:
            break
        default:
            openSettings()
        }
    }

    private func requestAlways() {
        askingForAlways = false
        defaults.set(true, forKey: Key.askedAlways)
        manager.requestAlwaysAuthorization()
    }

    func openSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
    }

    // MARK: Monitoring

    private func refresh() {
        switch manager.authorizationStatus {
        case .notDetermined: access = .notAsked
        case .authorizedWhenInUse: access = .whenInUse
        case .authorizedAlways: access = .always
        default: access = .denied
        }
        precise = manager.accuracyAuthorization == .fullAccuracy
        wanted = defaults.object(forKey: Key.wanted) as? Bool ?? (access == .always)

        if on && !monitoring {
            monitoring = true
            manager.startMonitoringSignificantLocationChanges()
            manager.startMonitoringVisits()
            Breadcrumbs.drop("location: monitoring")
        } else if !on && monitoring {
            monitoring = false
            manager.stopMonitoringSignificantLocationChanges()
            manager.stopMonitoringVisits()
            Breadcrumbs.drop("location: stopped")
        }
        noteStatus()
    }

    private func noteStatus() {
        let last = defaults.string(forKey: Key.lastStatus)
        // Nothing to explain until tracking has been on once.
        guard on || last != nil else { return }
        let text = on ? (precise ? "on" : "on, approximate location only") : (wanted ? "off: no Always access" : "off: turned off in Plate")
        guard text != last else { return }
        defaults.set(text, forKey: Key.lastStatus)
        record(.status(text, at: Date()))
    }

    fileprivate func accessChanged() {
        if askingForAlways && manager.authorizationStatus == .authorizedWhenInUse { requestAlways() }
        refresh()
    }

    fileprivate func moved(_ locations: [CLLocation]) {
        for place in locations where place.horizontalAccuracy >= 0 {
            // Every launch starts with iOS repeating the last point it had.
            if let lastPoint, place.timestamp <= lastPoint { continue }
            lastPoint = place.timestamp
            defaults.set(place.timestamp, forKey: Key.lastPoint)
            record(.move(at: place.timestamp, lat: place.coordinate.latitude, lon: place.coordinate.longitude,
                         accuracy: place.horizontalAccuracy, altitude: place.verticalAccuracy > 0 ? place.altitude : nil,
                         speed: place.speed, course: place.course))
        }
        flush()
    }

    fileprivate func visited(_ visit: CLVisit) {
        guard let event = LocationEvent.visit(arrival: visit.arrivalDate, departure: visit.departureDate,
                                              lat: visit.coordinate.latitude, lon: visit.coordinate.longitude,
                                              accuracy: visit.horizontalAccuracy) else { return }
        record(event)
    }

    private func record(_ event: LocationEvent) {
        // The kind only: breadcrumbs are uploaded with crash reports, and coordinates don't belong there.
        Breadcrumbs.drop("location: \(event.kind)")
        queue.append(event)
        pending = queue.events.count
        flush()
    }

    // MARK: Upload

    /// Sends what's waiting, if anything. Called for every new event and whenever the app gets to run.
    func flush() {
        guard started, !flushing, !queue.events.isEmpty else { return }
        flushing = true
        Task { @MainActor in
            var background = UIBackgroundTaskIdentifier.invalid
            let end = { @MainActor in
                if background != .invalid { UIApplication.shared.endBackgroundTask(background); background = .invalid }
            }
            background = UIApplication.shared.beginBackgroundTask(withName: "location") { MainActor.assumeIsolated { end() } }
            await send()
            flushing = false
            pending = queue.events.count
            end()
        }
    }

    private func send() async {
        while true {
            let batch = queue.next(500)
            guard !batch.isEmpty else { return }
            do {
                try await Self.post(batch)
            } catch {
                problem = (error as? URLError) != nil ? "Can't reach your server" : error.localizedDescription
                Breadcrumbs.drop("location: upload failed, \(batch.count) kept")
                return
            }
            queue.confirm(batch.count)
            pending = queue.events.count
            problem = nil
            lastUpload = Date()
            defaults.set(lastUpload, forKey: Key.lastUpload)
        }
    }

    private struct ServerError: LocalizedError {
        var code: Int
        var errorDescription: String? { code == 401 ? "Your server refused this build's token" : "Your server answered \(code)" }
    }

    /// Two retries, because the VPN to the server can need a moment after a background wake.
    nonisolated private static func post(_ events: [LocationEvent]) async throws {
        struct Batch: Encodable { var source = "plate"; var events: [LocationEvent] }
        var request = URLRequest(url: LocationSecrets.url, timeoutInterval: 8)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(LocationSecrets.token)", forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONEncoder().encode(Batch(events: events))
        for attempt in 1...3 {
            do {
                let (_, response) = try await URLSession.shared.data(for: request)
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                if code == 200 { return }
                throw ServerError(code: code)
            } catch let error as URLError {
                if attempt == 3 { throw error }
            }
            try await Task.sleep(for: .seconds(2))
        }
    }

    // MARK: Self-test, run in the simulator by ios-test.sh

    /// With Always access granted and a simulated location, a real point has to reach the queue file and stay
    /// there, since the test build's server can't be reached.
    func runSelfTest() {
        start()
        Task { @MainActor in
            for _ in 0..<40 where !queue.events.contains(where: { $0.kind == "move" }) { try? await Task.sleep(for: .milliseconds(500)) }
            let kinds = queue.events.map(\.kind)
            let ok = on && kinds.contains("move") && kinds.contains("status")
            print("LOCATION \(ok ? "OK" : "FAIL") access \(access), monitoring \(monitoring), queued \(kinds)")
            exit(ok ? 0 : 1)
        }
    }
}

/// Core Location calls these on the thread the manager was made on, which is the main one.
extension LocationTracker: CLLocationManagerDelegate {
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        MainActor.assumeIsolated { accessChanged() }
    }
    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        MainActor.assumeIsolated { moved(locations) }
    }
    nonisolated func locationManager(_ manager: CLLocationManager, didVisit visit: CLVisit) {
        MainActor.assumeIsolated { visited(visit) }
    }
    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Breadcrumbs.drop("location: error \((error as NSError).code)")
    }
}
