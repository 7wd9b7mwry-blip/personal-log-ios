import Charts
import SwiftUI

/// A urine pad's page as a stack value (its Analysis rows push Route values on top; registered in Log and Report).
struct UrinePadPage: Hashable {
    let key: String
}

/// Urine strip trends (Log > Urine strip > Trends; the user, 2026-12-06: "can we graph things like this", then "have the
/// test strip results be closer to this view where you click into the specific graph"): one row per pad (latest level,
/// date, mini trend) opening the pad's page (UrinePadDetailView; Lab results opens it too for a clinical urine test the
/// strip measures) with a big chart over time. The y-axis is the pad's bottle-chart levels in the chart's words (Negative / Trace / + / ++
/// ...; numbers for pH and specific gravity), the normal levels shaded green, strip readings as dots (orange outside
/// normal unless the read was contested: then "(unsure)", #1359), and the clinical urinalysis of the same test (labs.result via labs.test_info.pad, public.app_urine
/// 'clinical') as gray diamonds, so the home strip and the clinic can be compared. Blood tests of the same analyte
/// (serum bilirubin under the bilirubin pad, 'related') sit under the chart as a link to their lab result.
/// Scrub a chart for the date and level. Pads with readings come first.

/// A clinical urinalysis result on a pad's scale.
struct UrineClinicalPoint: Decodable, Hashable {
    let id: Int
    let at: String
    let name: String
    let text: String
    var flag: String?
    var source: String?
    var value: Double?

    var date: Date? { DevicesView.date(at) }
}

/// A related lab test (another specimen or method) of a pad's analyte: its latest result.
struct UrineRelatedTest: Decodable, Hashable {
    let name: String
    let text: String
    var unit: String?
    var flag: String?
    let at: String
    var ref: String?
    var n: Int?
    var specimen: String?

    var date: Date? { DevicesView.date(at) }
}

/// A pad's y scale: numeric for pH and specific gravity, else the chart's levels as 0, 1, 2, ...
struct UrinePadScale {
    let pad: UrinePadSpec
    let numeric: Bool
    let levels: [Double]     // the distinct block values, ascending
    let names: [String]      // a short name per level, in the chart's words

    init(_ pad: UrinePadSpec) {
        self.pad = pad
        numeric = ["ph", "specific_gravity"].contains(pad.key)
        let vals = Array(Set(pad.blocks.map(\.value))).sorted()
        levels = vals
        var seen = Set<String>()
        names = vals.map { v in
            let labels = pad.blocks.filter { abs($0.value - v) < 1e-9 }.map(\.label)
            let short = labels.compactMap(UrinePadScale.plus).first ?? labels.first.map(UrinePadScale.word) ?? Fmt.num(v)
            let name = seen.contains(short) ? (labels.first ?? short) : short
            seen.insert(name)
            return name
        }
    }

