import SwiftUI

/// MacroFactor recipes (macrofactor.recipe, flattened by the server). Logging hands the foods to the "Log Foods From
/// App" Shortcut, which logs each one in MacroFactor and comes back here.
struct FoodView: View {
    @EnvironmentObject var store: Store
    @State private var search = ""
    @State private var chosen: Choice?
    @State private var askAI = false
    @State private var openMore: Set<String> = []
    @State private var effects: [String: EffectInfo] = [:]   // recipe -> its effect badge (app_entity_badges 'food')
    @State private var effectOpen: EffectTarget?
    @State private var healthOpen: FoodHealthTarget?
    @State private var loggedWeek: String?   // "Food logged 3 of the last 7 days ..." (public.app_food_logged_week, #2297)

    var embedded = false   // a category of the Log tab (pushed there), not a tab of its own

    struct Choice: Identifiable { let name: String; var servings = 1.0; var id: String { name } }
    struct Subgroup: Hashable { let category: String; let name: String? }   // nil: the recipes in none

    var body: some View {
        Group {
            if embedded { content } else { OwnStack { content } }
        }
        .sheet(item: $chosen) { c in RecipeSheet(name: c.name, startServings: c.servings) }
        .sheet(isPresented: $askAI) { AskAIView(kind: "food") { await store.refresh() } }
        .pushPage(item: $effectOpen) { .effect($0) }
        .pushPage(item: $healthOpen) { .foodHealth(Carried(id: $0.id, value: $0)) }
    }

    /// "Food logged 3 of the last 7 days" while a recent day's log has under the analysis's minimum (1200 kcal): those
    /// days read as unlogged, not as intake, in the effects analysis. Nil (no line) when every day is logged.
    private func loadLoggedWeek() async {
        guard store.creds.isComplete,
              let data = try? await API(creds: store.creds).rpc("app_food_logged_week"),
              let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let unlogged = (j["unlogged"] as? NSNumber)?.intValue
        else { return }
        guard unlogged > 0 else { loggedWeek = nil; return }
        let logged = (j["logged"] as? NSNumber)?.intValue ?? 0
        let away = (j["away"] as? NSNumber)?.intValue ?? 0
        let minKcal = (j["min_kcal"] as? NSNumber)?.intValue ?? 1200
        var line = "Food logged \(logged) of the last \(7 - away) days"
        if away > 0 { line += " (\(away) away)" }
        line += ": \(unlogged) under \(minKcal) kcal count as unlogged in the analysis, not as intake."
        loggedWeek = line
    }

