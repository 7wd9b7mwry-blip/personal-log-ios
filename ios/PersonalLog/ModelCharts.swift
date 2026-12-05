import SwiftUI
import Charts

/// The research models as charts (the user, 2026-12-04: "are there any of the research based models ... that would be
/// good to be represented as graphs ... improving live and long term monitoring"; supabase/migrations/..._model_charts.sql):
///   TodayCurvesView     Log > Today > Levels: caffeine and medication levels over today (one-compartment models,
///                       the same as Tonight's sleep and the nightly <drug>_at_bedtime metrics), sleep pressure against
///                       the body clock's threshold (two-process model), melatonin onset (public.app_today_curves)
///   TrainingLoadSection Workouts: Banister fitness / fatigue / form from cardio effort (public.app_training_load)
///   SleepModelCards     Sleep: the body-clock model by night against the heart-rate low point, and the bedroom index
///                       (public.app_sleep_models)
///   EnergyTrendView     Food > Burn and weight trend: the TDEE model's typical burn with its SD, logged intake, the
///                       weight trend against the scale (public.app_energy_trend)
/// Every chart's points are built in plain functions (a big closure in a Chart timed out the type checker before).
enum ModelChart {
    static func num(_ v: Any?) -> Double? { (v as? NSNumber)?.doubleValue }

    /// An ISO timestamp from Postgres (any number of fraction digits).
    static func instant(_ v: Any?) -> Date? {
        guard let s = v as? String else { return nil }
        let plain = s.replacingOccurrences(of: #"\.\d+"#, with: "", options: .regularExpression)
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: plain)
    }

    /// "2026-12-04" (or a timestamp starting with it) -> that day.
    static func day(_ v: Any?) -> Date? {
        guard let s = v as? String, s.count >= 10 else { return nil }
        return LogDay.date(String(s.prefix(10)))
    }

    static func time(_ d: Date) -> String { d.formatted(date: .omitted, time: .shortened) }

    /// Clock hours -> "9:36 PM" (21.6, or -2.4 on a chart around midnight).
    static func clock(_ h: Double) -> String {
        var m = Int((h * 60).rounded()) % 1440
        if m < 0 { m += 1440 }
        let d = Calendar.current.date(bySettingHour: m / 60, minute: m % 60, second: 0, of: Date()) ?? Date()
        return time(d)
    }

    /// Clock hours around midnight for a chart: 21.6 -> -2.4, 4.6 -> 4.6.
    static func aroundMidnight(_ h: Double) -> Double { h >= 15 ? h - 24 : h }

    static func values(_ v: Any?) -> [Double?] {
        guard let a = v as? [Any] else { return [] }
        return a.map { num($0) }
    }

    /// 0.05 -> "5 %"
    static func pct(_ x: Double) -> String { String(format: "%.0f %%", x * 100) }

    /// "1.2", "12", "0.45"
    static func amount(_ v: Double) -> String {
        if v >= 10 { return String(Int(v.rounded())) }
        if v >= 1 { return String(format: "%.1f", v) }
        return String(format: "%.2f", v)
    }
}

struct TimePoint: Identifiable {
    let id: Int
    let t: Date
    let v: Double
}

struct SeriesPoint: Identifiable {
    let id: Int
    let t: Date
    let v: Double
    let series: String
}

/// A shaded range at one time (lo...hi) for one series.
struct BandPoint: Identifiable {
    let id: Int
    let t: Date
    let lo: Double
    let hi: Double
    let series: String
}

// MARK: - Today's curves

/// public.app_today_curves: every 15 min from today 5 AM to 8 AM tomorrow.
struct TodayCurves {
    struct Drug: Identifiable {
        let key: String
        let name: String
        let unit: String
        let values: [Double?]
        /// The same doses at the published half-life range's ends (empty without a range; #213).
        let valuesLo: [Double?]
        let valuesHi: [Double?]
        let halfLifeRange: [Double]
        let now: Double?
        let atBed: Double?
        let atWake: Double?
        let onePeak: Double
        let halfLife: Double
        let source: String?
        let threshold: Double?
        var id: String { key }
        var short: String { name.components(separatedBy: " (").first ?? name }

        static func parse(_ d: [String: Any]) -> Drug {
            Drug(key: d["key"] as? String ?? "", name: d["name"] as? String ?? "", unit: d["unit"] as? String ?? "",
                 values: ModelChart.values(d["values"]), valuesLo: ModelChart.values(d["values_lo"]),
                 valuesHi: ModelChart.values(d["values_hi"]),
                 halfLifeRange: ModelChart.values(d["half_life_range_h"]).compactMap { $0 },
                 now: ModelChart.num(d["now"]),
                 atBed: ModelChart.num(d["at_bed"]), atWake: ModelChart.num(d["at_wake"]),
                 onePeak: ModelChart.num(d["one_dose_peak"]) ?? 1, halfLife: ModelChart.num(d["half_life_h"]) ?? 0,
                 source: d["source"] as? String, threshold: ModelChart.num(d["threshold"]))
        }

        /// "10.5 mg" / "0.45 of a dose"
        func text(_ v: Double) -> String {
            unit == "dose" ? ModelChart.amount(v) + " of a dose" : ModelChart.amount(v) + " " + unit
        }
    }

