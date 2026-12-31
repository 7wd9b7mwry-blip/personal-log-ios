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
///   Recordings the headband's days (5 AM to 5 AM) and each stretch it was on (reconnects are gaps inside one, not
///              new entries): a day or a recording opens its time range (EEGSessionView: signal, sleep, waking scores)
/// public.app_eeg_live (eeg.live, overwritten by the receiver every ~1.5 s while a session is open), polled every
/// 1.5 s while this screen is on screen and the app active (5 s while the headband is off), and
/// public.app_eeg_recordings. Reached from the Log tab (with Urine strip and ECG), the Sleep screen (EEGLinkCard) and Integrations.
struct EEGView: View {
    @EnvironmentObject var store: Store
    @Environment(\.scenePhase) private var phase
    @State private var live: [String: Any] = [:]
    @State private var days: [[String: Any]] = []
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
                    HubInsightCard(report: "Cognition", starters: ["When is my EEG focus highest, and what comes before it?",
                                                                   "Does last night's sleep show in my waking EEG?"])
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
                    BrainGamesLinkCard()
                    EEGMoreCard()
                    recordingsCard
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
                if streaming && n % 20 == 0 { await loadSessions() }   // the open recording's length / usable share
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
            let d = try await API(creds: store.creds).rpc("app_eeg_recordings")
            let o = (try JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
            days = o["days"] as? [[String: Any]] ?? []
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
        let offHead = streaming && (live["off_head"] as? Bool ?? false)
        return Card(title: offHead ? "Not on head" : streaming ? "Headband connected" : "Headband not connected") {
            if guestLive != nil { GuestBadge(text: "Guest wearing it").padding(.bottom, 4) }
            // the receiver's note: "Battery ..." (a warning when it says charge) and "Mode: ..." lines, "; "-separated
            ForEach(((live["note"] as? String) ?? "").components(separatedBy: "; ")
                        .filter { $0.hasPrefix("Battery") || $0.hasPrefix("Mode") }, id: \.self) { n in
                Text(n).font(.footnote).foregroundStyle(n.contains("charge") ? Color.orange : Theme.muted)
            }
            if !loaded {
                Muted(text: "Checking…")
            } else if offHead {
                Text("Streaming, but not from a head")
                    .font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text)
                Muted(text: "All sensors read mains hum (on the desk or charging), so nothing is recorded as usable. Off the head for 5 min, the PC stops the stream to save the battery and checks again every 4 min; overnight it only marks it.")
            } else if streaming {
                Text("Recording · \(EEGView.minutes(EEGView.num(session?["minutes"])))"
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

    /// The live combined state (Engaged / Strained / Relaxed / Neutral / Tired): the stretch that holds now (5-min hold,
    /// as the State lane), else where the last 5 min lean before anything has held. Nil without enough clean minutes.
    static func mindLine(_ m: [String: Any]?) -> (String, String)? {
        guard let m else { return nil }
        let lean = m["lean"] as? String
        if let st = m["state"] as? String {
            var t = "for \(EEGView.minutes(num(m["min"])))"
            if let since = EEGDayModel.date(m["since"]) { t += " (since \(EEGDayModel.clock(since)))" }
            if let lean, lean != st { t += " · last 5 min lean \(lean)" }
            return (st, t + " · energy and tension against your own thirds, as in the day's State bar")
        }
        if let lean { return (lean, "last 5 min; shows as a state once it holds 5 min") }
        return nil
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
            } else if let mind = EEGView.mindLine(live["mind"] as? [String: Any]) {
                // the combined waking state, the same one the day's State lane shows (eeg.mind_live)
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(mind.0).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                        .padding(.horizontal, 9).padding(.vertical, 3)
                        .background(Capsule().fill(EEGStateLane.color(mind.0)))
                    Muted(text: mind.1)
                }
                .padding(.bottom, 6)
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
            // contact-corrected when the receiver sends it (#942): raw FAA mostly tracks which forehead sensor sits worse
            if let faa = EEGView.num(sc["faa_adj"]) ?? EEGView.num(raw["faa"]) {
                let adj = EEGView.num(sc["faa_adj"]) != nil
                // the percentile counts only when it ranks the same value the line shows
                let samePct = adj == ((sc["faa_pct_src"] as? String) == "faa_adj")
                let pctText: String = samePct ? (EEGView.num(pct["faa"]).map { " (\(Int($0.rounded())))" } ?? "") : ""
                let label: String = String(format: "Frontal alpha asymmetry %+.2f", faa) + (adj ? " contact-corrected" : "")
                Muted(text: label + pctText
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

    // MARK: recordings

    private var recordingsCard: some View {
        Card(title: "Recordings",
             intro: days.isEmpty ? nil : "Each day (5 AM to 5 AM) opens as one timeline; under it, the stretches the headband was on (a short Bluetooth drop is a gap inside one). Usable = the share of 30 s epochs with a clean signal.") {
            if days.isEmpty {
                Muted(text: loaded ? "Nothing recorded yet: put the headband on and the PC records it by itself." : "Loading…")
            }
            ForEach(Array(days.enumerated()), id: \.offset) { _, d in
                let recs = d["recordings"] as? [[String: Any]] ?? []
                NavigationLink(value: EntityRoute.eegRange(from: d["from"] as? String ?? "",
                                                           to: (d["open"] as? Bool ?? false) ? nil : d["to"] as? String,
                                                           title: EEGView.dayTitle(d["day"] as? String))) {
                    dayRow(d)
                }
                .buttonStyle(.plain)
                ForEach(Array(recs.enumerated()), id: \.offset) { _, r in
                    recordingRow(r)   // detail only: the day opens as one merged view
                }
            }
        }
    }

    static func dayTitle(_ s: String?) -> String {
        guard let d = EEGNightsView.day(s) else { return "Day" }
        return d.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
    }

    static func span(_ a: String?, _ b: String?) -> String {
        guard let s = ModelSkillView.date(a) else { return "Recording" }
        let e = ModelSkillView.date(b)
        return s.formatted(.dateTime.weekday(.abbreviated).hour().minute())
            + (e.map { "–" + $0.formatted(date: .omitted, time: .shortened) } ?? "")
    }

    private func dayRow(_ d: [String: Any]) -> some View {
        let worn = EEGView.num(d["worn_min"]) ?? 0
        let clean = EEGView.num(d["clean_min"]) ?? 0
        let drops = EEGView.int(d["drops"])
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text(EEGView.dayTitle(d["day"] as? String) + ((d["open"] as? Bool ?? false) ? " · on now" : ""))
                    .font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text)
                Muted(text: "\(EEGView.minutes(worn)) worn · \(worn > 0 ? Int((clean / worn * 100).rounded()) : 0)% clean"
                      + (drops > 0 ? " · \(drops) short drop\(drops == 1 ? "" : "s")" : ""))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.muted.opacity(0.6))
        }
        .padding(.top, 12).padding(.bottom, 6)
        .overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: 1) }
        .contentShape(Rectangle())
    }

