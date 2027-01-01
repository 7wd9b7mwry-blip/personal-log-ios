import Charts
import SwiftUI

/// ECG recordings (Log > ECG, and from the ECG metrics): every Withings Body Scan and Apple Watch recording with the
/// device's verdict, and per recording the strip (six limb leads for the Body Scan: I, II, III from the database, aVR,
/// aVL, aVF derived; lead I for the watch), the beat-by-beat analysis (analysis/ecg_beats.py: heart rate, RR
/// variability, early beats and their pause, pauses, beats whose QRS differs, axis, QRS / PR / QT) and the symptoms
/// logged within 10 minutes (public.app_ecgs, public.app_ecg). Logging a symptom at a recording's time links it.

struct ECGListItem: Decodable, Identifiable, Hashable {
    let source: String
    let id: String
    let at: String
    let device: String
    let verdict: String?
    let device_hr: Double?
    let leads: Int
    let hr: Double?
    let early: Int?
    let unusual: Int?
    let pauses: Int?
    let symptoms: [String]

    var date: Date? { DevicesView.date(at) }
}

struct ECGSymptom: Decodable, Identifiable, Hashable {
    let id: Int
    let name: String
    let at: String
    let notes: String?
    let minutes: Double
}

struct ECGEarly: Decodable, Hashable {
    let t: Double
    let coupling_ms: Double
    let after_ms: Double
    let usual_ms: Double
    let compensatory: Bool
    let different_qrs: Bool?
}

struct ECGPause: Decodable, Hashable {
    let t: Double
    let rr_ms: Double
    let usual_ms: Double
    let in_noise: Bool?
}

struct ECGUnusual: Decodable, Hashable {
    let t: Double
    let corr: Double
    let lead: String?
    let size: Double
}

struct ECGDetail: Decodable {
    @LossyOptionalArray var early: [ECGEarly]? = nil
    @LossyOptionalArray var pauses: [ECGPause]? = nil
    @LossyOptionalArray var unusual: [ECGUnusual]? = nil
    let notes: [String]?
}

struct ECGBeats: Decodable {
    let t: [Double]
    let rr: [Double?]
    let label: [String]
}

struct ECGTemplate: Decodable {
    let fs: Double
    let r_at: Int
    let I: [Double]?
    let II: [Double]?
    let III: [Double]?
}

struct ECGAnalysis: Decodable {
    let leads: [String]
    let n_beats: Int?
    let hr_median: Double?
    let hr_mean: Double?
    let rr_min_ms: Double?
    let rr_max_ms: Double?
    let sdnn_ms: Double?
    let rmssd_ms: Double?
    let sdnn_normal_ms: Double?
    let rmssd_normal_ms: Double?
    let early_beats: Int?
    let early_compensatory: Int?
    let early_different_qrs: Int?
    let pauses: Int?
    let unusual_beats: Int?
    let noisy_beats: Int?
    let axis_deg: Double?
    let qrs_ms: Double?
    let pr_ms: Double?
    let qt_ms: Double?
    let qtc_ms: Double?
    @LossyOptional var detail: ECGDetail? = nil
    @LossyOptional var beats: ECGBeats? = nil
    @LossyOptional var template: ECGTemplate? = nil
}

struct ECGRecording: Decodable {
    let source: String
    let id: String
    let at: String
    let device: String
    let verdict: String?
    let device_hr: Double?
    let apple_symptoms: String?
    let fs: Double
    let leads: [String: [Double]]
    @LossyOptional var analysis: ECGAnalysis? = nil   // a malformed analysis leaves the strip showing
    @LossyArray var symptoms: [ECGSymptom]

    /// The six limb leads from I, II, III (Einthoven / Goldberger), or what there is.
    var allLeads: [(String, [Double])] {
        guard let i = leads["I"] ?? zip2(leads["II"], leads["III"], -), let ii = leads["II"], let iii = leads["III"] else {
            return leads["I"].map { [("I", $0)] } ?? []
        }
        let n = min(i.count, ii.count, iii.count)
        let avr = (0..<n).map { -(i[$0] + ii[$0]) / 2 }
        let avl = (0..<n).map { i[$0] - ii[$0] / 2 }
        let avf = (0..<n).map { ii[$0] - i[$0] / 2 }
        return [("I", i), ("II", ii), ("III", iii), ("aVR", avr), ("aVL", avl), ("aVF", avf)]
    }

    private func zip2(_ a: [Double]?, _ b: [Double]?, _ f: (Double, Double) -> Double) -> [Double]? {
        guard let a, let b else { return nil }
        return zip(a, b).map(f)
    }
}

enum ECGText {
    static func ms(_ v: Double?) -> String { v.map { "\(Int($0.rounded())) ms" } ?? "–" }
    static func bpm(_ v: Double?) -> String { v.map { "\(Int($0.rounded())) bpm" } ?? "–" }
    static func sec(_ t: Double) -> String { String(format: "%.1f s", t) }
    static func when(_ d: Date?) -> String {
        guard let d else { return "" }
        return d.formatted(.dateTime.month(.abbreviated).day().hour().minute())
    }
}

// MARK: list

