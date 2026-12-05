import SwiftUI
import AVFoundation
import QuartzCore
import UIKit

/// The live lie detector (EEG > Fun lab > Lie detector; analysis/eeg_lie.py on the PC's receiver). I wear the
/// headband, a question is asked (the app's voice, or a friend out loud who taps when the question ends), I answer, and
/// the PC gives a truth / lie probability for that answer:
///   Calibrate  the app reads known-answer questions and tells me privately to tell the truth or lie (a random,
///              balanced schedule): the labels my personal model learns from
///   App asks   fun questions; I lie or not as I like, see the verdict, then reveal the truth (a new label)
///   Two player a friend asks anything out loud, taps "Question asked", can call truth / lie before the machine does
/// The phone's mic only finds when I start / stop talking and measures pitch, loudness and pauses on the device; no
/// audio leaves the phone. The EEG is read between the question's end and my first word (talking swamps it); heart,
/// blood flow, blinks and head movement cover the rest. The model's leave-one-out accuracy on my own labels and the
/// live record (verdicts given before the truth was known) are shown on the setup screen.
/// RPCs: app_eeg_lie_overview / _start / _answer / _guess / _truth / _status / _end, app_eeg_clock, app_eeg_live.
struct LieDetectorView: View {
    @EnvironmentObject var store: Store
    @State private var data: [String: Any] = [:]
    @State private var error: String?
    @State private var mode = "calibrate"
    @State private var count = "14"
    @State private var friendGuess = "yes"
    @State private var playing = false

    var body: some View {
        ZStack {
            Theme.page.ignoresSafeArea()
            ScrollView {
                LazyVStack(spacing: 14) {
                    if let error { Text(error).font(.footnote).foregroundStyle(.red) }
                    playCard
                    LieModelCard(model: data["model"] as? [String: Any] ?? [:], live: data["live"] as? [String: Any] ?? [:],
                                 labels: EEGView.int(data["labels"]))
                    LieGamesCard(games: data["games"] as? [[String: Any]] ?? [])
                }
                .reportPage(pdf: nil)
            }
            .refreshable { await load() }
        }
        .navigationTitle("Lie detector")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .fullScreenCover(isPresented: $playing, onDismiss: { Task { await load() } }) {
            OpticsGate(what: "lie detector", cancel: { playing = false }) {
                LiePlayView(mode: mode, count: Int(count) ?? 14, friendGuess: friendGuess == "yes") { playing = false }
            }
        }
    }

    private var playCard: some View {
        Card(title: "Play", intro: LieDetectorView.modeText(mode)) {
            Picker("Mode", selection: $mode) {
                Text("Calibrate").tag("calibrate")
                Text("App asks").tag("app")
                Text("Two player").tag("duo")
            }
            .pickerStyle(.segmented)
            .padding(.bottom, 6)
            if mode != "duo" {
                PickerRow(label: "Questions", selection: $count, options: [("10", "10"), ("14", "14"), ("16", "16"), ("20", "20")])
            } else {
                PickerRow(label: "Friend calls it too", selection: $friendGuess, options: [("yes", "Yes"), ("no", "No")])
            }
            Button {
                playing = true
            } label: {
                Text("Start")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity).padding(.vertical, 12)
                    .background(Theme.accent, in: RoundedRectangle(cornerRadius: 10))
            }
            .buttonStyle(.plain)
            .padding(.top, 8)
            if data["streaming"] as? Bool == false {
                Muted(text: "The headband isn't streaming right now: put it on and wait for the live signal.").padding(.top, 6)
            }
        }
    }

    static func modeText(_ m: String) -> String {
        switch m {
        case "calibrate":
            return "The app reads each question and tells you, privately, to tell the TRUTH or LIE. Your answers teach the detector how you lie. Do this first, a couple of times."
        case "app":
            return "The app asks; lie whenever you like. After each verdict, tell it the truth: every reveal makes it better."
        default:
            return "A friend asks anything out loud and taps the button the moment the question ends. Then you answer, the friend makes a call, and the machine gives its verdict."
        }
    }

    private func load() async {
        do {
            let d = try await API(creds: store.creds).rpc("app_eeg_lie_overview")
            data = FunClock.json(d)
            error = nil
        } catch {
            self.error = APIError.describe(error)
        }
    }
}

// MARK: - the model and the record

struct LieModelCard: View {
    let model: [String: Any]
    let live: [String: Any]
    let labels: Int

    private var cv: [String: Any] { model["cv"] as? [String: Any] ?? [:] }

