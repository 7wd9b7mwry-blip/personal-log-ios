import SwiftUI

/// Coverage (public.app_integrations' 'coverage', analysis.coverage_summary): for each wearable / sensor / sync, the
/// time it was expected to log over the last 14 days (learned from its own history: by room, asleep, worn), how much
/// of it was missing and every gap with its cause. analysis/coverage_watch.py writes it each morning.
struct CoverageSource: Identifiable, Hashable {
    let id: String
    let name: String
    let status: String
    let gapMin: Int
    let expectedMin: Int
    let coveredMin: Int
    let since: String
    let days: [CoverageDay]
    let gaps: [CoverageGap]

    init(_ x: [String: Any]) {
        id = x["source"] as? String ?? ""
        name = x["name"] as? String ?? id
        status = x["status"] as? String ?? ""
        gapMin = (x["gap_min"] as? NSNumber)?.intValue ?? 0
        expectedMin = (x["expected_min"] as? NSNumber)?.intValue ?? 0
        coveredMin = (x["covered_min"] as? NSNumber)?.intValue ?? 0
        since = x["since"] as? String ?? ""
        days = (x["by_day"] as? [[String: Any]] ?? []).map(CoverageDay.init)
        gaps = (x["gaps"] as? [[String: Any]] ?? []).map(CoverageGap.init)
    }

    /// "92 % of 210 h" or the status in words
    var summary: String {
        if expectedMin > 0 {
            let pct = Int((Double(coveredMin) / Double(expectedMin) * 100).rounded())
            return "\(pct) % of \(expectedMin / 60) h expected"
        }
        switch status {
        case "learning": return "learning when to expect it"
        case "silent": return "silent (stopped or replaced)"
        default: return "not expected"
        }
    }

    static func hm(_ m: Int) -> String { m >= 60 ? "\(m / 60) h \(String(format: "%02d", m % 60)) min" : "\(m) min" }
}

struct CoverageDay: Hashable {
    let day: String
    let gapMin: Int
    let status: String

    init(_ x: [String: Any]) {
        day = x["day"] as? String ?? ""
        gapMin = (x["gap_min"] as? NSNumber)?.intValue ?? 0
        status = x["status"] as? String ?? ""
    }
}

struct CoverageGap: Hashable {
    let day, from, to, context, cause: String
    let minutes: Int

    init(_ x: [String: Any]) {
        day = x["day"] as? String ?? ""
        from = x["from_et"] as? String ?? ""
        to = x["to_et"] as? String ?? ""
        context = x["context"] as? String ?? ""
        cause = x["cause"] as? String ?? ""
        minutes = (x["min"] as? NSNumber)?.intValue ?? 0
    }
}

/// The Report tab's "Data gaps yesterday" (public.app_coverage): shown only when a wearable / sensor was silent 30+
/// min while expected yesterday, or an alert source stopped for good in the last 14 days (#2269). Always has a 1-pt
/// child so its fetch runs (an empty container never does).
struct CoverageReportCard: View {
    @EnvironmentObject var store: Store
    @State private var sources: [CoverageSource] = []

    var body: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: 1)
            if !sources.isEmpty {
                Card(title: "Data gaps yesterday") {
                    ForEach(sources) { s in CoverageReportRow(source: s) }
                    Muted(text: "More > Integrations > Coverage has 14 days.").padding(.top, 4)
                }
            }
        }
        .task { await load() }
    }

    private func load() async {
        guard let d = try? await API(creds: store.creds).rpc("app_coverage"),
              let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return }
        sources = (j["sources"] as? [[String: Any]] ?? []).map(CoverageSource.init)
    }
}

struct CoverageReportRow: View {
    let source: CoverageSource

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(source.status == "silent" ? "\(source.name): stopped, no data since \(source.since)"
                                           : "\(source.name): \(CoverageSource.hm(source.gapMin))")
                .font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text)
            ForEach(source.gaps, id: \.self) { g in
                Text("\(g.from)-\(g.to)\(g.cause.isEmpty ? "" : ": " + g.cause)")
                    .font(.system(size: 13)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 4)
    }
}

/// The list: sources with gaps first, a 14-day strip each; tap for the gaps.
struct CoverageView: View {
    let sources: [CoverageSource]

    var body: some View {
        List {
            Section {
                Text("Expected from each source's own history: when it usually logs by room, asleep or worn. A gap is time it was expected and silent, at least 30 min.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section("Last 14 days") {
                ForEach(sources) { s in
                    NavigationLink { CoverageSourceView(source: s) } label: { CoverageRow(source: s) }
                }
            }
        }
        .navigationTitle("Coverage")
    }
}

struct CoverageRow: View {
    let source: CoverageSource

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(source.name)
                Spacer()
                Text(source.gapMin > 0 ? CoverageSource.hm(source.gapMin) : "no gaps")
                    .font(.caption).foregroundStyle(source.gapMin > 0 ? Color.orange : Color.secondary)
            }
            CoverageStrip(days: source.days)
            Text(source.summary).font(.caption2).foregroundStyle(.secondary)
        }
    }
}

/// One cell per day, oldest left: green no gap, orange a gap (darker = longer), grey not judged.
struct CoverageStrip: View {
    let days: [CoverageDay]

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Array(days.reversed()), id: \.day) { d in
                RoundedRectangle(cornerRadius: 2).fill(color(d)).frame(height: 8)
            }
        }
    }

    private func color(_ d: CoverageDay) -> Color {
        if d.gapMin > 0 { return Color.orange.opacity(min(1, 0.35 + Double(d.gapMin) / 480)) }
        return d.status == "ok" ? Color.green.opacity(0.6) : Color.gray.opacity(0.25)
    }
}

struct CoverageSourceView: View {
    let source: CoverageSource

    var body: some View {
        List {
            Section {
                CoverageStrip(days: source.days)
                Text(source.summary).font(.footnote).foregroundStyle(.secondary)
            }
            Section(source.gaps.isEmpty ? "No gaps while expected" : "Gaps while expected") {
                ForEach(source.gaps, id: \.self) { g in CoverageGapRow(gap: g) }
            }
        }
        .navigationTitle(source.name)
    }
}

struct CoverageGapRow: View {
    let gap: CoverageGap

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("\(gap.day) \(gap.from)-\(gap.to) · \(CoverageSource.hm(gap.minutes))").font(.subheadline.weight(.semibold))
            if !gap.cause.isEmpty { Text(gap.cause).font(.footnote) }
            if !gap.context.isEmpty { Text(gap.context).font(.caption).foregroundStyle(.secondary) }
        }
    }
}