struct ECGListView: View {
    @EnvironmentObject var store: Store
    @State private var items: [ECGListItem] = []
    @State private var error: String?
    @State private var loaded = false
    @State private var analysis: [AnalysisLinksSection.Item]?
    @State private var reload = 0

    var body: some View {
        List {
            if let error { Text(error).foregroundStyle(.red).font(.footnote) }
            // AI first (the user: "Let's start with AI summaries at top")
            if let id = analysis?.first?.id { EntityAskSection(id: id) }
            CVScorecardSection().id(reload)   // QTcI, orthostatic standing HR, PWV bridge, handle-scan coverage (#1717)
            ECGTrendSection().id(reload)   // Body Scan heart rate vs time of day and the morning dose (request 138)
            // the ECG metrics' report views (each links back here)
            AnalysisLinksSection(items: analysis, none: "No ECG metric has days in the analysis yet.", title: "ECG in the analysis")
                .task {
                    let ms = await store.catalogMetrics(prefixes: ["ecg_"])
                    analysis = ms.map { .init(id: $0.id, title: $0.name, sub: "\($0.n) days in the analysis") }
                }
            ForEach(items) { e in
                // by value (EntityRoute.ecgRecording): view pushes under a path stack misroute later value links
                NavigationLink(value: EntityRoute.ecgRecording(source: e.source, id: e.id)) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(ECGText.when(e.date)).font(.subheadline.weight(.semibold))
                            Spacer()
                            Text(e.hr.map { "\(Int($0)) bpm" } ?? e.device_hr.map { "\(Int($0)) bpm" } ?? "")
                                .font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                        }
                        Text("\(e.device) · \(e.leads == 6 ? "6 leads" : "1 lead") · \(e.verdict ?? "no verdict")")
                            .font(.caption).foregroundStyle(.secondary)
                        let flags = flags(e)
                        if !flags.isEmpty || !e.symptoms.isEmpty {
                            HStack(spacing: 6) {
                                ForEach(flags, id: \.self) { Pill(text: $0, kind: .warn) }
                                ForEach(e.symptoms, id: \.self) { Pill(text: $0, kind: .info) }
                            }
                        }
                    }
                }
            }
        }
        .overlay {
            if loaded && items.isEmpty && error == nil {
                ContentUnavailableView("No recordings", systemImage: "waveform.path.ecg")
            }
        }
        .navigationTitle("ECG")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { reload += 1; await load() }
        .task { await load() }
    }

    private func flags(_ e: ECGListItem) -> [String] {
        var out: [String] = []
        if let n = e.early, n > 0 { out.append("\(n) early") }
        if let n = e.pauses, n > 0 { out.append("\(n) pause\(n == 1 ? "" : "s")") }
        if let n = e.unusual, n > 0 { out.append("\(n) unusual QRS") }
        return out
    }

    private func load() async {
        do {
            let d = try await API(creds: store.creds).rpc("app_ecgs", json: ["p_days": 800])
            items = try Lenient.array(ECGListItem.self, from: d)
            error = nil
        } catch {
            self.error = "ECG list: \(APIError.describe(error))"
        }
        loaded = true
    }
}

// MARK: detail