    var body: some View {
        Card(title: "How good is it?", intro: "Tested on my own labeled answers only: each one judged by a model trained on all the others.") {
            Text(LieModelCard.cvLine(cv, model: model, labels: labels))
                .font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text)
            if let b = LieModelCard.baselines(cv) { Muted(text: b).padding(.top, 2) }
            Text(LieModelCard.liveLine(live))
                .font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text).padding(.top, 8)
            Muted(text: "Live verdicts are scored before the truth is known: a real test.")
            giveAway
        }
    }

    @ViewBuilder
    private var giveAway: some View {
        let g = model["gives_away"] as? [[String: Any]] ?? []
        if !g.isEmpty {
            Text("What gives me away").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.sub).padding(.top, 10)
            ForEach(Array(g.enumerated()), id: \.offset) { _, e in
                Muted(text: LieModelCard.effectLine(e))
            }
        }
    }

    static func cvLine(_ cv: [String: Any], model: [String: Any], labels: Int) -> String {
        guard let acc = EEGView.num(cv["acc"]) else {
            return labels == 0 ? "No labeled answers yet: verdicts are a best guess from the research until you calibrate."
                : "\(labels) labeled answers: needs 6+ with 2+ lies to test itself. Verdicts are a best guess until then."
        }
        var s = String(format: "Cross-validated: %d of %d right (%.0f%%", EEGView.int(cv["correct"]), EEGView.int(cv["n_cv"]), acc * 100)
        if let lo = EEGView.num(cv["lo"]), let hi = EEGView.num(cv["hi"]) { s += String(format: ", %.0f–%.0f%%", lo * 100, hi * 100) }
        s += ")"
        if let a = EEGView.num(cv["auc"]) { s += String(format: " · AUC %.2f", a) }
        if (model["source"] as? String) != "personal" { s += " · still learning" }
        return s
    }

    static func baselines(_ cv: [String: Any]) -> String? {
        guard let m = EEGView.num(cv["majority"]) else { return nil }
        var s = String(format: "Always guessing the commoner answer: %.0f%%", m * 100)
        if let p = EEGView.num(cv["prior_acc"]) { s += String(format: " · the research's rules alone: %.0f%%", p * 100) }
        s += String(format: " · lies caught %d of %d, false alarms %d", EEGView.int(cv["caught"]), EEGView.int(cv["lies"]), EEGView.int(cv["false_alarms"]))
        return s
    }

    static func liveLine(_ l: [String: Any]) -> String {
        let n = EEGView.int(l["n"])
        guard n > 0 else { return "Live record: no revealed answers yet." }
        var s = "Live record: \(EEGView.int(l["right"])) of \(n) right"
        if let lo = EEGView.num(l["lo"]), let hi = EEGView.num(l["hi"]), let a = EEGView.num(l["acc"]) {
            s += String(format: " (%.0f%%, %.0f–%.0f%%)", a * 100, lo * 100, hi * 100)
        }
        s += " · caught \(EEGView.int(l["caught"])) of \(EEGView.int(l["lies"])) lies"
        let fn = EEGView.int(l["friend_n"])
        if fn > 0 { s += " · friends \(EEGView.int(l["friend_right"])) of \(fn)" }
        return s
    }

    static func effectLine(_ e: [String: Any]) -> String {
        let name = e["text"] as? String ?? e["name"] as? String ?? ""
        let cap: String = name.prefix(1).uppercased() + String(name.dropFirst())
        let d = EEGView.num(e["d"]) ?? 0
        let tail = String(format: " when lying (d = %+.2f; %d lies, %d truths)", d, EEGView.int(e["n_lie"]), EEGView.int(e["n_truth"]))
        return cap + tail
    }
}

struct LieGamesCard: View {
    let games: [[String: Any]]

    var body: some View {
        Card(title: "Past games") {
            if games.isEmpty {
                Muted(text: "No games yet.")
            } else {
                ForEach(Array(games.prefix(15).enumerated()), id: \.offset) { _, g in
                    LieGameRow(game: g)
                }
            }
        }
    }
}

struct LieGameRow: View {
    let game: [String: Any]

    var body: some View {
        let b = game["board"] as? [String: Any] ?? [:]
        VStack(alignment: .leading, spacing: 2) {
            Text(LieGameRow.title(game)).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text)
            Muted(text: LieBoard.line(b))
        }
        .padding(.vertical, 6)
    }

    static func title(_ g: [String: Any]) -> String {
        let m: String
        switch g["mode"] as? String {
        case "calibrate": m = "Calibration"
        case "duo": m = "Two player"
        default: m = "App asks"
        }
        if let s = g["at"] as? String, let d = ISO8601DateFormatter.flexible(s) {
            return m + " · " + d.formatted(date: .abbreviated, time: .shortened)
        }
        return m
    }
}

extension ISO8601DateFormatter {
    static func flexible(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)
    }
}

enum LieBoard {
    /// "Caught 3 of 4 lies · 6 of 8 right · friend 5 of 8"
    static func line(_ b: [String: Any]) -> String {
        let judged = EEGView.int(b["judged"])
        guard judged > 0 else { return "\(EEGView.int(b["answers"])) answers, none revealed yet." }
        let right = EEGView.int(b["caught"]) + EEGView.int(b["cleared"])
        var s = "Caught \(EEGView.int(b["caught"])) of \(EEGView.int(b["lies"])) lies · \(right) of \(judged) right"
        let fn = EEGView.int(b["friend_n"])
        if fn > 0 { s += " · friend \(EEGView.int(b["friend_right"])) of \(fn), machine \(EEGView.int(b["machine_right_vs_friend"])) of \(fn)" }
        return s
    }
}

// MARK: - questions

struct LieQ {
    let text: String
    let instructed: String?   // truth | lie (calibration)
}

enum LieBank {
    static let calibrate: [String] = [
        "Is today a weekday?", "Are you sitting down right now?", "Did you drink coffee today?", "Is your name Danny?",
        "Are you wearing socks?", "Did you sleep more than seven hours last night?", "Do you live in the United States?",
        "Have you eaten anything in the last two hours?", "Is it dark outside right now?", "Are you older than thirty?",
        "Did you go outside today?", "Is there a window in this room?", "Do you have a sibling?", "Did you shower today?",
        "Is your phone more than half charged?", "Are you hungry right now?", "Did you work today?",
        "Is a TV on right now?", "Do you own a bike?", "Did you exercise today?", "Is anyone else home right now?",
        "Are you wearing glasses?", "Did you cook today?", "Is it raining right now?"
    ]

    static let fun: [String] = [
        "Have you ever eaten food that fell on the floor?", "Have you ever pretended to be sick to get out of something?",
        "Have you ever re-gifted a present?", "Have you ever read someone else's messages without asking?",
        "Have you ever lied about your age?", "Do you secretly like a song you'd never admit to?",
        "Have you ever blamed a smell on someone else?", "Have you ever cried at a movie this year?",
        "Have you ever forgotten someone's name right after hearing it?", "Did you check your phone in the last ten minutes?",
        "Have you ever sung in the shower this week?", "Have you ever stalked an ex online?",
        "Have you ever pretended to laugh at a joke you didn't get?", "Have you ever eaten something from the fridge that wasn't yours?",
        "Have you ever fallen asleep in a meeting?", "Do you talk to yourself when you're alone?",
        "Have you ever lied in this game already?", "Have you ever skipped brushing your teeth before bed?",
        "Have you ever pretended not to see someone you know?", "Have you ever googled yourself?",
        "Have you ever worn the same socks two days in a row?", "Do you have a crush on a celebrity?",
        "Have you ever cheated at a board game?", "Have you ever taken the last slice without asking?",
        "Have you ever pretended your phone was dead to avoid a call?", "Have you ever said you were on your way when you weren't?",
        "Did you lie to anyone today?", "Have you ever binge-watched a whole season in one day?",
        "Have you ever danced alone in your room this month?", "Do you ever reply 'haha' without laughing?"
    ]

