import SwiftUI
import AVFoundation
import UIKit
import QuartzCore

/// The graded n-back with the red light (analysis/nback_effort.py has the design and the analysis; eeg.behavior_task
/// kind 'nback'). Does prefrontal activation (fNIRS) and EEG workload track mental effort?
///   Blocks of 0-, 1-, 2-, 3-back: a cue ("2-back", 3 s), 16 letters one every 2.5 s (shown 0.5 s), ~30 % targets: tap
///   anywhere on a match (0-back: the letter X; n-back: the same letter as n before). Each level 3 times in a fresh
///   random order per cycle, 20-30 s of rest on a cross after each block, 30 s before the first and 25 s after the
///   last: ~14 min. A 1-min practice of 1-back and 2-back first, with feedback (not analysed).
/// The letters come from the session's seed with the same generator as analysis/nback_effort.py schedule()
/// (SplitMix64: TaskTiming.swift SeededRNG); the timings from the start's design (analysis.setting eeg.nback).
/// Onsets are display-link frames and taps touch-downs, on the phone's clock, sent on the database clock (DBClock) as
/// the other behavior tasks; the PC's receiver records the EEG and the optics and scores each block.
/// NBackCard is no longer on the EEG screen (2026-12-05, the user: blood flow as extra measurements in the existing
/// games, not a separate test); the view, its data and analysis/nback_effort.py stay.
/// RPCs: app_eeg_task_start('nback') / _status / _submit / _cancel, app_eeg_tasks(p_family 'nback'), app_eeg_clock.

// MARK: - design

struct NBackConfig {
    var levels: [Int] = [0, 1, 2, 3]
    var reps = 3
    var nStim = 16
    var soaMs = 2500.0
    var stimMs = 500.0
    var restLo = 20.0
    var restHi = 30.0
    var rest0 = 30.0
    var restEnd = 25.0
    var cue = 3.0
    var targetRate = 0.3
    var letters = "BCDFGHKLMNPRST"
    var target0 = "X"
    var practice: [Int] = [1, 2]
    var practiceN = 12
    var raw: [String: Any] = [:]

    init(_ d: [String: Any]?) {
        guard let d else { return }
        raw = d
        if let a = d["levels"] as? [Any] { levels = a.compactMap { EEGView.num($0).map { Int($0) } } }
        if let v = EEGView.num(d["reps"]) { reps = Int(v) }
        if let v = EEGView.num(d["n_stim"]) { nStim = Int(v) }
        if let v = EEGView.num(d["soa_ms"]) { soaMs = v }
        if let v = EEGView.num(d["stim_ms"]) { stimMs = v }
        if let a = d["rest_s"] as? [Any], a.count == 2, let lo = EEGView.num(a[0]), let hi = EEGView.num(a[1]) {
            restLo = lo
            restHi = hi
        }
        if let v = EEGView.num(d["rest0_s"]) { rest0 = v }
        if let v = EEGView.num(d["rest_end_s"]) { restEnd = v }
        if let v = EEGView.num(d["cue_s"]) { cue = v }
        if let v = EEGView.num(d["target_rate"]) { targetRate = v }
        if let v = d["letters"] as? String, !v.isEmpty { letters = v }
        if let v = d["target0"] as? String, !v.isEmpty { target0 = v }
        if let a = d["practice"] as? [Any] { practice = a.compactMap { EEGView.num($0).map { Int($0) } } }
        if let v = EEGView.num(d["practice_n_stim"]) { practiceN = Int(v) }
    }

    /// minutes of the main phase (planned, the mean rest)
    var minutes: Double {
        let blocks = Double(levels.count * reps)
        let blockS = cue + Double(nStim) * soaMs / 1000
        return (rest0 + blocks * blockS + (blocks - 1) * (restLo + restHi) / 2 + restEnd) / 60
    }
}

struct NBackBlock {
    var phase: String       // p practice | m main
    var blk: Int
    var n: Int
    var letters: [String]
    var targets: [Bool]
}

