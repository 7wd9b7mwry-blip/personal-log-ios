import SwiftUI
import WatchKit

/// The Pebble Food app's list (public.app_applewatch_foods): a category's usual few first (by recent use), the rest
/// under More; then how many servings (the crown) and Log. Logs queue with the uploads (public.app_applewatch_log ->
/// food.log_recipe, source watch), so they work offline.
struct WatchFood: Codable, Identifiable, Hashable {
    let name: String
    let category: String?
    let subcategory: String?
    let score: Double?
    var id: String { name }
}

struct FoodBook: Codable {
    let recipes: [WatchFood]
    let categories: [String]?
}

struct FoodView: View {
    @ObservedObject var up = Uploader.shared
    @State private var loading = false

    private var categories: [String] {
        var out = up.foodCategories.filter { c in up.foods.contains { $0.category == c } }
        for f in up.foods { let c = f.category ?? "Other"; if !out.contains(c) { out.append(c) } }
        return out
    }

    var body: some View {
        List {
            if up.foods.isEmpty {
                Text(loading ? "Loading…" : "No foods yet: open the Log app on the iPhone, then come back.")
                    .font(.footnote)
            }
            ForEach(categories, id: \.self) { c in
                NavigationLink(c) { FoodCategoryView(category: c) }
            }
        }
        .navigationTitle("Food")
        .task {
            loading = true
            await up.refreshFoods()
            loading = false
        }
    }
}

struct FoodCategoryView: View {
    let category: String
    @ObservedObject var up = Uploader.shared

    private var items: [WatchFood] { up.foods.filter { ($0.category ?? "Other") == category } }
    private var usual: [WatchFood] {
        Array(items.filter { ($0.score ?? 0) > 0 }.sorted { ($0.score ?? 0) > ($1.score ?? 0) }.prefix(6))
    }
    private var rest: [WatchFood] { items.filter { !usual.contains($0) } }

    var body: some View {
        List {
            ForEach(usual) { f in NavigationLink(f.name) { ServingsView(food: f) } }
            if usual.isEmpty {
                ForEach(rest) { f in NavigationLink(f.name) { ServingsView(food: f) } }
            } else if !rest.isEmpty {
                Section("More") {
                    ForEach(rest) { f in NavigationLink(f.name) { ServingsView(food: f) } }
                }
            }
        }
        .navigationTitle(category)
    }
}

struct ServingsView: View {
    let food: WatchFood
    @State private var servings = 1.0
    @State private var logged = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 8) {
            Text(food.name).font(.footnote).lineLimit(2).multilineTextAlignment(.center)
            Text(servings.formatted(.number.precision(.fractionLength(0...1))) + " ×")
                .font(.system(size: 36, weight: .semibold, design: .rounded))
                .focusable()
                .digitalCrownRotation($servings, from: 0.5, through: 10, by: 0.5, sensitivity: .low,
                                      isContinuous: false, isHapticFeedbackEnabled: true)
            Button(logged ? "Logged" : "Log") {
                Uploader.shared.logFood(food.name, servings: servings)
                WKInterfaceDevice.current().play(.success)
                logged = true
                Task { try? await Task.sleep(for: .seconds(0.8)); dismiss() }
            }
            .disabled(logged)
        }
        .navigationTitle("Servings")
    }
}
