import Charts
import SwiftUI

/// The food prices (public.app_food_prices): every priced food and every food eaten in the last 90 days, with what it
/// cost over them; estimates until you set your own.
struct FoodPrices: Codable {
    struct Food: Codable, Hashable, Identifiable {
        let key: String
        let title: String
        let usd_per_100kcal: Double?
        let usd_per_100g: Double?
        let usd_each: Double?
        let each_unit: String?
        let bought: String?
        let note: String?
        let source: String?
        let logs_90d: Int
        let kcal_90d: Double
        let cost_90d: Double?
        let per_25g_protein: Double?
        var id: String { key }
        var priced: Bool { usd_per_100kcal != nil || usd_per_100g != nil || usd_each != nil }

        /// "$1.00 / 100 kcal", "$0.70 each", ...
        var priceText: String {
            var parts: [String] = []
            if let v = usd_per_100kcal { parts.append("\(Fmt.usd(v)) / 100 kcal") }
            if let v = usd_per_100g { parts.append("\(Fmt.usd(v)) / 100 g") }
            if let v = usd_each { parts.append("\(Fmt.usd(v)) " + (each_unit.map { "a \($0)" } ?? "each")) }
            return parts.isEmpty ? "no price" : parts.joined(separator: " · ")
        }
    }
    /// One food or recipe on the Good value list (eaten in the last 90 days, priced as bought).
    struct Value: Codable, Hashable, Identifiable {
        let title: String
        let logs: Int
        let kcal_per_usd: Double?
        let protein_per_usd: Double?
        let per_100kcal: Double?
        var cost: Double? = nil   // recipes: one serving
        var kcal: Double? = nil
        var id: String { title }
    }
    struct ValueLists: Codable, Hashable {
        @LossyArray var foods: [Value]
        @LossyArray var recipes: [Value]
    }
    struct DayCost: Codable, Hashable, Identifiable {
        let day: String
        let cost: Double
        var id: String { day }
        var date: Date { LogDay.date(day) }
    }
    struct Summary: Codable, Hashable {
        @LossyDictionary var periods: [String: FoodCostPeriod]
        @LossyArray var trend: [DayCost]
    }
    let office_food_free: Bool
    @LossyOptional var summary: Summary? = nil
    @LossyOptional var value: ValueLists? = nil
    @LossyArray var foods: [Food]   // a malformed food is left out, not the whole list
}

/// One period's food cost (food.cost_summary): the total, the days with food logged, per day, per 100 kcal.
struct FoodCostPeriod: Codable, Hashable {
    let from: String
    let to: String
    let total: Double
    let days: Int
    let per_day: Double?
    let per_100kcal: Double?
}

/// The periods in the order they're shown.
let foodCostPeriods: [(key: String, name: String)] = [
    ("today", "Today"), ("this_month", "This month"), ("last_month", "Last month"), ("last_30", "Last 30 days"),
    ("last_90", "Last 90 days"),
]

/// The periods worth showing: "Last 30 days" is left out when it covers the same days as last month (on the 1st both
/// are the month just ended).
func shownFoodCostPeriods(_ periods: [String: FoodCostPeriod], today: Bool = true) -> [(key: String, name: String, period: FoodCostPeriod)] {
    foodCostPeriods.compactMap { p in
        guard let v = periods[p.key], today || p.key != "today" else { return nil }
        if p.key == "last_30", let m = periods["last_month"], m.from == v.from && m.to == v.to || (m.total == v.total && m.days == v.days) { return nil }
        return (p.key, p.name, v)
    }
}

/// One period's line: total, and the per-day average over the days with food logged.
struct FoodCostPeriodRow: View {
    let name: String
    let period: FoodCostPeriod

    var body: some View {
        LabeledContent {
            VStack(alignment: .trailing) {
                Text(Fmt.usd(period.total)).monospacedDigit()
                if name != "Today", let d = period.per_day {
                    Text("\(Fmt.usd(d)) a day · \(period.days) day\(period.days == 1 ? "" : "s")").font(.caption).foregroundStyle(.secondary)
                }
            }
        } label: { Text(name) }
    }
}

extension Store {
    func fetchFoodPrices() async -> FoodPrices? {
        guard creds.isComplete, let data = try? await API(creds: creds).rpc("app_food_prices") else { return nil }
        do {
            return try JSONDecoder().decode(FoodPrices.self, from: data)
        } catch {
            message = "Prices: \(APIError.describe(error))"
            return nil
        }
    }