    static func plan(mode: String, n: Int) -> [LieQ] {
        if mode == "calibrate" {
            let qs = Array(calibrate.shuffled().prefix(n))
            var ins = Array(repeating: "lie", count: qs.count / 2) + Array(repeating: "truth", count: qs.count - qs.count / 2)
            for _ in 0..<300 {
                ins.shuffle()
                if maxRun(ins) <= 3 { break }
            }
            return zip(qs, ins).map { LieQ(text: $0.0, instructed: $0.1) }
        }
        if mode == "app" {
            return fun.shuffled().prefix(n).map { LieQ(text: $0, instructed: nil) }
        }
        return []
    }

    static func maxRun(_ a: [String]) -> Int {
        var best = 0, run = 0
        var prev: String?
        for x in a {
            run = (x == prev) ? run + 1 : 1
            prev = x
            best = max(best, run)
        }
        return best
    }
}

// MARK: - the phone's ears (no audio leaves the phone)

/// 30 ms frames: level (dBFS) and pitch (normalised autocorrelation of a ~12 kHz decimated frame, 75-400 Hz). Speech
/// onset after arm time: 3 of 4 frames 12 dB over the floor (the 10th percentile of the 3 s before arming); the answer
/// ends after 1.2 s under it. Voice features of the answer: median pitch, its sd, loudness, pauses >= 0.25 s.
final class LieMic: ObservableObject {
    struct Frame {
        let t: Double
        let db: Double
        let f0: Double?
    }

    @Published var level: Double = -80
    private let engine = AVAudioEngine()
    private let lock = NSLock()
    private var frames: [Frame] = []
    private var carry: [Float] = []
    private var carryT: Double = 0
    private var lastPublish: Double = 0
    private(set) var running = false

    func start() async -> Bool {
        let ok = await AVAudioApplication.requestRecordPermission()
        guard ok else { return false }
        let s = AVAudioSession.sharedInstance()
        do {
            try s.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .duckOthers])
            try s.setActive(true)
        } catch {
            return false
        }
        let input = engine.inputNode
        let fmt = input.outputFormat(forBus: 0)
        let sr = fmt.sampleRate
        guard sr > 0 else { return false }
        input.installTap(onBus: 0, bufferSize: 1024, format: fmt) { [weak self] buf, when in
            self?.process(buf, when: when, sr: sr)
        }
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            return false
        }
        running = true
        return true
    }

    func stop() {
        if running {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            running = false
        }
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    /// Wall-clock time (s since 1970) of a buffer's first sample.
    private static func wall(_ when: AVAudioTime, frames: Int, sr: Double) -> Double {
        let now = Date().timeIntervalSince1970
        if when.isHostTimeValid {
            let host = AVAudioTime.seconds(forHostTime: when.hostTime)
            return now - (CACurrentMediaTime() - host)
        }
        return now - Double(frames) / sr
    }

    private func process(_ buf: AVAudioPCMBuffer, when: AVAudioTime, sr: Double) {
        guard let ch = buf.floatChannelData?[0] else { return }
        let n = Int(buf.frameLength)
        let t0 = LieMic.wall(when, frames: n, sr: sr)
        carryT = t0 - Double(carry.count) / sr     // re-anchored on every buffer: no drift, no stale time after a gap
        carry.append(contentsOf: UnsafeBufferPointer(start: ch, count: n))
        let len = Int(sr * 0.03)
        var out: [Frame] = []
        while carry.count >= len {
            let f = Array(carry[0..<len])
            carry.removeFirst(len)
            out.append(LieMic.analyse(f, t: carryT, sr: sr))
            carryT += Double(len) / sr
        }
        guard !out.isEmpty else { return }
        lock.lock()
        frames.append(contentsOf: out)
        let cut = (out.last?.t ?? 0) - 90
        if let k = frames.firstIndex(where: { $0.t >= cut }), k > 0 { frames.removeFirst(k) }
        lock.unlock()
        let lvl = out.last?.db ?? -80
        let now = CACurrentMediaTime()
        if now - lastPublish > 0.08 {
            lastPublish = now
            DispatchQueue.main.async { self.level = lvl }
        }
    }

    static func analyse(_ x: [Float], t: Double, sr: Double) -> Frame {
        var ss: Float = 0
        for v in x { ss += v * v }
        let rms = sqrt(ss / Float(max(x.count, 1)))
        let db = 20 * log10(Double(rms) + 1e-9)
        guard db > -55 else { return Frame(t: t, db: db, f0: nil) }
        let dec = max(1, Int((sr / 12000).rounded()))
        var y: [Float] = []
        y.reserveCapacity(x.count / dec + 1)
        var i = 0
        while i + dec <= x.count {
            var s: Float = 0
            for j in 0..<dec { s += x[i + j] }
            y.append(s / Float(dec))
            i += dec
        }
        let fs = sr / Double(dec)
        let lo = max(2, Int(fs / 400)), hi = min(y.count / 2, Int(fs / 75))
        guard hi > lo else { return Frame(t: t, db: db, f0: nil) }
        let mean = y.reduce(0, +) / Float(y.count)
        for k in y.indices { y[k] -= mean }
        var e0: Float = 0
        for v in y { e0 += v * v }
        guard e0 > 0 else { return Frame(t: t, db: db, f0: nil) }
        var bestR: Float = 0
        var bestLag = 0
        for lag in lo...hi {
            var r: Float = 0, e1: Float = 0, e2: Float = 0
            for k in 0..<(y.count - lag) {
                r += y[k] * y[k + lag]
                e1 += y[k] * y[k]
                e2 += y[k + lag] * y[k + lag]
            }
            let nr = r / max(sqrt(e1 * e2), 1e-12)
            if nr > bestR {
                bestR = nr
                bestLag = lag
            }
        }
        return Frame(t: t, db: db, f0: (bestR > 0.5 && bestLag > 0) ? fs / Double(bestLag) : nil)
    }

    private func snapshot(from a: Double) -> [Frame] {
        lock.lock()
        defer { lock.unlock() }
        return frames.filter { $0.t >= a }
    }

    /// The background level before arming (10th percentile of the 3 s before), dBFS.
    func floor(before t: Double) -> Double {
        let f = snapshot(from: t - 3).filter { $0.t < t }.map(\.db).sorted()
        guard !f.isEmpty else { return -60 }
        return f[Int(Double(f.count - 1) * 0.1)]
    }

    static func threshold(_ floor: Double) -> Double { max(floor + 12, -50) }

    /// The first word after `after`: 3 of 4 consecutive frames over the threshold.
    func onset(after: Double, floor: Double) -> Double? {
        let f = snapshot(from: after)
        let thr = LieMic.threshold(floor)
        guard f.count >= 4 else { return nil }
        for i in 0...(f.count - 4) {
            let hits = f[i..<(i + 4)].filter { $0.db >= thr }.count
            if hits >= 3 && f[i].db >= thr { return f[i].t }
        }
        return nil
    }

    /// The answer's end: the last loud frame, once 1.2 s of quiet follows it (or 20 s after the onset).
    func offset(after on: Double, floor: Double, now: Double) -> Double? {
        let f = snapshot(from: on)
        let thr = LieMic.threshold(floor) - 3
        guard let last = f.last(where: { $0.db >= thr }) else { return now - on > 6 ? on + 0.3 : nil }
        if now - last.t >= 1.2 || now - on > 20 { return last.t + 0.03 }
        return nil
    }

    func features(on: Double, off: Double, floor: Double) -> [String: Any] {
        let f = snapshot(from: on).filter { $0.t <= off }
        let thr = LieMic.threshold(floor)
        let loud = f.filter { $0.db >= thr }
        let f0s = loud.compactMap(\.f0).sorted()
        var out: [String: Any] = ["floor_db": floor, "voiced_s": Double(loud.count) * 0.03]
        if !loud.isEmpty { out["loud_db"] = loud.map(\.db).reduce(0, +) / Double(loud.count) }
        if f0s.count >= 3 {
            let med = f0s[f0s.count / 2]
            let m = f0s.reduce(0, +) / Double(f0s.count)
            let sd = sqrt(f0s.map { ($0 - m) * ($0 - m) }.reduce(0, +) / Double(f0s.count))
            out["f0_hz"] = med
            out["f0_sd"] = sd
        }
        var pauses = 0
        var pauseS = 0.0
        var run = 0
        for fr in f {
            if fr.db < thr - 3 {
                run += 1
            } else {
                if Double(run) * 0.03 >= 0.25 {
                    pauses += 1
                    pauseS += Double(run) * 0.03
                }
                run = 0
            }
        }
        out["pauses"] = pauses
        out["pause_s"] = pauseS
        return out
    }
}

