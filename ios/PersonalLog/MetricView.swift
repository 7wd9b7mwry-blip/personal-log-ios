import Charts
import SwiftUI

/// One metric: its chart and stats, what drives it (key metrics), its sweet spots and weekday pattern, what it drives,
/// everything related to it, and the AI's look; each row opens the evidence for that pair.
struct MetricView: View {
    @EnvironmentObject var store: Store
    let r: ReportData
    let id: Int
    @State private var days: [DayValue] = []
    @State private var breaks: [SeriesBreak] = []   // measurement breaks (#2158): stats and trend use the kept side
    @State private var error: String?
    @State private var range = 90
    @State private var allDrivers = false
    @State private var allRelated = false
    @State private var touched: Date?   // where a finger is on the chart
    @State private var weekdaySel: String?   // a finger on the weekday bars
    @State private var picked: DayValue?   // the last day read off the chart (stays after the finger lifts)
    @State private var weighIns: WeighIns?
    @State private var allWeighIns = false
    @State private var strip: DayStrip?   // day_distance_usual: the day over its usual day (idea #324)
    @State private var loaded = false   // the series came back (empty: not in the daily analysis)
    /// open the entity's own page instead when it has one (option A: lab test, muscle, EEG marker); false on the full
    /// view that page's "All" opens (MetricAnalysisPage)
    var redirect = true

    var body: some View {
        if redirect, let m = r.metric(id), let to = EntityPages.home(m.key, name: m.name, id: id) {
            to.destination
        } else {
            page
        }
    }

    @ViewBuilder private var page: some View {
        let m = r.metric(id)
        let key = r.key(id)
        ScrollView {
            LazyVStack(spacing: 14) {
                // AI first (the user: "Let's start with AI summaries at top"), the shared blue bubble
                InsightCard(page: .metric(id))
                Card(title: m?.name, intro: subtitle(m)) { chart(m) }
                if let w = weighIns, !w.readings.isEmpty { weighInsCard(w, m) }
                if let s = strip, s.slots.contains(where: { $0 != nil }) { DayStripCard(s: s, pick: { d in _ = Task { strip = try? await store.dayStrip(d) } }) }
                if let k = m?.key, let page = EntityPages.domain(k, name: m?.name ?? "", id: id) {
                    // the same entity's own page (lab test, urine pad, muscle, headband, ECG), and back from there
                    Card(title: page.card, intro: page.intro) {
                        NavigationLink(value: page.route) {
                            CardRow {
                                HStack {
                                    Label(page.link, systemImage: page.icon).font(.system(size: 14)).foregroundStyle(Theme.accent)
                                    Spacer()
                                    Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold))
                                        .foregroundStyle(Theme.muted.opacity(0.6))
                                }
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                if let k = key { drivers(k, m) }
                let timing = r.timing.filter { $0.target == id }
                if !timing.isEmpty {
                    Card(title: "Timing before bed") {
                        ForEach(timing) { t in
                            CardRow {
                                Text("\(t.habit) \(ReportHome.span(t))").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text)
                                Muted(text: "\(t.helps ? "Better" : "Worse") by " + String(Units.signed(abs(t.typical_effect ?? 0), m?.unit, weightUnit: r.weightUnit).dropFirst())
                                      + " (typically \(t.typical_amount ?? ""), \(t.n_span ?? 0) nights)"
                                      + ReportHome.note(t))
                            }
                        }
                    }
                }
                let drives = r.drives(id)
                if !drives.isEmpty {
                    Card(title: "It drives", intro: "Key metrics this one moves, others held equal. The number: how far each moves, in its usual day-to-day swings (SD), for a usual swing of this one; + helps, − hurts.") {
                        ForEach(drives) { d in
                            CardRow(route: .pair(lever: id, target: d.target)) {
                                HStack {
                                    Text(r.name(d.target)).font(.system(size: 14, weight: .semibold))
                                        .foregroundStyle(Theme.text)
                                    Spacer()
                                    Text(String(format: "%+.2f", ReportData.helpSigned(d))).font(.system(size: 13).monospacedDigit())
                                        .foregroundStyle(d.good == true ? Theme.good : Theme.warn)
                                }
                                Text(r.effectLabel(id, good: d.good) + (d.lag > 0 ? " · the day before" : ""))
                                    .font(.system(size: 12, weight: .semibold)).foregroundStyle(d.good == true ? Theme.good : Theme.warn)
                            }
                        }
                    }
                }
                let related = r.pairs(with: id)
                if !related.isEmpty {
                    Card(title: "Related", intro: "\(related.count) relationships, strongest first, from every method.") {
                        ForEach(allRelated ? related : Array(related.prefix(8))) { p in
                            CardRow(route: .pair(lever: p.other(than: id), target: id)) { PairRow(r: r, p: p, focus: id) }
                        }
                        if related.count > 8 {
                            Button(allRelated ? "Show fewer" : "Show all \(related.count)") { allRelated.toggle() }
                                .font(.system(size: 14)).padding(.top, 8)
                        }
                    }
                }
            }
            .reportPage(pdf: m?.name ?? "Metric")
        }
        .navigationTitle(m?.name ?? "Metric")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            store.prefetch(oneTapAway())
            do { days = try await store.metricSeries(id) } catch { self.error = APIError.describe(error) }
            breaks = store.metricBreaks(id)
            loaded = true
            if (r.metric(id)?.domain ?? "body") == "body" { weighIns = try? await store.weighIns(id) }
            if r.metric(id)?.key == "day_distance_usual" { strip = try? await store.dayStrip() }
        }
    }

