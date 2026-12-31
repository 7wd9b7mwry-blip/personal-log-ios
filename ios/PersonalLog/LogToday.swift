import SwiftUI

/// Log's Training screen (WorkoutsView: sessions + muscles + whole body), an alias of WorkoutsPage kept for old links.
struct TrainingPage: Hashable {}

/// The Log tab's hubs (#145, merged 2026-12-06): one row per area with a one-line summary, each opening one page whose +
/// logs into it (LogHubs.swift). public.app_log_today in one call:
///   Sleep               last night's hours, tonight's projection (orange when worth acting on)  -> Sleep (SleepView.swift)
///   Meds & supplements  the box's Morning / Night, open questions, levels now, logged today  -> MedsHubView
///                       (what were the Doses and Levels rows and the Medication / Supplements groups)
///   Food & drink        kcal and water so far vs the targets                                     -> Food
///   Training            today's Hevy workouts, else the latest; drafts; the per-muscle label      -> Training
///   Body & tests        symptoms today, labs out of range, last urine strip / ECG               -> BodyHubView
///   Brain               the latest headband session, or the one recording now                   -> EEG
///   Day & activities    today's day type, sessions running, the Log buttons' events today        -> DayHubView
struct LogTodaySection: View {
    @EnvironmentObject var store: Store
    @State private var data: [String: Any] = [:]
    @State private var error: String?
    @State private var replayText: String?   // public.app_day_replay's summary line for today
    @State private var replayLoaded = false
    @State private var levels: TodayCurves?   // public.app_today_curves: caffeine / medication levels, sleep pressure

    private func part(_ key: String) -> [String: Any] { data[key] as? [String: Any] ?? [:] }

    private static func number(_ v: Any?) -> Double? { (v as? NSNumber)?.doubleValue }

    var body: some View {
        Section {
            if let error, data.isEmpty {
                Text(error).font(.footnote).foregroundStyle(.red)
            }
            // the day so far in time order (DayReplayView), by value: a view push misroutes under Log's path stack
            NavigationLink(value: EntityRoute.day(LogDay.today())) {
                row("Today's replay", "film", replayText ?? (replayLoaded ? "Everything today in time order" : " "))
            }
            NavigationLink(value: Route.sleep) {
                row("Sleep", "bed.double", sleepText, warn: part("sleep")["bad"] as? Bool == true)
            }
            NavigationLink(value: MedsHubPage()) {
                row("Meds & supplements", "pills", medsText, warn: doseWarn)
            }
            NavigationLink(value: FoodPage()) {
                row("Food & drink", "fork.knife", foodText)
            }
            NavigationLink(value: WorkoutsPage()) {
                row("Training", "dumbbell", trainingRowText, warn: trainingWarn)
            }
            NavigationLink(value: BodyHubPage()) {
                row("Body & tests", "cross.case", bodyText, warn: bodyWarn)
            }
            NavigationLink(value: EEGPage()) {
                row("Brain", "brain.head.profile", brainText)
            }
            NavigationLink(value: DayHubPage()) {
                row("Day & activities", "calendar", dayHubText)
            }
        } header: {
            Text("Today")
        }
        .task { await load() }
        .task { await loadReplay() }
        .onChange(of: store.refreshedAt) { _, _ in
            Task { async let a: Void = load(); async let b: Void = loadReplay(); _ = await (a, b) }   // together (#3532)
        }
    }

    private func loadReplay() async {
        if case let .success(d) = await store.dayReplayResult(LogDay.key(LogDay.today())) { replayText = d.summary.line }
        replayLoaded = true
    }

    /// title over a muted summary (two lines: the merged hubs say more than one thing)
    private func row(_ title: String, _ icon: String, _ value: String, warn: Bool = false) -> some View {
        hubLine(title, icon, value, warn: warn)
    }

    /// "6.5 h last night · ~6.2 h tonight"
    private var sleepText: String {
        let s = part("sleep")
        var out: [String] = []
        if let h = Self.number((s["last"] as? [String: Any])?["hours"]) { out.append("\(Fmt.num(h)) h last night") }
        if let t = Self.number(s["planned_h"]) ?? Self.number(s["tonight_h"]) { out.append("~\(Fmt.num(t)) h tonight") }
        return out.isEmpty ? (data.isEmpty ? " " : "No sleep data yet") : out.joined(separator: " · ")
    }