    private func recordingRow(_ r: [String: Any]) -> some View {
        let open = r["open"] as? Bool ?? false
        let usable = EEGView.num(r["usable"])
        let drops = EEGView.int(r["drops"])
        let night = r["night"] as? [String: Any]
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text(EEGView.span(r["start"] as? String, open ? nil : r["end"] as? String) + (open ? " · on now" : ""))
                    .font(.system(size: 14)).foregroundStyle(Theme.text)
                Muted(text: EEGView.minutes(EEGView.num(r["worn_min"]))
                      + " · " + (usable.map { "\(Int(($0 * 100).rounded()))% usable" } ?? "no epochs")
                      + (drops > 0 ? " · \(drops) drop\(drops == 1 ? "" : "s") (\(EEGView.minutes(EEGView.num(r["drop_min"]))))" : "")
                      + (night.flatMap { EEGView.num($0["asleep_min"]) }.map { " · asleep \(EEGView.minutes($0))" } ?? ""))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.leading, 12).padding(.vertical, 4)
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

/// A day (5 AM to 5 AM) or any stretch of time as one merged view, across every recording and reconnect: plain
/// sentences for the day and the night, one State card for the awake time (the combined waking state, eeg.mind_state,
/// as one bar, with the four waking scores under it on the same axis; the night and band-off stretches compressed to a
/// thin break) and one Sleep card on the night's own axis (the stages as one bar, heart rate, position). Built
/// once per load into EEGDayModel (5-min bins, merged runs: no chart has more than a few hundred marks); each chart
/// scrubs on its own, so a finger redraws one chart, not the page. public.app_eeg_range(p_from, p_to).
struct EEGSessionView: View {
    let from: String
    let to: String?      // nil: up to now (a recording still going)
    let title: String
    @EnvironmentObject var store: Store
    @State private var model: EEGDayModel?
    @State private var error: String?
    @State private var loaded = false
    @State private var source = "yasa"

