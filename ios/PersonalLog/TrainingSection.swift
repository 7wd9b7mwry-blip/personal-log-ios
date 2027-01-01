import SwiftUI
import Charts

/// The Training screen's model half (public.app_training -> analysis.training_payload), shown under the sessions on
/// Log > Training (WorkoutsView.swift; Workouts and Training merged 2026-12-06): per-muscle load and recovery
/// (analysis.muscle_state, migration 20261216020500_muscle_load), whole-body readiness (Oura readiness, sleep HRV vs
/// their 28-day median) and the model's check against this log (analysis/muscle_load.py -> muscle_load_check).
/// One owner for the label (migration 20261216070500_training_merge): the per-muscle model; the after-a-break
/// lighter-session suggestion is a note on its muscle, never a separate "Sore" label.
/// A muscle's page as a value of the Log stack. Pushed view-based (a plain NavigationLink { MuscleDetailView }), a
/// later value link on top of it (the metric page's AI "pair" rows) misrouted (2026-12-06): the whole Training chain is
/// value-based now. WorkoutsView declares the destination (it owns the model); programmatic opens (the map card's
/// Details, a strip symbol) go through `musclePush`, which LogView sets to append to its path.
struct MuscleRoute: Hashable {
    let name: String
    var dim: String? = nil
}

struct MusclePush {
    let push: (MuscleRoute) -> Void
}

private struct MusclePushKey: EnvironmentKey {
    static let defaultValue: MusclePush? = nil
}

extension EnvironmentValues {
    var musclePush: MusclePush? {
        get { self[MusclePushKey.self] }
        set { self[MusclePushKey.self] = newValue }
    }
}

@MainActor
final class TrainingModel: ObservableObject {
    @Published var data: [String: Any] = [:]
    @Published var error: String?
    @Published var loaded = false
    /// the muscle whose detail is open (the inline card's Details, WorkoutsView navigates)
    @Published var openMuscle: String?
    /// the dimension to open the muscle's page on (a strip cell: recovery / volume / since / body / strength)
    var openDim: String?
    /// the body map's highlight: a group ('arms', from the payload's groups) and the tapped muscle in it ('triceps');
    /// the inline card under the map shows them, the grouped list below follows
    @Published var selGroup: String?
    @Published var selMuscle: String?
    /// list groups shown open (the ones with something to act on start open)
    @Published var expanded: Set<String> = []
    /// bumped to scroll the screen up to the map (a list group's map button)
    @Published var scrollTick = 0
    private var expandedSet = false

    var muscle: [String: Any] { data["muscle"] as? [String: Any] ?? [:] }
    var muscles: [[String: Any]] { muscle["muscles"] as? [[String: Any]] ?? [] }
    var range: [String: Any] { muscle["range"] as? [String: Any] ?? [:] }
    var check: [String: Any] { data["muscle_check"] as? [String: Any] ?? [:] }
    var body: [String: Any] { data["body"] as? [String: Any] ?? [:] }
    var overload: [String: Any] { data["overload"] as? [String: Any] ?? [:] }
    var withCardio: Bool { muscle["with_cardio"] as? Bool == true }
    /// finer Hevy muscles within a group (lats / upper back in 'back'), from muscle.parts
    func parts(_ group: String) -> [[String: Any]] {
        (muscle["parts"] as? [String: Any])?[group] as? [[String: Any]] ?? []
    }

    // MARK: groups and body composition (analysis.training_regions, migration 20261216200500_training_map_modes)

    /// The map's groups: [{key, name, region, muscles}] (one owner in the payload; the same list here if it's missing).
    var groups: [[String: Any]] { (data["groups"] as? [[String: Any]]).flatMap { $0.isEmpty ? nil : $0 } ?? Self.fallbackGroups }

    static let fallbackGroups: [[String: Any]] = [
        ["key": "arms", "name": "Arms", "region": "arms", "muscles": ["biceps", "triceps", "forearms"]],
        ["key": "shoulders", "name": "Shoulders", "region": "torso", "muscles": ["shoulders"]],
        ["key": "chest", "name": "Chest", "region": "torso", "muscles": ["chest"]],
        ["key": "back", "name": "Back", "region": "torso", "muscles": ["back", "traps", "lower back"]],
        ["key": "core", "name": "Core", "region": "torso", "muscles": ["abs"]],
        ["key": "legs", "name": "Legs", "region": "legs",
         "muscles": ["quads", "hamstrings", "glutes", "calves", "adductors", "abductors"]],
    ]

    func group(_ key: String) -> [String: Any]? { groups.first { ($0["key"] as? String) == key } }
    func groupMuscles(_ key: String) -> [String] { group(key)?["muscles"] as? [String] ?? [] }
    func groupName(_ key: String) -> String { group(key)?["name"] as? String ?? key.capitalized }
    func groupKey(of muscle: String) -> String? {
        groups.first { ($0["muscles"] as? [String] ?? []).contains(muscle) }?["key"] as? String
    }
    func muscleData(_ name: String) -> [String: Any]? { muscles.first { ($0["muscle"] as? String) == name } }
    /// the after-a-break note's muscles: first session back at full volume, start lighter
    func easeBack(_ name: String) -> Bool { muscleData(name)?["ease_back"] as? Bool == true }

