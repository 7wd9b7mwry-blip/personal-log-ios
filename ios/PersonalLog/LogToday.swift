import SwiftUI

/// Log's Training screen (TrainingSection in a list), pushed from the Today block's Training row.
struct TrainingPage: Hashable {}

/// The Log tab's Today block (feature request #145): one line per thing, what's logged today at a glance, each opening
/// its full screen, so the log buttons start on the first screen (it replaced the stacked Tonight's sleep, Today's
/// doses and Training sections). public.app_log_today in one call:
///   Sleep     last night's hours, tonight's projection (orange when worth acting on)  -> Sleep (SleepView.swift)
///   Food      kcal and water so far vs the targets                                     -> Food
///   Doses     the supplement box's Morning / Night, open "Did you take it?" questions   -> Doses (log, skip, answer)
///   Workouts  today's Hevy workouts, else the latest; drafts not posted yet            -> Workouts
///   Training  soreness to expect, groups due a lighter session (only when there's one)  -> Training
///   Logged    the Log buttons' events today and the latest                              -> History
struct LogTodaySection: View {
    @EnvironmentObject var store: Store
    @State private var data: [String: Any] = [:]
    @State private var error: String?
    @State private var levels: TodayCurves?   // public.app_today_curves: caffeine / medication levels, sleep pressure

    private func part(_ key: String) -> [String: Any] { data[key] as? [String: Any] ?? [:] }

    private static func number(_ v: Any?) -> Double? { (v as? NSNumber)?.doubleValue }

    var body: some View {
        Section {
            if let error, data.isEmpty {
                Text(error).font(.footnote).foregroundStyle(.red)
            }
            NavigationLink(value: Route.sleep) {
                row("Sleep", "bed.double", sleepText, warn: part("sleep")["bad"] as? Bool == true)
            }
            NavigationLink {
                TodayCurvesView()
            } label: {
                row("Levels", "waveform.path.ecg", levelsText)
            }
            NavigationLink(value: FoodPage()) {
                row("Food", "fork.knife", foodText)
            }
            NavigationLink(value: DoseDayPage()) {
                row("Doses", "pills", doseText, warn: doseWarn)
            }
            NavigationLink(value: WorkoutsPage()) {
                row("Workouts", "dumbbell", workoutText)
            }
            if let t = trainingText {
                NavigationLink(value: TrainingPage()) {
                    row("Training", "figure.strengthtraining.traditional", t)
                }
            }
            NavigationLink {
                RecentView()
            } label: {
                row("Logged", "checklist", loggedText)
            }
        } header: {
            Text("Today")
        }
        .task { await load() }
        .onChange(of: store.refreshedAt) { _, _ in Task { await load() } }
    }

    private func row(_ title: String, _ icon: String, _ value: String, warn: Bool = false) -> some View {
        LabeledContent {
            Text(value).font(.subheadline).foregroundStyle(warn ? Color.orange : Color.secondary)
                .lineLimit(1).minimumScaleFactor(0.75)
        } label: {
            Label(title, systemImage: icon)
        }
    }

    /// "6.5 h last night · ~6.2 h tonight"
    private var sleepText: String {
        let s = part("sleep")
        var out: [String] = []
        if let h = Self.number((s["last"] as? [String: Any])?["hours"]) { out.append("\(Fmt.num(h)) h last night") }
        if let t = Self.number(s["planned_h"]) ?? Self.number(s["tonight_h"]) { out.append("~\(Fmt.num(t)) h tonight") }
        return out.isEmpty ? (data.isEmpty ? " " : "No sleep data yet") : out.joined(separator: " · ")
    }

    /// "Caffeine 40 mg · Amphetamine 10 mg · sleep easiest ~1:00 AM" (the levels now and the two-process model's gate)
    private var levelsText: String {
        guard let l = levels else { return data.isEmpty ? " " : "–" }
        var parts: [String] = []
        for d in l.drugs where d.unit == "mg" {
            if let n = d.now, n >= 1 { parts.append(d.short + " " + String(Int(n.rounded())) + " mg") }
        }
        if let g = l.gate { parts.append("sleep easiest ~" + ModelChart.time(g)) }
        return parts.isEmpty ? "Nothing in your system" : parts.joined(separator: " · ")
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

    /// "Sore: back / chest through Fri · 7 lighter next" / "Lighter next: chest, back"; nil: nothing to say
    private var trainingText: String? {
        let t = part("training")
        let lighter = t["lighter"] as? [String] ?? []
        var parts: [String] = []
        if let sore = t["sore"] as? String, !sore.isEmpty {
            let until = (t["sore_until"] as? String).map { LogDay.date($0) }
                .map { " through " + $0.formatted(.dateTime.weekday(.abbreviated)) } ?? ""
            parts.append("Sore: " + sore + until)
            if !lighter.isEmpty { parts.append("\(lighter.count) lighter next") }
        } else if !lighter.isEmpty {
            parts.append("Lighter next: " + lighter.joined(separator: ", "))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// "4 · last Shower 12:04 AM"
    private var loggedText: String {
        let l = part("logged")
        guard let n = (l["count"] as? NSNumber)?.intValue else { return data.isEmpty ? " " : "–" }
        guard n > 0 else { return "Nothing yet" }
        var s = "\(n)"
        if let last = l["last"] as? [String: Any], let name = last["name"] as? String {
            s += " · last " + name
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
        do {
            let d = try await API(creds: store.creds).rpc("app_log_today")
            data = (try JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
        if let d = try? await API(creds: store.creds).rpc("app_today_curves"),
           let j = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] {
            levels = TodayCurves(j)
        }
    }
}
