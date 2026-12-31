import Charts
import SwiftUI

/// Clinical lab results (Log > Lab results; the user, 2026-12-06: "maybe also blood measurements and the actual clinical
/// urine tests"): every test in labs.result grouped by panel (blood: Metabolic, Kidney, Liver, Lipids, Blood count, ...;
/// urine: Urinalysis, Urine microscopy, Urine chemistry), with a search. A row shows the latest value, unit, flag and a
/// small trend; tap it for the chart (the reference range shaded, every draw a dot, scrubbable) and every value. Add a
/// result to any past date, edit or delete one (public.app_lab_result_save): each change rebuilds that test's lab_*
/// metric (the analysis and the AIs read it); a deleted result is kept and can be restored here.
/// Not to be confused with LabsView.swift (the Labs experiments).

struct LabPoint: Decodable, Identifiable, Hashable {
    let id: Int
    let at: String
    var value: Double?
    let text: String
    var unit: String?
    var flag: String?
    var ref_text: String?
    var ref_low: Double?
    var ref_high: Double?
    var notes: String?
    var source: String?

    var date: Date { DevicesView.date(at) ?? .distantPast }
    var flagged: Bool { !(flag ?? "").isEmpty }
    /// a number outside its own range (or flagged)
    var off: Bool {
        if flagged { return true }
        guard let v = value else { return false }
        return (ref_low.map { v < $0 } ?? false) || (ref_high.map { v > $0 } ?? false)
    }
}

struct LabTest: Decodable, Identifiable, Hashable {
    let name: String
    let panel: String
    let specimen: String
    var unit: String?
    var ref_text: String?
    var ref_low: Double?
    var ref_high: Double?
    let n: Int
    let numeric: Bool
    var off: Bool?
    var metric_id: Int?
    var pad: String?
    @LossyArray var points: [LabPoint]
    @LossyArray var overlays: [LabOverlay]   // passive series / logged intake shown with it (LabChartView)

    var id: String { name }
    var last: LabPoint? { points.last }
    var unitText: String { (unit ?? "").isEmpty ? "" : " " + unit! }
}

struct LabPanel: Decodable, Hashable {
    let panel: String
    let specimen: String
    @LossyArray var tests: [LabTest]
}

struct LabDeleted: Decodable, Identifiable, Hashable {
    let id: Int
    let name: String
    let at: String
    let text: String
    var unit: String?
    let deleted_at: String
}

struct LabResults: Decodable {
    @LossyArray var panels: [LabPanel]
    var panel_names: [String]?
    @LossyArray var deleted: [LabDeleted]
    var last_draw: String?

    var tests: [LabTest] { panels.flatMap(\.tests) }
}

struct LabResultsPage: Hashable {}
/// A lab test's page as a stack value (its Analysis rows push Route values on top; registered in Log and Report).
struct LabTestPage: Hashable {
    let name: String
}

enum LabAPI {
    static func load(_ store: Store) async throws -> LabResults {
        let d = try await API(creds: store.creds).rpc("app_lab_results")
        return try JSONDecoder().decode(LabResults.self, from: d)
    }

    static func save(_ store: Store, _ p: [String: Any]) async throws {
        _ = try await API(creds: store.creds).rpc("app_lab_result_save", json: ["p": p])
    }

    static func day(_ d: Date) -> String { d.formatted(date: .abbreviated, time: .omitted) }

    /// "[1.005 - 1.030]" -> "1.005–1.030"; "< 30" stays
    static func range(_ r: String?) -> String {
        let t = (r ?? "").trimmingCharacters(in: .whitespaces)
        if let m = t.range(of: #"^\[?\s*(-?[0-9.]+)\s*-\s*(-?[0-9.]+)\s*\]?$"#, options: .regularExpression) {
            let inner = t[m].trimmingCharacters(in: CharacterSet(charactersIn: "[] "))
            let parts = inner.components(separatedBy: "-").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            if parts.count == 2 { return parts[0] + "–" + parts[1] }
        }
        return t
    }

    /// x domain padded 8% each side (at least 30 days of span), so the first and last points sit inside the chart
    static func xDomain(_ dates: [Date]) -> ClosedRange<Date> {
        let a = dates.min() ?? Date(), b = dates.max() ?? Date()
        let span = max(b.timeIntervalSince(a), 30 * 86400)
        return a.addingTimeInterval(-span * 0.08)...b.addingTimeInterval(span * 0.08)
    }

    /// three date ticks well inside the domain (at 1/6, 1/2, 5/6), so no label is cut at an edge
    static func xTicks(_ d: ClosedRange<Date>) -> [Date] {
        let w = d.upperBound.timeIntervalSince(d.lowerBound)
        return [1.0 / 6, 0.5, 5.0 / 6].map { d.lowerBound.addingTimeInterval(w * $0) }
    }

