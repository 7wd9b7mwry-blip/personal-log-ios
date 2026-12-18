import Charts
import SwiftUI

/// Sleep in one place (feature request #118): what was spread over three tabs on one screen.
///   Last night        hours vs the target, in bed / asleep / up, what the smart wake did (LastNight.swift).
///   Tonight's sleep   the projected hours, tomorrow's wake-up, the same-day forecast and what to do by when
///                     (TonightSleepSection as a card; public.app_tonight). It was the Log tab's first section.
///   Timing before bed every "x h before bed" lever of the report (it was a card on Report > Analysis).
///   Predictions       the risk forecasts with their track record (public.app_predictions; also on Analysis).
///   EEG headband      the Muse S Athena's live signal, sensor contact and past sessions (EEGView.swift).
///   Today's curves    link to Levels today (sleep pressure, caffeine, medications); Body clock (light model vs the
///                     heart-rate low point) and Bedroom (sleep-environment index) by night (ModelCharts.swift).
/// Reached from the Log tab's Today block (its Sleep row) and from Report > Analysis (the Sleep card, which keeps the
/// top 3 timing levers in place and links here). Route.sleep in both tabs' stacks.
struct SleepView: View {
    @EnvironmentObject var store: Store
    @State private var reload = 0

    var body: some View {
        ZStack {
            Theme.page.ignoresSafeArea()
            ScrollView {
                LazyVStack(spacing: 14) {
                    LastNightLinkCard().id(reload)   // last night vs the target, the smart wake's verdict (LastNight.swift)
                    TonightSleepSection(card: true).id(reload)
                    LevelsLinkCard()   // today's sleep pressure, caffeine and medication curves (ModelCharts.swift)
                    SleepModelCards().id(reload)   // body clock by night, bedroom index (public.app_sleep_models)
                    LatePhoneCard().id(reload)   // 23:00-05:00 phone & system-app drain + quiet wind-down guard (#1718)
                    if let r = store.report {
                        TimingBeforeBedCard(r: r)
                    } else {
                        Card(title: "Timing before bed") {
                            Muted(text: store.reportError ?? "Loading the analysis…")
                        }
                    }
                    PredictionsCard().id(reload)
                    EEGLinkCard().id(reload)   // the Muse headband: live signal, contact, sessions (EEGView.swift)
                }
                .reportPage(pdf: "Sleep")
            }
            .refreshable {
                reload += 1
                await store.refreshReport()
            }
        }
        .navigationTitle("Sleep")
        .navigationBarTitleDisplayMode(.inline)
        .task { if store.report == nil { await store.refreshReport() } }
    }
}

/// Sleep: late-night phone & self-system bedtime drain tracker + quiet wind-down guard (#1718, public.app_late_phone).
struct LatePhoneCard: View {
    @EnvironmentObject var store: Store
    @State private var data: [String: Any] = [:]
    @State private var error: String?
    @State private var sel: Date?

    private struct DayRow: Identifiable {
        let id: String
        let day: Date
        let total: Double
        let sys: Double
        let afterMid: Double
        let lastOpen: Double?
        var other: Double { max(0, total - sys) }
    }

    private func num(_ x: Any?) -> Double? { (x as? NSNumber)?.doubleValue }
    private func iv(_ x: Any?) -> Int? { (x as? NSNumber)?.intValue }

    private var rows: [DayRow] {
        (data["days"] as? [[String: Any]] ?? []).compactMap { r in
            guard let s = r["day"] as? String, let d = ModelChart.day(s),
                  let tot = num(r["late_min"]) else { return nil }
            return DayRow(id: s, day: d, total: tot, sys: num(r["self_system_min"]) ?? 0,
                          afterMid: num(r["after_midnight_min"]) ?? 0, lastOpen: num(r["last_open_clock_h"]))
        }.sorted { $0.day < $1.day }
    }

    private func clock24(_ h: Double) -> String {
        ModelChart.clock(h >= 24 ? h - 24 : h)
    }

