import SwiftUI
import Charts
import AVFoundation
import UIKit
import QuartzCore

/// The weekly behavior task with EEG (a step of Tasks > Longevity checkup; analysis/eeg_tasks.py has the designs):
///   Arrows        tap the side the middle arrow points to; red arrows: don't tap. Adaptive deadline (~12 % errors).
///                 225 trials + 12 practice, ~6 min
///   Stop and win  tap the arrow's side fast; when it turns red, don't tap. SSD staircase, WIN / LOSE after every
///                 trial. 200 trials + 10 practice, ~6 min
/// One a week, in turn (the database picks the next one). BehaviorTaskCard (EEG screen, the Longevity step) starts it;
/// BehaviorTaskRunView runs it full screen: spoken instructions, a ~20 s practice, the task. The stimuli are drawn at
/// display-link frames (onset = the frame's target timestamp) and taps are touch-downs (UITouch.timestamp), both on the
/// phone's monotonic clock, converted to the database clock at the end (DBClock). The PC's receiver records the EEG
/// and scores the ERPs once the trials are in. BehaviorTrendsView: per measure, every session, the pooled value, the
/// trend net of practice, and the effects of medication level, sleep, caffeine and habit days with the cross-game check.
/// RPCs: app_eeg_task_start / _status / _submit / _cancel, app_eeg_tasks, app_eeg_clock.

// MARK: - design

struct TaskTrialSpec {
    var block: String      // p practice | m main
    var kind: String       // con | inc | nogo | go | stop
    var side: String       // L | R
    var fixMs: Double
}

enum TaskDesign {
    static let version = 1

    static func title(_ kind: String) -> String {
        switch kind {
        case "stopwin": return "Stop and win"
        case "gatekeeper": return "Gatekeeper"
        case "freeze": return "Freeze"
        default: return "Arrows"
        }
    }

    static func specs(kind: String, seed: Int) -> [TaskTrialSpec] {
        var rng = SeededRNG(seed: UInt64(truncatingIfNeeded: seed))
        return kind == "stopwin" ? stopwin(&rng) : arrows(&rng)
    }

    private static func arrows(_ rng: inout SeededRNG) -> [TaskTrialSpec] {
        var out: [TaskTrialSpec] = []
        let practice = ["con", "inc", "con", "nogo", "inc", "con", "inc", "nogo", "con", "inc", "con", "inc"]
        for k in practice {
            out.append(TaskTrialSpec(block: "p", kind: k, side: rng.coin() ? "L" : "R", fixMs: rng.uniform(300, 500)))
        }
        let rare = TaskMath.sequence(rare: 45, common: 180, clear: 3, maxRun: 2, rng: &rng)
        var cong = [Bool](repeating: true, count: 90) + [Bool](repeating: false, count: 90)
        cong.shuffle(using: &rng)
        var j = 0
        for r in rare {
            var k = "nogo"
            if !r {
                k = cong[j] ? "con" : "inc"
                j += 1
            }
            out.append(TaskTrialSpec(block: "m", kind: k, side: rng.coin() ? "L" : "R", fixMs: rng.uniform(300, 500)))
        }
        return out
    }

    private static func stopwin(_ rng: inout SeededRNG) -> [TaskTrialSpec] {
        var out: [TaskTrialSpec] = []
        let practice = ["go", "go", "go", "stop", "go", "go", "stop", "go", "stop", "go"]
        for k in practice {
            out.append(TaskTrialSpec(block: "p", kind: k, side: rng.coin() ? "L" : "R", fixMs: rng.uniform(250, 450)))
        }
        let rare = TaskMath.sequence(rare: 50, common: 150, clear: 3, maxRun: 2, rng: &rng)
        for r in rare {
            out.append(TaskTrialSpec(block: "m", kind: r ? "stop" : "go", side: rng.coin() ? "L" : "R", fixMs: rng.uniform(250, 450)))
        }
        return out
    }

    /// the 5-arrow string: the middle one points to `side`; incongruent flankers point the other way
    static func arrowText(_ s: TaskTrialSpec) -> String {
        let mid = s.side == "L" ? "<" : ">"
        let other = s.side == "L" ? ">" : "<"
        let flank = s.kind == "inc" ? other : mid
        return flank + flank + mid + flank + flank
    }

    static func design(_ kind: String) -> [String: Any] {
        if kind == "stopwin" {
            return ["version": version, "kind": kind, "n_go": 150, "n_stop": 50, "practice": 10, "fix_ms": [250, 450],
                    "window_ms": 1000, "delay_ms": 250, "fb_ms": 500, "iti_ms": 200, "ssd0": 250, "ssd_step": 50,
                    "ssd_range": [50, 900], "speed_pct": 70, "speed_window": 20, "speed0": 600]
        }
        return ["version": version, "kind": kind, "n_con": 90, "n_inc": 90, "n_nogo": 45, "practice": 12,
                "fix_ms": [300, 500], "stim_ms": 200, "window_ms": 1000, "post_ms": 600, "late_fb_ms": 400,
                "deadline0": 550, "deadline_step": 15, "deadline_range": [300, 900], "err_band": [0.10, 0.15], "err_window": 20]
    }
}

// MARK: - one trial as logged (media times; converted to the database clock when sent)

struct TaskTrialLog {
    var i: Int
    var spec: TaskTrialSpec
    var onset: CFTimeInterval = 0
    var onsetLate = false            // the onset frame was presented late (a missed frame)
    var resp: String?
    var respAt: CFTimeInterval?
    var ok = false
    var deadline: Double?
    var late = false
    var ssd: Double?
    var stopAt: CFTimeInterval?
    var fbAt: CFTimeInterval?
    var win: Bool?
    var coins: Int?                  // the games' coins for this item

    var rtMs: Double? { respAt.map { ($0 - onset) * 1000 } }