    /// "Small +" / "+ 250" / "++++ 2000+" -> the plus group
    static func plus(_ label: String) -> String? {
        guard let r = label.range(of: #"(^|\s)\++(\s|$)"#, options: .regularExpression) else { return nil }
        return label[r].trimmingCharacters(in: .whitespaces)
    }

    /// "Trace 100" -> "Trace", "Moderate (non-hemolyzed)" -> "Moderate", "1.015" -> "1.015"
    static func word(_ label: String) -> String {
        let first = label.split(separator: " ").first.map(String.init) ?? label
        return ["Negative", "Trace", "Small", "Moderate", "Large", "Positive"].contains(first) ? first : label
    }

    /// the level index nearest a value (ordinal pads)
    func index(_ v: Double) -> Int {
        levels.enumerated().min { abs($0.element - v) < abs($1.element - v) }?.offset ?? 0
    }

    func y(_ v: Double) -> Double { numeric ? v : Double(index(v)) }

    /// the y-axis ticks: every level (every other chart value for pH / specific gravity)
    var ticks: [Double] {
        numeric ? levels.enumerated().filter { $0.offset % 2 == 0 }.map(\.element) : levels.indices.map(Double.init)
    }

    func tickLabel(_ y: Double) -> String {
        if numeric { return label(y) }
        let i = Int(y.rounded())
        return i >= 0 && i < names.count ? names[i] : ""
    }

    func label(_ v: Double) -> String {
        if numeric { return pad.key == "specific_gravity" ? String(format: "%.3f", v) : Fmt.num(v) }
        return names.isEmpty ? Fmt.num(v) : names[index(v)]
    }

    /// the normal range in y units (a level band is ± half a level)
    var normalBand: (Double, Double)? {
        guard pad.normal.count == 2 else { return nil }
        if numeric { return (pad.normal[0], pad.normal[1]) }
        return (Double(index(pad.normal[0])) - 0.5, Double(index(pad.normal[1])) + 0.5)
    }

    var domain: ClosedRange<Double> {
        if numeric, let lo = levels.first, let hi = levels.last {
            let pad = (hi - lo) * 0.08
            return (lo - pad)...(hi + pad)
        }
        return -0.5...(Double(max(levels.count, 1)) - 0.5)
    }
}


/// One point of a pad's history: a home strip reading or a clinical result, on the pad's scale.
struct UrineSeriesPoint: Identifiable {
    let id: String
    let date: Date
    let value: Double
    let label: String
    let clinical: Bool
    var readingID: Int? = nil   // urine.reading id (strip)
    var labID: Int? = nil       // labs.result id (clinic)
    var source: String? = nil
    var uncertain = false       // strip pad contested (UrinePad.uncertain): never orange, label says "(unsure)"
}

extension UrineSeriesPoint {
    /// "Trace (unsure)" for a contested out-of-range strip pad (#1359).
    func shownLabel(_ p: UrinePadSpec) -> String { uncertain && !p.isNormal(value) ? label + " (unsure)" : label }
}

enum UrineSeries {
    static func strip(_ s: UrineState, _ key: String) -> [UrineSeriesPoint] {
        s.readings.compactMap { (r: UrineReading) -> UrineSeriesPoint? in
            guard r.status == "done", let d = r.date, let p = r.pads[key], let v = p.value else { return nil }
            return UrineSeriesPoint(id: "s\(r.id)", date: d, value: v, label: p.label ?? "", clinical: false, readingID: r.id,
                                    uncertain: p.uncertain ?? false)
        }
        .sorted { $0.date < $1.date }
    }

    static func clinical(_ s: UrineState, _ key: String) -> [UrineSeriesPoint] {
        (s.clinical?[key] ?? []).compactMap { (c: UrineClinicalPoint) -> UrineSeriesPoint? in
            guard let d = c.date, let v = c.value else { return nil }
            return UrineSeriesPoint(id: "c\(c.id)", date: d, value: v, label: c.text.capitalized, clinical: true,
                                    labID: c.id, source: c.source)
        }
        .sorted { $0.date < $1.date }
    }
}

/// A pad's chart: the normal band, strip readings as open circles joined by a line (orange outside normal), the clinic
/// as filled diamonds; scrub for the date and level of either. Small (no axes, static) for list rows.
struct UrinePadChart: View {
    let pad: UrinePadSpec
    let strip: [UrineSeriesPoint]
    let clinical: [UrineSeriesPoint]
    var small = false
    var height: CGFloat? = nil
    @State private var sel: Date?

    static let clinicColor = Color(red: 0.36, green: 0.40, blue: 0.47)

    var body: some View {
        let scale = UrinePadScale(pad)
        let all = (strip + clinical).sorted { $0.date < $1.date }
        let dom = LabAPI.xDomain(all.map(\.date))
        let hit = small ? nil : Scrub.nearest(all, at: sel, by: { $0.date })
        if small {
            marks(scale, dom, nil)
                .chartXAxis(.hidden).chartYAxis(.hidden)
                .frame(width: 54, height: 24)
        } else {
            marks(scale, dom, hit)
                .chartYAxis {
                    AxisMarks(position: .leading, values: scale.ticks) { v in
                        AxisGridLine()
                        AxisValueLabel { Text(scale.tickLabel(v.as(Double.self) ?? 0)).font(.system(size: 10)) }
                    }
                }
                .chartXAxis { LabAPI.dateAxis(dom) }
                .chartXSelection(value: $sel)
                .sensoryFeedback(.selection, trigger: hit?.id)
                .frame(height: height)
        }
    }