struct NBackSchedule {
    var order: [Int]
    var rests: [Double]
    var practice: [NBackBlock]
    var main: [NBackBlock]
}

enum NBackDesign {
    static func title(_ n: Int) -> String { "\(n)-back" }

    static func rule(_ n: Int, _ target0: String) -> String {
        switch n {
        case 0: return "Tap when you see \(target0)"
        case 1: return "Tap when the letter is the same as the one just before"
        default: return "Tap when the letter is the same as the one \(n) before"
        }
    }

    static func below(_ k: Int, _ rng: inout SeededRNG) -> Int {
        Int(rng.next() % UInt64(k))
    }

    /// Fisher-Yates from the end (analysis/nback_effort.py Rng.shuffle)
    static func shuffle(_ xs: [Int], _ rng: inout SeededRNG) -> [Int] {
        var a = xs
        if a.count < 2 { return a }
        for i in stride(from: a.count - 1, to: 0, by: -1) {
            let j = below(i + 1, &rng)
            a.swapAt(i, j)
        }
        return a
    }

    static func maxRun(_ pos: [Int]) -> Int {
        var run = 0
        var best = 0
        var prev: Int?
        for p in pos {
            if let q = prev, p == q + 1 { run += 1 } else { run = 1 }
            best = max(best, run)
            prev = p
        }
        return best
    }

    static func block(phase: String, blk: Int, n: Int, m: Int, _ c: NBackConfig, _ rng: inout SeededRNG) -> NBackBlock {
        let k = Int(c.targetRate * Double(m) + 0.5)
        let eligible = Array(max(n, 1)..<max(m, max(n, 1)))
        var chosen: [Int] = []
        for _ in 0..<100 {
            let pos = shuffle(eligible, &rng)
            chosen = Array(pos.prefix(k)).sorted()
            if maxRun(chosen) <= 2 { break }
        }
        let tg = (0..<m).map { chosen.contains($0) }
        let pool = c.letters.map { String($0) }.filter { $0 != c.target0 }
        var seq: [String] = []
        for i in 0..<m {
            if n == 0 {
                seq.append(tg[i] ? c.target0 : pool[below(pool.count, &rng)])
            } else if tg[i] {
                seq.append(seq[i - n])
            } else {
                var bad = Set<String>()
                for d in [n - 1, n, n + 1] where d >= 1 && i - d >= 0 { bad.insert(seq[i - d]) }
                let cand = pool.filter { !bad.contains($0) }
                seq.append(cand[below(cand.count, &rng)])
            }
        }
        return NBackBlock(phase: phase, blk: blk, n: n, letters: seq, targets: tg)
    }

    /// the same calls in the same order as analysis/nback_effort.py schedule(): the order, the rests, practice, main
    static func schedule(seed: Int, _ c: NBackConfig) -> NBackSchedule {
        var rng = SeededRNG(seed: UInt64(truncatingIfNeeded: seed))
        var order: [Int] = []
        for cycle in 0..<c.reps {
            var perm = shuffle(c.levels, &rng)
            if cycle > 0, perm.count > 1, let last = order.last, perm[0] == last { perm.swapAt(0, 1) }
            order += perm
        }
        var rests: [Double] = []
        for _ in 0..<max(order.count - 1, 0) { rests.append(rng.uniform(c.restLo, c.restHi)) }
        var practice: [NBackBlock] = []
        for (b, n) in c.practice.enumerated() {
            practice.append(block(phase: "p", blk: b, n: n, m: c.practiceN, c, &rng))
        }
        var main: [NBackBlock] = []
        for (b, n) in order.enumerated() {
            main.append(block(phase: "m", blk: b, n: n, m: c.nStim, c, &rng))
        }
        return NBackSchedule(order: order, rests: rests, practice: practice, main: main)
    }
}

// MARK: - logs (media times; the database clock when sent)