    var body: some View {
        ZStack {
            Theme.page.ignoresSafeArea()
            ScrollView {
                LazyVStack(spacing: 14) {
                    if let error { Text(error).font(.footnote).foregroundStyle(.red) }
                    if !loaded {
                        ProgressView().padding(.top, 40)
                    } else if let m = model, !m.eps.isEmpty {
                        summaryCard(m)
                        if !m.lane.isEmpty || !m.scoreLines.allSatisfy({ $0.isEmpty }) { EEGStateLane(m: m) }
                        if m.sleepN >= 10 { sleepCard(m) }
                    } else {
                        Card(title: title) { Muted(text: "No headband data in this stretch of time.") }
                    }
                }
                .reportPage(pdf: nil)
            }
            .refreshable { await load() }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
    }

    private func load() async {
        do {
            let end = to ?? ISO8601DateFormatter().string(from: Date().addingTimeInterval(60))
            let d = try await API(creds: store.creds).rpc("app_eeg_range", json: ["p_from": from, "p_to": end])
            let o = (try JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
            error = o["error"] as? String
            model = EEGDayModel(o)
        } catch {
            self.error = APIError.describe(error)
        }
        loaded = true
    }

    private func summaryCard(_ m: EEGDayModel) -> some View {
        Card(title: m.headline) {
            ForEach(Array(m.sentences.enumerated()), id: \.offset) { _, s in
                Text(s).font(.system(size: 14)).foregroundStyle(Theme.text)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, 4)
            }
            if m.recordings.count > 1 {
                DisclosureGroup {
                    ForEach(Array(m.recordings.enumerated()), id: \.offset) { _, r in
                        Muted(text: EEGDayModel.clock(r.0) + "–" + EEGDayModel.clock(r.1) + " · "
                              + EEGView.minutes(r.1.timeIntervalSince(r.0) / 60))
                    }
                } label: {
                    Text("\(m.recordings.count) recordings").font(.system(size: 13)).foregroundStyle(Theme.muted)
                }
                .padding(.top, 2)
            }
        }
    }

    private func sleepCard(_ m: EEGDayModel) -> some View {
        let useYasa = m.hasYasa && source == "yasa"
        return Card(title: "Sleep", intro: useYasa ? "One bar of stages scored after the night (YASA); dashed lines = the end of each sleep cycle."
                                                   : "One bar of live stages (each 30 s while recording).") {
            if let s = m.nightLine { Muted(text: s).padding(.bottom, 4) }
            if m.hasYasa {
                PickerRow(label: "Stages", selection: $source, options: [("yasa", "Scored"), ("live", "Live")])
            }
            EEGStageBar(runs: useYasa ? m.hypYasa : m.hypLive, levels: useYasa ? m.levelsYasa : m.levelsLive,
                        cycles: useYasa ? m.cycles : [], lo: m.sleepLo, hi: m.sleepHi)
            if m.hr.count >= 10 {
                SubHeader(text: "Heart rate (headband, 5-min means)")
                EEGLineChart(pts: m.hr, lo: m.sleepLo, hi: m.sleepHi, color: .red, unit: "bpm")
            }
            if !m.pos.isEmpty {
                SubHeader(text: "Position")
                EEGPosChart(runs: m.pos, names: m.posNames, lo: m.sleepLo, hi: m.sleepHi)
            }
        }
    }
}

/// A time axis with the empty stretches squeezed out: each span of data keeps its real length, each gap between spans
/// becomes a fixed thin break, so a day with a few hours of data spread over 24 h isn't drawn as slivers.
struct EEGAxis {
    struct Seg {
        let s, e: Date
        let x0: Double
    }
    let segs: [Seg]
    let breaks: [Double]
    let width: Double

    init(_ spans: [(Date, Date)]) {
        let total = spans.reduce(0.0) { $0 + $1.1.timeIntervalSince($1.0) }
        let gap = max(total * 0.04, 60)
        var x = 0.0
        var segs: [Seg] = []
        var br: [Double] = []
        for (i, sp) in spans.enumerated() {
            segs.append(Seg(s: sp.0, e: sp.1, x0: x))
            x += sp.1.timeIntervalSince(sp.0)
            if i < spans.count - 1 {
                br.append(x + gap / 2)
                x += gap
            }
        }
        self.segs = segs
        self.breaks = br
        self.width = max(x, 1)
    }

    func x(_ d: Date) -> Double? {
        for g in segs where d >= g.s.addingTimeInterval(-1) && d <= g.e.addingTimeInterval(1) {
            return g.x0 + min(max(d.timeIntervalSince(g.s), 0), g.e.timeIntervalSince(g.s))
        }
        return nil
    }

    func date(_ x: Double) -> Date? {
        for g in segs where x >= g.x0 && x <= g.x0 + g.e.timeIntervalSince(g.s) {
            return g.s.addingTimeInterval(x - g.x0)
        }
        return nil
    }

    /// Up to ~5 ticks: each span's start, then whole hours inside long spans, kept at least a fifth of the width apart.
    var ticks: [Double] {
        var cand: [Double] = []
        let cal = Calendar.current
        for g in segs {
            cand.append(g.x0)
            var h = cal.nextDate(after: g.s, matching: DateComponents(minute: 0), matchingPolicy: .nextTime) ?? g.e
            while h < g.e {
                cand.append(g.x0 + h.timeIntervalSince(g.s))
                h = h.addingTimeInterval(3600)
            }
        }
        var out: [Double] = []
        for c in cand.sorted() where out.last.map({ c - $0 >= width / 5 }) ?? true { out.append(c) }
        return out
    }

    func label(_ x: Double) -> String { date(x).map { EEGDayModel.clock($0) } ?? "" }
}

/// Everything the day view draws, computed once per load (not in body).
struct EEGDayModel {
    struct Ep {
        let at: Date
        let dur: Double
        let stage: String?
        let yasa: String?
        let artifact: Bool
        let pos: String?
        let scores: [String: Double]
        var end: Date { at.addingTimeInterval(dur) }
    }
    struct Run: Identifiable {
        let id: Int
        let s, e: Date
        let label: String
    }
    struct XRun: Identifiable {
        let id: Int
        let x0, x1: Double
        let label: String
    }
    struct Ctx: Identifiable {
        let id: Int
        let s, e: Date
        let label: String
    }

    static let scoreNames: [(String, String)] = [("focus", "Focus"), ("relax", "Relaxation"), ("drowsy", "Drowsiness"),
                                                  ("workload", "Workload")]
    static let scoreColors: [String: Color] = ["Focus": .blue, "Relaxation": .green, "Drowsiness": .purple, "Workload": .orange]

    let eps: [Ep]
    var headline = ""
    var sentences: [String] = []
    var recordings: [(Date, Date)] = []
    var ctx: [Ctx] = []
    // lane
    var laneAxis = EEGAxis([])
    var lane: [XRun] = []
    var laneSummary = ""
    // waking scores: per score [(id, x, value, run)]
    var scoreAxis = EEGAxis([])
    var scoreLines: [[(Int, Double, Double, Int)]] = []
    var ctxX: [XRun] = []
    // sleep
    var sleepN = 0
    var sleepLo = Date(), sleepHi = Date()
    var hasYasa = false
    var hypYasa: [Run] = [], hypLive: [Run] = []
    var levelsYasa: [String] = [], levelsLive: [String] = []
    var cycles: [Date] = []
    var hr: [(Int, Date, Double)] = []
    var pos: [Run] = []
    var posNames: [String] = []
    var nightLine: String?