    /// Scale metrics: each weigh-in with its context (time, since waking, food / drinks before it...) and whether it
    /// is the day's standard reading (Labs > Scale: which weigh-ins count).
    private func weighInsCard(_ w: WeighIns, _ m: RMetric?) -> some View {
        let uses = ["prefer_standard": "the standard reading when the day has one",
                    "standard_only": "only standard readings",
                    "adjusted": "every reading, adjusted for its context"][w.mode ?? ""] ?? "every reading, averaged per day"
        let shown = allWeighIns ? w.readings : Array(w.readings.prefix(6))
        return Card(title: "Weigh-ins", intro: (w.definition ?? "") + " The analysis uses \(uses) (Labs > Scale).") {
            ForEach(shown) { x in
                CardRow {
                    HStack(alignment: .firstTextBaseline) {
                        Text(x.when).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text)
                        Spacer()
                        Text(Units.format(x.value, m?.unit, weightUnit: r.weightUnit)).font(.system(size: 14).monospacedDigit())
                            .foregroundStyle(Theme.text)
                    }
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        if x.standard {
                            Pill(text: "standard", kind: .good)
                        } else if let why = x.whyNot.first {
                            Pill(text: why, kind: .warn)
                        }
                        Muted(text: x.tags.joined(separator: " · ")).lineLimit(2)
                    }
                }
            }
            if w.readings.count > 6 {
                Button(allWeighIns ? "Show fewer" : "Show all \(w.readings.count)") { allWeighIns.toggle() }
                    .font(.system(size: 14)).padding(.top, 8)
            }
        }
    }

    /// The pages its rows open (as shown before "Show all"): their AI answers are prepared ahead.
    private func oneTapAway() -> [Route] {
        var out: [Route] = []
        if let k = r.key(id) {
            out += k.drivers.filter { $0.factor != true }.prefix(6).map { Route.pair(lever: $0.lever, target: id) }
            out += k.drivers.filter { $0.factor == true }.prefix(5).map { Route.pair(lever: $0.lever, target: id) }
            out += k.curves.map { Route.pair(lever: $0.lever, target: id) }
        }
        out += r.drives(id).map { Route.pair(lever: id, target: $0.target) }
        out += r.pairs(with: id).prefix(8).map { Route.pair(lever: $0.other(than: id), target: id) }
        return out
    }

    private func subtitle(_ m: RMetric?) -> String? {
        var parts: [String] = []
        if let d = m?.domain { parts.append(d.replacingOccurrences(of: "_", with: " ").capitalized) }
        if let g = r.key(id)?.goal { parts.append(g == "min" ? "lower is better" : "higher is better") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    @ViewBuilder
    private func drivers(_ k: RKey, _ m: RMetric?) -> some View {
        let habits = k.drivers.filter { $0.factor != true }
        let linked = k.drivers.filter { $0.factor == true }
        if !habits.isEmpty {
            Card(title: "What drives it", intro: "Each with the others held equal. The number: how far \(m?.name ?? "this") moves, in its usual day-to-day swings (SD), for a usual swing of the lever in the way named; + helps, − hurts.") {
                ForEach(allDrivers ? habits : Array(habits.prefix(6))) { d in driverRow(d) }
                if habits.count > 6 {
                    Button(allDrivers ? "Show fewer" : "Show all \(habits.count)") { allDrivers.toggle() }.font(.system(size: 14)).padding(.top, 8)
                }
            }
        }
        if !linked.isEmpty {
            Card(title: "Moves with it the same day", intro: "Other outcomes that go with it with the rest held equal; which drives which is open.") {
                ForEach(linked.prefix(5)) { d in driverRow(d) }
            }
        }
        if !k.curves.isEmpty {
            Card(title: "Sweet spots") {
                ForEach(k.curves, id: \.self) { c in
                    CardRow(route: .pair(lever: c.lever, target: id)) {
                        Text("\(((c.kind == "peak") == (k.goal != "min")) ? "Best" : "Worst") around "
                             + "\(Units.format(c.vertex, r.metric(c.lever)?.unit, weightUnit: r.weightUnit)) of \(r.name(c.lever))"
                             + (c.lag > 0 ? " (day before)" : "")).font(.system(size: 14)).foregroundStyle(Theme.text)
                        Muted(text: ReportData.chance(c.p ?? 1) + " · other factors held equal")
                    }
                }
            }
        }
        if let w = k.weekday.first { weekday(w) }
    }

    private func driverRow(_ d: REffect) -> some View {
        CardRow(route: .pair(lever: d.lever, target: id)) {
            // + = helps vs usual, with the lever's own direction named ("earlier hurts"), as on the rankings
            HStack {
                Text(r.name(d.lever)).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text)
                Spacer()
                Text(String(format: "%+.2f", ReportData.helpSigned(d))).font(.system(size: 14).monospacedDigit())
                    .foregroundStyle(d.good == true ? Theme.good : Theme.warn)
            }
            HStack(alignment: .firstTextBaseline) {
                Text(r.effectLabel(d.lever, good: d.good)).font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(d.good == true ? Theme.good : Theme.warn)
                Muted(text: (d.lag > 0 ? "the day before" : "same day") + " · \(d.n ?? 0) days")
                Spacer()
                Badge(robust: d.robust)
            }
        }
    }

    @ViewBuilder
    private func chart(_ m: RMetric?) -> some View {
        let cutoff = Calendar.current.date(byAdding: .day, value: -range, to: Date()) ?? Date()
        let shown = days.filter { $0.day >= cutoff }
        let span = SeriesBreak.span(breaks)
        let kept = days.filter { isKept($0.day, span) }
        let (f, label) = Units.axis(m?.unit, values: shown.isEmpty ? [0] : shown.map(\.value), weightUnit: r.weightUnit)
        VStack(alignment: .leading, spacing: 10) {
            // #2168: with a measurement break and no day on the kept side, no headline from the side that doesn't compare
            if let last = kept.last ?? (span.from == nil && span.until == nil ? days.last : nil) {
                HStack(alignment: .firstTextBaseline) {
                    Text(Units.format(last.value, m?.unit, weightUnit: r.weightUnit)).font(.system(size: 24, weight: .semibold)).foregroundStyle(Theme.text)
                    Muted(text: last.day.formatted(.dateTime.month(.abbreviated).day()))
                }
                HStack(spacing: 18) {
                    // the same spans as the range picker: only those the data reaches into, on the kept side of a
                    // measurement break: a span reaching back past an 'after' break folds into one "Since" stat
                    let windows = RangePicker.options(oldest: days.first?.day).filter { d in
                        span.from.map { windowStart(d, span) >= $0 } ?? true
                    }
                    ForEach(windows, id: \.self) { d in
                        let since = windowStart(d, span)
                        stat(d == 365 ? "Year" : "\(d) days", mean(kept.filter { $0.day >= since }[...]), m)
                    }
                    if let from = span.from, windows.count < RangePicker.options(oldest: days.first?.day).count {
                        stat("Since " + utcShort(from), mean(kept[...]), m)
                    }
                }
                if let note = breakNote(span) { Muted(text: note) }
            } else if !days.isEmpty, let note = breakNote(span) {
                Muted(text: "No comparable days yet. " + note)
            } else if let error {
                Muted(text: error)
            } else if loaded {
                // no endless spinner for a metric with no days (lab draws, a marker added today)
                Muted(text: EntityPages.noDays(m?.key ?? ""))
            } else {
                ProgressView()
            }
            RangePicker(days: $range, oldest: days.first?.day)
            // a finger on the chart shows the nearest day's value and date
            let hit = touched.flatMap { t in shown.min { abs($0.day.timeIntervalSince(t)) < abs($1.day.timeIntervalSince(t)) } }
            // the trend over the shown days (measured ones only), x in days since the first
            let keptShown = shown.filter { isKept($0.day, span) }
            let origin = keptShown.first?.day ?? Date()
            let trend = TrendFit.fit(keptShown.filter { !$0.filled }.map { ($0.day.timeIntervalSince(origin) / 86400, $0.value) })
            ChartBox(m?.name ?? "Metric") { big in
                Chart {
                    ForEach(shown) { d in
                        LineMark(x: .value("Day", d.day), y: .value(label, d.value * f), series: .value("Series", "value"))
                            .interpolationMethod(.monotone).foregroundStyle(Theme.accent)
                        if range <= 90 {
                            PointMark(x: .value("Day", d.day), y: .value(label, d.value * f)).symbolSize(12)
                                .foregroundStyle(d.filled || !isKept(d.day, span) ? Color.gray : Theme.accent)
                        }
                    }
                    // a device / definition switch: the step at it isn't a change in me
                    ForEach(breaks.filter { $0.day >= cutoff }, id: \.self) { b in
                        RuleMark(x: .value("Day", b.day))
                            .foregroundStyle(Theme.muted).lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                            .annotation(position: .top, alignment: .leading) {
                                Text("Measurement change").font(.system(size: 9)).foregroundStyle(Theme.muted)
                            }
                    }
                    if let trend {
                        ForEach(Array(trend.points.enumerated()), id: \.offset) { _, p in
                            LineMark(x: .value("Day", origin.addingTimeInterval(p.x * 86400)), y: .value(label, p.y * f),
                                     series: .value("Series", "trend"))
                                .foregroundStyle(trend.color).lineStyle(trend.stroke)
                        }
                    }
                    if let hit {
                        PointMark(x: .value("Day", hit.day), y: .value(label, hit.value * f)).symbolSize(70).foregroundStyle(Theme.accent)
                        ScrubRule(x: hit.day, title: Scrub.utcDay(hit.day),
                                  lines: [ScrubLine(name: m?.name ?? "", value: Units.format(hit.value, m?.unit, weightUnit: r.weightUnit)
                                                    + (hit.filled ? " · filled" : ""))])
                    }
                }
                .chartXSelection(value: $touched)
                .sensoryFeedback(.selection, trigger: hit?.day)
                .onChange(of: touched) { _, t in
                    if let n = Scrub.nearest(shown, at: t, by: { $0.day }) { picked = n }
                }
                .chartYScale(domain: .automatic(includesZero: false))
                .chartYAxisLabel(label)
                .frame(height: big ? nil : 200)
            }
            // tap through: the last day read opens that day's replay
            if let p = picked {
                PickedDayLink(day: Scrub.localDay(utc: p.day),
                              text: Scrub.utcDay(p.day) + " · " + Units.format(p.value, m?.unit, weightUnit: r.weightUnit))
            }
            if let trend {
                let k = range <= 30 ? 1.0 : range <= 90 ? 7.0 : 30.0
                let per = range <= 30 ? "a day" : range <= 90 ? "a week" : "a month"
                TrendCaption(fit: trend, text: trend.caption(
                    change: { Units.format($0 * k, m?.unit, weightUnit: r.weightUnit) },
                    at: { origin.addingTimeInterval($0 * 86400).formatted(.dateTime.month(.abbreviated).day()) },
                    per: per, overTime: true))
            }
        }
    }

    private func stat(_ title: String, _ v: Double?, _ m: RMetric?) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(.system(size: 11)).foregroundStyle(Theme.muted)
            Text(Units.format(v, m?.unit, weightUnit: r.weightUnit)).font(.system(size: 13, weight: .medium).monospacedDigit()).foregroundStyle(Theme.text)
        }
    }

    /// A day on the comparable side of the metric's measurement breaks (#2158).
    private func isKept(_ day: Date, _ span: (from: Date?, until: Date?)) -> Bool {
        (span.from.map { day >= $0 } ?? true) && (span.until.map { day < $0 } ?? true)
    }

    /// The first day of a d-day stat: the last d calendar days, today included (the report's avg_7d is the same days;
    /// day values are UTC-midnight dates, so "now minus d x 24 h" dropped a day after 7 PM ET), or the d days before a
    /// series' 'before' break, where it ended.
    private func windowStart(_ d: Int, _ span: (from: Date?, until: Date?)) -> Date {
        span.until.map { $0.addingTimeInterval(-Double(d) * 86400) } ?? DayParse.lastDays(d)
    }

    /// Says which days the stats count when a measurement break cuts the series.
    private func breakNote(_ span: (from: Date?, until: Date?)) -> String? {
        if let until = span.until {
            let last = until.addingTimeInterval(-86400)
            return "Stats run to \(utcShort(last)): the series changed measurement on \(utcShort(until)), later days don't compare."
        }
        if let from = span.from, (days.first?.day ?? from) < from {
            return "Stats count from \(utcShort(from)): measurement change that day, earlier days don't compare."
        }
        return nil
    }

    /// "Dec 5" for a UTC-midnight day value (local formatting shows the day before in the US).
    private func utcShort(_ d: Date) -> String {
        var f = Date.FormatStyle.dateTime.month(.abbreviated).day()
        f.timeZone = TimeZone(identifier: "UTC") ?? .current
        return d.formatted(f)
    }

    private func mean(_ s: ArraySlice<DayValue>) -> Double? {
        s.isEmpty ? nil : s.map(\.value).reduce(0, +) / Double(s.count)
    }

    /// The scrubbed weekday, marked when it's the best or worst one.
    private func weekdayTitle(_ day: String, _ best: String, _ worst: String) -> String {
        day == best ? day + " (best)" : (day == worst ? day + " (worst)" : day)
    }

    private func weekday(_ w: RWeekday) -> some View {
        let names = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]
        let pts: [(String, Double)] = w.means.enumerated().compactMap { i, v in v.map { (names[i], $0) } }
        return Card(title: "Weekday pattern", intro: "Best on \(names[w.best]), worst on \(names[w.worst]) · " + ReportData.chance(w.p ?? 1)) {
          ChartBox("Weekday pattern") { big in   // full screen like every other chart (app cohesion #305)
            Chart {
                ForEach(pts, id: \.0) { p in
                    BarMark(x: .value("Day", p.0), y: .value("Mean", p.1))
                        .foregroundStyle(p.0 == names[w.best] ? Theme.good : p.0 == names[w.worst] ? Theme.warn : Theme.accent.opacity(0.35))
                }
                if let h = pts.first(where: { $0.0 == weekdaySel }) {
                    ScrubRule(x: h.0, title: weekdayTitle(h.0, names[w.best], names[w.worst]),
                              lines: [ScrubLine(name: "Average", value: Units.format(h.1, r.metric(id)?.unit, weightUnit: r.weightUnit))])
                }
            }
            .chartXSelection(value: $weekdaySel)
            .sensoryFeedback(.selection, trigger: weekdaySel)
            .chartYScale(domain: .automatic(includesZero: false))
            .frame(height: big ? nil : 140)
          }
        }
    }
}