    private func systemLine(_ sum: [String: Any]) -> String? {
        guard let sys = num(sum["avg_self_system_min"]), let share = num(sum["self_system_share_pct"]) else { return nil }
        var line = "System apps: \(Int(sys.rounded())) min/night (\(Int(share.rounded())) % of late time)"
        if let lastH = num(sum["avg_last_open_clock_h"]) {
            line += " · avg last open " + clock24(lastH)
        }
        return line
    }

    private func latestLine(_ lat: DayRow) -> String {
        var line = "Latest (\(Scrub.day(lat.day))): \(Int(lat.total.rounded())) min total · \(Int(lat.sys.rounded())) min system"
        if let lo = lat.lastOpen { line += " · last open " + clock24(lo) }
        return line
    }

    var body: some View {
        let pts = rows
        let sum = data["summary"] as? [String: Any] ?? [:]
        let qh = data["quiet_hours"] as? [String: Any] ?? [:]
        let hit = Scrub.nearest(pts, at: sel, by: { $0.day })
        Card(title: "Late-night phone (23:00–05:00)",
             intro: "Tracks nightly screen time after 11 PM, split between system apps (AI + Log) and everything else.") {
            if let error, data.isEmpty {
                Text(error).font(.footnote).foregroundStyle(.red)
            } else if pts.isEmpty {
                Muted(text: data.isEmpty ? "Loading…" : "No late-night phone sessions in this window.")
            } else {
                if let avg = num(sum["avg_late_min"]), let mid = num(sum["avg_after_midnight_min"]),
                   let pct = num(sum["pct_past_0030"]), let n0 = iv(sum["nights_past_0030"]),
                   let nAll = iv(sum["n_days"]) {
                    Text("30 d avg \(Int(avg.rounded())) min/night · \(Int(mid.rounded())) min after midnight · \(Int(pct.rounded())) % past 12:30 AM (\(n0)/\(nAll))")
                        .font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text)
                }
                if let sysTxt = systemLine(sum) {
                    Muted(text: sysTxt)
                }
                if let lat = pts.last {
                    Muted(text: latestLine(lat))
                }
                ChartBox("Late-night phone") { big in
                    Chart {
                        ForEach(pts) { r in
                            BarMark(x: .value("Night", r.day, unit: .day), y: .value("Minutes", r.sys))
                                .foregroundStyle(by: .value("Source", "System apps"))
                            BarMark(x: .value("Night", r.day, unit: .day), y: .value("Minutes", r.other))
                                .foregroundStyle(by: .value("Source", "Other apps"))
                        }
                        if let h = hit {
                            ScrubRule(x: h.day, title: Scrub.day(h.day), lines: [
                                ScrubLine(name: "Total", value: "\(Int(h.total.rounded())) min", color: Theme.text),
                                ScrubLine(name: "System apps", value: "\(Int(h.sys.rounded())) min", color: Theme.accent),
                                ScrubLine(name: "After midnight", value: "\(Int(h.afterMid.rounded())) min", color: .orange),
                            ])
                        }
                    }
                    .chartForegroundStyleScale(domain: ["System apps", "Other apps"], range: [Theme.accent, Color.orange.opacity(0.7)])
                    .chartLegend(position: .bottom)
                    .chartXAxis {
                        AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                            AxisGridLine()
                            AxisValueLabel(format: .dateTime.month(.abbreviated).day())
                        }
                    }
                    .chartYAxisLabel("min")
                    .chartXSelection(value: $sel)
                    .sensoryFeedback(.selection, trigger: hit?.day)
                    .frame(height: big ? nil : 160)
                }
                if let s = qh["start"] as? String, let e = qh["end"] as? String, let mp = iv(qh["max_priority"]) {
                    Muted(text: "Quiet wind-down guard active: \(s)–\(e) holds routine nudges above priority \(mp).")
                        .padding(.top, 4)
                }
            }
        }
        .task { await load() }
    }

    private func load() async {
        do {
            let raw = try await API(creds: store.creds).rpc("app_late_phone", json: ["p_days": 30])
            data = (try JSONSerialization.jsonObject(with: raw) as? [String: Any]) ?? [:]
            error = nil
        } catch {
            self.error = "Late-night phone: \(APIError.describe(error))"
        }
    }
}