    /// Sets a food's price (any of the three; nil clears it); nil when saved, else the error.
    func setFoodPrice(title: String, per100kcal: Double?, per100g: Double?, each: Double?, eachUnit: String?,
                      note: String?) async -> String? {
        let args: [String: Any] = ["p_title": title, "p_usd_per_100kcal": per100kcal ?? NSNull(),
                                   "p_usd_per_100g": per100g ?? NSNull(), "p_usd_each": each ?? NSNull(),
                                   "p_each_unit": eachUnit ?? NSNull(), "p_note": note ?? NSNull()]
        do {
            _ = try await API(creds: creds).rpc("app_food_price_set", json: args)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    func deleteFoodPrice(key: String) async {
        offerUndo(try? await API(creds: creds).rpc("app_food_price_delete", json: ["p_key": key]), fallback: "price")   // Undo
    }

    func setOfficeFoodFree(_ free: Bool) async {
        _ = try? await API(creds: creds).rpc("app_food_office_free", json: ["p_free": free])
    }
}

/// Every food with its price and what it cost over the last 90 days (most first); tap to edit, swipe to remove a
/// price; the office food free or not.
struct FoodPricesView: View {
    @EnvironmentObject var store: Store
    @State private var prices: FoodPrices?
    @State private var search = ""
    @State private var editing: FoodPriceEdit?
    @State private var officeFree = true
    @State private var byProtein = false
    @State private var costSel: Date?   // a finger on the spend chart

    private func load() async {
        prices = await store.fetchFoodPrices()
        if let p = prices { officeFree = p.office_food_free }
    }

    private func shown(_ priced: Bool) -> [FoodPrices.Food] {
        (prices?.foods ?? []).filter { $0.priced == priced && (search.isEmpty || $0.title.localizedCaseInsensitiveContains(search)) }
    }

    var body: some View {
        List {
            if search.isEmpty, let sum = prices?.summary {
                Section {
                    ForEach(shownFoodCostPeriods(sum.periods), id: \.key) { p in FoodCostPeriodRow(name: p.name, period: p.period) }
                    if sum.trend.count >= 3 {
                        let hit = Scrub.nearest(sum.trend, at: costSel, by: { $0.date })
                        Chart {
                            ForEach(sum.trend) { d in
                                BarMark(x: .value("Day", d.date, unit: .day), y: .value("Cost", d.cost))
                                    .foregroundStyle(Color.accentColor)
                            }
                            if let h = hit {
                                ScrubRule(x: h.date, title: Scrub.day(h.date),
                                          lines: [ScrubLine(name: "Spent", value: String(format: "$%.2f", h.cost), color: Color.accentColor)])
                            }
                        }
                        .chartXSelection(value: $costSel)
                        .sensoryFeedback(.selection, trigger: hit?.date)
                        .chartYAxis {
                            AxisMarks { v in
                                AxisGridLine()
                                AxisValueLabel { if let x = v.as(Double.self) { Text("$\(Int(x))") } }
                            }
                        }
                        .frame(height: 110)
                    }
                } header: { Text("Spent on food (estimated)") } footer: {
                    Text("A day = the average over days with food logged (days under 1,000 kcal left out). The bars: the last 30 days.")
                }
            }
            if search.isEmpty, let v = prices?.value, !(v.foods.isEmpty && v.recipes.isEmpty) {
                Section {
                    Picker("Rank by", selection: $byProtein) {
                        Text("Calories per $").tag(false)
                        Text("Protein per $").tag(true)
                    }
                    .pickerStyle(.segmented)
                    DisclosureGroup("Recipes (\(v.recipes.count))") {
                        ForEach(ranked(v.recipes)) { valueRow($0, recipe: true) }
                    }
                    DisclosureGroup("Foods (\(v.foods.count))") {
                        ForEach(ranked(v.foods)) { valueRow($0, recipe: false) }
                    }
                } header: { Text("Good value") } footer: {
                    Text("What you ate in the last 90 days, most for your money first, priced as bought (the office food at what it would cost).")
                }
            }
            Section {
                Toggle("Office food is free", isOn: $officeFree)
                    .onChange(of: officeFree) { _, v in
                        guard v != prices?.office_food_free else { return }
                        Task { await store.setOfficeFoodFree(v); await load() }
                    }
            }
            let missing = shown(false)
            if !missing.isEmpty {
                Section("No price yet") {
                    ForEach(missing) { f in
                        Button { editing = FoodPriceEdit(title: f.title, food: f) } label: { row(f) }
                            .foregroundStyle(.primary)
                    }
                }
            }
            Section("Priced") {
                ForEach(shown(true)) { f in
                    Button { editing = FoodPriceEdit(title: f.title, food: f) } label: { row(f) }
                        .foregroundStyle(.primary)
                        .swipeActions {
                            Button("Remove", role: .destructive) {
                                Task { await store.deleteFoodPrice(key: f.key); await load() }
                            }
                        }
                }
            }
            RecentlyDeletedSection(area: "prices")   // removed prices, with Restore (UndoDelete.swift)
        }
        .navigationTitle("Prices")
        .searchable(text: $search)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { editing = FoodPriceEdit(title: "") } label: { Image(systemName: "plus") }
            }
        }
        .sheet(item: $editing, onDismiss: { Task { await load() } }) { e in FoodPriceView(edit: e) }
        .refreshable { await load() }
        .task { await load() }
        .onChange(of: store.deletedChange) { _, _ in Task { await load() } }   // an Undo / Restore
        .loadsRecentlyDeleted("prices")
    }

