import SwiftUI
import Charts

/// The research models as charts (the user, 2026-12-04: "are there any of the research based models ... that would be
/// good to be represented as graphs ... improving live and long term monitoring"; supabase/migrations/..._model_charts.sql):
///   TodayCurvesView     Log > Today > Levels: caffeine and medication levels over today (one-compartment models,
///                       the same as Tonight's sleep and the nightly <drug>_at_bedtime metrics), sleep pressure against
///                       the body clock's threshold (two-process model), melatonin onset (public.app_today_curves)
///   TrainingLoadSection Workouts: Banister fitness / fatigue / form, cardio and lifting load stacked (public.app_training_load)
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

/// #1759: one evening-caffeine rule for the food sheet's guard and the caffeine card: 3:30 PM to 4 AM is evening; what's
/// left at bed decays at the drug's half-life to tonight's predicted bedtime (11:30 PM without one).
enum EveningCaffeine {
    static let cutoffText = "3:30 PM"

    static func isEvening(_ at: Date) -> Bool {
        let c = Calendar.current.dateComponents([.hour, .minute], from: at)
        let h = c.hour ?? 0, m = c.minute ?? 0
        return h > 15 || (h == 15 && m >= 30) || h < 4
    }

    /// `bed` counts only when it's later the same night (a backdated log keeps the 11:30 PM default).
    static func hoursToBed(from at: Date, bed: Date?) -> Double {
        if let bed, bed > at, bed.timeIntervalSince(at) < 20 * 3600 { return bed.timeIntervalSince(at) / 3600 }
        let cal = Calendar.current
        if cal.component(.hour, from: at) < 4 { return 0 }
        var comps = cal.dateComponents([.year, .month, .day], from: at)
        comps.hour = 23; comps.minute = 30
        let b = cal.date(from: comps) ?? at.addingTimeInterval(4 * 3600)
        return max(0, b.timeIntervalSince(at) / 3600)
    }

    static func left(_ mg: Double, hours: Double, halfLife: Double) -> Double {
        mg * pow(0.5, hours / (halfLife > 0 ? halfLife : 5))
    }
}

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
    var clockNote: String?
    var clockGated = false
    /// public.app_today_curves 'gate_skill': the gate's held-out check on sleep latency (#2238); false = not borne out
    /// yet (nil on an older payload: no claim either way).
    var gateBorneOut: Bool?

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
        clockNote = c["note"] as? String
        clockGated = (c["gated"] as? Bool) ?? false
        gateBorneOut = (j["gate_skill"] as? [String: Any])?["borne_out"] as? Bool
    }

    var end: Date { time(max(count - 1, 0)) }
    /// Caffeine and the medications on one chart (phone request #117: caffeine belongs with them; 100 % = 100 mg).
    var meds: [Drug] { drugs }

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
            self.error = APIError.describe(error)
        }
    }
}

struct MedsCurveCard: View {
    let d: TodayCurves
    @State private var sel: Date?   // a finger on the chart

    /// Each medication at a time: the amount and its share of one dose's peak.
    private func tipLines(_ t: Date) -> [ScrubLine] {
        var out: [ScrubLine] = []
        for m in d.meds where m.onePeak > 0 {
            if let v = d.value(m.values, at: t) {
                out.append(ScrubLine(name: m.short, value: m.text(v) + " (" + String(format: "%.0f", v / m.onePeak * 100) + " %)",
                                     color: Theme.muted))
            }
        }
        return out
    }