    var start = Date()
    var stepMin = 15.0
    var count = 0
    var now = Date()
    var bed: Date?
    var wake: Date?
    var drugs: [Drug] = []
    var pressure: [Double?] = []
    var pressureAwake: [Double?] = []
    var threshold: [Double?] = []
    var gate: Date?
    var onsetLo: Double?
    var onsetHi: Double?
    var onsetN = 0
    var dlmo: Date?
    var cbtmin: Date?
    var dimFrom: Date?

    init?(_ j: [String: Any]) {
        guard let s = ModelChart.instant(j["start"]) else { return nil }
        start = s
        stepMin = ModelChart.num(j["step_min"]) ?? 15
        count = (j["n"] as? NSNumber)?.intValue ?? 0
        now = ModelChart.instant(j["now"]) ?? Date()
        bed = ModelChart.instant(j["bed"])
        wake = ModelChart.instant(j["wake"])
        let ds = j["drugs"] as? [[String: Any]] ?? []
        drugs = ds.map { Drug.parse($0) }
        let sl = j["sleep"] as? [String: Any] ?? [:]
        pressure = ModelChart.values(sl["pressure"])
        pressureAwake = ModelChart.values(sl["pressure_awake"])
        threshold = ModelChart.values(sl["threshold"])
        gate = ModelChart.instant(sl["gate"])
        onsetLo = ModelChart.num(sl["onset_lo"])
        onsetHi = ModelChart.num(sl["onset_hi"])
        onsetN = (sl["onset_n"] as? NSNumber)?.intValue ?? 0
        let c = j["clock"] as? [String: Any] ?? [:]
        dlmo = ModelChart.instant(c["dlmo"])
        cbtmin = ModelChart.instant(c["cbtmin"])
        dimFrom = ModelChart.instant(c["dim_from"])
    }

    var end: Date { time(max(count - 1, 0)) }
    var caffeine: Drug? { drugs.first { $0.key == "caffeine" } }
    var meds: [Drug] { drugs.filter { $0.key != "caffeine" } }

    func time(_ i: Int) -> Date { start.addingTimeInterval(Double(i) * stepMin * 60) }

    func index(_ t: Date) -> Int { Int((t.timeIntervalSince(start) / 60 / stepMin).rounded()) }

    func value(_ vals: [Double?], at t: Date) -> Double? {
        let i = index(t)
        guard i >= 0, i < vals.count else { return nil }
        return vals[i]
    }

    func points(_ vals: [Double?]) -> [TimePoint] {
        var out: [TimePoint] = []
        for (i, v) in vals.enumerated() {
            if let v { out.append(TimePoint(id: i, t: time(i), v: v)) }
        }
        return out
    }

    /// The medications as a share of one usual dose's peak (100 %).
    func medPoints() -> [SeriesPoint] {
        var out: [SeriesPoint] = []
        for d in meds where d.onePeak > 0 {
            for (i, v) in d.values.enumerated() {
                if let v { out.append(SeriesPoint(id: out.count, t: time(i), v: v / d.onePeak * 100, series: d.short)) }
            }
        }
        return out
    }

    /// Each medication's half-life range as a band (low / high end, whichever is lower at each time), same scale.
    func medBands() -> [BandPoint] {
        var out: [BandPoint] = []
        for d in meds where d.onePeak > 0 && d.valuesLo.count == d.values.count && d.valuesHi.count == d.values.count {
            for i in d.values.indices {
                if let a = d.valuesLo[i], let b = d.valuesHi[i] {
                    out.append(BandPoint(id: out.count, t: time(i), lo: min(a, b) / d.onePeak * 100,
                                         hi: max(a, b) / d.onePeak * 100, series: d.short))
                }
            }
        }
        return out
    }

    /// Now and tonight's planned bed, on every chart of the screen.
    @ChartContentBuilder
    func markers() -> some ChartContent {
        RuleMark(x: .value("Now", now))
            .foregroundStyle(Theme.text.opacity(0.55))
            .lineStyle(StrokeStyle(lineWidth: 1))
            .annotation(position: .top, alignment: .center) {
                Text("now").font(.system(size: 10)).foregroundStyle(Theme.muted)
            }
        if let bed {
            RuleMark(x: .value("Bed", bed))
                .foregroundStyle(Theme.accent.opacity(0.5))
                .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                .annotation(position: .top, alignment: .center) {
                    Text("bed").font(.system(size: 10)).foregroundStyle(Theme.muted)
                }
        }
    }
}

/// A chart over today's window: hours on the x axis, the window as the domain.
private struct DayAxis: ViewModifier {
    let d: TodayCurves
    func body(content: Content) -> some View {
        content
            .chartXScale(domain: d.start ... d.end)
            .chartXAxis {
                AxisMarks(values: .stride(by: .hour, count: 6)) { _ in
                    AxisGridLine()
                    AxisValueLabel(format: .dateTime.hour())
                }
            }
    }
}

/// Log > Today > Levels.
struct TodayCurvesView: View {
    @EnvironmentObject var store: Store
    @State private var data: TodayCurves?
    @State private var error: String?

