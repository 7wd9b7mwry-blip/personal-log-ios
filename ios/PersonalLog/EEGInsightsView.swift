import SwiftUI
import Charts

/// More from the Muse, behind the EEG screen's "More from the headband" card:
///   EEGNightsView    per night: the sleep brain age index against your own nights (up to a 7-night mean) (analysis/eeg_brain_age.py), deep
///                    sleep intensity, spindles, slow waves, onset latency, micro-arousals, REM eye movements, sleep
///                    position (time per position, breathing / SpO2-ratio dips per position), night jaw clenching
///                    (public.app_eeg_nights)
///   EEGContextView   the waking scores by what I was doing (desk, PS5, TV ... from home.device_use) and by hours since
///                    the morning dose, with 90 % intervals; jaw events against the watches' habit episodes
///                    (public.app_eeg_context)
struct EEGMoreCard: View {
    var body: some View {
        Card(title: "More from the headband") {
            link("Nights: brain age, deep sleep, position", .eegNights)
            link("Scores by activity and by dose", .eegContext)
            link("What held your attention: videos, films, games, music, apps", .brainEngagement)
            link("Fun lab: lie detector, mind reader, gestures, telekinesis", .eegFunLab)
            link("Lucid dream training: the spoken practice and the REM cue", .lucidTraining)
        }
    }

    /// by value (EntityRoute): a view push under a path stack misroutes the value links pushed after it
    private func link(_ title: String, _ route: EntityRoute) -> some View {
        NavigationLink(value: route) {
            HStack {
                Text(title).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.accent)
                Spacer()
                Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.muted.opacity(0.6))
            }
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// The sleep brain age as change against your own nights (the median of every scored night), not its level: the Muse's
/// forehead / ear leads barely see spindles and the model was retrained on Sleep-EDF's Fpz-Cz, so the level sits
/// ~+20 years off on this device (2026-12-04/05: +22.2, +21.6) and isn't comparable across devices. Until 5 nights it
/// says "Calibrating"; the rolling mean says how many nights it really has (up to 7). Shared by the nights screen and
/// the brain check trends.
struct BrainAgeCard: View {
    let nights: [[String: Any]]
    @State private var sel: Date?   // a finger on the chart
    @State private var span: ChartSpan = .all
    static let need = 5

    static func median(_ v: [Double]) -> Double? {
        guard !v.isEmpty else { return nil }
        let s = v.sorted()
        return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
    }

    var body: some View {
        // (id, night, index, rolling mean of up to 7 nights, nights in that mean), oldest first
        let raw: [(Date, Double)] = nights.compactMap { n in
            guard let d = EEGNightsView.day(n["night"] as? String), let v = EEGView.num(n["brain_age_index"]) else { return nil }
            return (d, v)
        }.sorted { $0.0 < $1.0 }
        let pts: [(Int, Date, Double, Double, Int)] = raw.enumerated().map { (i, p) -> (Int, Date, Double, Double, Int) in
            let win = raw[max(0, i - 6)...i].map { $0.1 }
            return (i, p.0, p.1, win.reduce(0, +) / Double(win.count), win.count)
        }
        let base = BrainAgeCard.median(raw.map { $0.1 })
        let n = raw.count
        let v2: Bool = (nights.first?["brain_age_model"] as? String) == "banville_muselike"
        Card(title: "Brain age gap, vs your nights",   // one name for it everywhere (app cohesion #310)
             intro: v2
                ? "Brain age from the night's sleep EEG minus your age: Banville 2024's method (Muse's own study), retrained on 1,490 lab nights with Muse-like forehead-to-ear leads; 10.5 years off on average on other people's headband nights. Shown as change against your own nights: your Muse reads a flatter spectrum than the training data, so its level is off by a fixed amount."
                : "Brain age from the night's sleep EEG minus your age (Sun 2019's brain age index), retrained on Sleep-EDF's 78 adults. Shown as change against your own nights: the Muse isn't the training device, so its level is off by a fixed amount.") {
            if pts.isEmpty {
                Muted(text: "No scored night yet: it needs a night of 2 h+ asleep with the headband.")
            } else if let base, let last = pts.last {
                if n < BrainAgeCard.need {
                    Text("Calibrating: \(n) of \(BrainAgeCard.need) nights")
                        .font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text)
                    Muted(text: "Changes against your usual start at \(BrainAgeCard.need) nights.")
                } else {
                    Text(String(format: "%+.1f years vs your usual", last.3 - base) + " (\(last.4)-night mean)")
                        .font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text)
                    Muted(text: String(format: "Last night %+.1f years vs your usual (the median of your %d nights).",
                                       last.2 - base, n))
                }
                let opts = ChartSpan.options(pts.map(\.1))
                let hit = Scrub.nearest(pts, at: sel, by: { $0.1 })
                ChartBox("Brain age gap, vs your nights", span: $span, options: opts) { big in
                    Chart {
                        ForEach(pts, id: \.0) { p in
                            PointMark(x: .value("Night", p.1), y: .value("vs usual", p.2 - base))
                                .foregroundStyle(Theme.accent.opacity(0.45))
                        }
                        if pts.count >= 2 {
                            ForEach(pts, id: \.0) { p in
                                LineMark(x: .value("Night", p.1), y: .value("Mean", p.3 - base))
                                    .foregroundStyle(Theme.accent)
                            }
                        }
                        RuleMark(y: .value("Your usual", 0)).foregroundStyle(Theme.muted.opacity(0.5))
                        if let h = hit {
                            ScrubRule(x: h.1, title: "Night of " + Scrub.day(h.1),
                                      lines: [ScrubLine(name: "Night", value: String(format: "%+.1f years", h.2 - base),
                                                        color: Theme.accent.opacity(0.45)),
                                              ScrubLine(name: "\(h.4)-night mean", value: String(format: "%+.1f years", h.3 - base),
                                                        color: Theme.accent)])
                        }
                    }
                    .chartXAxis {
                        if pts.count <= 8 {   // one tick per night (2 nights printed "Dec 4" four times)
                            AxisMarks(values: pts.map(\.1)) { _ in
                                AxisGridLine()
                                AxisValueLabel(format: .dateTime.month(.abbreviated).day())
                            }
                        } else {
                            AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                                AxisGridLine()
                                AxisValueLabel(format: .dateTime.month(.abbreviated).day())
                            }
                        }
                    }
                    .chartXSelection(value: $sel)
                    .sensoryFeedback(.selection, trigger: hit?.1)
                    .chartWindow($span, options: opts, last: pts.map(\.1).max())
                    .frame(height: big ? nil : 150)
                }
                Muted(text: String(format: "Level on this headband: %+.1f years (median of %d night%@); the level isn't comparable across devices.",
                                   base, n, n == 1 ? "" : "s"))
                    .padding(.top, 4)
            }
        }
    }
}