    private func line(_ m: TodayCurves.Drug) -> String {
        var parts: [String] = []
        if let n = m.now { parts.append(m.text(n) + " now (" + String(format: "%.0f", n / max(m.onePeak, 0.0001) * 100) + " %)") }
        if let b = m.atBed {
            var t = m.text(b) + " at bed"
            if let thr = m.threshold, b >= thr { t += " (over \(Int(thr)) mg)" }
            parts.append(t)
        }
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
            if m.key == "caffeine" {
                s += " (100 % = 100 mg; above \(Int(m.threshold ?? 50)) mg at bed your nights had less deep sleep; the same model as Tonight's sleep)"
            }
            out.append(s)
        }
        return out.joined(separator: "; ")
    }

    var body: some View {
        let pts = d.medPoints()
        let bands = d.medBands()
        let hitT = Scrub.nearest(pts, at: sel, by: { $0.t })?.t
        Card(title: "Caffeine & medications",
             intro: "How much of each is in your body, as a share of one usual dose's peak (100 %), from the logged doses and each drug's half-life and time to peak: the same model as the nightly at-bedtime and at-wake numbers. Shaded: the same doses across the published half-life range.") {
            ForEach(d.meds) { m in
                Text(line(m)).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text)
            }
            ChartBox("Caffeine & medications") { big in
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
                    if let t = hitT {
                        ScrubRule(x: t, title: Scrub.time(t), lines: tipLines(t))
                    }
                }
                .modifier(DayAxis(d: d))
                .chartXSelection(value: $sel)
                .sensoryFeedback(.selection, trigger: hitT)
                .chartLegend(position: .bottom)
                .frame(height: big ? nil : 170)
            }
            .padding(.top, 6)
            if let caff = d.meds.first(where: { $0.key == "caffeine" }) {
                caffeineSwapNote(caff)
            }
            Text(sources).font(.system(size: 11)).foregroundStyle(Theme.muted).padding(.top, 6)
        }
    }

    /// #1720: Live bedtime caffeine cutoff + evening Zero-Coke (+34 mg) what-if using the 5 h half-life curve.
    @ViewBuilder
    private func caffeineSwapNote(_ caff: TodayCurves.Drug) -> some View {
        let cutoff = caff.threshold ?? 50.0
        let hoursToBed = EveningCaffeine.hoursToBed(from: d.now, bed: d.bed)
        let projectedAtBed = caff.atBed ?? EveningCaffeine.left(caff.now ?? 0, hours: hoursToBed, halfLife: caff.halfLife)
        let cokeAddAtBed = EveningCaffeine.left(34, hours: hoursToBed, halfLife: caff.halfLife)
        let afterCoke = projectedAtBed + cokeAddAtBed
        // #1759: the heading's colour follows its own words; the Coke what-if line warns for itself
        let warn = projectedAtBed >= cutoff

        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: warn ? "moon.zzz.fill" : "checkmark.circle.fill")
                    .foregroundStyle(warn ? .orange : .green)
                Text(projectedAtBed >= cutoff
                     ? "Projected \(Int(projectedAtBed.rounded())) mg at bed (over \(Int(cutoff)) mg cutoff)"
                     : "On track: ~\(Int(projectedAtBed.rounded())) mg at bed (under \(Int(cutoff)) mg cutoff)")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(warn ? .orange : .green)
            }
            if hoursToBed <= 10 {
                Text("Evening swap: +1 Coke Zero now (34 mg) adds ~\(Int(cokeAddAtBed.rounded())) mg at bed (→ ~\(Int(afterCoke.rounded())) mg). Caffeine-Free Coke Zero or water adds 0 mg.")
                    .font(.system(size: 11))
                    .foregroundStyle(afterCoke >= cutoff ? Color.orange : Theme.muted)
            } else {
                Text("Pre-cutoff window: \(EveningCaffeine.cutoffText) is the evening caffeine cutoff (~34 mg Coke Zero after it still carries ~12–24 mg at bedtime).")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.muted)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background((warn ? Color.orange : Color.green).opacity(0.08))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .padding(.top, 8)
    }
}

struct SleepPressureCard: View {
    let d: TodayCurves
    @State private var sel: Date?   // a finger on the chart

    /// The selection snapped to the 15-min grid.
    private func snap(_ t: Date?) -> Date? {
        guard let t, d.count > 0 else { return nil }
        return d.time(min(max(d.index(t), 0), d.count - 1))
    }

    private func tipLines(_ t: Date) -> [ScrubLine] {
        var out: [ScrubLine] = []
        if let v = d.value(d.pressure, at: t) {
            out.append(ScrubLine(name: "Pressure", value: String(format: "%.2f", v), color: Theme.accent))
        }
        if let v = d.value(d.pressureAwake, at: t) {
            out.append(ScrubLine(name: "Staying up", value: String(format: "%.2f", v), color: Theme.accent.opacity(0.4)))
        }
        if let v = d.value(d.threshold, at: t) {
            out.append(ScrubLine(name: "Threshold", value: String(format: "%.2f", v), color: Color.orange))
        }
        return out
    }

    private var headline: String {
        guard let g = d.gate else { return "Sleep pressure stays under the threshold through the morning" }
        var s = d.gateBorneOut == false
            ? "Model's easiest-sleep guess ~" + ModelChart.time(g) + ", not yet borne out by your sleep latency"
            : "Sleep comes easiest from ~" + ModelChart.time(g)
        if let bed = d.bed { s += " · planned bed " + ModelChart.time(bed) }
        return s
    }