struct ECGDetailView: View {
    @EnvironmentObject var store: Store
    let source: String
    let id: String
    @State private var rec: ECGRecording?
    @State private var error: String?
    @State private var lead = "All"
    @State private var rrSel: Double?     // a finger on the beat-to-beat chart (s along the strip)
    @State private var beatSel: Double?   // a finger on the median beat (ms from the R wave)
    @State private var ecgMetrics: [CatalogMetric]?
    @State private var allMetrics = false
    @State private var logging = false
    @State private var editing: LoggedEvent?

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 14) {
                if let error { Text(error).foregroundStyle(.red).font(.footnote) }
                if let r = rec {
                    summaryCard(r)
                    stripCard(r)
                    if let a = r.analysis {
                        beatsCard(a)
                        if let b = a.beats { rrCard(b) }
                        intervalsCard(a)
                        if let t = a.template { medianBeatCard(t, a) }
                    } else {
                        Card(title: "Beat analysis", intro: "Not analysed yet: the PC analyses new recordings within 10 minutes.") { EmptyView() }
                    }
                    // this recording's numbers over time: each ECG metric's report view (app cohesion #301)
                    if let ms = ecgMetrics, !ms.isEmpty {
                        Card(title: "Over time", intro: "Each measure's daily series, what moves it and the AI's look.") {
                            ForEach(ms.prefix(allMetrics ? ms.count : 3), id: \.id) { m in
                                NavigationLink(value: EntityRoute.analysis(m.id)) {
                                    CardRow {
                                        HStack {
                                            Text(m.name).font(.system(size: 14)).foregroundStyle(Theme.text)
                                            Spacer()
                                            Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.muted.opacity(0.6))
                                        }
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                            if ms.count > 3 {
                                Button(allMetrics ? "Show fewer" : "All \(ms.count)") { allMetrics.toggle() }.font(.system(size: 14)).padding(.top, 6)
                            }
                        }
                    }
                } else if error == nil {
                    ProgressView().padding(40)
                }
            }
            .padding(12)
        }
        .background(Theme.page)
        .navigationTitle(rec.map { "\($0.device) · " + ECGText.when(DevicesView.date($0.at)) } ?? "ECG")
        .navigationBarTitleDisplayMode(.inline)
        .task { ecgMetrics = await store.catalogMetrics(prefixes: ["ecg_"]) }
        .task { await load() }
        .refreshable { await load() }
        .sheet(isPresented: $logging, onDismiss: { Task { await load() } }) {
            if let r = rec, let d = DevicesView.date(r.at) {
                SymptomLogSheet(name: "Palpitations", choices: Self.palpitationChoices(store), at: d)
            }
        }
        .sheet(item: $editing, onDismiss: { Task { await load() } }) { e in EventEditView(event: e) }
    }

    static func palpitationChoices(_ store: Store) -> [String] {
        store.config.groups.flatMap(\.buttons).first { $0.name == "Palpitations" }?.ask ?? []
    }

    private func load() async {
        do {
            let d = try await API(creds: store.creds).rpc("app_ecg", json: ["p_source": source, "p_id": id])
            rec = try JSONDecoder().decode(ECGRecording.self, from: d)
            error = nil
        } catch {
            self.error = "ECG: \(APIError.describe(error))"
        }
    }

    private func summaryCard(_ r: ECGRecording) -> some View {
        Card(title: r.verdict ?? "No verdict", intro: "\(r.device)'s own reading" + (r.device_hr.map { " · \(Int($0)) bpm" } ?? "")) {
            ForEach(r.symptoms) { s in
                CardRow {
                    Button {
                        if let d = DevicesView.date(s.at) {
                            editing = LoggedEvent(id: s.id, name: s.name, kind: "log", at: d, value: nil, unit: nil,
                                                  editable: true, from: "app", guava: false, notes: s.notes, source: "app")
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(s.name).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text)
                            Text(offset(s.minutes) + (s.notes.map { " · " + $0 } ?? ""))
                                .font(.system(size: 12)).foregroundStyle(Theme.muted)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            if r.apple_symptoms == "present" {
                CardRow { Text("Symptoms noted in Apple Health with this recording").font(.system(size: 13)).foregroundStyle(Theme.sub) }
            }
            CardRow {
                Button { logging = true } label: {
                    Label("Log a symptom at this recording", systemImage: "plus.circle").font(.system(size: 14))
                }
            }
        }
    }

    private func offset(_ m: Double) -> String {
        if abs(m) < 0.5 { return "at the recording" }
        return "\(Int(abs(m).rounded())) min \(m < 0 ? "before" : "after")"
    }

    // the strip: all six leads stacked (scrolling together) or one lead larger
    private func stripCard(_ r: ECGRecording) -> some View {
        let all = r.allLeads
        let names = all.map(\.0)
        let shown = lead == "All" ? all : all.filter { $0.0 == lead }
        let marks = r.analysis?.beats.map { b in
            zip(b.t, b.label).filter { $0.1 != "N" }.map { ($0.0, $0.1) }
        } ?? []
        return Card(title: "Strip", intro: names.count > 1 ? "Six limb leads (I, II, III recorded; aVR, aVL, aVF derived). Scroll sideways; marks: early beat (red), pause (blue), unusual QRS (orange), noise (grey)."
                    : "Lead I. Scroll sideways; marks: early beat (red), pause (blue), unusual QRS (orange), noise (grey).") {
            if names.count > 1 {
                Picker("Lead", selection: $lead) {
                    Text("All").tag("All")
                    ForEach(names, id: \.self) { Text($0).tag($0) }
                }
                .pickerStyle(.segmented)
                .padding(.bottom, 8)
            }
            ScrollView(.horizontal, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(shown, id: \.0) { l in
                        ECGStrip(name: l.0, values: l.1, fs: r.fs, marks: marks, height: shown.count == 1 ? 180 : 74)
                    }
                    ECGTimeAxis(seconds: Double(shown.first?.1.count ?? 0) / r.fs)
                }
            }
        }
    }

    private func beatsCard(_ a: ECGAnalysis) -> some View {
        Card(title: "Beats", intro: "\(a.n_beats ?? 0) beats over 30 s, found on \(a.leads.count == 6 ? "all six leads" : "lead I").") {
            row("Heart rate", "\(ECGText.bpm(a.hr_median)) (median beat), \(ECGText.bpm(a.hr_mean)) over the strip")
            row("RR range", "\(ECGText.ms(a.rr_min_ms)) – \(ECGText.ms(a.rr_max_ms))")
            row("Beat-to-beat variability", "SDNN \(ECGText.ms(a.sdnn_ms)), RMSSD \(ECGText.ms(a.rmssd_ms))"
                + (a.rmssd_normal_ms.map { "; normal beats only: SDNN \(ECGText.ms(a.sdnn_normal_ms)), RMSSD \(ECGText.ms($0))" } ?? ""))
            row("Early beats", earlyText(a))
            ForEach(a.detail?.early ?? [], id: \.self) { e in
                CardRow {
                    Text("At \(ECGText.sec(e.t)): \(Int(e.coupling_ms)) ms after the beat before (usual \(Int(e.usual_ms))), then \(Int(e.after_ms)) ms")
                        .font(.system(size: 13)).foregroundStyle(Theme.text)
                    Text((e.compensatory ? "Full compensatory pause" : "Rhythm reset (no full pause)")
                         + " · " + (e.different_qrs == true ? "QRS shape differs" : "same QRS shape as the usual beats"))
                        .font(.system(size: 12)).foregroundStyle(Theme.muted)
                }
            }
            row("Pauses", (a.pauses ?? 0) == 0 ? "None (no RR over 1.6 x the ones before it)" : "\(a.pauses ?? 0)")
            ForEach(a.detail?.pauses ?? [], id: \.self) { p in
                CardRow {
                    Text("At \(ECGText.sec(p.t)): \(Int(p.rr_ms)) ms (usual \(Int(p.usual_ms)))" + (p.in_noise == true ? ", in noise" : ""))
                        .font(.system(size: 13)).foregroundStyle(Theme.text)
                }
            }
            row("Unusual QRS", unusualText(a))
            if let n = a.noisy_beats, n > 0 { row("In noise", "\(n) beats (movement or contact), not judged") }
        }
    }

    private func unusualText(_ a: ECGAnalysis) -> String {
        let n = a.unusual_beats ?? 0
        if n == 0 { return a.leads.count == 6 ? "None: every beat matches the median beat in every lead" : "None: every beat matches the median beat" }
        let times: [String] = (a.detail?.unusual ?? []).map { u in
            let lead = u.lead.map { " (\($0))" } ?? ""
            return ECGText.sec(u.t) + lead
        }
        return "\(n): " + times.joined(separator: ", ")
    }

    private func earlyText(_ a: ECGAnalysis) -> String {
        let n = a.early_beats ?? 0
        if n == 0 { return "None (no RR under 0.85 x the usual one)" }
        return "\(n): \(a.early_compensatory ?? 0) with a full compensatory pause, \(a.early_different_qrs ?? 0) with a different QRS"
    }

    private func intervalsCard(_ a: ECGAnalysis) -> some View {
        Card(title: "Waves", intro: a.leads.count == 6 ? "On the median beat of the six leads." : "On the median beat of lead I: no axis or PR from one lead.") {
            if let ax = a.axis_deg { row("QRS axis", "\(Int(ax.rounded()))°") }
            row("QRS", ECGText.ms(a.qrs_ms))
            row("PR", a.pr_ms.map { ECGText.ms($0) } ?? "Not measured (P wave not distinct)")
            row("QT / QTc (Fridericia)", "\(ECGText.ms(a.qt_ms)) / \(ECGText.ms(a.qtc_ms))")
            ForEach(a.detail?.notes ?? [], id: \.self) { n in
                CardRow { Text(n).font(.system(size: 12)).foregroundStyle(Theme.muted) }
            }
        }
    }

    private func rrCard(_ b: ECGBeats) -> some View {
        let pts: [(Double, Double, String)] = zip(zip(b.t, b.rr), b.label).compactMap { p, l in
            p.1.map { (p.0, $0, l) }
        }
        let hit = Scrub.nearestX(pts, at: rrSel, by: { $0.0 })
        return Card(title: "Beat to beat", intro: "Each beat's RR interval (ms) along the strip.") {
            ChartBox("Beat to beat") { big in
                Chart {
                    ForEach(Array(pts.enumerated()), id: \.offset) { _, p in
                        LineMark(x: .value("s", p.0), y: .value("RR", p.1)).foregroundStyle(Theme.muted.opacity(0.5))
                        PointMark(x: .value("s", p.0), y: .value("RR", p.1))
                            .foregroundStyle(ECGStrip.color(p.2) ?? Theme.accent)
                            .symbolSize(p.2 == "N" ? 14 : 40)
                    }
                    if let h = hit {
                        ScrubRule(x: h.0, title: String(format: "%.1f s into the strip", h.0),
                                  lines: [ScrubLine(name: "RR", value: Self.rrText(h.1, h.2), color: ECGStrip.color(h.2) ?? Theme.accent)])
                    }
                }
                .chartXAxisLabel("s")
                .chartXSelection(value: $rrSel)
                .sensoryFeedback(.selection, trigger: hit?.0)
                .frame(height: big ? nil : 160)
            }
        }
    }

    /// "812 ms · 74 bpm" (and the beat's label when it isn't a normal beat).
    static func rrText(_ rr: Double, _ label: String) -> String {
        var t = String(format: "%.0f ms", rr)
        t += " · " + String(format: "%.0f bpm", 60000 / max(rr, 1))
        if label != "N" { t += " · " + label }
        return t
    }

    /// Each lead's value at one template sample.
    static func beatLines(_ series: [(String, [Double])], _ i: Int) -> [ScrubLine] {
        var out: [ScrubLine] = []
        for s in series where i >= 0 && i < s.1.count {
            out.append(ScrubLine(name: "Lead " + s.0, value: String(format: "%.0f µV", s.1[i]), color: Theme.muted))
        }
        return out
    }

    private func medianBeatCard(_ t: ECGTemplate, _ a: ECGAnalysis) -> some View {
        let series: [(String, [Double])] = [("I", t.I), ("II", t.II), ("III", t.III)].compactMap { n, v in v.map { (n, $0) } }
        // the scrub snaps to the template's samples
        let hitI: Int? = beatSel.map { ms in Int((ms / 1000 * t.fs + Double(t.r_at)).rounded()) }
        let hitMs: Double? = hitI.map { (Double($0) - Double(t.r_at)) / t.fs * 1000 }
        return Card(title: "Median beat", intro: "The typical beat (ms from the R wave).") {
            ChartBox("Median beat") { big in
                Chart {
                    ForEach(series, id: \.0) { s in
                        ForEach(Array(s.1.enumerated()), id: \.offset) { i, v in
                            LineMark(x: .value("ms", (Double(i) - Double(t.r_at)) / t.fs * 1000), y: .value("uV", v),
                                     series: .value("lead", s.0))
                                .foregroundStyle(by: .value("lead", s.0))
                        }
                    }
                    if let i = hitI, let ms = hitMs {
                        ScrubRule(x: ms, title: String(format: "%+.0f ms from the R wave", ms), lines: Self.beatLines(series, i))
                    }
                }
                .chartXAxisLabel("ms")
                .chartXSelection(value: $beatSel)
                .sensoryFeedback(.selection, trigger: hitI)
                .frame(height: big ? nil : 180)
            }
        }
    }

    private func row(_ label: String, _ value: String) -> some View {
        CardRow {
            Text(label).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.muted)
            Text(value).font(.system(size: 14)).foregroundStyle(Theme.text)
        }
    }
}

