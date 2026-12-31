import Charts
import SwiftUI

/// A title's Moments: its plays cut into segments between trophies / achievements (games), per episode (shows) or
/// film-time windows (films), with the Muse EEG per segment vs the rest of that play and vs my day
/// (public.app_title_moments over eeg.media_segment, analysis/media_moments.py). Tap a segment: what the chapter was
/// about (trophy text, AI chapter note with sources) and its numbers.
struct MomentsSection: View {
    @EnvironmentObject var store: Store
    let keys: [String]
    @State private var data: [String: Any] = [:]
    @State private var loaded = false
    @State private var error: String?
    @State private var score = "focus"
    @State private var picked: MomentSeg?

    private var segs: [MomentSeg] { (data["segments"] as? [[String: Any]] ?? []).map(MomentSeg.init) }
    private var moments: [[String: Any]] { data["moments"] as? [[String: Any]] ?? [] }

    var body: some View {
        Section {
            if !loaded {
                ProgressView()
            } else if let e = error {
                // #1385: a failed load says so instead of looking like a title with no moments.
                Text("Couldn't load moments: \(e)").font(.footnote).foregroundStyle(.secondary)
                Button("Retry") { Task { loaded = false; await load() } }
            } else if segs.isEmpty {
                if let n = data["note"] as? String { Text(n).font(.footnote).foregroundStyle(.secondary) }
                ForEach(Array(moments.suffix(30).reversed().enumerated()), id: \.offset) { _, m in
                    MomentRow(m: m)
                }
            } else {
                PickerRow(label: "Show", selection: $score, options: MomentSeg.scoreNames)
                ForEach(viewings, id: \.self) { v in
                    let rows = segs.filter { $0.viewingStart == v }
                    // #4581: a play with no stretch of 3+ clean minutes is one line, not a chart of faint bars
                    if !rows.allSatisfy(\.thin) {
                        MomentsChart(rows: rows, score: score)
                            .frame(height: 150)
                    }
                    ForEach(MomentSeg.runs(rows)) { run in
                        if run.segs.count > 1 {
                            ThinRun(run: run, whole: run.segs.count == rows.count, picked: $picked, score: score)
                        } else {
                            Button { picked = run.segs[0] } label: { SegRow(s: run.segs[0], score: score) }
                                .buttonStyle(.plain)
                        }
                    }
                }
            }
        } header: {
            Text("Moments")
        } footer: {
            if !segs.isEmpty {
                Text("Each bar: that stretch vs the rest of the same play, in SDs of all my clean EEG, with its 95% range. Stretches under 3 clean minutes are left out of the chart; back-to-back ones are grouped into one row.")
            }
        }
        .task { await load() }
        .pushPage(item: $picked) { .moment(Carried(id: $0.id, value: $0)) }
    }

    private var viewings: [String] {
        var seen: [String] = []
        for s in segs where !seen.contains(s.viewingStart) { seen.append(s.viewingStart) }
        return seen.reversed()   // newest play first
    }

    private func load() async {
        defer { loaded = true }
        do {
            let d = try await API(creds: store.creds).rpc("app_title_moments", json: ["p_keys": keys])
            data = (try JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
            error = nil
        } catch { self.error = APIError.describe(error) }
    }
}

struct MomentSeg: Identifiable {
    let raw: [String: Any]
    var id: String { (raw["source"] as? String ?? "") + (raw["start_at"] as? String ?? "") }
    var viewingStart: String { raw["viewing_start"] as? String ?? "" }
    var label: String { raw["label"] as? String ?? "" }
    var minutes: Double { MomentSeg.num(raw["minutes"]) ?? 0 }
    var cleanMin: Double { MomentSeg.num(raw["clean_min"]) ?? 0 }
    var thin: Bool { raw["thin"] as? Bool ?? true }
    var lastPlayed: Bool { raw["last_played"] as? Bool ?? false }
    var start: Date? { MomentSeg.date(raw["start_at"]) }
    var end: Date? { MomentSeg.date(raw["end_at"]) }
    var moment: [String: Any]? { raw["moment"] as? [String: Any] }
    var note: [String: Any]? { raw["note"] as? [String: Any] }