    static func clock(_ d: Date) -> String { d.formatted(date: .omitted, time: .shortened) }

    static func date(_ v: Any?) -> Date? { ModelSkillView.date(v as? String) }

    static func merge(_ lab: [(Date, Date, String)], join: TimeInterval = 180) -> [Run] {
        var out: [Run] = []
        for x in lab {
            if let last = out.last, last.label == x.2, x.0.timeIntervalSince(last.e) <= join {
                out[out.count - 1] = Run(id: last.id, s: last.s, e: x.1, label: last.label)
            } else {
                out.append(Run(id: out.count, s: x.0, e: x.1, label: x.2))
            }
        }
        return out
    }

    /// Spans of the given times: a gap over `gap` seconds starts a new one; spans under `minLen` are left out.
    static func spans(_ eps: [Ep], gap: TimeInterval = 1800, minLen: TimeInterval = 0) -> [(Date, Date)] {
        var out: [(Date, Date)] = []
        for e in eps {
            if let last = out.last, e.at.timeIntervalSince(last.1) <= gap {
                out[out.count - 1].1 = max(last.1, e.end)
            } else {
                out.append((e.at, e.end))
            }
        }
        return out.filter { $0.1.timeIntervalSince($0.0) >= minLen }
    }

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

    static func stageWord(_ y: String?) -> String {
        switch y {
        case "N3": return "deep sleep"
        case "R": return "REM"
        case "N1", "N2": return "light sleep"
        case "W": return "being awake"
        default: return "an unclear stage"
        }
    }

    /// 5-min medians of one score over clean epochs: [(bin start, median)].
    static func bins(_ eps: [Ep], key: String, width: TimeInterval = 300) -> [(Date, Double)] {
        var g: [Int: [Double]] = [:]
        for e in eps where !e.artifact {
            if let v = e.scores[key] { g[Int(e.at.timeIntervalSince1970 / width), default: []].append(v) }
        }
        return g.keys.sorted().map { k in
            let v = g[k]!.sorted()
            return (Date(timeIntervalSince1970: Double(k) * width + width / 2), v[v.count / 2])
        }
    }

    init(_ d: [String: Any]) {
        var eps: [Ep] = []
        for e in d["epochs"] as? [[String: Any]] ?? [] {
            guard let at = EEGDayModel.date(e["at"]) else { continue }
            var sc: [String: Double] = [:]
            for k in ["focus", "relax", "drowsy", "workload", "hr"] { if let v = EEGView.num(e[k]) { sc[k] = v } }
            eps.append(Ep(at: at, dur: EEGView.num(e["dur"]) ?? 30, stage: e["stage"] as? String, yasa: e["yasa"] as? String,
                          artifact: e["artifact"] as? Bool ?? true, pos: e["pos"] as? String, scores: sc))
        }
        self.eps = eps
        guard let first = eps.first, let last = eps.last else { return }
        // sleep windows (merged)
        var wins: [(Date, Date)] = []
        for w in (d["sleep"] as? [[String: Any]] ?? []).compactMap({ r -> (Date, Date)? in
            guard let s = EEGDayModel.date(r["s"]), let e = EEGDayModel.date(r["e"]) else { return nil }
            return (s, e)
        }).sorted(by: { $0.0 < $1.0 }) {
            if let l = wins.last, w.0 <= l.1 { wins[wins.count - 1].1 = max(l.1, w.1) } else { wins.append(w) }
        }
        let inSleep: (Date) -> Bool = { t in wins.contains { t >= $0.0 && t < $0.1 } }
        let awake = eps.filter { !inSleep($0.at) }
        let sleep = eps.filter { inSleep($0.at) }
        ctx = (d["context"] as? [[String: Any]] ?? []).enumerated().compactMap { (i, c) -> Ctx? in
            guard let s = EEGDayModel.date(c["s"]), let e = EEGDayModel.date(c["e"]) else { return nil }
            return Ctx(id: i, s: s, e: e, label: c["label"] as? String ?? "")
        }
        recordings = EEGDayModel.spans(eps)
        headline = first.at.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().hour().minute())
            + " – " + EEGDayModel.clock(last.end)