    var bodyComp: [String: Any] { data["body_comp"] as? [String: Any] ?? [:] }
    func region(_ key: String) -> [String: Any]? { (bodyComp["regions"] as? [String: Any])?[key] as? [String: Any] }
    /// the Withings segment a muscle sits in (arms / legs / torso)
    func regionKey(ofMuscle m: String) -> String? { groupKey(of: m).flatMap { group($0)?["region"] as? String } }

    /// The Withings segment's numbers for a muscle (arms / legs / torso).
    func regionData(forMuscle m: String) -> [String: Any]? { regionKey(ofMuscle: m).flatMap { region($0) } }

    /// A muscle tapped on the map: highlight it with its group (again: clear), open its group in the list.
    func tapMuscle(_ m: String) {
        if selMuscle == m {
            selMuscle = nil
            selGroup = nil
            return
        }
        selMuscle = m
        selGroup = groupKey(of: m)
        if let g = selGroup { expanded.insert(g) }
    }

    /// A list group's header: open / close it and highlight the group on the map.
    func tapGroup(_ g: String) {
        if expanded.contains(g) { expanded.remove(g) } else { expanded.insert(g) }
        if selGroup == g && selMuscle == nil {
            selGroup = nil
        } else {
            selGroup = g
            selMuscle = nil
        }
    }

    func load(_ creds: Credentials) async {
        do {
            let d = try await API(creds: creds).rpc("app_training")
            guard let j = try JSONSerialization.jsonObject(with: d) as? [String: Any] else {
                error = "Training data came back in an unexpected shape."
                loaded = true
                return
            }
            data = j
            error = nil
            if !expandedSet {
                expanded = Set(groups.compactMap { g -> String? in
                    let key = g["key"] as? String ?? ""
                    let notable = groupMuscles(key).contains { n in
                        guard let m = muscleData(n) else { return false }
                        return (m["state"] as? String ?? "recovered") != "recovered" || easeBack(n)
                    }
                    return notable ? key : nil
                })
                expandedSet = true
            }
        } catch {
            self.error = "Couldn't load the muscle model: \(APIError.describe(error))"
        }
        loaded = true
    }
}

enum TrainingView {
    static func num(_ v: Any?) -> Double? { (v as? NSNumber)?.doubleValue }

    static func shortName(_ s: String) -> String {
        var name = s
        for gym in [" (Apartment Gym)", " (Work Gym)", " (Trainer Day)"] { name = name.replacingOccurrences(of: gym, with: "") }
        return name
    }
}

/// Muscles: one row per muscle group (label, weekly hard sets, the after-a-break note), every state has a row.
struct TrainingMuscleSection: View {
    @ObservedObject var model: TrainingModel

    var body: some View {
        Section {
            if let e = model.error {
                Text(e).font(.footnote).foregroundStyle(.red)
            } else if !model.loaded {
                HStack { ProgressView(); Text("Loading…").foregroundStyle(.secondary) }
            } else if let e = model.data["muscle_error"] as? String {
                Text(e).font(.footnote).foregroundStyle(.red)
            } else if model.muscles.isEmpty {
                Text("No strength sets logged in Hevy in the last 120 days.").foregroundStyle(.secondary)
            }
            if model.loaded, model.error == nil, !model.muscles.isEmpty {
                BodyMapView(model: model).id("bodymap")
            }
            ForEach(model.listGroups) { g in
                TrainingGroupHeader(model: model, g: g)
                if model.expanded.contains(g.id) {
                    ForEach(Array(g.muscles.enumerated()), id: \.offset) { _, m in
                        NavigationLink(value: MuscleRoute(name: m["muscle"] as? String ?? "")) {
                            MuscleRow(m: m, range: model.range, onMap: {
                                model.selMuscle = m["muscle"] as? String
                                model.selGroup = model.groupKey(of: m["muscle"] as? String ?? "")
                                model.scrollTick += 1
                            }).padding(.leading, 14)
                        }
                    }
                }
            }
            if let v = model.check["verdict"] as? String {
                DisclosureGroup("Model vs your lifts") { Text(v).font(.footnote) }
            }
        } header: {
            Text("Muscles")
        } footer: {
            if !model.muscles.isEmpty {
                Text("From your logged hard sets (secondary muscles count half)"
                     + (model.withCardio ? " and cardio (Labs: walks, runs, rides add fatigue to the muscles they use)" : "")
                     + ". Fatigue decays over ~36 h for small muscles, 48 h for large ones; ready below 2 set-equivalents. "
                     + "Weekly target 10-20 hard sets. Tap a group to open it and highlight it on the map."
                     // #2501: muscle_load_check.confirmed 'no' = on your lifts the model did worse than no model
                     + (model.check["confirmed"] as? String == "no"
                        ? " Checked against your lifts, the fatigue model hasn't told how your next session goes, so the ready times are research defaults."
                        : ""))
            }
        }
    }
}

/// #1721: Venue-aware progressive overload, plateau / gap alerts & YMCA trainer ROI (analysis.training_overload_brief).
struct TrainingOverloadSection: View {
    @ObservedObject var model: TrainingModel

    private var summary: [String: Any] { model.overload["summary"] as? [String: Any] ?? [:] }
    private var alerts: [String: Any] { model.overload["alerts"] as? [String: Any] ?? [:] }
    private var regressing: [[String: Any]] { alerts["regressing"] as? [[String: Any]] ?? [] }
    private var stalled: [[String: Any]] { alerts["stalled"] as? [[String: Any]] ?? [] }
    private var gaps: [String] { summary["muscle_gaps_14d"] as? [String] ?? [] }
    private var trainerROI: [String: Any] { model.overload["trainer_roi"] as? [String: Any] ?? [:] }
    private var nextSessions: [String: Any] { model.overload["next_sessions"] as? [String: Any] ?? [:] }