/// One lead as a line, 100 points per second, with a light 0.2 s / 1 s grid and the beat marks.
struct ECGStrip: View {
    let name: String
    let values: [Double]
    let fs: Double
    let marks: [(Double, String)]
    let height: CGFloat
    static let perSecond: CGFloat = 100

    static func color(_ label: String) -> Color? {
        switch label {
        case "E": return .red
        case "P": return .blue
        case "U": return .orange
        case "X": return .gray
        default: return nil
        }
    }

    var body: some View {
        let width = CGFloat(Double(values.count) / fs) * Self.perSecond
        Canvas { ctx, size in
            let secs = Double(values.count) / fs
            for k in 0...Int(secs * 5) {
                let x = CGFloat(Double(k) / 5) * Self.perSecond
                var p = Path()
                p.move(to: CGPoint(x: x, y: 0))
                p.addLine(to: CGPoint(x: x, y: size.height))
                ctx.stroke(p, with: .color(Color.red.opacity(k % 5 == 0 ? 0.18 : 0.07)), lineWidth: 0.5)
            }
            for (t, l) in marks {
                guard let c = Self.color(l) else { continue }
                let x = CGFloat(t) * Self.perSecond
                ctx.fill(Path(CGRect(x: x - 1, y: 0, width: 2, height: size.height)), with: .color(c.opacity(0.35)))
            }
            guard values.count > 1 else { return }
            let sorted = values.sorted()
            let lo = sorted[Int(Double(sorted.count) * 0.005)], hi = sorted[Int(Double(sorted.count) * 0.995)]
            let span = max(hi - lo, 1)
            var line = Path()
            for (i, v) in values.enumerated() {
                let x = CGFloat(Double(i) / fs) * Self.perSecond
                let y = size.height - 4 - CGFloat((min(max(v, lo - span * 0.2), hi + span * 0.2) - lo) / span) * (size.height - 8)
                if i == 0 { line.move(to: CGPoint(x: x, y: y)) } else { line.addLine(to: CGPoint(x: x, y: y)) }
            }
            ctx.stroke(line, with: .color(Theme.text), lineWidth: 1)
        }
        .frame(width: width, height: height)
        .overlay(alignment: .topLeading) {
            Text(name).font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.muted).padding(3)
        }
    }
}

