import SwiftUI
import Charts

/// The Muse S Athena headband (EEG day or night, scripts/eeg_logger.py on the PC), outside the analysis:
///   Status     the PC's receiver running, the headband streaming, the open session's length; when it isn't on,
///              when it last was
///   Contact    a top view of the head with the four sensors (TP9, AF7, AF8, TP10) good / fair / no contact, from the
///              last 4 s (sd of 0.5-30 Hz and the mains-hum share: a sensor off the skin picks up the hum), and a tip
///   Signal     the last 4 s per channel (1-30 Hz)
///   Bands      awake: theta / alpha / sigma / beta as shares of 4-30 Hz, delta on its own line (on the forehead-referenced
///              lead it is mostly eye movement while awake); asleep: all five of 0.5-30 Hz. Motion, noisy or clean, stage
///   Mind now   a state read from the scores themselves; relaxation / focus / drowsiness / workload / sleep pressure /
///              prefrontal activation (fNIRS: score, 3-min HbO / HbR sparkline, left vs right) as 0-100 percentiles of
///              my own clean awake minutes once 30 of them exist (before: the raw value and "building your baseline"),
///              frontal alpha asymmetry (experimental), confidence, alpha peak, 1/f exponent, vigilance, blinks / min
///   Body       heart rate, HRV, breathing, SpO2 ratio (relative), forehead HbO / HbR (fNIRS), head motion, position,
///              battery (analysis/eeg_extra.py on the PC; the light sensors need an optics preset, eeg.preset)
///   Mark       tap to mark this moment in the session (eeg.marker)
///   Brain check  the weekly 3-minute check (BrainCheckView.swift)
///   Behavior task  the weekly 6-minute task, Arrows / Stop and win in turn (BehaviorTaskView.swift)
///   Sessions   every wear: date, length, share of usable signal; one opens its hypnogram and band shares
///              (EEGSessionView)
/// public.app_eeg_live (eeg.live, overwritten by the receiver every ~1.5 s while a session is open), polled every
/// 1.5 s while this screen is on screen and the app active (5 s while the headband is off), and
/// public.app_eeg_sessions. Reached from the Log tab (with Urine strip and ECG), the Sleep screen (EEGLinkCard) and Integrations.
struct EEGView: View {
    @EnvironmentObject var store: Store
    @Environment(\.scenePhase) private var phase
    @State private var live: [String: Any] = [:]
    @State private var sessions: [[String: Any]] = []
    @State private var loaded = false
    @State private var error: String?
    @State private var visible = false
    @State private var marked = false

    static let channels = ["TP9", "AF7", "AF8", "TP10"]

    var body: some View {
        ZStack {
            Theme.page.ignoresSafeArea()
            ScrollView {
                LazyVStack(spacing: 14) {
                    if let error { Text(error).font(.footnote).foregroundStyle(.red) }
                    statusCard
                    EEGGuestCard(guest: guestLive, changed: { await loadLive() })   // EEGGuestViews.swift
                    if streaming {
                        contactCard
                        signalCard
                        scoresCard
                        bandsCard
                        sensorsCard
                    }
                    BrainCheckCard(streaming: streaming)
                    BehaviorTaskCard(streaming: streaming)
                    NBackCard(streaming: streaming)          // NBackView.swift
                    BrainGamesLinkCard()
                    EEGMoreCard()
                    sessionsCard
                }
                .reportPage(pdf: nil)
            }
            .refreshable {
                await loadLive()
                await loadSessions()
            }
        }
        .navigationTitle("EEG headband")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { visible = true }
        .onDisappear { visible = false }
        // polls only while the screen shows and the app is active: the task ends when either changes
        .task(id: visible && phase == .active) {
            guard visible && phase == .active else { return }
            await loadSessions()
            var n = 0
            while !Task.isCancelled {
                await loadLive()
                n += 1
                if streaming && n % 20 == 0 { await loadSessions() }   // the open session's length / usable share
                try? await Task.sleep(for: .seconds(streaming ? 1.5 : 5))
            }
        }
    }

    // MARK: data

    private var streaming: Bool { live["streaming"] as? Bool ?? false }
    /// the guest span that is on (someone else wears the band), from app_eeg_live
    private var guestLive: [String: Any]? { live["guest"] as? [String: Any] }