        // the State lane: the combined waking state (awake time only; sleep is the Sleep card's stage bar), on the
        // waking scores' own squeezed axis so the lane and the four score charts under it line up
        var lab: [(Date, Date, String)] = []
        for m in d["mind"] as? [[String: Any]] ?? [] {
            if let s = EEGDayModel.date(m["s"]), let e = EEGDayModel.date(m["e"]) { lab.append((s, e, m["state"] as? String ?? "No clean read")) }
        }
        let laneRuns = lab.sorted { $0.0 < $1.0 }.filter { r in !wins.contains { r.0 >= $0.0 && r.1 <= $0.1 } }
        scoreAxis = EEGAxis(EEGDayModel.spans(awake, gap: 1200, minLen: 300))
        laneAxis = scoreAxis
        var laneX: [XRun] = []
        for r in laneRuns {
            for g in laneAxis.segs {
                let s = max(r.0, g.s), e = min(r.1, g.e)
                guard e > s else { continue }
                laneX.append(XRun(id: laneX.count, x0: g.x0 + s.timeIntervalSince(g.s), x1: g.x0 + e.timeIntervalSince(g.s), label: r.2))
            }
        }
        lane = laneX
        var tot: [String: Double] = [:]
        for r in laneRuns { tot[r.2, default: 0] += r.1.timeIntervalSince(r.0) / 60 }
        let top = tot.sorted { $0.value > $1.value }.prefix(2)
        laneSummary = top.isEmpty ? "No clean waking stretch long enough to read a state."
            : "Mostly " + top.map { kv -> String in
                let longest = laneRuns.filter { $0.2 == kv.key }.max { $0.1.timeIntervalSince($0.0) < $1.1.timeIntervalSince($1.0) }
                var t = "\(kv.key) \(EEGView.minutes(kv.value))"
                if let l = longest {
                    let mid = l.0.addingTimeInterval(l.1.timeIntervalSince(l.0) / 2)
                    t += " (longest \(EEGDayModel.clock(l.0))–\(EEGDayModel.clock(l.1))"
                        + (ctx.first { $0.s <= mid && $0.e > mid }.map { ", during \($0.label)" } ?? "") + ")"
                }
                return t
            }.joined(separator: "; then ") + "."

        // waking scores: 5-min medians on the awake time's own squeezed axis
        var lines: [[(Int, Double, Double, Int)]] = []
        for (k, _) in EEGDayModel.scoreNames {
            var pts: [(Int, Double, Double, Int)] = []
            var run = 0
            var prev: Date?
            for b in EEGDayModel.bins(awake, key: k) {
                guard let x = scoreAxis.x(b.0) else { continue }
                if let p = prev, b.0.timeIntervalSince(p) > 600 { run += 1 }
                prev = b.0
                pts.append((pts.count, x, b.1, run))
            }
            lines.append(pts)
        }
        scoreLines = lines
        ctxX = ctx.enumerated().compactMap { (i, c) -> XRun? in
            let xs = scoreAxis.segs.compactMap { g -> (Double, Double)? in
                let s = max(c.s, g.s), e = min(c.e, g.e)
                guard e > s else { return nil }
                return (g.x0 + s.timeIntervalSince(g.s), g.x0 + e.timeIntervalSince(g.s))
            }
            guard let a = xs.first, let b = xs.last else { return nil }
            return XRun(id: i, x0: a.0, x1: b.1, label: c.label)
        }