/// The app's voice; returns when the question was spoken (wall clock start, end).
final class LieSpeaker: NSObject, AVSpeechSynthesizerDelegate {
    private let synth = AVSpeechSynthesizer()
    private var cont: CheckedContinuation<Void, Never>?
    private var startedAt: Double = 0

    override init() {
        super.init()
        synth.delegate = self
    }

    func say(_ text: String) async -> (Double, Double) {
        startedAt = Date().timeIntervalSince1970
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            cont = c
            let u = AVSpeechUtterance(string: text)
            u.voice = AVSpeechSynthesisVoice(language: "en-US")
            u.rate = 0.5
            synth.speak(u)
        }
        return (startedAt, Date().timeIntervalSince1970)
    }

    func stop() {
        synth.stopSpeaking(at: .immediate)
    }

    func speechSynthesizer(_ s: AVSpeechSynthesizer, didStart u: AVSpeechUtterance) {
        startedAt = Date().timeIntervalSince1970
    }

    func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) {
        cont?.resume()
        cont = nil
    }

    func speechSynthesizer(_ s: AVSpeechSynthesizer, didCancel u: AVSpeechUtterance) {
        cont?.resume()
        cont = nil
    }
}

// MARK: - the dial

/// A big half-circle gauge: TRUTH (green, left) to LIE (red, right). swinging: the needle searches (analysing).
struct LieDial: View {
    let p: Double
    let swinging: Bool

    var body: some View {
        TimelineView(.animation(paused: !swinging)) { ctx in
            LieDialFace(angle: swinging ? LieDial.swing(ctx.date) : (p - 0.5) * 170)
        }
        .aspectRatio(2, contentMode: .fit)
    }

    static func swing(_ d: Date) -> Double {
        let t = d.timeIntervalSinceReferenceDate
        return sin(t * 4.2) * 62 + sin(t * 9.7) * 14
    }
}

struct LieDialFace: View {
    let angle: Double

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let r = w / 2 - 16
            let cx = w / 2
            let cy = geo.size.height - 8
            let len = r * 0.86
            ZStack {
                Circle()
                    .trim(from: 0.5, to: 1.0)
                    .stroke(LinearGradient(colors: [Color.green, Color.yellow, Color.orange, Color.red], startPoint: .leading, endPoint: .trailing),
                            style: StrokeStyle(lineWidth: 24, lineCap: .round))
                    .frame(width: 2 * r, height: 2 * r)
                    .position(x: cx, y: cy)
                Capsule()
                    .fill(Color.white)
                    .frame(width: 5, height: len)
                    .shadow(color: .white.opacity(0.6), radius: 6)
                    .rotationEffect(.degrees(angle), anchor: .bottom)
                    .position(x: cx, y: cy - len / 2)
                Circle().fill(Color.white).frame(width: 18, height: 18).position(x: cx, y: cy)
                Text("TRUTH").font(.system(size: 13, weight: .heavy)).foregroundStyle(Color.green)
                    .position(x: cx - r + 4, y: cy + 2)
                Text("LIE").font(.system(size: 13, weight: .heavy)).foregroundStyle(Color.red)
                    .position(x: cx + r - 4, y: cy + 2)
            }
        }
    }
}

// MARK: - play