struct ECGTimeAxis: View {
    let seconds: Double
    var body: some View {
        HStack(spacing: 0) {
            ForEach(0..<max(Int(seconds), 1), id: \.self) { s in
                Text("\(s) s").font(.system(size: 10)).foregroundStyle(Theme.muted)
                    .frame(width: ECGStrip.perSecond, alignment: .leading)
            }
        }
    }
}

/// Log a symptom with where / how (the button's "ask" choices become the note) at a given time: from the Log tab's
/// button (now, or the time bar's earlier time) or from an ECG (its time). History edits or deletes it.
struct SymptomLogSheet: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    let name: String
    let choices: [String]
    @State var at: Date
    @State private var picked: [String] = []
    @State private var note = ""
    @State private var error: String?
    @State private var saving = false
    @State private var logged: String?   // the context line after a symptom log: the ECG prompt shows with it

    var body: some View {
        OwnStack {
            Form {
                if let logged {
                    Section {
                        Text("Take an ECG now while it's happening: the watch's ECG app (finger on the Digital Crown, 30 s) or a Body Scan. Within 10 min it links to this symptom.")
                            .font(.headline)
                        if !logged.isEmpty { Text(logged).font(.footnote).foregroundStyle(.secondary) }
                    }
                } else {
                if !choices.isEmpty {
                    Section("Where / how") {
                        let columns = [GridItem(.adaptive(minimum: 110), spacing: 8)]
                        LazyVGrid(columns: columns, spacing: 8) {
                            ForEach(choices, id: \.self) { c in
                                let on = picked.contains(c)
                                Button {
                                    if on { picked.removeAll { $0 == c } } else { picked.append(c) }
                                } label: {
                                    Text(c).font(.subheadline).frame(maxWidth: .infinity).padding(.vertical, 8)
                                        .background(on ? Theme.accent : Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 8))
                                        .foregroundStyle(on ? Color.white : Color.primary)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                Section {
                    TextField("Note (optional)", text: $note, axis: .vertical)
                    DatePicker("Time", selection: $at, in: ...Date())
                }
                if let error { Text(error).foregroundStyle(.red) }
                }
            }
            .navigationTitle(name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if logged != nil {
                        Button("Done") { dismiss() }
                    } else {
                        Button("Log") {
                            saving = true
                            Task { await save() }
                        }
                        .disabled(saving)
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    /// A Symptoms button logs through public.app_symptom_log (the context snapshot: watch HR + motion of the last
    /// 5 min, time since the dose, the last lift; feature request 139); anything else as a plain event.
    private func save() async {
        let text = (picked + [note.trimmingCharacters(in: .whitespacesAndNewlines)]).filter { !$0.isEmpty }
            .joined(separator: ", ")
        do {
            let d = try await API(creds: store.creds).rpc("app_symptom_log", json: ["p": [
                "name": name, "at": Fmt.iso(at), "detail": text, "source": "phone"]])
            let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any]
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            logged = j?["text"] as? String ?? ""
            saving = false
            await store.refresh()
        } catch {
            if "\(error)".contains("not a Symptoms button") {
                if let e = await store.addEvent(name: name, kind: "log", at: at, notes: text) {
                    self.error = e
                    saving = false
                } else {
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                    dismiss()
                }
            } else {
                self.error = APIError.describe(error)
                saving = false
            }
        }
    }
}

// MARK: heart rate vs dose (feature request 138)

/// Body Scan heart rate over time, by time of day and by time since Morning Supplements (the morning dose), with the paired
/// check that separates the two (public.app_ecg_trend -> analysis.ecg_dose_trend): same mid-morning clock time on a
/// no-dose day vs 2-4 h after a dose. Scans before dose logging began (Nov 9) count as "not logged".
struct ECGTrendSection: View {
    @EnvironmentObject var store: Store
    @State private var data: [String: Any] = [:]
    @State private var sel: Date?   // a finger on the scans chart

    private struct Pt: Identifiable { let id: Int; let at: Date; let hr: Double; let dose: String }

    private static let doseColors: [String: Color] = ["Before / within 1 h": .blue, "1 h+ after": .orange, "No dose": .green,
                                                      "Not logged": .gray]

    private var points: [Pt] {
        (data["points"] as? [[String: Any]] ?? []).enumerated().compactMap { (i: Int, p: [String: Any]) -> Pt? in
            guard let at = (p["at"] as? String).flatMap(DevicesView.date), let hr = (p["hr"] as? NSNumber)?.doubleValue
            else { return nil }
            return Pt(id: i, at: at, hr: hr, dose: Self.group(p["dose"] as? String ?? ""))
        }
    }

    /// Fewer colours than buckets: the chart reads before / soon after / 1 h+ after / no dose / not logged.
    static func group(_ b: String) -> String {
        switch b {
        case "before the dose", "0-1 h after": return "Before / within 1 h"
        case "1-2 h after", "2-4 h after", "4 h+ after": return "1 h+ after"
        case "no dose that day": return "No dose"
        default: return "Not logged"
        }
    }

    var body: some View {
        Section {
            if !points.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    if let n = (data["n"] as? NSNumber)?.intValue, let share = (data["over_100_share"] as? NSNumber)?.doubleValue {
                        Text("\(Int((share * 100).rounded())) % of \(n) Body Scans over 100 bpm (median \(fmt(data["median"])))")
                            .font(.subheadline.weight(.semibold))
                    }
                    let pts = points
                    let hit = Scrub.nearest(pts, at: sel, by: { $0.at })
                    ChartBox("Heart rate vs dose") { big in   // full screen like every other chart (app cohesion #305)
                    Chart {
                        RuleMark(y: .value("100 bpm", 100)).foregroundStyle(Color.gray.opacity(0.6))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                        ForEach(pts) { p in
                            PointMark(x: .value("Day", p.at), y: .value("bpm", p.hr))
                                .foregroundStyle(by: .value("Dose", p.dose))
                                .symbolSize(30)
                        }
                        if let h = hit {
                            ScrubRule(x: h.at, title: Scrub.dayTime(h.at),
                                      lines: [ScrubLine(name: h.dose, value: String(format: "%.0f bpm", h.hr),
                                                        color: Self.doseColors[h.dose] ?? Color.gray)])
                        }
                    }
                    .chartForegroundStyleScale(domain: ["Before / within 1 h", "1 h+ after", "No dose", "Not logged"],
                                               range: [Color.blue, Color.orange, Color.green, Color.gray])
                    .chartLegend(position: .bottom)
                    .chartXSelection(value: $sel)
                    .sensoryFeedback(.selection, trigger: hit?.at)
                    .frame(height: big ? nil : 170)
                    }
                }
                .padding(.vertical, 4)
                table("Time of day", data["by_time"])
                table("Since \(data["dose"] as? String ?? "the dose")" + ((data["usual_dose_time"] as? String).map { " (usually \($0))" } ?? ""),
                      data["by_dose"])
                if let p = (data["paired"] as? [String: Any])?["text"] as? String {
                    Text(p).font(.footnote)
                }
            }
        } header: {
            if !points.isEmpty { Text("Heart rate vs dose") }
        }
        .task { await load() }
    }

    private func table(_ title: String, _ rows: Any?) -> some View {
        let r = rows as? [[String: Any]] ?? []
        return VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            ForEach(Array(r.enumerated()), id: \.offset) { _, x in
                HStack {
                    Text(x["label"] as? String ?? "").font(.caption)
                    Spacer()
                    Text("median \(fmt(x["median"])) · \((x["over_100"] as? NSNumber)?.intValue ?? 0)/\((x["n"] as? NSNumber)?.intValue ?? 0) over 100")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func fmt(_ v: Any?) -> String { (v as? NSNumber).map { "\(Int($0.doubleValue.rounded()))" } ?? "–" }

    private func load() async {
        guard let d = try? await API(creds: store.creds).rpc("app_ecg_trend"),
              let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return }
        data = j
    }
}

/// Cardiovascular & autonomic load scorecard (#1717, public.app_cv_scorecard): Malik QTcI personal shift,
/// awake-baseline orthostatic standing HR, Withings PWV blood-pressure bridge, and handle-scan coverage.
struct CVScorecardSection: View {
    @EnvironmentObject var store: Store
    @State private var data: [String: Any] = [:]
    @State private var error: String?

    private func num(_ x: Any?) -> Double? { (x as? NSNumber)?.doubleValue }
    private func iv(_ x: Any?) -> Int? { (x as? NSNumber)?.intValue }

    var body: some View {
        Section {
            if let error, data.isEmpty {
                Text(error).font(.footnote).foregroundStyle(.red)
            }
            if let hs = data["handle_scan"] as? [String: Any] {
                handleScanRow(hs)
            }
            if let ecg = data["ecg"] as? [String: Any] {
                ecgRow(ecg)
            }
            if let ortho = data["orthostatic"] as? [String: Any] {
                orthoRow(ortho)
            }
            if let bp = data["bp_bridge"] as? [String: Any] {
                bpBridgeRow(bp)
            }
        } header: {
            if !data.isEmpty || error != nil { Text("Cardiovascular & autonomic load") }
        }
        .task { await load() }
    }

    private func ecgMainLine(_ e: [String: Any]) -> String {
        var bits: [String] = []
        if let delta = num(e["latest_qtci_delta_ms"]), let z = num(e["latest_qtci_z"]), let med = num(e["median_qtci_ms"]) {
            bits.append(String(format: "%+.0f ms (%+.1f SD) vs %.0f ms median", delta, z, med))
        }
        let nShifted = iv(e["n_qtci_shifted"]) ?? 0, nAll = iv(e["n_qtci"]) ?? 0
        if nAll > 0 {
            bits.append(String(format: "shifted: %d/%d (%.1f %%)", nShifted, nAll, num(e["pct_qtci_shifted"]) ?? 0))
        }
        return bits.joined(separator: " · ")
    }

    private func ecgSubLine(_ e: [String: Any]) -> String {
        var sub: [String] = []
        if let jt = num(e["latest_jt_ms"]), let jtMed = num(e["median_jt_ms"]) {
            sub.append(String(format: "JT %.0f ms (med %.0f)", jt, jtMed))
        }
        if let r = num(e["rmssd_hr_adj_latest"]), let r30 = num(e["rmssd_hr_adj_30d_avg"]) {
            sub.append(String(format: "HR-adj RMSSD %.1f ms (30 d %.1f)", r, r30))
        }
        return sub.joined(separator: " · ")
    }

    private func orthoDetailLine(_ o: [String: Any]) -> String {
        let nPre = iv(o["n_pre_awake"]) ?? 0, nGe30 = iv(o["n_delta_vs_pre_awake_ge_30"]) ?? 0
        let nadir = num(o["mean_sleep_nadir_delta"]), nAll = iv(o["n"]) ?? 0
        let fasted = o["standard_fasted"] as? [String: Any] ?? [:]
        let late = o["non_standard_late_or_fed"] as? [String: Any] ?? [:]
        var lines: [String] = []
        if nPre > 0 {
            lines.append("Awake pre-weigh-in (-20..-2 min): \(nGe30)/\(nPre) >= 30 bpm")
        }
        if let fh = num(fasted["mean_standing_hr"]), let fd = num(fasted["mean_delta_vs_pre_awake"]), let fn = iv(fasted["n"]) {
            lines.append(String(format: "Fasted morning: %.0f bpm (%+.0f awake, n=%d)", fh, fd, fn))
        }
        if let lh = num(late["mean_standing_hr"]), let ld = num(late["mean_delta_vs_pre_awake"]), let ln = iv(late["n"]), ln > 0 {
            lines.append(String(format: "Late/fed: %.0f bpm (%+.0f awake, n=%d)", lh, ld, ln))
        }
        if let nadir, nAll > 0 {
            lines.append(String(format: "vs overnight lowest: %+.0f bpm (n=%d)", nadir, nAll))
        }
        return lines.joined(separator: " · ")
    }

    private func bpMetaLine(_ b: [String: Any]) -> String {
        var parts: [String] = []
        if let pwv30 = num(b["pwv_30d_avg"]), let pwv90 = num(b["pwv_90d_avg"]) {
            parts.append(String(format: "30 d %.2f · 90 d %.2f m/s", pwv30, pwv90))
        }
        if let va = num(b["latest_vascular_age"]) {
            parts.append(String(format: "Vascular age %.0f", va))
        }
        return parts.joined(separator: " · ")
    }

    private func bpProjLine(_ b: [String: Any]) -> String? {
        guard let proj = num(b["projected_sbp_from_latest_pwv"]) else { return nil }
        var bpTxt = String(format: "PWV-projected SBP ~%.0f mmHg", proj)
        if let rSbp = num(b["pwv_r_vs_oura_sbp"]), let ovN = iv(b["oura_overlap_n"]), ovN > 0 {
            bpTxt += String(format: " (r = %.2f over %d overlap days", rSbp, ovN)
            if let slope = num(b["pwv_slope_mmhg_per_ms"]) { bpTxt += String(format: ", %+.1f mmHg per m/s", slope) }
            bpTxt += ")"
        }
        return bpTxt
    }

    @ViewBuilder private func handleScanRow(_ hs: [String: Any]) -> some View {
        let s14 = iv(hs["scans_14d"]) ?? 0, w14 = iv(hs["weighins_14d"]) ?? 0
        let pct14 = num(hs["coverage_14d_pct"]) ?? 0
        let s30 = iv(hs["scans_30d"]) ?? 0, w30 = iv(hs["weighins_30d"]) ?? 0
        let pct30 = num(hs["coverage_30d_pct"]) ?? 0
        let gap = iv(hs["gap_days"])
        let needs = (hs["needs_handle_scan"] as? Bool) ?? false
        let lastTxt = (hs["last_scan_day"] as? String).map { d in
            gap.map { "Last scan \(d) (\($0) d ago)" } ?? "Last scan \(d)"
        } ?? "No handle scans yet"
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text("Handle scans (14 d)").font(.subheadline.weight(.medium))
                if needs { Pill(text: "due", kind: .warn) }
                Spacer()
                Text("\(s14)/\(w14) (\(Int(pct14.rounded())) %)")
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(needs ? .orange : .secondary)
            }
            Text("\(lastTxt) · 30 d: \(s30)/\(w30) (\(Int(pct30.rounded())) %)")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func ecgRow(_ e: [String: Any]) -> some View {
        let latest = num(e["latest_qtci_ms"])
        let delta = num(e["latest_qtci_delta_ms"]), z = num(e["latest_qtci_z"])
        let barMs = num(e["qtci_shift_bar_ms"]) ?? 20, barSd = num(e["qtci_shift_bar_sd"]) ?? 2.0
        let isShifted = (delta ?? 0) >= barMs || (z ?? 0) >= barSd
        let mainLine = ecgMainLine(e)
        let subLine = ecgSubLine(e)
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text("Malik QTcI").font(.subheadline.weight(.medium))
                Pill(text: isShifted ? "shifted" : "in range", kind: isShifted ? .warn : .good)
                Spacer()
                if let latest {
                    Text("\(Int(latest.rounded())) ms").font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            if !mainLine.isEmpty {
                Text(mainLine).font(.caption).foregroundStyle(.secondary)
            }
            if !subLine.isEmpty {
                Text(subLine).font(.caption).foregroundStyle(.secondary)
            }
            if let raw = e["raw_dwt_qtc_trend"] as? [String: Any], let rl = num(raw["latest_ms"]), let rm = num(raw["mean_ms"]) {
                Text(String(format: "Single-lead DWT QTc trend: %.0f ms (mean %.0f; HR-confounded, trend only)", rl, rm))
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private func orthoRow(_ o: [String: Any]) -> some View {
        let dAwake = num(o["mean_delta_vs_pre_awake"]), pct30 = num(o["pct_delta_vs_pre_awake_ge_30"] ?? o["pct_delta_ge_30"])
        let detail = orthoDetailLine(o)
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text("Standing HR vs awake").font(.subheadline.weight(.medium))
                if let pct30 {
                    Pill(text: "\(Int(pct30.rounded())) % >= 30", kind: pct30 >= 50 ? .warn : .info)
                }
                Spacer()
                if let dAwake {
                    Text(String(format: "%+.1f bpm", dAwake)).font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            if !detail.isEmpty {
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private func bpBridgeRow(_ b: [String: Any]) -> some View {
        let pwv = num(b["latest_pwv"])
        let meta = bpMetaLine(b)
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text("Pulse wave velocity").font(.subheadline.weight(.medium))
                Spacer()
                if let pwv {
                    Text(String(format: "%.2f m/s", pwv)).font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            if !meta.isEmpty {
                Text(meta).font(.caption).foregroundStyle(.secondary)
            }
            if let projTxt = bpProjLine(b) {
                Text(projTxt).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func load() async {
        do {
            let d = try await API(creds: store.creds).rpc("app_cv_scorecard")
            data = (try JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
            error = nil
        } catch {
            self.error = "Cardiovascular scorecard: \(APIError.describe(error))"
        }
    }
}
