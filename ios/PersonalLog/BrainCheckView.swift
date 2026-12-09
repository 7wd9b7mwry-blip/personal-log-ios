import SwiftUI
import Charts
import AVFoundation
import UIKit

/// The weekly 3-minute brain check (a step of Tasks > Longevity checkup; scripts/eeg_logger.py BrainCheck on the PC):
///   BrainCheckCard        on the EEG screen: Start (one tap, needs the live signal), the last result, Weekly trends
///   BrainCheckRunView     full screen while it runs: the phone speaks each step (no need to look at it), the whole
///                         screen is the tap target for the high tones; taps are timed on the database's clock
///                         (public.app_eeg_clock, fastest of 6 round trips) and sent at the end
///   BrainCheckTrendsView  per measure, every check with its interval and the change per month (4+ checks)
/// RPCs: app_eeg_check_start / app_eeg_check_status / app_eeg_check_taps / app_eeg_check_cancel / app_eeg_checks.
struct BrainCheckCard: View {
    @EnvironmentObject var store: Store
    let streaming: Bool
    @State private var data: [String: Any] = [:]
    @State private var checkId: Int?
    @State private var running = false
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        let last = (data["checks"] as? [[String: Any]] ?? []).first { $0["valid"] as? Bool == true }
        Card(title: "Weekly brain check",
             intro: "3 minutes, eyes closed most of it; the phone talks you through it and the PC plays the tones. Part of the Longevity checkup.") {
            Button {
                Task { await start() }
            } label: {
                HStack {
                    Image(systemName: "brain.head.profile")
                    Text(busy ? "Starting…" : "Start brain check").font(.system(size: 15, weight: .semibold))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .background(streaming ? Theme.accent : Theme.muted.opacity(0.3), in: RoundedRectangle(cornerRadius: 10))
                .foregroundStyle(.white)
            }
            .buttonStyle(.plain)
            .disabled(!streaming || busy)
            if !streaming {
                Muted(text: "Put the headband on first: Start works once the live signal shows.").padding(.top, 6)
            }
            if let error { Text(error).font(.footnote).foregroundStyle(.red).padding(.top, 6) }
            if let last {
                Muted(text: "Last: " + EEGView.when(last["at"] as? String) + " · " + BrainCheckCard.summary(last))
                    .padding(.top, 8)
            }
            NavigationLink {
                BrainCheckTrendsView()
            } label: {
                HStack {
                    Text("Weekly trends").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.accent)
                    Spacer()
                    Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.muted.opacity(0.6))
                }
                .padding(.vertical, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .task { await load() }
        .fullScreenCover(isPresented: $running, onDismiss: { Task { await load() } }) {
            if let checkId {
                OpticsGate(what: "brain check", cancel: {
                    running = false
                    Task { _ = try? await API(creds: store.creds).rpc("app_eeg_check_cancel", json: ["p_id": checkId]) }
                }) {
                    BrainCheckRunView(id: checkId) { running = false }
                }
            }
        }
    }

    static func summary(_ c: [String: Any]) -> String {
        var parts: [String] = []
        if let v = EEGView.num(c["iaf"]) { parts.append(String(format: "alpha peak %.1f Hz", v)) }
        if let v = EEGView.num(c["p300_latency"]) { parts.append(String(format: "P300 %.0f ms", v)) }
        if let v = EEGView.num(c["rt"]) { parts.append(String(format: "reaction %.0f ms", v)) }
        return parts.isEmpty ? "no result" : parts.joined(separator: " · ")
    }

    private func load() async {
        if let d = try? await API(creds: store.creds).rpc("app_eeg_checks", json: ["p_limit": 5]),
           let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
            data = o
        }
    }

