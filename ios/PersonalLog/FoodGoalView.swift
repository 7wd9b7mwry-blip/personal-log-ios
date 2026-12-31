import SwiftUI

/// The food goal (gain / lose / maintain, lb per week, goal weight) and how the last 28 days paced against it
/// (#591 part 2: app_food_goal / app_food_goal_set). Shown on Today's food page; edited in a sheet.
struct FoodGoal: Codable {
    struct Goal: Codable {
        var kind: String?
        var rate_lb_per_week: Double?
        var weight_lb: Double?
        var since: String?
    }
    struct Pace: Codable {
        var as_of: String?
        var weight_lb: Double?
        var trend_days: Int?
        var rate_28d_lb_wk: Double?
        var rate_gap_lb_wk: Double?
        var logged_days_28d: Int?
        var days_over_target_28d: Int?
        var over_target_28d_kcal: Double?
        var over_target_7d_kcal: Double?
        var weeks_to_goal_at_pace: Double?
        var weeks_to_goal_at_goal_rate: Double?
    }
    var goal: Goal?
    var pace: Pace?
    @LossyOptional var bulk_partitioning: BulkPartitioning? = nil
    @LossyOptional var food_levers: FoodLevers? = nil
    var last_edit: String?

    /// "Gain 0.5 lb a week to 180 lb" / "Maintain".
    var title: String {
        guard let g = goal, let kind = g.kind else { return "No goal set" }
        if kind == "maintain" { return "Maintain weight" }
        var s = kind == "gain" ? "Gain" : "Lose"
        if let r = g.rate_lb_per_week, r > 0 { s += " \(Fmt.amount(r)) lb a week" }
        if let w = g.weight_lb { s += " to \(Fmt.amount(w)) lb" }
        return s
    }

    /// The pace against the goal in words, numbers only (direct tone): what the scale did, the intake gap, the ETA.
    var paceText: String? {
        guard let p = pace, let rate = p.rate_28d_lb_wk, let kind = goal?.kind else { return nil }
        let days = p.trend_days ?? 28
        let moved = rate >= 0 ? "Gaining" : "Losing"
        var s = "\(moved) \(Fmt.amount(abs(rate))) lb a week over the last \(days) days"
        if kind != "maintain", let r = goal?.rate_lb_per_week, r > 0 {
            s += " against the \(Fmt.amount(r)) goal"
        }
        s += "."
        if let over = p.over_target_28d_kcal, let logged = p.logged_days_28d, logged > 0 {
            let dir = over >= 0 ? "over" : "under"
            s += " Intake \(Int(abs(over))) kcal a day \(dir) target across \(logged) logged days"
            if let d = p.days_over_target_28d { s += " (\(d) days over)" }
            if let w = p.over_target_7d_kcal { s += ", last 7 days \(Int(abs(w))) \(w >= 0 ? "over" : "under")" }
            s += "."
        }
        if kind != "maintain", let w = goal?.weight_lb, let now = p.weight_lb {
            s += " \(Fmt.amount(now)) lb now"
            if let eta = p.weeks_to_goal_at_pace {
                s += ", \(Fmt.amount(w)) lb in about \(Int(eta.rounded())) weeks at this pace"
                if let g = p.weeks_to_goal_at_goal_rate { s += " (\(Int(g.rounded())) at the goal rate)" }
            } else if p.weeks_to_goal_at_goal_rate != nil {
                s += ", moving away from \(Fmt.amount(w)) lb"
            }
            s += "."
        }
        return s
    }
}

/// Loads and saves the goal through the two RPCs; one shared copy so the page and the sheet agree.
@MainActor final class FoodGoalModel: ObservableObject {
    static let shared = FoodGoalModel()
    @Published var goal: FoodGoal?
    @Published var error: String?
    private var loadedAt: Date?

    func load(force: Bool = false) async {
        if !force, let t = loadedAt, Date().timeIntervalSince(t) < 600 { return }
        guard Store.shared.creds.isComplete else { return }
        do {
            let data = try await API(creds: Store.shared.creds).rpc("app_food_goal")
            goal = try JSONDecoder().decode(FoodGoal.self, from: data)
            loadedAt = Date()
            error = nil
        } catch {
            self.error = APIError.describe(error)
        }
    }