    /// "1,120 / 2,971 kcal · 1.1 / 2.7 L"
    private var foodText: String {
        let f = part("food")
        guard let kcal = Self.number(f["kcal"]) else { return data.isEmpty ? " " : "–" }
        var s = Int(kcal).formatted()
        if let t = Self.number(f["kcal_target"]) { s += " / " + Int(t).formatted() }
        s += " kcal"
        if let w = Self.number(f["water_ml"]) {
            s += " · " + String(format: "%.1f", w / 1000)
            if let wt = Self.number(f["water_target_ml"]) { s += " / " + String(format: "%.1f", wt / 1000) }
            s += " L"
        }
        return s
    }

    private var doseItems: [[String: Any]] { part("doses")["items"] as? [[String: Any]] ?? [] }
    private var doseOpen: Int { (part("doses")["open"] as? NSNumber)?.intValue ?? 0 }
    private var doseWarn: Bool { doseOpen > 0 || doseItems.contains { ["due", "asked", "missed"].contains($0["status"] as? String ?? "") } }

    /// "Morning ✓ · Night from 7:00 PM · 1 to answer"
    private var doseText: String {
        var parts: [String] = doseItems.map { (i: [String: Any]) -> String in
            let slot = i["slot"] as? String
            let name = slot == "morning" ? "Morning" : slot == "night" ? "Night" : (i["name"] as? String ?? "")
            let state: String
            switch i["status"] as? String ?? "" {
            case "taken": state = "✓"
            case "skipped": state = "skipped"
            case "due": state = "due"
            case "asked": state = "taken?"
            case "missed": state = "missed"
            case "later": state = (i["after"] as? String).map { "from " + DoseItem.clock($0) } ?? "later"
            default: state = "–"
            }
            return name + " " + state
        }
        if doseOpen > 0 { parts.append("\(doseOpen) to answer") }
        return parts.isEmpty ? (data.isEmpty ? " " : "Nothing due") : parts.joined(separator: " · ")
    }

    /// "Morning ✓ · Night from 7:00 PM · Caffeine 40 mg · 2 logged, last Creatine 9:10 AM"
    private var medsText: String {
        var parts: [String] = []
        let d = doseText
        if !d.trimmingCharacters(in: .whitespaces).isEmpty && d != "Nothing due" && d != "–" { parts.append(d) }
        if let l = levels {
            for x in l.drugs where x.unit == "mg" {
                if let n = x.now, n >= 1 { parts.append(x.short + " " + String(Int(n.rounded())) + " mg") }
            }
        }
        let m = part("meds")
        if let n = (m["count"] as? NSNumber)?.intValue, n > 0 {
            var s = "\(n) logged"
            if let last = m["last"] as? [String: Any], let name = last["name"] as? String {
                s += ", last " + name
                if let at = (last["at"] as? String).flatMap(ChoreTime.instant) { s += " " + at.formatted(date: .omitted, time: .shortened) }
            }
            parts.append(s)
        }
        return parts.isEmpty ? (data.isEmpty ? " " : "Nothing due or in your system") : parts.joined(separator: " · ")
    }

    private var bodyWarn: Bool {
        ((part("body")["symptoms_today"] as? NSNumber)?.intValue ?? 0) > 0
    }

    /// "No symptoms today · 2 labs out of range · urine strip Fri · ECG Fri"
    private var bodyText: String {
        let b = part("body")
        guard !b.isEmpty else { return data.isEmpty ? " " : "Urine strip, lab results, ECG, symptoms" }
        let n = (b["symptoms_today"] as? NSNumber)?.intValue ?? 0
        var parts = [n == 0 ? "No symptoms today" : "\(n) symptom" + (n == 1 ? "" : "s") + " today"]
        if let f = (b["labs_flagged"] as? NSNumber)?.intValue, f > 0 { parts.append("\(f) lab" + (f == 1 ? "" : "s") + " out of range") }
        if let u = (b["urine_last"] as? String).flatMap(ChoreTime.instant) { parts.append("urine strip " + Self.dayText(u)) }
        if let e = (b["ecg_last"] as? String).flatMap(ChoreTime.instant) { parts.append("ECG " + Self.dayText(e)) }
        return parts.joined(separator: " · ")
    }