    var body: some View {
        ZStack {
            Theme.page.ignoresSafeArea()
            ScrollView {
                LazyVStack(spacing: 14) {
                    if let error, data == nil {
                        Card { Text(error).font(.footnote).foregroundStyle(.red) }
                    }
                    if let d = data {
                        if let c = d.caffeine { CaffeineCurveCard(d: d, caf: c) }
                        if !d.meds.isEmpty { MedsCurveCard(d: d) }
                        SleepPressureCard(d: d)
                    } else if error == nil {
                        Card { Muted(text: "Loading…") }
                    }
                }
                .reportPage(pdf: "Levels today")
            }
            .refreshable { await load() }
        }
        .navigationTitle("Levels today")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
    }

    private func load() async {
        do {
            let raw = try await API(creds: store.creds).rpc("app_today_curves")
            let j = (try JSONSerialization.jsonObject(with: raw) as? [String: Any]) ?? [:]
            data = TodayCurves(j)
            error = data == nil ? "No curves came back." : nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}

struct CaffeineCurveCard: View {
    let d: TodayCurves
    let caf: TodayCurves.Drug

    private var headline: String {
        var parts: [String] = []
        if let n = caf.now { parts.append("\(Int(n.rounded())) mg now") }
        if let b = caf.atBed, let bed = d.bed { parts.append("~\(Int(b.rounded())) mg at bed (\(ModelChart.time(bed)))") }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        let pts = d.points(caf.values)
        let top = pts.map(\.v).max() ?? 0
        let thr = caf.threshold ?? 50
        Card(title: "Caffeine",
             intro: "Caffeine in your body from what you logged, halved every \(Fmt.num(caf.halfLife)) h: the same model as Tonight's sleep. The dashed line is \(Int(thr)) mg at bed, above which your nights had less deep sleep.") {
            Text(headline).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text)
            Chart {
                ForEach(pts) { p in
                    AreaMark(x: .value("Time", p.t), y: .value("mg", p.v))
                        .foregroundStyle(Color.brown.opacity(0.2))
                }
                ForEach(pts) { p in
                    LineMark(x: .value("Time", p.t), y: .value("mg", p.v))
                        .foregroundStyle(Color.brown)
                }
                if top >= thr / 2 {
                    RuleMark(y: .value("At bed", thr))
                        .foregroundStyle(Color.orange.opacity(0.6))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                }
                d.markers()
            }
            .modifier(DayAxis(d: d))
            .frame(height: 140)
        }
    }
}

struct MedsCurveCard: View {
    let d: TodayCurves

    private func line(_ m: TodayCurves.Drug) -> String {
        var parts: [String] = []
        if let n = m.now { parts.append(m.text(n) + " now (" + String(format: "%.0f", n / max(m.onePeak, 0.0001) * 100) + " %)") }
        if let b = m.atBed { parts.append(m.text(b) + " at bed") }
        if let w = m.atWake { parts.append(m.text(w) + " at wake-up") }
        return m.short + ": " + parts.joined(separator: " · ")
    }

    private var sources: String {
        var out: [String] = []
        for m in d.meds {
            var s = m.short + " half-life " + Fmt.num(m.halfLife) + " h"
            if m.halfLifeRange.count == 2 {
                s += " (range " + Fmt.num(m.halfLifeRange[0]) + "-" + Fmt.num(m.halfLifeRange[1]) + " h)"
            }
            if let src = m.source { s += " (" + src + ")" }
            out.append(s)
        }
        return out.joined(separator: "; ")
    }

    var body: some View {
        let pts = d.medPoints()
        let bands = d.medBands()
        Card(title: "Medications",
             intro: "How much of each is in your body, as a share of one usual dose's peak (100 %), from the logged doses and each drug's half-life and time to peak: the same model as the nightly at-bedtime and at-wake numbers. Shaded: the same doses across the published half-life range.") {
            ForEach(d.meds) { m in
                Text(line(m)).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text)
            }
            Chart {
                ForEach(bands) { b in
                    AreaMark(x: .value("Time", b.t), yStart: .value("Low", b.lo), yEnd: .value("High", b.hi))
                        .foregroundStyle(by: .value("Drug", b.series))
                        .opacity(0.18)
                }
                ForEach(pts) { p in
                    LineMark(x: .value("Time", p.t), y: .value("% of a dose's peak", p.v), series: .value("Drug", p.series))
                        .foregroundStyle(by: .value("Drug", p.series))
                }
                RuleMark(y: .value("One dose's peak", 100))
                    .foregroundStyle(Theme.muted.opacity(0.4))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [2, 3]))
                d.markers()
            }
            .modifier(DayAxis(d: d))
            .chartLegend(position: .bottom)
            .frame(height: 170)
            .padding(.top, 6)
            Text(sources).font(.system(size: 11)).foregroundStyle(Theme.muted).padding(.top, 6)
        }
    }
}

struct SleepPressureCard: View {
    let d: TodayCurves

    private var headline: String {
        guard let g = d.gate else { return "Sleep pressure stays under the threshold through the morning" }
        var s = "Sleep comes easiest from ~" + ModelChart.time(g)
        if let bed = d.bed { s += " · planned bed " + ModelChart.time(bed) }
        return s
    }

    private var clockLine: String? {
        guard let m = d.dlmo else { return nil }
        var s = "Melatonin onset ~" + ModelChart.time(m)
        if let c = d.cbtmin { s += ", body-temperature low ~" + ModelChart.time(c) }
        s += " (light model from last night)."
        if let f = d.dimFrom { s += " Dim to 10 lux or less from " + ModelChart.time(f) + ", 3 h before bed (Brown et al. 2022)." }
        return s
    }