    init(_ raw: [String: Any]) { self.raw = raw }

    /// #4581: back-to-back thin stretches (under 3 clean min) fold into one run; every other stretch is its own run.
    static func runs(_ rows: [MomentSeg]) -> [SegRun] {
        var out: [SegRun] = []
        for s in rows {
            if s.thin, let last = out.last, last.segs.allSatisfy(\.thin) {
                out[out.count - 1] = SegRun(segs: last.segs + [s])
            } else {
                out.append(SegRun(segs: [s]))
            }
        }
        return out
    }

    static let scoreNames: [(String, String)] = [("focus", "Engagement"), ("relax", "Relaxation"),
                                                 ("drowsy", "Drowsiness"), ("workload", "Workload"), ("hr", "Heart rate")]

    static func name(_ k: String) -> String { scoreNames.first { $0.0 == k }?.1 ?? k }

    /// (value, low, high) vs the session; heart rate in bpm with no interval
    func value(_ k: String) -> (Double, Double?, Double?)? {
        if k == "hr" {
            guard let v = MomentSeg.num(raw["hr_vs_session"]) else { return nil }
            return (v, nil, nil)
        }
        guard let s = (raw["scores"] as? [String: Any])?[k] as? [String: Any],
              let v = MomentSeg.num(s["vs_session"]) else { return nil }
        return (v, MomentSeg.num(s["lo"]), MomentSeg.num(s["hi"]))
    }

    func rest(_ k: String) -> (Double, Double?, Double?)? {
        if k == "hr" {
            guard let v = MomentSeg.num(raw["hr_vs_rest"]) else { return nil }
            return (v, nil, nil)
        }
        guard let s = (raw["scores"] as? [String: Any])?[k] as? [String: Any],
              let v = MomentSeg.num(s["vs_rest"]) else { return nil }
        return (v, MomentSeg.num(s["rest_lo"]), MomentSeg.num(s["rest_hi"]))
    }

    static func num(_ v: Any?) -> Double? { (v as? NSNumber)?.doubleValue }

    static func date(_ v: Any?) -> Date? {
        guard let s = v as? String else { return nil }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: s) ?? ISO8601DateFormatter().date(from: s)
    }

    static func time(_ d: Date?) -> String {
        guard let d else { return "" }
        let f = DateFormatter()
        f.dateFormat = "MMM d, h:mm a"
        return f.string(from: d)
    }

    static func fmt(_ k: String, _ v: (Double, Double?, Double?)) -> String {
        if k == "hr" { return String(format: "%+.0f bpm", v.0) }
        var s = String(format: "%+.1f SD", v.0)
        if let lo = v.1, let hi = v.2 { s += String(format: " (%+.1f to %+.1f)", lo, hi) }
        return s
    }
}

private struct MomentsChart: View {
    let rows: [MomentSeg]
    let score: String
    @State private var sel: Int?   // a finger on the chart (segment number)

    private struct Pt: Identifiable {
        let id: Int
        let label: String
        let v: Double
        let lo: Double
        let hi: Double
        let thin: Bool
        var bar: Color {
            let c = v >= 0 ? Theme.good : Theme.warn
            return c.opacity(thin ? 0.3 : 0.85)
        }
        var whisker: Color { Theme.sub.opacity(thin ? 0.25 : 0.6) }
    }

    private var pts: [Pt] {
        var out: [Pt] = []
        for (i, s) in rows.enumerated() where !s.thin {   // #4581: thin stretches are listed, not charted
            guard let v = s.value(score) else { continue }
            out.append(Pt(id: i + 1, label: s.label, v: v.0, lo: v.1 ?? v.0, hi: v.2 ?? v.0, thin: s.thin))
        }
        return out
    }