/// The report's timing levers ("Coffee 6–8 h before bed: sleep score worse …"), strongest first; a tier most rows
/// share is said once over the list (Tier.common), the others keep theirs. Each row opens its outcome's metric page.
struct TimingBeforeBedCard: View {
    let r: ReportData
    var limit = 50

    var body: some View {
        let shown = Array(r.timing.prefix(limit)), ct = Tier.common(shown.map(\.tier))
        Card(title: "Timing before bed",
             intro: ct.map { c in Tier.header(c, count: shown.filter { $0.tier == c }.count, of: shown.count) }) {
            if shown.isEmpty {
                Muted(text: "No timing lever in this report yet: it needs the habit logged on enough nights at different times.")
            }
            ForEach(shown) { t in TimingBeforeBedRow(r: r, t: t, common: ct) }
            if r.timing.count > shown.count {
                Muted(text: "Strongest \(shown.count) of \(r.timing.count).").padding(.top, 6)
            }
        }
    }
}

/// One timing lever (as the Analysis card showed it before #118).
struct TimingBeforeBedRow: View {
    let r: ReportData
    let t: RTiming
    var common: String?

    var body: some View {
        CardRow(route: .metric(t.target)) {
            Text("\(t.habit) \(ReportHome.span(t))").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text)
            Muted(text: "\(r.name(t.target)) \(t.helps ? "better" : "worse"): "
                  + "\(Units.signed(t.typical_effect ?? 0, r.metric(t.target)?.unit, weightUnit: r.weightUnit))"
                  + " · typically \(t.typical_amount ?? "")"
                  + (t.tier.map { $0 == "likely" || $0 == common ? "" : " · \(Tier.words($0))" } ?? "")
                  + ReportHome.note(t))
        }
    }
}

/// Report > Analysis: the Sleep card (#118) in place of the Timing before bed card: its top 3 levers stay here, the
/// rest with tonight's sleep and the predictions on the Sleep screen.
struct SleepLinkCard: View {
    let r: ReportData

    var body: some View {
        let top = Array(r.timing.prefix(3)), ct = Tier.common(r.timing.prefix(10).map(\.tier))
        Card(title: "Sleep", intro: "Tonight's sleep, the timing levers before bed and the predictions, on one screen.") {
            ForEach(top) { t in TimingBeforeBedRow(r: r, t: t, common: ct) }
            CardRow(route: .sleep) {
                Text(r.timing.count > top.count
                     ? "Tonight's sleep, all \(r.timing.count) timing levers, predictions"
                     : "Tonight's sleep and predictions")
                    .font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.accent)
            }
        }
    }
}

/// Report routes pushed inside the Log tab's stack (the Sleep screen and its metric rows); the Report tab's stack has
/// its own destinations (ReportView).
struct LogRouteView: View {
    @EnvironmentObject var store: Store
    let route: Route

    var body: some View {
        switch route {
        case .sleep: SleepView()
        case .analysis: AnalysisView()
        case .weekChanges: WeekChangesView()
        default:
            ZStack {
                Theme.page.ignoresSafeArea()
                if let r = store.report {
                    switch route {
                    case let .metric(id): MetricView(r: r, id: id)
                    case let .pair(lever, target): PairView(r: r, lever: lever, target: target)
                    case let .suggestion(t): SuggestionView(r: r, t: t)
                    case .browse: BrowseView(r: r)
                    case let .entity(g): EntityView(r: r, g: g)
                    case let .focus(f): FocusReportView(r: r, focus: f)
                    case let .causal(f): CausalMapView(report: f)
                    default: EmptyView()
                    }
                } else {
                    Muted(text: store.reportError ?? "Loading the analysis…")
                }
            }
            .task { if store.report == nil { await store.refreshReport() } }
        }
    }
}