    func json(_ clock: DBClock) -> [String: Any] {
        var j: [String: Any] = ["i": i, "b": spec.block, "k": spec.kind, "d": spec.side, "t": clock.epoch(onset), "ok": ok]
        if onsetLate { j["fl"] = true }
        if let resp { j["r"] = resp }
        if let respAt { j["ra"] = clock.epoch(respAt) }
        if let rt = rtMs { j["rt"] = (rt * 10).rounded() / 10 }
        if let deadline { j["dl"] = deadline; j["late"] = late }
        if let ssd { j["ssd"] = ssd }
        if let stopAt { j["so"] = clock.epoch(stopAt) }
        if let fbAt { j["fb"] = clock.epoch(fbAt) }
        if let win { j["win"] = win }
        if let coins { j["c"] = coins }
        return j
    }
}

// MARK: - the engine: a UIKit view driven by a display link

final class TaskCanvasView: UIView {
    let stim = UILabel()
    let note = UILabel()
    let divider = UIView()
    weak var engine: TaskEngine?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        isMultipleTouchEnabled = true
        stim.textAlignment = .center
        stim.textColor = .white
        stim.font = UIFont.monospacedSystemFont(ofSize: 58, weight: .bold)
        stim.adjustsFontSizeToFitWidth = true
        note.textAlignment = .center
        note.textColor = .white
        note.font = UIFont.systemFont(ofSize: 30, weight: .bold)
        divider.backgroundColor = UIColor.white.withAlphaComponent(0.08)
        addSubview(divider)
        addSubview(stim)
        addSubview(note)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = bounds.width
        let h = bounds.height
        stim.frame = CGRect(x: 12, y: h / 2 - 50, width: w - 24, height: 100)
        note.frame = CGRect(x: 12, y: h / 2 + 60, width: w - 24, height: 50)
        divider.frame = CGRect(x: w / 2 - 0.5, y: 0, width: 1, height: h)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let t = touches.first else { return }
        let side = t.location(in: self).x < bounds.midX ? "L" : "R"
        engine?.tap(side: side, at: t.timestamp)
    }
}

final class TaskEngine: NSObject {
    enum Step { case idle, fix, stim, post, delay, feedback, iti, done }

    let kind: String
    let specs: [TaskTrialSpec]
    let practice: Bool
    weak var view: TaskCanvasView?
    var onFinish: (([TaskTrialLog], Int) -> Void)?
    var onProgress: ((Int, Int) -> Void)?

    private var link: CADisplayLink?
    private var index = -1
    private var step: Step = .idle
    private var due: CFTimeInterval = 0
    private var windowEnd: CFTimeInterval = 0
    private var stimOff: CFTimeInterval = 0
    private var stopDue: CFTimeInterval = 0
    private var cur: TaskTrialLog?
    private var pendingOnset = false
    private var frame: CFTimeInterval = 1.0 / 60
    private(set) var logs: [TaskTrialLog] = []
    private(set) var frameMisses = 0
    // adaptive state (carried from the practice into the main block)
    var deadline = 550.0
    var ssd = 250.0
    var speedTarget = 600.0
    private var recentErr: [Int] = []
    private var recentRT: [Double] = []

    init(kind: String, specs: [TaskTrialSpec], practice: Bool) {
        self.kind = kind
        self.specs = specs
        self.practice = practice
        super.init()
    }