    /// The scrubbed bar's value, with its 95% range when it has one.
    private func tipValue(_ p: Pt) -> String {
        let ranged: Bool = p.lo != p.v || p.hi != p.v
        return MomentSeg.fmt(score, (p.v, ranged ? p.lo : nil, ranged ? p.hi : nil))
    }

    var body: some View {
        if pts.isEmpty {
            Text("No \(MomentSeg.name(score).lowercased()) numbers in this play yet (too few clean minutes).")
                .font(.footnote).foregroundStyle(.secondary)
        } else {
            let all: [Pt] = pts
            let hit: Pt? = Scrub.nearestX(all, at: sel.map { Double($0) }, by: { Double($0.id) })
            Chart {
                RuleMark(y: .value("Session", 0)).foregroundStyle(Theme.muted.opacity(0.5))
                ForEach(pts) { p in
                    BarMark(x: .value("Segment", p.id), y: .value("vs session", p.v))
                        .foregroundStyle(p.bar)
                    RuleMark(x: .value("Segment", p.id), yStart: .value("low", p.lo), yEnd: .value("high", p.hi))
                        .foregroundStyle(p.whisker)
                }
                if let h = hit {
                    ScrubRule(x: h.id, title: "Segment \(h.id) · " + h.label,
                              lines: [ScrubLine(name: MomentSeg.name(score), value: tipValue(h),
                                                color: h.v >= 0 ? Theme.good : Theme.warn)])
                }
            }
            .chartXSelection(value: $sel)
            .sensoryFeedback(.selection, trigger: hit?.id)
            .chartXAxisLabel("Segment")
            .chartYAxisLabel(score == "hr" ? "bpm vs session" : "SD vs session")
        }
    }
}

struct SegRun: Identifiable {
    let segs: [MomentSeg]
    var id: String { segs[0].id }
}

/// Back-to-back stretches with too little clean EEG to read (#4581): one row with their count and minutes; opens to
/// the stretches themselves (their trophy / AI chapter note pages still work).
private struct ThinRun: View {
    let run: SegRun
    let whole: Bool   // the entire play
    @Binding var picked: MomentSeg?
    let score: String

    var body: some View {
        DisclosureGroup {
            ForEach(run.segs) { s in
                Button { picked = s } label: { SegRow(s: s, score: score) }
                    .buttonStyle(.plain)
            }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(whole ? "Not enough clean EEG in this play" : "Not enough clean EEG")
                    .font(.subheadline).foregroundStyle(.secondary)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var detail: String {
        let mins = run.segs.reduce(0) { $0 + $1.minutes }
        let clean = run.segs.reduce(0) { $0 + $1.cleanMin }
        return [MomentSeg.time(run.segs.first?.start),
                "\(run.segs.count) stretches",
                String(format: "%.0f min", mins),
                String(format: "%.1f clean EEG min (each needs 3)", clean)].joined(separator: " · ")
    }
}

private struct SegRow: View {
    let s: MomentSeg
    let score: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline) {
                Text(s.label).font(.subheadline).lineLimit(2)
                Spacer()
                if let v = s.value(score) {
                    Text(MomentSeg.fmt(score, (v.0, nil, nil))).font(.subheadline).monospacedDigit()
                        .foregroundStyle(tint(v.0))
                }
            }
            Text(detail).font(.caption).foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
    }

    private func tint(_ v: Double) -> Color {
        if s.thin || score == "hr" { return Theme.muted }
        return BrainItems.tint(v)
    }

    private var detail: String {
        var p = [MomentSeg.time(s.start), String(format: "%.0f min", s.minutes),
                 String(format: "%.1f clean EEG min", s.cleanMin)]
        if s.thin { p.append("thin") }
        if s.lastPlayed { p.append("last part played") }
        return p.joined(separator: " · ")
    }
}