    private func ranked(_ list: [FoodPrices.Value]) -> [FoodPrices.Value] {
        list.sorted { byProtein ? ($0.protein_per_usd ?? 0) > ($1.protein_per_usd ?? 0)
                                : ($0.kcal_per_usd ?? 0) > ($1.kcal_per_usd ?? 0) }
    }

    private func valueRow(_ v: FoodPrices.Value, recipe: Bool) -> some View {
        let price = v.per_100kcal.map { "\(Fmt.usd($0)) / 100 kcal" } ?? ""
        let serving = recipe ? (v.cost.map { " · \(Fmt.usd($0)) a serving" } ?? "") : ""
        return HStack {
            VStack(alignment: .leading) {
                Text(v.title)
                Text(price + serving + " · \(v.logs)× in 90 days").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Text(byProtein ? "\(Fmt.amount(v.protein_per_usd ?? 0)) g/$" : "\(Int(v.kcal_per_usd ?? 0)) kcal/$")
                .monospacedDigit().foregroundStyle(.secondary)
        }
    }

    private func row(_ f: FoodPrices.Food) -> some View {
        HStack {
            VStack(alignment: .leading) {
                Text(f.title)
                Text(f.priceText + (f.source == "user" ? " · yours" : f.priced ? " · estimate" : ""))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            VStack(alignment: .trailing) {
                if let c = f.cost_90d { Text(Fmt.usd(c)) }
                Text("\(f.logs_90d)× in 90 days").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

/// What the price sheet edits: a food by name (from the log or the Prices list; empty = a new one).
struct FoodPriceEdit: Identifiable {
    let title: String
    var food: FoodPrices.Food? = nil
    var id: String { "price " + title }
}

/// One food's price: per 100 kcal (most foods: a logged amount's calories set its cost), per 100 g (low-calorie
/// foods with grams) or each (per log, or per unit like a capsule).
struct FoodPriceView: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    let edit: FoodPriceEdit
    @State private var title = ""
    @State private var per100kcal = ""
    @State private var per100g = ""
    @State private var each = ""
    @State private var eachUnit = ""
    @State private var note = ""
    @State private var error: String?
    @State private var loaded = false

    private func num(_ s: String) -> Double? {
        Double(s.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "$", with: ""))
    }

    var body: some View {
        NavigationStack {
            Form {
                if edit.title.isEmpty {
                    Section { TextField("Food name, as logged", text: $title) }
                }
                Section {
                    field("Per 100 kcal", $per100kcal)
                    field("Per 100 g", $per100g)
                    field("Each", $each)
                    TextField("each = per (capsule, tablet…; empty: per log)", text: $eachUnit)
                } header: { Text(edit.title.isEmpty ? "Price" : edit.title) } footer: {
                    Text("Dollars. Per 100 kcal covers most foods; per 100 g or each is for ones with few calories "
                         + "(a can, a coffee, pills). Restaurant or delivery food: what you paid, fees and tip in.")
                }
                Section { TextField("Note", text: $note) }
                if let error { Text(error).foregroundStyle(.red) }
            }
            .navigationTitle("Price")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        Task {
                            let name = edit.title.isEmpty ? title.trimmingCharacters(in: .whitespaces) : edit.title
                            let u = eachUnit.trimmingCharacters(in: .whitespaces)
                            let n = note.trimmingCharacters(in: .whitespaces)
                            if let e = await store.setFoodPrice(title: name, per100kcal: num(per100kcal), per100g: num(per100g),
                                                                each: num(each), eachUnit: u.isEmpty ? nil : u,
                                                                note: n.isEmpty ? nil : n) {
                                error = e
                            } else {
                                dismiss()
                            }
                        }
                    }
                    .disabled(num(per100kcal) == nil && num(per100g) == nil && num(each) == nil
                              || (edit.title.isEmpty && title.trimmingCharacters(in: .whitespaces).isEmpty))
                }
            }
            .task {
                guard !loaded else { return }
                loaded = true
                var f = edit.food
                if f == nil, !edit.title.isEmpty {   // from the log: look the food up
                    f = await store.fetchFoodPrices()?.foods.first { $0.title.caseInsensitiveCompare(edit.title) == .orderedSame }
                }
                if let f {
                    per100kcal = f.usd_per_100kcal.map { String(format: "%.2f", $0) } ?? ""
                    per100g = f.usd_per_100g.map { String(format: "%.2f", $0) } ?? ""
                    each = f.usd_each.map { String(format: "%.2f", $0) } ?? ""
                    eachUnit = f.each_unit ?? ""
                    note = f.note ?? ""
                }
            }
        }
        .presentationDetents([.large])
    }

    private func field(_ label: String, _ value: Binding<String>) -> some View {
        HStack {
            Text(label)
            Spacer()
            TextField("—", text: value).keyboardType(.decimalPad).multilineTextAlignment(.trailing).frame(width: 90)
        }
    }
}
