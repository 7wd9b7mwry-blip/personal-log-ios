import SwiftUI

/// One recipe logged in the app, waiting to reach the food log (food.entry via public.app_food_log; kept on disk, so a
/// log with no signal goes later). The id makes a re-send nothing new.
struct FoodLog: Codable, Hashable, Identifiable {
    var id = UUID().uuidString
    let name: String
    let servings: Double
    let at: Date
    var source = "app"   // app | office
}

/// A day of the food log (public.app_food_day): each recipe log with its foods, the totals, the targets and what is
/// left of them.
/// One suggestion from public.app_food_suggest: a recipe, how many servings, and why.
struct FoodSuggestion: Codable, Hashable, Identifiable {
    let recipe: String
    let servings: Double
    let kcal: Double
    let protein: Double
    let why: String
    @LossyOptional var health_score: FoodHealth? = nil   // food.health_score per serving
    var id: String { recipe }
}

struct FoodDay: Codable {
    struct Item: Codable, Hashable, Identifiable {
        let id: Int
        let kind: String
        let title: String?
        let serving: String?
        let count: Double?
        let energy: Double?
        let protein: Double?
        let water_ml: Double?
        var cost: Double? = nil   // estimated dollars (food.price); nil = no price
    }
    struct Log: Codable, Hashable, Identifiable {
        let log_id: String
        let at: Date
        let recipe: String?
        let servings: Double?
        let source: String?
        let energy: Double?
        let protein: Double?
        let water_ml: Double?
        var cost: Double? = nil
        @LossyOptional var health_score: FoodHealth? = nil   // the recipe's predicted health per serving (food.health_score)
        @LossyArray var items: [Item]   // a malformed food is left out, not the whole day
        var id: String { log_id }
    }
    /// Our energy expenditure estimate (food.tdee): the typical day's burn, today's with the activity so far, and the
    /// target it suggests for the goal.
    struct TDEE: Codable, Hashable {
        let baseline: Double
        let expenditure: Double
        let suggested: Double
        let weight_trend_lb: Double?
        var typical_error: Double? = nil   // held-out: median miss of its 14-day weight-change predictions, kcal/day
        var error_n: Int? = nil
    }
    let day: String
    @LossyDictionary var totals: [String: Double]
    @LossyOptional var tdee: TDEE? = nil
    let target: [String: Double?]
    @LossyDictionary var left: [String: Double]
    let mirror_macrofactor: Bool
    @LossyArray var logs: [Log]   // a malformed log is left out, not the whole day
    var cost: Double? = nil                // the day's estimated cost
    var cost_priced_share: Double? = nil   // the share of its calories with a price
    @LossyOptional var cost_summary: [String: FoodCostPeriod]? = nil   // no longer sent (costs live in Food > Prices and Rankings > Food)

    func goal(_ k: String) -> Double? { target[k] ?? nil }
}

/// The macros the Today screen shows, with their units.
let foodMacros: [(key: String, name: String, unit: String)] = [
    ("energy", "Calories", "kcal"), ("protein", "Protein", "g"), ("carbs", "Carbs", "g"), ("fat", "Fat", "g"),
]

/// The Food tab's Today row: calories so far against the target.
struct FoodTodayRow: View {
    @EnvironmentObject var store: Store

    var body: some View {
        let d = store.foodDay
        let eaten = (d?.totals["energy"] ?? 0) + store.pendingFoodEnergy
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label("Today", systemImage: "fork.knife.circle")
                Spacer()
                if let goal = d?.goal("energy") {
                    Text("\(Int(eaten.rounded())) / \(Int(goal)) kcal").foregroundStyle(.secondary)
                } else {
                    Text("\(Int(eaten.rounded())) kcal").foregroundStyle(.secondary)
                }
            }
            if let goal = d?.goal("energy"), goal > 0 {
                ProgressView(value: min(eaten / goal, 1))
                    .tint(eaten > goal ? .orange : .accentColor)
                Text(eaten <= goal ? "\(Int((goal - eaten).rounded())) kcal left" : "\(Int((eaten - goal).rounded())) kcal over")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

/// A day of the logs by the day boundary (it starts at 5 AM, like the server's public.event_day: a 2 AM meal counts
/// for the day before).
enum LogDay {
    static let startHour = 5

    static func today() -> Date {
        Calendar.current.startOfDay(for: Date().addingTimeInterval(-Double(startHour) * 3600))
    }

    static func key(_ d: Date) -> String {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: d)
    }

    /// "2026-11-30" -> that day (local midnight).
    static func date(_ key: String) -> Date {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.date(from: key) ?? Date()
    }

    static func title(_ d: Date) -> String {
        let t = today()
        if d == t { return "Today" }
        if let y = Calendar.current.date(byAdding: .day, value: -1, to: t), d == y { return "Yesterday" }
        return d.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
    }
}

/// ‹ day › with a date picker: any past day, not the future.
struct DayPicker: View {
    @Binding var day: Date