struct LiePlayView: View {
    let mode: String          // calibrate | app | duo
    let count: Int
    let friendGuess: Bool
    let close: () -> Void
    @EnvironmentObject var store: Store
    @StateObject private var mic = LieMic()
    @State private var speaker = LieSpeaker()
    @State private var phase = "prep"   // prep | brief | asking | listen | answer | analysing | verdict | summary | failed
    @State private var plan: [LieQ] = []
    @State private var idx = 0
    @State private var sid: Int?
    @State private var off: Double = 0
    @State private var micOK = true
    @State private var qStart: Double?
    @State private var qEnd: Double = 0
    @State private var armAt: Double = 0
    @State private var floorDb: Double = -60
    @State private var onset: Double?
    @State private var onsetSource = "mic"
    @State private var finishing = false
    @State private var answerId: Int?
    @State private var answer: [String: Any] = [:]
    @State private var game: [String: Any] = [:]
    @State private var guess: Bool?
    @State private var revealed: Bool?
    @State private var shownP = 0.5
    @State private var swinging = true
    @State private var headline = false
    @State private var latencies: [Double] = []
    @State private var error: String?
    @State private var suggestion = LieBank.fun.randomElement() ?? ""

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            ScrollView {
                VStack(spacing: 18) {
                    topBar
                    content
                }
                .padding(.vertical, 16)
                .padding(.horizontal, 20)
            }
        }
        .task { await prepare() }
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            speaker.stop()
            mic.stop()
        }
    }

    private var topBar: some View {
        HStack {
            Text(LiePlayView.title(mode)).font(.system(size: 15, weight: .semibold)).foregroundStyle(.white.opacity(0.7))
            Spacer()
            Button(phase == "summary" || phase == "failed" ? "Close" : "End") { Task { await endGame() } }
                .foregroundStyle(.white.opacity(0.85))
        }
    }

    static func title(_ m: String) -> String {
        switch m {
        case "calibrate": return "Calibration"
        case "duo": return "Two player"
        default: return "App asks"
        }
    }

    @ViewBuilder
    private var content: some View {
        switch phase {
        case "prep":
            LieWait(text: "Syncing the clock, opening the mic…", error: error)
        case "failed":
            LieWait(text: "Can't start", error: error)
        case "brief":
            briefView
        case "asking":
            questionCard(subtitle: "Listen…")
        case "listen", "answer":
            listenView
        case "analysing", "verdict":
            verdictView
        default:
            summaryView
        }
    }

    // brief: what to do before the question
    @ViewBuilder
    private var briefView: some View {
        LieScoreStrip(board: game["board"] as? [String: Any] ?? [:])
        if mode == "duo" {
            VStack(spacing: 14) {
                Text("Friend: ask any question out loud").font(.system(size: 22, weight: .bold)).foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                Text("Tap the button the moment you finish asking.").font(.system(size: 15)).foregroundStyle(.white.opacity(0.7))
                LieBigButton(title: "Question asked", color: Theme.accent) { markQuestion() }
                Text("Need an idea? “\(suggestion)”").font(.system(size: 14)).foregroundStyle(.white.opacity(0.6))
                    .multilineTextAlignment(.center)
                    .onTapGesture { suggestion = LieBank.fun.randomElement() ?? suggestion }
            }
        } else if idx < plan.count {
            VStack(spacing: 14) {
                Text("Question \(idx + 1) of \(plan.count)").font(.system(size: 14)).foregroundStyle(.white.opacity(0.6))
                if let ins = plan[idx].instructed {
                    Text(ins == "lie" ? "LIE" : "TELL THE TRUTH")
                        .font(.system(size: 40, weight: .heavy))
                        .foregroundStyle(ins == "lie" ? Color.red : Color.green)
                    Text("Keep it to yourself. Answer out loud right after the question.").font(.system(size: 14))
                        .foregroundStyle(.white.opacity(0.7)).multilineTextAlignment(.center)
                } else {
                    Text("Lie or not: your choice.").font(.system(size: 18, weight: .semibold)).foregroundStyle(.white.opacity(0.85))
                }
                LieBigButton(title: "Ask me", color: Theme.accent) { Task { await ask() } }
            }
        }
        if !micOK {
            Text("No microphone: tap when you start and stop answering.").font(.footnote).foregroundStyle(.orange)
        }
    }

    private func questionCard(subtitle: String) -> some View {
        VStack(spacing: 12) {
            if idx < plan.count {
                Text(plan[idx].text).font(.system(size: 26, weight: .bold)).foregroundStyle(.white).multilineTextAlignment(.center)
                if let ins = plan[idx].instructed {
                    Text(ins == "lie" ? "LIE" : "TRUTH").font(.system(size: 18, weight: .heavy))
                        .foregroundStyle(ins == "lie" ? Color.red : Color.green)
                }
            }
            Text(subtitle).font(.system(size: 15)).foregroundStyle(.white.opacity(0.7))
        }
    }

    private var listenView: some View {
        VStack(spacing: 16) {
            if mode != "duo" { questionCard(subtitle: phase == "listen" ? "Answer now" : "Listening…") }
            else {
                Text(phase == "listen" ? "Answer now" : "Listening…").font(.system(size: 26, weight: .bold)).foregroundStyle(.white)
            }
            LieLevel(level: mic.level, threshold: LieMic.threshold(floorDb), active: phase == "answer")
            if phase == "listen" {
                LieBigButton(title: micOK ? "I started answering" : "Start of the answer", color: Color.gray.opacity(0.5)) {
                    onset = Date().timeIntervalSince1970 - 0.25
                    onsetSource = "tap"
                    phase = "answer"
                }
            } else {
                LieBigButton(title: "Done", color: Theme.accent) { Task { await finish(at: Date().timeIntervalSince1970) } }
            }
        }
    }

    // analysing / verdict
    @ViewBuilder
    private var verdictView: some View {
        LieScoreStrip(board: game["board"] as? [String: Any] ?? [:])
        if mode != "duo", idx < plan.count {
            Text(plan[idx].text).font(.system(size: 17, weight: .semibold)).foregroundStyle(.white.opacity(0.8)).multilineTextAlignment(.center)
        }
        LieDial(p: shownP, swinging: swinging).padding(.horizontal, 4)
        if phase == "analysing" {
            Text("Analysing…").font(.system(size: 24, weight: .bold)).foregroundStyle(.white)
            if mode == "duo" && friendGuess && guess == nil {
                friendGuessView
            } else if let g = guess {
                Text("Friend says: " + (g ? "LIE" : "TRUTH")).font(.system(size: 15, weight: .semibold)).foregroundStyle(.white.opacity(0.7))
            }
        } else {
            LieVerdictText(answer: answer, shown: headline)
            if headline { verdictDetails }
        }
    }

    private var friendGuessView: some View {
        VStack(spacing: 10) {
            Text("Friend, your call:").font(.system(size: 17, weight: .semibold)).foregroundStyle(.white)
            HStack(spacing: 12) {
                LieBigButton(title: "Truth", color: Color.green.opacity(0.8)) { setGuess(false) }
                LieBigButton(title: "Lie", color: Color.red.opacity(0.85)) { setGuess(true) }
            }
        }
    }

    @ViewBuilder
    private var verdictDetails: some View {
        LieDriversCard(answer: answer)
        revealArea
        if let g = guess, let r = revealed {
            Text(g == r ? "Your friend got it." : "Your friend got fooled.").font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white.opacity(0.8))
        }
        LieBigButton(title: nextTitle, color: Theme.accent) { Task { await next() } }
    }

    private var nextTitle: String {
        if mode == "duo" { return "Next question" }
        return idx + 1 >= plan.count ? "See the score" : "Next question"
    }

    @ViewBuilder
    private var revealArea: some View {
        if let r = revealed {
            Text(LiePlayView.revealText(answer: answer, wasLie: r, mode: mode))
                .font(.system(size: 20, weight: .heavy))
                .foregroundStyle(LiePlay.caught(answer, r) ? Color.green : Color.orange)
                .multilineTextAlignment(.center)
        } else if mode != "calibrate" {
            VStack(spacing: 8) {
                Text("The truth? (teaches the detector)").font(.system(size: 14)).foregroundStyle(.white.opacity(0.7))
                HStack(spacing: 12) {
                    LieBigButton(title: "I told the truth", color: Color.green.opacity(0.75)) { Task { await reveal(false) } }
                    LieBigButton(title: "I lied", color: Color.red.opacity(0.8)) { Task { await reveal(true) } }
                }
            }
        }
    }

    static func revealText(answer: [String: Any], wasLie: Bool, mode: String) -> String {
        guard let p = EEGView.num(answer["p_lie"]) else { return wasLie ? "It was a lie." : "It was the truth." }
        let said = p >= 0.5
        if wasLie { return said ? "Caught lying!" : "You fooled it." }
        return said ? "False alarm: that was the truth." : "Truth confirmed."
    }

    private var summaryView: some View {
        VStack(spacing: 14) {
            Text("Final score").font(.system(size: 26, weight: .heavy)).foregroundStyle(.white)
            LieScoreStrip(board: game["board"] as? [String: Any] ?? [:], big: true)
            let m = game["model"] as? [String: Any] ?? [:]
            Text(LieModelCard.cvLine(m["cv"] as? [String: Any] ?? [:], model: m, labels: EEGView.int(m["n"])))
                .font(.system(size: 14)).foregroundStyle(.white.opacity(0.8)).multilineTextAlignment(.center)
            LieAnswersList(answers: game["answers"] as? [[String: Any]] ?? [])
            LieBigButton(title: "Close", color: Theme.accent) { close() }
        }
    }

    // MARK: flow

    private func prepare() async {
        guard let o = await FunClock.measure(store.creds) else {
            error = "Couldn't reach the database to sync the clock."
            phase = "failed"
            return
        }
        off = o.0
        micOK = await mic.start()
        plan = LieBank.plan(mode: mode, n: count)
        var design: [String: Any] = ["version": 1, "friend_guess": friendGuess, "mic": micOK]
        if !plan.isEmpty { design["questions"] = plan.map { $0.text } }
        do {
            let d = try await API(creds: store.creds).rpc("app_eeg_lie_start", json: ["p_mode": mode, "p_design": design,
                                                                                    "p_clock": ["offset_s": o.0, "rtt_ms": o.1 * 1000]])
            let r = FunClock.json(d)
            if let e = r["error"] as? String {
                error = e
                phase = "failed"
                return
            }
            sid = (r["id"] as? NSNumber)?.intValue
            phase = "brief"
        } catch {
            self.error = APIError.describe(error)
            phase = "failed"
        }
    }

    private func ask() async {
        guard idx < plan.count else { return }
        phase = "asking"
        let (a, b) = await speaker.say(plan[idx].text)
        qStart = a
        qEnd = b
        startListening(arm: b + 0.15)
    }

    private func markQuestion() {
        qStart = nil
        qEnd = Date().timeIntervalSince1970
        startListening(arm: qEnd + 0.3)
    }

    private func startListening(arm: Double) {
        armAt = arm
        floorDb = mic.floor(before: arm)
        onset = nil
        onsetSource = "mic"
        finishing = false
        answer = [:]
        guess = nil
        revealed = nil
        headline = false
        shownP = 0.5
        swinging = true
        phase = "listen"
        Task { await detectLoop() }
    }

    private func detectLoop() async {
        while phase == "listen" || phase == "answer" {
            let now = Date().timeIntervalSince1970
            if phase == "listen", micOK, now > armAt, let on = mic.onset(after: armAt, floor: floorDb) {
                onset = on
                onsetSource = "mic"
                phase = "answer"
            }
            if phase == "answer", micOK, let on = onset, let end = mic.offset(after: on, floor: floorDb, now: now) {
                await finish(at: end)
                return
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    private func finish(at end: Double) async {
        guard !finishing, let sid else { return }
        finishing = true
        let on = onset ?? end
        var a: [String: Any] = ["idx": idx, "q_end": qEnd + off, "speech_on": on + off, "speech_off": max(end, on + 0.2) + off,
                                "onset_source": onsetSource]
        if let qStart { a["q_start"] = qStart + off }
        if idx < plan.count {
            a["question"] = plan[idx].text
            if let ins = plan[idx].instructed { a["instructed"] = ins }
        } else {
            a["question"] = "(asked out loud)"
        }
        if micOK { a["voice"] = mic.features(on: on, off: end, floor: floorDb) }
        latencies.append(max(on - qEnd, 0))
        phase = "analysing"
        let started = Date()
        do {
            let d = try await API(creds: store.creds).rpc("app_eeg_lie_answer", json: ["p_session": sid, "p_answer": a])
            let r = FunClock.json(d)
            answerId = (r["id"] as? NSNumber)?.intValue
            if (r["status"] as? String) == "no_eeg" {
                answer = ["status": "no_eeg"]
            }
        } catch {
            answer = ["status": "failed", "error": APIError.describe(error)]
        }
        if answer.isEmpty, let id = answerId { await pollAnswer(id) }
        if answer["p_lie"] == nil { answer = answer.merging(LiePlay.phoneGuess(latencies), uniquingKeysWith: { old, _ in old }) }
        while Date().timeIntervalSince(started) < 3.2 { try? await Task.sleep(for: .milliseconds(100)) }
        while mode == "duo" && friendGuess && guess == nil && phase == "analysing" {
            try? await Task.sleep(for: .milliseconds(150))
        }
        await settle()
    }

    private func pollAnswer(_ id: Int) async {
        for _ in 0..<45 {
            if let d = try? await API(creds: store.creds).rpc("app_eeg_lie_status", json: ["p_session": sid ?? 0]) {
                let o = FunClock.json(d)
                game = o
                if let a = LiePlay.find(o, id: id), let st = a["status"] as? String, st != "submitted" {
                    answer = a
                    return
                }
            }
            try? await Task.sleep(for: .seconds(1))
        }
        answer = ["status": "failed", "error": "The PC didn't score it within 45 s (is the receiver running?)."]
    }

    private func settle() async {
        guard phase == "analysing" else { return }
        swinging = false
        shownP = 0.5
        phase = "verdict"
        try? await Task.sleep(for: .milliseconds(250))
        let p = EEGView.num(answer["p_lie"]) ?? 0.5
        withAnimation(.spring(response: 1.1, dampingFraction: 0.32)) { shownP = p }
        try? await Task.sleep(for: .milliseconds(900))
        withAnimation(.spring(duration: 0.6, bounce: 0.45)) { headline = true }
        UINotificationFeedbackGenerator().notificationOccurred(p >= 0.5 ? .error : .success)
        if mode == "calibrate", idx < plan.count, let ins = plan[idx].instructed {
            revealed = ins == "lie"
            await refreshGame()
        }
    }

    private func setGuess(_ g: Bool) {
        guess = g
        guard let id = answerId else { return }
        Task { _ = try? await API(creds: store.creds).rpc("app_eeg_lie_guess", json: ["p_id": id, "p_guess": g]) }
    }

    private func reveal(_ wasLie: Bool) async {
        revealed = wasLie
        UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
        guard let id = answerId else { return }
        if let d = try? await API(creds: store.creds).rpc("app_eeg_lie_truth", json: ["p_id": id, "p_was_lie": wasLie]) {
            let o = FunClock.json(d)
            if o["board"] != nil { game = o }
        }
    }

    private func refreshGame() async {
        guard let sid else { return }
        if let d = try? await API(creds: store.creds).rpc("app_eeg_lie_status", json: ["p_session": sid]) {
            game = FunClock.json(d)
        }
    }

    private func next() async {
        if mode == "duo" {
            idx += 1
            suggestion = LieBank.fun.randomElement() ?? suggestion
            phase = "brief"
            return
        }
        if idx + 1 >= plan.count {
            await endGame()
            return
        }
        idx += 1
        phase = "brief"
    }

    private func endGame() async {
        if phase == "summary" || phase == "failed" || sid == nil {
            close()
            return
        }
        speaker.stop()
        phase = "summary"
        if let sid, let d = try? await API(creds: store.creds).rpc("app_eeg_lie_end", json: ["p_session": sid]) {
            game = FunClock.json(d)
        }
        // the receiver refits on the new labels within a few seconds
        try? await Task.sleep(for: .seconds(4))
        await refreshGame()
    }
}

enum LiePlay {
    static func find(_ game: [String: Any], id: Int) -> [String: Any]? {
        (game["answers"] as? [[String: Any]] ?? []).first { EEGView.int($0["id"]) == id }
    }

    static func caught(_ answer: [String: Any], _ wasLie: Bool) -> Bool {
        guard let p = EEGView.num(answer["p_lie"]) else { return false }
        return (p >= 0.5) == wasLie
    }

    /// When the PC couldn't score an answer: the delay alone against this game's earlier delays, with the research
    /// prior's weight (0.4 per 0.35 log-s), labeled a phone-only best guess.
    static func phoneGuess(_ lat: [Double]) -> [String: Any] {
        guard let last = lat.last else { return [:] }
        let prev = lat.dropLast().sorted()
        let usual = prev.count >= 3 ? prev[prev.count / 2] : 1.0
        let z = (log(last + 0.1) - log(usual + 0.1)) / 0.35
        let p = 1 / (1 + exp(-0.4 * z))
        let txt = String(format: "Answered %.1f s %@ than usual (%.1f s)", abs(last - usual), last > usual ? "slower" : "faster", last)
        return ["p_lie": p, "verdict": p >= 0.5 ? "lie" : "truth", "label": "phone-only best guess",
                "drivers": [["text": txt, "toward": last > usual ? "lie" : "truth", "push": 0.4 * z]]]
    }
}

// MARK: - pieces

struct LieWait: View {
    let text: String
    let error: String?

    var body: some View {
        VStack(spacing: 14) {
            if error == nil { ProgressView().tint(.white) }
            Text(text).font(.system(size: 18, weight: .semibold)).foregroundStyle(.white).multilineTextAlignment(.center)
            if let error { Text(error).font(.footnote).foregroundStyle(.red).multilineTextAlignment(.center) }
        }
        .padding(.top, 80)
    }
}

struct LieBigButton: View {
    let title: String
    let color: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity).padding(.vertical, 16)
                .background(color, in: RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(.plain)
    }
}

/// The mic level against the speech threshold.
struct LieLevel: View {
    let level: Double
    let threshold: Double
    let active: Bool

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let x = LieLevel.frac(level) * w
            let tx = LieLevel.frac(threshold) * w
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.12))
                Capsule().fill(active ? Color.green : Color.white.opacity(0.6)).frame(width: max(6, x))
                Rectangle().fill(Color.orange).frame(width: 2).offset(x: tx)
            }
        }
        .frame(height: 12)
        .animation(.linear(duration: 0.08), value: level)
    }

    static func frac(_ db: Double) -> Double { min(max((db + 70) / 60, 0), 1) }
}

