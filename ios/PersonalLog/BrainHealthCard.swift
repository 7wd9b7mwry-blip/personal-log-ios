import Charts
import SwiftUI

/// Brain health markers (public.app_brain_health; analysis/eeg_health.py + eeg_brain_age_v2.py): the sleep brain age
/// gap by night (v2 = Banville 2024's Muse-like method with its 90 % interval, v1 = Sun 2019 next to it; the Lab
/// "Sleep brain age model" picks which one the rest of the app shows), then each research-backed EEG marker's latest
/// value against my own 30-day baseline (robust z; "n of 5" while the baseline calibrates), then possible head impacts
/// with their after-vs-before comparison. Self-contained: mount it anywhere with `BrainHealthCard()`.
struct BrainHealthCard: View {
    @EnvironmentObject var store: Store
    @State private var data: BrainHealth?
    @State private var error: String?
    @State private var picked: Date?
    @State private var open: String?

    var body: some View {
        Card(title: "Brain health markers",
             intro: "Research-backed EEG markers against your own last 30 days; the sleep brain age gap by night.") {
            if let error { Muted(text: error) }
            if let d = data {
                brainAge(d)
                if d.markers.isEmpty {
                    Muted(text: "No markers yet: they need a scored night or a clean awake session.")
                }
                ForEach(d.markers) { m in markerRow(m) }
                ForEach(d.impacts) { i in
                    Text(i.text ?? "Possible head impact (\(String(format: "%.1f", i.peak_g ?? 0)) g)")
                        .font(.system(size: 13)).foregroundStyle(Theme.warn)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 6)
                }
            } else if error == nil {
                ProgressView().frame(maxWidth: .infinity)
            }
        }
        .task { await load() }
    }

    // MARK: brain age

    @ViewBuilder private func brainAge(_ d: BrainHealth) -> some View {
        let pts = d.brain_age.compactMap { b -> AgePoint? in
            guard let day = DayParse.f.date(from: b.night) else { return nil }
            return AgePoint(day: day, b: b)
        }
        if let last = pts.last?.b {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Brain age gap, vs your age").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.muted)
                    Spacer()
                    Text(d.model == "banville_muselike" ? "showing v2" : "showing v1")
                        .font(.system(size: 11)).foregroundStyle(Theme.muted)
                }
                if last.out_of_domain == true, let lead = changeLead(pts.map { $0.b }) {
                    Text(lead).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text(summary(last)).font(.system(size: 14)).foregroundStyle(Theme.text)
                    .fixedSize(horizontal: false, vertical: true)
                if last.out_of_domain == true {
                    Text(last.note ?? "Not calibrated for the Muse: read changes between nights, not the absolute gap")
                        .font(.system(size: 12)).foregroundStyle(Theme.warn)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if pts.count >= 2 {
                  ChartBox("Brain age gap, vs your age") { big in   // full screen like every other chart (app cohesion #305)
                    Chart {
                        ForEach(pts) { p in
                            let day = p.day, b = p.b
                            if let v = b.v2 {
                                if let lo = b.v2_lo, let hi = b.v2_hi {
                                    RuleMark(x: .value("Night", day), yStart: .value("lo", lo), yEnd: .value("hi", hi))
                                        .foregroundStyle(Theme.accent.opacity(0.25)).lineStyle(StrokeStyle(lineWidth: 6))
                                }
                                PointMark(x: .value("Night", day), y: .value("Gap", v))
                                    .foregroundStyle(by: .value("Model", "v2 (Muse-like)"))
                            }
                            if let v = b.v1 {
                                PointMark(x: .value("Night", day), y: .value("Gap", v))
                                    .foregroundStyle(by: .value("Model", "v1 (Sun 2019)"))
                            }
                        }
                        RuleMark(y: .value("Same as age", 0)).foregroundStyle(Theme.muted.opacity(0.4))
                        if let sel = Scrub.nearest(pts, at: picked, by: { $0.day }) {
                            ScrubRule(x: sel.day, title: Scrub.utcDay(sel.day), lines: [
                                ScrubLine(name: "v2", value: sel.b.v2.map { yrs($0) } ?? "-", color: Theme.accent),
                                ScrubLine(name: "v1", value: sel.b.v1.map { yrs($0) } ?? "-", color: Theme.muted),
                            ])
                        }
                    }
                    .chartForegroundStyleScale(["v2 (Muse-like)": Theme.accent, "v1 (Sun 2019)": Theme.muted])
                    .chartXScale(domain: (pts.first!.day.addingTimeInterval(-43200))...(pts.last!.day.addingTimeInterval(43200)))
                    .chartXAxis {
                        AxisMarks(values: pts.map { $0.day }) { v in
                            AxisGridLine()
                            AxisValueLabel { if let d = v.as(Date.self) { Text(Scrub.utcDay(d)) } }
                        }
                    }
                    .chartXSelection(value: $picked)
                    .sensoryFeedback(.selection, trigger: Scrub.nearest(pts, at: picked, by: { $0.day })?.day)
                    .frame(height: big ? nil : 140)
                  }
                }
            }
            .padding(.bottom, 8)
        }
    }

    private func summary(_ b: BrainAgeNight) -> String {
        var parts: [String] = []
        if let v = b.v2 {
            var s = "v2 \(yrs(v))"
            if let lo = b.v2_lo, let hi = b.v2_hi { s += " (90% \(yrs(lo)) to \(yrs(hi)))" }
            parts.append(s)
        }
        if let v = b.v1 { parts.append("v1 \(yrs(v))") }
        return (parts.isEmpty ? "No brain age" : parts.joined(separator: " · ")) + " on the night of \(b.night)"
    }

    /// #1140: when the model is out of its training range only the night-to-night change means anything, so lead
    /// with the latest v2 against the mean of the first (up to 3) scored nights. Only when the latest night has a v2
    /// (#1296): otherwise the lead would describe an older night than the summary under it.
    private func changeLead(_ nights: [BrainAgeNight]) -> String? {
        let v2 = nights.compactMap { $0.v2 }
        guard nights.last?.v2 != nil, v2.count >= 2, let last = v2.last else { return nil }
        let first = Array(v2.prefix(min(3, v2.count - 1)))
        let base = first.reduce(0, +) / Double(first.count)
        return "Change vs your first \(first.count) night\(first.count == 1 ? "" : "s"): \(yrs(last - base))"
    }

    private func yrs(_ v: Double) -> String { String(format: "%+.1f y", v) }

    // MARK: markers

    private func markerRow(_ m: HealthMarker) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Button {
                withAnimation(.easeInOut(duration: 0.15)) { open = open == m.key ? nil : m.key }
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(m.name).font(.system(size: 14)).foregroundStyle(Theme.text)
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Text(value(m)).font(.system(size: 14, weight: .semibold).monospacedDigit()).foregroundStyle(Theme.text)
                    badge(m)
                }
            }
            .buttonStyle(.plain)
            if open == m.key {
                if let t = m.text {
                    Text(t).font(.system(size: 13)).foregroundStyle(Theme.sub).fixedSize(horizontal: false, vertical: true)
                }
                if let id = m.metric_id {
                    CardRow(route: .metric(id)) {
                        Text("History and what moves it").font(.system(size: 13)).foregroundStyle(Theme.accent)
                    }
                }
            }
        }
        .padding(.vertical, 5)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
    }

    private func value(_ m: HealthMarker) -> String {
        guard let v = m.value else { return "-" }
        let a = abs(v)
        let s = a >= 20 ? String(format: "%.0f", v) : a >= 2 ? String(format: "%.2f", v) : String(format: "%.3f", v)
        let shown: Set<String> = ["Hz", "uV", "years", "per h REM", "per min N2"]
        return s + (shown.contains(m.unit ?? "") ? " " + (m.unit ?? "") : "")
    }

    @ViewBuilder private func badge(_ m: HealthMarker) -> some View {
        let (txt, fg, bg): (String, Color, Color) = {
            switch m.flag {
            case "calibrating": return ("\(m.n_base ?? 0) of 5", Theme.muted, Theme.line)
            case "unusual": return (m.z.map { String(format: "z %+.1f", $0) } ?? "unusual", Theme.warn, Theme.warnBg)
            case "watch": return (m.z.map { String(format: "z %+.1f", $0) } ?? "watch", Theme.warn, Theme.warnBg)
            default: return (m.z.map { String(format: "z %+.1f", $0) } ?? "usual", Theme.good, Theme.goodBg)
            }
        }()
        Text(txt).font(.system(size: 11, weight: .semibold).monospacedDigit()).foregroundStyle(fg)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(bg, in: RoundedRectangle(cornerRadius: 5))
    }

    private func load() async {
        switch await store.rpcResult(BrainHealth.self, "app_brain_health") {
        case let .success(d): data = d; error = nil
        case let .failure(e):
            if (e as? URLError)?.code == .cancelled { return }
            error = "Couldn't load: " + APIError.describe(e)
        }
    }
}

struct AgePoint: Identifiable {
    let day: Date
    let b: BrainAgeNight
    var id: Date { day }
}

struct BrainHealth: Decodable {
    let day: String?
    let model: String?
    let markers: [HealthMarker]
    let brain_age: [BrainAgeNight]
    let impacts: [HeadImpact]
}

struct HealthMarker: Decodable, Identifiable {
    var id: String { key }
    let key: String
    let metric_id: Int?
    let name: String
    let unit: String?
    let day: String?
    let value: Double?
    let baseline: Double?
    let n_base: Int?
    let z: Double?
    let flag: String?
    let text: String?
}

struct BrainAgeNight: Decodable {
    let night: String
    let v2: Double?
    let v2_lo: Double?
    let v2_hi: Double?
    let v1: Double?
    let out_of_domain: Bool?
    let note: String?
}

struct HeadImpact: Decodable, Identifiable {
    var id: String { at }
    let at: String
    let peak_g: Double?
    let text: String?
}