struct NBackTrialLog {
    var i: Int
    var phase: String
    var blk: Int
    var n: Int
    var j: Int
    var letter: String
    var target: Bool
    var onset: CFTimeInterval = 0
    var onsetLate = false
    var respAt: CFTimeInterval?

    var rtMs: Double? { respAt.map { ($0 - onset) * 1000 } }
    var ok: Bool { target == (respAt != nil) }

    func json(_ clock: DBClock) -> [String: Any] {
        var j: [String: Any] = ["i": i, "b": phase, "blk": blk, "n": n, "j": self.j, "s": letter,
                                "k": target ? "tgt" : "non", "t": clock.epoch(onset), "ok": ok]
        if onsetLate { j["fl"] = true }
        if let respAt {
            j["r"] = "T"
            j["ra"] = clock.epoch(respAt)
            if let rt = rtMs { j["rt"] = (rt * 10).rounded() / 10 }
        }
        return j
    }
}

struct NBackBlockLog {
    var phase: String
    var blk: Int
    var n: Int
    var cue: CFTimeInterval?
    var t0: CFTimeInterval?
    var t1: CFTimeInterval?

    func json(_ clock: DBClock) -> [String: Any] {
        var j: [String: Any] = ["b": phase, "blk": blk, "n": n]
        if let cue { j["cue"] = clock.epoch(cue) }
        if let t0 { j["t0"] = clock.epoch(t0) }
        if let t1 { j["t1"] = clock.epoch(t1) }
        return j
    }
}

// MARK: - the engine: a UIKit view driven by a display link, on a timeline fixed at the start

final class NBackCanvasView: UIView {
    let stim = UILabel()
    let note = UILabel()
    let level = UILabel()
    weak var engine: NBackEngine?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        stim.textAlignment = .center
        stim.textColor = .white
        stim.font = UIFont.monospacedSystemFont(ofSize: 110, weight: .bold)
        stim.adjustsFontSizeToFitWidth = true
        stim.minimumScaleFactor = 0.3
        note.textAlignment = .center
        note.textColor = .white
        note.numberOfLines = 2
        note.font = UIFont.systemFont(ofSize: 20, weight: .semibold)
        level.textAlignment = .center
        level.textColor = UIColor.white.withAlphaComponent(0.35)
        level.font = UIFont.systemFont(ofSize: 17, weight: .semibold)
        addSubview(stim)
        addSubview(note)
        addSubview(level)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = bounds.width
        let h = bounds.height
        stim.frame = CGRect(x: 12, y: h / 2 - 80, width: w - 24, height: 160)
        note.frame = CGRect(x: 20, y: h / 2 + 90, width: w - 40, height: 60)
        level.frame = CGRect(x: 20, y: 70, width: w - 40, height: 24)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let t = touches.first else { return }
        engine?.tap(at: t.timestamp)
    }
}

final class NBackEngine: NSObject {
    enum Action {
        case fixation
        case cue(Int)                 // block index
        case stim(Int, Int)           // block index, position
        case hide
        case blockEnd(Int)
        case end
    }

    struct Event {
        let at: Double                // s from the start
        let action: Action
    }

    let blocks: [NBackBlock]
    let practice: Bool
    let config: NBackConfig
    let firstIndex: Int               // the trials' global index starts here (practice first, then main)
    weak var view: NBackCanvasView?
    var onFinish: (([NBackTrialLog], [NBackBlockLog], CFTimeInterval) -> Void)?
    var onProgress: ((Int, Int) -> Void)?

    private var events: [Event] = []
    private var nextEvent = 0
    private var startAt: CFTimeInterval = 0
    private var link: CADisplayLink?
    private var frame: CFTimeInterval = 1.0 / 60
    private var cur: NBackTrialLog?
    private var pendingOnset = false
    private var counter = 0
    private(set) var logs: [NBackTrialLog] = []
    private(set) var blockLogs: [NBackBlockLog] = []
    private var finished = false