/// One entity, one set of pages that open each other (the user, 2026-12-06: "consistency between similar pages ...
/// we have say this graph page but then we likely have a page for this metric in the context of analysis"): a
/// metric's report page (MetricView: chart, what moves it, AI) opens the entity's own domain page (lab test, urine
/// pad, muscle, headband, ECG), and the domain page opens the report page back (AnalysisLinksSection). Pushed by value
/// (EntityRoute, registered in every tab's stack); option A: a report row for such a metric opens the entity page (home). analysis/out/app_cohesion_2026-12-06.md has the wider plan.
@MainActor
enum EntityPages {
    struct Page {
        let card: String
        let intro: String
        let link: String
        let icon: String
        let route: EntityRoute
    }

    /// Training's muscle names (app_training) for the muscle_* metric keys (Hevy names some muscles differently).
    static let muscleAlias = ["quadriceps": "quads", "upper_back": "back", "lats": "back"]

    /// muscle_* key -> Training muscle from the server (app_catalog 'muscle', analysis.training_muscle); filled by
    /// Store.loadCatalog. The parse below is the fallback before it loads.
    static var muscleByKey: [String: String] = [:]

    /// The training muscle a muscle_* key belongs to: muscle_lower_back_weekly_sets -> "lower back".
    static func muscle(ofKey k: String) -> String? {
        guard k.hasPrefix("muscle_") else { return nil }
        if let m = muscleByKey[k] { return m }
        var s = String(k.dropFirst(7))
        for suf in ["_weekly_sets", "_fatigue", "_heavy", "_volume", "_sets", "_reps"] where s.hasSuffix(suf) {
            s = String(s.dropLast(suf.count))
            break
        }
        return (muscleAlias[s] ?? s).replacingOccurrences(of: "_", with: " ")
    }