    private func marks(_ scale: UrinePadScale, _ dom: ClosedRange<Date>, _ hit: UrineSeriesPoint?) -> some View {
        Chart {
            if let b = scale.normalBand {
                RectangleMark(xStart: .value("From", dom.lowerBound), xEnd: .value("To", dom.upperBound),
                              yStart: .value("Low", b.0), yEnd: .value("High", b.1))
                    .foregroundStyle(Color.green.opacity(0.12))
            }
            ForEach(strip) { p in
                LineMark(x: .value("Day", p.date), y: .value("Level", scale.y(p.value)), series: .value("Kind", "Strip"))
                    .foregroundStyle(Theme.accent.opacity(0.45))
            }
            ForEach(strip) { p in
                PointMark(x: .value("Day", p.date), y: .value("Level", scale.y(p.value)))
                    .symbol {
                        Circle().strokeBorder(pad.isNormal(p.value) || p.uncertain ? Theme.accent : Color.orange, lineWidth: small ? 1.2 : 2)
                            .background(Circle().fill(Theme.card))
                            .frame(width: small ? 5 : 9, height: small ? 5 : 9)
                    }
            }
            ForEach(clinical) { p in
                PointMark(x: .value("Day", p.date), y: .value("Level", scale.y(p.value)))
                    .foregroundStyle(pad.isNormal(p.value) ? Self.clinicColor : Color.orange)
                    .symbol(.diamond)
                    .symbolSize(small ? 14 : 60)
            }
            if let hit {
                ScrubRule(x: hit.date, title: LabAPI.day(hit.date),
                          lines: [ScrubLine(name: hit.clinical ? "Clinic" : "Home strip", value: hit.shownLabel(pad),
                                            color: hit.clinical ? Self.clinicColor : Theme.accent)])
            }
        }
        .chartXScale(domain: dom)
        .chartYScale(domain: scale.domain)
    }
}

/// Legend under a pad chart.
struct UrinePadLegend: View {
    var body: some View {
        HStack(spacing: 12) {
            HStack(spacing: 4) {
                Circle().strokeBorder(Theme.accent, lineWidth: 2).frame(width: 9, height: 9)
                Text("Home strip")
            }
            HStack(spacing: 4) {
                Image(systemName: "diamond.fill").font(.system(size: 9)).foregroundStyle(UrinePadChart.clinicColor)
                Text("Clinic")
            }
            HStack(spacing: 4) {
                RoundedRectangle(cornerRadius: 2).fill(Color.green.opacity(0.25)).frame(width: 12, height: 9)
                Text("Normal")
            }
            Text("orange: outside normal").foregroundStyle(.orange)
        }
        .font(.caption2).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.7)
    }
}

/// The Trends section of the Urine strip screen: one row per pad, pads with readings first.
struct UrineTrendsSection: View {
    let state: UrineState

    private var order: [UrinePadSpec] {
        let has = Set(state.pads.map(\.key).filter { !UrineSeries.strip(state, $0).isEmpty || !UrineSeries.clinical(state, $0).isEmpty })
        return state.pads.filter { has.contains($0.key) } + state.pads.filter { !has.contains($0.key) }
    }

    var body: some View {
        Section {
            ForEach(order, id: \.key) { p in
                NavigationLink(value: UrinePadPage(key: p.key)) { UrinePadRow(state: state, pad: p) }
            }
        } header: { Text("Trends") } footer: {
            Text("Tap a pad for its chart: your strips and the clinic's urinalysis of the same test, with the normal range.")
        }
    }
}

/// A pad's row: latest strip level (words), dates, a mini trend, orange outside normal.
struct UrinePadRow: View {
    let state: UrineState
    let pad: UrinePadSpec