    init(blocks: [NBackBlock], practice: Bool, config: NBackConfig, rests: [Double], firstIndex: Int) {
        self.blocks = blocks
        self.practice = practice
        self.config = config
        self.firstIndex = firstIndex
        super.init()
        counter = firstIndex
        blockLogs = blocks.map { NBackBlockLog(phase: $0.phase, blk: $0.blk, n: $0.n) }
        events = NBackEngine.timeline(blocks: blocks, practice: practice, c: config, rests: rests)
    }

    /// The whole run's events, fixed at the start (onsets never drift: each is planned from the start, not chained).
    /// Practice: per block a 4-s cue, its letters, a 2-s pause. Main: rest0 on the cross, then per block the cue, the
    /// letters, the rest (rests[b]; rest_end after the last).
    static func timeline(blocks: [NBackBlock], practice: Bool, c: NBackConfig, rests: [Double]) -> [Event] {
        var ev: [Event] = []
        let soa = c.soaMs / 1000
        var t = 0.0
        if !practice {
            ev.append(Event(at: 0, action: .fixation))
            t = c.rest0
        }
        for (b, blk) in blocks.enumerated() {
            ev.append(Event(at: t, action: .cue(b)))
            let t0 = t + (practice ? max(c.cue, 4) : c.cue)
            for j in 0..<blk.letters.count {
                let on = t0 + Double(j) * soa
                ev.append(Event(at: on, action: .stim(b, j)))
                ev.append(Event(at: on + c.stimMs / 1000, action: .hide))
            }
            let t1 = t0 + Double(blk.letters.count) * soa
            ev.append(Event(at: t1, action: .blockEnd(b)))
            ev.append(Event(at: t1, action: .fixation))
            if practice {
                t = t1 + 2
            } else {
                t = t1 + (b < rests.count ? rests[b] : c.restEnd)
            }
        }
        ev.append(Event(at: t, action: .end))
        return ev
    }

    var totalSeconds: Double { events.last?.at ?? 0 }

    func start(view v: NBackCanvasView) {
        view = v
        v.engine = self
        v.stim.text = ""
        v.note.text = ""
        v.level.text = ""
        let l = CADisplayLink(target: self, selector: #selector(tick(_:)))
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        l.add(to: .main, forMode: .common)
        link = l
        startAt = CACurrentMediaTime() + 0.3
    }

    /// stops the display link and reports what ran (once): the end, the Stop button or the view going away
    func stop() {
        link?.invalidate()
        link = nil
        if finished { return }
        finished = true
        closeTrial(feedback: false)
        onFinish?(logs, blockLogs, CACurrentMediaTime())
    }

    @objc private func tick(_ l: CADisplayLink) {
        frame = max(l.targetTimestamp - l.timestamp, 1.0 / 240)
        let target = l.targetTimestamp
        if pendingOnset {
            // the frame drawn with the letter should have shown at the onset; a later timestamp = a missed frame
            pendingOnset = false
            if let c = cur, l.timestamp > c.onset + frame * 0.5 {
                cur?.onset = l.timestamp
                cur?.onsetLate = true
            }
        }
        while nextEvent < events.count && startAt + events[nextEvent].at <= target + frame * 0.5 {
            let e = events[nextEvent]
            nextEvent += 1
            apply(e.action, target)
            if finished { return }
        }
    }

    private func apply(_ a: Action, _ target: CFTimeInterval) {
        guard let v = view else { return }
        switch a {
        case .fixation:
            v.stim.textColor = UIColor.white.withAlphaComponent(0.6)
            v.stim.text = "+"
            v.level.text = ""
            if !practice { v.note.text = "" }
        case .cue(let b):
            let blk = blocks[b]
            blockLogs[b].cue = target
            v.stim.textColor = .white
            v.stim.text = NBackDesign.title(blk.n)
            v.note.textColor = UIColor.white.withAlphaComponent(0.75)
            v.note.text = NBackDesign.rule(blk.n, config.target0)
            v.level.text = ""
            onProgress?(b, blocks.count)
        case .stim(let b, let j):
            closeTrial(feedback: practice)
            let blk = blocks[b]
            if j == 0 {
                blockLogs[b].t0 = target
                v.note.text = ""
                v.level.text = NBackDesign.title(blk.n)
            }
            if practice { v.note.text = "" }
            v.stim.textColor = .white
            v.stim.text = blk.letters[j]
            cur = NBackTrialLog(i: counter, phase: blk.phase, blk: blk.blk, n: blk.n, j: j, letter: blk.letters[j],
                                target: blk.targets[j], onset: target)
            counter += 1
            pendingOnset = true
        case .hide:
            v.stim.text = ""
        case .blockEnd(let b):
            closeTrial(feedback: practice)
            if let last = logs.last, last.blk == blocks[b].blk, last.phase == blocks[b].phase {
                blockLogs[b].t1 = last.onset + config.soaMs / 1000
            } else {
                blockLogs[b].t1 = target
            }
            v.level.text = ""
        case .end:
            v.stim.text = ""
            v.note.text = ""
            stop()
        }
    }

    /// the current letter's window is over (the next letter or the block's end): logged; the practice says "Missed"
    private func closeTrial(feedback: Bool) {
        guard let c = cur else { return }
        logs.append(c)
        cur = nil
        if feedback && c.target && c.respAt == nil {
            view?.note.textColor = UIColor.systemOrange
            view?.note.text = "Missed: that was a match"
        }
    }

    func tap(at t: CFTimeInterval) {
        guard var c = cur, c.respAt == nil, t >= c.onset else { return }
        c.respAt = t
        cur = c
        if practice {
            view?.note.textColor = c.target ? UIColor.systemGreen : UIColor.systemRed
            view?.note.text = c.target ? "Match ✓" : "Not a match"
        }
    }
}

struct NBackCanvas: UIViewRepresentable {
    let engine: NBackEngine