private struct MomentRow: View {
    let m: [String: Any]

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(m["label"] as? String ?? "").font(.subheadline)
            if let d = m["description"] as? String { Text(d).font(.caption).foregroundStyle(.secondary) }
            Text(line).font(.caption2).foregroundStyle(.secondary)
        }
    }

    private var line: String {
        var p = [MomentSeg.time(MomentSeg.date(m["at"]))]
        if let t = m["type"] as? String { p.append(t) }
        if let r = MomentSeg.num(m["rarity_pct"]) { p.append(String(format: "%.1f%% of players", r)) }
        return p.joined(separator: " · ")
    }
}

/// A stretch's page (EntityRoute.moment): the detail with the signed-in credentials.
struct MomentPage: View {
    @EnvironmentObject var store: Store
    let s: MomentSeg
    var body: some View { MomentDetail(s: s, creds: store.creds) }
}

private struct MomentDetail: View {
    let s: MomentSeg
    let creds: Credentials
    @State private var thumb: UIImage?

    /// a TV-picture scene (scripts/game_frames.py: menu / loading / cutscene / exploration / combat / boss)
    private var isScene: Bool { (s.moment?["kind"] as? String) == "scene" }

    var body: some View {
        List {
            Section {
                Text(MomentSeg.time(s.start) + " to " + MomentSeg.time(s.end))
                Text(String(format: "%.0f min · %.1f clean EEG min", s.minutes, s.cleanMin) + (s.thin ? " · thin (under 3 clean min)" : ""))
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if isScene, let m = s.moment {
                Section("Scene (from the TV picture)") {
                    if let img = thumb {
                        Image(uiImage: img).resizable().aspectRatio(16 / 9, contentMode: .fit)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                    }
                    Text(m["label"] as? String ?? "").font(.headline)
                }
            } else if let m = s.moment {
                Section("Ends at") {
                    Text(m["label"] as? String ?? "").font(.headline)
                    if let d = m["description"] as? String { Text(d) }
                    if let r = MomentSeg.num(m["rarity_pct"]) {
                        Text(String(format: "%.1f%% of players have it", r) + ((m["type"] as? String).map { " · \($0)" } ?? ""))
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
            Section("What it was about") {
                if let n = s.note {
                    if let t = n["title"] as? String { Text(t).font(.headline) }
                    if let t = n["summary"] as? String { Text(t) }
                    if let p = n["progress"] as? String { Text(p).font(.footnote).foregroundStyle(.secondary) }
                    ForEach(Array((n["sources"] as? [[String: Any]] ?? []).enumerated()), id: \.offset) { _, src in
                        if let u = src["url"] as? String, let url = URL(string: u) {
                            Link(src["title"] as? String ?? u, destination: url).font(.footnote)
                        }
                    }
                } else {
                    Text("Being written on the PC (web search over wikis and guides); back in a few minutes.")
                        .foregroundStyle(.secondary)
                }
            }
            Section("Brain in this stretch") {
                ForEach(MomentSeg.scoreNames, id: \.0) { k in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(k.1).font(.subheadline)
                        Text(line(k.0)).font(.caption).monospacedDigit().foregroundStyle(.secondary)
                    }
                }
            }
        }
        .navigationTitle(s.label)
        .navigationBarTitleDisplayMode(.inline)
        .task { await loadThumb() }
    }

    private func loadThumb() async {
        guard isScene, let m = s.moment, (m["thumb"] as? Bool) == true, let key = m["key"] as? String,
              let d = try? await API(creds: creds).rpc("app_moment_thumb", json: ["p_source": s.raw["source"] as? String ?? "",
                                                                                 "p_item": s.raw["item_id"] as? String ?? "",
                                                                                 "p_key": key]),
              let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any], let b = o["jpeg"] as? String,
              let data = Data(base64Encoded: b, options: .ignoreUnknownCharacters) else { return }
        thumb = UIImage(data: data)
    }

    private func line(_ k: String) -> String {
        let a = s.value(k).map { "vs the rest of this play " + MomentSeg.fmt(k, $0) } ?? "vs the rest of this play: too few clean epochs"
        let b = s.rest(k).map { "vs my day " + MomentSeg.fmt(k, $0) } ?? "vs my day: too few clean epochs"
        return a + "\n" + b
    }
}