    var body: some View {
        let strip = UrineSeries.strip(state, pad.key)
        let clinical = UrineSeries.clinical(state, pad.key)
        let last = strip.last
        let normal = last.map { pad.isNormal($0.value) || $0.uncertain } ?? true
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(pad.name).font(.subheadline)
                Text(sub(last, clinical)).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 4)
            if strip.count + clinical.count >= 2 {
                UrinePadChart(pad: pad, strip: strip, clinical: clinical, small: true)
            }
            Text(last?.shownLabel(pad) ?? "–")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(normal ? Color.primary : Color.orange)
                .lineLimit(1).minimumScaleFactor(0.7)
        }
    }

    private func sub(_ last: UrineSeriesPoint?, _ clinical: [UrineSeriesPoint]) -> String {
        var parts: [String] = []
        parts.append(last.map { "strip " + LabAPI.day($0.date) } ?? "no strip yet")
        if let c = clinical.last { parts.append("clinic " + c.label + " " + c.date.formatted(.dateTime.month(.abbreviated).year())) }
        return parts.joined(separator: " · ")
    }
}

/// One pad (also what Lab results opens for a clinical urine test the strip measures): the big chart with the normal
/// band, strip + clinic, every result listed (a strip opens its reading, a clinic result its edit sheet), related tests.
struct UrinePadDetailView: View {
    @EnvironmentObject var store: Store
    let key: String
    @State private var state: UrineState?
    @State private var labs: LabResults?
    @State private var error: String?
    @State private var editing: LabPoint?
    @State private var adding = false
    @State private var deleting: LabPoint?
    @State private var analysis: [AnalysisLinksSection.Item]?

    private var pad: UrinePadSpec? { state?.pads.first { $0.key == key } }
    /// the clinical test of this pad (labs.test_info.pad)
    private var labTest: LabTest? { labs?.tests.first { $0.pad == key } }