    func makeUIView(context: Context) -> NBackCanvasView {
        let v = NBackCanvasView(frame: .zero)
        engine.start(view: v)
        return v
    }

    func updateUIView(_ uiView: NBackCanvasView, context: Context) {}

    static func dismantleUIView(_ uiView: NBackCanvasView, coordinator: ()) {
        uiView.engine?.stop()
    }
}

// MARK: - the card (EEG screen)

struct NBackCard: View {
    @EnvironmentObject var store: Store
    let streaming: Bool
    @State private var data: [String: Any] = [:]
    @State private var start: [String: Any]?
    @State private var running = false
    @State private var busy = false
    @State private var error: String?
    @State private var offerNoEEG = false

    var body: some View {
        let counts = data["n_sessions"] as? [String: Any] ?? [:]
        let last = (data["tasks"] as? [[String: Any]] ?? []).first { $0["valid"] as? Bool == true }
        let summary = data["summary"] as? [String: Any] ?? [:]
        Card(title: "N-back (red light, ~15 min)",
             intro: "Letters one at a time: tap on a match. Blocks of 0-, 1-, 2- and 3-back with rests between, after a 1-minute practice. Does blood flow in the forehead (red light) and EEG workload rise with the effort?") {
            Button {
                Task { await begin(noEEG: false) }
            } label: {
                HStack {
                    Image(systemName: "square.grid.3x3")
                    Text(busy ? "Starting…" : "Start the n-back").font(.system(size: 15, weight: .semibold))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .background(Theme.accent, in: RoundedRectangle(cornerRadius: 10))
                .foregroundStyle(.white)
            }
            .buttonStyle(.plain)
            .disabled(busy)
            if !streaming {
                Muted(text: "Put the headband on first: the task is about the red light and the EEG.").padding(.top, 6)
            }
            if let error { Text(error).font(.footnote).foregroundStyle(.red).padding(.top, 6) }
            if offerNoEEG {
                Button("Run it without the headband") { Task { await begin(noEEG: true) } }
                    .font(.system(size: 14, weight: .semibold)).padding(.top, 6)
            }
            Muted(text: "Sessions so far: \(EEGView.int(counts["nback"]))").padding(.top, 8)
            if let last {
                Muted(text: "Last: " + EEGView.when(last["at"] as? String) + " · " + NBackCard.levelsText(last["levels"]))
                    .padding(.top, 2)
                if let line = last["line"] as? String, !line.isEmpty {
                    Muted(text: line).padding(.top, 2)
                }
            }
            if let line = summary["line"] as? String, !line.isEmpty {
                Muted(text: line).padding(.top, 6)
            }
        }
        .task { await load() }
        .fullScreenCover(isPresented: $running, onDismiss: { Task { await load() } }) {
            if let start {
                OpticsGate(what: "n-back", cancel: {
                    running = false
                    Task { _ = try? await API(creds: store.creds).rpc("app_eeg_task_cancel", json: ["p_id": EEGView.int(start["id"])]) }
                }) {
                    NBackRunView(start: start) { running = false }
                }
            }
        }
    }

    /// "d' 0-back 3.5 · 1 2.9 · 2 2.0 · 3 1.1"
    static func levelsText(_ v: Any?) -> String {
        guard let lv = v as? [String: Any] else { return "no result" }
        let parts = ["0", "1", "2", "3"].compactMap { k -> String? in
            guard let o = lv[k] as? [String: Any], let d = EEGView.num(o["dprime"]) else { return nil }
            return "\(k)-back \(String(format: "%.1f", d))"
        }
        return parts.isEmpty ? "no result" : "d′ " + parts.joined(separator: " · ")
    }

    private func load() async {
        if let d = try? await API(creds: store.creds).rpc("app_eeg_tasks", json: ["p_limit": 5, "p_family": "nback"]),
           let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
            data = o
        }
    }