    /// The muscle_* key prefixes of a training muscle ("quads" -> muscle_quads_, muscle_quadriceps_).
    static func musclePrefixes(_ name: String) -> [String] {
        let k = name.lowercased().replacingOccurrences(of: " ", with: "_")
        return ["muscle_\(k)_"] + muscleAlias.filter { $0.value == k }.map { "muscle_\($0.key)_" }
    }

    /// The domain page of a metric, if its entity has one.
    static func domain(_ key: String, name: String, id: Int) -> Page? {
        if key.hasPrefix("ecg_") {
            return Page(card: "Recordings", intro: "Each ECG with its strip, beat-by-beat analysis and symptoms logged near it.",
                        link: "ECG recordings", icon: "waveform.path.ecg", route: .ecg)
        }
        if key.hasPrefix("lab_") {
            let test = name.replacingOccurrences(of: " (lab)", with: "")
            return Page(card: "Lab results", intro: "Every result with its reference range and what you took in around each draw; add, edit or delete results there.",
                        link: test + " in Lab results", icon: "cross.vial", route: .lab(name: test, metricId: id))
        }
        if key.hasPrefix("urine_") {
            let pad = String(key.dropFirst(6))
            return Page(card: "Urine strip", intro: "Every home strip and clinic result on the pad's own scale, normal shaded; correct or add one there.",
                        link: "The pad's page", icon: "drop", route: .urine(key: pad))
        }
        if let m = muscle(ofKey: key) {
            return Page(card: "Training", intro: "The muscle's page: recovery, weekly sets against 10-20, time since trained, body composition, strength.",
                        link: m.capitalized + " in Training", icon: "dumbbell", route: .muscle(name: m))
        }
        if key.hasPrefix("sleep_") {
            return Page(card: "Last night", intro: "The latest night against your target, the wake-up's verdict, the last 14 mornings; each night opens.",
                        link: "Last night", icon: "bed.double", route: .night(day: nil))
        }
        if key == "body_weight" {
            return Page(card: "Burn and weight", intro: "The energy model's weight trend against the scale, its typical burn and your surplus / deficit.",
                        link: "Burn and weight", icon: "chart.xyaxis.line", route: .energy)
        }
        if key.hasPrefix("supplement_") || key.hasPrefix("medication_") {
            return Page(card: "Dose", intro: "Its dose and schedule: change or stop it from a date, mark it taken or skipped by day.",
                        link: "Meds & supplements", icon: "pills", route: .doses)
        }
        if key.hasPrefix("eeg_") {
            return Page(card: "Headband", intro: "Recordings by day, scored nights with brain age and the brain health markers.",
                        link: "Headband (EEG)", icon: "brain.head.profile", route: .eeg)
        }
        return nil
    }

