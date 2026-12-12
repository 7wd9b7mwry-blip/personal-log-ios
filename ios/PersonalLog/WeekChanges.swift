import Charts
import SwiftUI

/// The weekly "What changed" card (public.app_week_changes, analysis/week_changes.py): the last 7 days against the
/// 4 weeks before, judged against my own week-to-week noise. The card (Report > Analysis, top) shows one moved
/// outcome per group with its sparkline, the behaviors that changed most and next week's focus; a tap opens the
/// details: every moved outcome with the levers that go with the move, every behavior, trials, model / data health.

private func wcNum(_ v: Any?) -> Double? { (v as? NSNumber)?.doubleValue }

private let wcDay: DateFormatter = {
    let f = DateFormatter()
    f.calendar = Calendar(identifier: .gregorian)
    f.locale = Locale(identifier: "en_US_POSIX")
    f.timeZone = TimeZone.current
    f.dateFormat = "yyyy-MM-dd"
    return f
}()

/// A metric's last 35 days: this week's points in the accent color, the 4 weeks before in gray, the usual as a dashed
/// line.
struct WeekSpark: View {
    let points: [[Any]]
    let usual: Double?
    let end: String?

    private var days: [(Date, Double, Bool)] {
        let endDate = end.flatMap { wcDay.date(from: $0) } ?? Date()
        let weekStart = Calendar.current.date(byAdding: .day, value: -6, to: endDate) ?? endDate
        return points.compactMap { p -> (Date, Double, Bool)? in
            guard p.count == 2, let s = p[0] as? String, let d = wcDay.date(from: s), let v = wcNum(p[1]) else { return nil }
            return (d, v, d >= weekStart)
        }
    }

    var body: some View {
        let pts = days
        Chart {
            ForEach(Array(pts.enumerated()), id: \.offset) { _, p in
                LineMark(x: .value("Day", p.0), y: .value("Value", p.1))
                    .interpolationMethod(.monotone).foregroundStyle(Theme.muted.opacity(0.5))
                PointMark(x: .value("Day", p.0), y: .value("Value", p.1))
                    .symbolSize(p.2 ? 18 : 6).foregroundStyle(p.2 ? Theme.accent : Theme.muted.opacity(0.6))
            }
            if let usual {
                RuleMark(y: .value("Usual", usual)).lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                    .foregroundStyle(Theme.muted.opacity(0.7))
            }
        }
        .chartXAxis(.hidden).chartYAxis(.hidden)
        .chartYScale(domain: .automatic(includesZero: false))
    }
}

/// One moved outcome or changed behavior: the line in words, its size against the usual noise, a sparkline.
struct WeekChangeRow: View {
    let item: [String: Any]
    var showLinks = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(item["text"] as? String ?? "").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 6) {
                        if let b = item["better"] as? Bool { Pill(text: b ? "better" : "worse", kind: b ? .good : .warn) }
                        Muted(text: item["size"] as? String ?? "").font(.system(size: 12))
                    }
                }
                Spacer(minLength: 0)
                WeekSpark(points: item["spark"] as? [[Any]] ?? [], usual: wcNum(item["usual"]), end: item["end"] as? String)
                    .frame(width: 84, height: 34)
            }
            if showLinks {
                ForEach(Array((item["links"] as? [[String: Any]] ?? []).enumerated()), id: \.offset) { _, l in
                    Text(((l["possible"] as? Bool) == true ? "" : "Goes with: ") + (l["text"] as? String ?? "")).font(.system(size: 13)).foregroundStyle(Theme.sub)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let note = item["links_note"] as? String { Muted(text: note).font(.system(size: 12)) }
            }
        }
        .padding(.vertical, 8)
        .overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: 1) }
    }
}

/// Report > Analysis, top: the card; a tap opens WeekChangesView.
struct WeekChangesCard: View {
    @EnvironmentObject var store: Store
    @State private var data: [String: Any] = [:]
    @State private var error: String?