    private func begin(noEEG: Bool) async {
        busy = true
        defer { busy = false }
        do {
            let body: [String: Any] = ["p_kind": "nback", "p_no_eeg": noEEG]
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

struct NBackRunView: View {
    let start: [String: Any]
    let close: () -> Void
    @EnvironmentObject var store: Store
    @State private var phase = "waiting"     // waiting | intro | practice | ready | main | sending | results | failed
    @State private var engine: NBackEngine?
    @State private var progress = 0
    @State private var total = 1
    @State private var clockStart: DBClock?
    @State private var status: [String: Any] = [:]
    @State private var error: String?
    @State private var synth = AVSpeechSynthesizer()

    private var id: Int { EEGView.int(start["id"]) }
    private var withEEG: Bool { start["with_eeg"] as? Bool ?? true }
    private var config: NBackConfig { NBackConfig(start["design"] as? [String: Any]) }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if (phase == "practice" || phase == "main"), let engine {
                NBackCanvas(engine: engine).ignoresSafeArea().id(ObjectIdentifier(engine))
            } else {
                messageView
            }
            VStack {
                HStack {
                    Button(phase == "results" || phase == "failed" ? "Close" : "Stop") { Task { await stopTapped() } }
                        .font(.system(size: 16, weight: .semibold)).foregroundStyle(Color.white.opacity(0.7))
                    Spacer()
                    if phase == "main" {
                        Text("block \(progress + 1) / \(total)").font(.system(size: 13)).monospacedDigit()
                            .foregroundStyle(Color.white.opacity(0.35))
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
                Text(NBackRunView.title(phase)).font(.system(size: 28, weight: .bold)).foregroundStyle(Color.white)
                    .multilineTextAlignment(.center)
                Text(NBackRunView.detail(phase, config)).font(.system(size: 17)).foregroundStyle(Color.white.opacity(0.75))
                    .multilineTextAlignment(.center).padding(.horizontal, 28)
                if phase == "results" { resultsCard }
                if let error { Text(error).font(.footnote).foregroundStyle(.red).padding(.horizontal, 20) }
                Spacer(minLength: 40)
            }
        }
    }

    private var resultsCard: some View {
        let beh = status["behavior"] as? [String: Any] ?? [:]
        let levels = beh["levels"] as? [String: Any] ?? [:]
        let eeg = status["eeg_results"] as? [String: Any] ?? [:]
        return VStack(alignment: .leading, spacing: 10) {
            ForEach(["0", "1", "2", "3"], id: \.self) { k in
                if let o = levels[k] as? [String: Any] {
                    HStack {
                        Text("\(k)-back").font(.system(size: 14)).foregroundStyle(Theme.text)
                        Spacer()
                        Text(NBackRunView.levelLine(o)).font(.system(size: 14, weight: .semibold)).monospacedDigit()
                            .foregroundStyle(Theme.text)
                    }
                }
            }
            Muted(text: "d′: how well matches were told from non-matches (higher is better); hits / false taps.")
            if status["valid"] as? Bool == false {
                Muted(text: "Not counted as valid: too few complete blocks, or 0-back not on task.")
            }
            if let line = eeg["line"] as? String, !line.isEmpty {
                Muted(text: line)
            }
            Muted(text: NBackRunView.eegLine(status, withEEG))
        }
        .padding(16)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 12))
        .padding(.horizontal, 16)
    }

    static func levelLine(_ o: [String: Any]) -> String {
        let d = EEGView.num(o["dprime"]).map { String(format: "d′ %.1f", $0) } ?? "d′ -"
        let h = EEGView.int(o["hits"])
        let nt = EEGView.int(o["n_tgt"])
        let fa = EEGView.int(o["fa"])
        return "\(d) · \(h)/\(nt) hits · \(fa) false"
    }

    static func eegLine(_ s: [String: Any], _ withEEG: Bool) -> String {
        if !withEEG { return "Run without the headband: behaviour only." }
        switch s["eeg_status"] as? String ?? "" {
        case "done": return s["eeg_valid"] as? Bool == true ? "Blood flow and EEG scored per block on the PC." : "Scored, but the EEG was too noisy for the blocks."
        case "failed": return "The PC couldn't score the EEG this time."
        default: return "The PC is scoring each block…"
        }
    }

    static func title(_ p: String) -> String {
        switch p {
        case "waiting": return "Starting on the PC…"
        case "intro": return "N-back"
        case "ready": return "Now the real one"
        case "sending": return "Done: scoring…"
        case "results": return "N-back done"
        case "failed": return "The task didn't finish"
        default: return ""
        }
    }

    static func detail(_ p: String, _ c: NBackConfig) -> String {
        switch p {
        case "waiting": return "The receiver starts recording within a few seconds."
        case "intro": return instructions(c)
        case "ready": return String(format: "About %.0f minutes: 12 blocks with rests between. Keep your head still, eyes on the centre; on the cross, just rest.", c.minutes)
        case "sending": return "Sending the taps."
        default: return ""
        }
    }

    static func instructions(_ c: NBackConfig) -> String {
        "Letters appear one at a time in the middle. Tap anywhere on the screen when the letter is a match. 0-back: tap when you see \(c.target0). 1-back: when it's the same as the one just before. 2-back: the same as two before. 3-back: three before. Each block shows its level first. Between blocks, rest on the cross. First a short practice of 1-back and 2-back."
    }

    private func say(_ s: String) {
        let u = AVSpeechUtterance(string: s)
        u.rate = 0.5
        synth.speak(u)
    }

    private func waitSpeech() async {
        try? await Task.sleep(for: .milliseconds(300))
        var n = 0
        while synth.isSpeaking && n < 600 {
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
        let c = config
        let sch = NBackDesign.schedule(seed: EEGView.int(start["seed"]), c)
        phase = "intro"
        say(NBackRunView.instructions(c))
        await waitSpeech()
        if phase == "failed" { return }
        let p = await runPhase(sch.practice, practice: true, rests: [], first: 0)
        if phase == "failed" { return }
        phase = "ready"
        say(String(format: "Now the real one. About %.0f minutes.", c.minutes))
        await waitSpeech()
        try? await Task.sleep(for: .seconds(1))
        let m = await runPhase(sch.main, practice: false, rests: sch.rests, first: p.0.count)
        if phase == "failed" { return }
        phase = "sending"
        say("Done.")
        await submit(api, p.0 + m.0, p.1 + m.1, m.2)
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

    private func runPhase(_ blocks: [NBackBlock], practice: Bool, rests: [Double],
                          first: Int) async -> ([NBackTrialLog], [NBackBlockLog], CFTimeInterval) {
        if phase == "failed" { return ([], [], CACurrentMediaTime()) }
        let e = NBackEngine(blocks: blocks, practice: practice, config: config, rests: rests, firstIndex: first)
        total = blocks.count
        progress = 0
        let result: ([NBackTrialLog], [NBackBlockLog], CFTimeInterval) = await withCheckedContinuation { cont in
            e.onProgress = { i, _ in progress = i }
            e.onFinish = { logs, blocks, end in cont.resume(returning: (logs, blocks, end)) }
            engine = e
            phase = practice ? "practice" : "main"
        }
        engine = nil
        return result
    }

    private func submit(_ api: API, _ logs: [NBackTrialLog], _ blocks: [NBackBlockLog], _ end: CFTimeInterval) async {
        var clock = clockStart ?? DBClock()
        let endClock = await DBClock.measure(api)
        var clockInfo: [String: Any] = ["offset_s": clock.offset, "rtt_ms": clock.rtt * 1000, "media_to_wall_s": clock.mediaToWall]
        if let endClock {
            clockInfo["offset_end_s"] = endClock.offset
            clockInfo["rtt_end_ms"] = endClock.rtt * 1000
            clockInfo["drift_ms"] = (endClock.offset + endClock.mediaToWall - clock.offset - clock.mediaToWall) * 1000
            if endClock.rtt < clock.rtt {
                clock = DBClock(offset: endClock.offset, rtt: endClock.rtt, mediaToWall: endClock.mediaToWall)
            }
        }
        clockInfo["used"] = clock.rtt * 1000
        clockInfo["frame_misses"] = logs.filter { $0.onsetLate }.count
        clockInfo["max_fps"] = UIScreen.main.maximumFramesPerSecond
        let trials: [[String: Any]] = logs.map { $0.json(clock) }
        var design = config.raw
        design["kind"] = "nback"
        design["seed"] = start["seed"]
        design["n_stim"] = config.nStim
        design["soa_ms"] = config.soaMs
        design["blocks"] = blocks.map { $0.json(clock) }
        design["end"] = clock.epoch(end)
        do {
            let body: [String: Any] = ["p_id": id, "p_trials": trials, "p_clock": clockInfo, "p_design": design]
            let d = try await api.rpc("app_eeg_task_submit", json: body)
            status = (try JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
            phase = "results"
            say(NBackRunView.spoken(status))
            await pollEEG(api)
        } catch {
            self.error = APIError.describe(error)
            phase = "failed"
        }
    }

    private func pollEEG(_ api: API) async {
        guard withEEG else { return }
        for _ in 0..<90 {
            let s = status["eeg_status"] as? String ?? ""
            if s == "done" || s == "failed" || s == "none" { return }
            try? await Task.sleep(for: .seconds(2))
            if let d = try? await api.rpc("app_eeg_task_status", json: ["p_id": id]),
               let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
                status = o
            }
        }
    }

    static func spoken(_ s: [String: Any]) -> String {
        var parts = ["N-back done."]
        let beh = s["behavior"] as? [String: Any] ?? [:]
        if let acc = EEGView.num(beh["accuracy"]) {
            parts.append(String(format: "Accuracy %.0f percent.", acc * 100))
        }
        return parts.joined(separator: " ")
    }
}