    /// Saves the changed keys; nil on success, otherwise the error in words.
    func save(_ patch: [String: Any]) async -> String? {
        do {
            let data = try await API(creds: Store.shared.creds).rpc("app_food_goal_set", json: ["p_goal": patch])
            goal = try JSONDecoder().decode(FoodGoal.self, from: data)
            loadedAt = Date()
            await Store.shared.loadFoodDay()   // the suggested target moves with the goal
            return nil
        } catch {
            return APIError.describe(error)
        }
    }
}

/// The Goal section on Today's food page: the pace sentence, then the goal row that opens the edit sheet.
struct FoodGoalSection: View {
    @ObservedObject private var model = FoodGoalModel.shared
    @State private var editing = false

    var body: some View {
        Section {
            Button { editing = true } label: {
                LabeledContent {
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                } label: {
                    Label(model.goal?.title ?? (model.error == nil ? "Goal" : "Goal (couldn't load)"), systemImage: "scalemass")
                        .foregroundStyle(Color.primary)
                }
            }
            if let bp = model.goal?.bulk_partitioning {
                NavigationLink { BulkPartitioningView(bp: bp) } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Label("Bulk partitioning", systemImage: "figure.strengthtraining.traditional")
                        Text(bp.rowSubtitle).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
            }
            if let fl = model.goal?.food_levers {
                NavigationLink { FoodLeversView(levers: fl) } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Label("Biomarker swaps & food spend", systemImage: "heart.text.square")
                        Text(fl.rowSubtitle).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
            }
        } header: {
            Text("Goal")
        } footer: {
            if let t = model.goal?.paceText {
                Text(t)
            } else if let e = model.error {
                Text(e)
            }
        }
        .task { await model.load() }
        .sheet(isPresented: $editing) { FoodGoalEditView() }
    }
}

/// Edit the goal: kind as a menu row, rate and goal weight as numbers. Saved through app_food_goal_set (audited).
struct FoodGoalEditView: View {
    @ObservedObject private var model = FoodGoalModel.shared
    @Environment(\.dismiss) private var dismiss
    @State private var kind = "gain"
    @State private var rate = ""
    @State private var weight = ""
    @State private var error: String?
    @State private var saving = false

    var body: some View {
        OwnStack {
            Form {
                Section {
                    PickerRow(label: "Direction", selection: $kind,
                              options: [("gain", "Gain"), ("lose", "Lose"), ("maintain", "Maintain")])
                    if kind != "maintain" {
                        HStack {
                            Text("Rate")
                            Spacer()
                            TextField("0.5", text: $rate).keyboardType(.decimalPad).multilineTextAlignment(.trailing).frame(width: 90)
                            Text("lb a week").foregroundStyle(.secondary)
                        }
                        HStack {
                            Text("Goal weight")
                            Spacer()
                            TextField("180", text: $weight).keyboardType(.decimalPad).multilineTextAlignment(.trailing).frame(width: 90)
                            Text("lb").foregroundStyle(.secondary)
                        }
                    }
                } footer: {
                    Text("Rate 0 to 2 lb a week. The suggested daily calories follow the goal; changing the direction restarts the goal's start date.")
                }
                if let error { Text(error).foregroundStyle(.red) }
            }
            .navigationTitle("Goal")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(saving ? "Saving…" : "Save") {
                        Task {
                            saving = true
                            defer { saving = false }
                            var p: [String: Any] = ["kind": kind]
                            if kind != "maintain" {
                                guard let r = Double(rate.trimmingCharacters(in: .whitespaces)), (0...2).contains(r) else {
                                    error = "Rate must be a number from 0 to 2 lb a week."; return
                                }
                                p["rate_lb_per_week"] = r
                                if let w = Double(weight.trimmingCharacters(in: .whitespaces)) {
                                    guard (80...400).contains(w) else { error = "Goal weight must be 80 to 400 lb."; return }
                                    p["weight_lb"] = w
                                } else if weight.trimmingCharacters(in: .whitespaces).isEmpty {
                                    p["weight_lb"] = NSNull()   // #1846: an emptied field removes the goal weight
                                }
                            }
                            if let e = await model.save(p) { error = e } else { dismiss() }
                        }
                    }.disabled(saving)
                }
            }
            .onAppear {
                let g = model.goal?.goal
                kind = g?.kind ?? "gain"
                if let r = g?.rate_lb_per_week { rate = Fmt.amount(r) }
                if let w = g?.weight_lb { weight = Fmt.amount(w) }
            }
        }
    }
}