    private func start() async {
        busy = true
        defer { busy = false }
        do {
            let d = try await API(creds: store.creds).rpc("app_eeg_check_start")
            let o = (try JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
            if let e = o["error"] as? String {
                error = e
                return
            }
            guard let id = (o["id"] as? NSNumber)?.intValue else { return }
            error = nil
            checkId = id
            running = true
        } catch {
            self.error = APIError.describe(error)
        }
    }
}

/// The check while it runs. Phases come from the PC (eeg.brain_check.phase): requested -> ready -> eo -> ec -> odd ->
/// analysing -> done | failed; each new phase is spoken. Taps count only in the tone phase, timed at touch-down.
struct BrainCheckRunView: View {
    let id: Int
    let close: () -> Void
    @EnvironmentObject var store: Store
    @State private var status: [String: Any] = [:]
    @State private var phase = "requested"
    @State private var taps: [Double] = []
    @State private var touching = false
    @State private var offset: (Double, Double)?
    @State private var sent = false
    @State private var synth = AVSpeechSynthesizer()
    @State private var error: String?
    @State private var flash = false

    var body: some View {
        ZStack {
            (phase == "odd" ? Color.black : Theme.page).ignoresSafeArea()
            VStack(spacing: 18) {
                HStack {
                    Button(phase == "done" || phase == "failed" ? "Close" : "Stop") {
                        Task {
                            if phase == "requested" {
                                _ = try? await API(creds: store.creds).rpc("app_eeg_check_cancel", json: ["p_id": id])
                            }
                            close()
                        }
                    }
                    .font(.system(size: 16, weight: .semibold))
                    Spacer()
                }
                .padding(.horizontal, 20)
                Spacer()
                Text(BrainCheckRunView.title(phase))
                    .font(.system(size: 28, weight: .bold))
                    .foregroundStyle(phase == "odd" ? .white : Theme.text)
                    .multilineTextAlignment(.center)
                Text(BrainCheckRunView.detail(phase))
                    .font(.system(size: 16))
                    .foregroundStyle(phase == "odd" ? Color.white.opacity(0.75) : Theme.muted)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 30)
                if phase == "odd" {
                    Text("\(taps.count) taps")
                        .font(.system(size: 15)).monospacedDigit()
                        .foregroundStyle(Color.white.opacity(flash ? 0.9 : 0.5))
                }
                if phase == "done" { results }
                if let error { Text(error).font(.footnote).foregroundStyle(.red).padding(.horizontal, 20) }
                Spacer()
            }
        }
        .contentShape(Rectangle())
        .simultaneousGesture(DragGesture(minimumDistance: 0)
            .onChanged { _ in
                guard !touching else { return }
                touching = true
                tap()
            }
            .onEnded { _ in touching = false })
        .task { await run() }
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            try? AVAudioSession.sharedInstance().setCategory(.playback, options: [.duckOthers])
            try? AVAudioSession.sharedInstance().setActive(true)
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    private func tap() {
        guard phase == "odd", let offset else { return }
        taps.append(Date().timeIntervalSince1970 + offset.0)
        flash.toggle()
    }

    static func title(_ p: String) -> String {
        switch p {
        case "requested": return "Starting on the PC…"
        case "ready": return "Get ready"
        case "eo": return "Eyes open"
        case "ec": return "Eyes closed"
        case "odd": return "Tap on the high tone"
        case "analysing": return "Done: scoring…"
        case "done": return "Brain check done"
        case "failed": return "The check didn't finish"
        default: return p
        }
    }

    static func detail(_ p: String) -> String {
        switch p {
        case "requested": return "The receiver picks it up within a couple of seconds."
        case "ready": return "Sit comfortably, phone on your lap, screen up. Keep still."
        case "eo": return "Look at one spot and relax for 20 seconds."
        case "ec": return "Close your eyes and rest for 40 seconds."
        case "odd": return "Eyes closed. Tap anywhere on the screen each time you hear the HIGH tone. About 2 minutes."
        case "analysing": return "You can open your eyes."
        default: return ""
        }
    }