struct EEGNightsView: View {
    @EnvironmentObject var store: Store
    @State private var nights: [[String: Any]] = []
    @State private var loaded = false
    @State private var error: String?

    static func day(_ s: String?) -> Date? {
        guard let s else { return nil }
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.timeZone = TimeZone(identifier: "America/New_York")
        return f.date(from: String(s.prefix(10)))
    }

    var body: some View {
        ZStack {
            Theme.page.ignoresSafeArea()
            ScrollView {
                LazyVStack(spacing: 14) {
                    if let error { Text(error).font(.footnote).foregroundStyle(.red) }
                    if !loaded {
                        ProgressView().padding(.top, 40)
                    } else {
                        BrainAgeCard(nights: nights)
                        BrainHealthCard()
                        if nights.isEmpty {
                            Card(title: "No nights yet") { Muted(text: "Sleep with the headband on; the night is scored when the session ends.") }
                        }
                        ForEach(Array(nights.prefix(30).enumerated()), id: \.offset) { _, n in nightCard(n) }
                    }
                }
                .reportPage(pdf: nil)
            }
            .refreshable { await load() }
        }
        .navigationTitle("EEG nights")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
    }

    private func load() async {
        do {
            let d = try await API(creds: store.creds).rpc("app_eeg_nights")
            let o = (try JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
            nights = o["nights"] as? [[String: Any]] ?? []
            error = nil
        } catch {
            self.error = APIError.describe(error)
        }
        loaded = true
    }

    private func nightCard(_ n: [String: Any]) -> some View {
        let rows: [(String, String)] = [
            ("Deep sleep intensity (first 90 min)", EEGView.fmt(n["deep_intensity"], "%.2f log µV²")),
            ("Slow waves", EEGView.fmt(n["sw_density"], "%.1f /min") + EEGView.fmt(n["sw_amp"], " · %.0f µV")),
            ("Spindles (N2)", EEGView.fmt(n["spindle_density"], "%.2f /min")),
            ("Fell asleep in", EEGView.fmt(n["sol_min"], "%.0f min")),
            ("Micro-arousals", EEGView.fmt(n["arousal_index"], "%.1f /h")),
            ("REM eye movements", EEGView.fmt(n["rem_em_density"], "%.1f /min")),
            ("Jaw clenching", EEGView.fmt(n["bruxism_index"], "%.1f /h")),
            ("On the back", EEGView.fmt(n["supine_pct"], "%.0f%%") + EEGView.fmt(n["position_changes"], " · %.0f changes")),
            ("Brain age index", EEGView.fmt(n["brain_age_index"], "%+.1f y")),
        ]
        let pos = n["positions"] as? [String: Any] ?? [:]
        return Card(title: "Night of " + (n["night"] as? String ?? "-")) {
            ForEach(rows.filter { $0.1 != "-" }, id: \.0) { r in
                HStack {
                    Text(r.0).font(.system(size: 14)).foregroundStyle(Theme.text)
                    Spacer()
                    Text(r.1).font(.system(size: 14, weight: .semibold)).monospacedDigit().foregroundStyle(Theme.text)
                }
                .padding(.vertical, 2)
            }
            if !pos.isEmpty {
                SubHeader(text: "By sleeping position")
                ForEach(pos.keys.sorted(), id: \.self) { k in
                    let p = pos[k] as? [String: Any] ?? [:]
                    Muted(text: k.capitalized + ": " + EEGView.minutes(EEGView.num(p["min"]))
                          + EEGView.fmt(p["resp"], " · breathing %.0f/min")
                          + EEGView.fmt(p["hr"], " · HR %.0f")
                          + EEGView.fmt(p["spo2_dips_per_h"], " · %.1f SpO2 dips/h"))
                }
                if let r = EEGView.num(n["positional_ratio"]) {
                    Muted(text: String(format: "Dips on the back vs other positions: %.1f×", r)
                          + (r >= 2 ? " (back-dependent: side sleeping would help)" : "")).padding(.top, 2)
                }
            }
        }
    }
}

struct EEGContextView: View {
    @EnvironmentObject var store: Store
    @State private var data: [String: Any] = [:]
    @State private var loaded = false
    @State private var error: String?

