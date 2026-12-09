import Charts
import SwiftUI

/// The shared pieces of an entity page (analysis/out/app_cohesion_2026-12-06.md; the user picked "B and A" on Q226):
/// every entity (a lab test, a urine pad, a muscle, an EEG marker, a night) has one page built from the same parts:
/// header (EntityHeader), chart (EntitySeriesChart: its own scrub, downsampled, span menu, band), "What moves it"
/// (EntityDriversSection: top 3 + All), the AI's look (EntityAskSection), history with edit, related pages.
/// A metric whose entity has such a page opens it (MetricView redirects, EntityPages.home); the full report view of
/// the metric stays one tap away (EntityRoute.analysis).

/// Value, date, status and one sentence, the same on every entity page.
struct EntityHeader: View {
    let value: String
    var date: String?
    var status: String?
    var statusKind: Pill.Kind = .info
    var off = false
    var sentence: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(value).font(.title3.weight(.semibold).monospacedDigit())
                    .foregroundStyle(off ? Color.orange : Color.primary)
                    .lineLimit(1).minimumScaleFactor(0.7)
                if let status { Pill(text: status, kind: statusKind) }
                Spacer()
                if let date { Text(date).font(.caption).foregroundStyle(.secondary) }
            }
            if let sentence, !sentence.isEmpty {
                Text(sentence).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Bucketed min / max so a chart never draws more than a few hundred marks (the user: "Don't have all graphs be
/// responsive for one click at once. It makes page laggy."); the extremes survive.
enum Downsample {
    static func minMax(_ s: [DayValue], max n: Int = 300) -> [DayValue] {
        guard s.count > n, n >= 4 else { return s }
        let buckets = n / 2
        let size = Double(s.count) / Double(buckets)
        var out: [DayValue] = []
        out.reserveCapacity(n)
        for b in 0..<buckets {
            let lo = Int(Double(b) * size), hi = min(s.count, Int(Double(b + 1) * size))
            guard lo < hi else { continue }
            let slice = s[lo..<hi]
            guard let mn = slice.min(by: { $0.value < $1.value }), let mx = slice.max(by: { $0.value < $1.value }) else { continue }
            if mn.day == mx.day { out.append(mn) } else { out += mn.day < mx.day ? [mn, mx] : [mx, mn] }
        }
        return out
    }
}

/// One daily series as the entity pages draw it: line + dots, an optional band (reference / usual range), the span
/// menu with pinch, and a scrub that belongs to this chart alone (never one selection redrawing every chart on a page).
/// The points are downsampled once, in init, not in body.
struct EntitySeriesChart: View {
    let title: String
    let format: (Double) -> String
    let band: ClosedRange<Double>?
    let bandLabel: String
    private let pts: [DayValue]
    private let opts: [ChartSpan]
    @State private var span: ChartSpan = .all
    @State private var sel: Date?

    init(_ title: String, days: [DayValue], band: ClosedRange<Double>? = nil, bandLabel: String = "usual",
         format: @escaping (Double) -> String) {
        self.title = title
        self.format = format
        self.band = band
        self.bandLabel = bandLabel
        pts = Downsample.minMax(days)
        opts = ChartSpan.options(days.map(\.day))
    }

    var body: some View {
        let hit = Scrub.nearest(pts, at: sel, by: { $0.day })
        ChartBox(title, span: $span, options: opts) { big in
            Chart {
                if let band, let a = pts.first?.day, let b = pts.last?.day {
                    RectangleMark(xStart: .value("From", a), xEnd: .value("To", b),
                                  yStart: .value("Low", band.lowerBound), yEnd: .value("High", band.upperBound))
                        .foregroundStyle(Theme.good.opacity(0.12))
                }
                ForEach(pts) { d in
                    LineMark(x: .value("Day", d.day), y: .value(title, d.value)).interpolationMethod(.monotone)
                        .foregroundStyle(Theme.accent)
                    if pts.count <= 120 {
                        PointMark(x: .value("Day", d.day), y: .value(title, d.value)).symbolSize(14)
                            .foregroundStyle(band.map { $0.contains(d.value) } == false ? Color.orange : Theme.accent)
                    }
                }
                if let hit {
                    PointMark(x: .value("Day", hit.day), y: .value(title, hit.value)).symbolSize(60).foregroundStyle(Theme.accent)
                    ScrubRule(x: hit.day, title: Scrub.utcDay(hit.day),
                              lines: [ScrubLine(name: title, value: format(hit.value))]
                                + (band.map { [ScrubLine(name: bandLabel, value: format($0.lowerBound) + "–" + format($0.upperBound))] } ?? []))
                }
            }
            .chartXSelection(value: $sel)
            .chartYScale(domain: .automatic(includesZero: false))
            .chartWindow($span, options: opts, last: pts.last?.day)
            .frame(height: big ? nil : 190)
        }
    }
}

/// "What moves it" on an entity page: the top 3 levers of a metric from the report (each opens its pair), or its
/// strongest relationships when it isn't a key metric; "All" opens the metric's full report view. Never empty.
struct EntityDriversSection: View {
    @EnvironmentObject var store: Store
    let id: Int
    var title = "What moves it"
    var name: String? = nil   // the metric in the empty line ("Biceps fatigue")

    var body: some View {
        Section {
            if let r = store.report {
                let drivers = (r.key(id)?.drivers ?? []).filter { $0.factor != true }
                let related = r.pairs(with: id)
                if !drivers.isEmpty {
                    ForEach(drivers.prefix(3)) { d in
                        NavigationLink(value: Route.pair(lever: d.lever, target: id)) { driverRow(r, d) }
                    }
                } else if !related.isEmpty {
                    ForEach(related.prefix(3)) { p in
                        NavigationLink(value: Route.pair(lever: p.other(than: id), target: id)) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(r.name(p.other(than: id))).font(.subheadline.weight(.semibold))
                                Text((p.sign > 0 ? "moves with it" : p.sign < 0 ? "moves against it" : "linked") + (p.robust ? " · robust" : " · tentative"))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                } else {
                    Text("Nothing estimated for \(name ?? r.name(id)) yet: no lever passes into the report for it. The full view has its chart and the AI's look.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                let more = max(drivers.count, related.count)
                NavigationLink(value: EntityRoute.analysis(id)) {
                    Text(more > 3 ? "All \(more): chart, what it moves, related" : "Full view: chart, what it moves, related")
                        .font(.subheadline).foregroundStyle(Theme.accent)
                }
            } else {
                Text(store.reportError ?? "Loading the analysis…").font(.footnote).foregroundStyle(.secondary)
            }
        } header: { Text(title) }
    }

    private func driverRow(_ r: ReportData, _ d: REffect) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(r.name(d.lever)).font(.subheadline.weight(.semibold))
                Spacer()
                Text(String(format: "%+.2f", ReportData.helpSigned(d))).font(.subheadline.monospacedDigit())
                    .foregroundStyle(d.good == true ? Theme.good : Theme.warn)
            }
            Text(r.effectLabel(d.lever, good: d.good) + (d.lag > 0 ? " · the day before" : "") + " · \(d.n ?? 0) days")
                .font(.caption).foregroundStyle(d.good == true ? Theme.good : Theme.warn)
        }
    }
}

/// The AI's look at the entity's metric (app-insight page "metric"; for a lab test it reads every result and what is
/// charted with it), on a List page.
/// It sits first on the page, right under the header (the user: "Let's start with AI summaries at top"), and as a
/// section header, not a row: no white list cell around the blue bubble ("avoid this outer white bubble"), and its
/// rows' links don't get the list's own chevron on top of theirs. The header's own text inset is zeroed so the bubble
/// spans the same width as the cards below (the user: "widened to the size of the other tabs").
struct EntityAskSection: View {
    @EnvironmentObject var store: Store
    let id: Int
    var body: some View {
        Section {
            EmptyView()
        } header: {
            InsightCard(page: .metric(id))   // written on open, no button (phone request #3)
                .textCase(nil)
                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                .environment(\.entityHere, store.report.flatMap { EntityPages.home(of: id, $0) })
        }
    }
}

private struct EntityHereKey: EnvironmentKey {
    static let defaultValue: EntityRoute? = nil
}

extension EnvironmentValues {
    /// the entity page the AI summary sits on (muscle, lab test, EEG marker): its metric links that would redirect
    /// back to this same page open the metric's full view instead (phone request #71: biceps fatigue's chart on the
    /// Biceps page brought you back to the Biceps page)
    var entityHere: EntityRoute? {
        get { self[EntityHereKey.self] }
        set { self[EntityHereKey.self] = newValue }
    }
}

extension EntityPages {
    static func home(of id: Int, _ r: ReportData) -> EntityRoute? {
        guard let m = r.metric(id) else { return nil }
        return home(m.key, name: m.name, id: id)
    }

    /// A metric link on the page `here`: the metric's full view when the metric's own page is `here` (the plain
    /// metric route would redirect back to it), else nil (follow the route as is).
    static func stayOff(_ route: Route?, here: EntityRoute?, _ r: ReportData?) -> EntityRoute? {
        guard let here, let r, case let .metric(id)? = route, home(of: id, r) == here else { return nil }
        return .analysis(id)
    }
}

/// A metric's full report view (chart, drivers, sweet spots, what it drives, related, AI) without the redirect to its
/// entity page: the entity page's "All" / Analysis rows open this.
struct MetricAnalysisPage: View {
    @EnvironmentObject var store: Store
    let id: Int

    var body: some View {
        ZStack {
            Theme.page.ignoresSafeArea()
            if let r = store.report {
                MetricView(r: r, id: id, redirect: false)
            } else {
                Muted(text: store.reportError ?? "Loading the analysis…")
            }
        }
        .task { if store.report == nil { await store.refreshReport() } }
    }
}

/// An EEG marker / headband metric's page (option A for EEG markers): value against your usual range, the chart with
/// that band, what moves it, the AI's look, every night's value, and the headband pages it comes from.
struct EEGMetricPage: View {
    @EnvironmentObject var store: Store
    let id: Int
    @State private var days: [DayValue] = []
    @State private var loaded = false
    @State private var error: String?
    @State private var allNights = false

    private var meta: RMetric? { store.report?.metric(id) }

    /// your usual range: mean ± 1 SD of the values before the latest (needs 4+)
    private var usual: ClosedRange<Double>? {
        let v = days.dropLast().map(\.value)
        guard v.count >= 4 else { return nil }
        let m = v.reduce(0, +) / Double(v.count)
        let sd = (v.map { ($0 - m) * ($0 - m) }.reduce(0, +) / Double(v.count - 1)).squareRoot()
        return (m - sd)...(m + sd)
    }

    private func fmt(_ v: Double) -> String { Units.format(v, meta?.unit, weightUnit: store.report?.weightUnit ?? "lb") }

    var body: some View {
        List {
            if let error { Text(error).foregroundStyle(.red).font(.footnote) }
            Section {
                if let last = days.last {
                    let u = usual
                    EntityHeader(value: fmt(last.value), date: Scrub.utcDay(last.day),
                                 status: u.map { $0.contains(last.value) ? "usual" : last.value > $0.upperBound ? "above usual" : "below usual" },
                                 statusKind: u.map { $0.contains(last.value) ? Pill.Kind.good : Pill.Kind.warn } ?? Pill.Kind.info,
                                 sentence: u.map { "Usual range (mean ± 1 SD of \(days.count - 1) earlier days): \(fmt($0.lowerBound))–\(fmt($0.upperBound))." }
                                    ?? "\(days.count) day\(days.count == 1 ? "" : "s") so far; the usual range shows from 5.")
                } else if loaded {
                    Text("No values in the last year yet. A marker added recently fills in after the next report run.")
                        .font(.footnote).foregroundStyle(.secondary)
                } else {
                    ProgressView()
                }
            }
            // AI first, right under the header (the user: "Let's start with AI summaries at top")
            EntityAskSection(id: id)
            if !days.isEmpty {
                Section { EntitySeriesChart(meta?.name ?? "Value", days: days, band: usual, bandLabel: "usual", format: fmt) }
            }
            EntityDriversSection(id: id, name: meta?.name)
            if !days.isEmpty {
                Section {
                    let rows = Array(days.reversed())
                    ForEach(allNights ? rows : Array(rows.prefix(7))) { d in
                        HStack {
                            Text(Scrub.utcDay(d.day))
                            Spacer()
                            Text(fmt(d.value)).monospacedDigit()
                                .foregroundStyle(usual.map { $0.contains(d.value) } == false ? Color.orange : Color.primary)
                        }
                    }
                    if rows.count > 7 {
                        Button(allNights ? "Show fewer" : "Show all \(rows.count)") { allNights.toggle() }
                    }
                } header: { Text("History") } footer: { Text("Computed from the headband each night / recording; correct a recording on its day page.") }
            }
            Section("Related") {
                NavigationLink(value: EntityRoute.eegNights) { Label("Scored nights: brain age, deep sleep, markers", systemImage: "moon.stars") }
                NavigationLink(value: EntityRoute.eeg) { Label("Headband (EEG): recordings by day", systemImage: "brain.head.profile") }
            }
        }
        .navigationTitle(meta?.name ?? "EEG marker")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            do { days = try await store.metricSeries(id) } catch { self.error = APIError.describe(error) }
            loaded = true
        }
    }
}

/// One edit grammar (app cohesion #307): tap edits, swipe deletes, and a delete with no way back asks first, the
/// same everywhere (lab / urine already did). Where the server keeps a deleted row (lab results) the page offers
/// Restore instead.
struct PendingDelete: Identifiable {
    let id = UUID()
    let title: String              // "Delete 2 × Oatmeal?"
    let run: () async -> Void
}

extension View {
    /// The delete confirmation for a swipe: set the binding from the swipe button, the dialog does the rest.
    func confirmDelete(_ p: Binding<PendingDelete?>) -> some View {
        confirmationDialog(p.wrappedValue?.title ?? "Delete?",
                           isPresented: Binding(get: { p.wrappedValue != nil }, set: { if !$0 { p.wrappedValue = nil } }),
                           titleVisibility: .visible, presenting: p.wrappedValue) { d in
            Button("Delete", role: .destructive) { Task { await d.run() } }
        }
    }
}