    /// "May '26" on the first tick and where the year changes, else "Jul"; spans under ~5 months: "Jun 3"
    static func tickLabel(_ x: Date, _ d: ClosedRange<Date>) -> String {
        if d.upperBound.timeIntervalSince(d.lowerBound) < 150 * 86400 { return x.formatted(.dateTime.month(.abbreviated).day()) }
        let ticks = xTicks(d)
        let cal = Calendar.current
        let i = ticks.firstIndex { abs($0.timeIntervalSince(x)) < 1 } ?? 0
        let showYear = i == 0 || cal.component(.year, from: ticks[i - 1]) != cal.component(.year, from: x)
        let m = x.formatted(.dateTime.month(.abbreviated))
        return showYear ? m + " \u{2019}" + String(format: "%02d", cal.component(.year, from: x) % 100) : m
    }

    /// the date axis of every lab / urine chart: three ticks inside the domain, short labels that never truncate
    static func dateAxis(_ dom: ClosedRange<Date>) -> some AxisContent {
        AxisMarks(values: xTicks(dom)) { v in
            AxisGridLine()
            AxisTick()
            AxisValueLabel(collisionResolution: .disabled) {
                Text(v.as(Date.self).map { tickLabel($0, dom) } ?? "").font(.system(size: 10)).fixedSize()
            }
        }
    }

    /// "0.6 mg/dL H"
    static func valueText(_ p: LabPoint, unit: String? = nil) -> String {
        var s = p.text
        let u = p.unit ?? unit ?? ""
        if !u.isEmpty && p.value != nil { s += " " + u }
        if let f = p.flag, !f.isEmpty { s += " " + f }
        return s
    }
}

struct LabResultsView: View {
    @EnvironmentObject var store: Store
    @State private var data: LabResults?
    @State private var error: String?
    @State private var search = ""
    @State private var adding = false
    @State private var askingAI = false   // add a whole lab report PDF / photo via AI (#1355 part 2)
    @State private var missing: [MissingDraw] = []   // lab bills with no newer draw in the app (#1355 part 3)

    /// A Quest / Labcorp charge after the newest draw we have: the report is probably missing (app_labs_missing_draw).
    struct MissingDraw: Codable, Identifiable {
        var charge_day: String
        var payee: String?
        var text: String
        var id: String { charge_day + (payee ?? "") + text }   // #1846: two charges of one payee on one day
    }

    var body: some View {
        List {
            if let error { Text(error).foregroundStyle(.red).font(.footnote) }
            HubInsightCard(report: "Medical", starters: ["Which lab results moved most, and what went with it?",
                                                         "Does my home urine strip agree with the clinic's urinalysis?"])
                .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
            if !missing.isEmpty {
                Section {
                    ForEach(missing) { m in
                        Button { askingAI = true } label: {
                            Label(m.text, systemImage: "doc.badge.plus").foregroundStyle(Color.primary)
                        }
                    }
                } footer: { Text("A lab bill with no draw after it in the app. Tap to attach the report PDF or photo.") }
            }
            if let d = data {
                let q = search.trimmingCharacters(in: .whitespaces).lowercased()
                let panels = d.panels.compactMap { p -> LabPanel? in
                    var p = p
                    if !q.isEmpty { p.tests = p.tests.filter { $0.name.lowercased().contains(q) || p.panel.lowercased().contains(q) } }
                    return p.tests.isEmpty ? nil : p
                }
                Section {
                    let off = d.tests.filter { $0.off ?? false }
                    Text(summary(d, off: off.count)).font(.subheadline)
                    if !off.isEmpty {
                        Text("Outside the range at the latest result: " + offText(off))
                            .font(.caption).foregroundStyle(.orange)
                    }
                }
                if d.tests.isEmpty {
                    Section { Text("No lab results yet: tap + to add one (any date).").foregroundStyle(.secondary) }
                } else if panels.isEmpty {
                    Section { Text("No test matches \u{201C}\(search)\u{201D}.").foregroundStyle(.secondary) }
                }
                ForEach(panels, id: \.panel) { p in
                    Section {
                        ForEach(p.tests) { t in
                            NavigationLink(value: LabTestPage(name: t.name)) { LabTestRow(test: t) }
                        }
                    } header: { Text(p.panel + (p.specimen == "urine" ? " · urine" : " · blood")) }
                }
                if !d.deleted.isEmpty && q.isEmpty {
                    Section {
                        ForEach(d.deleted) { x in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("\(x.name) \(x.text) \(x.unit ?? "")").font(.subheadline)
                                    Text(DevicesView.date(x.at).map(LabAPI.day) ?? x.at).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("Restore") { Task { await restore(x.id) } }.buttonStyle(.borderless)
                            }
                        }
                    } header: { Text("Recently deleted") } footer: { Text("Kept for 60 days; restoring puts it back in the analysis.") }
                }
            } else if error == nil {
                ProgressView()
            }
        }
        .searchable(text: $search, prompt: "Test or panel (eGFR, lipids…)")
        .navigationTitle("Lab results")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button { askingAI = true } label: { Image(systemName: "sparkles") }
                Button { adding = true } label: { Image(systemName: "plus") }
            }
        }
        .refreshable { await load() }
        .task { await load() }
        .sheet(isPresented: $askingAI) {
            AskAIView(kind: "labs") { await load() }
        }
        .sheet(isPresented: $adding, onDismiss: { Task { await load() } }) {
            LabResultEditView(point: nil, test: nil, all: data)
        }
    }

    private func offText(_ off: [LabTest]) -> String {
        off.map { (t: LabTest) -> String in
            let v: String = t.last.map { LabAPI.valueText($0, unit: t.unit) } ?? ""
            return t.name + " " + v
        }.joined(separator: ", ")
    }

    private func summary(_ d: LabResults, off: Int) -> String {
        let draws = Set(d.tests.flatMap { $0.points.map { LabAPI.day($0.date) } }).count
        var s = "\(d.tests.count) tests from \(draws) draw days"
        if let l = d.last_draw.flatMap(DevicesView.date) { s += ", the last " + LabAPI.day(l) }
        s += off == 0 ? ". Every latest result is inside its range." : ". \(off) outside the range at the latest result."
        return s
    }

    private func load() async {
        async let nudge = loadMissing()
        do {
            data = try await LabAPI.load(store)
            error = nil
        } catch {
            if (error as? URLError)?.code == .cancelled { return }
            self.error = APIError.describe(error)
        }
        missing = await nudge
    }

    /// Nothing shown when the check fails: the list itself still loads.
    private func loadMissing() async -> [MissingDraw] {
        guard store.creds.isComplete else { return [] }
        guard let d = try? await API(creds: store.creds).rpc("app_labs_missing_draw") else { return [] }
        return (try? JSONDecoder().decode([MissingDraw].self, from: d)) ?? []
    }

    private func restore(_ id: Int) async {
        do { try await LabAPI.save(store, ["restore": id]) } catch { self.error = APIError.describe(error) }
        await load()
    }
}