    private func loadLive() async {
        do {
            let d = try await API(creds: store.creds).rpc("app_eeg_live")
            live = (try JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
            error = nil
        } catch is CancellationError {
        } catch {
            if (error as? URLError)?.code == .cancelled { return }
            self.error = APIError.describe(error)
        }
        loaded = true
    }

    private func mark() async {
        if (try? await API(creds: store.creds).rpc("app_eeg_mark")) != nil {
            marked = true
            await loadLive()
            try? await Task.sleep(for: .seconds(2))
            marked = false
        }
    }

    private func loadSessions() async {
        do {
            let d = try await API(creds: store.creds).rpc("app_eeg_sessions")
            let o = (try JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
            sessions = o["sessions"] as? [[String: Any]] ?? []
        } catch {
            if (error as? URLError)?.code == .cancelled { return }
            self.error = APIError.describe(error)
        }
    }

    static func num(_ v: Any?) -> Double? { (v as? NSNumber)?.doubleValue }

    static func fmt(_ v: Any?, _ f: String) -> String {
        guard let x = num(v) else { return "-" }
        return String(format: f, x)
    }

    static func minutes(_ m: Double?) -> String {
        guard let m else { return "-" }
        let r = Int(m.rounded())
        return r < 60 ? "\(r) min" : "\(r / 60) h \(r % 60) min"
    }

    static func ago(_ s: String?) -> String {
        guard let d = ModelSkillView.date(s) else { return "never" }
        return d.formatted(.relative(presentation: .named))
    }

    static func when(_ s: String?) -> String {
        guard let d = ModelSkillView.date(s) else { return "-" }
        return d.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().hour().minute())
    }

    // MARK: status

    private var statusCard: some View {
        let running = live["running"] as? Bool ?? false
        let receiver = (live["receiver"] as? String) ?? "the PC"
        let session = live["session"] as? [String: Any]
        let last = live["last_session"] as? [String: Any]
        let state = live["state"] as? String
        return Card(title: streaming ? "Headband connected" : "Headband not connected") {
            if guestLive != nil { GuestBadge(text: "Guest wearing it").padding(.bottom, 4) }
            // the receiver's note: "Battery ..." (a warning when it says charge) and "Mode: ..." lines, "; "-separated
            ForEach(((live["note"] as? String) ?? "").components(separatedBy: "; ")
                        .filter { $0.hasPrefix("Battery") || $0.hasPrefix("Mode") }, id: \.self) { n in
                Text(n).font(.footnote).foregroundStyle(n.contains("charge") ? Color.orange : Theme.muted)
            }
            if !loaded {
                Muted(text: "Checking…")
            } else if streaming {
                Text("Session \(EEGView.int(session?["id"]))"
                     + " · \(EEGView.minutes(EEGView.num(session?["minutes"])))"
                     + (EEGView.num(session?["usable"]).map { " · \(Int(($0 * 100).rounded()))% usable so far" } ?? ""))
                    .font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text)
                Muted(text: "Receiver on \(receiver) · updated \(EEGView.ageText(EEGView.num(live["age_s"])))"
                      + (EEGView.num(live["samples"]).map { " · \(Int($0)) of 1024 samples in the last 4 s" } ?? ""))
                HStack(spacing: 10) {
                    Button {
                        Task { await mark() }
                    } label: {
                        Label(marked ? "Marked" : "Mark this moment", systemImage: marked ? "checkmark" : "flag")
                            .font(.system(size: 14, weight: .semibold))
                    }
                    .buttonStyle(.bordered)
                    if let m = (live["markers"] as? [[String: Any]])?.first {
                        Muted(text: "Last mark " + EEGView.ago(m["at"] as? String))
                    }
                }
                .padding(.top, 6)
            } else {
                if running {
                    Muted(text: state == "streaming"
                          ? "The receiver on \(receiver) stopped getting data \(EEGView.ageText(EEGView.num(live["age_s"])))."
                          : "The receiver on \(receiver) is running and looking for the headband"
                            + " (checked \(EEGView.ageText(EEGView.num(live["heartbeat_age_s"])))): put it on and turn it on.")
                } else {
                    Muted(text: live["heartbeat_at"] == nil || live["heartbeat_at"] is NSNull
                          ? "No word from the receiver on the PC yet."
                          : "The receiver on the PC isn't running (last heard \(EEGView.ago(live["heartbeat_at"] as? String))).")
                }
                if let last {
                    Muted(text: "Last connected \(EEGView.ago(last["started_at"] as? String))"
                          + " for \(EEGView.minutes(EEGView.num(last["minutes"])))"
                          + " (\(EEGView.when(last["started_at"] as? String))).")
                        .padding(.top, 4)
                } else {
                    Muted(text: "Never connected yet.").padding(.top, 4)
                }
            }
        }
    }

    static func int(_ v: Any?) -> Int { (v as? NSNumber)?.intValue ?? 0 }

    static func ageText(_ s: Double?) -> String {
        guard let s else { return "-" }
        if s < 60 { return "\(Int(s.rounded())) s ago" }
        if s < 3600 { return "\(Int(s / 60)) min ago" }
        return "\(Int(s / 3600)) h ago"
    }

    // MARK: contact

    private var contact: [String: String] { live["contact"] as? [String: String] ?? [:] }

