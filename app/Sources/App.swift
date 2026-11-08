// Plate: the app entry point, crash breadcrumbs and Gala reporting, and the debug launch arguments
// used for demo mode and screenshots.
//
//   -PlateDemo YES            seed the demo fixture and disable networking
//   -PlateScreen <name>       open a screen at launch: add, quickadd, create, food, scanner, entry,
//                             settings, nutrients, trends, library, search
//   -PlateQuery <text>        prefill the Add sheet search
//   -PlateClock HH:mm         pretend it's this time today in America/Chicago
//   -PlateDaysAgo <n>         select the day n days before today in Today
//   -PlateScrollTo <section>  scroll Today to breakfast, lunch, dinner, snack, water, nutrients or health
//   -PlateConnection <state>  force the sync pill: offline, syncing, auth
//   -PlateState loading       show the first-launch placeholder
//   -PlateToast YES           show a sample undo toast
//   -PlateNoFocus YES         don't focus the Add sheet's search field
//   -heroShowsEaten YES       start the hero in "eaten" mode
//   -PlateRange 7|30|90       Trends range
//   -PlateTrendsFocus <card>  scroll Trends to calories, macros, protein, weight, activity, nutrients or map
//                             (also active and steps, as the health tiles send)
//   -PlateTrendDetail <kind>  push a Trends chart full screen: calories, macros, protein, weight, activity
//   -PlateNutrient <key>      open a nutrient's page (with -PlateScreen trends or nutrients)
//   -PlateNutrientsScroll <key> scroll Nutrients detail to that nutrient's row
//   -PlateSelectDaysAgo <n>   select the day n days back in every Trends chart (shows the callouts)
//   Library (wave 2): -PlateScreen recipes | foods | recipe (edit a recipe) | newrecipe | picker
//                     (ingredient picker) | ingredient (amount editor) | recipedetail;
//                     -PlateSegment favorites|foods|recipes; -PlateLibraryQuery <text>
//   Settings (wave 2): -PlateScreen goals | basis | about (scroll) | micros | mealsplit | limits;
//                     -PlateGoalEdit <key> opens a goal's inline editor
import SwiftUI
import UIKit

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        let previous = Breadcrumbs.start()
        GalaReporter.start(captureOutput: false, screenshotAfter: 8)
        Breadcrumbs.drop("launch")
        if let previous, previous.contains("FATAL") {
            GalaReporter.log("Plate previous run:\n" + previous.split(separator: "\n").suffix(60).joined(separator: "\n"))
        }
        return true
    }
}

@main
struct PlateApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    init() {
        DebugLaunch.applyClock()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(Store.shared)
                .environment(Router.shared)
                .environment(Toasts.shared)
                .tint(Palette.accentInk)
                .task { DebugLaunch.apply() }
        }
    }
}

@MainActor
enum DebugLaunch {
    private static var defaults: UserDefaults { .standard }

    /// Runs before the Store exists, so demo data lands on the pretend "today".
    nonisolated static func applyClock() {
        guard let clock = UserDefaults.standard.string(forKey: "PlateClock") else { return }
        let parts = clock.split(separator: ":").compactMap { Int($0) }
        guard parts.count == 2 else { return }
        let launch = Date()
        let start = Days.calendar.startOfDay(for: launch)
        let pretend = start.addingTimeInterval(Double(parts[0] * 3600 + parts[1] * 60))
        Days.now = { pretend.addingTimeInterval(Date().timeIntervalSince(launch)) }
    }

    static func apply() {
        let store = Store.shared, router = Router.shared
        if let back = defaults.string(forKey: "PlateDaysAgo").flatMap(Int.init), back > 0 {
            router.day = Days.add(-back, to: Days.today)
        }
        switch defaults.string(forKey: "PlateConnection") {
        case "offline": store.debugConnection = .offline(pending: 3)
        case "syncing": store.debugConnection = .syncing(pending: 2)
        case "auth": store.debugConnection = .authFailed
        default: break
        }
        if defaults.string(forKey: "PlateState") == "loading" { store.debugHideData() }
        if defaults.bool(forKey: "PlateToast"), let e = store.summary(for: Days.today).entries(.breakfast).last {
            Task {
                try? await Task.sleep(for: .milliseconds(900))
                Toasts.shared.logged([e])
            }
        }
        let query = defaults.string(forKey: "PlateQuery") ?? ""
        switch defaults.string(forKey: "PlateScreen") {
        case "add": router.add = AddRequest(meal: router.logMeal, day: router.day, query: query)
        case "quickadd": router.openAdd(start: .quickAdd)
        case "create": router.openAdd(start: .create)
        case "food":
            let id = store.favorites.first?.id ?? store.foodList.first?.id ?? ""
            router.openAdd(start: .food(id))
        case "scanner": router.openAdd(start: .scanner)
        case "entry":
            if let e = store.summary(for: router.day).entries(.breakfast).first { router.editing = EntryRef(id: e.id) }
        case "settings", "goals", "basis", "about", "micros", "mealsplit", "limits": router.todayPath = [.settings]
        case "nutrients": router.todayPath = [.nutrients(day: router.day)]
        case "trends": router.tab = .trends
        case "library", "recipes", "foods", "recipe", "newrecipe", "picker", "ingredient", "recipedetail":
            router.tab = .library
        case "search": router.tab = .search
        default: break
        }
    }
}
