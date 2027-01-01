// Location history: what the phone records and the queue that holds it until the location server has it.
// Pure Foundation; Sources/Location does the Core Location and network work.
import Foundation

/// One thing iOS reported, in the location server's format. Times are Unix seconds; `tz` is the phone's UTC
/// offset in seconds at the time.
struct LocationEvent: Codable, Equatable, Sendable {
    var kind: String
    var tz: Int
    var t: Double?
    var arrive: Double?
    var depart: Double?
    var lat: Double?
    var lon: Double?
    var acc: Double?
    var alt: Double?
    var speed: Double?
    var course: Double?
    var text: String?

    /// The phone was here at this moment.
    static func move(at date: Date, lat: Double, lon: Double, accuracy: Double, altitude: Double?, speed: Double,
                     course: Double, zone: TimeZone = .current) -> LocationEvent {
        LocationEvent(kind: "move", tz: zone.secondsFromGMT(for: date), t: date.timeIntervalSince1970, lat: lat, lon: lon,
                      acc: accuracy, alt: altitude, speed: speed >= 0 ? speed : nil, course: course >= 0 ? course : nil)
    }

    /// A stay. iOS says `distantPast` for an arrival it missed and `distantFuture` for a stay still going on.
    /// Returns nil when it knows neither.
    static func visit(arrival: Date, departure: Date, lat: Double, lon: Double, accuracy: Double,
                      zone: TimeZone = .current) -> LocationEvent? {
        let arrive = arrival == .distantPast ? nil : arrival
        let depart = departure == .distantFuture ? nil : departure
        guard let known = depart ?? arrive else { return nil }
        return LocationEvent(kind: "visit", tz: zone.secondsFromGMT(for: known), arrive: arrive?.timeIntervalSince1970,
                             depart: depart?.timeIntervalSince1970, lat: lat, lon: lon, acc: accuracy >= 0 ? accuracy : nil)
    }

    /// Tracking or its permission changed, so a gap in the history can be explained.
    static func status(_ text: String, at date: Date, zone: TimeZone = .current) -> LocationEvent {
        LocationEvent(kind: "status", tz: zone.secondsFromGMT(for: date), t: date.timeIntervalSince1970, text: text)
    }
}

/// Events waiting for the server, oldest first, kept in a file. Nothing leaves it until the server has it.
///
/// iOS can launch the app after a restart and before the first unlock, when the file exists but can't be read.
/// Events then stay in memory and join the file's once it opens; the file is never overwritten unread.
final class LocationQueue {
    private let url: URL
    private let limit: Int
    private var loaded = false
    private(set) var events: [LocationEvent] = []

    init(url: URL, limit: Int = 50_000) {
        self.url = url
        self.limit = limit
        load()
    }

    func append(_ event: LocationEvent) {
        events.append(event)
        save()
    }

    /// The oldest events to send next. Past the limit (years offline) the oldest are dropped first.
    func next(_ count: Int) -> [LocationEvent] {
        load()
        if events.count > limit { events.removeFirst(events.count - limit) }
        return Array(events.prefix(count))
    }

    /// Call once the server has the events `next` returned.
    func confirm(_ count: Int) {
        events.removeFirst(min(count, events.count))
        save()
    }

    private func load() {
        guard !loaded else { return }
        guard FileManager.default.fileExists(atPath: url.path) else { loaded = true; return }
        guard let data = try? Data(contentsOf: url) else { return }
        loaded = true
        if let saved = try? JSONDecoder().decode([LocationEvent].self, from: data) {
            events = saved + events
        } else {
            // Unreadable contents: keep them aside rather than lose them or get stuck on them.
            let aside = url.appendingPathExtension("bad")
            try? FileManager.default.removeItem(at: aside)
            try? FileManager.default.moveItem(at: url, to: aside)
        }
    }

    private func save() {
        load()
        guard loaded, let data = try? JSONEncoder().encode(events) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}
