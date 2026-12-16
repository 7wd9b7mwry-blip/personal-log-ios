import Charts
import SwiftUI

/// What the extra AI capacity buys (analysis.setting capacity_value via app_dev_requests' capacity;
/// analysis/capacity_value.py daily on the PC, Claude work #288). The user, 2026-12-16: "project what percentage of
/// commits and work came from having this extra quota and try to estimate how much is real progress versus not useful
/// features, wasted work, hallucinated work, fix of a fix", then "are we using all the quota", "does the work get lower
/// quality ... over more automated agent runs", "would we hit quota limits if we had no autopilot if we dropped the
/// extra max plan". The card answers those three; each bucket row opens its commits with the rule and evidence.
struct CapacityValue {
    struct Bucket: Identifiable {
        let id: String
        let label: String
        let count: Int
        let marginalPct: Double?
        let baselinePct: Double?
    }
    struct Point: Identifiable {
        let x: String
        let real: Double?
        let lo: Double?
        let hi: Double?
        let sessions: Int
        let commits: Int
        var id: String { x }
    }
    struct PlanWeek: Identifiable {
        let id: String
        let name: String
        let weekEnd: Date?
        let used: Double
        let complete: Bool
        let split: [String: Double]
    }
    let q1: String
    let q2: String
    let q3: String
    let detail: String
    let buckets: [Bucket]
    let byLanes: [Point]
    let byFillLanes: [Point]
    let byPosition: [Point]
    let byWeek: [Point]
    let weeks: [PlanWeek]
    let assumptions: [String]
    let at: Date?
    let historyDays: Double?

    static let order = ["real", "not_useful", "overhead", "wasted", "fix_of_fix", "hallucinated"]
    static let labels = ["real": "Real progress", "not_useful": "Not useful", "overhead": "Notes overhead",
                         "wasted": "Wasted", "fix_of_fix": "Fix of a fix", "hallucinated": "Hallucinated"]

    init?(_ x: Any?) {
        guard let o = x as? [String: Any], let h = o["headline"] as? [String: Any] else { return nil }
        q1 = h["q1"] as? String ?? ""
        q2 = h["q2"] as? String ?? ""
        q3 = h["q3"] as? String ?? ""
        detail = h["detail"] as? String ?? ""
        let counts = o["bucket_counts"] as? [String: Any] ?? [:]
        let b = o["buckets"] as? [String: Any] ?? [:]
        let mg = b["marginal"] as? [String: Any] ?? [:]
        let bl = b["baseline"] as? [String: Any] ?? [:]
        buckets = CapacityValue.order.map { k in
            Bucket(id: k, label: CapacityValue.labels[k] ?? k,
                   count: ((counts[k] as? [String: Any])?["all"] as? NSNumber)?.intValue ?? 0,
                   marginalPct: DevRequest.num(mg[k]), baselinePct: DevRequest.num(bl[k]))
        }
        let q2o = o["q2"] as? [String: Any] ?? [:]
        func pts(_ key: String, _ label: String) -> [Point] {
            (q2o[key] as? [[String: Any]] ?? []).compactMap { r in
                guard let x = r[label] as? String else { return nil }
                return Point(x: x, real: DevRequest.num(r["real"]), lo: DevRequest.num(r["lo"]), hi: DevRequest.num(r["hi"]),
                             sessions: (r["sessions"] as? NSNumber)?.intValue ?? 0, commits: (r["commits"] as? NSNumber)?.intValue ?? 0)
            }
        }
        byLanes = pts("by_lanes", "lanes")
        byFillLanes = pts("by_fill_rank", "fill_lanes")
        byPosition = pts("by_day_position", "position")
        byWeek = pts("by_week", "week_end").map { p in
            let d = DevRequest.date(p.x + "T12:00:00Z").map { "to " + $0.formatted(.dateTime.month(.abbreviated).day()) } ?? p.x
            return Point(x: d, real: p.real, lo: p.lo, hi: p.hi, sessions: p.sessions, commits: p.commits)
        }
        weeks = (o["q1"] as? [[String: Any]] ?? []).compactMap { r in
            guard let plan = r["plan"] as? String, let used = DevRequest.num(r["used"]) else { return nil }
            var split: [String: Double] = [:]
            for (k, v) in r["split"] as? [String: Any] ?? [:] { if let n = DevRequest.num(v) { split[k] = n } }
            return PlanWeek(id: plan + (r["week_end"] as? String ?? ""), name: r["name"] as? String ?? plan,
                            weekEnd: DevRequest.date(r["week_end"]), used: used, complete: r["complete"] as? Bool ?? false, split: split)
        }
        assumptions = o["assumptions"] as? [String] ?? []
        at = DevRequest.date(o["at"])
        historyDays = DevRequest.num(o["history_days"])
        if q1.isEmpty && q2.isEmpty { return nil }
    }