    func start(view v: TaskCanvasView) {
        view = v
        v.engine = self
        v.stim.text = ""
        v.note.text = ""
        let l = CADisplayLink(target: self, selector: #selector(tick(_:)))
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        l.add(to: .main, forMode: .common)
        link = l
        due = CACurrentMediaTime() + 0.5
        step = .iti
    }

    private var finished = false

    /// stops the display link and reports the trials so far (once): the end of the block, the Stop button, or the
    /// view going away
    func stop() {
        link?.invalidate()
        link = nil
        step = .done
        if finished { return }
        finished = true
        onFinish?(logs, frameMisses)
    }

    /// true when the frame being prepared is the one nearest to time t
    private func reached(_ t: CFTimeInterval, _ target: CFTimeInterval) -> Bool { target + frame * 0.5 >= t }

    @objc private func tick(_ l: CADisplayLink) {
        frame = max(l.targetTimestamp - l.timestamp, 1.0 / 240)
        let target = l.targetTimestamp
        if pendingOnset {
            // the frame we drew the stimulus into should have been shown at the onset; a later timestamp = missed frame
            pendingOnset = false
            if let c = cur, l.timestamp > c.onset + frame * 0.5 {
                cur?.onset = l.timestamp
                cur?.onsetLate = true
                frameMisses += 1
            }
        }
        switch step {
        case .idle, .done:
            return
        case .fix:
            if reached(due, target) { showStimulus(target) }
        case .stim:
            stimTick(target)
        case .post:
            if reached(due, target) { afterPost(target) }
        case .delay:
            if reached(due, target) { showOutcome(target) }
        case .feedback:
            if reached(due, target) {
                view?.note.text = ""
                if kind == "stopwin" {
                    step = .iti
                    due = target + 0.2
                } else {
                    nextTrial(target)
                }
            }
        case .iti:
            if reached(due, target) { nextTrial(target) }
        }
    }

    private func nextTrial(_ target: CFTimeInterval) {
        if let c = cur { logs.append(c) }
        cur = nil
        index += 1
        onProgress?(index, specs.count)
        if index >= specs.count {
            view?.stim.text = ""
            view?.note.text = ""
            stop()
            return
        }
        let s = specs[index]
        cur = TaskTrialLog(i: index, spec: s)
        view?.stim.textColor = .white
        view?.stim.text = "+"
        step = .fix
        due = target + s.fixMs / 1000
    }

    private func showStimulus(_ target: CFTimeInterval) {
        guard let s = cur?.spec, let v = view else { return }
        if kind == "stopwin" {
            v.stim.text = s.side == "L" ? "\u{2190}" : "\u{2192}"
            v.stim.textColor = .white
            if s.kind == "stop" {
                cur?.ssd = ssd
                stopDue = target + ssd / 1000
            }
        } else {
            v.stim.text = TaskDesign.arrowText(s)
            v.stim.textColor = s.kind == "nogo" ? UIColor.systemRed : .white
            cur?.deadline = deadline
            stimOff = target + 0.2
        }
        cur?.onset = target
        pendingOnset = true
        windowEnd = target + 1.0
        step = .stim
    }

    private func stimTick(_ target: CFTimeInterval) {
        guard let c = cur else { return }
        if kind == "arrows", c.resp == nil, reached(stimOff, target), view?.stim.text != "" {
            view?.stim.text = ""
        }
        if kind == "stopwin", c.spec.kind == "stop", c.stopAt == nil, c.resp == nil, reached(stopDue, target) {
            view?.stim.textColor = UIColor.systemRed
            cur?.stopAt = target
        }
        if c.resp == nil && reached(windowEnd, target) {
            endResponse(at: windowEnd, target: target)
        }
    }

    func tap(side: String, at t: CFTimeInterval) {
        guard step == .stim, var c = cur, c.resp == nil, t >= c.onset else { return }
        c.resp = side
        c.respAt = t
        cur = c
        endResponse(at: t, target: t)
    }

    private func endResponse(at t: CFTimeInterval, target: CFTimeInterval) {
        guard var c = cur else { return }
        let s = c.spec
        if s.kind == "nogo" || s.kind == "stop" {
            c.ok = c.resp == nil
        } else {
            c.ok = c.resp == s.side
        }
        if kind == "arrows" {
            if let rt = c.rtMs, let dl = c.deadline { c.late = rt > dl }
            view?.stim.text = ""
            step = .post
            due = t + 0.6
        } else {
            view?.stim.text = ""
            step = .delay
            due = t + 0.25
        }
        cur = c
        adapt(c)
    }

    private func adapt(_ c: TaskTrialLog) {
        let s = c.spec
        if kind == "arrows" {
            guard s.kind != "nogo" else { return }
            recentErr.append(c.resp != nil && !c.ok ? 1 : 0)
            if recentErr.count > 20 { recentErr.removeFirst() }
            if recentErr.count >= 10 {
                let e = Double(recentErr.reduce(0, +)) / Double(recentErr.count)
                if e < 0.10 { deadline = max(300, deadline - 15) }
                if e > 0.15 { deadline = min(900, deadline + 15) }
            }
        } else if s.kind == "stop" {
            ssd = c.ok ? min(900, ssd + 50) : max(50, ssd - 50)
        }
    }

    /// Arrows after the 600 ms blank: "Faster!" when late (and the practice's feedback), else the next trial
    private func afterPost(_ target: CFTimeInterval) {
        guard let c = cur else { return }
        var text = ""
        if practice {
            if c.spec.kind == "nogo" {
                text = c.ok ? "Right: no tap on red" : "Red: don't tap"
            } else if c.resp == nil {
                text = "Too slow"
            } else {
                text = c.ok ? (c.late ? "Correct, faster!" : "Correct") : "Wrong side"
            }
        } else if c.late {
            text = "Faster!"
        }
        if text.isEmpty {
            nextTrial(target)
        } else {
            view?.note.textColor = .white
            view?.note.text = text
            step = .feedback
            due = target + (practice ? 0.7 : 0.4)
        }
    }

    /// Stop and win: WIN / LOSE after the 250 ms delay
    private func showOutcome(_ target: CFTimeInterval) {
        guard var c = cur else { return }
        var win = c.ok
        if c.spec.kind == "go" {
            win = c.ok && (c.rtMs ?? 9999) <= speedTarget
            if c.ok, let rt = c.rtMs {
                recentRT.append(rt)
                if recentRT.count > 20 { recentRT.removeFirst() }
                if recentRT.count >= 5, let p = TaskMath.percentile(recentRT, 0.7) { speedTarget = p }
            }
        }
        c.win = win
        c.fbAt = target
        cur = c
        view?.note.text = win ? "WIN +10" : "LOSE"
        view?.note.textColor = win ? UIColor.systemGreen : UIColor.systemRed
        step = .feedback
        due = target + 0.5
    }
}

struct TaskCanvas: UIViewRepresentable {
    let engine: TaskEngine

    func makeUIView(context: Context) -> TaskCanvasView {
        let v = TaskCanvasView(frame: .zero)
        engine.start(view: v)
        return v
    }

    func updateUIView(_ uiView: TaskCanvasView, context: Context) {}

    static func dismantleUIView(_ uiView: TaskCanvasView, coordinator: ()) {
        uiView.engine?.stop()
    }
}

// MARK: - measures (shared with the trends and the games)

struct TaskMeasure {
    let key: String
    let title: String
    let unit: String       // "ms", "%", "µV"
    let about: String
    let lo: String
    let hi: String

    init(_ key: String, _ title: String, _ unit: String, _ about: String, lo: String = "", hi: String = "") {
        self.key = key
        self.title = title
        self.unit = unit
        self.about = about
        self.lo = lo
        self.hi = hi
    }

    func text(_ v: Any?) -> String {
        guard let x = EEGView.num(v) else { return "-" }
        if unit == "%" { return String(format: "%.0f%%", x * 100) }
        if unit == "µV" { return String(format: "%.1f µV", x) }
        return String(format: "%.0f ms", x)
    }

    func plain(_ x: Double) -> String {
        if unit == "%" { return String(format: "%.1f pts", x * 100) }
        if unit == "µV" { return String(format: "%.2f µV", x) }
        return String(format: "%.0f ms", x)
    }