    static let scores: [(String, String)] = [("Focus", "focus"), ("Relaxation", "relaxation"), ("Drowsiness", "drowsiness"), ("Workload", "workload")]

    var body: some View {
        ZStack {
            Theme.page.ignoresSafeArea()
            ScrollView {
                LazyVStack(spacing: 14) {
                    if let error { Text(error).font(.footnote).foregroundStyle(.red) }
                    if !loaded {
                        ProgressView().padding(.top, 40)
                    } else {
                        groupCard("By activity", "What the room sensors say you were using (desk chair, PS5, TV …); Other = none of them.",
                                  data["contexts"] as? [[String: Any]] ?? [])
                        groupCard("By time since the morning dose", "Hours after the day's Morning Supplements log.",
                                  data["dose"] as? [[String: Any]] ?? [])
                        habitCard(data["habits"] as? [String: Any] ?? [:])
                    }
                }
                .reportPage(pdf: nil)
            }
            .refreshable { await load() }
        }
        .navigationTitle("Scores by context")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
    }

    private func load() async {
        do {
            let d = try await API(creds: store.creds).rpc("app_eeg_context", json: ["p_days": 90])
            data = (try JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
            error = nil
        } catch {
            self.error = APIError.describe(error)
        }
        loaded = true
    }

    private func groupCard(_ title: String, _ intro: String, _ groups: [[String: Any]]) -> some View {
        Card(title: title, intro: intro + " Mean score 0–100 (50 = your usual) ± 90% interval, clean awake minutes of the last 90 days.") {
            if groups.isEmpty {
                Muted(text: "No scored awake minutes yet.")
            }
            ForEach(Array(groups.enumerated()), id: \.offset) { _, g in
                let sc = g["scores"] as? [String: Any] ?? [:]
                VStack(alignment: .leading, spacing: 3) {
                    Text((g["label"] as? String ?? "-") + " · " + EEGView.minutes(EEGView.num(g["minutes"])))
                        .font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text)
                    Muted(text: EEGContextView.scores.map { (s: (String, String)) -> String in
                        let v = sc[s.1] as? [Any] ?? []
                        let m = v.first.flatMap { EEGView.num($0) }
                        let ci = v.count > 1 ? EEGView.num(v[1]) : nil
                        return s.0 + " " + (m.map { String(format: "%.0f", $0) } ?? "-") + (ci.map { String(format: " ±%.0f", $0) } ?? "")
                    }.joined(separator: " · "))
                }
                .padding(.vertical, 5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: 1) }
            }
        }
    }

    private func habitCard(_ h: [String: Any]) -> some View {
        let ep = EEGView.int(h["episodes"])
        let hit = EEGView.int(h["episodes_with_jaw"])
        let chance = EEGView.num(h["chance_share"])
        return Card(title: "Jaw events and habit episodes",
                    intro: "Do the headband's jaw muscle bursts (TP9 / TP10) line up with the watch's habit episodes (±60 s) while both were on?") {
            Muted(text: "\(ep) watch episodes during headband sessions; \(hit) had a jaw event within a minute"
                  + (chance.map { String(format: " (by chance about %.0f%% would)", $0 * 100) } ?? "") + ".")
            Muted(text: "\(EEGView.int(h["jaw_events"])) awake jaw events, \(EEGView.int(h["bites"])) bite-like; \(EEGView.int(h["bites_near_episode"])) of those near an episode.")
                .padding(.top, 2)
        }
    }
}