    /// The food screen; inside Log (embedded) it rides Log's navigation, on its own it has its own.
    @ViewBuilder private var content: some View {
        VStack(spacing: 0) {
            TimeBar()
            StatusLine()
            List {
                if search.isEmpty {
                    HubInsightCard(report: "Nutrition", starters: ["What in my eating is most worth changing?",
                                                                   "What does my food do to my sleep?"])
                        .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
                    Section { NavigationLink(value: EntityRoute.foodToday) { FoodTodayRow() } } footer: {
                        VStack(alignment: .leading, spacing: 4) {
                            if let loggedWeek { Text(loggedWeek).foregroundStyle(.orange) }
                            Text(FoodHealth.explainer)
                        }
                    }
                    ChargeMealsSection(search: $search)
                    if store.foodSuggest.isEmpty, let left = store.foodDay?.left["energy"], left <= 0 {
                        // nothing fits what's left (feature request #60): say so rather than hide the section
                        Section("Suggested next") {
                            Text(left < -50 ? "Calories done for today (\(Int(-left)) kcal over)" : "Calories done for today")
                                .foregroundStyle(.secondary)
                        }
                    }
                    if !store.foodSuggest.isEmpty {
                        Section("Suggested next") {
                            ForEach(store.foodSuggest) { s in
                                Button { chosen = Choice(name: s.recipe, servings: s.servings) } label: {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(s.servings == 1 ? s.recipe : "\(s.recipe) x\(Fmt.amount(s.servings))")
                                            .foregroundStyle(Color.primary)
                                        Text(s.why).font(.caption).foregroundStyle(.secondary)
                                        if let h = s.health_score ?? store.recipes.recipes[s.recipe]?.health_score { HealthBadge(health: h) }
                                    }
                                }
                            }
                        }
                    }
                    // categories first; tap one for its recipes
                    ForEach(store.recipes.sections(matching: ""), id: \.0) { category, names in
                        NavigationLink { categoryPage(category) } label: {
                            LabeledContent {
                                Text("\(names.count)")
                            } label: {
                                Label(category, systemImage: Self.icon(category))
                            }
                        }
                    }
                    // costs live in Prices and Rankings > Food, not in the log (user, 2026-12-02)
                    NavigationLink { FoodPricesView() } label: { Label("Prices and good value", systemImage: "dollarsign.circle") }
                    RecentlyDeletedSection(area: "recipes")   // deleted recipes, with Restore (UndoDelete.swift)
                } else {
                    ForEach(store.recipes.sections(matching: search), id: \.0) { category, names in
                        Section(category) { ForEach(names, id: \.self) { row($0) } }
                    }
                }
            }
            .refreshable { await store.refresh(); await store.flushFood(); await store.loadFoodDay(); await loadLoggedWeek() }
            .task {   // together (#3532)
                async let day: Void = store.loadFoodDay()
                async let week: Void = loadLoggedWeek()
                effects = await EffectInfo.load(store, kind: "food")
                _ = await (day, week)
            }
            .loadsRecentlyDeleted("recipes")
            .overlay {
                if store.recipes.names.isEmpty {
                    ContentUnavailableView("No recipes", systemImage: "fork.knife",
                                           description: Text("Add them in macrofactor.recipe, then pull to refresh."))
                }
            }
        }
        .searchable(text: $search)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { askAI = true } label: { Image(systemName: "sparkles") }
            }
            ToolbarItem(placement: .topBarLeading) {
                NavigationLink { RecipeEditView(name: "", isNew: true) } label: { Image(systemName: "plus") }
            }
        }
        .navigationTitle("Food")
        .navigationBarTitleDisplayMode(.inline)
    }

    /// One category's recipes. Pushed by plain links, not value ones: Food sits in Log's stack (pushed by a plain link
    /// too), and value links there sent Drinks back to the Food screen.
    private func categoryPage(_ category: String) -> some View {
            VStack(spacing: 0) {
                TimeBar()
                List {
                    let names = store.recipes.sections(matching: "").first { $0.0 == category }?.1 ?? []
                    let groups = store.recipes.groups(names)
                    let split = store.recipes.usual(names)
                    let usual = split.0, rest = split.1
                    // the usual few first; everything else (by subgroup when there are some) under More
                    ForEach(usual, id: \.self) { row($0) }
                    if groups.count <= 1 {
                        more(rest, all: usual.isEmpty)
                    } else {
                        Section {
                            DisclosureGroup(isExpanded: expanded(category, all: usual.isEmpty)) {
                                ForEach(groups, id: \.0) { sub, ns in
                                    NavigationLink { subgroupPage(Subgroup(category: category, name: sub)) } label: {
                                        LabeledContent { Text("\(ns.count)") } label: { Text(sub ?? "Other") }
                                    }
                                }
                            } label: { Text("More").foregroundStyle(.secondary) }
                        }
                    }
                }
            }
            .navigationTitle(category)
            .navigationBarTitleDisplayMode(.inline)
    }

    private func subgroupPage(_ g: Subgroup) -> some View {
            VStack(spacing: 0) {
                TimeBar()
                List {
                    let names = store.recipes.sections(matching: "").first { $0.0 == g.category }?.1 ?? []
                    let split = store.recipes.usual(store.recipes.groups(names).first { $0.0 == g.name }?.1 ?? [])
                    let usual = split.0, rest = split.1
                    ForEach(usual, id: \.self) { row($0) }
                    more(rest, all: usual.isEmpty)
                }
            }
            .navigationTitle(g.name ?? "Other")
            .navigationBarTitleDisplayMode(.inline)
    }

    /// The recipes not used lately, folded under More (open when nothing was used lately).
    @ViewBuilder
    private func more(_ names: [String], all: Bool) -> some View {
        if all {
            ForEach(names, id: \.self) { row($0) }
        } else if !names.isEmpty {
            Section {
                DisclosureGroup {
                    ForEach(names, id: \.self) { row($0) }
                } label: { Text("More (\(names.count))").foregroundStyle(.secondary) }
            }
        }
    }

    private func expanded(_ key: String, all: Bool) -> Binding<Bool> {
        Binding(get: { all || openMore.contains(key) },
                set: { if $0 { openMore.insert(key) } else { openMore.remove(key) } })
    }

    private func row(_ name: String) -> some View {
        Button { chosen = Choice(name: name) } label: {
            HStack {
                Text(name).foregroundStyle(Color.primary)
                // which way it leans for my goal outcomes, only when it leans (hold: what it helps and hurts)
                if let e = effects[name], e.badge, e.leans == "helps" || e.leans == "hurts" { EffectBadge(info: e) }
                Spacer()
                if let h = store.recipes.recipes[name]?.health_score { HealthBadge(health: h, label: false) }
                if store.recipes.recipes[name]?.items.contains(where: { $0.kind == "water" }) == true {
                    Image(systemName: "drop.fill").foregroundStyle(.blue)
                }
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
            }
        }
        .contextMenu {
            Button("What it does for me", systemImage: "heart.text.square") {
                effectOpen = EffectTarget(kind: "food", key: name, title: name)
            }
            if let h = store.recipes.recipes[name]?.health_score {
                Button("Health score: what helps and hurts", systemImage: "list.bullet") {
                    healthOpen = FoodHealthTarget(title: name, health: h)
                }
            }
        }
    }

    static func icon(_ category: String) -> String {
        switch category.lowercased() {
        case "breakfast": return "sunrise"
        case "drinks": return "cup.and.saucer"
        case "meals": return "fork.knife"
        case "snacks": return "carrot"
        case "desserts": return "birthday.cake"
        default: return "tag"
        }
    }
}