/// A test's row: name, latest value + flag, its date and draws, a small static trend.
struct LabTestRow: View {
    let test: LabTest

    private var sub: String {
        var parts: [String] = []
        if let l = test.last { parts.append(LabAPI.day(l.date)) }
        if test.n > 1 { parts.append("\(test.n) results") }
        if test.pad != nil { parts.append("+ home strip") }
        else if let r = test.ref_text, !r.isEmpty { parts.append(LabAPI.range(r)) }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(test.name).font(.subheadline).lineLimit(2)
                Text(sub)
                    .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 4)
            let nums = test.points.filter { $0.value != nil }
            if nums.count >= 2 {
                Chart(nums) { p in
                    LineMark(x: .value("Day", p.date), y: .value("Value", p.value!)).foregroundStyle(Theme.muted.opacity(0.6))
                    PointMark(x: .value("Day", p.date), y: .value("Value", p.value!))
                        .foregroundStyle(p.off ? Color.orange : Theme.accent).symbolSize(12)
                }
                .chartXAxis(.hidden).chartYAxis(.hidden)
                .chartYScale(domain: .automatic(includesZero: false))
                .frame(width: 54, height: 24)
            }
            if let l = test.last {
                Text(LabAPI.valueText(l, unit: test.unit))
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                    .foregroundStyle(l.off ? Color.orange : Color.primary)
                    .lineLimit(1).minimumScaleFactor(0.7)
            }
        }
    }
}

/// One test: the chart with its reference range, every result (tap to edit, swipe to delete), add a result.
struct LabTestDetailView: View {
    @EnvironmentObject var store: Store
    let name: String
    /// opened from the test's report page (MetricView, lab_*): found by its metric, whatever its display name
    var metricId: Int? = nil
    @State private var data: LabResults?
    @State private var error: String?
    @State private var editing: LabPoint?
    @State private var adding = false
    @State private var deleting: LabPoint?
    @State private var sel: Date?
    @State private var analysis: [AnalysisLinksSection.Item]?

    private var test: LabTest? {
        data?.tests.first { t in metricId.map { t.metric_id == $0 } ?? (t.name == name) } ?? data?.tests.first { $0.name == name }
    }

    var body: some View {
        Group {
            // a urine test the home strip also measures: the pad's page (strip + clinic on one chart, UrineTrends.swift)
            if let pad = test?.pad { UrinePadDetailView(key: pad) } else { plain }
        }
        .task { await load() }
    }

