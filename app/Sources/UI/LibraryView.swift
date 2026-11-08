// WAVE 2: replace with DESIGN 4.8 Library (recipe builder, "New recipe", richer empty states).
// This placeholder already lists Favorites, My foods and Recipes with one-tap logging and swipe actions.
import SwiftUI

struct LibraryView: View {
    enum Segment: String, CaseIterable { case favorites = "Favorites", foods = "My foods", recipes = "Recipes" }
    @Environment(Store.self) private var store
    @Environment(Router.self) private var router
    @State private var segment = Segment.favorites
    @State private var query = ""
    @State private var path: [AddRoute] = []
    @State private var meal = Days.meal()

    private var items: [Food] {
        let base: [Food] = switch segment {
        case .favorites: store.favorites
        case .foods: store.myFoods
        case .recipes: store.recipes
        }
        let q = query.lowercased()
        return q.isEmpty ? base : base.filter { ($0.name + " " + ($0.brand ?? "")).lowercased().contains(q) }
    }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                if items.isEmpty {
                    empty.listRowBackground(Color.clear)
                } else {
                    ForEach(items) { food in
                        FoodResultRow(food: food) { path.append(.food(food)) } onLog: {
                            Actions.log(food, servings: 1, meal: Days.meal(), day: router.day)
                        }
                        .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
                        .swipeActions(edge: .leading) {
                            Button { store.setFavorite(food, !food.favorite) } label: {
                                Label(food.favorite ? "Unfavorite" : "Favorite", systemImage: food.favorite ? "star.slash" : "star")
                            }
                            .tint(Palette.accent)
                        }
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) { if let id = food.id { store.deleteFood(id: id) } } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .searchable(text: $query, prompt: "Filter")
            .searchToolbarBehavior(.minimize)
            .navigationTitle("Library")
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Picker("Show", selection: $segment) {
                        ForEach(Segment.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 260)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button { path.append(.create(name: "", barcode: nil)) } label: { Label("New food", systemImage: "plus") }
                        Button {} label: { Label("New recipe", systemImage: "list.bullet.rectangle") }
                            .disabled(true)
                    } label: { Image(systemName: "plus") }
                }
            }
            .navigationDestination(for: AddRoute.self) { route in
                switch route {
                case .food(let food): FoodDetailView(food: food, meal: $meal, day: router.day) { path.removeAll() }
                case .quickAdd: QuickAddView(meal: meal, day: router.day, initialName: "") { path.removeAll() }
                case .create(let name, let barcode):
                    CustomFoodForm(initialName: name, barcode: barcode) { saved in path = [.food(saved)] }
                }
            }
            .toastHost()
        }
    }

    @ViewBuilder private var empty: some View {
        VStack(spacing: 12) {
            Image(systemName: segment == .recipes ? "list.bullet.rectangle" : "star")
                .font(.system(size: 44)).foregroundStyle(.tertiary)
            Text(segment == .favorites ? "Star a food to keep it one tap away"
                 : segment == .recipes ? "Build a recipe from foods you eat" : "Foods you log show up here")
                .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 60)
    }
}