// MARK: - Bulk partitioning scorecard (#1587, embedded in app_food_goal)

struct BulkPartitioning: Codable, Hashable {
    struct Window: Codable, Hashable {
        var days: Int?
        var window_days: Int?
        var delta_weight_kg: Double?
        var delta_muscle_kg: Double?
        var delta_fat_kg: Double?
        var lean_share_pct: Double?
        var lean_share_se_pct: Double?
        var lean_share_precise: Bool?
        var bf_pct_start: Double?
        var bf_pct_end: Double?
        var bf_pct_per_month_pp: Double?
        var target_lean_share_pct: Double?
        var weight_snr: Double?
    }
    struct Partitioning: Codable, Hashable {
        var d30: Window?
        var d60: Window?
    }
    struct Surplus: Codable, Hashable {
        var surplus_source: String?
        var actual_30d_kcal: Double?
        var target_surplus_kcal: Double?
        var actual_vs_target_kcal: Double?
        var tdee_surplus_30d_kcal: Double?
        var intake_30d_kcal: Double?
        var expenditure_30d_kcal: Double?
        var weight_rate_28d_lb_wk: Double?
        var goal_rate_lb_wk: Double?
    }
    struct Protein: Codable, Hashable {
        var avg_g_30d: Double?
        var g_per_kg_30d: Double?
        var target_g_day: Double?
        var target_g_per_kg: Double?
        var gap_g_day: Double?
    }
    struct MuscleGroup: Codable, Hashable {
        var group: String?
        var weekly_sets_14d: Double?
        var weekly_sets_baseline: Double?
        var pct_vs_baseline: Double?
        var lagging: Bool?
    }
    struct Stimulus: Codable, Hashable {
        var groups_at_target: Int?
        var groups_total: Int?
        var target_weekly_sets: Double?
        var volume_ratio: Double?
        var sets_ratio: Double?
        var groups: [MuscleGroup]?
    }
    struct Coupling: Codable, Hashable {
        var lab: String?
        var why: String?
        var damped: Bool?
        var plain_surplus_kcal: Double?
        var coupled_surplus_kcal: Double?
        var delta_kcal: Double?
    }

    var as_of: String?
    var status: String?
    var summary: String?
    var actions: [String]?
    var partitioning: Partitioning?
    var surplus: Surplus?
    var protein: Protein?
    var stimulus: Stimulus?
    var coupling: Coupling?

    var rowSubtitle: String {
        var parts: [String] = []
        if let d60 = partitioning?.d60, let lean = d60.lean_share_pct {
            if let se = d60.lean_share_se_pct {
                parts.append(String(format: "60d %.0f%% ±%.0f pp lean", lean, se))
            } else {
                parts.append(String(format: "60d %.0f%% lean", lean))
            }
        }
        if let s = surplus?.actual_30d_kcal {
            parts.append(String(format: "surplus %+.0f kcal/d", s))
        }
        if let p = protein?.g_per_kg_30d {
            parts.append(String(format: "protein %.2f g/kg", p))
        }
        return parts.isEmpty ? (summary ?? "Lean vs fat gain and training stimulus") : parts.joined(separator: " · ")
    }
}

struct BulkPartitioningView: View {
    let bp: BulkPartitioning