    private var plain: some View {
        List {
            if let error { Text(error).foregroundStyle(.red).font(.footnote) }
            if let t = test {
                Section {
                    if let l = t.last {
                        // the entity header every entity page uses (EntityPage.swift)
                        EntityHeader(value: LabAPI.valueText(l, unit: t.unit), date: LabAPI.day(l.date),
                                     status: (t.ref_text ?? "").isEmpty ? nil : (l.off ? "outside range" : "in range"),
                                     statusKind: l.off ? .warn : .good, off: l.off, sentence: about(t))
                    } else {
                        Text(about(t)).font(.caption).foregroundStyle(.secondary)
                    }
                }
                // AI first, right under the header (the user: "Let's start with AI summaries at top"): every result, its
                // range and what is charted with it (app-insight)
                if let id = t.metric_id { EntityAskSection(id: id) }
                Section { LabChartView(test: t) }
                // the same test's report page and its overlays' (intake, passive readings), both ways (MetricView links back)
                AnalysisLinksSection(items: analysis, none: "\(t.name) isn't in the daily analysis: \(t.n) draw\(t.n == 1 ? "" : "s") months apart give no daily values to estimate what moves it from"
                                     + (t.overlays.isEmpty ? "." : "; the series on its chart get a link here once they have days in the analysis."))
                    .task(id: t.name) { analysis = await analysisItems(t) }
                Section {
                    ForEach(Array(t.points.reversed())) { p in
                        Button { editing = p } label: { pointRow(p, t) }
                            .foregroundStyle(.primary)
                            .swipeActions { Button("Delete", role: .destructive) { deleting = p } }
                    }
                    Button { adding = true } label: { Label("Add a result", systemImage: "plus") }
                } header: { Text("Results") } footer: { Text("Tap one to edit it, swipe left to delete (it can be restored from Lab results).") }
            } else if data != nil {
                Section { Text("No results for \(name) any more (deleted?). Recently deleted ones can be restored from Lab results.").foregroundStyle(.secondary) }
            } else if error == nil {
                ProgressView()
            }
        }
        .navigationTitle(test?.name ?? name)
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await load() }
        .sheet(item: $editing, onDismiss: { Task { await load() } }) { p in LabResultEditView(point: p, test: test, all: data) }
        .sheet(isPresented: $adding, onDismiss: { Task { await load() } }) { LabResultEditView(point: nil, test: test, all: data) }
        .confirmationDialog("Delete this result?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible, presenting: deleting) { p in
            Button("Delete", role: .destructive) { Task { await delete(p) } }
        }
    }

    /// The test's own metric when it has days in the analysis, then each overlay that is a metric with days.
    private func analysisItems(_ t: LabTest) async -> [AnalysisLinksSection.Item] {
        var out: [AnalysisLinksSection.Item] = []
        if let id = t.metric_id, let s = try? await store.metricSeries(id), !s.isEmpty {
            out.append(.init(id: id, title: t.name + ": what moves it", sub: "\(s.count) days in the analysis"))
        }
        var seen = Set<String>()
        for o in t.overlays where seen.insert(o.key).inserted {
            if let m = await store.catalogMetric(key: o.key), !out.contains(where: { $0.id == m.id }) {
                out.append(.init(id: m.id, title: o.label + ": what moves it", sub: m.name + " · \(m.n) days"))
            }
        }
        return out
    }

    private func about(_ t: LabTest) -> String {
        let range: String = (t.ref_text ?? "").isEmpty ? "no range given" : "range " + LabAPI.range(t.ref_text) + t.unitText
        let n: String = "\(t.n) result" + (t.n == 1 ? "" : "s")
        return [t.panel + " · " + t.specimen, range, n].joined(separator: " · ")
    }

    private func extraText(_ p: LabPoint) -> String {
        var parts: [String] = []
        if let r = p.ref_text, !r.isEmpty { parts.append("range " + LabAPI.range(r)) }
        if let n = p.notes, !n.isEmpty { parts.append(n) }
        if let s = p.source, !s.isEmpty { parts.append(s == "app" ? "added in the app" : s) }
        return parts.joined(separator: " · ")
    }

    private func pointRow(_ p: LabPoint, _ t: LabTest) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(p.date.formatted(date: .abbreviated, time: .omitted))
                Spacer()
                Text(LabAPI.valueText(p, unit: t.unit)).bold().foregroundStyle(p.off ? Color.orange : Color.primary)
            }
            let extra = extraText(p)
            if !extra.isEmpty { Text(extra).font(.caption).foregroundStyle(.secondary).lineLimit(3) }
        }
    }

    private func load() async {
        do {
            data = try await LabAPI.load(store)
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

/// Add (any past date) or edit one result. A known test fills its unit and range from its latest result.
struct LabResultEditView: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    let point: LabPoint?
    let test: LabTest?
    let all: LabResults?
    @State private var name = ""
    @State private var when = Date()
    @State private var value = ""
    @State private var unit = ""
    @State private var ref = ""
    @State private var flag = ""
    @State private var notes = ""
    @State private var panel = ""
    @State private var error: String?
    @State private var saving = false
    @State private var askDelete = false

    private var known: LabTest? { all?.tests.first { $0.name.caseInsensitiveCompare(name.trimmingCharacters(in: .whitespaces)) == .orderedSame } }

    var body: some View {
        OwnStack {
            Form {
                Section {
                    TextField("Test (e.g. Vitamin D, 25-Hydroxy)", text: $name)
                        .textInputAutocapitalization(.words)
                    if point == nil, let names = all?.tests.map(\.name), !names.isEmpty {
                        Picker("Known test", selection: Binding(get: { known?.name ?? "" }, set: { pick($0) })) {
                            Text("New test").tag("")
                            ForEach(names.sorted { $0.lowercased() < $1.lowercased() }, id: \.self) { Text($0).tag($0) }
                        }
                        .pickerStyle(.menu)
                    }
                    DatePicker("Taken", selection: $when, in: ...Date())
                }
                Section {
                    TextField("Value (0.6, NEGATIVE, …)", text: $value)
                    TextField("Unit (mg/dL)", text: $unit).textInputAutocapitalization(.never)
                    TextField("Reference range ([0.2 - 1.2], < 5, > 60)", text: $ref).textInputAutocapitalization(.never)
                    Picker("Flag", selection: $flag) {
                        Text("Auto (from the range)").tag("")
                        Text("High (H)").tag("H")
                        Text("Low (L)").tag("L")
                        Text("Abnormal (A)").tag("A")
                    }
                    .pickerStyle(.menu)
                    if known == nil, let ps = all?.panel_names, !ps.isEmpty {
                        Picker("Panel", selection: $panel) {
                            Text("Automatic").tag("")
                            ForEach(ps, id: \.self) { Text($0).tag($0) }
                        }
                        .pickerStyle(.menu)
                    }
                    TextField("Notes", text: $notes, axis: .vertical)
                } footer: {
                    Text("A number is charted and becomes part of the analysis (the test's lab metric); text results like NEGATIVE are kept and listed.")
                }
                if let error { Text(error).foregroundStyle(.red) }
                if point != nil {
                    Section { Button("Delete result", role: .destructive) { askDelete = true } }
                }
            }
            .navigationTitle(point == nil ? "Add a result" : "Edit result")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { Task { await save() } }
                        .disabled(saving || name.trimmingCharacters(in: .whitespaces).isEmpty || value.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .confirmationDialog("Delete this result?", isPresented: $askDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive) { Task { await delete() } }
            }
            .onAppear(perform: fill)
        }
    }

    private func fill() {
        if let p = point {
            name = test?.name ?? ""
            when = p.date
            value = p.text
            unit = p.unit ?? test?.unit ?? ""
            ref = p.ref_text ?? ""
            flag = p.flag ?? ""
            notes = p.notes ?? ""
        } else if let t = test {
            pick(t.name)
        }
    }

    private func pick(_ n: String) {
        guard !n.isEmpty, let t = all?.tests.first(where: { $0.name == n }) ?? (test?.name == n ? test : nil) else { return }
        name = t.name
        unit = t.unit ?? ""
        ref = t.ref_text ?? ""
    }

    private func save() async {
        saving = true
        var p: [String: Any] = ["name": name.trimmingCharacters(in: .whitespaces), "measured_at": Fmt.iso(when),
                                "value_text": value.trimmingCharacters(in: .whitespaces), "unit": unit, "ref_text": ref,
                                "flag": flag, "notes": notes]
        if let id = point?.id { p["id"] = id }
        if known == nil && !panel.isEmpty { p["panel"] = panel }
        do {
            try await LabAPI.save(store, p)
            dismiss()
        } catch {
            self.error = APIError.describe(error)
        }
        saving = false
    }

    private func delete() async {
        guard let id = point?.id else { return }
        do {
            try await LabAPI.save(store, ["id": id, "delete": true])
            dismiss()
        } catch {
            self.error = APIError.describe(error)
        }
    }
}

/// The Medical report's lab panel (public.app_lab_panel -> labs.panel_report, the same lines its AI reads): out of
/// range at the latest result, biggest moves, near a limit, the home strip vs the clinic's urinalysis.
struct LabPanelCard: View {
    @EnvironmentObject var store: Store
    @State private var sections: [[String: Any]] = []
    @State private var error: String?
    @State private var open: Set<Int> = []

    var body: some View {
        Card(title: "Lab results", intro: "Blood and urine labs and the home urine strip.") {
            if let error { Muted(text: error) }
            ForEach(Array(sections.enumerated()), id: \.offset) { i, s in
                let lines = s["lines"] as? [[String: Any]] ?? []
                if s["collapsed"] as? Bool == true {
                    // the long overlay list (one row per test) stays behind a tap (the user, 2026-12-08: "Unreadable")
                    DisclosureGroup(isExpanded: Binding(get: { open.contains(i) },
                                                        set: { if $0 { open.insert(i) } else { open.remove(i) } })) {
                        VStack(alignment: .leading, spacing: 6) { ForEach(Array(lines.enumerated()), id: \.offset) { _, l in row(l) } }
                            .padding(.top, 4)
                    } label: {
                        Text("\(s["title"] as? String ?? "") · \(lines.filter { $0["name"] != nil }.count)")
                            .font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.muted)
                    }
                    .padding(.vertical, 5)
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(s["title"] as? String ?? "").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.muted)
                        ForEach(Array(lines.enumerated()), id: \.offset) { _, l in row(l) }
                    }
                    .padding(.vertical, 5)
                }
            }
            HStack(spacing: 16) {
                NavigationLink(value: LabResultsPage()) { Text("Lab results").font(.system(size: 14, weight: .semibold)) }
                NavigationLink(value: UrinePage()) { Text("Urine strip").font(.system(size: 14, weight: .semibold)) }
            }
            .padding(.top, 4)
        }
        .task { await load() }
    }

    /// One line: a row (test name, value on the right, orange when out of range, one grey note under it) when the
    /// panel gives row fields, else its sentence.
    @ViewBuilder private func row(_ l: [String: Any]) -> some View {
        if let name = l["name"] as? String {
            VStack(alignment: .leading, spacing: 1) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(name).font(.system(size: 14)).foregroundStyle(Theme.text).lineLimit(2)
                    Spacer(minLength: 8)
                    Text(l["value"] as? String ?? "")
                        .font(.system(size: 14, weight: .semibold)).monospacedDigit()
                        .foregroundStyle(l["tone"] as? String == "off" ? Color.orange : Theme.text)
                        .multilineTextAlignment(.trailing)
                }
                if let note = l["note"] as? String, !note.isEmpty {
                    Text(note).font(.system(size: 12)).foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        } else {
            Text(l["text"] as? String ?? "")
                .font(.system(size: l["muted"] as? Bool == true ? 13 : 14))
                .foregroundStyle(l["muted"] as? Bool == true ? Theme.muted : Theme.text)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func load() async {
        do {
            let d = try await API(creds: store.creds).rpc("app_lab_panel")
            let j = (try JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
            sections = j["sections"] as? [[String: Any]] ?? []
            error = nil
        } catch {
            if (error as? URLError)?.code == .cancelled { return }
            self.error = APIError.describe(error)
        }
    }
}

/// A registry metric shown with a lab test (labs.test_info.related_metrics via labs.overlays): a passive series on the
/// lab's own scale ('same_scale': Oura / Withings / watch SpO2 with Blood Oxygen) or logged intake under the chart
/// ('context_lane': vitamin D intake with 25-OH vitamin D, in IU).
struct LabOverlay: Decodable, Hashable {
    struct P: Decodable, Hashable {
        let d: String
        let v: Double
        var date: Date { LogDay.date(d) }
    }
    struct Before: Decodable, Hashable {
        let draw: String
        let avg: Double
        let days: Int
        var date: Date? { DevicesView.date(draw) }
    }
    let key: String
    let label: String
    let how: String
    var unit: String?
    let n: Int
    var first: String?
    var last: String?
    var avg60: Double?
    @LossyArray var points: [P]
    @LossyArray var before: [Before]

    var lane: Bool { how == "context_lane" }
    var unitText: String { unit == "percent" ? "%" : (unit ?? "").isEmpty ? "" : " " + unit! }

    static func num(_ v: Double) -> String {
        abs(v) >= 100 ? v.formatted(.number.precision(.fractionLength(0))) : Fmt.num((v * 10).rounded() / 10)
    }
}

/// The lab test's chart: the reference range shaded, every draw a dot (orange when out of range), passive series on the
/// same scale as faint lines, logged intake as bars in a lane below on the same time axis; one scrub reads all of them.
struct LabChartView: View {
    let test: LabTest
    @State private var sel: Date?

    static let overlayColors: [Color] = [Color.teal, Color(red: 0.62, green: 0.45, blue: 0.78), Color.brown]
    static let laneColor = Color(red: 0.85, green: 0.6, blue: 0.2)

    private struct OP: Identifiable {
        let id: String
        let series: String
        let date: Date
        let v: Double
    }

    var body: some View {
        let pts = test.points.filter { $0.value != nil }
        let same = test.overlays.filter { !$0.lane }
        let lane = test.overlays.first { $0.lane }
        if pts.isEmpty {
            Text("Results without a number (\(Set(test.points.map(\.text)).sorted().joined(separator: ", "))) aren't charted; they're listed below.")
                .font(.caption).foregroundStyle(.secondary)
        } else {
            let sameP: [OP] = same.flatMap { o in o.points.map { OP(id: o.key + $0.d, series: o.label, date: $0.date, v: $0.v) } }
            let laneP: [OP] = (lane?.points ?? []).map { OP(id: $0.d, series: "lane", date: $0.date, v: $0.v) }
            let dom = LabAPI.xDomain(pts.map(\.date) + sameP.map(\.date) + laneP.map(\.date))
            let vals = pts.map { $0.value! } + sameP.map(\.v) + [test.ref_low, test.ref_high].compactMap { $0 }
            let lo = vals.min()!, hi = vals.max()!
            let padY = max((hi - lo) * 0.12, abs(hi) * 0.02, 0.01)
            let y0 = lo - padY, y1 = hi + padY
            let allDates = pts.map(\.date) + sameP.map(\.date) + laneP.map(\.date)
            let hitDate = Scrub.nearest(allDates, at: sel, by: { $0 })
            let top = LabChartView.niceCeil(laneP.map(\.v).max() ?? 0)
            let map = IntakeMap(y0: y0, y1: y1, top: top)
            ChartBox(test.name) { big in
                main(pts, same, sameP, dom, y0, y1, hitDate, lane, laneP, map)
                    .frame(height: big ? nil : 190)
                if !test.overlays.isEmpty { legend(same, lane) }
            }
            ForEach(test.overlays, id: \.key) { o in
                Text(caption(o)).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// intake (0 ... top, in its own unit) onto the lab's y range (y0 ... y1): Swift Charts has one y scale, so the
    /// intake is drawn in lab units and its trailing axis is labelled back in intake units
    struct IntakeMap {
        let y0: Double
        let y1: Double
        let top: Double
        func y(_ v: Double) -> Double { top > 0 ? y0 + v / top * (y1 - y0) : y0 }
        func v(_ y: Double) -> Double { top > 0 ? (y - y0) / (y1 - y0) * top : 0 }
        /// trailing ticks at 0, half and the top of the intake scale, in lab units
        var ticks: [Double] { top > 0 ? [0, top / 2, top].map(y) : [] }
    }

    /// 1, 2, 2.5, 5 x 10^k at or above v
    static func niceCeil(_ v: Double) -> Double {
        guard v > 0 else { return 0 }
        let e = pow(10, floor(log10(v)))
        for m in [1, 2, 2.5, 5, 10] as [Double] where m * e >= v { return m * e }
        return 10 * e
    }

    /// the 7-day mean of the logged days up to each day (days without a log are left out, not counted as 0)
    private func weekly(_ laneP: [OP]) -> [OP] {
        laneP.map { p in
            let w = laneP.filter { $0.date <= p.date && $0.date > p.date.addingTimeInterval(-7 * 86400) }
            return OP(id: "w" + p.id, series: "7-day", date: p.date, v: w.map(\.v).reduce(0, +) / Double(max(w.count, 1)))
        }
    }

    private func main(_ pts: [LabPoint], _ same: [LabOverlay], _ sameP: [OP], _ dom: ClosedRange<Date>, _ y0: Double, _ y1: Double,
                      _ hitDate: Date?, _ lane: LabOverlay?, _ laneP: [OP], _ map: IntakeMap) -> some View {
        let week = weekly(laneP)
        return Chart {
            // intake first and light, so the reference band and the draws stay readable over it
            ForEach(laneP) { p in
                BarMark(x: .value("Day", p.date, unit: .day), yStart: .value("Intake", y0), yEnd: .value("Intake", map.y(p.v)))
                    .foregroundStyle(Self.laneColor.opacity(0.22))
            }
            ForEach(week) { p in
                LineMark(x: .value("Day", p.date), y: .value("Intake", map.y(p.v)), series: .value("Series", "7-day intake"))
                    .foregroundStyle(Self.laneColor.opacity(0.85))
                    .lineStyle(StrokeStyle(lineWidth: 1.5))
            }
            if test.ref_low != nil || test.ref_high != nil {
                RectangleMark(xStart: .value("From", dom.lowerBound), xEnd: .value("To", dom.upperBound),
                              yStart: .value("Low", test.ref_low ?? y0), yEnd: .value("High", test.ref_high ?? y1))
                    .foregroundStyle(Color.green.opacity(0.12))
            }
            ForEach(sameP) { p in
                LineMark(x: .value("Day", p.date), y: .value("Value", p.v), series: .value("Series", p.series))
                    .foregroundStyle(color(p.series, same).opacity(0.35))
                    .lineStyle(StrokeStyle(lineWidth: 1))
            }
            ForEach(sameP) { p in
                PointMark(x: .value("Day", p.date), y: .value("Value", p.v))
                    .foregroundStyle(color(p.series, same).opacity(0.5))
                    .symbolSize(8)
            }
            ForEach(pts) { p in
                LineMark(x: .value("Day", p.date), y: .value("Value", p.value!), series: .value("Series", "Lab"))
                    .foregroundStyle(Theme.accent.opacity(0.45))
            }
            ForEach(pts) { p in
                PointMark(x: .value("Day", p.date), y: .value("Value", p.value!))
                    .foregroundStyle(p.off ? Color.orange : Theme.accent)
                    .symbolSize(50)
            }
            if let hitDate {
                ScrubRule(x: hitDate, title: LabAPI.day(hitDate), lines: tipLines(hitDate, pts, same, lane, laneP))
            }
        }
        .chartXScale(domain: dom)
        .chartYScale(domain: y0...y1)
        .chartXAxis { LabAPI.dateAxis(dom) }
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { v in
                AxisGridLine()
                AxisValueLabel { Text(v.as(Double.self).map { Fmt.num($0) } ?? "").font(.system(size: 10)) }
            }
            // the intake's own scale on the right, in its unit
            AxisMarks(position: .trailing, values: map.ticks) { v in
                AxisTick()
                AxisValueLabel {
                    Text(v.as(Double.self).map { LabOverlay.num(map.v($0)) } ?? "")
                        .font(.system(size: 9)).foregroundStyle(Self.laneColor)
                }
            }
        }
        .chartXSelection(value: $sel)
        .sensoryFeedback(.selection, trigger: hitDate)
    }

    private func color(_ series: String, _ same: [LabOverlay]) -> Color {
        let i = same.firstIndex { $0.label == series } ?? 0
        return Self.overlayColors[i % Self.overlayColors.count]
    }

    private func tipLines(_ x: Date, _ pts: [LabPoint], _ same: [LabOverlay], _ lane: LabOverlay?, _ laneP: [OP]) -> [ScrubLine] {
        var out: [ScrubLine] = []
        if let p = Scrub.at(pts, x, within: 3 * 86400, by: { $0.date }) {
            out.append(ScrubLine(name: "Lab", value: LabAPI.valueText(p, unit: test.unit), color: p.off ? Color.orange : Theme.accent))
        }
        for (i, o) in same.enumerated() {
            if let q = Scrub.at(o.points, x, within: 86400, by: { $0.date }) {
                out.append(ScrubLine(name: o.label, value: LabOverlay.num(q.v) + o.unitText,
                                     color: Self.overlayColors[i % Self.overlayColors.count]))
            }
        }
        if let lane, let q = Scrub.at(laneP, x, within: 86400, by: { $0.date }) {
            let w = laneP.filter { $0.date <= q.date && $0.date > q.date.addingTimeInterval(-7 * 86400) }.map(\.v)
            let avg = w.reduce(0, +) / Double(max(w.count, 1))
            out.append(ScrubLine(name: "Intake", value: LabOverlay.num(q.v) + lane.unitText + " (7-day " + LabOverlay.num(avg) + ")",
                                 color: Self.laneColor))
        }
        if out.isEmpty { out.append(ScrubLine(name: "", value: "nothing that day", color: Theme.muted)) }
        return out
    }

    private func legend(_ same: [LabOverlay], _ lane: LabOverlay?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Circle().fill(Theme.accent).frame(width: 7, height: 7)
                Text("Lab draws")
                RoundedRectangle(cornerRadius: 2).fill(Color.green.opacity(0.25)).frame(width: 12, height: 8).padding(.leading, 8)
                Text("Reference range")
            }
            ForEach(Array(same.enumerated()), id: \.offset) { i, o in
                HStack(spacing: 4) {
                    Capsule().fill(Self.overlayColors[i % Self.overlayColors.count].opacity(0.6)).frame(width: 12, height: 3)
                    Text(o.label)
                }
            }
            if let lane {
                HStack(spacing: 4) {
                    RoundedRectangle(cornerRadius: 1).fill(Self.laneColor.opacity(0.3)).frame(width: 6, height: 9)
                    Capsule().fill(Self.laneColor).frame(width: 10, height: 2)
                    Text(lane.label + ": daily bars, 7-day line, right axis" + (lane.unitText.isEmpty ? "" : " (" + lane.unitText.trimmingCharacters(in: .whitespaces) + "/day)"))
                }
            }
        }
        .font(.caption2).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
    }

    /// "60 days before Jun 10, 2026: 2,000 IU/day avg (40 days logged)" per draw, else when the series starts
    private func caption(_ o: LabOverlay) -> String {
        let per = o.lane ? "/day avg" : " mean"
        let recent = o.avg60.map { LabOverlay.num($0) + o.unitText + per } ?? ""
        let firstDay = o.first.map { LabAPI.day(LogDay.date($0)) } ?? ""
        if !o.before.isEmpty {
            let parts = o.before.map { b in
                "60 days before " + (b.date.map(LabAPI.day) ?? b.draw) + ": " + LabOverlay.num(b.avg) + o.unitText + per + " (\(b.days) days)"
            }
            return o.label + ": " + parts.joined(separator: "; ") + ". Last 60 days of data: " + recent + "."
        }
        let lastDraw = test.points.last.map { LabAPI.day($0.date) } ?? ""
        return o.label + ": from " + firstDay + ", after the last draw (" + lastDraw + "); " + recent + " over its last 60 days of data (\(o.n) days)."
    }
}