    static let arrows: [TaskMeasure] = [
        TaskMeasure("rt_median", "Reaction time", "ms", "Median correct tap."),
        TaskMeasure("rt_sd", "Reaction time variability", "ms", "How much tap times wobble; lower is steadier."),
        TaskMeasure("tau", "Slow-tap tail", "ms", "Occasional slow taps (ex-Gaussian tau); lower means fewer lapses."),
        TaskMeasure("flanker_effect", "Flanker cost", "ms", "Extra time when the side arrows point the other way."),
        TaskMeasure("error_rate", "Wrong-side taps", "%", "Held near 10–15 % by the deadline."),
        TaskMeasure("omission_rate", "Missed taps", "%", "No tap within a second on a white trial."),
        TaskMeasure("commission_rate", "Taps on red", "%", "Red arrows tapped anyway."),
        TaskMeasure("pes", "Post-error slowing", "ms", "How much I slow down right after a mistake."),
        TaskMeasure("deadline_ms", "Deadline reached", "ms", "The speed held at ~12 % errors; lower is faster."),
        TaskMeasure("ern", "Error signal (ERN)", "µV", "The brain's fast response to a wrong tap, 0–100 ms, vs correct taps.", lo: "ern_lo", hi: "ern_hi"),
        TaskMeasure("pe", "Error awareness (Pe)", "µV", "The later response to a wrong tap, 200–400 ms.", lo: "pe_lo", hi: "pe_hi"),
        TaskMeasure("n2", "No-go N2", "µV", "Noticing a red arrow, 200–350 ms, vs white ones.", lo: "n2_lo", hi: "n2_hi"),
        TaskMeasure("p3", "No-go P3", "µV", "Holding back the tap on red, 300–500 ms.", lo: "p3_lo", hi: "p3_hi"),
    ]

    static let stopwin: [TaskMeasure] = [
        TaskMeasure("ssrt", "Stopping time (SSRT)", "ms", "How long cancelling a tap takes; lower is faster stopping."),
        TaskMeasure("go_rt", "Reaction time", "ms", "Mean correct tap on white arrows."),
        TaskMeasure("rt_sd", "Reaction time variability", "ms", "How much tap times wobble; lower is steadier."),
        TaskMeasure("tau", "Slow-tap tail", "ms", "Occasional slow taps (ex-Gaussian tau); lower means fewer lapses."),
        TaskMeasure("p_respond", "Taps despite red", "%", "Held near 50 % by the stop-signal delay."),
        TaskMeasure("ssd_mean", "Stop-signal delay", "ms", "How late the red can come and still be caught half the time."),
        TaskMeasure("omission_rate", "Missed taps", "%", "No tap within a second on a white arrow."),
        TaskMeasure("pes", "Post-error slowing", "ms", "Slowing on the next trials after a failed stop."),
        TaskMeasure("rewp", "Reward response (RewP)", "µV", "The brain's response to WIN vs LOSE, 250–350 ms.", lo: "rewp_lo", hi: "rewp_hi"),
        TaskMeasure("ern", "Error signal (ERN)", "µV", "The fast response to a failed stop, 0–100 ms, vs correct taps.", lo: "ern_lo", hi: "ern_hi"),
    ]

    static let gatekeeper: [TaskMeasure] = arrows.filter { $0.key != "pe" } + [
        TaskMeasure("rewp", "Reward response (RewP)", "µV", "The brain's response to coins won vs lost, 250–350 ms.", lo: "rewp_lo", hi: "rewp_hi"),
    ]

    static func list(_ kind: String) -> [TaskMeasure] {
        switch kind {
        case "stopwin", "freeze": return stopwin
        case "gatekeeper": return gatekeeper
        default: return arrows
        }
    }
}

/// Rows of name / value / one-line meaning (results screen and the card)
struct TaskResultRows: View {
    let measures: [TaskMeasure]
    let row: [String: Any]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(measures, id: \.key) { m in
                if row[m.key] != nil && !(row[m.key] is NSNull) {
                    VStack(alignment: .leading, spacing: 1) {
                        HStack {
                            Text(m.title).font(.system(size: 14)).foregroundStyle(Theme.text)
                            Spacer()
                            Text(TaskResultRows.value(m, row)).font(.system(size: 14, weight: .semibold)).monospacedDigit()
                                .foregroundStyle(Theme.text)
                        }
                        Text(m.about).font(.system(size: 12)).foregroundStyle(Theme.muted)
                    }
                }
            }
        }
    }

    static func value(_ m: TaskMeasure, _ row: [String: Any]) -> String {
        var s = m.text(row[m.key])
        if !m.lo.isEmpty, let l = EEGView.num(row[m.lo]), let h = EEGView.num(row[m.hi]) {
            s += String(format: " (%.1f to %.1f)", l, h)
        }
        return s
    }
}

// MARK: - the card (EEG screen, Longevity step)

struct BehaviorTaskCard: View {
    @EnvironmentObject var store: Store
    let streaming: Bool
    @State private var data: [String: Any] = [:]
    @State private var start: [String: Any]?
    @State private var running = false
    @State private var busy = false
    @State private var error: String?
    @State private var offerNoEEG = false