    var body: some View {
        List {
            if let error { Text(error).foregroundStyle(.red).font(.footnote) }
            if let s = state, let p = pad {
                content(s, p)
            } else if error == nil {
                ProgressView()
            }
        }
        .navigationTitle(pad.map { $0.name + " (urine)" } ?? "Urine")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await load() }
        .task { await load() }
        .sheet(item: $editing, onDismiss: { Task { await load() } }) { p in LabResultEditView(point: p, test: labTest, all: labs) }
        .sheet(isPresented: $adding, onDismiss: { Task { await load() } }) { LabResultEditView(point: nil, test: labTest, all: labs) }
        .confirmationDialog("Delete this clinic result?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible, presenting: deleting) { p in
            Button("Delete", role: .destructive) { Task { await delete(p) } }
        }
    }

    @ViewBuilder private func content(_ s: UrineState, _ p: UrinePadSpec) -> some View {
        let strip = UrineSeries.strip(s, key)
        let clinical = UrineSeries.clinical(s, key)
        let all = (strip + clinical).sorted { $0.date > $1.date }
        Section {
            if let l = strip.last {
                // the entity header every entity page uses (EntityPage.swift)
                let ok = p.isNormal(l.value)
                EntityHeader(value: l.label, date: "home strip " + LabAPI.day(l.date),
                             status: ok ? "normal" : l.uncertain ? "unsure" : "outside normal",
                             statusKind: ok ? .good : l.uncertain ? .info : .warn,
                             off: !ok && !l.uncertain, sentence: about(p))
            } else {
                Text(about(p)).font(.caption).foregroundStyle(.secondary)
            }
        }
        // AI first, right under the header (the user: "Let's start with AI summaries at top")
        if let id = analysis?.first?.id { EntityAskSection(id: id) }
        Section {
            if all.isEmpty {
                Text("No strip or clinic result yet.").font(.caption).foregroundStyle(.secondary)
            } else {
                ChartBox(p.name) { big in
                    UrinePadChart(pad: p, strip: strip, clinical: clinical, height: big ? nil : 190)
                    UrinePadLegend()
                }
            }
        }
        // the pad's report page (urine_<pad>: chart, what moves it, AI) and the clinic test's when it has days; it links back
        AnalysisLinksSection(items: analysis, none: "No strip reading in the daily analysis yet; it joins after the next report run.")
            .task(id: key + (labs == nil ? "" : "+labs")) { analysis = await analysisItems(p) }
        Section {
            ForEach(all) { pt in row(pt, p) }
            if all.isEmpty { Text("None yet").foregroundStyle(.secondary) }
            Button { adding = true } label: { Label("Add a clinic result", systemImage: "plus") }
        } header: { Text("Results") } footer: {
            Text("A home strip opens its reading (correct a pad there); a clinic result opens to edit, swipe left to delete it.")
        }
        if let rel = s.related?[key], !rel.isEmpty {
            Section("Related lab tests") {
                ForEach(rel, id: \.name) { t in
                    NavigationLink(value: LabTestPage(name: t.name)) { relatedRow(t) }
                }
            }
        }
    }

    private func analysisItems(_ p: UrinePadSpec) async -> [AnalysisLinksSection.Item] {
        var out: [AnalysisLinksSection.Item] = []
        if let m = await store.catalogMetric(key: "urine_" + key) {
            out.append(.init(id: m.id, title: p.name + " (home strip): what moves it", sub: "\(m.n) day\(m.n == 1 ? "" : "s") in the analysis"))
        }
        if let id = labTest?.metric_id, let s = try? await store.metricSeries(id), !s.isEmpty {
            out.append(.init(id: id, title: (labTest?.name ?? p.name) + " (clinic): what moves it", sub: "\(s.count) days in the analysis"))
        }
        return out
    }

    private func about(_ p: UrinePadSpec) -> String {
        var s = "normal " + p.normalText
        if let t = labTest { s += " · clinic: " + t.name }
        return s
    }

    private func pointLabel(_ pt: UrineSeriesPoint, _ p: UrinePadSpec) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(LabAPI.day(pt.date))
                Text(pt.clinical ? "Clinic" + (pt.source.map { " · " + $0 } ?? "") : "Home strip")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Text(pt.shownLabel(p)).bold().foregroundStyle(p.isNormal(pt.value) || pt.uncertain ? Color.primary : Color.orange)
        }
    }

    @ViewBuilder private func row(_ pt: UrineSeriesPoint, _ p: UrinePadSpec) -> some View {
        if let rid = pt.readingID {
            NavigationLink(value: EntityRoute.urineReading(rid)) { pointLabel(pt, p) }
        } else if let lid = pt.labID, let lp = labTest?.points.first(where: { $0.id == lid }) {
            Button { editing = lp } label: { pointLabel(pt, p) }
                .foregroundStyle(.primary)
                .swipeActions { Button("Delete", role: .destructive) { deleting = lp } }
        } else {
            pointLabel(pt, p)
        }
    }

    private func relatedRow(_ t: UrineRelatedTest) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(t.name).font(.subheadline).lineLimit(2)
                Spacer()
                Text(relatedValue(t)).font(.subheadline.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.7)
            }
            Text(relatedSub(t)).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
        }
    }

    private func relatedValue(_ t: UrineRelatedTest) -> String {
        var s = t.text
        if let u = t.unit, !u.isEmpty { s += " " + u }
        if let f = t.flag, !f.isEmpty { s += " " + f }
        return s
    }

    private func relatedSub(_ t: UrineRelatedTest) -> String {
        var parts: [String] = [t.specimen == "blood" ? "blood" : "urine"]
        if let d = t.date { parts.append(LabAPI.day(d)) }
        if let r = t.ref, !r.isEmpty { parts.append(LabAPI.range(r)) }
        return parts.joined(separator: " · ")
    }

    private func load() async {
        do {
            let d = try await API(creds: store.creds).rpc("app_urine")
            state = try JSONDecoder().decode(UrineState.self, from: d)
            labs = try await LabAPI.load(store)
            error = nil
        } catch {
            if (error as? URLError)?.code == .cancelled { return }
            self.error = APIError.describe(error)
        }
    }

    private func delete(_ p: LabPoint) async {
        do { try await LabAPI.save(store, ["id": p.id, "delete": true]) } catch { self.error = APIError.describe(error) }
        deleting = nil
        await load()
    }
}