    /// "● Recording · 45 min" / "Last session 2.8 h, today"
    private var brainText: String {
        let e = part("eeg")
        guard let start = (e["started_at"] as? String).flatMap(ChoreTime.instant) else {
            return data.isEmpty ? " " : "Muse headband: live signal, sessions"
        }
        let min = (e["minutes"] as? NSNumber)?.intValue ?? 0
        let len = min >= 60 ? Fmt.num((Double(min) / 60 * 10).rounded() / 10) + " h" : "\(min) min"
        if e["running"] as? Bool == true { return "● Recording · " + len }
        return "Last session " + len + ", " + Self.dayText(start)
    }

    /// "Weekend · ● Work · 4 logged · last Shower 12:04 AM"
    private var dayHubText: String {
        var parts: [String] = []
        if let t = part("day")["type"] as? String { parts.append(t) } else if !data.isEmpty { parts.append("Day type not set") }
        let running = LogHubs.activityGroups(store).flatMap(\.buttons).filter { store.running[$0.name] != nil }.map(\.name)
        if !running.isEmpty { parts.append("● " + running.joined(separator: ", ")) }
        let l = loggedText
        if !l.trimmingCharacters(in: .whitespaces).isEmpty && l != "–" { parts.append(l == "Nothing yet" ? "nothing logged yet" : l) }
        return parts.isEmpty ? " " : parts.joined(separator: " · ")
    }

    /// "Apartment Gym today" / "Last: Apartment Gym, Mon" (+ " · 1 draft")
    private var workoutText: String {
        let w = part("workouts")
        let today = w["today"] as? [String] ?? []
        var s: String
        if !today.isEmpty {
            s = today.joined(separator: ", ") + " today"
        } else if let last = w["last"] as? [String: Any] {
            let title = last["title"] as? String ?? "Workout"
            let when = (last["at"] as? String).flatMap(ChoreTime.instant).map(Self.dayText) ?? ""
            s = "Last: " + title + (when.isEmpty ? "" : ", " + when)
        } else {
            s = data.isEmpty ? " " : "None yet"
        }
        let drafts = (w["drafts"] as? NSNumber)?.intValue ?? 0
        if drafts > 0 { s += " · \(drafts) draft" + (drafts == 1 ? "" : "s") }
        return s
    }

    /// "Last: Trainer Day, Thu · all muscles recovered" / "Apartment Gym today · chest ~20 h to recover"
    private var trainingRowText: String {
        let w = workoutText
        guard let label = trainingLabel else { return w }
        return w.trimmingCharacters(in: .whitespaces).isEmpty ? String(label.prefix(1)).uppercased() + String(label.dropFirst()) : w + " · " + label
    }

    /// the per-muscle model's one label (public.app_log_today training.summary, the Training screen's summary too)
    private var trainingLabel: String? {
        let t = part("training")
        guard let s = t["summary"] as? [String: Any], let label = s["label"] as? String, !label.isEmpty else { return nil }
        return label
    }

    private var trainingWarn: Bool {
        let s = part("training")["summary"] as? [String: Any] ?? [:]
        return !(s["heavy"] as? [Any] ?? []).isEmpty
    }

    /// "4 logged, last Shower 12:04 AM"
    private var loggedText: String {
        let l = part("logged")
        guard let n = (l["count"] as? NSNumber)?.intValue else { return data.isEmpty ? " " : "–" }
        guard n > 0 else { return "Nothing yet" }
        var s = "\(n) logged"
        if let last = l["last"] as? [String: Any], let name = last["name"] as? String {
            s += ", last " + name
            if let at = (last["at"] as? String).flatMap(ChoreTime.instant) {
                s += " " + at.formatted(date: .omitted, time: .shortened)
            }
        }
        return s
    }

    /// "today" / "yesterday" / "Mon" within the week, else "Nov 22"
    static func dayText(_ d: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(d) { return "today" }
        if cal.isDateInYesterday(d) { return "yesterday" }
        if let days = cal.dateComponents([.day], from: cal.startOfDay(for: d), to: cal.startOfDay(for: Date())).day, days < 7 {
            return d.formatted(.dateTime.weekday(.abbreviated))
        }
        return d.formatted(.dateTime.month(.abbreviated).day())
    }

    private func load() async {
        let api = API(creds: store.creds)
        async let curves = try? api.rpc("app_today_curves")   // asked together with app_log_today (#3532)
        do {
            let d = try await api.rpc("app_log_today")
            data = (try JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
            error = nil
        } catch {
            self.error = APIError.describe(error)
        }
        if let d = await curves, let j = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] {
            levels = TodayCurves(j)
        }
    }
}