    private var contactCard: some View {
        let q = live["quality"] as? [String: Any] ?? [:]
        var sd: [String: Double] = [:]
        for ch in EEGView.channels { sd[ch] = EEGView.num((q[ch] as? [String: Any])?["sd"]) }
        return Card(title: "Sensor contact", intro: EEGView.tip(contact)) {
            HeadbandDiagram(contact: contact, sd: sd)
            HStack(spacing: 14) {
                ForEach(["good", "fair", "none"], id: \.self) { c in
                    HStack(spacing: 5) {
                        Circle().fill(EEGView.color(c)).frame(width: 9, height: 9)
                        Text(EEGView.contactWord(c)).font(.system(size: 12)).foregroundStyle(Theme.muted)
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 4)
        }
    }

    static func color(_ c: String?) -> Color {
        switch c {
        case "good": return .green
        case "fair": return .orange
        default: return .red
        }
    }

    static func contactWord(_ c: String?) -> String {
        switch c {
        case "good": return "Good"
        case "fair": return "Fair"
        default: return "No contact"
        }
    }

    /// What to do about the sensors that aren't good (the ears first: the staging lead is Fpz against TP9 / TP10).
    static func tip(_ contact: [String: String]) -> String {
        if contact.isEmpty { return "Waiting for the first 4 s of signal." }
        let ears = ["TP9", "TP10"].filter { contact[$0] != "good" }
        let front = ["AF7", "AF8"].filter { contact[$0] != "good" }
        var parts: [String] = []
        if !ears.isEmpty {
            parts.append("Dampen the ear sensors (\(ears.joined(separator: ", "))) with a little water and seat the band snugly behind the ears.")
        }
        if !front.isEmpty {
            parts.append("Press the forehead sensors (\(front.joined(separator: ", "))) flat on the skin and move hair out from under them.")
        }
        return parts.isEmpty ? "All four sensors are on the skin." : parts.joined(separator: " ")
    }

    // MARK: signal

    private var signalCard: some View {
        let wave = live["wave"] as? [String: Any] ?? [:]
        let fs = EEGView.num(live["fs"]) ?? 64
        var series: [String: [Double]] = [:]
        for ch in EEGView.channels { series[ch] = (wave[ch] as? [Any] ?? []).compactMap { EEGView.num($0) } }
        let lim = WaveRow.limit(series.values.flatMap { $0 })
        return Card(title: "Signal", intro: "The last 4 s per sensor, 1–30 Hz, all on one scale: ±\(Int(lim)) µV.") {
            ForEach(EEGView.channels, id: \.self) { ch in
                WaveRow(channel: ch, values: series[ch] ?? [], fs: fs, lim: lim, color: EEGView.color(contact[ch]))
            }
        }
    }

    // MARK: bands

    private var asleepNow: Bool { ["deep", "light", "rem"].contains(live["stage"] as? String ?? "") }

    private var bandsCard: some View {
        let b = live["bands"] as? [String: Any] ?? [:]
        let asleep = asleepNow
        let rows = EEGView.bandRows(b, asleep: asleep)
        let delta = (EEGView.num(b["delta"]) ?? 0) * 100
        let motion = EEGView.num(live["motion"])
        let noisy = live["artifact"] as? Bool ?? true
        let stage = live["stage"] as? String
        return Card(title: "Brain waves now",
                    intro: asleep ? "Share of 0.5–30 Hz power over the last 8 s (forehead against the ears)."
                                  : "Share of 4–30 Hz power over the last 8 s (forehead against the ears). Delta is apart: awake, it is mostly eye movement.") {
            Chart {
                ForEach(rows, id: \.0) { r in
                    BarMark(x: .value("Share", r.1), y: .value("Band", r.0))
                        .foregroundStyle(by: .value("Band", r.0))
                        .annotation(position: .trailing) {
                            Text(r.1 >= 10 ? "\(Int(r.1.rounded()))%" : String(format: "%.1f%%", r.1))
                                .font(.system(size: 11)).foregroundStyle(Theme.muted)
                        }
                }
            }
            .chartForegroundStyleScale(domain: EEGView.bandNames, range: EEGView.bandColors)
            .chartLegend(.hidden)
            .chartXScale(domain: 0.0...100.0)
            .chartXAxis { AxisMarks(values: [0.0, 25.0, 50.0, 75.0, 100.0]) { v in
                AxisGridLine()
                AxisValueLabel { if let x = v.as(Double.self) { Text("\(Int(x))%") } }
            } }
            .frame(height: asleep ? 130 : 110)
            .transaction { $0.animation = nil }
            if !asleep {
                Muted(text: String(format: "Delta (0.5–4 Hz) %.0f%% of all power: mostly eye movement while awake — the sensors are referenced to the middle of the forehead, right above the eyes. Sleep pressure (Mind now) uses the ear-to-ear lead instead.", delta))
                    .padding(.top, 2)
            }
            CardRow {
                Text("Motion: " + (motion.map { $0 > 0.05 ? "moving" : $0 > 0.02 ? "a little" : "still" } ?? "-")
                     + " · signal " + (noisy ? "noisy" : "clean"))
                    .font(.system(size: 14)).foregroundStyle(Theme.text)
                Muted(text: "Live sleep stage: " + EEGView.stageWord(stage)
                      + (EEGView.num(live["p_deep"]).map { " · deep-sleep chance \(Int(($0 * 100).rounded()))%" } ?? "")
                      + " (each 30 s)")
            }
        }
    }

    /// Awake: theta / alpha / sigma / beta re-shared over 4-30 Hz (their sum), so delta doesn't crowd them; asleep: all
    /// five as shares of 0.5-30 Hz.
    static func bandRows(_ b: [String: Any], asleep: Bool) -> [(String, Double)] {
        let all: [(String, String)] = [("Delta", "delta"), ("Theta", "theta"), ("Alpha", "alpha"), ("Sigma", "sigma"), ("Beta", "beta")]
        let keys = asleep ? all : Array(all.dropFirst())
        let vals: [Double] = keys.map { EEGView.num(b[$0.1]) ?? 0 }
        let tot = vals.reduce(0, +)
        let scale = asleep || tot <= 0 ? 100.0 : 100.0 / tot
        return zip(keys, vals).map { ($0.0.0, $0.1 * scale) }
    }

    static let bandNames = ["Delta", "Theta", "Alpha", "Sigma", "Beta"]
    static let bandColors: [Color] = [.indigo, .teal, .green, .purple, .orange]

    static func stageWord(_ s: String?) -> String {
        switch s {
        case "deep": return "deep"
        case "light": return "light"
        case "rem": return "REM"
        case "wake": return "awake"
        case "artifact": return "too noisy to tell"
        default: return "not yet (it needs a few clean minutes)"
        }
    }

    // MARK: mind now

    static let scoreItems: [(String, String, String)] = [
        ("Relaxation", "relaxation", "alpha"), ("Focus", "focus", "beta / (alpha + theta)"),
        ("Drowsiness", "drowsiness", "theta / alpha"), ("Workload", "workload", "frontal theta / alpha"),
        ("Sleep pressure", "sleep_pressure", "slow waves at the ears; rises with time awake")]

    /// The state read from the same percentiles the bars show (no separate band-share rule that can contradict them):
    /// the highest of relaxation / focus / drowsiness when it is 65+, else "Usual". None while the baseline builds.
    static func stateRead(_ pct: [String: Any], asleep: Bool) -> (String, String, Pill.Kind)? {
        if asleep { return ("Asleep", "the live stage says sleep", .good) }
        let cands: [(String, String, Pill.Kind)] = [("relaxation", "Relaxed", .good), ("focus", "Focused", .info),
                                                    ("drowsiness", "Drowsy", .warn)]
        var best: (Double, String, String, Pill.Kind)?
        for c in cands {
            if let v = num(pct[c.0]), v > (best?.0 ?? -1) { best = (v, c.0, c.1, c.2) }
        }
        guard let best else { return nil }
        if best.0 < 65 { return ("Usual", "no score stands out from your usual (all under 65)", .info) }
        return (best.2, "\(best.1) \(Int(best.0.rounded())) of 100 against your clean awake minutes", best.3)
    }

    private var scoresCard: some View {
        let sc = live["scores"] as? [String: Any] ?? [:]
        let pct = sc["pct"] as? [String: Any] ?? [:]
        let raw = sc["raw"] as? [String: Any] ?? [:]
        let have = sc["baseline_min"] as? [String: Any] ?? [:]
        let need = EEGView.num(sc["baseline_need_min"]) ?? 30
        let conf = EEGView.num(sc["conf"])
        let asleep = sc["awake"] as? Bool == false
        let haveMin = EEGView.num(have["relaxation"]) ?? 0
        let read = EEGView.stateRead(pct, asleep: asleep)
        var facts: [String] = []
        if let v = EEGView.num(sc["iaf"]) { facts.append(String(format: "alpha peak %.1f Hz", v)) }
        if let v = EEGView.num(sc["aperiodic"]) { facts.append(String(format: "1/f exponent %.2f", v)) }
        if let v = sc["vigall"] as? String { facts.append("vigilance " + v) }
        if let v = EEGView.num(sc["blinks"]) { facts.append(String(format: "%.0f blinks/min", v)) }
        return Card(title: "Mind now", intro: "Where the last 8 s fall among your own clean awake minutes: 50 = your usual, 90 = higher than 90% of them.") {
            if asleep {
                Muted(text: "Asleep: the waking scores pause.").padding(.bottom, 4)
            } else if let read {
                HStack(spacing: 8) {
                    Pill(text: read.0, kind: read.2)
                    Muted(text: read.1)
                }
                .padding(.bottom, 6)
            } else if haveMin < need {
                Muted(text: "Building your baseline: \(Int(haveMin)) of \(Int(need)) clean awake minutes. Until then each score shows its raw value (a log ratio: higher = more of it), not a 0–100, and there is no overall read.")
                    .padding(.bottom, 4)
            }
            ForEach(EEGView.scoreItems, id: \.1) { it in
                scoreRow(it, pct: pct, raw: raw, have: have, need: need)
            }
            activationBlock(sc, pct: pct, raw: raw, have: have, need: need)
            if let faa = EEGView.num(raw["faa"]) {
                Muted(text: String(format: "Frontal alpha asymmetry %+.2f", faa)
                      + (EEGView.num(pct["faa"]).map { " (\(Int($0.rounded())))" } ?? "")
                      + " · experimental: right minus left alpha, higher = more left-frontal activity").padding(.top, 4)
            }
            if !facts.isEmpty { Muted(text: facts.joined(separator: " · ")).padding(.top, 4) }
            if let conf { Muted(text: "Confidence \(Int((conf * 100).rounded()))% (sensor contact, stillness, baseline size)").padding(.top, 2) }
        }
    }

    @ViewBuilder
    private func scoreRow(_ it: (String, String, String), pct: [String: Any], raw: [String: Any], have: [String: Any],
                          need: Double) -> some View {
        if let p = EEGView.num(pct[it.1]) {
            ScoreBar(label: it.0, value: p, note: it.2)
        } else if let r = EEGView.num(raw[it.1]) {
            RawScoreRow(label: it.0, raw: String(format: "%+.2f", r), note: it.2,
                        building: "baseline \(Int(EEGView.num(have[it.1]) ?? 0)) of \(Int(need)) min")
        } else {
            ScoreBar(label: it.0, value: nil, note: it.2)
        }
    }

    /// Prefrontal activation (fNIRS): the score, the last ~3 min of HbO / HbR, left vs right.
    @ViewBuilder
    private func activationBlock(_ sc: [String: Any], pct: [String: Any], raw: [String: Any], have: [String: Any],
                                 need: Double) -> some View {
        let fn = sc["fnirs"] as? [String: Any] ?? [:]
        let pts = EEGView.hbPoints(fn["series"] as? [String: Any])
        let left = EEGView.num(fn["act_L"])
        let right = EEGView.num(fn["act_R"])
        if !fn.isEmpty || EEGView.num(raw["activation"]) != nil {
            SubHeader(text: "Prefrontal activation")
            Muted(text: "Blood oxygen rising in the front of your brain = mental effort. From the forehead light sensors (fNIRS); blood flow lags the brain by 5–10 s, so this is the last 20 s against the 2 min before, not the last 8 s.")
            if let p = EEGView.num(pct["activation"]) {
                ScoreBar(label: "Activation", value: p, note: "HbO up, HbR down")
            } else if let r = EEGView.num(raw["activation"]) {
                RawScoreRow(label: "Activation", raw: String(format: "%+.2f µM", r), note: "HbO − HbR change",
                            building: "baseline \(Int(EEGView.num(have["activation"]) ?? 0)) of \(Int(need)) min")
            } else {
                Muted(text: "Needs about a minute of clean light signal.")
            }
            if pts.count > 2 {
                HbSparkline(points: pts)
            }
            if left != nil || right != nil {
                Muted(text: "Left " + (left.map { String(format: "%+.2f", $0) } ?? "-") + " · right "
                      + (right.map { String(format: "%+.2f", $0) } ?? "-") + " µM (HbO − HbR, last 20 s vs the 2 min before)")
            }
            if let pair = fn["fnirs_pair"] as? String {
                Muted(text: "\(pair) nm" + ((fn["fnirs_ss"] as? Bool ?? false)
                      ? " · scalp blood flow removed with the inner sensors (assumed short channels)"
                      : " · no short channel: scalp blood flow not removed"))
            }
        }
    }

    /// The sparkline's points: minutes before now (0 = now) for HbO and HbR.
    static func hbPoints(_ series: [String: Any]?) -> [HbPoint] {
        guard let series else { return [] }
        let step = (num(series["step_s"]) ?? 5) / 60
        var out: [HbPoint] = []
        for (kind, key) in [("HbO", "hbo"), ("HbR", "hbr")] {
            let v = (series[key] as? [Any] ?? []).compactMap { num($0) }
            for (i, x) in v.enumerated() {
                out.append(HbPoint(id: out.count, t: Double(i - v.count + 1) * step, v: x, kind: kind))
            }
        }
        return out
    }

    // MARK: body

    private var sensorsCard: some View {
        let s = live["sensors"] as? [String: Any] ?? [:]
        let optics = EEGView.num(s["optics"]) != nil
        var rows: [(String, String)] = []
        if optics {
            rows.append(("Heart rate", EEGView.fmt(s["hr"], "%.0f bpm")))
            rows.append(("HRV (RMSSD)", EEGView.fmt(s["rmssd"], "%.0f ms")))
        }
        rows.append(("Breathing", EEGView.fmt(s["resp_rate"], "%.0f /min") + EEGView.respSources(s["resp_src"] as? String)))
        if optics {
            rows.append(("SpO2 (relative, uncalibrated)", EEGView.spo2Text(s)))
            rows.append(("Forehead oxygenation (fNIRS)", EEGView.fmt(s["hbo"], "HbO %+.2f") + EEGView.fmt(s["hbr"], " · HbR %+.2f µM")))
        }
        rows.append(("Head motion", EEGView.fmt(s["gyro_rms"], "%.1f °/s")))
        if let p = s["position"] as? String { rows.append(("Position", p.capitalized)) }
        rows.append(("Battery", EEGView.fmt(s["battery"], "%.0f%%")
                     + (EEGView.num(s["battery_left_h"]).map { String(format: " · ~%.1f h left", $0) } ?? "")))
        if let m = s["mode_label"] as? String { rows.append(("Mode", m)) }
        let preset = live["preset"] as? String ?? "-"
        return Card(title: "Body", intro: optics
                    ? "From the forehead's light sensors (heart, blood oxygen) and the motion sensor. Oxygenation is the change since the session started."
                    : "Motion only: the headband's preset (\(preset)) has the light sensors off.") {
            ForEach(rows, id: \.0) { r in
                HStack {
                    Text(r.0).font(.system(size: 14)).foregroundStyle(Theme.text)
                    Spacer()
                    Text(r.1).font(.system(size: 14, weight: .semibold)).monospacedDigit().foregroundStyle(Theme.text)
                }
                .padding(.vertical, 3)
            }
        }
    }

    /// How many independent breathing signals agreed (light swing, pulse size, beat timing, head motion): the rate is
    /// shown only when 2+ agree (eeg_extra.resp_metrics).
    static func respSources(_ src: String?) -> String {
        guard let src, !src.isEmpty else { return "" }
        let n = src.split(separator: "+").count
        return " (\(n) signals agree)"
    }

    /// SpO2 needs a red and an infrared pulse at the same sensor; the headband's IR rows can be dark (no %, then), and
    /// the red / near-IR ratio is a within-session trend only.
    static func spo2Text(_ s: [String: Any]) -> String {
        if let v = num(s["spo2_rel"]) { return String(format: "%.0f%%", v) + fmt(s["spo2_ratio"], " · R %.2f") }
        if num(s["spo2_ratio"]) != nil { return "out of range" + fmt(s["spo2_ratio"], " · R %.2f") }
        if num(s["spo2_ratio_nir"]) != nil { return "no IR pulse" + fmt(s["spo2_ratio_nir"], " · red/NIR %.2f") }
        return "-"
    }

    // MARK: sessions

    private var sessionsCard: some View {
        Card(title: "Sessions", intro: sessions.isEmpty ? nil : "Every wear; usable = the share of 30 s epochs clean enough to score.") {
            if sessions.isEmpty {
                Muted(text: loaded ? "No sessions yet." : "Loading…")
            }
            ForEach(Array(sessions.enumerated()), id: \.offset) { _, s in
                NavigationLink {
                    EEGSessionView(id: EEGView.int(s["id"]))
                } label: {
                    sessionRow(s)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func sessionRow(_ s: [String: Any]) -> some View {
        let open = s["open"] as? Bool ?? false
        let usable = EEGView.num(s["usable"])
        let n3 = EEGView.num(s["n3_min"])
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text(EEGView.when(s["started_at"] as? String) + (open ? " · on now" : ""))
                    .font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text)
                Muted(text: EEGView.minutes(EEGView.num(s["minutes"]))
                      + " · " + (usable.map { "\(Int(($0 * 100).rounded()))% usable" } ?? "no epochs")
                      + (n3.map { " · deep (YASA) \(EEGView.minutes($0))" } ?? ""))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.muted.opacity(0.6))
        }
        .padding(.vertical, 9)
        .overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: 1) }
        .contentShape(Rectangle())
    }
}

/// The head from above (nose up, left on the left) with the Muse's four sensors in their places: AF7 / AF8 on the
/// forehead, TP9 / TP10 behind the ears; each colored by its contact, with its sd (µV) under the name.
struct HeadbandDiagram: View {
    let contact: [String: String]
    let sd: [String: Double]