    private var clockLine: String? {
        guard let m = d.dlmo else { return nil }
        var s = "Melatonin onset ~" + ModelChart.time(m)
        if let c = d.cbtmin { s += ", body-temperature low ~" + ModelChart.time(c) }
        if let note = d.clockNote, !note.isEmpty {
            s += " (\(note))."
        } else {
            s += " (light model from last night)."
        }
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
        let hitT = snap(sel)
        Card(title: "Sleep pressure",
             intro: "Sleep pressure (two-process model) builds while you're awake and drains while you sleep, from your sleep and tonight's planned bed. The orange dashes are the body clock's sleep threshold: where pressure crosses it, sleep comes easiest. Faint dots: staying up.") {
            Text(headline).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text)
            ChartBox("Sleep pressure") { big in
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
                    if let t = hitT {
                        ScrubRule(x: t, title: Scrub.time(t), lines: tipLines(t))
                    }
                }
                .modifier(DayAxis(d: d))
                .chartXSelection(value: $sel)
                .sensoryFeedback(.selection, trigger: hitT)
                .chartYScale(domain: 0 ... 1)
                .frame(height: big ? nil : 170)
            }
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

/// Workouts: Banister fitness-fatigue on cardio effort: the last 3 months shown, a year to scroll back through.
struct TrainingLoadSection: View {
    @EnvironmentObject var store: Store
    @State private var days: [[String: Any]] = []
    @State private var loaded = false
    @State private var span: ChartSpan = .quarter
    @State private var sel: Date?      // a finger on either chart
    @State private var weekSel: Date?  // a finger on the by-week bars
    @State private var picked: Date?   // the last day read (opens that day)
    @State private var loadNote: String?   // Labs training_load_model: which load the chart uses
    @State private var weeks: [[String: Any]] = []   // Monday weeks: cardio / lifting in TRIMP units
    @State private var unitsNote: String?

    private static func whole(_ v: Double) -> String { String(Int(v.rounded())) }

    /// The scrubbed week on the by-week bars: its cardio and lifting load.
    private func weekLines(_ week: Date, _ pts: [LoadPoint]) -> [ScrubLine] {
        var out: [ScrubLine] = []
        for p in pts where p.day == week {
            let isLift: Bool = p.what == "Lifting load"
            out.append(ScrubLine(name: isLift ? "Lifting" : "Cardio", value: Self.whole(p.v),
                                 color: isLift ? Color.purple : Color.gray))
        }
        return out
    }

    /// The scrubbed day on the load chart: its load, fitness and fatigue.
    private func loadLines(_ day: Date, _ loadPts: [LoadPoint], _ fit: [LoadPoint], _ fat: [LoadPoint]) -> [ScrubLine] {
        var out: [ScrubLine] = []
        if let p = Scrub.at(loadPts, day, within: 43200, by: { $0.day }) {
            out.append(ScrubLine(name: "Cardio", value: Self.whole(p.v), color: Color.gray))
        }
        if let p = Scrub.at(series("lifting", "Lifting load"), day, within: 43200, by: { $0.day }), p.v > 0 {
            out.append(ScrubLine(name: "Lifting", value: Self.whole(p.v), color: Color.purple))
        }
        if let p = Scrub.at(fit, day, within: 43200, by: { $0.day }) {
            out.append(ScrubLine(name: "Fitness", value: Self.whole(p.v), color: Color.blue))
        }
        if let p = Scrub.at(fat, day, within: 43200, by: { $0.day }) {
            out.append(ScrubLine(name: "Fatigue", value: Self.whole(p.v), color: Color.orange))
        }
        return out
    }

    private func series(_ key: String, _ what: String, idOffset: Int = 0) -> [LoadPoint] {
        var out: [LoadPoint] = []
        for (i, r) in days.enumerated() {
            if let d = ModelChart.day(r["day"]), let v = ModelChart.num(r[key]) {
                out.append(LoadPoint(id: idOffset + i, day: d, v: v, what: what))
            }
        }
        return out
    }

    /// The last 12 Monday weeks, cardio and lifting stacked.
    private func weekSeries() -> [LoadPoint] {
        var out: [LoadPoint] = []
        for (i, w) in weeks.suffix(12).enumerated() {
            guard let d = ModelChart.day(w["week"]) else { continue }
            if let v = ModelChart.num(w["cardio"]) { out.append(LoadPoint(id: 2 * i, day: d, v: v, what: "Cardio load")) }
            if let v = ModelChart.num(w["lifting"]) { out.append(LoadPoint(id: 2 * i + 1, day: d, v: v, what: "Lifting load")) }
        }
        return out
    }