        // sleep
        sleepN = sleep.count
        if let s0 = sleep.first, let s1 = sleep.last {
            sleepLo = s0.at
            sleepHi = s1.end
            hasYasa = sleep.contains { $0.yasa != nil }
            hypYasa = EEGDayModel.merge(sleep.map { ($0.at, $0.end, EEGDayModel.level(yasa: $0.yasa) ?? EEGDayModel.level(live: $0.stage)) })
            hypLive = EEGDayModel.merge(sleep.map { ($0.at, $0.end, EEGDayModel.level(live: $0.stage)) })
            levelsYasa = ["Wake", "REM", "Light", "Deep"] + (hypYasa.contains { $0.label == "Noisy" } ? ["Noisy"] : [])
            levelsLive = ["Wake", "REM", "Light", "Deep"] + (hypLive.contains { $0.label == "Noisy" } ? ["Noisy"] : [])
            var rem: [(Date, Date, Double)] = []
            for e in sleep where e.yasa == "R" {
                if let l = rem.last, e.at.timeIntervalSince(l.1) < 900 { rem[rem.count - 1] = (l.0, e.end, l.2 + e.dur) }
                else { rem.append((e.at, e.end, e.dur)) }
            }
            let remP = rem.filter { $0.2 >= 300 }
            cycles = remP.map { $0.1 }
            var hb: [Int: [Double]] = [:]
            for e in sleep { if let v = e.scores["hr"] { hb[Int(e.at.timeIntervalSince1970 / 300), default: []].append(v) } }
            hr = hb.keys.sorted().enumerated().map { i, k in
                (i, Date(timeIntervalSince1970: Double(k) * 300 + 150), hb[k]!.reduce(0, +) / Double(hb[k]!.count))
            }
            pos = EEGDayModel.merge(sleep.compactMap { e in e.pos.map { (e.at, e.end, $0.capitalized) } }, join: 300)
            posNames = ["Back", "Left", "Right", "Front", "Upright"].filter { p in pos.contains { $0.label == p } }
            if let n = d["night_summary"] as? [String: Any] {
                nightLine = "Asleep \(EEGView.minutes(EEGView.num(n["asleep_min"])))"
                    + " · deep \(EEGView.minutes(EEGView.num(n["n3_min"])))"
                    + " · REM \(EEGView.minutes(EEGView.num(n["rem_min"])))"
                    + " · awake \(EEGView.minutes(EEGView.num(n["wake_min"])))"
                    + (EEGView.num(n["arousal_index"]).map { String(format: " · %.1f arousals / h", $0) } ?? "")
            }
            // night sentences
            let yasa = sleep.filter { $0.yasa != nil }
            let onset = yasa.indices.first { i in
                i + 2 < yasa.count && (i...(i + 2)).allSatisfy { ["N1", "N2", "N3", "R"].contains(yasa[$0].yasa ?? "") }
            }
            if let i = onset {
                sentences.append("Fell asleep \(EEGDayModel.clock(yasa[i].at)), \(Int((yasa[i].at.timeIntervalSince(s0.at) / 60).rounded())) min after the headband's night began.")
            } else if yasa.isEmpty {
                sentences.append("The night isn't scored yet: the sleep stages are the live ones.")
            }
            if !yasa.isEmpty {
                sentences.append(remP.isEmpty ? "No full sleep cycle (no REM period of 5+ min)."
                                 : "\(remP.count) sleep cycle\(remP.count == 1 ? "" : "s") (each ends with a REM period).")
            }
            let deep = yasa.filter { $0.yasa == "N3" }
            if let i = onset, let yl = yasa.last, !deep.isEmpty {
                let third = yasa[i].at.addingTimeInterval(yl.end.timeIntervalSince(yasa[i].at) / 3)
                let early = deep.filter { $0.at < third }.reduce(0.0) { $0 + $1.dur }
                let all = deep.reduce(0.0) { $0 + $1.dur }
                var s = "Deep sleep \(EEGView.minutes(all / 60)), \(Int((early / all * 100).rounded()))% of it in the first third of the night"
                    + (early / all >= 0.5 ? " (the usual pattern)" : "")
                let night = d["night_summary"] as? [String: Any]
                let usual = d["usual"] as? [String: Any]
                let n = EEGView.int(usual?["n"])
                if let di = EEGView.num(night?["deep_intensity"]), let ui = EEGView.num(usual?["deep_intensity"]), n >= 3 {
                    let dd = di - ui   // log10 slow-wave power: 0.1 = about a quarter
                    s += dd > 0.1 ? "; stronger than your usual (\(n) nights)" : dd < -0.1 ? "; weaker than your usual (\(n) nights)"
                        : "; as strong as your usual (\(n) nights)"
                }
                sentences.append(s + ".")
            }
            if let w = (d["wakes"] as? [[String: Any]] ?? []).last, let at = EEGDayModel.date(w["at"]) {
                sentences.append("Woke \(EEGDayModel.clock(at)) from \(EEGDayModel.stageWord(w["from"] as? String)).")
            }
        }
        // awake sentences first: most focused / drowsiest 10-min stretch and what was on
        var awakeS: [String] = []
        for (key, word) in [("focus", "Most focused"), ("drowsy", "Drowsiest")] {
            let b = EEGDayModel.bins(awake, key: key, width: 600)
            if let best = b.max(by: { $0.1 < $1.1 }), key == "focus" || best.1 >= 60 {
                let s = best.0.addingTimeInterval(-300), e = best.0.addingTimeInterval(300)
                awakeS.append("\(word) \(EEGDayModel.clock(s))–\(EEGDayModel.clock(e)) (\(key == "focus" ? "focus" : "drowsiness") \(Int(best.1.rounded())))"
                              + (ctx.first { $0.s <= best.0 && $0.e > best.0 }.map { ", during \($0.label)" } ?? "") + ".")
            }
        }
        sentences = awakeS + sentences
        // signal, one line
        let clean = Double(eps.filter { !$0.artifact }.count) / Double(eps.count)
        let drops: [Double] = (d["drops"] as? [[String: Any]] ?? []).compactMap { EEGView.num($0["min"]) }
        let worn = eps.reduce(0.0) { $0 + $1.dur } / 60
        sentences.append("Signal clean \(Int((clean * 100).rounded()))% of \(EEGView.minutes(worn)) worn"
                         + (drops.isEmpty ? "; no drops." : "; \(drops.count) short drop\(drops.count == 1 ? "" : "s") (\(EEGView.minutes(drops.reduce(0, +))))."))
    }
}

/// The State card: one bar for the awake time, one block per stretch the combined waking state held (eeg.mind_state),
/// the gray track where no clean read, the night and band-off stretches as thin dashed breaks; under it the four
/// waking scores on the same axis and what was on. Each chart its own scrub.
struct EEGStateLane: View {
    let m: EEGDayModel
    @State private var sel: Double?

    static let order = ["Engaged", "Strained", "Relaxed", "Neutral", "Tired"]
    static func color(_ s: String) -> Color {
        switch s {
        case "Engaged": return .blue
        case "Strained": return .orange
        case "Relaxed": return .green
        case "Neutral": return .brown   // a real state (middle energy and tension); gray only ever means no clean read
        case "Tired": return .purple
        default: return Color.gray.opacity(0.2)
        }
    }

