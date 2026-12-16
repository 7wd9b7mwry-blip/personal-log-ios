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