    private var tracked: Int { (summary["exercises_tracked"] as? NSNumber)?.intValue ?? 0 }
    private var progressing: Int { (summary["progressing"] as? NSNumber)?.intValue ?? 0 }
    private var stalledCount: Int { (summary["stalled"] as? NSNumber)?.intValue ?? 0 }
    private var regressingCount: Int { (summary["regressing"] as? NSNumber)?.intValue ?? 0 }

    private func targetText(_ ex: [String: Any]) -> String {
        let sets = (ex["target_sets"] as? NSNumber)?.intValue ?? 0
        let reps = (ex["target_reps"] as? NSNumber)?.intValue ?? 0
        if let lb = TrainingView.num(ex["target_weight_lb"]), lb > 0 {
            return "\(sets)×\(reps) @ \(Fmt.num(lb)) lb"
        }
        return "\(sets)×\(reps) reps"
    }

    var body: some View {
        if tracked > 0 {
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(progressing) progressing · \(stalledCount) stalled · \(regressingCount) regressing")
                        .font(.subheadline.weight(.medium))
                    // #3243: the pooled whole-body trend across lifts (a slide the per-lift test mostly misses)
                    if let wb = model.overload["whole_body_trend"] as? [String: Any],
                       let pct = TrainingView.num(wb["pct_per_30d"]),
                       let lo = TrainingView.num(wb["ci95_low"]), let hi = TrainingView.num(wb["ci95_high"]) {
                        let declining = wb["declining"] as? Bool == true
                        let n = (wb["n_lifts"] as? NSNumber)?.intValue ?? 0
                        Text("Overall \(String(format: "%+.1f", pct)) %/30 d (95 % \(String(format: "%+.1f", lo)) to "
                             + "\(String(format: "%+.1f", hi)), \(n) lifts)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(declining ? .red : .secondary)
                        if declining {
                            Text("Every lift sliding together: check sleep, food, illness or deload before changing single lifts")
                                .font(.caption).foregroundStyle(.red)
                        }
                    }
                    if !gaps.isEmpty {
                        let gapNames = gaps.map { $0.replacingOccurrences(of: "_", with: " ") }.joined(separator: ", ")
                        Text("14d gaps: \(gapNames)")
                            .font(.caption).foregroundStyle(.orange)
                    }
                    if model.overload["work_gym_inactive"] as? Bool == true,
                       let d = (model.overload["work_gym_inactive_days"] as? NSNumber)?.intValue {
                        Text("Work Gym inactive \(d) d — horizontal rows auto-added to Apartment & Trainer plans")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                if !regressing.isEmpty || !stalled.isEmpty {
                    DisclosureGroup("Regressing & stalled (\(regressing.count + stalled.count))") {
                        ForEach(Array(regressing.prefix(5).enumerated()), id: \.offset) { _, e in
                            let name = TrainingView.shortName(e["exercise"] as? String ?? "")
                            let pct = TrainingView.num(e["pct_change"]) ?? 0
                            HStack {
                                Text(name).font(.footnote)
                                Spacer()
                                Text(String(format: "%+.1f%%", pct))
                                    .font(.caption.monospacedDigit()).foregroundStyle(.red)
                            }
                        }
                        ForEach(Array(stalled.prefix(5).enumerated()), id: \.offset) { _, e in
                            let name = TrainingView.shortName(e["exercise"] as? String ?? "")
                            let streak = (e["flat_or_down_streak"] as? NSNumber)?.intValue ?? 0
                            HStack {
                                Text(name).font(.footnote)
                                Spacer()
                                Text("\(streak) flat")
                                    .font(.caption.monospacedDigit()).foregroundStyle(.orange)
                            }
                        }
                    }
                }
                let venues = ["Apartment Gym", "Trainer Day"].filter { nextSessions[$0] != nil }
                if !venues.isEmpty {
                    DisclosureGroup("Next session targets") {
                        ForEach(venues, id: \.self) { v in
                            if let block = nextSessions[v] as? [String: Any],
                               let exs = block["exercises"] as? [[String: Any]], !exs.isEmpty {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(v).font(.caption.bold()).foregroundStyle(.secondary).padding(.top, 2)
                                    ForEach(Array(exs.prefix(8).enumerated()), id: \.offset) { _, ex in
                                        let name = TrainingView.shortName(ex["exercise"] as? String ?? "")
                                        let injected = ex["injected"] as? Bool == true
                                        HStack(alignment: .firstTextBaseline) {
                                            Text(injected ? "+ \(name)" : name)
                                                .font(.footnote)
                                                .foregroundStyle(injected ? .blue : .primary)
                                            Spacer()
                                            Text(targetText(ex))
                                                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
                if let spend180 = TrainingView.num(trainerROI["spend_180d"]), spend180 > 0 {
                    // spend, sessions and cost over the same logged window (#1817: 180 d spend over logged sessions)
                    let spend = TrainingView.num(trainerROI["spend_aligned"]) ?? spend180
                    let since = trainerROI["aligned_window_start"] as? String
                    let sess = ((trainerROI["sessions_aligned"] ?? trainerROI["sessions_180d"]) as? NSNumber)?.intValue ?? 0
                    let perSess = TrainingView.num(trainerROI["cost_per_session_aligned"] ?? trainerROI["cost_per_session_180d"])
                    let perSet = TrainingView.num(trainerROI["cost_per_set_aligned"] ?? trainerROI["cost_per_set_180d"])
                    let trPct = TrainingView.num(trainerROI["trainer_only_mean_e1rm_pct"])
                    let soloPct = TrainingView.num(trainerROI["solo_only_mean_e1rm_pct"])
                    let agenda = trainerROI["bring_to_trainer"] as? [String] ?? []
                    DisclosureGroup("YMCA trainer brief (\(sess) sess " + (since.map { "since \($0))" } ?? "/ 180 d)")) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("$\(Int(spend.rounded())) over \(sess) sessions"
                                 + (perSess.map { " ($\(Int($0.rounded()))/sess" } ?? "")
                                 + (perSet.map { String(format: " · $%.2f/set)", $0) } ?? (perSess != nil ? ")" : "")))
                                .font(.footnote.weight(.medium))
                            if let line = trainerROI["trainer_vs_solo_line"] as? String {
                                // per-30-day rates with n and a 90 % CI (#2916); the totals mixed rate with span
                                Text(line).font(.caption).foregroundStyle(.secondary)
                            } else if let trPct, let soloPct {
                                Text(String(format: "Trainer-only lifts %+.1f%% vs solo %+.1f%% e1RM", trPct, soloPct))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            ForEach(Array(agenda.enumerated()), id: \.offset) { _, line in
                                Text("• \(line)").font(.caption).foregroundStyle(.primary)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            } header: {
                Text("Progressive overload")
            } footer: {
                Text("Bodyweight-adjusted e1RM trends (120 d) and venue-aware double progression.")
            }
        }
    }
}

/// Whole body: last night's readiness and HRV against the 28 days before.
struct TrainingBodySection: View {
    @ObservedObject var model: TrainingModel

    var body: some View {
        Section {
            if model.body.isEmpty {
                Text(model.loaded ? "No readiness or HRV in the last 3 days." : "Loading…").foregroundStyle(.secondary)
            }
            ForEach(["readiness_score", "sleep_average_hrv"], id: \.self) { k in
                if let r = model.body[k] as? [String: Any], let v = TrainingView.num(r["value"]) {
                    LabeledContent(r["name"] as? String ?? k) {
                        Text(Fmt.num(v) + (TrainingView.num(r["median_28d"]).map { " (usual \(Fmt.num($0)))" } ?? ""))
                    }
                }
            }
        } header: {
            Text("Whole body")
        } footer: {
            Text("Last night from Oura, against the 28 days before it. The load chart below is the whole-body fitness-fatigue model.")
        }
    }
}

/// One muscle: name, label (heavy / recovering / recovered) and the weekly sets against the range.
struct MuscleRow: View {
    let m: [String: Any]
    let range: [String: Any]
    /// tapping the thumbnail highlights the muscle on the big map (the row itself opens the detail)
    var onMap: (() -> Void)? = nil

    static func color(_ state: String?) -> Color {
        switch state {
        case "heavy": return .red
        case "recovering": return .orange
        default: return .green
        }
    }

    static func ago(_ h: Double?) -> String {
        guard let h else { return "" }
        if h < 36 { return "\(Int(h.rounded())) h ago" }
        return "\(Int((h / 24).rounded())) d ago"
    }

    var body: some View {
        let state = m["state"] as? String
        let sets = TrainingView.num(m["sets_7d"]) ?? 0
        let lo = TrainingView.num(range["lo"]) ?? 10
        let hi = TrainingView.num(range["hi"]) ?? 20
        let last = Self.ago(TrainingView.num(m["hours_since"]))
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                if let onMap {
                    Button(action: onMap) {
                        MiniBodyMap(groups: [m["muscle"] as? String ?? ""], color: TrainingDims.focusColor(TrainingView.num(m["focus_level"]) ?? 0))
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Show on the map")
                } else {
                    Circle().fill(Self.color(state)).frame(width: 8, height: 8)
                }
                Text((m["muscle"] as? String ?? "").capitalized).font(.subheadline.weight(.semibold))
                Spacer()
                Text(m["label"] as? String ?? "").font(.subheadline).foregroundStyle(Self.color(state))
                    .lineLimit(1).minimumScaleFactor(0.75)
            }
            if m["dims"] != nil {
                DimStrip(dims: TrainingDims.dims(m), showValues: true)
            } else {
                Text("\(Fmt.num(sets)) hard sets this week (\(Fmt.num(lo))-\(Fmt.num(hi)))" + (last.isEmpty ? "" : " · last \(last)"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let note = m["note"] as? String {
                Label {
                    Text((m["ease_back"] as? Bool == true ? "Ease back in. " : "") + note)
                } icon: {
                    Image(systemName: "arrow.down.right.circle")
                }
                .font(.caption).foregroundStyle(.orange)
            }
        }
    }
}


/// A muscle's detail (2026-12-06 redesign): a plain-language summary, fatigue over the last 4 weeks against the ready
/// line (from the payload's per-session doses, the same decay model, projected 2 days ahead with no new sessions),
/// weekly hard sets as labelled rows coloured below / in / above the range, then the sessions and the method.
struct MuscleDetailView: View {
    @EnvironmentObject var store: Store
    let m: [String: Any]
    let range: [String: Any]
    var parts: [[String: Any]] = []
    /// the dimension to show first (a strip cell tapped); nil: the muscle's focus dimension
    var focus: String? = nil
    /// the Withings segment this muscle sits in (body_comp.regions[...])
    var region: [String: Any]? = nil
    @State private var fatigueSel: Date?   // a finger on the fatigue chart
    @State private var weekSel: String?    // a finger on the weekly sets bars
    @State private var allSessions = false // the 8 weeks' sessions past the first 6
    @State private var analysis: [AnalysisLinksSection.Item]?   // this muscle's metrics in the analysis (MetricView links back)
    @State private var lead: (id: Int, name: String)?   // the metric "What moves it" and the AI read: fatigue, else weekly sets

    struct FatiguePoint: Identifiable {
        let id: Int
        let t: Date
        let f: Double
        let line: String
    }

    struct DoseMark: Identifiable {
        let id: Int
        let t: Date
        let f: Double
        let cardio: Bool
    }

    struct WeekBar: Identifiable {
        let id: Int
        let label: String
        let sets: Double
        let color: Color
    }

    struct Dose {
        let t: Date
        let dose: Double
        let cardio: Bool
    }

    private var why: [String: Any] { m["why"] as? [String: Any] ?? [:] }
    private var sessions: [[String: Any]] { m["sessions"] as? [[String: Any]] ?? [] }
    private var name: String { (m["muscle"] as? String ?? "").capitalized }
    private var lo: Double { TrainingView.num(range["lo"]) ?? 10 }
    private var hi: Double { TrainingView.num(range["hi"]) ?? 20 }
    private var readySets: Double { TrainingView.num(m["ready_sets"]) ?? 2 }
    private var tau: Double { TrainingView.num(m["tau_h"]) ?? 36 }

    static func date(_ s: String?) -> Date? {
        guard let s else { return nil }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: s) ?? ISO8601DateFormatter().date(from: s)
    }

    private var doses: [Dose] {
        let raw = m["doses"] as? [[Any]] ?? []
        return raw.compactMap { a -> Dose? in
            guard a.count >= 2, let t = Self.date(a[0] as? String), let d = TrainingView.num(a[1]) else { return nil }
            let cardio = a.count > 2 && (a[2] as? Bool == true)
            return Dose(t: t, dose: d, cardio: cardio)
        }
    }

    private func fatigue(at t: Date, _ ds: [Dose]) -> Double {
        var s = 0.0
        for d in ds where d.t <= t {
            s += d.dose * exp(-t.timeIntervalSince(d.t) / 3600 / tau)
        }
        return s
    }

    /// 3-hourly from 28 days ago to 2 days ahead, plus the moment before and at each session so the jumps are sharp.
    private func curve() -> (points: [FatiguePoint], marks: [DoseMark]) {
        let ds = doses
        let now = Date()
        let start = now.addingTimeInterval(-28 * 86400)
        let end = now.addingTimeInterval(48 * 3600)
        var times: [Date] = [now]
        var t = start
        while t < end {
            times.append(t)
            t = t.addingTimeInterval(3 * 3600)
        }
        for d in ds where d.t > start {
            times.append(d.t.addingTimeInterval(-1))
            times.append(d.t)
        }
        times.sort()
        var pts: [FatiguePoint] = []
        for x in times {
            let f = fatigue(at: x, ds)
            if x <= now { pts.append(FatiguePoint(id: pts.count, t: x, f: f, line: "Past")) }
            if x >= now { pts.append(FatiguePoint(id: pts.count, t: x, f: f, line: "Ahead")) }
        }
        var marks: [DoseMark] = []
        for d in ds where d.t > start {
            marks.append(DoseMark(id: marks.count, t: d.t, f: fatigue(at: d.t, ds), cardio: d.cardio))
        }
        return (pts, marks)
    }

    private var weekBars: [WeekBar] {
        let w = (m["weeks"] as? [Any] ?? []).map { TrainingView.num($0) ?? 0 }
        let n = w.count
        var out: [WeekBar] = []
        for i in stride(from: n - 1, through: 0, by: -1) {
            let k = n - 1 - i
            let sets = w[i]
            let label = k == 0 ? "This week" : (k == 1 ? "Last week" : "\(k) weeks ago")
            let c: Color = sets > hi ? .red : (sets >= lo ? .green : .blue)
            out.append(WeekBar(id: k, label: label, sets: sets, color: c))
        }
        return out
    }

    private func stateSentence() -> String {
        let f = TrainingView.num(m["fatigue"]) ?? 0
        switch m["state"] as? String {
        case "heavy":
            return "Heavy week: rest or go light. " + ((why["heavy"] as? String).map { $0 + "." } ?? "")
        case "recovering":
            var s = "Recovering: fatigue \(Fmt.num(f)) set-equivalents, ready below \(Fmt.num(readySets))"
            if let r = Self.date(m["ready_at"] as? String) {
                s += " around " + r.formatted(.dateTime.weekday(.abbreviated).hour())
            }
            if let h = TrainingView.num(m["ready_in_h"]) { s += " (in ~\(Int(h.rounded(.up))) h)" }
            return s + "."
        default:
            return "Recovered: fatigue \(Fmt.num(f)) set-equivalents, under the ready line of \(Fmt.num(readySets))."
        }
    }

    /// The label in sentences: state, this week's volume, against the usual week, when last trained.
    private var summary: [String] {
        var out: [String] = [stateSentence()]
        if let fr = TrainingView.num(m["fatigue_research"]) {   // Labs fatigue model: Both
            let when = TrainingView.num(m["ready_in_h_research"]).map { "ready in ~\(Int($0.rounded(.up))) h" } ?? "ready now"
            out.append("Research model: fatigue \(Fmt.num(fr)) set-equivalents, \(when) (above: the model fitted to you).")
        }
        let sets = TrainingView.num(m["sets_7d"]) ?? 0
        let direct = TrainingView.num(m["direct_7d"]) ?? 0
        let place = sets > hi ? "above" : (sets >= lo ? "inside" : "below")
        out.append("\(Fmt.num(sets)) hard sets in the last 7 days (\(Fmt.num(direct)) direct): \(place) the "
                   + "\(Fmt.num(lo))-\(Fmt.num(hi)) range.")
        if let a = TrainingView.num(m["acwr"]), let c = TrainingView.num(m["chronic_week"]), c > 0 {
            let cmp = a >= 1.15 ? "more than" : (a <= 0.85 ? "less than" : "about")
            out.append("That's \(cmp) your usual week (\(Fmt.num(c)) sets a week over the 4 weeks before; "
                       + String(format: "%.1f", a) + "x).")
        } else {
            out.append("No sets in the 4 weeks before this one, so no usual week to compare with yet.")
        }
        if !parts.isEmpty {
            let p = parts.map { x -> String in
                let n = (x["part"] as? String ?? "").capitalized
                return n + " " + Fmt.num(TrainingView.num(x["sets_7d"]) ?? 0)
            }
            out.append("By Hevy's finer muscles, sets this week: " + p.joined(separator: ", ") + ".")
        }
        if let h = TrainingView.num(m["hours_since"]), let last = Self.date(m["last_at"] as? String) {
            let d = last.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
            out.append("Last trained " + MuscleRow.ago(h) + " (" + d + ").")
        }
        return out
    }

    private var dims: [String: [String: Any]] { TrainingDims.dims(m) }

    /// The five dimensions' sections, the focus one first.
    private var sectionOrder: [String] {
        let f = focus ?? (m["focus_dim"] as? String)
        guard let f, TrainingDims.order.contains(f) else { return TrainingDims.order }
        return [f] + TrainingDims.order.filter { $0 != f }
    }

    @ViewBuilder
    private func dimFooter(_ k: String, _ fallback: String) -> some View {
        if let d = dims[k], let why = d["why"] as? String {
            Text(why + " " + fallback)
        } else {
            Text(fallback)
        }
    }

    private func dimHeader(_ k: String, _ title: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: TrainingDims.symbol(k))
                .font(.caption2.weight(.semibold)).foregroundStyle(Color.black.opacity(0.75))
                .frame(width: 22, height: 18)
                .background(RoundedRectangle(cornerRadius: 3).fill(TrainingDims.color(dims[k]?["state"] as? String)))
            Text(title)
        }
    }

    @ViewBuilder
    private func dimSection(_ k: String) -> some View {
        switch k {
        case "recovery":
            Section {
                // full screen like every other chart (app cohesion #305)
                ChartBox(name + " fatigue") { big in fatigueChart(big) }.id("dim-recovery")
            } header: {
                dimHeader(k, "Recovery: fatigue, last 4 weeks")
            } footer: {
                dimFooter(k, "Dots: sessions (teal: cardio). Dashed: the next 2 days if you rest. Ready below the dashed line.")
            }
        case "volume":
            Section {
                weeksChart.id("dim-volume")
            } header: {
                dimHeader(k, "Volume: hard sets per week")
            } footer: {
                dimFooter(k, "Last 8 weeks, each a rolling 7 days. Every working set counts 1 for its primary muscle and 0.5 for a secondary one. Shaded: \(Fmt.num(lo))-\(Fmt.num(hi)) a week (Schoenfeld 2017; Baz-Valle 2022). Blue below, green in range, red above.")
            }
        case "since":
            Section {
                if sessions.isEmpty { Text("No sessions in the last 120 days").foregroundStyle(.secondary).id("dim-since") }
                ForEach(Array(sessions.prefix(allSessions ? sessions.count : 6).enumerated()), id: \.offset) { i, s in
                    if i == 0 { sessionRow(s).id("dim-since") } else { sessionRow(s) }
                }
                if sessions.count > 6 {
                    Button(allSessions ? "Show fewer" : "Show all \(sessions.count) sessions") {
                        withAnimation { allSessions.toggle() }
                    }.font(.subheadline)
                }
            } header: {
                dimHeader(k, "Time since trained: sessions, 8 weeks")
            } footer: {
                dimFooter(k, "The same 8 weeks and exercises as the strength chart; secondary exercises count 0.5 a set. Size and strength hold for ~3 weeks off (Bosquet et al. 2013); the first session back after 2+ weeks brings more soreness (McHugh 2003).")
            }
        case "body":
            Section {
                if let region {
                    RegionCompView(reg: region).id("dim-body")
                } else {
                    Text("No Withings segment weigh-ins for this muscle's region.").foregroundStyle(.secondary).id("dim-body")
                }
            } header: {
                dimHeader(k, "Body composition: " + ((dims[k]?["region"] as? String)?.capitalized ?? "segment"))
            } footer: {
                dimFooter(k, "Withings segmental bioimpedance; trends are Theil-Sen fits with 90 % intervals.")
            }
        default:
            Section {
                ChartBox(name + " strength") { big in
                    StrengthChart(series: dims["strength"]?["series"] as? [[Any]] ?? [], height: big ? nil : 180)
                }.id("dim-strength")
                if let pl = dims["strength"]?["per_lean"] as? [String: Any], let line = Self.perLeanLine(pl) {
                    Text(line).font(.subheadline).fixedSize(horizontal: false, vertical: true)
                }
            } header: {
                dimHeader(k, "Strength: per session, 8 weeks")
            } footer: {
                dimFooter(k, "Every exercise in the sessions list: solid lines primary, dashed secondary (shown, not in the trend). Each session's best set e1RM (Epley), bodyweight work its average reps per working set, against the exercise's 8-week median; the trend pools the primary exercises' within-exercise slopes (Theil-Sen). Per lean kg uses the compound strength score's lifts.")
            }
        }
    }

    /// "Per lean kg (legs): 6.47 kg e1RM per kg, +8.3 % over 8 sessions since Nov 8" (strength_score_v1_<g>_per_lean:
    /// the group's strength score / the Withings segment's fat-free mass; analysis.muscle_per_lean)
    static func perLeanLine(_ pl: [String: Any]) -> String? {
        guard let v = TrainingView.num(pl["value"]) else { return nil }
        let region: String = pl["region"] as? String ?? "segment"
        let n: Int = Int(TrainingView.num(pl["n"]) ?? 0)
        var s = "Per lean kg (\(region)): \(Fmt.num(v)) kg e1RM per kg of fat-free mass"
        if let c = TrainingView.num(pl["change_pct"]), let from = pl["from"] as? String {
            let sign: String = c > 0 ? "+" : ""
            let when: String = LogDay.date(from).formatted(.dateTime.month(.abbreviated).day())
            s += ", \(sign)\(Fmt.num(c)) % over \(n) sessions since \(when)"
        }
        if region == "torso" { s += " (the torso segment includes organs and water: read the trend, not the level)" }
        return s + "."
    }

    var body: some View {
        ScrollViewReader { proxy in
        List {
            Section {
                // the entity header every entity page uses (EntityPage.swift)
                EntityHeader(value: m["label"] as? String ?? "", status: (m["state"] as? String).map { $0.capitalized },
                             statusKind: (m["state"] as? String) == "recovered" ? .good : .warn,
                             sentence: summary.joined(separator: " "))
                if let note = m["note"] as? String {
                    Label(note, systemImage: "arrow.down.right.circle").font(.footnote).foregroundStyle(.orange)
                }
            }
            // AI first, right under the header (the user, on Chest: "Let's start with AI summaries at top")
            if let l = lead { EntityAskSection(id: l.id) }
            if !dims.isEmpty {
                Section {
                    DimStrip(dims: dims, showValues: true, onTap: { k in
                        withAnimation { proxy.scrollTo("dim-" + k, anchor: .top) }
                    })
                } footer: {
                    Text("Battery: recovery · bars: weekly volume · clock: time since trained · scale: body composition · dumbbell: strength. Tap one to jump to it.")
                }
            }
            ForEach(sectionOrder, id: \.self) { k in dimSection(k) }
            // option A: this page is the muscle's page; what moves it inline, every metric of it one tap away
            if let l = lead { EntityDriversSection(id: l.id, title: "What moves " + l.name.lowercased(), name: l.name) }
            AnalysisLinksSection(items: analysis, none: "No \(name.lowercased()) metric has days in the analysis yet.",
                                 title: "\(name) in the analysis")
            Section {
                DisclosureGroup("How it's worked out") {
                    ForEach(["fatigue", "fatigue_research", "volume", "spike"], id: \.self) { k in
                        if let t = why[k] as? String { Text(t).font(.footnote).foregroundStyle(.secondary) }
                    }
                    Text(Self.method(tau: tau)).font(.footnote)
                }
            }
        }
        .onAppear {
            if let f = focus { DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { withAnimation { proxy.scrollTo("dim-" + f, anchor: .top) } } }
        }
        }
        .navigationTitle(name)
        .navigationBarTitleDisplayMode(.inline)
        .task {   // with the page: it decides the AI card at the top
            let ms = await store.catalogMetrics(muscle: m["muscle"] as? String ?? "")   // the server's muscle map (#308)
            // its own metrics, then shared ones (segment body composition, strength score) with what they cover
            analysis = ms.map { .init(id: $0.id, title: $0.name, sub: ($0.muscleLabel.map { $0 + " · " } ?? "") + "\($0.n) days in the analysis") }
            let pick = ms.first { $0.key.hasSuffix("_fatigue") } ?? ms.first { $0.key.hasSuffix("_weekly_sets") } ?? ms.first
            lead = pick.map { (id: $0.id, name: $0.name) }
        }
    }

    private func fatigueChart(_ big: Bool) -> some View {
        let c = curve()
        let color = MuscleRow.color(m["state"] as? String)
        let hit: FatiguePoint? = Scrub.nearest(c.points, at: fatigueSel, by: { $0.t })
        return Chart {
            RuleMark(y: .value("Ready", readySets))
                .foregroundStyle(Color.secondary)
                .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                .annotation(position: .top, alignment: .leading) {
                    Text("ready below \(Fmt.num(readySets))").font(.caption2).foregroundStyle(.secondary)
                }
            ForEach(c.points) { p in
                LineMark(x: .value("Time", p.t), y: .value("Fatigue", p.f), series: .value("Line", p.line))
                    .foregroundStyle(color)
                    .lineStyle(Self.stroke(p.line))
            }
            ForEach(c.marks) { d in
                PointMark(x: .value("Time", d.t), y: .value("Fatigue", d.f))
                    .foregroundStyle(d.cardio ? Color.teal : Color.primary)
                    .symbolSize(22)
            }
            if let h = hit {
                ScrubRule(x: h.t, title: Scrub.dayTime(h.t) + (h.line == "Ahead" ? " (if you rest)" : ""),
                          lines: [ScrubLine(name: "Fatigue", value: Fmt.num(h.f) + " set-equivalents", color: color)])
            }
        }
        .chartXSelection(value: $fatigueSel)
        .sensoryFeedback(.selection, trigger: hit?.id)
        .chartYAxisLabel("set-equivalents")
        .chartXAxis {
            AxisMarks(values: .stride(by: .day, count: 7)) { _ in
                AxisGridLine()
                AxisValueLabel(format: .dateTime.month(.abbreviated).day())
            }
        }
        .frame(height: big ? nil : 180)
        .accessibilityElement()
        .accessibilityLabel("Fatigue over the last 4 weeks")
        .accessibilityValue(stateSentence())
    }

    private static func stroke(_ line: String) -> StrokeStyle {
        line == "Ahead" ? StrokeStyle(lineWidth: 2, dash: [4, 3]) : StrokeStyle(lineWidth: 2)
    }

    private var weeksChart: some View {
        let bars = weekBars
        let top = max(hi + 4, (bars.map(\.sets).max() ?? 0) + 3)
        let hit: WeekBar? = bars.first { $0.label == weekSel }
        return Chart {
            ForEach(bars) { b in
                RectangleMark(xStart: .value("Low", lo), xEnd: .value("High", hi), y: .value("Week", b.label), height: .ratio(1))
                    .foregroundStyle(Color.green.opacity(0.12))
                BarMark(x: .value("Hard sets", b.sets), y: .value("Week", b.label), height: .fixed(12))
                    .foregroundStyle(b.color)
                    .annotation(position: .trailing) {
                        Text(Fmt.num(b.sets)).font(.caption2).monospacedDigit().foregroundStyle(.secondary)
                    }
            }
            if let h = hit { weekRule(h) }
        }
        .chartYSelection(value: $weekSel)
        .sensoryFeedback(.selection, trigger: weekSel)
        .chartYScale(domain: bars.map(\.label))
        .chartXScale(domain: 0...top)
        .frame(height: CGFloat(max(bars.count, 1)) * 22 + 24)
    }

    /// The scrubbed week (a horizontal rule, as the weeks are rows): its hard sets against the range.
    private func weekRule(_ b: WeekBar) -> some ChartContent {
        let place: String = b.sets > hi ? "above the range" : (b.sets >= lo ? "in range" : "below the range")
        let lines: [ScrubLine] = [ScrubLine(name: "Hard sets", value: Fmt.num(b.sets), color: b.color),
                                  ScrubLine(name: "Range", value: Fmt.num(lo) + "-" + Fmt.num(hi) + ", " + place, color: Theme.muted)]
        return RuleMark(y: .value("Selected", b.label))
            .foregroundStyle(Theme.muted.opacity(0.55))
            .lineStyle(StrokeStyle(lineWidth: 1))
            .annotation(position: .bottom, alignment: .trailing, spacing: 0,
                        overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))) {
                ScrubTip(title: b.label, lines: lines)
            }
    }

    static func method(tau: Double) -> String {
        let a = "Each logged working set counts 1 for the exercise's main muscle and 0.5 for each secondary one "
            + "(the counting that fit best in Pelland et al. 2024). "
        let b = "Fatigue adds up the sets and fades with a time constant of \(Fmt.num(tau)) h (Banister's "
            + "impulse-response model, 1975), set so a hard 6-10 set session on a large muscle takes ~2-3 days, in line "
            + "with force and rep recovery after hard sessions (Raastad & Hallen 2000; McLester et al. 2003; "
            + "Moran-Navarro et al. 2017). "
        let c = "A session after 2+ weeks off counts 1.5x: the repeated-bout protection has faded (McHugh 2003). "
            + "Heavy week: weekly sets above the range's top, or 1.5x+ the weekly average of the 4 weeks before "
            + "(Gabbett 2016; the ratio's limits in Impellizzeri et al. 2020)."
        return a + b + c
    }

    private func sessionRow(_ s: [String: Any]) -> some View {
        let ex = s["exercises"] as? [[String: Any]] ?? []
        let day = (s["day"] as? String).map { LogDay.date($0).formatted(.dateTime.weekday(.abbreviated).month().day()) } ?? ""
        let sets = TrainingView.num(s["sets"]) ?? 0
        let names = ex.map { e -> String in
            let n = TrainingView.shortName(e["exercise"] as? String ?? "")
            let k = Fmt.num(TrainingView.num(e["sets"]) ?? 0)
            return (e["primary"] as? Bool == true) ? "\(n) \(k)" : "\(n) \(k) (secondary)"
        }
        let extra = (s["unaccustomed"] as? Bool == true) ? " · first in 2+ weeks" : ""
        return VStack(alignment: .leading, spacing: 2) {
            Text("\(day): \(Fmt.num(sets)) hard sets\(extra)").font(.subheadline)
            Text(names.joined(separator: ", ")).font(.caption).foregroundStyle(.secondary)
        }
    }
}