    private var bandLine: String? {
        guard let lo = d.onsetLo, let hi = d.onsetHi, d.onsetN > 0 else { return nil }
        return "Shaded: where you fell asleep on your last \(d.onsetN) nights (pressure "
            + String(format: "%.2f to %.2f", lo, hi) + ")."
    }

    var body: some View {
        let s = d.points(d.pressure)
        let aw = d.points(d.pressureAwake)
        let th = d.points(d.threshold)
        let gateY = d.gate.flatMap { d.value(d.pressureAwake, at: $0) }
        Card(title: "Sleep pressure",
             intro: "Sleep pressure (two-process model) builds while you're awake and drains while you sleep, from your Oura sleep and tonight's planned bed. The orange dashes are the body clock's sleep threshold: where pressure crosses it, sleep comes easiest. Faint dots: staying up.") {
            Text(headline).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text)
            Chart {
                if let lo = d.onsetLo, let hi = d.onsetHi {
                    RectangleMark(xStart: .value("From", d.start), xEnd: .value("To", d.end),
                                  yStart: .value("Low", lo), yEnd: .value("High", hi))
                        .foregroundStyle(Theme.accent.opacity(0.08))
                }
                ForEach(th) { p in
                    LineMark(x: .value("Time", p.t), y: .value("Level", p.v), series: .value("Line", "threshold"))
                        .foregroundStyle(Color.orange)
                        .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                }
                ForEach(aw) { p in
                    LineMark(x: .value("Time", p.t), y: .value("Level", p.v), series: .value("Line", "staying up"))
                        .foregroundStyle(Theme.accent.opacity(0.4))
                        .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [2, 3]))
                }
                ForEach(s) { p in
                    LineMark(x: .value("Time", p.t), y: .value("Level", p.v), series: .value("Line", "pressure"))
                        .foregroundStyle(Theme.accent)
                }
                if let g = d.gate, let y = gateY {
                    PointMark(x: .value("Time", g), y: .value("Level", y))
                        .foregroundStyle(Color.orange)
                        .symbolSize(40)
                }
                if let m = d.dlmo, m >= d.start, m <= d.end {
                    RuleMark(x: .value("Melatonin", m))
                        .foregroundStyle(Color.purple.opacity(0.5))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [2, 2]))
                        .annotation(position: .bottom, alignment: .center) {
                            Text("melatonin").font(.system(size: 10)).foregroundStyle(Theme.muted)
                        }
                }
                d.markers()
            }
            .modifier(DayAxis(d: d))
            .chartYScale(domain: 0 ... 1)
            .frame(height: 170)
            if let c = clockLine { Text(c).font(.system(size: 13)).foregroundStyle(Theme.sub).padding(.top, 6) }
            if let b = bandLine { Muted(text: b).padding(.top, 2) }
            Muted(text: "Checked on 101 past nights: pressure at bedtime predicted how fast you fell asleep, deep sleep and HRV no better than hours awake did, so read it as the day's shape. Daan, Beersma & Borbély 1984 (18.2 h build-up, 4.2 h drain).")
                .padding(.top, 2)
        }
    }
}

// MARK: - Training load (Workouts)

struct LoadPoint: Identifiable {
    let id: Int
    let day: Date
    let v: Double
    let what: String
}

/// Workouts: Banister fitness-fatigue on cardio effort, the last 90 days.
struct TrainingLoadSection: View {
    @EnvironmentObject var store: Store
    @State private var days: [[String: Any]] = []
    @State private var loaded = false

    private func series(_ key: String, _ what: String) -> [LoadPoint] {
        var out: [LoadPoint] = []
        for (i, r) in days.enumerated() {
            if let d = ModelChart.day(r["day"]), let v = ModelChart.num(r[key]) {
                out.append(LoadPoint(id: i, day: d, v: v, what: what))
            }
        }
        return out
    }

    private var headline: String {
        guard let last = days.last else { return "" }
        let f = ModelChart.num(last["fitness"]) ?? 0, g = ModelChart.num(last["fatigue"]) ?? 0
        let form = ModelChart.num(last["form"]) ?? 0
        var s = "Fitness \(Int(f.rounded())) · fatigue \(Int(g.rounded())) · form " + String(format: "%+.0f", form)
            + (form >= 0 ? " (rested)" : " (carrying fatigue)")
        if let a = ModelChart.num(last["acwr"]) { s += " · this week " + String(format: "%.2f", a) + "× your 4-week average" }
        return s
    }