    var body: some View {
        GeometryReader { g in
            let w = g.size.width, h = g.size.height
            let cx = w / 2, cy = h / 2 + 6
            let ry = h * 0.40, rx = min(ry * 0.85, w * 0.3)
            ZStack {
                // ears
                Ellipse().stroke(Theme.muted.opacity(0.4), lineWidth: 2).frame(width: 12, height: 30).position(x: cx - rx - 5, y: cy)
                Ellipse().stroke(Theme.muted.opacity(0.4), lineWidth: 2).frame(width: 12, height: 30).position(x: cx + rx + 5, y: cy)
                // nose
                Path { p in
                    p.move(to: CGPoint(x: cx - 9, y: cy - ry + 2))
                    p.addLine(to: CGPoint(x: cx, y: cy - ry - 12))
                    p.addLine(to: CGPoint(x: cx + 9, y: cy - ry + 2))
                }
                .stroke(Theme.muted.opacity(0.4), lineWidth: 2)
                Ellipse().fill(Theme.page).frame(width: rx * 2, height: ry * 2).position(x: cx, y: cy)
                Ellipse().stroke(Theme.muted.opacity(0.4), lineWidth: 2).frame(width: rx * 2, height: ry * 2).position(x: cx, y: cy)
                // the band: over the forehead to behind the ears
                Path { p in
                    p.move(to: CGPoint(x: cx - rx, y: cy + ry * 0.12))
                    p.addQuadCurve(to: CGPoint(x: cx + rx, y: cy + ry * 0.12), control: CGPoint(x: cx, y: cy - ry * 1.55))
                }
                .stroke(Theme.accent.opacity(0.25), style: StrokeStyle(lineWidth: 8, lineCap: .round))
                ForEach(HeadbandDiagram.spots, id: \.0) { s in
                    sensor(s.0).position(x: cx + s.1 * rx, y: cy + s.2 * ry)
                }
            }
        }
        .frame(height: 190)
    }