    var body: some View {
        Group {
            if let error {
                Card(title: "What changed this week") { Muted(text: error) }
            } else if !data.isEmpty {
                Card(title: "What changed this week", intro: data["headline"] as? String) {
                    let outcomes = data["outcomes"] as? [[String: Any]] ?? []
                    let keys = data["card_outcomes"] as? [String] ?? []
                    let shown = keys.compactMap { k in outcomes.first { ($0["key"] as? String) == k } }
                    NavigationLink(value: Route.weekChanges) {
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(Array(shown.enumerated()), id: \.offset) { _, o in WeekChangeRow(item: o) }
                            if shown.isEmpty { Muted(text: "No outcome moved beyond its usual week-to-week range.").padding(.vertical, 6) }
                            let beh = (data["behaviors"] as? [[String: Any]] ?? []).filter { $0["beyond_usual"] as? Bool == true }.prefix(3)
                            if !beh.isEmpty {
                                SubHeader(text: "What you did differently")
                                ForEach(Array(beh.enumerated()), id: \.offset) { _, b in
                                    Text(b["text"] as? String ?? "").font(.system(size: 13)).foregroundStyle(Theme.text)
                                        .fixedSize(horizontal: false, vertical: true).padding(.vertical, 2)
                                }
                            }
                            if let f = data["focus"] as? [String: Any], let t = f["text"] as? String {
                                SubHeader(text: "Focus for next week")
                                Text(t).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.accent)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            HStack {
                                Muted(text: "Links, trials, model and data health").font(.system(size: 12))
                                Spacer()
                                Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.muted.opacity(0.6))
                            }
                            .padding(.top, 8)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .task { await load() }
    }

    private func load() async {
        do {
            let d = try await API(creds: store.creds).rpc("app_week_changes")
            data = (try JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// The details: every moved outcome with what goes with it, every behavior, trials, model / data health, the focus.
struct WeekChangesView: View {
    @EnvironmentObject var store: Store
    @State private var data: [String: Any] = [:]
    @State private var error: String?

    var body: some View {
        ZStack {
            Theme.page.ignoresSafeArea()
            ScrollView {
                LazyVStack(spacing: 14) {
                    if let error { Card { Muted(text: error) } }
                    if !data.isEmpty { content }
                }
                .reportPage(pdf: "What changed")
            }
            .refreshable { await load() }
        }
        .navigationTitle("What changed")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
    }

    @ViewBuilder private var content: some View {
        if let f = data["focus"] as? [String: Any] {
            Card(title: "Focus for next week") {
                Text(f["text"] as? String ?? "").font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.accent)
                    .fixedSize(horizontal: false, vertical: true)
                if let why = f["why"] as? String { Muted(text: why).padding(.top, 4).fixedSize(horizontal: false, vertical: true) }
            }
        }
        let outcomes = data["outcomes"] as? [[String: Any]] ?? []
        Card(title: "Outcomes that moved", intro: data["headline"] as? String) {
            if outcomes.isEmpty { Muted(text: "None beyond the usual week-to-week range.") }
            ForEach(Array(outcomes.enumerated()), id: \.offset) { _, o in WeekChangeRow(item: o, showLinks: true) }
        }
        let beh = data["behaviors"] as? [[String: Any]] ?? []
        if !beh.isEmpty {
            Card(title: "What you did", intro: "Ordered by how unusual the change is for you.") {
                ForEach(Array(beh.enumerated()), id: \.offset) { _, b in WeekChangeRow(item: b) }
            }
        }
        let trials = data["trials"] as? [[String: Any]] ?? []
        Card(title: "Trials this week") {
            if trials.isEmpty { Muted(text: "No trial collected anything this week.") }
            ForEach(Array(trials.enumerated()), id: \.offset) { _, t in
                CardRow { Text(t["text"] as? String ?? "").font(.system(size: 13)).foregroundStyle(Theme.text).fixedSize(horizontal: false, vertical: true) }
            }
        }
        let air = data["home_air"] as? [[String: Any]] ?? []
        if !air.isEmpty {
            Card(title: "Indoor air", intro: "Kitchen and bathroom PM2.5 episodes, the biggest this week with their likely source.") {
                ForEach(Array(air.enumerated()), id: \.offset) { _, a in
                    CardRow { Text(a["text"] as? String ?? "").font(.system(size: 13)).foregroundStyle(Theme.text).fixedSize(horizontal: false, vertical: true) }
                }
            }
        }
        let health = data["health"] as? [[String: Any]] ?? []
        Card(title: "Model and data health") {
            if health.isEmpty {
                Muted(text: "No skill drops, failing jobs, new sensor problems or sources gone quiet this week.")
            }
            ForEach(Array(health.enumerated()), id: \.offset) { _, h in
                CardRow { Text(h["text"] as? String ?? "").font(.system(size: 13)).foregroundStyle(Theme.text).fixedSize(horizontal: false, vertical: true) }
            }
            if let c = data["check"] as? [String: Any], let n = c["n"] as? Int, n > 0, let s = wcNum(c["share"]) {
                Muted(text: "Past moved weeks where the gated estimates pointed the right way: \(Int((s * 100).rounded()))% of \(n) (in-sample).")
                    .padding(.top, 6).fixedSize(horizontal: false, vertical: true)
            }
        }
        if let m = data["method"] as? String {
            Card(title: "How this is computed") { Muted(text: m).fixedSize(horizontal: false, vertical: true) }
        }
    }

    private func load() async {
        do {
            let d = try await API(creds: store.creds).rpc("app_week_changes")
            data = (try JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}
