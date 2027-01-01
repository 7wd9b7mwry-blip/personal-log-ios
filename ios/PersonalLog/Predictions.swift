import SwiftUI

/// Predictions (the user, 2026-12-02): risk forecasts (getting sick, stomach medicine) are analysis, not tasks: the
/// Predictions card in Report > Analysis (public.app_predictions) with the probability and what it rests on, the
/// drivers, what tended to help, the model's track record and its past calls. Tonight's sleep is the in-your-face part:
/// the Log tab's Tonight section (public.app_tonight): the same-day forecast with its held-out error, the projected
/// sleep from the bedtime trajectory, and when the night looks worse or short, actions with a time.

private func pct(_ v: Any?) -> String? {
    guard let x = (v as? NSNumber)?.doubleValue else { return nil }
    return "\(Int((x * 100).rounded()))%"
}

private func num(_ v: Any?, _ digits: Int = 1) -> String? {
    guard let x = (v as? NSNumber)?.doubleValue else { return nil }
    return String(format: "%.\(digits)f", x)
}

/// Log tab, first section: tonight's sleep.
struct TonightSleepSection: View {
    @EnvironmentObject var store: Store
    @State private var data: [String: Any] = [:]
    @State private var error: String?

    private var dur: [String: Any] { data["duration"] as? [String: Any] ?? [:] }
    private var fc: [String: Any]? { data["forecast"] as? [String: Any] }
    private var actions: [[String: Any]] { data["actions"] as? [[String: Any]] ?? [] }
    private var wp: [String: Any]? { data["wake_plan"] as? [String: Any] }

    /// Office / WFH / day off for the morning the wake-up is for ("auto" = the usual for that weekday)
    private var dayType: Binding<String> {
        Binding(
            get: { wp?["day_type_source"] as? String == "you" ? (wp?["day_type"] as? String ?? "auto") : "auto" },
            set: { v in
                guard let day = wp?["day"] as? String else { return }
                Task {
                    do {
                        _ = try await API(creds: store.creds).rpc("app_day_plan_set", json: ["p_day": day, "p_type": v])
                        await load()
                    } catch {
                        self.error = APIError.describe(error)
                    }
                }
            })
    }

    /// whether the alarm follows the suggestion (Labs > Alarm from tomorrow's calendar)
    private var alarmNote: String? {
        guard let wp else { return nil }
        let moved = (wp["moved_min"] as? NSNumber)?.intValue ?? 0
        let oneOff = wp["one_off"] as? [String: Any]
        if let t = wp["applied_time"] as? String, oneOff?["on"] as? Bool == true {
            return "Alarm set to \(Self.clock(t)) (Labs: alarm from tomorrow's calendar)."
        }
        if oneOff?["on"] as? Bool == true, let t = oneOff?["time"] as? String {
            return "Your one-off alarm \(Self.clock(t)) stays."
        }
        if moved >= 10, let s = wp["schedule"] as? String {
            return wp["lab"] as? String == "set"
                ? "The alarm moves from \(s) in the evening."
                : "Your alarm is still \(s). Labs > Alarm from tomorrow's calendar can set it."
        }
        return nil
    }

    /// Section in a List (as on the Log tab before #145); card: a Card on the Sleep screen (SleepView.swift, #118)
    var card = false

    private var title: String { data["bad"] as? Bool == true ? "Tonight's sleep: worth acting on" : "Tonight's sleep" }

    var body: some View {
        if card {
            Card(title: title) {
                VStack(alignment: .leading, spacing: 10) { content }
            }
            .task { await load() }
        } else {
            Section {
                content
            } header: {
                Text(title)
            }
            .task { await load() }
        }
    }