    /// Units of the two bar series, which load drives fitness / fatigue (Labs), and what the model is.
    private var footerText: String {
        var s = ""
        if let u = unitsNote { s += "Bars: cardio gray, lifting purple. " + u + " " }
        if let n = loadNote {
            s += "Fitness / fatigue use " + n.replacingOccurrences(of: "Load: ", with: "") + "."
        } else {
            s += "Fitness / fatigue use the heart-rate TRIMP only (Labs: training load models)."
        }
        s += " Banister model: fitness = the 42-day weighted load, fatigue = the 7-day, form = fitness minus fatigue. On your first 101 nights neither predicted the next night's HRV, lowest heart rate or readiness (all within chance), so it tracks load, not recovery."
        return s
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
        let loadPts = series("cardio", "Cardio load")
        let liftPts = series("lifting", "Lifting load", idOffset: 1_000_000)   // unique ids in the stacked ForEach
        let weekPts = weekSeries()
        let fit = series("fitness", "Fitness (42 d)")
        let fat = series("fatigue", "Fatigue (7 d)")
        let form = series("form", "Form")
        let opts = ChartSpan.options(fit.map(\.day))
        let last = fit.last?.day
        let hit = Scrub.nearest(fit, at: sel, by: { $0.day })
        Section {
            if fit.isEmpty {
                Text(loaded ? "No cardio effort yet." : "Loading…").font(.footnote).foregroundStyle(.secondary)
            } else {
                Text(headline).font(.subheadline)
                ChartBox("Training load", span: $span, options: opts) { big in
                    Chart {
                        ForEach(loadPts + liftPts) { p in   // stacked: cardio, then lifting on top
                            BarMark(x: .value("Day", p.day, unit: .day), y: .value("Load", p.v))
                                .foregroundStyle(by: .value("Line", p.what))
                        }
                        ForEach(fit) { p in
                            LineMark(x: .value("Day", p.day), y: .value("Load", p.v), series: .value("Line", p.what))
                                .foregroundStyle(by: .value("Line", p.what))
                        }
                        ForEach(fat) { p in
                            LineMark(x: .value("Day", p.day), y: .value("Load", p.v), series: .value("Line", p.what))
                                .foregroundStyle(by: .value("Line", p.what))
                        }
                        if let h = hit {
                            ScrubRule(x: h.day, title: Scrub.day(h.day), lines: loadLines(h.day, loadPts, fit, fat))
                        }
                    }
                    .chartForegroundStyleScale(domain: ["Cardio load", "Lifting load", "Fitness (42 d)", "Fatigue (7 d)"],
                                               range: [Color.gray.opacity(0.35), Color.purple.opacity(0.5), Color.blue, Color.orange])
                    .chartLegend(position: .bottom)
                    .chartXSelection(value: $sel)
                    .sensoryFeedback(.selection, trigger: hit?.day)
                    .chartWindow($span, options: opts, last: last)
                    .frame(height: big ? nil : 170)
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
                        if let h = Scrub.nearest(form, at: sel, by: { $0.day }) {
                            ScrubRule(x: h.day, title: Scrub.day(h.day),
                                      lines: [ScrubLine(name: "Form", value: String(format: "%+.0f", h.v), color: Color.green)])
                        }
                    }
                    .chartYAxisLabel("Form")
                    .chartXSelection(value: $sel)
                    .chartWindow($span, options: opts, last: last)
                    .frame(height: big ? 140 : 80)
                }
                if let t = picked {
                    PickedDayLink(day: t, text: Scrub.day(t))
                }
                if !weekPts.isEmpty {
                    Text("By week").font(.caption).foregroundStyle(.secondary)
                    let weekHit = Scrub.nearest(weekPts, at: weekSel, by: { $0.day.addingTimeInterval(3.5 * 86400) })
                    Chart {
                        ForEach(weekPts) { p in
                            BarMark(x: .value("Week", p.day, unit: .weekOfYear), y: .value("Load", p.v))
                                .foregroundStyle(by: .value("Load", p.what))
                        }
                        if let h = weekHit {
                            ScrubRule(x: h.day.addingTimeInterval(3.5 * 86400), title: "Week of " + Scrub.day(h.day),
                                      lines: weekLines(h.day, weekPts))
                        }
                    }
                    .chartForegroundStyleScale(domain: ["Cardio load", "Lifting load"],
                                               range: [Color.gray.opacity(0.5), Color.purple.opacity(0.6)])
                    .chartLegend(.hidden)
                    .chartXSelection(value: $weekSel)
                    .sensoryFeedback(.selection, trigger: weekHit?.day)
                    .frame(height: 90)
                }
            }
        } header: {
            Text("Training load")
        } footer: {
            Text(footerText)
        }
        .onChange(of: sel) { _, t in
            if let n = Scrub.nearest(fit, at: t, by: { $0.day }) { picked = n.day }
        }
        .task { await load() }
    }