/// Today's food charges on the card with no meal logged (#2421, public.app_charge_meals over
/// food.charge_meal_candidates): a place with a learned usual order offers it as one tap (untick what you didn't get),
/// any other place opens the search with its name; "Not food" hides the charge for the day (a gift card, a grocery run).
struct ChargeMealsSection: View {
    @EnvironmentObject var store: Store
    @Binding var search: String
    @State private var charges: [ChargeMeal] = []
    @State private var skipped: [String: Set<String>] = [:]   // payee -> usual items unticked
    @State private var busy: String?
    @State private var message: String?
    @State private var loadError: String?

    struct ChargeMeal: Decodable, Identifiable {
        let payee: String
        let amount: Double
        let is_pending: Bool?
        let usual: [Usual]?
        var id: String { payee }
    }

    struct Usual: Decodable {
        let item: String
        let title: String?
        let kcal: Double?
        let servings: Double?
        let serving: String?
    }

    var body: some View {
        Group {
            // #4614: a failed load and the last log's confirmation show even with no charge left
            if !charges.isEmpty || message != nil || loadError != nil {
                Section {
                    ForEach(charges) { c in chargeRows(c) }
                    if let loadError { Text(loadError).font(.caption).foregroundStyle(.secondary) }
                } header: {
                    Text("On the card, not logged")
                } footer: {
                    if let message { Text(message) }
                }
            }
        }
        .task { await load() }
    }