    static func speech(_ p: String) -> String? {
        switch p {
        case "ready": return "Brain check. Sit comfortably with the phone on your lap and keep still."
        case "eo": return "Eyes open. Look at one spot and relax."
        case "ec": return "Close your eyes and rest."
        case "odd": return "Keep your eyes closed. Tap the screen each time you hear the high tone."
        case "analysing": return "Done. You can open your eyes."
        case "failed": return "The brain check didn't finish."
        default: return nil
        }
    }

    private func say(_ s: String) {
        let u = AVSpeechUtterance(string: s)
        u.rate = 0.48
        synth.speak(u)
    }

    private func measureOffset() async -> (Double, Double)? {
        var best: (Double, Double)?
        for _ in 0..<6 {
            let t0 = Date().timeIntervalSince1970
            guard let d = try? await API(creds: store.creds).rpc("app_eeg_clock"),
                  let srv = (try? JSONSerialization.jsonObject(with: d, options: .fragmentsAllowed)) as? NSNumber else { continue }
            let t1 = Date().timeIntervalSince1970
            let off = srv.doubleValue - (t0 + t1) / 2
            if best == nil || t1 - t0 < best!.1 { best = (off, t1 - t0) }
        }
        return best
    }

    private func run() async {
        offset = await measureOffset()
        if offset == nil { error = "Couldn't reach the database to set the clock: taps won't be timed." }
        let begun = Date()
        while !Task.isCancelled {
            if let d = try? await API(creds: store.creds).rpc("app_eeg_check_status", json: ["p_id": id]),
               let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
                status = o
                let p = (o["phase"] as? String) ?? ((o["status"] as? String) == "requested" ? "requested" : phase)
                if p != phase {
                    phase = p
                    if let s = BrainCheckRunView.speech(p) { say(s) }
                }
                if ["analysing", "done", "failed"].contains(p) && !sent { await sendTaps() }
                if p == "done" {
                    say(BrainCheckRunView.spokenResult(o))
                    return
                }
                if p == "failed" {
                    error = ((o["results"] as? [String: Any])?["error"] as? String) ?? "The PC stopped the check."
                    return
                }
                if (o["status"] as? String) == "cancelled" { error = "Cancelled."; phase = "failed"; return }
                if p == "requested" && Date().timeIntervalSince(begun) > 25 {
                    error = "The PC's receiver didn't pick the check up. Is the headband still streaming?"
                    phase = "failed"
                    return
                }
            }
            try? await Task.sleep(for: .milliseconds(700))
        }
    }