    /// Option A: the entities whose own page is the metric's page (a report row opens it; its "All" opens the full
    /// view). Sleep metrics stay report pages: a sleep metric is a series over nights, the night page is one night.
    static func home(_ key: String, name: String, id: Int) -> EntityRoute? {
        if key.hasPrefix("lab_") { return .lab(name: name.replacingOccurrences(of: " (lab)", with: ""), metricId: id) }
        if let m = muscle(ofKey: key) { return .muscle(name: m) }
        if key.hasPrefix("eeg_") { return .eegMetric(id) }
        return nil
    }

    /// What a metric page says when the metric has no days in the daily analysis.
    static func noDays(_ key: String) -> String {
        if key.hasPrefix("lab_") {
            return "Not in the daily analysis: lab draws are months apart, so there are no daily values to chart or to estimate what moves it. The lab page below has every result."
        }
        return "No values in the last year yet. A marker added recently fills in after the next report run."
    }
}

/// A metric's own domain page, pushed by value (every tab's stack registers it): a view-based push under the Log tab's
/// path-based stack misrouted the value links after it (2026-12-06: metric -> muscle -> Analysis -> pair landed back).
enum EntityRoute: Hashable {
    case ecg
    case lab(name: String, metricId: Int)
    case urine(key: String)
    case muscle(name: String)
    case eeg
    case eegNights                 // the scored nights (EEGInsightsView)
    case eegMetric(Int)            // an EEG marker / headband metric's page (EntityPage.swift)
    case analysis(Int)             // a metric's full report view, no redirect (an entity page's "All")
    case night(day: String?)       // one morning (LastNightView; nil: the latest)
    case ecgRecording(source: String, id: String)
    case energy                    // Burn and weight (EnergyTrendView)
    case food                      // the food page (FoodView, riding the tab's stack)
    case foodToday                 // the food day (FoodTodayView)
    case doses                     // the regimen (DosesView)
    case alarms                    // wake-ups (AlarmsView, pushed from Home toolbar, #353)
    case day(Date)                 // a day's replay (local midnight; PickedDayLink)
    case doseDay                   // doses taken / skipped by day (DoseDayView)
    case history                   // any day's log: add, edit (RecentView)
    case levels                    // today's curves (TodayCurvesView)
    case urineReading(Int)         // one strip photo's reading (UrineReadingView)
    case eegContext, brainEngagement, eegFunLab   // the headband's "More" pages (EEGMoreCard)
    case lucidTraining                           // lucid dream training: the spoken training + cue (LucidTrainingView)
    case recs(section: String, title: String)    // a Rankings section (RecsSectionView: habits / food / supplements)
    case supplementRecs                          // Recommendations > Supplements (SupplementDiscoveryView)
    case supplementProducts                      // the exact products taken: doses, price, research dose (#268)
    case mediaRank(String)                       // a media ranking (shows / movies / games)
    case eegRange(from: String, to: String?, title: String)   // a headband day / range (EEGSessionView)
    // detail pages that were sheets (phone request #252: open a page, not a popup)
    case effect(EffectTarget)                    // what a thing helps / hurts (EntityEffectSheet)
    case supplement(Carried<SupplementItem>)     // a Rankings supplement: research, my data, price (SupplementSheet)
    case discovery(Carried<DiscoveryItem>)       // a discovery pick / suggested change (DiscoverySheet)
    case foodHealth(Carried<FoodHealthTarget>)   // a food's health breakdown (FoodHealthSheet)
    case moment(Carried<MomentSeg>)              // one stretch of a play (MomentDetail)
    case lookup(Carried<LookupTarget>)           // a movie / show / game's details (LookupSheet)