    /// (channel, x, y) as fractions of the head's radii from its center
    static let spots: [(String, CGFloat, CGFloat)] = [("AF7", -0.55, -0.62), ("AF8", 0.55, -0.62),
                                                      ("TP9", -1.0, 0.12), ("TP10", 1.0, 0.12)]

    private func sensor(_ ch: String) -> some View {
        VStack(spacing: 1) {
            Circle().fill(EEGView.color(contact[ch])).frame(width: 22, height: 22)
                .overlay(Circle().stroke(.white, lineWidth: 2))
                .shadow(color: .black.opacity(0.15), radius: 2, y: 1)
            Text(ch).font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.text)
            Text(sd[ch].map { "\(Int($0.rounded())) µV" } ?? "-").font(.system(size: 10)).foregroundStyle(Theme.muted)
        }
        .fixedSize()
    }
}

/// One 0-100 score as a bar with its number (none: a grey track and a dash); the tick marks 50, my usual.
struct ScoreBar: View {
    let label: String
    let value: Double?
    let note: String

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(label).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text)
                Text(note).font(.system(size: 11)).foregroundStyle(Theme.muted)
                Spacer()
                Text(value.map { "\(Int($0.rounded()))" } ?? "-").font(.system(size: 15, weight: .semibold)).monospacedDigit()
                    .foregroundStyle(Theme.text)
            }
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.line).frame(height: 8)
                    Capsule().fill(Theme.accent).frame(width: g.size.width * CGFloat(min(max((value ?? 0) / 100, 0), 1)), height: 8)
                    Rectangle().fill(Theme.muted.opacity(0.6)).frame(width: 1.5, height: 12).offset(x: g.size.width / 2)
                }
            }
            .frame(height: 12)
        }
        .padding(.vertical, 4)
    }
}