    @ViewBuilder
    private var content: some View {
        if let error {
            Text(error).font(.footnote).foregroundStyle(.red)
        } else if !data.isEmpty {
            if let line = trajectory {
                VStack(alignment: .leading, spacing: 3) {
                    Text(line.0).font(.headline)
                    Text(line.1).font(.subheadline).foregroundStyle(.secondary)
                }
            }
            // tomorrow's wake-up from the calendar and office plan (#147; analysis.calendar_wake)
            if let wp, let head = wp["headline"] as? String {
                VStack(alignment: .leading, spacing: 3) {
                    Label(head, systemImage: "alarm").font(.subheadline.weight(.semibold))
                    if let r = wp["reason"] as? String { Text(r).font(.caption).foregroundStyle(.secondary) }
                    if let b = latestBed { Text(b).font(.caption).foregroundStyle(.secondary) }
                    if let n = alarmNote { Text(n).font(.caption2).foregroundStyle(.secondary) }
                }
                PickerRow(label: "\(wp["weekday"] as? String ?? "Tomorrow")", selection: dayType, options: [
                    ("auto", wp["day_type_source"] as? String == "you" ? "Usual" : "Usual (\(wp["day_type"] as? String ?? "?"))"),
                    ("Office", "Office"), ("WFH", "WFH"), ("Off", "Day off")])
            }
            // your heart-rate low point from the 3-day rhythm fit (#167; analysis.hr_low_point)
            if let hl = (data["hr_low"] as? [String: Any])?["text"] as? String {
                Label(hl, systemImage: "heart").font(.caption).foregroundStyle(.secondary)
            }
            if let f = forecastLine {
                VStack(alignment: .leading, spacing: 3) {
                    Text(f.0).font(.subheadline)
                    Text(f.1).font(.caption).foregroundStyle(.secondary)
                }
            } else if let first = data["first_forecast"] as? String {
                Text("Forecast from today's data starts at \(first).").font(.footnote).foregroundStyle(.secondary)
            }
            if !actions.isEmpty {
                ForEach(Array(actions.enumerated()), id: \.offset) { _, a in
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: icon(a["kind"] as? String)).foregroundStyle(.orange).frame(width: 20)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(a["text"] as? String ?? "").font(.subheadline)
                            let sub = [a["by"] as? String, a["why"] as? String].compactMap { $0 }.joined(separator: " · ")
                            if !sub.isEmpty { Text(sub).font(.caption).foregroundStyle(.secondary) }
                        }
                    }
                }
            } else if data["bad"] as? Bool == false {
                Text("Not forecast worse than usual.").font(.footnote).foregroundStyle(.secondary)
            }
            // "No strong levers tonight": nothing still changeable today passes the evidence bar (request #116)
            if let note = data["levers_note"] as? String {
                Text(note).font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    /// One bedtime to act on (#331): "Bed at 12:00 AM: ~9.6 h, up 10:30 AM" / "at your usual 1:22 AM: ~8.4 h · typical
    /// error ±0.6 h"; without a planned bed "On track for ~6.0 h (usual bed 1:23 AM, up 8:00 AM)"
    private var trajectory: (String, String)? {
        guard let typ = num(dur["at_typical_h"]) else { return nil }
        var sub: [String] = []
        let head: String
        if let p = num(dur["at_planned_h"]), let bed = dur["bed"] as? String {
            head = "Bed at \(bed): ~\(p) h" + ((dur["wake"] as? String).map { ", up \($0)" } ?? "")
            sub.append("at your usual" + ((dur["typical_bed"] as? String).map { " \($0)" } ?? " bed") + ": ~\(typ) h")
        } else {
            let ctx = [(dur["typical_bed"] as? String).map { "usual bed \($0)" }, (dur["wake"] as? String).map { "up \($0)" }]
                .compactMap { $0 }.joined(separator: ", ")
            head = "On track for ~\(typ) h" + (ctx.isEmpty ? "" : " (\(ctx))")
        }
        if let e = num(dur["error_h"]) { sub.append("typical error ±\(e) h over \(dur["nights"] as? Int ?? 0) nights") }
        if let l7 = num(dur["last7_h"]), let u = num(dur["usual_h"]) { sub.append("last 7 nights \(l7) h (usual \(u))") }
        return (head, sub.joined(separator: " · "))
    }

    /// The wake plan's bed as a limit, not a second advice (#331): "Latest bed for your usual 7.3 h asleep: 2:33 AM";
    /// hidden when the planned bed is already earlier.
    private var latestBed: String? {
        guard let by = wp?["bed_by"] as? String else { return nil }
        if let bed = dur["bed"] as? String, let a = Self.nightMinutes(bed), let b = Self.nightMinutes(by), a <= b { return nil }
        return "Latest bed" + (num(dur["usual_h"]).map { " for your usual \($0) h asleep" } ?? "") + ": \(by)"
    }

    /// "11:30 PM" -> 1410, "2:33 AM" -> 1593: minutes from noon's day start, so after-midnight beds sort after evening ones
    static func nightMinutes(_ s: String) -> Int? {
        let p = s.split(whereSeparator: { $0 == ":" || $0.isWhitespace })   // #4554: U+202F before AM/PM too
        guard p.count == 3, let h = Int(p[0]), let m = Int(p[1]) else { return nil }
        let h24 = h % 12 + (p[2].uppercased() == "PM" ? 12 : 0)
        return h24 * 60 + m + (h24 < 12 ? 24 * 60 : 0)
    }

    /// "Forecast (8:30 PM): HRV 54 (usual 52) · sleep score 75 (usual 76, no better than guessing)"
    private var forecastLine: (String, String)? {
        guard let fc, let ts = fc["targets"] as? [[String: Any]], !ts.isEmpty else { return nil }
        let cut = (data["cut"] as? String).map { Self.clock($0) } ?? ""
        let parts = ts.map { t -> String in
            let label = t["label"] as? String ?? ""
            let pred = num(t["pred"], 0) ?? "–", usual = num(t["usual"], 0) ?? "–"
            let flag = (t["poor"] as? Bool == true) ? ", worse than usual" : ""
            let skill = (t["skilled"] as? Bool == true) ? "" : ", low confidence"
            return "\(label) \(pred) (usual \(usual)\(flag)\(skill))"
        }
        var sub = ((fc["drivers"] as? [String]) ?? []).isEmpty ? "" : "Pulling it down: " + ((fc["drivers"] as? [String]) ?? []).joined(separator: "; ") + ". "
        sub += fc["confidence_why"] as? String ?? ""
        return ("Forecast (\(cut)): " + parts.joined(separator: " · "), sub)
    }

    static func clock(_ hhmm: String) -> String {
        let p = hhmm.split(separator: ":").compactMap { Int($0) }
        guard p.count == 2 else { return hhmm }
        return "\(p[0] % 12 == 0 ? 12 : p[0] % 12):\(String(format: "%02d", p[1])) \(p[0] < 12 ? "AM" : "PM")"
    }

    private func icon(_ kind: String?) -> String {
        switch kind {
        case "timing": return "bed.double"
        case "caffeine": return "cup.and.saucer"
        default: return "arrow.up.right.circle"
        }
    }

    private func load() async {
        do {
            let d = try await API(creds: store.creds).rpc("app_tonight")
            data = (try JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
            error = nil
        } catch {
            self.error = APIError.describe(error)
        }
    }
}

/// Report > Analysis: the Predictions card. `compact` (the Report overview): only what's active, linking to Analysis.
struct PredictionsCard: View {
    @EnvironmentObject var store: Store
    var compact = false
    @State private var data: [String: Any] = [:]
    @State private var error: String?

    private var active: [[String: Any]] { data["active"] as? [[String: Any]] ?? [] }
    private var earlier: [[String: Any]] { data["earlier"] as? [[String: Any]] ?? [] }
    private var all: [[String: Any]] { data["all"] as? [[String: Any]] ?? [] }

    var body: some View {
        Group {
            if compact {
                if !active.isEmpty || !earlier.isEmpty {
                    Card(title: "Predicted") {
                        CardRow(route: .analysis) {
                            ForEach(Array(active.enumerated()), id: \.offset) { _, p in
                                Text(headline(p)).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            ForEach(Array(earlier.enumerated()), id: \.offset) { _, e in
                                Text(Self.earlierText(e))
                                    .font(.system(size: 13)).foregroundStyle(Theme.text)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Muted(text: "Analysis > Predictions: drivers, confidence, past calls")
                        }
                    }
                }
            } else {
                Card(title: "Predictions", intro: "Risk forecasts from your own history, shown when they reach their alert level.") {
                    if let error { Muted(text: error) }
                    ForEach(Array(active.enumerated()), id: \.offset) { _, p in activeRow(p) }
                    ForEach(Array(earlier.enumerated()), id: \.offset) { _, e in
                        CardRow {
                            Text("Still in effect (\(e["day"] as? String ?? ""), until \(e["until"] as? String ?? ""))")
                                .font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.muted)
                            Text(e["message"] as? String ?? "").font(.system(size: 14)).foregroundStyle(Theme.text)
                                .fixedSize(horizontal: false, vertical: true)
                            if e["confidence"] as? String == "low" { Pill(text: "low confidence", kind: .warn) }
                            if let why = e["confidence_why"] as? String { Muted(text: why) }
                        }
                    }
                    if let q = data["quiet"] as? String { CardRow { Muted(text: q) } }
                    if !all.isEmpty {
                        DisclosureGroup {
                            ForEach(Array(all.enumerated()), id: \.offset) { _, p in trackRow(p) }
                        } label: {
                            Text("Track record and past calls").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.accent)
                        }
                        .padding(.top, 8)
                    }
                }
            }
        }
        .task { await load() }
    }

    private func headline(_ p: [String: Any]) -> String {
        let title = p["title"] as? String ?? ""
        let h = p["horizon_days"] as? Int ?? 0
        return "\(title): \(pct(p["probability"]) ?? (p["level"] as? String ?? "")) in the next \(h) days"
            + (p["confidence"] as? String == "low" ? " (low confidence)" : "")
    }

    private func activeRow(_ p: [String: Any]) -> some View {
        CardRow {
            HStack(spacing: 6) {
                Text(headline(p)).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Pill(text: p["confidence"] as? String == "low" ? "low confidence" : "tested", kind: p["confidence"] as? String == "low" ? .warn : .good)
            if let basis = p["probability_basis"] as? String {
                Muted(text: basis + ((p["base_rate"] as? NSNumber).map { "; usual rate \(pct($0) ?? "")" } ?? ""))
            }
            let drivers = p["drivers"] as? [String] ?? []
            if !drivers.isEmpty {
                Text("Why: " + drivers.joined(separator: ", ")).font(.system(size: 14)).foregroundStyle(Theme.text)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let other = p["other_reasons"] as? [String], !other.isEmpty {
                Muted(text: "Yesterday also had \(other.joined(separator: ", ")), which can do this.")
            }
            ForEach(Array((p["helps"] as? [String] ?? []).enumerated()), id: \.offset) { _, h in
                Text("Tended to help: " + h).font(.system(size: 13)).foregroundStyle(Theme.good)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let why = p["confidence_why"] as? String { Muted(text: why) }
        }
    }

    private func trackRow(_ p: [String: Any]) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(p["title"] as? String ?? "").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text)
                Spacer()
                Pill(text: p["confidence"] as? String == "low" ? "low confidence" : "tested", kind: p["confidence"] as? String == "low" ? .warn : .good)
            }
            Muted(text: Self.todayText(p))
            if let why = p["confidence_why"] as? String { Muted(text: why) }
            let hist = (p["history"] as? [[String: Any]] ?? []).suffix(10).reversed()
            if !hist.isEmpty {
                Text(hist.map { h in
                    let o = h["outcome"] as? String ?? ""
                    let mark = o == "hit" ? "✓" : o == "missed" ? "missed" : "✗"
                    return "\(Self.shortDay(h["day"] as? String ?? "")) \(mark)"
                }.joined(separator: "  ")).font(.system(size: 12).monospacedDigit()).foregroundStyle(Theme.sub)
                    .fixedSize(horizontal: false, vertical: true)
                Muted(text: "✓ alert followed by it · ✗ false alarm · missed: it happened with no alert")
            }
        }
        .padding(.vertical, 8)
        .overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: 1) }
    }

    /// An earlier alert still in effect, marked when its model is low confidence (as on Analysis > Predictions).
    static func earlierText(_ e: [String: Any]) -> String {
        let msg: String = e["message"] as? String ?? ""
        return (e["confidence"] as? String) == "low" ? msg + " (low confidence)" : msg
    }

    /// "Today: 2% (the model, calibrated)" / "Today: no signs" (the body check has no probability unless it flags).
    static func todayText(_ p: [String: Any]) -> String {
        if let v = pct(p["probability"]) {
            let basis: String = p["probability_basis"] as? String ?? ""
            return "Today: \(v) (\(basis))"
        }
        let level: String = p["level"] as? String ?? ""
        return "Today: " + (level == "none" ? "no signs" : level)
    }

    static func shortDay(_ s: String) -> String {
        let p = s.split(separator: "-")
        guard p.count == 3, let m = Int(p[1]), let d = Int(p[2]) else { return s }
        return "\(m)/\(d)"
    }

    private func load() async {
        do {
            let d = try await API(creds: store.creds).rpc("app_predictions")
            data = (try JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
            error = nil
        } catch {
            self.error = APIError.describe(error)
        }
    }
}