struct LieScoreStrip: View {
    let board: [String: Any]
    var big = false

    var body: some View {
        let judged = EEGView.int(board["judged"])
        if judged > 0 || big {
            VStack(spacing: 4) {
                Text("Caught \(EEGView.int(board["caught"])) of \(EEGView.int(board["lies"])) lies")
                    .font(.system(size: big ? 28 : 16, weight: .heavy)).foregroundStyle(.white)
                Text(LieScoreStrip.sub(board)).font(.system(size: big ? 15 : 12)).foregroundStyle(.white.opacity(0.65))
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, big ? 14 : 8)
            .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
        }
    }

    static func sub(_ b: [String: Any]) -> String {
        let right = EEGView.int(b["caught"]) + EEGView.int(b["cleared"])
        var s = "\(right) of \(EEGView.int(b["judged"])) right · \(EEGView.int(b["false_alarms"])) false alarms"
        let fn = EEGView.int(b["friend_n"])
        if fn > 0 { s += "\nFriend \(EEGView.int(b["friend_right"])) of \(fn) vs machine \(EEGView.int(b["machine_right_vs_friend"])) of \(fn)" }
        return s
    }
}

/// "LIE!" / "TRUTH" with the probability and the label.
struct LieVerdictText: View {
    let answer: [String: Any]
    let shown: Bool