    private func sendTaps() async {
        sent = true
        var clock: [String: Any] = ["taps": taps.count]
        if let offset { clock["offset_s"] = offset.0; clock["rtt_ms"] = offset.1 * 1000 }
        if let d = try? await API(creds: store.creds).rpc("app_eeg_check_taps", json: ["p_id": id, "p_taps": taps, "p_clock": clock]),
           let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
            status = o
        }
    }

    static func spokenResult(_ o: [String: Any]) -> String {
        var parts: [String] = ["Brain check done."]
        if let v = EEGView.num(o["iaf"]) { parts.append(String(format: "Alpha peak %.1f hertz.", v)) }
        if let v = EEGView.num(o["rt_median"]) { parts.append(String(format: "Reaction time %.0f milliseconds.", v)) }
        return parts.joined(separator: " ")
    }

    private var results: some View {
        let rows: [(String, String)] = [
            ("Alpha peak (eyes closed)", EEGView.fmt(status["iaf"], "%.2f Hz")),
            ("Alpha reactivity (closed / open)", EEGView.fmt(status["alpha_reactivity"], "%.1f×")),
            ("P300 latency", BrainCheckRunView.withCI(status["p300_latency"], status["p300_lat_lo"], status["p300_lat_hi"], "%.0f ms")),
            ("P300 amplitude", BrainCheckRunView.withCI(status["p300_amp"], status["p300_amp_lo"], status["p300_amp_hi"], "%.1f µV")),
            ("Reaction time (median)", EEGView.fmt(status["rt_median"], "%.0f ms")),
            ("High tones tapped", EEGView.num(status["hit_rate"]).map { String(format: "%.0f%%", $0 * 100) } ?? "-"),
            ("Taps with no high tone", EEGView.fmt(status["false_alarms"], "%.0f")),
        ]
        return VStack(alignment: .leading, spacing: 6) {
            ForEach(rows, id: \.0) { r in
                HStack {
                    Text(r.0).font(.system(size: 14)).foregroundStyle(Theme.text)
                    Spacer()
                    Text(r.1).font(.system(size: 14, weight: .semibold)).monospacedDigit().foregroundStyle(Theme.text)
                }
            }
            if status["valid"] as? Bool == false {
                Muted(text: "Not counted as valid (too few clean high-tone trials or no alpha peak): the Longevity step stays open.")
            }
        }
        .padding(16)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 12))
        .padding(.horizontal, 20)
    }

    static func withCI(_ v: Any?, _ lo: Any?, _ hi: Any?, _ f: String) -> String {
        guard let x = EEGView.num(v) else { return "-" }
        var s = String(format: f, x)
        if let l = EEGView.num(lo), let h = EEGView.num(hi) {
            s += " (" + String(format: "%.0f", l) + "–" + String(format: "%.0f", h) + ")"
        }
        return s
    }
}

/// Every check, per measure: the value with its interval (90 % bootstrap for P300; the middle half of the reaction
/// times), and the change per 30 days with its 95 % interval once there are 4+ checks; the last check's ERP.
struct BrainCheckTrendsView: View {
    @EnvironmentObject var store: Store
    @State private var data: [String: Any] = [:]
    @State private var nights: [[String: Any]] = []
    @State private var loaded = false
    @State private var error: String?

    struct Measure {
        let key, title, unit, lo, hi, about: String
        let format: String
    }

    static let measures: [Measure] = [
        Measure(key: "iaf", title: "Alpha peak frequency", unit: "Hz", lo: "", hi: "",
                about: "Eyes closed at rest. Faster is better; it slows with age, sleep loss and drowsiness.", format: "%.2f"),
        Measure(key: "alpha_reactivity", title: "Alpha reactivity", unit: "×", lo: "", hi: "",
                about: "Alpha eyes closed over eyes open. Lower reactivity goes with cognitive aging and drowsiness.", format: "%.1f"),
        Measure(key: "p300_latency", title: "P300 latency", unit: "ms", lo: "p300_lat_lo", hi: "p300_lat_hi",
                about: "How fast the brain registers the high tone. Lower is faster; includes a fixed Bluetooth / speaker delay that is the same every week.", format: "%.0f"),
        Measure(key: "p300_amp", title: "P300 amplitude", unit: "µV", lo: "p300_amp_lo", hi: "p300_amp_hi",
                about: "How much attention the high tone gets. Higher is more.", format: "%.1f"),
        Measure(key: "rt", title: "Reaction time", unit: "ms", lo: "rt_lo", hi: "rt_hi",
                about: "Median tap after the high tone (bars: middle half of the taps).", format: "%.0f"),
        Measure(key: "aperiodic", title: "1/f exponent", unit: "", lo: "", hi: "",
                about: "Steepness of the background spectrum eyes closed; flattens with age.", format: "%.2f"),
    ]