    var body: some View {
        HStack(spacing: 4) {
            Button { step(-1) } label: { Image(systemName: "chevron.left") }
            DatePicker("Day", selection: $day, in: ...LogDay.today(), displayedComponents: .date)
                .labelsHidden()
                .onChange(of: day) { _, d in
                    let start = Calendar.current.startOfDay(for: d)
                    if start != d { day = start }
                }
            Button { step(1) } label: { Image(systemName: "chevron.right") }
                .disabled(day >= LogDay.today())
        }
        // in a List row the default style makes the whole row one tap target that fires both chevrons (back then
        // forward cancel out, so › did nothing on a past day): borderless buttons only take their own taps (#210)
        .buttonStyle(.borderless)
    }

    private func step(_ n: Int) {
        if let d = Calendar.current.date(byAdding: .day, value: n, to: day), d <= LogDay.today() { day = d }
    }
}

/// A day's food log (today unless another day is picked): the totals against the targets, each recipe logged (tap
/// for its foods; swipe to edit the amount or delete), the ones still being sent, and the targets.
struct FoodTodayView: View {
    @EnvironmentObject var store: Store
    @State private var editing = false
    @State private var amount: FoodAmountEdit?
    @State private var healthOpen: FoodHealthTarget?
    @State private var day = LogDay.today()
    @State private var other: FoodDay?   // a past day's log
    @State private var otherKey: String?   // the day `other` is for
    @State private var otherError: String?   // why the past day didn't load (not shown as "Nothing logged")

    private var isToday: Bool { day == LogDay.today() }
    private var shown: FoodDay? { isToday ? store.foodDay : other }

    private func tdeeText(_ t: FoodDay.TDEE) -> String {
        // a past day shows that day's estimate (food.tdee for the day), not today's
        let activity: String = isToday ? "with today's activity so far" : "with that day's activity"
        var s: String = "Our estimate: you burn about \(Int(t.baseline)) kcal on a typical day (\(Int(t.expenditure)) " + activity + ")"
        if let w = t.weight_trend_lb { s += ", weight trend \(Fmt.amount(w)) lb" }
        s += ". For your goal that suggests about \(Int(t.suggested)) kcal a day."
        if let e = t.typical_error {
            s += " Typically off by about \(Int(e)) kcal a day (how far its two-week predictions missed the scale"
            if let n = t.error_n { s += ", \(n) tries" }
            s += ")."
        }
        return s
    }

    private func reload() async {
        if isToday {
            await store.loadFoodDay()
        } else {
            let key = LogDay.key(day)
            if otherKey != key {   // another day: not the last one's log meanwhile
                other = nil
                otherError = nil
                otherKey = key
            }
            let r = await store.foodDayResult(key)
            if Task.isCancelled { return }
            switch r {
            case let .success(d):
                other = d
                otherError = nil
            case let .failure(e):
                other = nil
                otherError = APIError.describe(e)
            }
        }
    }