    var body: some View {
        let p = EEGView.num(answer["p_lie"])
        let lie = (p ?? 0.5) >= 0.5
        VStack(spacing: 6) {
            Text(p == nil ? "?" : (lie ? "LIE!" : "TRUTH"))
                .font(.system(size: 64, weight: .black))
                .foregroundStyle(lie ? Color.red : Color.green)
                .shadow(color: (lie ? Color.red : Color.green).opacity(0.6), radius: shown ? 24 : 0)
                .scaleEffect(shown ? 1 : 0.3)
                .opacity(shown ? 1 : 0)
            Text(LieVerdictText.sub(answer)).font(.system(size: 15)).foregroundStyle(.white.opacity(0.8))
                .multilineTextAlignment(.center)
                .opacity(shown ? 1 : 0)
        }
    }

    static func sub(_ a: [String: Any]) -> String {
        var s = ""
        if let p = EEGView.num(a["p_lie"]) { s = String(format: "%.0f%% lie", p * 100) }
        if let l = a["label"] as? String { s += (s.isEmpty ? "" : " · ") + l }
        if let st = a["status"] as? String, st == "failed" || st == "no_eeg" {
            let e = a["error"] as? String ?? (st == "no_eeg" ? "The headband wasn't streaming." : "The PC couldn't score it.")
            s += "\n" + e
        }
        return s
    }
}