    var body: some View {
        let loadPts = series("load", "Daily load")
        let fit = series("fitness", "Fitness (42 d)")
        let fat = series("fatigue", "Fatigue (7 d)")
        let form = series("form", "Form")
        Section {
            if fit.isEmpty {
                Text(loaded ? "No cardio effort yet." : "Loading…").font(.footnote).foregroundStyle(.secondary)
            } else {
                Text(headline).font(.subheadline)
                Chart {
                    ForEach(loadPts) { p in
                        BarMark(x: .value("Day", p.day, unit: .day), y: .value("Load", p.v))
                            .foregroundStyle(Color.gray.opacity(0.3))
                    }
                    ForEach(fit) { p in
                        LineMark(x: .value("Day", p.day), y: .value("Load", p.v), series: .value("Line", p.what))
                            .foregroundStyle(by: .value("Line", p.what))
                    }
                    ForEach(fat) { p in
                        LineMark(x: .value("Day", p.day), y: .value("Load", p.v), series: .value("Line", p.what))
                            .foregroundStyle(by: .value("Line", p.what))
                    }
                }
                .chartForegroundStyleScale(domain: ["Fitness (42 d)", "Fatigue (7 d)"], range: [Color.blue, Color.orange])
                .chartLegend(position: .bottom)
                .frame(height: 170)
                Chart {
                    ForEach(form) { p in
                        AreaMark(x: .value("Day", p.day), y: .value("Form", p.v))
                            .foregroundStyle(Color.green.opacity(0.25))
                    }
                    ForEach(form) { p in
                        LineMark(x: .value("Day", p.day), y: .value("Form", p.v))
                            .foregroundStyle(Color.green)
                    }
                    RuleMark(y: .value("Zero", 0)).foregroundStyle(Theme.muted.opacity(0.5))
                }
                .chartYAxisLabel("Form")
                .frame(height: 80)
            }
        } header: {
            Text("Training load")
        } footer: {
            Text("Cardio effort (TRIMP from heart rate: lifts, walks, workouts) as gray bars. Banister model: fitness = the 42-day weighted load, fatigue = the 7-day, form = fitness minus fatigue. On your first 101 nights neither predicted the next night's HRV, lowest heart rate or readiness (all within chance), so it tracks load, not recovery.")
        }
        .task { await load() }
    }

    private func load() async {
        if let d = try? await API(creds: store.creds).rpc("app_training_load", json: ["p_days": 90]),
           let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
            days = j["days"] as? [[String: Any]] ?? []
        }
        loaded = true
    }
}

// MARK: - Sleep screen: body clock and bedroom

struct ClockPoint: Identifiable {
    let id: Int
    let day: Date
    let h: Double
    let what: String
}

/// Sleep: the body-clock and bedroom cards from one call (public.app_sleep_models, 60 nights).
struct SleepModelCards: View {
    @EnvironmentObject var store: Store
    @State private var data: [String: Any] = [:]
    @State private var error: String?

    var body: some View {
        VStack(spacing: 14) {
            if let error, data.isEmpty {
                Card { Text(error).font(.footnote).foregroundStyle(.red) }
            }
            BodyClockCard(rows: data["clock"] as? [[String: Any]] ?? [],
                          skill: data["clock_skill"] as? [String: Any] ?? [:], loaded: !data.isEmpty)
            BedroomCard(rows: data["bedroom"] as? [[String: Any]] ?? [],
                        skill: data["bedroom_skill"] as? [String: Any] ?? [:], loaded: !data.isEmpty)
        }
        .task { await load() }
    }