    @MainActor @ViewBuilder var destination: some View {
        switch self {
        case .ecg: ECGListView()
        case let .lab(name, id): LabTestDetailView(name: name, metricId: id)
        case let .urine(key): UrinePadDetailView(key: key)
        case let .muscle(name): MusclePage(name: name)
        case .eeg: EEGView()
        case .eegNights: EEGNightsView()
        case let .eegMetric(id): EEGMetricPage(id: id)
        case let .analysis(id): MetricAnalysisPage(id: id)
        case let .night(day): LastNightView(day: day)
        case let .ecgRecording(source, id): ECGDetailView(source: source, id: id)
        case .energy: EnergyTrendView()
        case .food: FoodView(embedded: true)
        case .foodToday: FoodTodayView()
        case .doses: DosesView()
        case .alarms: AlarmsView()
        case let .day(d): DayReplayView(day: d)
        case .doseDay: DoseDayView()
        case .history: RecentView()
        case .levels: TodayCurvesView()
        case let .urineReading(id): UrineReadingView(readingID: id)
        case .eegContext: EEGContextView()
        case .brainEngagement: BrainEngagementView()
        case .eegFunLab: EEGFunLabView()
        case .lucidTraining: LucidTrainingView()
        case let .recs(section, title): RecsSectionView(section: section, title: title)
        case .supplementRecs: SupplementDiscoveryView()
        case .supplementProducts: SupplementProductsView()
        case let .mediaRank(kind): MediaRankView(kind: kind)
        case let .eegRange(from, to, title): EEGSessionView(from: from, to: to, title: title)
        case let .effect(t): EntityEffectSheet(target: t)
        case let .supplement(c): SupplementSheet(item: c.value) { await c.value.saved() }
        case let .discovery(c): DiscoverySheet(item: c.value)
        case let .foodHealth(c): FoodHealthSheet(title: c.value.title, health: c.value.health, servings: c.value.servings)
        case let .moment(c): MomentPage(s: c.value)
        case let .lookup(c): LookupSheet(title: c.value.title, rated: c.value.rated)
        }
    }
}

/// A page's data carried by value in an EntityRoute: equal and hashed by its id alone, so the payload (raw RPC rows,
/// a reload callback) needn't be Hashable.
struct Carried<T>: Hashable {
    let id: String
    let value: T
    static func == (a: Self, b: Self) -> Bool { a.id == b.id }
    func hash(into h: inout Hasher) { h.combine(id) }
}

/// Pushes a page by value onto the tab's own path stack (set by each tab root: pushRoutes). Nil inside a sheet's own
/// stack, where pushPage falls back to a sheet.
private struct PushRouteKey: EnvironmentKey { static let defaultValue: ((EntityRoute) -> Void)? = nil }
extension EnvironmentValues {
    var pushRoute: ((EntityRoute) -> Void)? {
        get { self[PushRouteKey.self] }
        set { self[PushRouteKey.self] = newValue }
    }
}