/// A score before its baseline exists: the raw value (no bar: a raw log ratio has no 0-100 place yet) and how far the
/// baseline is.
struct RawScoreRow: View {
    let label: String
    let raw: String
    let note: String
    let building: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(label).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text)
                Text(note).font(.system(size: 11)).foregroundStyle(Theme.muted)
                Spacer()
                Text(raw).font(.system(size: 15, weight: .semibold)).monospacedDigit().foregroundStyle(Theme.text)
            }
            Text("raw value · " + building).font(.system(size: 11)).foregroundStyle(Theme.muted)
        }
        .padding(.vertical, 4)
    }
}

struct HbPoint: Identifiable {
    let id: Int
    let t: Double
    let v: Double
    let kind: String
}

/// The last ~3 min of prefrontal HbO (red) and HbR (blue), uM against the session baseline; x in minutes before now.
struct HbSparkline: View {
    let points: [HbPoint]

    var body: some View {
        Chart {
            ForEach(points) { p in
                LineMark(x: .value("min", p.t), y: .value("µM", p.v), series: .value("Kind", p.kind))
                    .foregroundStyle(by: .value("Kind", p.kind))
                    .lineStyle(StrokeStyle(lineWidth: 1.5))
            }
        }
        .chartForegroundStyleScale(domain: ["HbO", "HbR"], range: [Color.red, Color.blue])
        .chartLegend(position: .bottom)
        .chartXAxis { AxisMarks(values: .automatic(desiredCount: 4)) { v in
            AxisGridLine()
            AxisValueLabel { if let x = v.as(Double.self) { Text(HbSparkline.label(x)) } }
        } }
        .frame(height: 90)
        .transaction { $0.animation = nil }
    }

    static func label(_ x: Double) -> String {
        x > -0.01 ? "now" : String(format: "%.0f min", -x)
    }
}

/// One channel's last 4 s on the card's shared symmetric scale (lim, steps of 25 µV so it doesn't jump every refresh):
/// grid lines at -lim, 0 and +lim, no per-row numbers (stacked rows' edge labels collided: "50" over "25"); the card's
/// intro states the scale once.
struct WaveRow: View {
    let channel: String
    let values: [Double]
    let fs: Double
    let lim: Double
    let color: Color

    static func limit(_ all: [Double]) -> Double {
        let peak = all.map { abs($0) }.max() ?? 0
        return max(25, (peak / 25).rounded(.up) * 25)
    }

    var body: some View {
        let n = values.count
        HStack(alignment: .center, spacing: 6) {
            Text(channel).font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.text).frame(width: 36, alignment: .leading)
            Chart {
                ForEach(Array(values.enumerated()), id: \.offset) { i, v in
                    LineMark(x: .value("s", Double(i - n) / fs), y: .value("µV", v))
                        .lineStyle(StrokeStyle(lineWidth: 1))
                        .foregroundStyle(Theme.accent)
                }
            }
            .chartXScale(domain: -4.0...0.0)
            .chartYScale(domain: -lim...lim)
            .chartXAxis(.hidden)
            .chartYAxis { AxisMarks(values: [-lim, 0, lim]) { _ in AxisGridLine() } }
            .frame(height: 58)
            .transaction { $0.animation = nil }
            Circle().fill(color).frame(width: 8, height: 8)
        }
        .padding(.vertical, 2)
    }
}

/// One wear: the hypnogram (the live stage per 30 s, or YASA's after the night once scored) and the band shares over
/// time (clean epochs only), with how often each sensor had good contact. public.app_eeg_sessions(p_session).
struct EEGSessionView: View {
    let id: Int
    @EnvironmentObject var store: Store
    @State private var data: [String: Any] = [:]
    @State private var error: String?
    @State private var loaded = false
    @State private var source = "live"
    @State private var sel: Date?   // a finger on any of the session's charts

    /// The scrubbed epoch's sigma / alpha / beta shares.
    private func bandLines(_ t: Date, _ pts: [(Int, Date, String, Double)]) -> [ScrubLine] {
        var out: [ScrubLine] = []
        for (name, color) in [("Sigma", Color.purple), ("Alpha", Color.green), ("Beta", Color.orange)] {
            if let p = Scrub.at(pts.filter { $0.2 == name }, t, within: 20, by: { $0.1 }) {
                out.append(ScrubLine(name: name, value: String(format: "%.1f %%", p.3), color: color))
            }
        }
        return out
    }