/// What drove the verdict: the top features and the signal groups.
struct LieDriversCard: View {
    let answer: [String: Any]

    var body: some View {
        let drivers = answer["drivers"] as? [[String: Any]] ?? []
        let signals = (answer["signals"] as? [[String: Any]] ?? []).filter { EEGView.num($0["push"]) != nil }
        VStack(alignment: .leading, spacing: 8) {
            if !drivers.isEmpty {
                Text("What gave it away").font(.system(size: 14, weight: .semibold)).foregroundStyle(.white.opacity(0.7))
                ForEach(Array(drivers.enumerated()), id: \.offset) { _, d in
                    LieDriverRow(driver: d)
                }
            }
            if !signals.isEmpty {
                Text("Signals").font(.system(size: 14, weight: .semibold)).foregroundStyle(.white.opacity(0.7)).padding(.top, 6)
                ForEach(Array(signals.enumerated()), id: \.offset) { _, s in
                    LieSignalRow(signal: s)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
    }
}

struct LieDriverRow: View {
    let driver: [String: Any]

    var body: some View {
        let lie = (driver["toward"] as? String) == "lie"
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: lie ? "arrow.up.right.circle.fill" : "arrow.down.left.circle.fill")
                .foregroundStyle(lie ? Color.red : Color.green)
            Text(driver["text"] as? String ?? driver["name"] as? String ?? "")
                .font(.system(size: 15)).foregroundStyle(.white)
        }
    }
}

/// One signal group's push toward lie (right, red) or truth (left, green).
struct LieSignalRow: View {
    let signal: [String: Any]

    var body: some View {
        let push = EEGView.num(signal["push"]) ?? 0
        HStack(spacing: 8) {
            Text(signal["name"] as? String ?? "").font(.system(size: 13)).foregroundStyle(.white.opacity(0.8))
                .frame(width: 78, alignment: .leading)
            GeometryReader { geo in
                let w = geo.size.width
                let len = min(abs(push) / 1.5, 1) * w / 2
                ZStack {
                    Rectangle().fill(Color.white.opacity(0.15)).frame(width: 1)
                    Capsule().fill(push > 0 ? Color.red : Color.green)
                        .frame(width: max(3, len), height: 8)
                        .offset(x: push > 0 ? len / 2 : -len / 2)
                }
                .frame(width: w, height: 14)
            }
            .frame(height: 14)
        }
    }
}

/// The game's answers at the end: verdict vs truth, and the cross-validated verdict once the model has refit.
struct LieAnswersList: View {
    let answers: [[String: Any]]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(answers.enumerated()), id: \.offset) { _, a in
                LieAnswerRow(answer: a)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
    }
}

struct LieAnswerRow: View {
    let answer: [String: Any]

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(answer["question"] as? String ?? "").font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
            Text(LieAnswerRow.line(answer)).font(.system(size: 12)).foregroundStyle(.white.opacity(0.65))
        }
    }

    static func line(_ a: [String: Any]) -> String {
        var parts: [String] = []
        if let p = EEGView.num(a["p_lie"]) { parts.append(String(format: "said %@ (%.0f%%)", p >= 0.5 ? "lie" : "truth", p * 100)) }
        else { parts.append(a["status"] as? String ?? "") }
        if let t = a["truth"] as? Bool {
            parts.append(t ? "was a lie" : "was the truth")
            if let p = EEGView.num(a["p_lie"]) { parts.append((p >= 0.5) == t ? "✓" : "✗") }
        }
        if let c = EEGView.num(a["cv_p"]) { parts.append(String(format: "retrained: %.0f%%", c * 100)) }
        if let l = EEGView.num(a["latency_s"]) { parts.append(String(format: "delay %.1f s", l)) }
        return parts.joined(separator: " · ")
    }
}