    var body: some View {
        let next = (data["next_kind"] as? String) ?? "arrows"
        let counts = data["n_sessions"] as? [String: Any] ?? [:]
        let last = (data["tasks"] as? [[String: Any]] ?? []).first { $0["valid"] as? Bool == true }
        Card(title: "Weekly behavior task",
             intro: "6 minutes, one game a week in turn: Arrows, then Stop and win. The phone explains it and starts with a 20-second practice. Part of the Longevity checkup.") {
            startButton(next)
            if !streaming {
                Muted(text: "With the headband on, the EEG adds the brain's error and reward signals.").padding(.top, 6)
            }
            if let error { Text(error).font(.footnote).foregroundStyle(.red).padding(.top, 6) }
            if offerNoEEG {
                Button("Run it without the headband") { Task { await begin(next, noEEG: true) } }
                    .font(.system(size: 14, weight: .semibold)).padding(.top, 6)
            }
            Muted(text: "Sessions so far: Arrows \(EEGView.int(counts["arrows"])), Stop and win \(EEGView.int(counts["stopwin"]))")
                .padding(.top, 8)
            if let last {
                Muted(text: "Last: " + TaskDesign.title(last["kind"] as? String ?? "") + ", " + EEGView.when(last["at"] as? String)
                      + " · " + BehaviorTaskCard.summary(last))
                    .padding(.top, 2)
            }
            NavigationLink {
                BehaviorTrendsView()
            } label: {
                HStack {
                    Text("Results and trends").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.accent)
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
            if let start {
                OpticsGate(what: "behavior task", cancel: {
                    running = false
                    Task { _ = try? await API(creds: store.creds).rpc("app_eeg_task_cancel", json: ["p_id": EEGView.int(start["id"])]) }
                }) {
                    BehaviorTaskRunView(start: start) { running = false }
                }
            }
        }
    }

    private func startButton(_ next: String) -> some View {
        Button {
            Task { await begin(next, noEEG: false) }
        } label: {
            HStack {
                Image(systemName: "hand.tap")
                Text(busy ? "Starting…" : "Start: " + TaskDesign.title(next)).font(.system(size: 15, weight: .semibold))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .background(Theme.accent, in: RoundedRectangle(cornerRadius: 10))
            .foregroundStyle(.white)
        }
        .buttonStyle(.plain)
        .disabled(busy)
    }

    static func summary(_ t: [String: Any]) -> String {
        var parts: [String] = []
        if (t["kind"] as? String) == "stopwin" {
            if let v = EEGView.num(t["ssrt"]) { parts.append(String(format: "stopping %.0f ms", v)) }
            if let v = EEGView.num(t["rewp"]) { parts.append(String(format: "reward response %.1f µV", v)) }
        } else {
            if let v = EEGView.num(t["rt_sd"]) { parts.append(String(format: "RT variability %.0f ms", v)) }
            if let v = EEGView.num(t["ern"]) { parts.append(String(format: "ERN %.1f µV", v)) }
        }
        return parts.isEmpty ? "no result" : parts.joined(separator: " · ")
    }

    private func load() async {
        if let d = try? await API(creds: store.creds).rpc("app_eeg_tasks", json: ["p_limit": 5]),
           let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
            data = o
        }
    }

    private func begin(_ kind: String, noEEG: Bool) async {
        busy = true
        defer { busy = false }
        do {
            let body: [String: Any] = ["p_kind": kind, "p_no_eeg": noEEG]
            let d = try await API(creds: store.creds).rpc("app_eeg_task_start", json: body)
            let o = (try JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
            if let e = o["error"] as? String {
                error = e
                offerNoEEG = o["no_headband"] as? Bool == true
                return
            }
            error = nil
            offerNoEEG = false
            start = o
            running = true
        } catch {
            self.error = APIError.describe(error)
        }
    }
}

// MARK: - the run

struct BehaviorTaskRunView: View {
    let start: [String: Any]
    let close: () -> Void
    @EnvironmentObject var store: Store
    @State private var phase = "waiting"     // waiting | intro | practice | ready | main | sending | results | failed
    @State private var engine: TaskEngine?
    @State private var progress = 0
    @State private var total = 1
    @State private var clockStart: DBClock?
    @State private var practiceLogs: [TaskTrialLog] = []
    @State private var status: [String: Any] = [:]
    @State private var error: String?
    @State private var synth = AVSpeechSynthesizer()
    @State private var carried: (Double, Double, Double) = (550, 250, 600)

    private var id: Int { EEGView.int(start["id"]) }
    private var kind: String { (start["kind"] as? String) ?? "arrows" }
    private var withEEG: Bool { start["with_eeg"] as? Bool ?? true }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if (phase == "practice" || phase == "main"), let engine {
                TaskCanvas(engine: engine).ignoresSafeArea().id(ObjectIdentifier(engine))
            } else {
                messageView
            }
            VStack {
                HStack {
                    Button(phase == "results" || phase == "failed" ? "Close" : "Stop") { Task { await stopTapped() } }
                        .font(.system(size: 16, weight: .semibold)).foregroundStyle(Color.white.opacity(0.7))
                    Spacer()
                    if phase == "main" {
                        Text("\(progress) / \(total)").font(.system(size: 13)).monospacedDigit().foregroundStyle(Color.white.opacity(0.35))
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 8)
                Spacer()
            }
        }
        .task { await run() }
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            try? AVAudioSession.sharedInstance().setCategory(.playback, options: [.duckOthers])
            try? AVAudioSession.sharedInstance().setActive(true)
        }
        .onDisappear {
            engine?.stop()
            UIApplication.shared.isIdleTimerDisabled = false
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    private var messageView: some View {
        ScrollView {
            VStack(spacing: 16) {
                Spacer(minLength: 60)
                Text(BehaviorTaskRunView.title(phase, kind)).font(.system(size: 28, weight: .bold)).foregroundStyle(Color.white)
                    .multilineTextAlignment(.center)
                Text(BehaviorTaskRunView.detail(phase, kind)).font(.system(size: 17)).foregroundStyle(Color.white.opacity(0.75))
                    .multilineTextAlignment(.center).padding(.horizontal, 28)
                if phase == "results" { resultsCard }
                if let error { Text(error).font(.footnote).foregroundStyle(.red).padding(.horizontal, 20) }
                Spacer(minLength: 40)
            }
        }
    }

    private var resultsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            TaskResultRows(measures: TaskMeasure.list(kind), row: status)
            if status["valid"] as? Bool == false {
                Muted(text: "Not counted as valid (too few usable trials): the Longevity step stays open.")
            }
            Muted(text: BehaviorTaskRunView.eegLine(status, withEEG))
        }
        .padding(16)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 12))
        .padding(.horizontal, 16)
    }

    static func eegLine(_ s: [String: Any], _ withEEG: Bool) -> String {
        if !withEEG { return "Run without the headband: behaviour only." }
        switch s["eeg_status"] as? String ?? "" {
        case "done": return s["eeg_valid"] as? Bool == true ? "EEG scored on the PC." : "EEG scored, but too few clean trials for the brain signals."
        case "failed": return "The PC couldn't score the EEG this time."
        default: return "The PC is scoring the EEG…"
        }
    }

    static func title(_ p: String, _ kind: String) -> String {
        switch p {
        case "waiting": return "Starting on the PC…"
        case "intro": return TaskDesign.title(kind)
        case "ready": return "Now the real one"
        case "sending": return "Done: scoring…"
        case "results": return TaskDesign.title(kind) + " done"
        case "failed": return "The task didn't finish"
        default: return ""
        }
    }

    static func detail(_ p: String, _ kind: String) -> String {
        switch p {
        case "waiting": return "The receiver starts recording within a few seconds."
        case "intro": return instructions(kind)
        case "ready": return "About 6 minutes. Keep your eyes on the centre and your head still."
        case "sending": return "Sending the taps."
        default: return ""
        }
    }

    static func instructions(_ kind: String) -> String {
        if kind == "stopwin" {
            return "An arrow appears in the middle. Tap the side it points to, left half or right half of the screen, as fast as you can. If it turns red, don't tap. Fast correct taps and caught stops win points. Don't wait for the red: just go. A short practice first."
        }
        return "Five arrows appear in the middle. Tap the side the middle arrow points to: left half or right half of the screen. Ignore the outer arrows. If the arrows are red, don't tap. Be quick: \"Faster\" means speed up. A short practice first."
    }

    private func say(_ s: String) {
        let u = AVSpeechUtterance(string: s)
        u.rate = 0.5
        synth.speak(u)
    }

    private func waitSpeech() async {
        try? await Task.sleep(for: .milliseconds(300))
        var n = 0
        while synth.isSpeaking && n < 400 {
            try? await Task.sleep(for: .milliseconds(100))
            n += 1
        }
    }

    private func stopTapped() async {
        let open = phase != "results" && phase != "failed"
        if open { phase = "failed" }       // run() sees it once the block returns, and sends nothing
        engine?.stop()
        if open {
            _ = try? await API(creds: store.creds).rpc("app_eeg_task_cancel", json: ["p_id": id])
        }
        close()
    }

    private func run() async {
        let api = API(creds: store.creds)
        clockStart = await DBClock.measure(api)
        if clockStart == nil {
            error = "Couldn't reach the database to set the clock."
            phase = "failed"
            return
        }
        if withEEG { await waitForPC(api) }
        if phase == "failed" { return }
        phase = "intro"
        say(BehaviorTaskRunView.instructions(kind))
        await waitSpeech()
        if phase == "failed" { return }
        let all = TaskDesign.specs(kind: kind, seed: EEGView.int(start["seed"]))
        let practice = all.filter { $0.block == "p" }
        let main = all.filter { $0.block == "m" }
        practiceLogs = await runBlock(practice, practice: true)
        if phase == "failed" { return }
        phase = "ready"
        say("Now the real one. About six minutes.")
        await waitSpeech()
        try? await Task.sleep(for: .seconds(1))
        let logs = await runBlock(main, practice: false)
        if phase == "failed" { return }
        phase = "sending"
        say("Done.")
        await submit(api, practiceLogs + logs)
    }

    private func waitForPC(_ api: API) async {
        let begun = Date()
        while Date().timeIntervalSince(begun) < 20 {
            if let d = try? await api.rpc("app_eeg_task_status", json: ["p_id": id]),
               let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
                if (o["eeg_status"] as? String) == "recording" { return }
                if (o["status"] as? String) == "cancelled" {
                    error = "Cancelled."
                    phase = "failed"
                    return
                }
            }
            try? await Task.sleep(for: .milliseconds(700))
        }
        error = "The PC didn't start recording (is the headband still streaming?). Running without the EEG."
    }

    private func runBlock(_ specs: [TaskTrialSpec], practice: Bool) async -> [TaskTrialLog] {
        if phase == "failed" { return [] }
        let e = TaskEngine(kind: kind, specs: specs, practice: practice)
        e.deadline = carried.0
        e.ssd = carried.1
        e.speedTarget = carried.2
        total = specs.count
        progress = 0
        let result: [TaskTrialLog] = await withCheckedContinuation { cont in
            e.onProgress = { i, _ in progress = i }
            e.onFinish = { logs, _ in cont.resume(returning: logs) }
            engine = e
            phase = practice ? "practice" : "main"
        }
        carried = (e.deadline, e.ssd, e.speedTarget)
        engine = nil
        return result
    }

    private func submit(_ api: API, _ logs: [TaskTrialLog]) async {
        var clock = clockStart ?? DBClock()
        let end = await DBClock.measure(api)
        var clockInfo: [String: Any] = ["offset_s": clock.offset, "rtt_ms": clock.rtt * 1000, "media_to_wall_s": clock.mediaToWall]
        if let end {
            clockInfo["offset_end_s"] = end.offset
            clockInfo["rtt_end_ms"] = end.rtt * 1000
            clockInfo["drift_ms"] = (end.offset + end.mediaToWall - clock.offset - clock.mediaToWall) * 1000
            if end.rtt < clock.rtt {
                // the faster round trip, applied to the media clock as of the end (drift over 6 min is ~ms)
                clock = DBClock(offset: end.offset, rtt: end.rtt, mediaToWall: end.mediaToWall)
            }
        }
        clockInfo["used"] = clock.rtt * 1000
        clockInfo["frame_misses"] = logs.filter { $0.onsetLate }.count
        clockInfo["max_fps"] = UIScreen.main.maximumFramesPerSecond
        let trials: [[String: Any]] = logs.map { $0.json(clock) }
        var design = TaskDesign.design(kind)
        design["seed"] = start["seed"]
        do {
            let body: [String: Any] = ["p_id": id, "p_trials": trials, "p_clock": clockInfo, "p_design": design]
            let d = try await api.rpc("app_eeg_task_submit", json: body)
            status = (try JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
            phase = "results"
            say(BehaviorTaskRunView.spoken(status, kind))
            await pollEEG(api)
        } catch {
            self.error = APIError.describe(error)
            phase = "failed"
        }
    }

    private func pollEEG(_ api: API) async {
        guard withEEG else { return }
        for _ in 0..<60 {
            let s = status["eeg_status"] as? String ?? ""
            if s == "done" || s == "failed" || s == "none" { return }
            try? await Task.sleep(for: .seconds(2))
            if let d = try? await api.rpc("app_eeg_task_status", json: ["p_id": id]),
               let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
                status = o
            }
        }
    }

    static func spoken(_ s: [String: Any], _ kind: String) -> String {
        var parts = [TaskDesign.title(kind) + " done."]
        if kind == "stopwin", let v = EEGView.num(s["ssrt"]) {
            parts.append(String(format: "Stopping time %.0f milliseconds.", v))
        }
        if let v = EEGView.num(s["rt_sd"]) { parts.append(String(format: "Reaction time variability %.0f milliseconds.", v)) }
        return parts.joined(separator: " ")
    }
}

