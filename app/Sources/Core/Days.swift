// Day keys ("2026-11-08") are local days in America/Chicago (SPEC). Weeks start on Monday.
import Foundation

enum Days {
    static let zone = TimeZone(identifier: "America/Chicago") ?? .current

    static let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = zone
        c.firstWeekday = 2
        c.locale = Locale(identifier: "en_US_POSIX")
        return c
    }()

    private static let keyFormatter: DateFormatter = {
        let f = DateFormatter()
        f.calendar = calendar
        f.timeZone = zone
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    /// Overridable "now" for tests and screenshots.
    nonisolated(unsafe) static var now: () -> Date = { Date() }

    static func key(_ date: Date) -> String { keyFormatter.string(from: date) }
    static var today: String { key(now()) }

    /// Noon on that day in Chicago, which is safe across DST changes.
    static func date(_ key: String) -> Date {
        guard let d = keyFormatter.date(from: key) else { return now() }
        return calendar.date(byAdding: .hour, value: 12, to: d) ?? d
    }

    static func add(_ days: Int, to key: String) -> String {
        Days.key(calendar.date(byAdding: .day, value: days, to: date(key)) ?? date(key))
    }

    static func between(_ a: String, _ b: String) -> Int {
        calendar.dateComponents([.day], from: date(a), to: date(b)).day ?? 0
    }

    /// The Monday that starts the week holding `key`.
    static func weekStart(_ key: String) -> String {
        let weekday = calendar.component(.weekday, from: date(key)) // 1 = Sunday
        let offset = (weekday + 5) % 7
        return add(-offset, to: key)
    }

    static func week(_ start: String) -> [String] { (0..<7).map { add($0, to: start) } }

    static func dayNumber(_ key: String) -> Int { calendar.component(.day, from: date(key)) }

    static func weekdayLetter(_ key: String) -> String {
        ["S", "M", "T", "W", "T", "F", "S"][calendar.component(.weekday, from: date(key)) - 1]
    }

    static func weekdayShort(_ key: String) -> String {
        ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"][calendar.component(.weekday, from: date(key)) - 1]
    }

    /// "Today", "Yesterday", or "Thu, Nov 6".
    static func title(_ key: String, today: String = Days.today) -> String {
        if key == today { return "Today" }
        if key == add(-1, to: today) { return "Yesterday" }
        if key == add(1, to: today) { return "Tomorrow" }
        let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
        let month = months[calendar.component(.month, from: date(key)) - 1]
        return "\(weekdayShort(key)), \(month) \(dayNumber(key))"
    }

    /// The default meal for a moment (CLI rules): before 10:30 breakfast, before 15:00 lunch,
    /// before 21:00 dinner, otherwise snack.
    static func meal(at date: Date = Days.now()) -> Meal {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        let minutes = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
        if minutes < 10 * 60 + 30 { return .breakfast }
        if minutes < 15 * 60 { return .lunch }
        if minutes < 21 * 60 { return .dinner }
        return .snack
    }

    static func hour(_ date: Date = Days.now()) -> Int { calendar.component(.hour, from: date) }

    /// `logged_at` moved to `day` at the same Chicago wall-clock time. Adding 24 h steps would drift an
    /// hour across a DST change and could land on the wrong day. 0 (unknown) stays unknown.
    static func moving(loggedAt: Int, to day: String) -> Int {
        guard loggedAt > 0 else { return loggedAt }
        let old = Date(timeIntervalSince1970: Double(loggedAt / 1000))
        let time = calendar.dateComponents([.hour, .minute, .second], from: old)
        let start = calendar.startOfDay(for: date(day))
        guard let moved = calendar.date(bySettingHour: time.hour ?? 12, minute: time.minute ?? 0, second: time.second ?? 0, of: start)
        else { return loggedAt }
        return Int(moved.timeIntervalSince1970) * 1000 + loggedAt % 1000
    }

    /// A `logged_at` for an entry put on `day`: now when it's today, otherwise a time typical of the meal.
    static func loggedAt(day: String, meal: Meal) -> Int {
        if day == today { return Int(now().timeIntervalSince1970 * 1000) }
        let hour: Int = switch meal { case .breakfast: 8; case .lunch: 12; case .dinner: 19; case .snack: 15 }
        let start = calendar.startOfDay(for: date(day))
        let at = calendar.date(byAdding: .hour, value: hour, to: start) ?? start
        return Int(at.timeIntervalSince1970 * 1000)
    }
}