    private func load() async {
        do {
            let raw = try await API(creds: store.creds).rpc("app_sleep_models", json: ["p_days": 60])
            data = (try JSONSerialization.jsonObject(with: raw) as? [String: Any]) ?? [:]
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}

struct BodyClockCard: View {
    let rows: [[String: Any]]
    let skill: [String: Any]
    let loaded: Bool

    static let names = ["Melatonin onset (model)", "Temperature low (model)", "Sleep midpoint", "Heart-rate low (measured)"]
    static let colors: [Color] = [Color.purple, Theme.accent, Color.gray, Color.red]

    private func points(_ key: String, _ what: String) -> [ClockPoint] {
        var out: [ClockPoint] = []
        for (i, r) in rows.enumerated() {
            if let d = ModelChart.day(r["day"]), let h = ModelChart.num(r[key]) {
                out.append(ClockPoint(id: i, day: d, h: ModelChart.aroundMidnight(h), what: what))
            }
        }
        return out
    }

    private var headline: String {
        guard let last = rows.last else { return "" }
        var parts: [String] = []
        if let m = ModelChart.num(last["dlmo_h"]) { parts.append("melatonin onset ~" + ModelChart.clock(m)) }
        if let c = ModelChart.num(last["cbtmin_h"]) { parts.append("temperature low ~" + ModelChart.clock(c)) }
        if let h = ModelChart.num(last["hr_low_h"]) { parts.append("heart-rate low " + ModelChart.clock(h)) }
        return "Last night: " + parts.joined(separator: ", ")
    }

    private var skillText: String {
        var out: [String] = []
        let both = skill["hr_trough"] as? [String: Any] ?? [:]
        let sleep = skill["hr_trough_sleep"] as? [String: Any] ?? [:]
        if let a = ModelChart.num(both["rmse_h"]), let b = ModelChart.num(sleep["rmse_h"]) {
            let n = (skill["hr_trough_n"] as? NSNumber)?.intValue ?? 0
            out.append("Checked against the heart-rate low point (\(n) days, held out): with your wake times it misses by "
                       + String(format: "%.2f h", a) + ", vs " + String(format: "%.2f h", b) + " from wake times alone.")
        }
        let mid = skill["next_mid"] as? [String: Any] ?? [:]
        if let s = ModelChart.num(mid["skill"]), let lo = ModelChart.num(mid["lo"]), let hi = ModelChart.num(mid["hi"]) {
            let n = (skill["next_mid_n"] as? NSNumber)?.intValue ?? 0
            out.append("Next night's sleep midpoint: " + ModelChart.pct(s) + " better than your last week's average (90 % CI "
                       + ModelChart.pct(lo) + " to " + ModelChart.pct(hi) + ", \(n) nights).")
        }
        if let since = skill["since_measured"] as? String {
            out.append("Room light measured since " + (ModelChart.day(since)?.formatted(.dateTime.month(.abbreviated).day()) ?? since)
                       + "; before that the light is your usual day by the hour.")
        }
        return out.joined(separator: " ")
    }

    var body: some View {
        let dlmo = points("dlmo_h", Self.names[0])
        let cbt = points("cbtmin_h", Self.names[1])
        let mid = points("mid_h", Self.names[2])
        let hr = points("hr_low_h", Self.names[3])
        Card(title: "Body clock",
             intro: "A light-driven body-clock model (Forger, Jewett & Kronauer 1999) from the light you probably saw (room sensors, phone in bed, daylight when away) gives melatonin onset and the body-temperature low each night. Your heart-rate low point and sleep midpoint are the measured checks.") {
            if dlmo.isEmpty {
                Muted(text: loaded ? "No body-clock nights yet." : "Loading…")
            } else {
                Text(headline).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text)
                Chart {
                    ForEach(dlmo) { p in
                        LineMark(x: .value("Night", p.day), y: .value("Clock", p.h), series: .value("Series", p.what))
                            .foregroundStyle(by: .value("Series", p.what))
                    }
                    ForEach(cbt) { p in
                        LineMark(x: .value("Night", p.day), y: .value("Clock", p.h), series: .value("Series", p.what))
                            .foregroundStyle(by: .value("Series", p.what))
                    }
                    ForEach(mid) { p in
                        PointMark(x: .value("Night", p.day), y: .value("Clock", p.h))
                            .foregroundStyle(by: .value("Series", p.what))
                            .symbolSize(12)
                    }
                    ForEach(hr) { p in
                        PointMark(x: .value("Night", p.day), y: .value("Clock", p.h))
                            .foregroundStyle(by: .value("Series", p.what))
                            .symbolSize(12)
                    }
                }
                .chartForegroundStyleScale(domain: Self.names, range: Self.colors)
                .chartYAxis {
                    AxisMarks(values: [-4.0, 0.0, 4.0, 8.0]) { v in
                        AxisGridLine()
                        AxisValueLabel { Text(ModelChart.clock(v.as(Double.self) ?? 0)) }
                    }
                }
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                        AxisGridLine()
                        AxisValueLabel(format: .dateTime.month(.abbreviated).day())
                    }
                }
                .chartLegend(position: .bottom)
                .frame(height: 200)
                if !skillText.isEmpty { Muted(text: skillText).padding(.top, 6) }
            }
        }
    }
}

struct BedroomCard: View {
    let rows: [[String: Any]]
    let skill: [String: Any]
    let loaded: Bool

    private func points(_ key: String) -> [TimePoint] {
        var out: [TimePoint] = []
        for (i, r) in rows.enumerated() {
            if let d = ModelChart.day(r["night"]), let v = ModelChart.num(r[key]) {
                out.append(TimePoint(id: i, t: d, v: v))
            }
        }
        return out
    }

    static func partName(_ k: String) -> String {
        switch k {
        case "heat": return "Warm air"
        case "cold": return "Cold air"
        case "humid_heat": return "Humid heat"
        case "dry": return "Dry air"
        case "co2": return "CO2"
        case "bed_warm": return "Bed temperature"
        case "light": return "Light"
        case "noise": return "Noise"
        case "pm25": return "Particles"
        case "voc": return "VOC"
        default: return k
        }
    }

    /// The exposure behind a part: "813 ppm", "37 %", "74 °F".
    static func exposure(_ k: String, _ e: [String: Any]) -> String? {
        func n(_ key: String) -> Double? { ModelChart.num(e[key]) }
        switch k {
        case "heat", "cold": return n("air_c").map { String(format: "%.0f °F", $0 * 9 / 5 + 32) }
        case "humid_heat", "dry": return n("rh").map { String(format: "%.0f %%", $0) }
        case "co2": return n("co2").map { String(format: "%.0f ppm", $0) }
        case "bed_warm": return n("bed_c").map { String(format: "%.0f °F", $0 * 9 / 5 + 32) }
        case "light": return n("lux").map { String(format: "%.1f lux", $0) }
        case "noise": return n("noise_db").map { String(format: "%.0f dB", $0) }
        case "pm25": return n("pm25").map { String(format: "%.1f µg/m³", $0) }
        case "voc": return n("voc").map { String(format: "%.0f", $0) }
        default: return nil
        }
    }