    var body: some View {
        let checks = (data["checks"] as? [[String: Any]] ?? []).filter { $0["valid"] as? Bool == true }
        let trend = data["trend"] as? [String: Any] ?? [:]
        ZStack {
            Theme.page.ignoresSafeArea()
            ScrollView {
                LazyVStack(spacing: 14) {
                    if let error { Text(error).font(.footnote).foregroundStyle(.red) }
                    if !loaded {
                        ProgressView().padding(.top, 40)
                    } else if checks.isEmpty {
                        Card(title: "No valid checks yet") {
                            Muted(text: "Run one from the EEG screen; the trends start with the second and get a per-month change from the fourth.")
                        }
                        BrainAgeCard(nights: nights)
                        BloodFlowCard(rows: [], summary: data["blood"] as? [String: Any] ?? [:])
                    } else {
                        BrainAgeCard(nights: nights)
                        BloodFlowCard(rows: checks, summary: data["blood"] as? [String: Any] ?? [:])
                        ForEach(BrainCheckTrendsView.measures, id: \.key) { m in
                            measureCard(m, checks, trend[m.key] as? [String: Any])
                        }
                        erpCard(checks.first)
                    }
                }
                .reportPage(pdf: nil)
            }
            .refreshable { await load() }
        }
        .navigationTitle("Brain check trends")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
    }

    private func load() async {
        do {
            let d = try await API(creds: store.creds).rpc("app_eeg_checks")
            data = (try JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
            let n = try await API(creds: store.creds).rpc("app_eeg_nights", json: ["p_limit": 180])
            nights = ((try JSONSerialization.jsonObject(with: n) as? [String: Any])?["nights"] as? [[String: Any]]) ?? []
            error = nil
        } catch {
            self.error = APIError.describe(error)
        }
        loaded = true
    }

    private func measureCard(_ m: Measure, _ checks: [[String: Any]], _ t: [String: Any]?) -> some View {
        let pts: [(Int, Date, Double, Double?, Double?)] = checks.compactMap { c in
            guard let at = ModelSkillView.date(c["at"] as? String), let v = EEGView.num(c[m.key]) else { return nil }
            return (EEGView.int(c["id"]), at, v, m.lo.isEmpty ? nil : EEGView.num(c[m.lo]), m.hi.isEmpty ? nil : EEGView.num(c[m.hi]))
        }
        let latest = pts.first.map { String(format: m.format, $0.2) + (m.unit.isEmpty ? "" : " " + m.unit) } ?? "-"
        var trendText = "\(pts.count) check\(pts.count == 1 ? "" : "s"); a monthly change shows from 4."
        if let t, let per = EEGView.num(t["per_30d"]), let ci = EEGView.num(t["ci"]) {
            trendText = (per >= 0 ? "+" : "") + String(format: m.format, per) + " " + m.unit + " per month (±"
                + String(format: m.format, ci) + "), \(EEGView.int(t["n"])) checks"
        }
        return Card(title: m.title + " · " + latest, intro: m.about) {
            if pts.isEmpty {
                Muted(text: "No value in the checks so far.")
            } else {
                CheckTrendChart(pts: pts, measure: m)
                Muted(text: trendText).padding(.top, 4)
            }
        }
    }

    /// (id, ms after the tone, tone, µV) for both average waves, 64 Hz from -200 ms (split out: one closure was too
    /// much for the type checker)
    private static func erpPoints(_ dev: [Double], _ std: [Double]) -> [(Int, Double, String, Double)] {
        var out: [(Int, Double, String, Double)] = []
        for i in dev.indices {
            let ms: Double = -200.0 + Double(i) * 1000.0 / 64.0
            out.append((2 * i, ms, "High tone", dev[i]))
            out.append((2 * i + 1, ms, "Low tone", std[i]))
        }
        return out
    }

    @ViewBuilder
    private func erpCard(_ c: [String: Any]?) -> some View {
        let dev = (c?["wave_dev"] as? [Any] ?? []).compactMap { EEGView.num($0) }
        let std = (c?["wave_std"] as? [Any] ?? []).compactMap { EEGView.num($0) }
        if !dev.isEmpty && dev.count == std.count {
            let pts = Self.erpPoints(dev, std)
            Card(title: "Last check's brain response", intro: "Average over the tones, ears (TP9 / TP10), µV. The P300 is the high tone's hump 250–600 ms after it.") {
                ERPChart(pts: pts)
            }
        }
    }
}

/// One brain-check measure over the checks (value, interval when it has one): a finger reads a check's value and date.
struct CheckTrendChart: View {
    let pts: [(Int, Date, Double, Double?, Double?)]
    let measure: BrainCheckTrendsView.Measure
    @State private var sel: Date?