    struct Ep: Identifiable {
        let id: Int
        let at: Date
        let stage: String?
        let yasa: String?
        let delta, sigma, alpha, beta: Double?
        let artifact: Bool
        let contact: [String: String]
    }

    private var epochs: [Ep] {
        let raw = data["epochs"] as? [[String: Any]] ?? []
        var out: [Ep] = []
        for (i, e) in raw.enumerated() {
            guard let at = ModelSkillView.date(e["at"] as? String) else { continue }
            out.append(Ep(id: i, at: at, stage: e["stage"] as? String, yasa: e["yasa"] as? String,
                          delta: EEGView.num(e["delta"]), sigma: EEGView.num(e["sigma"]), alpha: EEGView.num(e["alpha"]),
                          beta: EEGView.num(e["beta"]), artifact: e["artifact"] as? Bool ?? true,
                          contact: e["contact"] as? [String: String] ?? [:]))
        }
        return out
    }

    var body: some View {
        let eps = epochs
        ZStack {
            Theme.page.ignoresSafeArea()
            ScrollView {
                LazyVStack(spacing: 14) {
                    if let error { Text(error).font(.footnote).foregroundStyle(.red) }
                    if !loaded {
                        ProgressView().padding(.top, 40)
                    } else {
                        summary(eps)
                        hypnogram(eps)
                        bands(eps)
                        contactShare(eps)
                    }
                }
                .reportPage(pdf: nil)
            }
            .refreshable { await load() }
        }
        .navigationTitle("Session \(id)")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
    }

    private func load() async {
        do {
            let d = try await API(creds: store.creds).rpc("app_eeg_sessions", json: ["p_session": id])
            data = (try JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
            error = data["error"] as? String
        } catch {
            self.error = APIError.describe(error)
        }
        loaded = true
    }

    private func summary(_ eps: [Ep]) -> some View {
        let start = ModelSkillView.date(data["started_at"] as? String)
        let end = ModelSkillView.date(data["ended_at"] as? String) ?? eps.last.map { $0.at.addingTimeInterval(30) }
        let mins = start.flatMap { s in end.map { $0.timeIntervalSince(s) / 60 } }
        let usable = eps.isEmpty ? nil : Double(eps.filter { !$0.artifact }.count) / Double(eps.count)
        let night = data["night_summary"] as? [String: Any]
        return Card(title: EEGView.when(data["started_at"] as? String)) {
            Text(EEGView.minutes(mins) + (data["ended_at"] is String ? "" : " · on now"))
                .font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text)
            Muted(text: (usable.map { "\(Int(($0 * 100).rounded()))% usable signal" } ?? "No epochs")
                  + " · \(eps.count) epochs of 30 s"
                  + " · deep (live) \(EEGView.minutes(Double(eps.filter { $0.stage == "deep" }.count) / 2))")
            if let med = data["meditation"] as? [String: Any], EEGSessionView.awakeMinutes(med) > 0 {
                Muted(text: "Awake: calm \(EEGView.minutes(EEGView.num(med["calm_min"])))"
                      + " · neutral \(EEGView.minutes(EEGView.num(med["neutral_min"])))"
                      + " · active \(EEGView.minutes(EEGView.num(med["active_min"])))"
                      + " · \(EEGView.int(med["recoveries"])) recoveries (back to calm)")
                    .padding(.top, 2)
            }
            if let jaw = data["jaw"] as? [String: Any], !jaw.isEmpty {
                Muted(text: "Jaw: " + jaw.keys.sorted().map { "\(EEGView.int(jaw[$0])) \($0)" }.joined(separator: " · "))
                    .padding(.top, 2)
            }
            if let marks = data["markers"] as? [[String: Any]], !marks.isEmpty {
                Muted(text: "Marked: " + marks.map { EEGView.when($0["at"] as? String) }.joined(separator: ", "))
                    .padding(.top, 2)
            }
            if let night {
                Muted(text: "Scored (YASA): deep \(EEGView.minutes(EEGView.num(night["n3_min"])))"
                      + " · light \(EEGView.minutes(EEGView.num(night["n2_min"])))"
                      + " · REM \(EEGView.minutes(EEGView.num(night["rem_min"])))"
                      + " · awake \(EEGView.minutes(EEGView.num(night["wake_min"])))")
                    .padding(.top, 2)
            }
        }
    }

    static func awakeMinutes(_ med: [String: Any]) -> Double {
        let keys = ["calm_min", "neutral_min", "active_min"]
        return keys.reduce(0.0) { sum, k in sum + (EEGView.num(med[k]) ?? 0) }
    }

    static let levels = ["Wake", "REM", "Light", "Deep", "Noisy"]

    static func level(live s: String?) -> String {
        switch s {
        case "wake": return "Wake"
        case "rem": return "REM"
        case "light": return "Light"
        case "deep": return "Deep"
        default: return "Noisy"
        }
    }

    static func level(yasa s: String?) -> String? {
        switch s {
        case "W": return "Wake"
        case "R": return "REM"
        case "N1", "N2": return "Light"
        case "N3": return "Deep"
        default: return nil
        }
    }

    static func levelColor(_ l: String) -> Color {
        switch l {
        case "Wake": return .orange
        case "REM": return .teal
        case "Light": return .blue
        case "Deep": return .indigo
        default: return Color.gray.opacity(0.45)
        }
    }