    private var lastNight: String? {
        guard let last = rows.last, let r = ModelChart.num(last["research"]) else { return nil }
        var s = "Last night the room cost ~" + String(format: "%.1f", r) + " points of sleep efficiency"
        if let f = ModelChart.num(last["fitted"]) { s += " (" + String(format: "%.1f", f) + " with weights fitted to your nights)" }
        var parts: [(String, Double)] = []
        for (k, v) in last["parts"] as? [String: Any] ?? [:] {
            if let x = ModelChart.num(v), x >= 0.05 { parts.append((k, x)) }
        }
        parts.sort { $0.1 > $1.1 }
        let ex = last["exposures"] as? [String: Any] ?? [:]
        var named: [String] = []
        for p in parts.prefix(3) {
            var one = Self.partName(p.0) + " " + String(format: "%.2f", p.1)
            if let e = Self.exposure(p.0, ex) { one += " (" + e + ")" }
            named.append(one)
        }
        if !named.isEmpty { s += ": " + named.joined(separator: ", ") }
        let missing = (last["missing"] as? [String] ?? []).map { Self.partName($0).lowercased() }
        if !missing.isEmpty { s += ". Not measured: " + missing.joined(separator: ", ") }
        return s + "."
    }

    private var skillText: String? {
        let f = skill["efficiency"] as? [String: Any] ?? [:]
        let r = skill["efficiency_research"] as? [String: Any] ?? [:]
        guard let s = ModelChart.num(f["skill"]), let lo = ModelChart.num(f["lo"]), let hi = ModelChart.num(f["hi"]) else { return nil }
        let n = (skill["n"] as? NSNumber)?.intValue ?? 0
        var t = "Held out over \(n) nights, the fitted weights predicted sleep efficiency " + ModelChart.pct(s)
            + " better than the trend alone (90 % CI " + ModelChart.pct(lo) + " to " + ModelChart.pct(hi) + ")"
        if let rs = ModelChart.num(r["skill"]) { t += "; the research weights alone " + ModelChart.pct(rs) }
        return t + "."
    }

    var body: some View {
        let research = points("research")
        let fitted = points("fitted")
        Card(title: "Bedroom",
             intro: "What the bedroom cost each night in points of sleep efficiency, from temperature, humidity, CO2, light, noise and particles with research dose-response weights (bars); the line uses weights moved by your own nights.") {
            if research.isEmpty {
                Muted(text: loaded ? "No bedroom nights yet." : "Loading…")
            } else {
                if let l = lastNight { Text(l).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text) }
                Chart {
                    ForEach(research) { p in
                        BarMark(x: .value("Night", p.t, unit: .day), y: .value("Efficiency points", p.v))
                            .foregroundStyle(Color.teal.opacity(0.55))
                    }
                    ForEach(fitted) { p in
                        LineMark(x: .value("Night", p.t), y: .value("Efficiency points", p.v))
                            .foregroundStyle(Theme.accent)
                    }
                }
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                        AxisGridLine()
                        AxisValueLabel(format: .dateTime.month(.abbreviated).day())
                    }
                }
                .frame(height: 150)
                .padding(.top, 6)
                if let t = skillText { Muted(text: t).padding(.top, 6) }
            }
        }
    }
}

// MARK: - Energy and weight (Food)

/// Food > Burn and weight trend: the TDEE model over 120 days.
struct EnergyTrendView: View {
    @EnvironmentObject var store: Store
    @State private var rows: [[String: Any]] = []
    @State private var err: [String: Any] = [:]
    @State private var density: String?
    @State private var error: String?
    @State private var loaded = false

    private static let lb = 2.20462

    private func points(_ key: String, scale: Double = 1) -> [TimePoint] {
        var out: [TimePoint] = []
        for (i, r) in rows.enumerated() {
            if let d = ModelChart.day(r["day"]), let v = ModelChart.num(r[key]) {
                out.append(TimePoint(id: i, t: d, v: v * scale))
            }
        }
        return out
    }

    private struct Band: Identifiable {
        let id: Int
        let t: Date
        let lo: Double
        let hi: Double
    }

    private func band() -> [Band] {
        var out: [Band] = []
        for (i, r) in rows.enumerated() {
            if let d = ModelChart.day(r["day"]), let b = ModelChart.num(r["baseline"]) {
                let sd = ModelChart.num(r["sd"]) ?? 0
                out.append(Band(id: i, t: d, lo: b - sd, hi: b + sd))
            }
        }
        return out
    }

    private static func domain(_ vals: [Double], pad: Double) -> ClosedRange<Double> {
        let lo = (vals.min() ?? 0) - pad, hi = (vals.max() ?? 1) + pad
        return lo ... max(hi, lo + 1)
    }

    private func burnDomain(_ base: [TimePoint], _ intake: [TimePoint], _ bands: [Band]) -> ClosedRange<Double> {
        var vals: [Double] = base.map(\.v)
        vals += intake.map(\.v)
        vals += bands.map(\.lo)
        vals += bands.map(\.hi)
        return Self.domain(vals, pad: 100)
    }

    private var burnLine: String {
        guard let last = rows.last, let b = ModelChart.num(last["baseline"]) else { return "" }
        var s = "Typical burn now \(Int(b.rounded())) kcal"
        if let sd = ModelChart.num(last["sd"]) { s += " (± \(Int(sd.rounded())))" }
        let recent = rows.suffix(8).dropLast().compactMap { ModelChart.num($0["intake"]) }
        if !recent.isEmpty {
            s += " · logged intake last 7 days \(Int((recent.reduce(0, +) / Double(recent.count)).rounded())) kcal a day"
        }
        return s
    }