    private func load() async {
        // a year: 3 months shown (as before), the rest a scroll back
        if let d = try? await API(creds: store.creds).rpc("app_training_load", json: ["p_days": 365]),
           let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
            days = j["days"] as? [[String: Any]] ?? []
            loadNote = (j["load_kind"] as? String) == "combined" ? (j["load_note"] as? String) : nil
            weeks = j["weeks"] as? [[String: Any]] ?? []
            unitsNote = j["units_note"] as? String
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
            self.error = APIError.describe(error)
        }
    }
}

struct BodyClockCard: View {
    let rows: [[String: Any]]
    let skill: [String: Any]
    let loaded: Bool
    @State private var span: ChartSpan = .all
    @State private var sel: Date?   // a finger on the chart

    /// The scrubbed night: each series' clock time that night.
    private func tipLines(_ day: Date, _ all: [[ClockPoint]]) -> [ScrubLine] {
        var out: [ScrubLine] = []
        for (i, pts) in all.enumerated() {
            if let p = Scrub.at(pts, day, within: 43200, by: { $0.day }) {
                out.append(ScrubLine(name: Self.names[i], value: ModelChart.clock(p.h), color: Self.colors[i]))
            }
        }
        return out
    }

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
            if lo <= 0 {
                out.append("Sleep pressure uses your 7-night sleep midpoint average until the light model beats it.")
            }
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
        let dates = (dlmo + cbt + mid + hr).map(\.day)
        let opts = ChartSpan.options(dates)
        let hitDay = Scrub.nearest(dates, at: sel, by: { $0 })
        Card(title: "Body clock",
             intro: "A light-driven body-clock model (Forger, Jewett & Kronauer 1999) from the light you probably saw (room sensors, phone in bed, daylight when away) gives melatonin onset and the body-temperature low each night. Your heart-rate low point and sleep midpoint are the measured checks.") {
            if dlmo.isEmpty {
                Muted(text: loaded ? "No body-clock nights yet." : "Loading…")
            } else {
                Text(headline).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text)
                ChartBox("Body clock", span: $span, options: opts) { big in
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
                        if let d = hitDay {
                            ScrubRule(x: d, title: Scrub.day(d), lines: tipLines(d, [dlmo, cbt, mid, hr]))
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
                    .chartXSelection(value: $sel)
                    .sensoryFeedback(.selection, trigger: hitDay)
                    .chartWindow($span, options: opts, last: dates.max())
                    .frame(height: big ? nil : 200)
                }
                if !skillText.isEmpty { Muted(text: skillText).padding(.top, 6) }
            }
        }
    }
}

struct BedroomCard: View {
    let rows: [[String: Any]]
    let skill: [String: Any]
    let loaded: Bool
    @State private var span: ChartSpan = .all
    @State private var sel: Date?   // a finger on the chart

    private func points(_ key: String) -> [TimePoint] {
        var out: [TimePoint] = []
        for (i, r) in rows.enumerated() {
            if let d = ModelChart.day(r["night"]), let v = ModelChart.num(r[key]) {
                out.append(TimePoint(id: i, t: d, v: v))
            }
        }
        return out
    }