// MARK: - trends

/// Per task and measure: every session (warm-up ones hollow), the pooled value with its interval (warm-up sessions left
/// out once later ones exist), the change per month net of practice, the effects of medication level, sleep, caffeine
/// and habit bouts (per SD of the condition, adjusted for session number), and for the measures both games produce
/// whether an effect is seen in both. From public.app_eeg_tasks (summary: analysis/eeg_tasks.py).
struct BehaviorTrendsView: View {
    @EnvironmentObject var store: Store
    var family = "formal"            // formal (Arrows / Stop and win) | games (Gatekeeper / Freeze)
    @State private var data: [String: Any] = [:]
    @State private var loaded = false
    @State private var error: String?
    @State private var picked: String?

    private var kinds: [String] { family == "games" ? ["gatekeeper", "freeze"] : ["arrows", "stopwin"] }
    private var kind: String { picked ?? kinds[0] }

    var body: some View {
        let tasks = (data["tasks"] as? [[String: Any]] ?? []).filter { $0["valid"] as? Bool == true }
        let summary = data["summary"] as? [String: Any] ?? [:]
        ZStack {
            Theme.page.ignoresSafeArea()
            ScrollView {
                LazyVStack(spacing: 14) {
                    if let error { Text(error).font(.footnote).foregroundStyle(.red) }
                    kindPicker
                    if !loaded {
                        ProgressView().padding(.top, 40)
                    } else {
                        countsCard(tasks)
                        BloodFlowCard(rows: tasks.filter { ($0["kind"] as? String) == kind },
                                      summary: (summary["blood"] as? [String: Any])?[kind] as? [String: Any] ?? [:])
                        ForEach(TaskMeasure.list(kind), id: \.key) { m in
                            BehaviorMeasureCard(measure: m, kind: kind, tasks: tasks.filter { ($0["kind"] as? String) == kind },
                                                summary: summary)
                        }
                    }
                }
                .reportPage(pdf: nil)
            }
            .refreshable { await load() }
        }
        .navigationTitle(family == "games" ? "Game results" : "Behavior tasks")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
    }