    private var skillLine: String? {
        guard let typical = ModelChart.num(err["typical"]) else { return nil }
        let n = (err["n"] as? NSNumber)?.intValue ?? 0
        var s = "Its 14-day weight-change predictions typically miss by \(Int(typical.rounded())) kcal a day (\(n) tries)"
        if let k = ModelChart.num(err["skill_vs_naive"]) {
            s += ", " + ModelChart.pct(k) + " better than assuming steady weight"
            if let ci = err["skill_vs_naive_ci"] as? [Any], ci.count == 2,
               let lo = ModelChart.num(ci[0]), let hi = ModelChart.num(ci[1]) {
                s += " (90 % CI " + ModelChart.pct(lo) + " to " + ModelChart.pct(hi) + ")"
            }
        }
        s += "."
        if density == "fixed" || density == nil {
            s += " A kg of weight change counts as 7,700 kcal (Hall / Forbes' ~5,600 for your body fat scored worse on the walk-forward check)."
        } else if density == "forbes" {
            s += " A kg of weight change counts as Hall / Forbes' energy density at your body fat (~5,600 kcal)."
        }
        return s
    }

    private var weightLine: String {
        guard let last = rows.last(where: { ModelChart.num($0["trend_kg"]) != nil }),
              let t = ModelChart.num(last["trend_kg"]) else { return "" }
        var s = "Weight trend " + String(format: "%.1f", t * Self.lb) + " lb"
        let past = rows.dropLast(28).last.flatMap { ModelChart.num($0["trend_kg"]) }
        if let p = past, rows.count > 28 {
            s += " (" + String(format: "%+.1f", (t - p) * Self.lb) + " lb over 4 weeks)"
        }
        return s
    }

    var body: some View {
        let trend = points("trend_kg", scale: Self.lb)
        let scale = points("weight_kg", scale: Self.lb)
        let base = points("baseline")
        let intake = points("intake")
        let bands = band()
        ZStack {
            Theme.page.ignoresSafeArea()
            ScrollView {
                LazyVStack(spacing: 14) {
                    if let error, rows.isEmpty {
                        Card { Text(error).font(.footnote).foregroundStyle(.red) }
                    }
                    Card(title: "Weight",
                         intro: "The energy model's weight trend (line) against the scale (dots): it filters the day-to-day water swings out of the weigh-ins.") {
                        if trend.isEmpty {
                            Muted(text: loaded ? "No weight trend yet." : "Loading…")
                        } else {
                            Text(weightLine).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text)
                            Chart {
                                ForEach(scale) { p in
                                    PointMark(x: .value("Day", p.t), y: .value("lb", p.v))
                                        .foregroundStyle(Color.gray.opacity(0.6))
                                        .symbolSize(14)
                                }
                                ForEach(trend) { p in
                                    LineMark(x: .value("Day", p.t), y: .value("lb", p.v))
                                        .foregroundStyle(Theme.accent)
                                }
                            }
                            .chartYScale(domain: Self.domain(trend.map(\.v) + scale.map(\.v), pad: 1))
                            .frame(height: 170)
                        }
                    }
                    Card(title: "Energy burn",
                         intro: "The model's typical daily burn (line, shaded ± 1 SD) worked out from your intake and the weight trend, with the calories you logged (dots).") {
                        if base.isEmpty {
                            Muted(text: loaded ? "No burn estimate yet." : "Loading…")
                        } else {
                            Text(burnLine).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text)
                            Chart {
                                ForEach(bands) { b in
                                    AreaMark(x: .value("Day", b.t), yStart: .value("Low", b.lo), yEnd: .value("High", b.hi))
                                        .foregroundStyle(Theme.accent.opacity(0.12))
                                }
                                ForEach(base) { p in
                                    LineMark(x: .value("Day", p.t), y: .value("kcal", p.v))
                                        .foregroundStyle(Theme.accent)
                                }
                                ForEach(intake) { p in
                                    PointMark(x: .value("Day", p.t), y: .value("kcal", p.v))
                                        .foregroundStyle(Color.orange.opacity(0.7))
                                        .symbolSize(12)
                                }
                            }
                            .chartYScale(domain: burnDomain(base, intake, bands))
                            .frame(height: 170)
                            if let s = skillLine { Muted(text: s).padding(.top, 6) }
                        }
                    }
                }
                .reportPage(pdf: "Burn and weight")
            }
            .refreshable { await load() }
        }
        .navigationTitle("Burn and weight")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
    }

    private func load() async {
        do {
            let raw = try await API(creds: store.creds).rpc("app_energy_trend", json: ["p_days": 120])
            let j = (try JSONSerialization.jsonObject(with: raw) as? [String: Any]) ?? [:]
            rows = j["days"] as? [[String: Any]] ?? []
            err = j["error"] as? [String: Any] ?? [:]
            density = j["energy_density"] as? String
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
        loaded = true
    }
}

/// Sleep: the link to Levels today.
struct LevelsLinkCard: View {
    var body: some View {
        Card(title: "Today's curves") {
            NavigationLink {
                TodayCurvesView()
            } label: {
                HStack {
                    Text("Sleep pressure, caffeine and medication levels")
                        .font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.accent)
                    Spacer()
                    Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.muted.opacity(0.6))
                }
                .padding(.vertical, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }
}