    private func hypnogram(_ eps: [Ep]) -> some View {
        let hasYasa = eps.contains { $0.yasa != nil }
        let useYasa = hasYasa && source == "yasa"
        let rows: [(Int, Date, String)] = eps.compactMap { e in
            let l = useYasa ? EEGSessionView.level(yasa: e.yasa) : EEGSessionView.level(live: e.stage)
            return l.map { (e.id, e.at, $0) }
        }
        return Card(title: "Hypnogram",
                    intro: useYasa ? "YASA's stage per 30 s, scored after the night."
                                   : "The live stage per 30 s; Noisy = movement or a sensor off.") {
            if hasYasa {
                Picker("Stages", selection: $source) {
                    Text("Live").tag("live")
                    Text("YASA").tag("yasa")
                }
                .pickerStyle(.segmented)
                .padding(.bottom, 6)
            }
            if rows.isEmpty {
                Muted(text: "No epochs in this session.")
            } else {
                let hit = Scrub.nearest(rows, at: sel.map { $0.addingTimeInterval(-15) }, by: { $0.1 })
                ChartBox("Hypnogram") { big in
                    Chart {
                        ForEach(rows, id: \.0) { r in
                            RectangleMark(xStart: .value("Start", r.1), xEnd: .value("End", r.1.addingTimeInterval(30)),
                                          y: .value("Stage", r.2))
                                .foregroundStyle(EEGSessionView.levelColor(r.2))
                        }
                        if let h = hit {
                            ScrubRule(x: h.1.addingTimeInterval(15), title: Scrub.time(h.1),
                                      lines: [ScrubLine(name: "", value: h.2, color: EEGSessionView.levelColor(h.2))])
                        }
                    }
                    .chartYScale(domain: EEGSessionView.levels)
                    .chartXAxis { AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                        AxisGridLine()
                        AxisValueLabel(format: .dateTime.hour().minute())
                    } }
                    .chartXSelection(value: $sel)
                    .sensoryFeedback(.selection, trigger: hit?.1)
                    .frame(height: big ? nil : 170)
                }
            }
        }
    }

    private func bands(_ eps: [Ep]) -> some View {
        let clean = eps.filter { !$0.artifact }
        var pts: [(Int, Date, String, Double)] = []
        for e in clean {
            for (name, v) in [("Sigma", e.sigma), ("Alpha", e.alpha), ("Beta", e.beta)] {
                if let v { pts.append((pts.count, e.at, name, v * 100)) }
            }
        }
        let delta: [(Int, Date, Double)] = clean.compactMap { e in e.delta.map { (e.id, e.at, $0 * 100) } }
        return Card(title: "Band shares", intro: "Share of 0.5–30 Hz power per clean 30 s epoch (forehead against the ears).") {
            if clean.isEmpty {
                Muted(text: "No clean epochs to chart.")
            } else {
                let dHit = Scrub.nearest(delta, at: sel, by: { $0.1 })
                let bHit = Scrub.nearest(pts, at: sel, by: { $0.1 })?.1
                ChartBox("Band shares") { big in
                    SubHeader(text: "Delta (slow waves, deep sleep)")
                    Chart {
                        ForEach(delta, id: \.0) { p in
                            LineMark(x: .value("Time", p.1), y: .value("%", p.2))
                                .foregroundStyle(Color.indigo)
                        }
                        if let h = dHit {
                            ScrubRule(x: h.1, title: Scrub.time(h.1),
                                      lines: [ScrubLine(name: "Delta", value: String(format: "%.1f %%", h.2), color: Color.indigo)])
                        }
                    }
                    .chartYScale(domain: .automatic(includesZero: false))
                    .chartXAxis { AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                        AxisGridLine()
                        AxisValueLabel(format: .dateTime.hour().minute())
                    } }
                    .chartXSelection(value: $sel)
                    .sensoryFeedback(.selection, trigger: dHit?.1)
                    .frame(height: big ? nil : 110)
                    SubHeader(text: "Sigma (spindles), alpha (relaxed, eyes closed), beta (alert)")
                    Chart {
                        ForEach(pts, id: \.0) { p in
                            LineMark(x: .value("Time", p.1), y: .value("%", p.3), series: .value("Band", p.2))
                                .foregroundStyle(by: .value("Band", p.2))
                        }
                        if let t = bHit {
                            ScrubRule(x: t, title: Scrub.time(t), lines: bandLines(t, pts))
                        }
                    }
                    .chartForegroundStyleScale(domain: ["Sigma", "Alpha", "Beta"], range: [Color.purple, Color.green, Color.orange])
                    .chartLegend(position: .bottom)
                    .chartXAxis { AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                        AxisGridLine()
                        AxisValueLabel(format: .dateTime.hour().minute())
                    } }
                    .chartXSelection(value: $sel)
                    .frame(height: big ? nil : 150)
                }
            }
        }
    }

    private func contactShare(_ eps: [Ep]) -> some View {
        let withQ = eps.filter { !$0.contact.isEmpty }
        return Card(title: "Sensor contact", intro: "Share of epochs each sensor had good contact.") {
            if withQ.isEmpty {
                Muted(text: "No contact numbers in this session (older receiver).")
            } else {
                ForEach(EEGView.channels, id: \.self) { ch in
                    let good = Double(withQ.filter { $0.contact[ch] == "good" }.count) / Double(withQ.count)
                    let none = Double(withQ.filter { $0.contact[ch] == "none" }.count) / Double(withQ.count)
                    CardRow {
                        HStack {
                            Text(ch).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text)
                            Spacer()
                            Text("\(Int((good * 100).rounded()))% good · \(Int((none * 100).rounded()))% no contact")
                                .font(.system(size: 13)).monospacedDigit().foregroundStyle(Theme.muted)
                        }
                    }
                }
            }
        }
    }
}

/// The Sleep screen's way in: the headband's state in one line (one read of public.app_eeg_live, no polling here)
/// and the EEG screen behind it.
struct EEGLinkCard: View {
    @EnvironmentObject var store: Store
    @State private var live: [String: Any] = [:]

    var body: some View {
        let streaming = live["streaming"] as? Bool ?? false
        let last = live["last_session"] as? [String: Any]
        Card(title: "EEG headband") {
            if let g = live["guest"] as? [String: Any] {
                HStack(spacing: 6) { GuestBadge(); Muted(text: EEGGuest.line(g)) }.padding(.bottom, 4)
            }
            NavigationLink {
                EEGView()
            } label: {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(streaming ? "Connected now: live signal and sensor contact" : "Live signal, sensor contact, sessions")
                            .font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.accent)
                        if !streaming, let last {
                            Muted(text: "Last on \(EEGView.ago(last["started_at"] as? String)), \(EEGView.minutes(EEGView.num(last["minutes"])))")
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.muted.opacity(0.6))
                }
                .padding(.vertical, 6)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .task {
            if let d = try? await API(creds: store.creds).rpc("app_eeg_live"),
               let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
                live = o
            }
        }
    }
}