    private var kindPicker: some View {
        Picker("Task", selection: Binding(get: { kind }, set: { picked = $0 })) {
            ForEach(kinds, id: \.self) { k in
                Text(TaskDesign.title(k)).tag(k)
            }
        }
        .pickerStyle(.segmented)
    }

    private func countsCard(_ tasks: [[String: Any]]) -> some View {
        let mine = tasks.filter { ($0["kind"] as? String) == kind }
        let warm = mine.filter { $0["warmup"] as? Bool == true }.count
        let word = family == "games" ? "round" : "session"
        return Card(title: "\(mine.count) \(word)\(mine.count == 1 ? "" : "s") so far",
                    intro: "The first 3 of each are warm-up (practice effects are steepest); pooled values leave them out once later ones exist, and trends and condition effects are net of practice.") {
            Muted(text: warm > 0 ? "\(warm) warm-up session\(warm == 1 ? "" : "s")." : "No warm-up sessions yet.")
        }
    }

    private func load() async {
        do {
            let body: [String: Any] = ["p_limit": 300, "p_family": family]
            let d = try await API(creds: store.creds).rpc("app_eeg_tasks", json: body)
            data = (try JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
            error = nil
        } catch {
            self.error = APIError.describe(error)
        }
        loaded = true
    }
}

struct BehaviorMeasureCard: View {
    let measure: TaskMeasure
    let kind: String
    let tasks: [[String: Any]]
    let summary: [String: Any]

    private var info: [String: Any] {
        let all = summary["measures"] as? [String: Any] ?? [:]
        return all[kind + "." + measure.key] as? [String: Any] ?? [:]
    }

    var body: some View {
        let pts = BehaviorMeasureCard.points(tasks, measure)
        Card(title: measure.title, intro: measure.about) {
            if pts.isEmpty {
                Muted(text: "No value yet.")
            } else {
                BehaviorPointsChart(points: pts, title: measure.title, unit: measure.unit)
                ForEach(BehaviorMeasureCard.lines(info, measure, summary), id: \.self) { line in
                    Muted(text: line).padding(.top, 3)
                }
            }
        }
    }

    struct Point: Identifiable {
        let id: Int
        let at: Date
        let value: Double
        let lo: Double?
        let hi: Double?
        let warmup: Bool
    }

    static func points(_ tasks: [[String: Any]], _ m: TaskMeasure) -> [Point] {
        var out: [Point] = []
        for t in tasks {
            guard let at = ModelSkillView.date(t["at"] as? String), let raw = EEGView.num(t[m.key]) else { continue }
            let scale: Double = m.unit == "%" ? 100 : 1
            let lo: Double? = m.lo.isEmpty ? nil : EEGView.num(t[m.lo])
            let hi: Double? = m.hi.isEmpty ? nil : EEGView.num(t[m.hi])
            out.append(Point(id: EEGView.int(t["id"]), at: at, value: raw * scale, lo: lo, hi: hi,
                             warmup: t["warmup"] as? Bool == true))
        }
        return out
    }