    var body: some View {
        let ax = m.laneAxis
        let present: [String] = EEGStateLane.order.filter { s in m.lane.contains { $0.label == s } }
        let hit = sel.flatMap { x in m.lane.first { x >= $0.x0 && x < $0.x1 } }
        Card(title: "State",
             intro: "Awake time only (sleep is in the Sleep card). The bar is built from the four scores under it: energy (focus and workload over drowsiness) and tension (workload over relaxation), each against your own thirds, shown once a state holds 5 min. Gray = no clean read; dashed = the night or headband off. Scores are your own percentiles (0-100) against all your waking EEG, 5-min medians.") {
            Text(m.laneSummary).font(.system(size: 14)).foregroundStyle(Theme.text)
                .fixedSize(horizontal: false, vertical: true).padding(.bottom, 6)
            Chart {
                ForEach(Array(ax.segs.enumerated()), id: \.offset) { _, g in
                    RectangleMark(xStart: .value("Start", g.x0), xEnd: .value("End", g.x0 + g.e.timeIntervalSince(g.s)),
                                  y: .value("", "State"))
                        .foregroundStyle(Color.gray.opacity(0.12))
                }
                ForEach(m.lane) { r in
                    RectangleMark(xStart: .value("Start", r.x0), xEnd: .value("End", r.x1), y: .value("", "State"))
                        .foregroundStyle(EEGStateLane.color(r.label))
                        .annotation(position: .overlay) {
                            if (r.x1 - r.x0) / ax.width >= 0.14 {
                                Text(r.label).font(.system(size: 10, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
                            }
                        }
                }
                ForEach(Array(ax.breaks.enumerated()), id: \.offset) { _, b in
                    RuleMark(x: .value("Off", b))
                        .foregroundStyle(Theme.muted.opacity(0.7))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [2, 2]))
                }
                if let h = hit, let x = sel {
                    ScrubRule(x: x, title: ax.label(x),
                              lines: [ScrubLine(name: "", value: h.label, color: EEGStateLane.color(h.label))])
                }
            }
            .chartXScale(domain: 0...ax.width)
            // a blank trailing label as wide as the score charts' "100" keeps the bar's plot over theirs
            .chartYAxis { AxisMarks { _ in AxisValueLabel { Text("100").foregroundStyle(.clear) } } }
            .chartXAxis { AxisMarks(values: ax.ticks) { _ in AxisGridLine() } }
            .chartXSelection(value: $sel)
            .sensoryFeedback(.selection, trigger: hit?.id)
            .frame(height: 44)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6, alignment: .leading), count: 3),
                      alignment: .leading, spacing: 4) {
                ForEach(present, id: \.self) { st in
                    let mins = m.lane.filter { $0.label == st }.reduce(0.0) { $0 + ($1.x1 - $1.x0) / 60 }
                    HStack(spacing: 3) {
                        RoundedRectangle(cornerRadius: 2).fill(EEGStateLane.color(st)).frame(width: 9, height: 9)
                        Text("\(st) \(Int(mins.rounded()))m").font(.system(size: 11)).foregroundStyle(Theme.muted).lineLimit(1)
                    }
                }
            }
            .padding(.top, 4)
            ForEach(Array(EEGDayModel.scoreNames.enumerated()), id: \.offset) { i, n in
                if !m.scoreLines[i].isEmpty {
                    SubHeader(text: n.1)
                    EEGScoreChart(name: n.1, color: EEGDayModel.scoreColors[n.1] ?? .blue, pts: m.scoreLines[i],
                                  ctx: m.ctxX, axis: m.scoreAxis, showLabels: i == EEGDayModel.scoreNames.count - 1)
                }
            }
            ForEach(m.ctx) { c in
                HStack(spacing: 6) {
                    RoundedRectangle(cornerRadius: 2).fill(Color.gray.opacity(0.35)).frame(width: 10, height: 10)
                    Text(c.label).font(.system(size: 13)).foregroundStyle(Theme.text).lineLimit(1).truncationMode(.tail)
                    Spacer(minLength: 4)
                    Text(EEGDayModel.clock(c.s) + "–" + EEGDayModel.clock(c.e))
                        .font(.system(size: 12)).monospacedDigit().foregroundStyle(Theme.muted)
                }
                .padding(.top, 3)
            }
        }
    }
}

/// One waking score across the day's awake time (5-min medians, squeezed axis), what was on shaded; its own scrub.
struct EEGScoreChart: View {
    let name: String
    let color: Color
    let pts: [(Int, Double, Double, Int)]   // (id, x, value, run)
    let ctx: [EEGDayModel.XRun]
    let axis: EEGAxis
    let showLabels: Bool
    @State private var sel: Double?

    var body: some View {
        let hit = Scrub.nearestX(pts, at: sel, by: { $0.1 })
        Chart {
            ForEach(ctx) { c in
                RectangleMark(xStart: .value("Start", c.x0), xEnd: .value("End", c.x1))
                    .foregroundStyle(Color.gray.opacity(0.12))
            }
            ForEach(pts, id: \.0) { p in
                AreaMark(x: .value("Time", p.1), y: .value(name, p.2), series: .value("Run", p.3), stacking: .unstacked)
                    .foregroundStyle(color.opacity(0.25))
            }
            ForEach(pts, id: \.0) { p in
                LineMark(x: .value("Time", p.1), y: .value(name, p.2), series: .value("Run", p.3))
                    .foregroundStyle(color).lineStyle(StrokeStyle(lineWidth: 1.8))
            }
            ForEach(Array(axis.breaks.enumerated()), id: \.offset) { _, b in
                RuleMark(x: .value("Break", b))
                    .foregroundStyle(Theme.muted.opacity(0.6))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [2, 2]))
            }
            if let h = hit {
                ScrubRule(x: h.1, title: axis.label(h.1),
                          lines: [ScrubLine(name: name, value: String(format: "%.0f", h.2), color: color)])
            }
        }
        .chartXScale(domain: 0...axis.width)
        .chartYScale(domain: 0...100)
        .chartYAxis { AxisMarks(values: [0, 50, 100]) { _ in
            AxisGridLine()
            AxisValueLabel()
        } }
        .chartXAxis { AxisMarks(values: axis.ticks) { v in
            AxisGridLine()
            AxisValueLabel { if showLabels, let x = v.as(Double.self) { Text(axis.label(x)) } }
        } }
        .chartXSelection(value: $sel)
        .sensoryFeedback(.selection, trigger: hit?.0)
        .frame(height: 72)
    }
}