    /// Nights with some sensor terms unmeasured (#4144): night -> the parts not measured.
    private var partial: [Date: [String]] {
        var out: [Date: [String]] = [:]
        for r in rows {
            let m = r["missing"] as? [String] ?? []
            if !m.isEmpty, let d = ModelChart.day(r["night"]) { out[d] = m }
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
        var s = "Last night's bedroom estimate: ~" + String(format: "%.1f", r) + " sleep-efficiency points"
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

    /// The scrubbed night: the research cost and the fitted one, in sleep-efficiency points.
    private func bedroomLines(_ h: TimePoint, _ fitted: [TimePoint], _ partial: [Date: [String]]) -> [ScrubLine] {
        var out = [ScrubLine(name: "Research", value: String(format: "%.1f pts", h.v), color: Color.teal)]
        if let f = Scrub.at(fitted, h.t, within: 43200, by: { $0.t }) {
            out.append(ScrubLine(name: "Fitted", value: String(format: "%.1f pts", f.v), color: Theme.accent))
        }
        if let m = partial[h.t] {
            out.append(ScrubLine(name: "Not measured", value: m.map { Self.partName($0).lowercased() }.joined(separator: ", "),
                                 color: Theme.muted))
        }
        return out
    }

    private var skillText: String? {
        var parts: [String] = []
        if let note = skill["skill_note"] as? String, !note.isEmpty { parts.append(note) }
        let f = skill["efficiency"] as? [String: Any] ?? [:]
        let r = skill["efficiency_research"] as? [String: Any] ?? [:]
        if let s = ModelChart.num(f["skill"]), let lo = ModelChart.num(f["lo"]), let hi = ModelChart.num(f["hi"]) {
            let n = (skill["n"] as? NSNumber)?.intValue ?? 0
            var t = "Held out over \(n) nights, the fitted weights predicted sleep efficiency " + ModelChart.pct(s)
                + " better than the trend alone (90 % CI " + ModelChart.pct(lo) + " to " + ModelChart.pct(hi) + ")"
            if let rs = ModelChart.num(r["skill"]) { t += "; the research weights alone " + ModelChart.pct(rs) }
            parts.append(t + ".")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    var body: some View {
        let research = points("research")
        let fitted = points("fitted")
        let opts = ChartSpan.options(research.map(\.t))
        let hit = Scrub.nearest(research, at: sel, by: { $0.t })
        let partial = self.partial
        Card(title: "Bedroom",
             intro: "Expert-weight estimate of how much the bedroom affected sleep each night (temperature, humidity, CO2, light, noise and particles; bars = research dose-response weights, faded bars = nights with some of these not measured, line = weights fitted to your nights).") {
            if research.isEmpty {
                Muted(text: loaded ? "No bedroom nights yet." : "Loading…")
            } else {
                if let l = lastNight { Text(l).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text) }
                ChartBox("Bedroom", span: $span, options: opts) { big in
                    Chart {
                        ForEach(research) { p in
                            BarMark(x: .value("Night", p.t, unit: .day), y: .value("Efficiency points", p.v))
                                .foregroundStyle(Color.teal.opacity(partial[p.t] == nil ? 0.55 : 0.22))
                        }
                        ForEach(fitted) { p in
                            LineMark(x: .value("Night", p.t), y: .value("Efficiency points", p.v))
                                .foregroundStyle(Theme.accent)
                        }
                        if let h = hit {
                            ScrubRule(x: h.t, title: "Night of " + Scrub.day(h.t), lines: bedroomLines(h, fitted, partial))
                        }
                    }
                    .chartXAxis {
                        AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                            AxisGridLine()
                            AxisValueLabel(format: .dateTime.month(.abbreviated).day())
                        }
                    }
                    .chartXSelection(value: $sel)
                    .sensoryFeedback(.selection, trigger: hit?.t)
                    .chartWindow($span, options: opts, last: research.last?.t)
                    .frame(height: big ? nil : 150)
                }
                .padding(.top, 6)
                if let t = skillText { Muted(text: t).padding(.top, 6) }
            }
        }
    }
}

// MARK: - Energy and weight (Food)

/// Food > Burn and weight trend: the TDEE model, the last 120 days shown (as before) and a year to scroll back
/// through; a finger on any chart reads that day on all of them (burn +- SD, logged intake, the difference, weight
/// trend vs the scale), and the last day read opens that day.
struct EnergyTrendView: View {
    @EnvironmentObject var store: Store
    @State private var rows: [[String: Any]] = []
    @State private var err: [String: Any] = [:]
    @State private var density: String?
    @State private var error: String?
    @State private var loaded = false
    @State private var span: ChartSpan = .fourMonths
    // one selection per chart (the user: "Don't have all graphs be responsive for one click at once. It makes page laggy.")
    @State private var selW: Date?      // a finger on the weight chart
    @State private var selB: Date?      // ... the burn chart
    @State private var selN: Date?      // ... the surplus / deficit chart
    @State private var picked: Date?    // the last day read
    @State private var netMode = "daily"   // the balance card: each day, or the running total over the range

    private static let lb = 2.20462
    private static let spans: [ChartSpan] = [.month, .quarter, .fourMonths, .year, .all]

    /// One day of the model with everything the charts show (weights in lb).
    private struct EDay {
        let t: Date
        let burn: Double?
        let sd: Double?
        let intake: Double?
        let trend: Double?
        let scale: Double?
    }

    /// Logged intake minus the typical burn on one day, and the running total from the range's first day.
    private struct Net: Identifiable {
        let id: Int
        let t: Date
        let v: Double
        let total: Double
    }

    private func eDays() -> [EDay] {
        var out: [EDay] = []
        for r in rows {
            guard let d = ModelChart.day(r["day"]) else { continue }
            out.append(EDay(t: d, burn: ModelChart.num(r["baseline"]), sd: ModelChart.num(r["sd"]),
                            intake: ModelChart.num(r["intake"]),
                            trend: ModelChart.num(r["trend_kg"]).map { $0 * Self.lb },
                            scale: ModelChart.num(r["weight_kg"]).map { $0 * Self.lb }))
        }
        return out
    }

    /// Days with both a logged intake and a burn estimate, from `since` on (today left out: it's still being logged).
    private func nets(_ all: [EDay], since: Date?) -> [Net] {
        var out: [Net] = []
        var total = 0.0
        let today = LogDay.today()
        for e in all {
            if let since, e.t < since { continue }
            guard e.t < today, let b = e.burn, let n = e.intake else { continue }
            total += n - b
            out.append(Net(id: out.count, t: e.t, v: n - b, total: total))
        }
        return out
    }

    private static func kcal(_ v: Double) -> String { Int(v.rounded()).formatted() + " kcal" }

    private static func signedKcal(_ v: Double) -> String {
        (v >= 0 ? "+" : "−") + Int(abs(v).rounded()).formatted() + " kcal"
    }

    /// kcal per lb of weight change, as the model counts it (Labs > Food: energy density).
    private var kcalPerLb: Double { (density == "forbes" ? 5600.0 : 7700.0) / Self.lb }

    private func weightLines(_ e: EDay) -> [ScrubLine] {
        var out: [ScrubLine] = []
        if let t = e.trend { out.append(ScrubLine(name: "Trend", value: String(format: "%.1f lb", t), color: Theme.accent)) }
        if let w = e.scale { out.append(ScrubLine(name: "Scale", value: String(format: "%.1f lb", w), color: Color.gray)) }
        return out
    }

    private func burnLines(_ e: EDay) -> [ScrubLine] {
        var out: [ScrubLine] = []
        if let b = e.burn {
            out.append(ScrubLine(name: "Burn", value: Self.kcal(b) + (e.sd.map { " ± " + Int($0.rounded()).formatted() } ?? ""),
                                 color: Theme.accent))
        }
        if let n = e.intake {
            out.append(ScrubLine(name: "Logged", value: Self.kcal(n), color: Color.orange))
            if let b = e.burn {
                out.append(ScrubLine(name: n - b >= 0 ? "Surplus" : "Deficit", value: Self.signedKcal(n - b),
                                     color: n - b >= 0 ? Theme.warn : Theme.good))
            }
        }
        return out
    }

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
        let all = eDays()
        let opts = ChartSpan.options(all.map(\.t), from: Self.spans)
        let last = all.last?.t
        let hitW = Scrub.nearest(all, at: selW, by: { $0.t })
        let hitB = Scrub.nearest(all, at: selB, by: { $0.t })
        // the balance card's running total starts at the range's first day (All: the first day loaded)
        let since: Date? = span.shown(opts).days.flatMap { d in last.map { $0.addingTimeInterval(-d * 86400) } }
        let net = nets(all, since: netMode == "running" ? since : nil)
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
                            ChartBox("Weight", span: $span, options: opts) { big in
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
                                    if let h = hitW {
                                        ScrubRule(x: h.t, title: Scrub.day(h.t), lines: weightLines(h))
                                    }
                                }
                                .chartYScale(domain: Self.domain(trend.map(\.v) + scale.map(\.v), pad: 1))
                                .chartXSelection(value: $selW)
                                .sensoryFeedback(.selection, trigger: hitW?.t)
                                .chartWindow($span, options: opts, last: last)
                                .frame(height: big ? nil : 170)
                            }
                            // the weight metric's report view: every weigh-in, what moves it, the AI's look
                            CardRow(route: .metric(50)) {
                                Text("Weight: weigh-ins and what moves it").font(.system(size: 14)).foregroundStyle(Theme.accent)
                            }
                        }
                    }
                    Card(title: "Energy burn",
                         intro: "The model's typical daily burn (line, shaded ± 1 SD) worked out from your intake and the weight trend, with the calories you logged (dots).") {
                        if base.isEmpty {
                            Muted(text: loaded ? "No burn estimate yet." : "Loading…")
                        } else {
                            Text(burnLine).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text)
                            ChartBox("Energy burn", span: $span, options: opts) { big in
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
                                    if let h = hitB {
                                        ScrubRule(x: h.t, title: Scrub.day(h.t), lines: burnLines(h))
                                    }
                                }
                                .chartYScale(domain: burnDomain(base, intake, bands))
                                .chartXSelection(value: $selB)
                                .chartWindow($span, options: opts, last: last)
                                .frame(height: big ? nil : 170)
                            }
                            if let t = picked, let e = all.first(where: { $0.t == t }) {
                                PickedDayLink(day: t, text: Scrub.day(t) + (e.intake.map { " · logged " + Self.kcal($0) } ?? ""))
                            }
                            if let s = skillLine { Muted(text: s).padding(.top, 6) }
                        }
                    }
                    if !base.isEmpty {
                        balanceCard(net, opts: opts, all: all)
                    }
                }
                .reportPage(pdf: "Burn and weight")
            }
            .refreshable { await load() }
        }
        .onChange(of: selB) { _, t in
            if let n = Scrub.nearest(all, at: t, by: { $0.t }) { picked = n.t }
        }
        .navigationTitle("Burn and weight")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
    }

    /// Logged intake minus the typical burn: each day (green under, amber over), or the running total over the range,
    /// set against what the weight trend did over the same days.
    @ViewBuilder
    private func balanceCard(_ net: [Net], opts: [ChartSpan], all: [EDay]) -> some View {
        let netHit = Scrub.nearest(net, at: selN, by: { $0.t })
        let running = netMode == "running"
        Card(title: "Surplus and deficit",
             intro: "Logged intake minus the model's typical burn, on days with food logged (today left out). A day with food missing from the log reads as a deficit.") {
            PickerRow(label: "Show", selection: $netMode, options: [("daily", "Each day"), ("running", "Running total over the range")])
            if net.isEmpty {
                Muted(text: "No days with both a logged intake and a burn estimate in this range.")
            } else {
                ChartBox("Surplus and deficit", span: $span, options: opts) { big in
                    Chart {
                        if running {
                            ForEach(net) { p in
                                AreaMark(x: .value("Day", p.t), y: .value("kcal", p.total))
                                    .foregroundStyle(Theme.accent.opacity(0.12))
                                LineMark(x: .value("Day", p.t), y: .value("kcal", p.total))
                                    .foregroundStyle(Theme.accent)
                            }
                        } else {
                            ForEach(net) { p in
                                BarMark(x: .value("Day", p.t, unit: .day), y: .value("kcal", p.v))
                                    .foregroundStyle(p.v >= 0 ? Color.orange.opacity(0.7) : Theme.good.opacity(0.7))
                            }
                        }
                        RuleMark(y: .value("Zero", 0)).foregroundStyle(Theme.muted.opacity(0.5))
                        if let h = netHit {
                            ScrubRule(x: h.t, title: Scrub.day(h.t), lines: netLines(h, running: running))
                        }
                    }
                    .chartXSelection(value: $selN)
                    .chartWindow($span, options: running ? [] : opts, last: net.last?.t)
                    .frame(height: big ? nil : 150)
                }
                Muted(text: balanceText(net, running: running, all: all)).padding(.top, 6)
            }
        }
    }

    private func netLines(_ h: Net, running: Bool) -> [ScrubLine] {
        let day = ScrubLine(name: h.v >= 0 ? "Surplus" : "Deficit", value: Self.signedKcal(h.v),
                            color: h.v >= 0 ? Theme.warn : Theme.good)
        if !running { return [day] }
        return [ScrubLine(name: "Running total", value: Self.signedKcal(h.total), color: Theme.accent), day]
    }

    /// The range's sum in kcal and lb, against the weight trend's change over the same days.
    private func balanceText(_ net: [Net], running: Bool, all: [EDay]) -> String {
        guard let first = net.first, let lastNet = net.last else { return "" }
        let sum = lastNet.total
        var s = "Since " + Scrub.day(first.t)
        if !running { s += " (all loaded)" }
        s += ": " + Self.signedKcal(sum)
        s += " over \(net.count) logged days, ≈ " + String(format: "%+.1f lb", sum / kcalPerLb)
        let inRange = all.filter { $0.t >= first.t && $0.trend != nil }
        if let a = inRange.first?.trend, let b = inRange.last?.trend {
            s += "; the weight trend moved " + String(format: "%+.1f lb", b - a)
        }
        return s + "."
    }

    private func load() async {
        do {
            // a year: the last 120 days shown (as before), the rest a scroll back (the RPC takes up to 730)
            let raw = try await API(creds: store.creds).rpc("app_energy_trend", json: ["p_days": 365])
            let j = (try JSONSerialization.jsonObject(with: raw) as? [String: Any]) ?? [:]
            rows = j["days"] as? [[String: Any]] ?? []
            err = j["error"] as? [String: Any] ?? [:]
            density = j["energy_density"] as? String
            error = nil
        } catch {
            self.error = APIError.describe(error)
        }
        loaded = true
    }
}

/// Sleep: the link to Levels today.
struct LevelsLinkCard: View {
    var body: some View {
        Card(title: "Today's curves") {
            NavigationLink(value: EntityRoute.levels) {   // by value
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