    /// One color per bucket, the same on every row and chart (never grey: grey means no data).
    static func color(_ bucket: String) -> Color {
        switch bucket {
        case "real": return Color(red: 0x17 / 255, green: 0x8a / 255, blue: 0x4c / 255)
        case "not_useful": return Color(red: 0xb0 / 255, green: 0x8a / 255, blue: 0x12 / 255)
        case "overhead": return Color(red: 0x6a / 255, green: 0x5a / 255, blue: 0xc8 / 255)
        case "wasted": return Color(red: 0xc2 / 255, green: 0x5b / 255, blue: 0x12 / 255)
        case "fix_of_fix": return Color(red: 0xd0 / 255, green: 0x40 / 255, blue: 0x70 / 255)
        default: return Color(red: 0xb0 / 255, green: 0x1e / 255, blue: 0x1e / 255)
        }
    }
}

/// Work sessions, under AI quota: the three answers, then one row per bucket (marginal vs baseline share), each opening
/// its commits; the curves on their own page.
struct CapacityValueSection: View {
    let cv: CapacityValue

    var body: some View {
        Section {
            answer("Using all the quota?", cv.q1)
            answer("Worse as automation grows?", cv.q2)
            answer("Without Max #2 and the autopilot", cv.q3)
            ForEach(cv.buckets) { b in
                NavigationLink { CapacityCommitsView(bucket: b) } label: { CapacityBucketRow(b: b) }
            }
            NavigationLink { CapacityValueDetail(cv: cv) } label: {
                Label("Quality vs automation · details", systemImage: "chart.bar.xaxis")
            }
        } header: { Text("Extra capacity: what it buys") } footer: {
            Text("Marginal = work that would not have run without Max #2 or the autopilot's fill lanes; baseline = the rest. "
                 + "Shares are of commits, each in one bucket by a stated rule"
                 + (cv.at.map { " · updated " + $0.formatted(date: .abbreviated, time: .shortened) } ?? "") + ".")
        }
    }

    private func answer(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(Theme.sub)
            Text(text).font(.caption).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 2)
    }
}

struct CapacityBucketRow: View {
    let b: CapacityValue.Bucket
    var body: some View {
        HStack(spacing: 8) {
            Circle().fill(CapacityValue.color(b.id)).frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 1) {
                Text(b.label).font(.callout)
                Text("marginal \(pct(b.marginalPct)) · baseline \(pct(b.baselinePct))").font(.caption2).foregroundStyle(Theme.sub)
            }
            Spacer()
            Text("\(b.count)").font(.caption).foregroundStyle(Theme.sub)
        }
    }
    private func pct(_ x: Double?) -> String { x.map { String(format: "%.0f %%", $0) } ?? "–" }
}

/// One bucket's commits (app_capacity_commits), newest first: the subject, the rule that put it in the bucket, the
/// session and how marginal it was; the evidence under it. One segmented control: all / marginal / baseline.
struct CapacityCommitsView: View {
    @EnvironmentObject var store: Store
    let bucket: CapacityValue.Bucket
    @State private var scope = "all"
    @State private var rows: [[String: Any]] = []
    @State private var error: String?
    @State private var loading = true

    var body: some View {
        List {
            Picker("Scope", selection: $scope) {
                Text("All").tag("all")
                Text("Marginal").tag("marginal")
                Text("Baseline").tag("baseline")
            }
            .pickerStyle(.segmented)
            if let e = error { Text(e).font(.footnote).foregroundStyle(.red) }
            if !loading && rows.isEmpty && error == nil { Text("No commits in this bucket").foregroundStyle(.secondary) }
            ForEach(rows.indices, id: \.self) { i in row(rows[i]) }
        }
        .navigationTitle(bucket.label)
        .navigationBarTitleDisplayMode(.inline)
        .trackScreen("Capacity commits")
        .task(id: scope) { await load() }
        .refreshable { await load() }
    }

    @ViewBuilder private func row(_ r: [String: Any]) -> some View {
        let ev = (r["evidence"] as? [Any] ?? []).map { "\($0)" }.filter { !$0.isEmpty }
        let meta = [r["sha"] as? String, r["session"] as? String ?? "interactive session", r["group"] as? String,
                    (DevRequest.num(r["marginal"]) ?? 0) >= 0.5 ? "marginal" : nil,
                    DevRequest.date(r["at"]).map { $0.formatted(.dateTime.month(.abbreviated).day().hour().minute()) }]
            .compactMap { $0 }.joined(separator: " · ")
        VStack(alignment: .leading, spacing: 3) {
            Text(r["subject"] as? String ?? "").font(.callout).lineLimit(3)
            Text(r["rule"] as? String ?? "").font(.caption).foregroundStyle(CapacityValue.color(bucket.id))
            if !ev.isEmpty { Text(ev.joined(separator: " · ")).font(.caption2).foregroundStyle(Theme.sub).lineLimit(3) }
            Text(meta).font(.caption2).foregroundStyle(Theme.sub)
        }
        .textSelection(.enabled)
    }