    var body: some View {
        List {
            // the day at the top: a bottom toolbar sits under iOS 26's floating tab bar, out of sight
            Section { DayPicker(day: $day).frame(maxWidth: .infinity) } footer: {
                Text("Pick any past day to edit or delete what was logged.")
            }
            if let d = shown {
                Section {
                    ForEach(foodMacros, id: \.key) { m in
                        let v = d.totals[m.key] ?? 0
                        LabeledContent(m.name) {
                            if let g = d.goal(m.key) {
                                Text("\(Fmt.amount(v.rounded())) / \(Fmt.amount(g)) \(m.unit)")
                            } else {
                                Text("\(Fmt.amount(v.rounded())) \(m.unit)")
                            }
                        }
                    }
                    if let w = d.totals["water_ml"], w > 0 {
                        LabeledContent("Water (from recipes)") { Text("\(Fmt.amount((w / 29.5735).rounded())) fl oz") }
                    }
                } footer: {
                    if let t = d.tdee {
                        Text(tdeeText(t))
                    }
                    if d.mirror_macrofactor {
                        Text("Also logged in MacroFactor while we compare the two. Deleting here doesn't delete it there.")
                    }
                }
            }
            if isToday {   // the energy model over time: typical burn +- SD, intake, weight trend vs the scale (ModelCharts.swift)
                Section {
                    NavigationLink(value: EntityRoute.energy) {   // by value: view pushes misroute later value links
                        Label("Burn and weight", systemImage: "chart.xyaxis.line")
                    }
                }
                FoodGoalSection()   // the goal + its 28-day pace, editable (#591 part 2)
            }
            if isToday && !store.foodLogs.isEmpty {
                Section("Sending") {
                    ForEach(store.foodLogs) { l in
                        HStack {
                            Text("\(Fmt.amount(l.servings)) × \(l.name)")
                            Spacer()
                            ProgressView().controlSize(.mini)
                        }
                    }
                }
            }
            Section {
                ForEach(shown?.logs ?? []) { l in
                    DisclosureGroup {
                        if let h = l.health_score {
                            Button { healthOpen = FoodHealthTarget(title: l.recipe ?? "", health: h, servings: l.servings ?? 1) } label: {
                                HStack {
                                    Text("Health a serving").foregroundStyle(Color.primary)
                                    Spacer()
                                    HealthBadge(health: h, label: false)
                                    Image(systemName: "info.circle").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                        ForEach(l.items) { it in
                            HStack {
                                if it.kind == "water" {
                                    Text("Water")
                                    Spacer()
                                    Text("\(Fmt.amount(((it.water_ml ?? 0) / 29.5735).rounded())) fl oz").foregroundStyle(.secondary)
                                } else {
                                    VStack(alignment: .leading) {
                                        Text(it.title ?? "")
                                        Text("\(Fmt.amount(it.count ?? 0)) × \(it.serving ?? "")").font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Text(it.energy.map { "\(Int($0)) kcal" } ?? "?").foregroundStyle(.secondary)
                                }
                            }
                            .swipeActions {
                                Button("Delete", role: .destructive) {   // at once, with Undo (UndoDelete.swift)
                                    Task { await store.deleteFood(entry: it.id); await reload() }
                                }
                                if it.kind == "food", let c = it.count {
                                    Button("Edit") {
                                        amount = FoodAmountEdit(title: it.title ?? "", unit: it.serving ?? "", value: c, entry: it.id)
                                    }.tint(.blue)
                                }
                            }
                        }
                    } label: {
                        HStack {
                            VStack(alignment: .leading) {
                                Text("\(Fmt.amount(l.servings ?? 1)) × \(l.recipe ?? "")")
                                Text(l.at.formatted(date: .omitted, time: .shortened) + (l.source == "watch" ? " · watch" : ""))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            VStack(alignment: .trailing) {
                                Text("\(Int(l.energy ?? 0)) kcal").foregroundStyle(.secondary)
                                if let h = l.health_score { HealthBadge(health: h) }
                            }
                        }
                    }
                    .swipeActions {
                        Button("Delete", role: .destructive) {   // at once, with Undo (UndoDelete.swift)
                            Task { await store.deleteFood(log: l.log_id); await reload() }
                        }
                        Button("Edit") {
                            amount = FoodAmountEdit(title: l.recipe ?? "", unit: "servings", value: l.servings ?? 1, log: l.log_id, at: l.at)
                        }.tint(.blue)
                    }
                }
            } header: { Text("Logged") } footer: {
                if shown?.logs.contains(where: { $0.health_score != nil }) == true { Text(FoodHealth.explainer) }
            }
            RecentlyDeletedSection(area: "food")   // swipe-deletes kept 60 days, with Restore (UndoDelete.swift)
        }
        .overlay {
            if !isToday {
                if let otherError {
                    LoadFailedView(error: otherError) { await reload() }
                } else if let o = other, o.logs.isEmpty {   // only a day that loaded with no logs
                    ContentUnavailableView("Nothing logged", systemImage: "fork.knife")
                } else if other == nil {
                    ProgressView()
                }
            }
        }
        .navigationTitle(LogDay.title(day))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { Button("Targets") { editing = true } }
        }
        .sheet(isPresented: $editing) { FoodTargetsView() }
        .sheet(item: $amount, onDismiss: { Task { await reload() } }) { a in
            FoodAmountView(edit: a, mirror: shown?.mirror_macrofactor ?? false)
        }
        .pushPage(item: $healthOpen) { .foodHealth(Carried(id: $0.id, value: $0)) }
        .refreshable { await reload() }
        .task(id: day) { await reload() }
        .onChange(of: store.deletedChange) { _, _ in Task { await reload() } }   // an Undo / Restore
        .loadsRecentlyDeleted("food")
    }
}

/// What the amount sheet edits: a whole log's servings (and its time), or one food's count.
struct FoodAmountEdit: Identifiable {
    let title: String
    let unit: String
    let value: Double
    var log: String? = nil
    var entry: Int? = nil
    var at: Date? = nil
    var id: String { log ?? "entry \(entry ?? 0)" }
}

/// A logged amount, typed or by halves (4 pizzas -> 2: the foods and the water scale with it); a whole log's time
/// too (logged late: move it to when it was eaten, any past day, its day by the 5 AM boundary).
struct FoodAmountView: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    let edit: FoodAmountEdit
    let mirror: Bool
    @State private var value: Double = 1
    @State private var time = Date()
    @State private var error: String?

    private var timeChanged: Bool { edit.at.map { abs($0.timeIntervalSince(time)) >= 60 } ?? false }

    var body: some View {
        OwnStack {
            Form {
                Section {
                    HStack {
                        TextField("amount", value: $value, format: .number)
                            .keyboardType(.decimalPad)
                        Text(edit.unit).foregroundStyle(.secondary)
                    }
                    Stepper("By halves", value: $value, in: 0.5...1000, step: 0.5)
                } header: { Text(edit.title) } footer: {
                    if mirror {
                        Text("Change it in MacroFactor too: its copy isn't edited from here.")
                    }
                }
                if edit.at != nil {
                    Section {
                        DatePicker("Eaten", selection: $time, in: ...Date(), displayedComponents: [.date, .hourAndMinute])
                    }
                }
                if let error { Text(error).foregroundStyle(.red) }
            }
            .navigationTitle(edit.at != nil ? "Edit" : "Amount")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        Task {
                            let e = edit.log != nil
                                ? await store.editFood(log: edit.log, servings: value == edit.value ? nil : value,
                                                       at: timeChanged ? time : nil)
                                : await store.editFood(entry: edit.entry, count: value)
                            if let e { error = e } else { dismiss() }
                        }
                    }
                    .disabled((value == edit.value && !timeChanged) || value <= 0)
                }
            }
            .onAppear { value = edit.value; time = edit.at ?? Date() }
        }
        .presentationDetents([.medium])
    }
}

/// The daily targets (calories and macros); empty = none.
struct FoodTargetsView: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    @State private var values: [String: String] = [:]
    @State private var error: String?

    var body: some View {
        OwnStack {
            Form {
                Section {
                    ForEach(foodMacros, id: \.key) { m in
                        HStack {
                            Text(m.name)
                            Spacer()
                            TextField("none", text: Binding(get: { values[m.key] ?? "" }, set: { values[m.key] = $0 }))
                                .keyboardType(.numberPad).multilineTextAlignment(.trailing).frame(width: 90)
                            Text(m.unit).foregroundStyle(.secondary)
                        }
                    }
                } footer: { Text("Your daily targets. Leave one empty for none.") }
                if let error { Text(error).foregroundStyle(.red) }
            }
            .navigationTitle("Targets")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        Task {
                            var t: [String: Any] = [:]
                            for m in foodMacros {
                                let s = (values[m.key] ?? "").trimmingCharacters(in: .whitespaces)
                                t[m.key] = Double(s) ?? NSNull()
                            }
                            if let e = await store.setFoodTargets(t) { error = e } else { dismiss() }
                        }
                    }
                }
            }
            .onAppear {
                for m in foodMacros {
                    if let g = store.foodDay?.goal(m.key) { values[m.key] = Fmt.amount(g) }
                }
            }
        }
    }
}