/// A detail page opened by setting `item`: pushed by value on the tab's stack (a view push under a path stack misroutes
/// the value links pushed after it, #447), then `item` is cleared. With no tab stack to push on, it's a sheet.
private struct PushPage<T>: ViewModifier {
    @Environment(\.pushRoute) private var push
    @Binding var item: T?
    let route: (T) -> EntityRoute
    @State private var fallback: FallbackPage?

    struct FallbackPage: Identifiable { let id = UUID(); let route: EntityRoute }

    func body(content: Content) -> some View {
        content
            .onChange(of: item != nil) { _, set in
                guard set, let i = item else { return }
                item = nil
                if let push { push(route(i)) } else { fallback = FallbackPage(route: route(i)) }
            }
            .sheet(item: $fallback) { f in
                OwnStack { f.route.destination.entityRoutes() }
            }
    }
}

/// A NavigationStack of its own (a sheet's, or a screen shown standalone). Sheets inherit the presenter's environment,
/// so a tab's pushRoute would push pages onto the hidden tab under the sheet (#914): this stack clears it and pushPage
/// opens its pages over the sheet instead. Tab roots with a path use NavigationStack(path:) + pushRoutes($path).
struct OwnStack<Root: View>: View {
    let root: Root
    init(@ViewBuilder root: () -> Root) { self.root = root() }
    var body: some View { NavigationStack { root }.pushRoutes(nil) }
}

extension View {
    /// Opens `item` as its own page (phone request #252: pages, not popups, for details).
    func pushPage<T>(item: Binding<T?>, _ route: @escaping (T) -> EntityRoute) -> some View {
        modifier(PushPage(item: item, route: route))
    }

    /// A tab root stack's push action for pushPage (nil: none, e.g. a sheet's own stack).
    func pushRoutes(_ path: Binding<NavigationPath>?) -> some View {
        environment(\.pushRoute, path.map { p in { (r: EntityRoute) in p.wrappedValue.append(r) } })
    }
}

extension View {
    /// The report and entity pages by value (Route, EntityRoute), for a tab's root stack that has no own registration:
    /// a link pushed by value in a stack that doesn't register its type does nothing. `track` is the tab's usage name
    /// ("Home", "More"): the pushed pages then count as "Home/<kind>" like Log's and Report's do (#590 part 2); a
    /// sheet's own stack passes none.
    @ViewBuilder func entityRoutes(track: String? = nil) -> some View {
        if let track {
            navigationDestination(for: Route.self) { route in LogRouteView(route: route).trackScreen(track + "/" + usageKey(route)) }
                .navigationDestination(for: EntityRoute.self) { $0.destination.trackScreen(track + "/" + usageKey($0)) }
        } else {
            navigationDestination(for: Route.self) { route in LogRouteView(route: route) }
                .navigationDestination(for: EntityRoute.self) { $0.destination }
        }
    }
}

/// A training muscle's page opened from elsewhere (a muscle_* metric page): loads the training model, then the same
/// MuscleDetailView the Training screen opens.
struct MusclePage: View {
    @EnvironmentObject var store: Store
    let name: String
    @StateObject private var training = TrainingModel()

    var body: some View {
        Group {
            if let m = training.muscles.first(where: { ($0["muscle"] as? String) == name }) {
                MuscleDetailView(m: m, range: training.range, parts: training.parts(name), region: training.regionData(forMuscle: name))
            } else if training.loaded {
                List { Text("No sets for \(name) in the last 120 days.").foregroundStyle(.secondary) }.navigationTitle(name.capitalized)
            } else {
                ProgressView()
            }
        }
        .task { await training.load(store.creds) }
    }
}

/// "Analysis" on a domain page: rows opening the report page (chart, what moves it, what it moves, AI) of each metric
/// of the same entity that has days in the analysis; never empty (says why when none has).
struct AnalysisLinksSection: View {
    struct Item: Identifiable, Hashable {
        let id: Int
        let title: String
        var sub: String?
    }
    let items: [Item]?   // nil: still looking
    let none: String
    var title = "Analysis"
    @State private var all = false

    var body: some View {
        Section {
            if let items {
                ForEach(all ? items : Array(items.prefix(3))) { it in
                    // by value: a view push under later value links misrouted; the full view (no redirect back here)
                    NavigationLink(value: EntityRoute.analysis(it.id)) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(it.title)
                            if let s = it.sub { Text(s).font(.caption).foregroundStyle(.secondary) }
                        }
                    }
                }
                if items.count > 3 {
                    Button(all ? "Show fewer" : "All \(items.count)") { all.toggle() }
                }
                if items.isEmpty { Text(none).font(.footnote).foregroundStyle(.secondary) }
            } else {
                ProgressView()
            }
        } header: { Text(title) } footer: {
            if items?.isEmpty == false { Text("Its report page: chart over time, what moves it and what it moves, the AI's look.") }
        }
    }
}

/// app_day_strip (idea #324): a day's 48 half hours (5 AM to 5 AM) and the usual day of its kind it is compared with.
struct DayStrip {
    var day: String
    var kind: String
    var partial: Bool
    var usualDay: String?
    var startHour: Int
    var slots: [String?]
    var usual: [String?]
    var differ: Int
    var compared: Int
    var distance: Double?
}