/// The night's stages as one bar (Wake / REM / Light / Deep by color), the sleep cycles' ends dashed, minutes per
/// stage under it; own scrub.
struct EEGStageBar: View {
    let runs: [EEGDayModel.Run]
    let levels: [String]
    let cycles: [Date]
    let lo, hi: Date
    @State private var sel: Date?

    static func color(_ l: String) -> Color {
        switch l {
        case "Wake": return .yellow
        case "REM": return .teal
        case "Light": return .cyan
        case "Deep": return .indigo
        default: return Color.gray.opacity(0.45)
        }
    }

    var body: some View {
        let hit = sel.flatMap { t in runs.first { t >= $0.s && t < $0.e } }
        let present = levels.filter { l in runs.contains { $0.label == l } }
        Chart {
            ForEach(runs) { r in
                RectangleMark(xStart: .value("Start", r.s), xEnd: .value("End", r.e), y: .value("", "Stage"))
                    .foregroundStyle(EEGStageBar.color(r.label))
            }
            ForEach(Array(cycles.enumerated()), id: \.offset) { _, c in
                RuleMark(x: .value("Cycle", c))
                    .foregroundStyle(Theme.muted.opacity(0.8))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
            }
            if let h = hit, let t = sel {
                ScrubRule(x: t, title: EEGDayModel.clock(t),
                          lines: [ScrubLine(name: "", value: h.label, color: EEGStageBar.color(h.label))])
            }
        }
        .chartXScale(domain: lo...hi)
        .chartYAxis(.hidden)
        .chartXAxis { AxisMarks(values: .automatic(desiredCount: 5)) { _ in
            AxisGridLine()
            AxisValueLabel(format: .dateTime.hour().minute())
        } }
        .chartXSelection(value: $sel)
        .sensoryFeedback(.selection, trigger: hit?.id)
        .frame(height: 72)
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6, alignment: .leading), count: 3),
                  alignment: .leading, spacing: 4) {
            ForEach(present, id: \.self) { l in
                let mins = runs.filter { $0.label == l }.reduce(0.0) { $0 + $1.e.timeIntervalSince($1.s) / 60 }
                HStack(spacing: 3) {
                    RoundedRectangle(cornerRadius: 2).fill(EEGStageBar.color(l)).frame(width: 9, height: 9)
                    Text("\(l) \(EEGView.minutes(mins))").font(.system(size: 11)).foregroundStyle(Theme.muted).lineLimit(1)
                }
            }
        }
        .padding(.top, 4)
    }
}

/// A line over the sleep window (heart rate, 5-min means); own scrub.
struct EEGLineChart: View {
    let pts: [(Int, Date, Double)]
    let lo, hi: Date
    let color: Color
    let unit: String
    @State private var sel: Date?

    var body: some View {
        let hit = Scrub.nearest(pts, at: sel, by: { $0.1 })
        Chart {
            ForEach(pts, id: \.0) { p in
                LineMark(x: .value("Time", p.1), y: .value(unit, p.2)).foregroundStyle(color)
            }
            if let h = hit {
                ScrubRule(x: h.1, title: EEGDayModel.clock(h.1),
                          lines: [ScrubLine(name: "", value: String(format: "%.0f ", h.2) + unit, color: color)])
            }
        }
        .chartXScale(domain: lo...hi)
        .chartYScale(domain: .automatic(includesZero: false))
        .chartXAxis { AxisMarks(values: .automatic(desiredCount: 5)) { _ in AxisGridLine() } }
        .chartXSelection(value: $sel)
        .frame(height: 80)
    }
}

/// Sleep position as runs (only positions with time); own scrub.
struct EEGPosChart: View {
    let runs: [EEGDayModel.Run]
    let names: [String]
    let lo, hi: Date
    @State private var sel: Date?

    static let colors: [String: Color] = ["Back": .indigo, "Left": .teal, "Right": .orange, "Front": .pink, "Upright": .gray]

    var body: some View {
        let hit = sel.flatMap { t in runs.first { t >= $0.s && t < $0.e } }
        Chart {
            ForEach(runs) { p in
                RectangleMark(xStart: .value("Start", p.s), xEnd: .value("End", p.e), y: .value("Position", p.label))
                    .foregroundStyle(EEGPosChart.colors[p.label] ?? Color.gray)
            }
            if let h = hit, let t = sel {
                ScrubRule(x: t, title: EEGDayModel.clock(t),
                          lines: [ScrubLine(name: "", value: h.label, color: EEGPosChart.colors[h.label] ?? .gray)])
            }
        }
        .chartXScale(domain: lo...hi)
        .chartYScale(domain: names)
        .chartXAxis { AxisMarks(values: .automatic(desiredCount: 5)) { _ in
            AxisGridLine()
            AxisValueLabel(format: .dateTime.hour().minute())
        } }
        .chartXSelection(value: $sel)
        .frame(height: CGFloat(30 + 22 * names.count))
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
            NavigationLink(value: EntityRoute.eeg) {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(streaming ? "Connected now: live signal and sensor contact" : "Live signal, sensor contact, recordings by day")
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