    static func lines(_ info: [String: Any], _ m: TaskMeasure, _ summary: [String: Any]) -> [String] {
        var out: [String] = []
        let n = EEGView.int(info["n"])
        if let p = info["pooled"] as? [String: Any], let mean = EEGView.num(p["mean"]) {
            var s = "Pooled: " + m.plain(mean)
            if let lo = EEGView.num(p["lo"]), let hi = EEGView.num(p["hi"]) { s += " (" + m.plain(lo) + " to " + m.plain(hi) + ")" }
            s += ", \(EEGView.int(p["n"])) of \(n) sessions" + ((info["pooled_excludes_warmup"] as? Bool == true) ? " after warm-up" : "")
            out.append(s)
        }
        if let t = info["trend"] as? [String: Any], let per = EEGView.num(t["per_30d"]) {
            var s = "Change per month, net of practice: " + (per >= 0 ? "+" : "") + m.plain(per)
            if let lo = EEGView.num(t["lo"]), let hi = EEGView.num(t["hi"]) { s += " (" + m.plain(lo) + " to " + m.plain(hi) + ")" }
            if let pr = EEGView.num(t["practice_per_doubling"]) { s += "; practice " + (pr >= 0 ? "+" : "") + m.plain(pr) + " per doubling of sessions" }
            out.append(s)
        } else {
            out.append("A practice-adjusted monthly change shows from 6 sessions.")
        }
        out += conditionLines(info, m, summary)
        return out
    }

    static func conditionLines(_ info: [String: Any], _ m: TaskMeasure, _ summary: [String: Any]) -> [String] {
        var out: [String] = []
        let conds = info["conditions"] as? [String: Any] ?? [:]
        let names = summary["conditions"] as? [String: Any] ?? [:]
        let games = ["gatekeeper", "freeze"].contains(info["task"] as? String ?? "")
        let rep = (summary[games ? "replication_games" : "replication"] as? [String: Any])?[m.key] as? [String: Any]
        // every condition the server sent, in key order (the keys and their names come from the data, #2599)
        for key in conds.keys.sorted() {
            guard let c = conds[key] as? [String: Any], let z = EEGView.num(c["z"]),
                  let lo = EEGView.num(c["z_lo"]), let hi = EEGView.num(c["z_hi"]) else { continue }
            var s = ((names[key] as? String) ?? key).capitalized + ": " + String(format: "%+.2f SD per SD (%.2f to %.2f)", z, lo, hi)
            if let r = rep?[key] as? [String: Any], let label = r["label"] as? String { s += " · " + label }
            out.append(s)
        }
        if let r = rep?["trend"] as? [String: Any], let label = r["label"] as? String, out.count > 0 || info["trend"] != nil {
            out.append("Monthly change across the two: " + label)
        }
        if games, let line = calibrationLine(info, summary) { out.append(line) }
        return out
    }

    /// "Tracks the weekly Arrows test: r = 0.62 (0.21 to 0.85), 9 weeks"
    static func calibrationLine(_ info: [String: Any], _ summary: [String: Any]) -> String? {
        let key = (info["task"] as? String ?? "") + "." + (info["key"] as? String ?? "")
        guard let c = (summary["calibration"] as? [String: Any])?[key] as? [String: Any] else { return nil }
        let formal = TaskDesign.title(c["formal"] as? String ?? "")
        let label = (c["label"] as? String) ?? ""
        if let r = EEGView.num(c["r"]), let lo = EEGView.num(c["lo"]), let hi = EEGView.num(c["hi"]) {
            return "Against the weekly " + formal + ": " + label + ", r = " + String(format: "%.2f (%.2f to %.2f)", r, lo, hi)
                + ", \(EEGView.int(c["weeks"])) weeks"
        }
        return "Against the weekly " + formal + ": " + label
    }
}

struct BehaviorPointsChart: View {
    let points: [BehaviorMeasureCard.Point]
    let title: String
    var unit = ""
    @State private var sel: Date?   // a finger on the chart

    private func text(_ v: Double) -> String {
        let n = abs(v) >= 100 ? String(format: "%.0f", v) : abs(v) >= 10 ? String(format: "%.1f", v) : String(format: "%.2f", v)
        return unit.isEmpty ? n : n + " " + unit
    }

    private func lines(_ p: BehaviorMeasureCard.Point) -> [ScrubLine] {
        var out = [ScrubLine(name: p.warmup ? "warm-up" : "", value: text(p.value), color: p.warmup ? Theme.muted : Theme.accent)]
        if let lo = p.lo, let hi = p.hi {
            out.append(ScrubLine(name: "interval", value: text(lo) + " to " + text(hi), color: Theme.accent.opacity(0.3)))
        }
        return out
    }

    var body: some View {
        let hit = Scrub.nearest(points, at: sel, by: { $0.at })
        ChartBox(title) { big in
            Chart {
                ForEach(points) { p in
                    if let lo = p.lo, let hi = p.hi {
                        RuleMark(x: .value("Date", p.at), yStart: .value("Low", lo), yEnd: .value("High", hi))
                            .foregroundStyle(Theme.accent.opacity(0.3))
                    }
                    PointMark(x: .value("Date", p.at), y: .value(title, p.value))
                        .foregroundStyle(p.warmup ? Theme.muted : Theme.accent)
                        .symbolSize(p.warmup ? 25 : 45)
                }
                if let h = hit {
                    ScrubRule(x: h.at, title: Scrub.dayTime(h.at), lines: lines(h))
                }
            }
            .chartYScale(domain: .automatic(includesZero: false))
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                    AxisGridLine()
                    AxisValueLabel(format: .dateTime.month(.abbreviated).day())
                }
            }
            .chartXSelection(value: $sel)
            .sensoryFeedback(.selection, trigger: hit?.at)
            .frame(height: big ? nil : 130)
        }
    }
}
