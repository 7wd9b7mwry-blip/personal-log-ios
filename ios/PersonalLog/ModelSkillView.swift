import SwiftUI
import Charts

/// Model skill history (analysis.model_skill through public.app_model_skill_history, feature request #78): every
/// model's held-out skill, the weekly self-test's pass / fail and the planted-effect recovery (power, bias, interval
/// coverage, false-positive rate) over time, so drift shows. Reached from Labs.
struct ModelSkillView: View {
    @EnvironmentObject var store: Store
    @State private var models: [[String: Any]] = []
    @State private var error: String?

    var body: some View {
        List {
            if let error { Text(error).foregroundStyle(.red).font(.footnote) }
            ForEach(Array(models.enumerated()), id: \.offset) { _, m in
                let name = m["model"] as? String ?? ""
                NavigationLink {
                    ModelSkillSeriesView(model: name)
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(ModelSkillView.title(name))
                        Text("\(ModelSkillView.int(m["series"])) series · \(ModelSkillView.int(m["points"])) points · last "
                             + ModelSkillView.day(m["last_at"] as? String))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .overlay { if models.isEmpty && error == nil { ProgressView() } }
        .navigationTitle("Model skill")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await load() }
        .task { await load() }
    }

    private func load() async {
        do {
            let d = try await API(creds: store.creds).rpc("app_model_skill_history", json: ["p_days": 365])
            let o = (try JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
            models = o["models"] as? [[String: Any]] ?? []
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    static func title(_ model: String) -> String {
        switch model {
        case "planted_recovery": return "Planted effects in my habits (weekly)"
        case "planted_check": return "Analysis self-test (weekly)"
        case "effects_null": return "Effect estimates: empirical null"
        case "consistency": return "Cross-screen consistency"
        default: return model.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }

    static func int(_ v: Any?) -> Int { (v as? NSNumber)?.intValue ?? 0 }

    static func date(_ s: String?) -> Date? {
        guard let s else { return nil }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)
    }

    static func day(_ s: String?) -> String {
        guard let d = date(s) else { return "-" }
        return d.formatted(.dateTime.month(.abbreviated).day())
    }
}

/// One model's series (scope x metric), each a small chart of its value over time with its interval when logged.
struct ModelSkillSeriesView: View {
    let model: String
    @EnvironmentObject var store: Store
    @State private var series: [[String: Any]] = []
    @State private var error: String?
    @State private var loaded = false

    struct Pt: Identifiable {
        let id: Int
        let at: Date
        let v: Double
        let lo: Double?
        let hi: Double?
    }

    var body: some View {
        List {
            if let error { Text(error).foregroundStyle(.red).font(.footnote) }
            if loaded && series.isEmpty && error == nil {
                Text("Nothing logged in the last year.").font(.footnote).foregroundStyle(.secondary)
            }
            ForEach(Array(series.enumerated()), id: \.offset) { _, s in row(s) }
        }
        .overlay { if !loaded && error == nil { ProgressView() } }
        .navigationTitle(ModelSkillView.title(model))
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await load() }
        .task { await load() }
    }

    private func points(_ s: [String: Any]) -> [Pt] {
        let raw = s["points"] as? [[String: Any]] ?? []
        var out: [Pt] = []
        for (i, p) in raw.enumerated() {
            guard let at = ModelSkillView.date(p["at"] as? String), let v = (p["value"] as? NSNumber)?.doubleValue else { continue }
            out.append(Pt(id: i, at: at, v: v, lo: (p["lo"] as? NSNumber)?.doubleValue, hi: (p["hi"] as? NSNumber)?.doubleValue))
        }
        return out
    }

    static func fmt(_ v: Double) -> String {
        abs(v) >= 100 ? String(format: "%.0f", v) : abs(v) >= 1 ? String(format: "%.2f", v) : String(format: "%.3f", v)
    }

    private func row(_ s: [String: Any]) -> some View {
        let pts = points(s)
        let scope = s["scope"] as? String ?? ""
        let metric = s["metric"] as? String ?? ""
        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(scope.isEmpty ? metric : scope + " · " + metric).font(.subheadline).lineLimit(2)
                Spacer()
                if let last = pts.last {
                    Text(Self.fmt(last.v) + (last.lo != nil && last.hi != nil ? " (\(Self.fmt(last.lo!)) to \(Self.fmt(last.hi!)))" : ""))
                        .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                }
            }
            if pts.count > 1 {
                SkillSeriesChart(pts: pts)
            } else if let p = pts.first {
                Text("One run so far, " + p.at.formatted(.dateTime.month(.abbreviated).day()))
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    private func load() async {
        do {
            let d = try await API(creds: store.creds).rpc("app_model_skill_history", json: ["p_model": model, "p_days": 365])
            let o = (try JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
            series = o["series"] as? [[String: Any]] ?? []
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
        loaded = true
    }
}

/// One series' small chart in the list: a finger reads a run's value (and interval) and date; the expand button opens
/// it full screen.
struct SkillSeriesChart: View {
    let pts: [ModelSkillSeriesView.Pt]
    @State private var sel: Date?

    private func lines(_ p: ModelSkillSeriesView.Pt) -> [ScrubLine] {
        var out = [ScrubLine(name: "", value: ModelSkillSeriesView.fmt(p.v))]
        if let lo = p.lo, let hi = p.hi {
            out.append(ScrubLine(name: "interval", value: ModelSkillSeriesView.fmt(lo) + " to " + ModelSkillSeriesView.fmt(hi),
                                 color: Theme.accent.opacity(0.3)))
        }
        return out
    }

    var body: some View {
        let hit = Scrub.nearest(pts, at: sel, by: { $0.at })
        ChartBox("Model skill") { big in
            Chart {
                ForEach(pts) { p in
                    if let lo = p.lo, let hi = p.hi {
                        AreaMark(x: .value("Day", p.at), yStart: .value("Low", lo), yEnd: .value("High", hi))
                            .foregroundStyle(Theme.accent.opacity(0.15))
                    }
                    LineMark(x: .value("Day", p.at), y: .value("Value", p.v))
                        .foregroundStyle(Theme.accent)
                    PointMark(x: .value("Day", p.at), y: .value("Value", p.v))
                        .symbolSize(14).foregroundStyle(Theme.accent)
                }
                if let h = hit {
                    ScrubRule(x: h.at, title: Scrub.day(h.at), lines: lines(h))
                }
            }
            .chartYScale(domain: .automatic(includesZero: false))
            .chartXAxis { AxisMarks(values: .automatic(desiredCount: 3)) }
            .chartXSelection(value: $sel)
            .sensoryFeedback(.selection, trigger: hit?.at)
            .frame(height: big ? nil : 90)
        }
    }
}