    var body: some View {
        List {
            if let s = bp.summary, !s.isEmpty {
                Section("Summary") {
                    Text(s).font(.callout)
                    if let actions = bp.actions, !actions.isEmpty {
                        ForEach(actions, id: \.self) { a in
                            Label(a, systemImage: "arrow.right.circle").font(.caption)
                        }
                    }
                }
            }
            if let p = bp.partitioning {
                Section {
                    if let d60 = p.d60 { windowRow("60-day trend", d60) }
                    if let d30 = p.d30 { windowRow("30-day trend", d30) }
                } header: {
                    Text("BodyScan lean vs fat gain")
                } footer: {
                    Text("Standardized OLS trends from BodyScan weigh-ins. Windows with SE > 15 pp are marked noisy.")
                }
            }
            if let s = bp.surplus {
                Section("Surplus & protein") {
                    if let a = s.actual_30d_kcal, let t = s.target_surplus_kcal {
                        LabeledContent("Trend-weight surplus",
                                       value: String(format: "%+.0f vs %+.0f kcal/d", a, t))
                    }
                    if let gap = s.actual_vs_target_kcal {
                        LabeledContent("Gap vs goal pace", value: String(format: "%+.0f kcal/d", gap))
                    }
                    if let tdee = s.tdee_surplus_30d_kcal {
                        LabeledContent("TDEE diagnostic surplus", value: String(format: "%+.0f kcal/d", tdee))
                    }
                    if let pr = bp.protein, let avg = pr.avg_g_30d, let gkg = pr.g_per_kg_30d {
                        let target = pr.target_g_day.map { String(format: " / %.0f g", $0) } ?? ""
                        LabeledContent("Protein (30d)", value: String(format: "%.0f g%@ (%.2f g/kg)", avg, target, gkg))
                    }
                }
            }
            if let st = bp.stimulus {
                Section {
                    if let hit = st.groups_at_target, let tot = st.groups_total {
                        let tgt = Int((st.target_weekly_sets ?? 8).rounded())
                        LabeledContent("Groups ≥ \(tgt) sets/wk (14d)", value: "\(hit) / \(tot)")
                    }
                    if let vr = st.volume_ratio {
                        LabeledContent("14d lifting volume vs baseline", value: "\(Int((vr * 100).rounded()))%")
                    }
                    ForEach(st.groups ?? [], id: \.self) { g in
                        HStack {
                            Text((g.group ?? "").capitalized).font(.callout)
                            if g.lagging == true { Pill(text: "low", kind: .warn) }
                            Spacer()
                            if let s14 = g.weekly_sets_14d, let base = g.weekly_sets_baseline {
                                Text(String(format: "%.1f / %.1f sets", s14, base))
                                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            }
                        }
                    }
                } header: {
                    Text("Training stimulus")
                }
            }
            if let c = bp.coupling {
                Section("Stimulus-coupled surplus (Lab)") {
                    LabeledContent("Lab status", value: (c.lab ?? "off").uppercased())
                    if let why = c.why, !why.isEmpty {
                        Text(why).font(.caption).foregroundStyle(.secondary)
                    }
                    if let plain = c.plain_surplus_kcal, let coupled = c.coupled_surplus_kcal {
                        LabeledContent("Plain vs coupled", value: String(format: "%+.0f → %+.0f kcal/d", plain, coupled))
                    }
                }
            }
        }
        .navigationTitle("Bulk partitioning")
        .navigationBarTitleDisplayMode(.inline)
        .trackScreen("Bulk partitioning")
    }

    private func windowRow(_ title: String, _ w: BulkPartitioning.Window) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(title).font(.callout.weight(.medium))
                if w.lean_share_precise == false {
                    Pill(text: "noisy", kind: .warn)
                } else if let lean = w.lean_share_pct, let tgt = w.target_lean_share_pct {
                    Pill(text: lean >= tgt ? "on target" : "below target", kind: lean >= tgt ? .good : .warn)
                }
                Spacer()
                if let lean = w.lean_share_pct {
                    let se = w.lean_share_se_pct.map { String(format: " ±%.0f pp", $0) } ?? ""
                    Text(String(format: "%.0f%%%@ lean", lean, se)).font(.callout.monospacedDigit())
                }
            }
            if let dm = w.delta_muscle_kg, let df = w.delta_fat_kg, let dw = w.delta_weight_kg {
                Text(String(format: "%+.2f kg muscle · %+.2f kg fat · %+.2f kg total (%d weigh-ins)",
                            dm, df, dw, w.days ?? 0))
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            if let s = w.bf_pct_start, let e = w.bf_pct_end {
                Text(String(format: "Body fat %.1f%% → %.1f%%", s, e))
                    .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }
}

