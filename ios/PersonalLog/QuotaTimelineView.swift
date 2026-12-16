import Charts
import SwiftUI

/// The AI pool's timeline (analysis.setting quota_timeline via app_dev_requests' timeline; analysis/quota_timeline.py
/// on the PC every 10 minutes): every plan simulated together hour by hour in the router's order, from now to the last
/// weekly reset (the user 2026-12-16: "some kind of overall timeline projection that takes into account the velocity
/// that each subscription, plan, etc gets used and considers when they reset").
struct QuotaTimeline {
    struct Point: Identifiable {
        let plan: String
        let at: Date
        let pct: Double
        var id: String { "\(plan)\(at.timeIntervalSince1970)\(pct)" }
    }
    struct Plan: Identifiable {
        let id: String          // backend
        let name: String
        let points: [Point]
        let resets: Date?
        let atReset: Double?
        let fullAt: Date?       // hits 100 % before its reset
        let fullAgainAt: Date?  // full again in the window after it
    }
    let plans: [Plan]
    let stalls: [(Date, Date)]
    let summary: String
    let start: Date
    let end: Date

    init?(_ x: Any?) {
        guard let o = x as? [String: Any], let s = DevRequest.date(o["at"]), let e = DevRequest.date(o["end"]) else { return nil }
        start = s
        end = e
        summary = o["summary"] as? String ?? ""
        plans = (o["plans"] as? [[String: Any]] ?? []).compactMap { p in
            guard let b = p["backend"] as? String else { return nil }
            let name = p["name"] as? String ?? b
            let pts: [Point] = (p["points"] as? [[Any]] ?? []).compactMap { a in
                guard a.count == 2, let d = DevRequest.date(a[0]), let v = DevRequest.num(a[1]) else { return nil }
                return Point(plan: name, at: d, pct: v)
            }
            return Plan(id: b, name: name, points: pts, resets: DevRequest.date(p["resets_at"]),
                        atReset: DevRequest.num(p["at_reset"]), fullAt: DevRequest.date(p["full_at"]),
                        fullAgainAt: DevRequest.date(p["full_again_at"]))
        }
        stalls = (o["stalls"] as? [[String: Any]] ?? []).compactMap { s in
            guard let a = DevRequest.date(s["from"]), let b = DevRequest.date(s["to"]) else { return nil }
            return (a, b)
        }
        if plans.isEmpty { return nil }
    }

    /// One color per plan, the same wherever the plan appears (never grey: grey means no data).
    static func color(_ backend: String) -> Color {
        switch backend {
        case "claude_cli": return Theme.accent
        case "claude_cli_2": return Color(red: 0x0e / 255, green: 0x8a / 255, blue: 0x9a / 255)
        case "codex": return Color(red: 0x17 / 255, green: 0x8a / 255, blue: 0x4c / 255)
        case "claude_api": return Color(red: 0xc2 / 255, green: 0x5b / 255, blue: 0x12 / 255)
        default: return Color(red: 0xb0 / 255, green: 0x3a / 255, blue: 0x8c / 255)
        }
    }
}

/// The chart at the top of Work sessions > AI quota: one line per plan (% of its weekly window, the API's % of its
/// monthly cap), each reset marked, a 100 % line, a plan filling before its reset ringed, the hours when every plan is
/// full shaded; its own scrub (preferences: each chart its own selection). The summary line under it.
struct QuotaTimelineChart: View {
    let tl: QuotaTimeline
    @State private var picked: Date?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            chart.frame(height: 190)
            legend
            if !tl.summary.isEmpty {
                Text(tl.summary).font(.caption).foregroundStyle(Theme.sub).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 4)
    }

    private var chart: some View {
        Chart {
            ForEach(Array(tl.stalls.enumerated()), id: \.offset) { _, s in
                RectangleMark(xStart: .value("From", s.0), xEnd: .value("To", s.1))
                    .foregroundStyle(Color.red.opacity(0.10))
            }
            RuleMark(y: .value("Full", 100))
                .foregroundStyle(Theme.muted.opacity(0.6))
                .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
            ForEach(tl.plans) { p in
                ForEach(p.points) { pt in
                    LineMark(x: .value("When", pt.at), y: .value("Used", pt.pct), series: .value("Plan", p.name))
                        .foregroundStyle(QuotaTimeline.color(p.id))
                        .lineStyle(StrokeStyle(lineWidth: 2))
                }
                if let r = p.resets, r <= tl.end {   // the reset: where the line drops to 0
                    PointMark(x: .value("Reset", r), y: .value("Used", p.atReset ?? 0))
                        .symbol(.diamond).symbolSize(40)
                        .foregroundStyle(QuotaTimeline.color(p.id))
                }
                ForEach([p.fullAt, p.fullAgainAt].compactMap { $0 }, id: \.self) { f in   // full before its reset
                    PointMark(x: .value("Full", f), y: .value("Used", 100))
                        .symbol { Circle().strokeBorder(Color.red, lineWidth: 2).frame(width: 11, height: 11) }
                        .annotation(position: .top, spacing: 1) {
                            Text("full").font(.system(size: 9, weight: .semibold)).foregroundStyle(Color.red)
                        }
                }
            }
            if let x = picked, let at = snapped(x) {
                ScrubRule(x: at, title: Scrub.dayTime(at), lines: tl.plans.compactMap { p in
                    value(p, at).map { ScrubLine(name: p.name, value: "\(Int($0.rounded()))%", color: QuotaTimeline.color(p.id)) }
                })
            }
        }
        .chartLegend(.hidden)
        .chartYScale(domain: 0...108)
        .chartYAxis { AxisMarks(values: [0.0, 50.0, 100.0]) { v in AxisGridLine(); AxisValueLabel { if let n = v.as(Double.self) { Text("\(Int(n))%") } } } }
        .chartXScale(domain: tl.start...tl.end)
        .chartXAxis {
            AxisMarks(values: .stride(by: .day)) { v in
                AxisGridLine()
                AxisValueLabel { if let d = v.as(Date.self) { Text(d.formatted(.dateTime.weekday(.abbreviated))) } }
            }
        }
        .chartXSelection(value: $picked)
        .sensoryFeedback(.selection, trigger: picked.flatMap(snapped))
    }

    private var legend: some View {
        HStack(spacing: 10) {
            ForEach(tl.plans) { p in
                HStack(spacing: 4) {
                    Circle().fill(QuotaTimeline.color(p.id)).frame(width: 7, height: 7)
                    Text(p.name).font(.system(size: 11)).foregroundStyle(Theme.sub)
                }
            }
            Spacer(minLength: 0)
        }
    }

    /// The scrub snaps to the hour.
    private func snapped(_ x: Date) -> Date? {
        guard x >= tl.start, x <= tl.end else { return nil }
        let h = (x.timeIntervalSince(tl.start) / 3600).rounded()
        return min(tl.start.addingTimeInterval(h * 3600), tl.end)
    }

    /// A plan's projected % at a time: the last point at or before it.
    private func value(_ p: QuotaTimeline.Plan, _ at: Date) -> Double? {
        p.points.last { $0.at <= at }?.pct ?? p.points.first?.pct
    }
}