    @ViewBuilder private func chargeRows(_ c: ChargeMeal) -> some View {
        let usual = c.usual ?? []
        VStack(alignment: .leading, spacing: 2) {
            Text("\(c.payee) $\(String(format: "%.2f", c.amount))")
            Text(usual.isEmpty ? "No usual order learned yet" : "Your usual here:" + (c.is_pending == true ? " (charge pending)" : ""))
                .font(.caption).foregroundStyle(.secondary)
        }
        ForEach(usual, id: \.item) { u in
            Button { toggle(c.payee, u.item) } label: {
                HStack {
                    Image(systemName: picked(c.payee, u.item) ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(picked(c.payee, u.item) ? Color.accentColor : Color.secondary)
                    Text(label(u)).foregroundStyle(Color.primary)
                    Spacer()
                    if let k = u.kcal { Text("\(Int(k.rounded())) kcal").font(.caption).monospacedDigit().foregroundStyle(.secondary) }
                }
            }
        }
        HStack {
            if !usual.isEmpty {
                let chosen = usual.filter { picked(c.payee, $0.item) }
                let kcal = chosen.reduce(0) { $0 + ($1.kcal ?? 0) }
                Button("Log \(chosen.count == usual.count ? "usual" : "\(chosen.count)") (~\(Int(kcal.rounded())) kcal)") {
                    Task { await log(c, chosen.count == usual.count ? nil : chosen.map(\.item)) }
                }
                .buttonStyle(.borderedProminent)
                .disabled(chosen.isEmpty || busy != nil)
            }
            Button(usual.isEmpty ? "Find a meal" : "Other") { search = c.payee }
                .buttonStyle(.bordered)
            Spacer()
            Button("Not food") { Task { await dismissCharge(c) } }
                .buttonStyle(.borderless).foregroundStyle(.secondary)
                .disabled(busy != nil)
        }
        .font(.subheadline)
    }

    private func label(_ u: Usual) -> String {
        let name = u.title ?? u.item
        guard let n = u.servings else { return name }
        return "\(name) x\(Fmt.amount(n))" + (u.serving.map { " \($0)" } ?? "")
    }

    private func picked(_ payee: String, _ item: String) -> Bool { !(skipped[payee]?.contains(item) ?? false) }

    private func toggle(_ payee: String, _ item: String) {
        var s = skipped[payee] ?? []
        if s.contains(item) { s.remove(item) } else { s.insert(item) }
        skipped[payee] = s
    }

    private func load() async {
        guard store.creds.isComplete else { return }
        do {
            let d = try await API(creds: store.creds).rpc("app_charge_meals")
            charges = try JSONDecoder().decode([ChargeMeal].self, from: d)
            loadError = nil
        } catch {
            if Task.isCancelled { return }
            loadError = "Couldn't load today's card charges: " + APIError.describe(error)
        }
    }

    private func log(_ c: ChargeMeal, _ items: [String]?) async {
        busy = c.payee
        defer { busy = nil }
        var args: [String: Any] = ["p_payee": c.payee]
        if let items { args["p_items"] = items }
        do {
            let d = try await API(creds: store.creds).rpc("app_log_charge_meal", json: args)
            let j = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any]
            let kcal = (j?["kcal"] as? NSNumber)?.intValue
            message = "Logged from \(c.payee)" + (kcal.map { " (\($0) kcal)" } ?? "") + "."
            await store.loadFoodDay()
            await load()
        } catch { message = "Couldn't log: " + APIError.describe(error) }
    }

    private func dismissCharge(_ c: ChargeMeal) async {
        busy = c.payee
        defer { busy = nil }
        do {
            _ = try await API(creds: store.creds).rpc("app_dismiss_charge_meal", json: ["p_payee": c.payee])
            message = nil
            await load()
        } catch { message = "Couldn't hide it: " + APIError.describe(error) }
    }
}