    private func text(_ v: Double) -> String {
        String(format: measure.format, v) + (measure.unit.isEmpty ? "" : " " + measure.unit)
    }

    private func lines(_ p: (Int, Date, Double, Double?, Double?)) -> [ScrubLine] {
        var out = [ScrubLine(name: "", value: text(p.2))]
        if let lo = p.3, let hi = p.4 {
            out.append(ScrubLine(name: "interval", value: text(lo) + " to " + text(hi), color: Theme.accent.opacity(0.35)))
        }
        return out
    }

    var body: some View {
        let m = measure
        let hit = Scrub.nearest(pts, at: sel, by: { $0.1 })
        ChartBox(m.title) { big in
            Chart {
                ForEach(pts, id: \.0) { p in
                    if let lo = p.3, let hi = p.4 {
                        RuleMark(x: .value("Date", p.1), yStart: .value("Low", lo), yEnd: .value("High", hi))
                            .foregroundStyle(Theme.accent.opacity(0.35))
                    }
                    PointMark(x: .value("Date", p.1), y: .value(m.title, p.2))
                        .foregroundStyle(Theme.accent)
                }
                if pts.count >= 2 {
                    ForEach(pts, id: \.0) { p in
                        LineMark(x: .value("Date", p.1), y: .value(m.title, p.2))
                            .foregroundStyle(Theme.accent.opacity(0.4))
                    }
                }
                if let h = hit {
                    ScrubRule(x: h.1, title: Scrub.dayTime(h.1), lines: lines(h))
                }
            }
            .chartYScale(domain: .automatic(includesZero: false))
            .chartXAxis { AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                AxisGridLine()
                AxisValueLabel(format: .dateTime.month(.abbreviated).day())
            } }
            .chartXSelection(value: $sel)
            .sensoryFeedback(.selection, trigger: hit?.1)
            .frame(height: big ? nil : 140)
        }
    }
}

/// The last check's average waves (high / low tone, ms after the tone): a finger reads both at one moment.
struct ERPChart: View {
    let pts: [(Int, Double, String, Double)]
    @State private var sel: Double?

    private func lines(_ ms: Double) -> [ScrubLine] {
        var out: [ScrubLine] = []
        for (tone, color) in [("High tone", Color.orange), ("Low tone", Color.gray)] {
            if let p = Scrub.nearestX(pts.filter { $0.2 == tone }, at: ms, by: { $0.1 }) {
                out.append(ScrubLine(name: tone, value: String(format: "%.1f µV", p.3), color: color))
            }
        }
        return out
    }

    var body: some View {
        let hitMs = Scrub.nearestX(pts, at: sel, by: { $0.1 })?.1
        ChartBox("Brain response") { big in
            Chart {
                ForEach(pts, id: \.0) { p in
                    LineMark(x: .value("ms", p.1), y: .value("µV", p.3), series: .value("Tone", p.2))
                        .foregroundStyle(by: .value("Tone", p.2))
                }
                RuleMark(x: .value("ms", 0)).foregroundStyle(Theme.muted.opacity(0.5))
                if let ms = hitMs {
                    ScrubRule(x: ms, title: String(format: "%.0f ms after the tone", ms), lines: lines(ms))
                }
            }
            .chartForegroundStyleScale(domain: ["High tone", "Low tone"], range: [Color.orange, Color.gray])
            .chartLegend(position: .bottom)
            .chartXSelection(value: $sel)
            .sensoryFeedback(.selection, trigger: hitMs)
            .frame(height: big ? nil : 170)
        }
    }
}