    private func load() async {
        do {
            let d = try await API(creds: store.creds).rpc("app_capacity_commits", json: ["p_bucket": bucket.id, "p_scope": scope])
            rows = (try JSONSerialization.jsonObject(with: d) as? [[String: Any]]) ?? []
            error = nil
        } catch { self.error = APIError.describe(error) }
        loading = false
    }
}

/// The curves: real-progress share (with its 95 % interval) by parallel sessions, by fill lanes running together, by
/// position in a busy day and by week; each plan's week split by who used it; the assumptions.
struct CapacityValueDetail: View {
    let cv: CapacityValue

    var body: some View {
        List {
            Section { Text(cv.detail).font(.callout).fixedSize(horizontal: false, vertical: true) }
            chartSection("By sessions running at once", cv.byLanes,
                         "Real-progress share of the commits of sessions that started with that many agent sessions running (itself included).")
            if !cv.byFillLanes.isEmpty {
                chartSection("Fill lanes running together", cv.byFillLanes,
                             "Autopilot fill / burn sessions only, by how many fill lanes ran when each started.")
            }
            chartSection("Position in a busy day", cv.byPosition,
                         "Days with at least the median number of sessions; the Nth session started that day.")
            chartSection("By week", cv.byWeek, "Main plan weeks (they end at its Tuesday reset).")
            Section {
                ForEach(cv.weeks) { w in
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(w.name) · week to \(w.weekEnd.map { $0.formatted(.dateTime.month(.abbreviated).day()) } ?? "?")"
                             + " · \(Int(w.used.rounded())) %" + (w.complete ? " at reset" : " so far"))
                            .font(.callout)
                        Text(["demand", "scheduled", "fill", "jobs"].compactMap { k in
                            w.split[k].map { "\(k) \(Int($0.rounded())) %" }
                        }.joined(separator: " · ")).font(.caption2).foregroundStyle(Theme.sub)
                    }
                }
            } header: { Text("Quota by week") } footer: {
                Text("Demand: your requests, ideas, follow-ups, the desktop session and its subagents. Jobs: resume tries, product searches, reviews and other background AI calls.")
            }
            Section("Assumptions") {
                ForEach(cv.assumptions, id: \.self) { a in Text(a).font(.caption) }
                if let d = cv.historyDays { Text("History: \(Int(d.rounded())) days").font(.caption).foregroundStyle(Theme.sub) }
            }
        }
        .navigationTitle("Extra capacity")
        .navigationBarTitleDisplayMode(.inline)
        .trackScreen("Capacity value")
    }

    @ViewBuilder private func chartSection(_ title: String, _ pts: [CapacityValue.Point], _ note: String) -> some View {
        Section {
            if pts.isEmpty { Text("Not enough sessions yet").foregroundStyle(.secondary) } else {
                Chart {
                    ForEach(pts) { p in
                        if let r = p.real {
                            BarMark(x: .value("Group", p.x), y: .value("Real", r * 100))
                                .foregroundStyle(CapacityValue.color("real").opacity(0.75))
                                .annotation(position: .top, spacing: 2) {
                                    Text("\(Int((r * 100).rounded()))%").font(.system(size: 9)).foregroundStyle(Theme.sub)
                                }
                        }
                        if let lo = p.lo, let hi = p.hi {
                            RuleMark(x: .value("Group", p.x), yStart: .value("Low", lo * 100), yEnd: .value("High", hi * 100))
                                .foregroundStyle(Theme.accent.opacity(0.7))
                                .lineStyle(StrokeStyle(lineWidth: 2))
                        }
                    }
                }
                .chartYScale(domain: 0...100)
                .chartYAxis { AxisMarks(values: [0.0, 50.0, 100.0]) { v in AxisGridLine(); AxisValueLabel { if let n = v.as(Double.self) { Text("\(Int(n))%") } } } }
                .frame(height: 150)
                Text(pts.map { "\($0.x): \($0.sessions) sessions, \($0.commits) commits" }.joined(separator: " · "))
                    .font(.caption2).foregroundStyle(Theme.sub)
            }
        } header: { Text(title) } footer: { Text(note) }
    }
}