// MARK: - Food biomarker levers & food economics (#1586 + #1719, embedded in app_food_goal)

struct FoodLevers: Codable, Hashable {
    struct BPAwake: Codable, Hashable {
        var mean_30d: Double?
        var days: Int?
        var days_ge_130: Int?
        var days_ge_140: Int?
    }
    struct NonHDL: Codable, Hashable {
        var value: Double?
        var unit: String?
        var flag: String?
        var date: String?
    }
    struct Biomarkers: Codable, Hashable {
        var bp_awake: BPAwake?
        var non_hdl: NonHDL?
    }
    struct Nutrient: Codable, Hashable {
        var label: String?
        var unit: String?
        var mean_30d: Double?
        var target: Double?
        var direction: String?
        var out_of_target: Bool?
    }
    struct Swap: Codable, Hashable {
        var from: String?
        var to: String?
        var swap_scale: Double?
        var delta_na_mg_d: Double?
        var delta_k_mg_d: Double?
        var delta_sf_g_d: Double?
        var delta_kcal_d: Double?
        var delta_protein_g_d: Double?
        var delta_usd_mo: Double?
    }
    struct Top3Sim: Codable, Hashable {
        var swaps: [Swap]?
        var delta_na_mg_d: Double?
        var delta_k_mg_d: Double?
        var delta_na_k: Double?
        var delta_kcal_d: Double?
        var delta_protein_g_d: Double?
        var delta_usd_mo: Double?
        var projected_sodium_mg_d: Double?
        var projected_potassium_mg_d: Double?
        var projected_na_k_ratio: Double?
        var projected_sat_fat_g_d: Double?
    }
    struct Merchant: Codable, Hashable {
        var payee: String?
        var category: String?
        var orders_90d: Int?
        var avg_order_usd: Double?
        var total_usd_90d: Double?
    }
    struct Spend90d: Codable, Hashable {
        var dining_out_usd: Double?
        var dining_out_usd_mo: Double?
        var fast_food_usd: Double?
        var restaurant_usd: Double?
        var groceries_usd: Double?
        var groceries_usd_mo: Double?
        var dining_to_grocery_ratio: Double?
        var top_merchants: [Merchant]?
    }
    struct DayBucket: Codable, Hashable {
        var days: Int?
        var sodium_mg_d: Double?
        var potassium_mg_d: Double?
        var na_k_ratio: Double?
        var fiber_g_d: Double?
        var avg_spend_d: Double?
    }
    struct EatOutDelta: Codable, Hashable {
        var delta_sodium_mg_d: Double?
        var delta_potassium_mg_d: Double?
        var delta_na_k: Double?
        var delta_fiber_g_d: Double?
        var delta_protein_g_d: Double?
    }
    struct EatOutTax: Codable, Hashable {
        var home_days: DayBucket?
        var eat_out_days: DayBucket?
        var dominos_days: DayBucket?
        var eat_out_vs_home: EatOutDelta?
    }
    struct HomeStaple: Codable, Hashable {
        var title: String?
        var kcal: Double?
        var protein_g: Double?
        var sodium_mg: Double?
        var potassium_mg: Double?
        var usd_per_serving: Double?
        var usd_per_100g_protein: Double?
    }
    struct Economics: Codable, Hashable {
        var spend_90d: Spend90d?
        var eat_out_tax: EatOutTax?
        var best_home_staples: [HomeStaple]?
    }

    var summary: String?
    var logged_days_30d: Int?
    var covered_days_30d: Int?
    var top5_sodium_share_pct: Double?
    var biomarkers: Biomarkers?
    var nutrients: [String: Nutrient]?
    var top3_simulation: Top3Sim?
    var economics: Economics?