struct RecipeSheet: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    let name: String
    var startServings = 1.0
    @State private var activeName = ""
    @State private var servings = 1.0
    @State private var curves: TodayCurves?   // tonight's bedtime + caffeine cutoff for the evening guard (#1759)

    private var currentName: String { activeName.isEmpty ? name : activeName }

    var body: some View { sheetBody.undoToast() }   // a recipe deleted in here: its Undo over this sheet

    @ViewBuilder private var sheetBody: some View {
        let recipe = store.recipes.recipes[currentName]
        OwnStack {
            Form {
                Section(recipe?.prompt ?? "How many?") {
                    Stepper(value: $servings, in: 1...20, step: 1) {
                        Text(Fmt.amount(servings) + (servings == 1 ? " serving" : " servings"))
                            .font(.title3.monospacedDigit())
                    }
                }
                caffeineGuardSection
                Section { preview }
                if let h = recipe?.health_score { FoodHealthSection(health: h, servings: servings) }
                Section("Logs") {
                    ForEach(Array((recipe?.items ?? []).enumerated()), id: \.offset) { _, it in
                        line(it)
                    }
                    NavigationLink("Edit recipe") { RecipeEditView(name: currentName) }
                }
                Section { TimeBar() }
            }
            .navigationTitle(currentName)
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                // #1758: only the first appear; popping back from Edit recipe must keep a caffeine swap and servings
                guard activeName.isEmpty else { return }
                activeName = name
                servings = startServings
            }
            .task {
                guard curves == nil, store.recipeCaffeineMg(name, servings: 1) > 0,
                      let d = try? await API(creds: store.creds).rpc("app_today_curves"),
                      let j = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { return }
                curves = TodayCurves(j)
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Log") {
                        let url = store.logRecipe(currentName, servings: servings)
                        dismiss()
                        if let url { openURL(url) }
                    }
                }
            }
        }
    }

    /// #1720: Non-blocking evening caffeine cutoff warning + 1-tap caffeine-free swap when logging >= 15 mg after 3:30 PM.
    @ViewBuilder
    private var caffeineGuardSection: some View {
        let mg = store.recipeCaffeineMg(currentName, servings: servings)
        let at = store.backdate ?? Date()
        if mg >= 15, EveningCaffeine.isEvening(at) {
            // #1759: the caffeine card's rule: tonight's bed + cutoff + half-life when loaded, 11:30 PM / 50 mg / 5 h before
            let caff = curves?.meds.first { $0.key == "caffeine" }
            let halfLife = caff.flatMap { $0.halfLife > 0 ? $0.halfLife : nil } ?? 5
            let cutoff = caff?.threshold ?? 50
            let bed = store.backdate == nil ? curves?.bed : nil
            let remAtBed = EveningCaffeine.left(mg, hours: EveningCaffeine.hoursToBed(from: at, bed: bed), halfLife: halfLife)
            let bedText = bed.map { $0.formatted(date: .omitted, time: .shortened) } ?? "11:30 PM"
            let swap = store.caffeineFreeSwap(for: currentName)
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Label("Evening caffeine: +\(Int(mg.rounded())) mg", systemImage: "moon.zzz.fill")
                        .font(.subheadline.bold())
                        .foregroundStyle(.orange)
                    Text("Leaves ~\(Int(remAtBed.rounded())) mg active at ~\(bedText) (\(Fmt.num(halfLife)) h half-life; your sleep cutoff is \(Int(cutoff)) mg at bed).")
                        .font(.caption).foregroundStyle(.secondary)
                    if let swap {
                        Button {
                            activeName = swap
                            servings = 1
                        } label: {
                            Label("Swap to \(swap) (0 mg)", systemImage: "arrow.triangle.2.circlepath")
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.green)
                        .controlSize(.small)
                    } else if currentName.lowercased().contains("coke") {
                        Text("Tip: swap for Caffeine-Free Coke Zero or sparkling water (0 mg).")
                            .font(.caption).foregroundStyle(.green)
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }

    /// Today's calories with this log against the goal, before logging it.
    @ViewBuilder
    private var preview: some View {
        let add = store.recipeEnergy(currentName, servings: servings)
        let now = (store.foodDay?.totals["energy"] ?? 0) + store.pendingFoodEnergy
        let after = now + add
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("+\(Int(add.rounded())) kcal").font(.headline.monospacedDigit())
                Spacer()
                if let goal = store.foodDay?.goal("energy") {
                    Text("\(Int(now.rounded())) → \(Int(after.rounded())) / \(Int(goal))").monospacedDigit().foregroundStyle(.secondary)
                } else {
                    Text("\(Int(now.rounded())) → \(Int(after.rounded())) kcal").monospacedDigit().foregroundStyle(.secondary)
                }
            }
            if let goal = store.foodDay?.goal("energy"), goal > 0 {
                ZStack(alignment: .leading) {
                    ProgressView(value: min(after / goal, 1)).tint(after > goal ? Color.orange : Color.accentColor.opacity(0.45))
                    ProgressView(value: min(now / goal, 1)).tint(Color.accentColor)
                }
                Text(after <= goal ? "\(Int((goal - after).rounded())) kcal left after this"
                                   : "\(Int((after - goal).rounded())) kcal over after this")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func line(_ it: RecipeItem) -> some View {
        switch it.kind {
        case "food":
            HStack {
                Text(it.name ?? "")
                Spacer()
                Text("\(Fmt.amount((it.count ?? 1) * servings)) × \(it.serving ?? "")").foregroundStyle(.secondary)
            }
        case "water":
            HStack { Text("Water"); Spacer(); Text("\(Fmt.amount((it.fl_oz ?? 0) * servings)) fl oz").foregroundStyle(.secondary) }
        default:
            HStack {
                Text(it.prefix ?? "")
                Spacer()
                Text("\(Fmt.amount((it.value ?? 0) * servings)) \(it.unit ?? "")").foregroundStyle(.secondary)
            }
        }
    }
}