/// Distance From My Usual Day's page: where the day differed from the usual day, half hour by half hour.
struct DayStripCard: View {
    let s: DayStrip
    let pick: (String) -> Void

    struct Place: Identifiable {
        let key: String
        let label: String
        let color: Color
        var id: String { key }
    }

    static let states: [Place] = [
        Place(key: "asleep", label: "Asleep", color: Color(red: 0.24, green: 0.20, blue: 0.55)),
        Place(key: "Bed", label: "Bed (awake)", color: Color(red: 0.62, green: 0.58, blue: 0.86)),
        Place(key: "Desk", label: "Desk", color: Color(red: 0.0, green: 0.55, blue: 0.55)),
        Place(key: "Living Room", label: "Living Room", color: Color(red: 0.93, green: 0.62, blue: 0.20)),
        Place(key: "Bathroom", label: "Bathroom", color: Color(red: 0.35, green: 0.65, blue: 0.90)),
        Place(key: "Kitchen", label: "Kitchen", color: Color(red: 0.85, green: 0.35, blue: 0.45)),
        Place(key: "away", label: "Away", color: Color(red: 0.55, green: 0.58, blue: 0.62)),
    ]

    static func hourLabel(_ h: Int) -> String {
        if h == 0 { return "12a" }
        if h < 12 { return "\(h)a" }
        return h == 12 ? "12p" : "\(h - 12)p"
    }

    static func color(_ st: String?) -> Color {
        guard let st else { return Theme.line }
        return states.first { $0.key == st }?.color ?? Theme.muted.opacity(0.5)
    }

    private static let iso: DateFormatter = { let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.timeZone = TimeZone(identifier: "America/New_York"); return f }()
    private static let short: DateFormatter = { let f = DateFormatter(); f.dateFormat = "EEE MMM d"; f.timeZone = TimeZone(identifier: "America/New_York"); return f }()

    private func label(_ d: String?) -> String {
        guard let d, let x = Self.iso.date(from: d) else { return d ?? "" }
        return Self.short.string(from: x)
    }

    private func shift(_ n: Int) -> String? {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "America/New_York") ?? .current
        guard let x = Self.iso.date(from: s.day), let y = cal.date(byAdding: .day, value: n, to: x) else { return nil }
        return Self.iso.string(from: y)
    }

    private func row(_ v: [String?]) -> some View {
        HStack(spacing: 1) {
            ForEach(0..<48, id: \.self) { i in
                Rectangle().fill(Self.color(i < v.count ? v[i] : nil)).frame(maxWidth: .infinity).frame(height: 18)
            }
        }
    }

    private var hours: some View {
        HStack(spacing: 0) {
            ForEach(0..<4, id: \.self) { k in
                Text(Self.hourLabel((s.startHour + 6 * k) % 24))
                    .font(.system(size: 11).monospacedDigit()).foregroundStyle(Theme.muted)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    var body: some View {
        let kind = ["wfh": "WFH", "office": "office", "free": "free"][s.kind] ?? s.kind
        let dist = s.distance.map { String(format: "%.0f%% of half hours differ", $0 * 100) } ?? "not compared yet"
        let title: String = s.partial ? "Today vs your usual day" : label(s.day) + " vs your usual day"
        let head: String = "Each half hour from \(s.startHour) AM: asleep, the room you were in, or away; marks under the strip "
        let usualText: String = "where it differed from your usual \(kind) day (the most typical of the 6 weeks before). "
        let tail: String = (s.partial ? " so far" : "") + " (\(s.differ) of \(s.compared))."
        let intro: String = head + usualText + dist + tail
        Card(title: title, intro: intro) {
            VStack(alignment: .leading, spacing: 4) {
                Text(s.partial ? "Today" : label(s.day)).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.sub)
                row(s.slots)
                HStack(spacing: 1) {
                    ForEach(0..<48, id: \.self) { i in
                        let a = i < s.slots.count ? s.slots[i] : nil
                        let b = i < s.usual.count ? s.usual[i] : nil
                        let differs: Bool = a != nil && b != nil && a != b
                        Rectangle().fill(differs ? Theme.warn : Color.clear)
                            .frame(maxWidth: .infinity).frame(height: 4)
                    }
                }
                if s.usualDay != nil {
                    Text("Usual: \(label(s.usualDay))").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.sub)
                    row(s.usual)
                }
                hours
                let shown = Self.states.filter { st in (s.slots + s.usual).contains { $0 == st.key } }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), alignment: .leading)], alignment: .leading, spacing: 4) {
                    ForEach(shown) { st in
                        HStack(spacing: 5) {
                            RoundedRectangle(cornerRadius: 2).fill(st.color).frame(width: 10, height: 10)
                            Text(st.label).font(.system(size: 12)).foregroundStyle(Theme.sub)
                        }
                    }
                }
                .padding(.top, 4)
                HStack {
                    if let d = shift(-1) { Button("‹ Day before") { pick(d) }.font(.system(size: 14)) }
                    Spacer()
                    if !s.partial, let d = shift(1) { Button("Next day ›") { pick(d) }.font(.system(size: 14)) }
                }
                .padding(.top, 6)
            }
        }
    }
}