    var rowSubtitle: String {
        var parts: [String] = []
        if let nak = nutrients?["na_k_ratio"]?.mean_30d {
            parts.append(String(format: "Na:K %.2f", nak))
        }
        if let sp = economics?.spend_90d, let mo = sp.dining_out_usd_mo {
            let ratio = sp.dining_to_grocery_ratio.map { String(format: " (%.1fx groceries)", $0) } ?? ""
            parts.append(String(format: "Dining out $%.0f/mo%@", mo, ratio))
        }
        if let save = top3_simulation?.delta_usd_mo, save < -1 {
            parts.append(String(format: "top swaps -$%.0f/mo", abs(save)))
        }
        return parts.isEmpty ? (summary ?? "Sodium, potassium, and dining-out spend") : parts.joined(separator: " · ")
    }
}

struct FoodLeversView: View {
    let levers: FoodLevers

    private let nutrientOrder = ["sodium", "potassium", "na_k_ratio", "saturatedFat", "fiber"]

    var body: some View {
        List {
            if let s = levers.summary, !s.isEmpty {
                Section("Overview") {
                    Text(s).font(.callout)
                    if let bp = levers.biomarkers?.bp_awake, let m = bp.mean_30d {
                        LabeledContent("Awake systolic BP (30d)",
                                       value: String(format: "%.1f mmHg (%d/%d ≥ 140)",
                                                     m, bp.days_ge_140 ?? 0, bp.days ?? 30))
                    }
                    if let nh = levers.biomarkers?.non_hdl, let v = nh.value {
                        LabeledContent("Non-HDL cholesterol",
                                       value: String(format: "%.0f %@%@", v, nh.unit ?? "mg/dL",
                                                     nh.flag.map { " (\($0))" } ?? ""))
                    }
                }
            }
            if let nuts = levers.nutrients, !nuts.isEmpty {
                Section {
                    ForEach(nutrientOrder, id: \.self) { k in
                        if let n = nuts[k] { nutrientRow(k, n) }
                    }
                } header: {
                    Text("30-day intake vs targets")
                } footer: {
                    if let cov = levers.covered_days_30d, let tot = levers.logged_days_30d {
                        Text("Computed across \(cov) of \(tot) logged days with ≥ 80% Na & K calorie coverage.")
                    }
                }
            }
            if let sim = levers.top3_simulation, let swaps = sim.swaps, !swaps.isEmpty {
                Section {
                    ForEach(Array(swaps.enumerated()), id: \.offset) { _, sw in
                        VStack(alignment: .leading, spacing: 4) {
                            Text("\(sw.from ?? "") → \(sw.to ?? "")").font(.callout.weight(.medium))
                            Text(swapImpactLine(sw)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 2)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Combined top-\(swaps.count) impact").font(.caption.weight(.semibold))
                        Text(combinedSwapLine(sim)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                } header: {
                    Text("Calorie-matched swaps")
                } footer: {
                    Text("Scaled to keep daily calories flat while cutting sodium and dining-out cost.")
                }
            }
            if let econ = levers.economics {
                if let sp = econ.spend_90d {
                    Section("Food spend (90 days)") {
                        if let d = sp.dining_out_usd, let dMo = sp.dining_out_usd_mo {
                            LabeledContent("Dining out", value: String(format: "$%.0f ($%.0f/mo)", d, dMo))
                        }
                        if let g = sp.groceries_usd, let gMo = sp.groceries_usd_mo {
                            LabeledContent("Groceries", value: String(format: "$%.0f ($%.0f/mo)", g, gMo))
                        }
                        if let r = sp.dining_to_grocery_ratio {
                            LabeledContent("Dining : grocery ratio", value: String(format: "%.2fx", r))
                        }
                        if let tax = econ.eat_out_tax?.eat_out_vs_home {
                            Text(eatOutTaxLine(tax)).font(.caption).foregroundStyle(.secondary)
                        }
                        ForEach(Array((sp.top_merchants ?? []).prefix(5).enumerated()), id: \.offset) { _, m in
                            LabeledContent(m.payee ?? "",
                                           value: String(format: "$%.0f (%d× · $%.0f avg)",
                                                         m.total_usd_90d ?? 0, m.orders_90d ?? 0, m.avg_order_usd ?? 0))
                                .font(.caption)
                        }
                    }
                }
                if let staples = econ.best_home_staples, !staples.isEmpty {
                    Section("Best-value home protein staples") {
                        ForEach(Array(staples.enumerated()), id: \.offset) { _, st in
                            VStack(alignment: .leading, spacing: 2) {
                                HStack {
                                    Text(st.title ?? "").font(.callout)
                                    Spacer()
                                    if let p100 = st.usd_per_100g_protein {
                                        Text(String(format: "$%.2f / 100g P", p100))
                                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                    }
                                }
                                Text(String(format: "%.0f kcal · %.0fg P · %.0f mg Na · $%.2f/srv",
                                            st.kcal ?? 0, st.protein_g ?? 0, st.sodium_mg ?? 0, st.usd_per_serving ?? 0))
                                    .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("Food levers & spend")
        .navigationBarTitleDisplayMode(.inline)
        .trackScreen("Food levers")
    }

    private func nutrientRow(_ key: String, _ n: FoodLevers.Nutrient) -> some View {
        let isRatio = key == "na_k_ratio"
        let meanTxt = n.mean_30d.map { isRatio ? String(format: "%.2f", $0) : String(format: "%.0f", $0) } ?? "–"
        let tgtTxt = n.target.map { isRatio ? String(format: "%.1f", $0) : String(format: "%.0f", $0) } ?? ""
        let sign = n.direction == "lower" ? "≤ " : "≥ "
        let unit = isRatio ? "" : " " + (n.unit ?? "")
        return HStack {
            Text(n.label ?? key).font(.callout)
            Spacer()
            Text("\(meanTxt)\(unit)")
                .font(.callout.monospacedDigit())
                .foregroundStyle(n.out_of_target == true ? .orange : .green)
            if !tgtTxt.isEmpty {
                Text("(\(sign)\(tgtTxt))").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
        }
    }

    private func swapImpactLine(_ sw: FoodLevers.Swap) -> String {
        var bits: [String] = []
        if let na = sw.delta_na_mg_d { bits.append(String(format: "%+.0f mg/d Na", na)) }
        if let k = sw.delta_k_mg_d, abs(k) >= 1 { bits.append(String(format: "%+.0f mg/d K", k)) }
        if let sf = sw.delta_sf_g_d, abs(sf) >= 0.5 { bits.append(String(format: "%+.1f g/d sat fat", sf)) }
        if let usd = sw.delta_usd_mo, abs(usd) >= 0.5 {
            bits.append(usd < 0 ? String(format: "-$%.0f/mo", abs(usd)) : String(format: "+$%.0f/mo", usd))
        }
        return bits.joined(separator: " · ")
    }

    private func combinedSwapLine(_ sim: FoodLevers.Top3Sim) -> String {
        var bits: [String] = []
        if let na = sim.delta_na_mg_d { bits.append(String(format: "%+.0f mg/d Na", na)) }
        if let k = sim.delta_k_mg_d { bits.append(String(format: "%+.0f mg/d K", k)) }
        if let nak = sim.projected_na_k_ratio { bits.append(String(format: "Na:K → %.2f", nak)) }
        if let usd = sim.delta_usd_mo {
            bits.append(usd < 0 ? String(format: "-$%.0f/mo", abs(usd)) : String(format: "+$%.0f/mo", usd))
        }
        return bits.joined(separator: " · ")
    }

    private func eatOutTaxLine(_ t: FoodLevers.EatOutDelta) -> String {
        var bits: [String] = []
        if let na = t.delta_sodium_mg_d { bits.append(String(format: "%+.0f mg/d Na", na)) }
        if let k = t.delta_potassium_mg_d { bits.append(String(format: "%+.0f mg/d K", k)) }
        if let nak = t.delta_na_k { bits.append(String(format: "%+.2f Na:K", nak)) }
        if let f = t.delta_fiber_g_d { bits.append(String(format: "%+.1f g/d fiber", f)) }
        return "Eat-out days vs home: " + bits.joined(separator: " · ")
    }
}
