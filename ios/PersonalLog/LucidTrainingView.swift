import SwiftUI
import AVFoundation

/// Lucid dream training (work #188; Labs 'lucid_cue', targeted lucidity reactivation: Carr et al. 2020, Konkoly et al.
/// 2024): tools/m5_clas/lucid_training.py's training played live, in the best installed iPhone voice, usually on
/// AirPods. The script (INTRO / PROMPTS / SILENT_CUES / GAP_S / OUTRO) and the sequence are build()'s; the cue is
/// cue()'s, the one the pillow box plays in REM (scripts/eeg_logger.py LucidCuer): E5, G#5, B5, 180 ms each (30 ms
/// linear rise, 60 ms linear fall), 60 ms silence after each, amplitude 0.5.
/// Audio: session .playback / .spokenAudio (keeps going with the screen locked; routes to the active output); the cue
/// on an AVAudioEngine player node, which also loops silence so iOS keeps the app running through the 28-45 s gaps.
/// The run lives in LucidTrainer.shared, so leaving the page doesn't stop it; back on the page: progress and Stop.
/// Each run is logged (public.app_lucid_training_log -> eeg.lucid_training: times, completed, voice, output, the
/// practice moment); analysis/lucid.py --calibrate-latest reads its "left, right, left, right" window.
/// Reached from Sleep / EEG > EEG headband > More from the headband, and the 'lucid_cue' lab's page in Labs.
/// The voice: by default the "Natural" recordings (the user, 2026-12-13: the iPhone's Premium voices sound robotic;
/// Siri's aren't open to apps): LucidVoice/*.wav, every line read once by a neural voice on the PC
/// (tools/m5_clas/lucid_voice_11.py, ElevenLabs since 2026-12-19; Kokoro before), played on a third player node; lucid_voice_lines.json maps the text to the file, and a
/// line without one falls back to the iPhone voice. The iPhone voices stay in the picker.
struct LucidTrainingView: View {
    @EnvironmentObject var store: Store
    @ObservedObject private var trainer = LucidTrainer.shared
    @AppStorage("lucidVoice") private var voiceId = ""

    var body: some View {
        let voices = LucidTrainer.voices()
        let natural = LucidTrainer.natural != nil && (voiceId.isEmpty || voiceId == LucidTrainer.naturalId)
        let voice = voices.first { $0.identifier == voiceId } ?? voices.first
        ZStack {
            Theme.page.ignoresSafeArea()
            ScrollView {
                LazyVStack(spacing: 14) {
                    Card(title: "Before you start") {
                        Muted(text: "Put the headband on: the practice \"left, right, left, right\" calibrates the eye-signal detector. Play it right before sleeping, or after a wake-back-to-bed alarm about 5.5 h in. About 10 minutes, eyes closed; it keeps playing with the screen locked.")
                    }
                    if trainer.running || trainer.finished != nil {
                        progressCard
                    }
                    Card(title: "Voice") {
                        if voices.isEmpty && LucidTrainer.natural == nil {
                            Muted(text: "No English (US) voice installed.")
                        } else {
                            Picker("Voice", selection: Binding(get: { natural ? LucidTrainer.naturalId : (voice?.identifier ?? "") },
                                                               set: { voiceId = $0 })) {
                                if LucidTrainer.natural != nil {
                                    Text("Natural (recorded)").tag(LucidTrainer.naturalId)
                                }
                                ForEach(voices, id: \.identifier) { v in
                                    Text("\(v.name) · \(LucidTrainer.qualityName(v.quality))").tag(v.identifier)
                                }
                            }
                            .pickerStyle(.menu)
                            .disabled(trainer.running)
                        }
                        if !natural, let best = voices.first, best.quality == .default {
                            Muted(text: "For a natural voice: Settings > Accessibility > Spoken Content > Voices > English, download an Enhanced or Premium voice.")
                                .padding(.top, 4)
                        }
                    }
                    if !trainer.running {
                        Button {
                            trainer.start(voice: voice, natural: natural, creds: store.creds)
                        } label: {
                            Label("Start training", systemImage: "play.fill").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        Button { trainer.playCue() } label: {
                            Label("Hear the cue", systemImage: "speaker.wave.2").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                    }
                }
                .reportPage(pdf: nil)
            }
        }
        .navigationTitle("Lucid dream training")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var progressCard: some View {
        Card(title: trainer.running ? "Playing" : (trainer.finished == true ? "Done" : "Stopped")) {
            ProgressView(value: Double(trainer.step), total: Double(max(trainer.total, 1)))
            HStack {
                Text("Step \(trainer.step) of \(trainer.total)")
                Spacer()
                if trainer.running { Text("about \(Self.clock(trainer.timeLeft)) left") }
            }
            .font(.system(size: 13)).foregroundStyle(Theme.muted).padding(.top, 4)
            if !trainer.now.isEmpty {
                Text(trainer.now).font(.system(size: 15)).foregroundStyle(Theme.text).padding(.top, 8)
            }
            if let r = trainer.route { Muted(text: "Playing on " + r).padding(.top, 4) }
            if let e = trainer.error { Text(e).font(.footnote).foregroundStyle(.red).padding(.top, 4) }
            if trainer.running {
                Button(role: .destructive) { trainer.stop() } label: {
                    Label("Stop", systemImage: "stop.fill").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .padding(.top, 10)
            }
        }
    }

    static func clock(_ s: Double) -> String {
        let m = Int(s.rounded()) / 60, r = Int(s.rounded()) % 60
        return String(format: "%d:%02d", m, r)
    }
}

/// The training's runner: the steps of lucid_training.py build(), played one after another.
@MainActor
final class LucidTrainer: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    static let shared = LucidTrainer()

    // lucid_training.py, verbatim
    static let intro = [
        "This is your lucid dream training. Lie down comfortably and close your eyes.",
        "In a moment you'll hear a short sound: three rising tones. Like this.",
        "<cue>",
        "Each time you hear it, do three things. First, ask yourself: am I dreaming right now?",
        "Second, notice. Your body, your breathing, the sounds around you, and anything that seems strange.",
        "Third, stay relaxed. Don't move, and keep your eyes closed.",
        "Tonight the same sound will play softly while you dream. When you hear it, you'll remember: I'm dreaming.",
        "If you realize you're dreaming, look all the way left, then right, then left, then right. That's your signal.",
        "Practise it now, eyes closed: left, right, left, right.",
        "<pause>",
        "Let's practise.",
    ]
    static let prompts = [
        "Am I dreaming? Notice your body, and your breathing.",
        "Is this a dream? Notice what you hear, and what you feel.",
        "Become aware. Am I dreaming right now?",
        "Notice your thoughts, without following them. Am I dreaming?",
        "Notice your hands, your face, the weight of your body. Is this a dream?",
        "Stay relaxed and aware. Am I dreaming?",
    ]
    static let silentCues = 6
    static let gap: ClosedRange<Double> = 28...45
    static let outro = [
        "That's the training. As you fall asleep, keep one intention:",
        "when I hear the sound, I'll know I'm dreaming.",
    ]
    static let practiceLine = "Practise it now, eyes closed: left, right, left, right."

    enum Step {
        case silence(Double)
        case cue
        case say(String)
    }

    @Published private(set) var running = false
    @Published private(set) var finished: Bool?      // nil: not run yet; true: completed; false: stopped
    @Published private(set) var step = 0
    @Published private(set) var total = 0
    @Published private(set) var timeLeft: Double = 0
    @Published private(set) var now = ""
    @Published private(set) var route: String?
    @Published private(set) var error: String?

    private let synth = AVSpeechSynthesizer()
    private let engine = AVAudioEngine()
    private let cueNode = AVAudioPlayerNode()
    private let keepAlive = AVAudioPlayerNode()
    private let voiceNode = AVAudioPlayerNode()
    private var useNatural = false

    static let naturalId = "natural"
    /// the recorded lines: (voice name, text -> file name), from LucidVoice/lucid_voice_lines.json in the bundle
    static let natural: (voice: String, lines: [String: String])? = {
        guard let url = Bundle.main.url(forResource: "lucid_voice_lines", withExtension: "json"),
              let d = try? Data(contentsOf: url),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let lines = o["lines"] as? [String: String], !lines.isEmpty else { return nil }
        return ((o["voice"] as? String) ?? "recorded", lines)
    }()
    static let voiceFormat = AVAudioFormat(standardFormatWithSampleRate: 24000, channels: 1)
    private var cueBuffer: AVAudioPCMBuffer?
    private var silentBuffer: AVAudioPCMBuffer?
    private var wired = false
    private var task: Task<Void, Never>?
    private var spoken: CheckedContinuation<Void, Never>?
    private var voice: AVSpeechSynthesisVoice?
    private var runId: Int?
    private var pendingLog: [String: Any] = [:]
    private var logging = false
    private var runToken = UUID()
    private var creds: Credentials?
    private var observers: [NSObjectProtocol] = []

    override init() {
        super.init()
        synth.delegate = self
    }

    // MARK: voices

    /// en-US voices, best quality first (premium, enhanced, default), novelty voices left out
    static func voices() -> [AVSpeechSynthesisVoice] {
        AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language == "en-US" && !$0.voiceTraits.contains(.isNoveltyVoice) }
            .sorted { ($0.quality.rawValue, $1.name) > ($1.quality.rawValue, $0.name) }
    }

    static func qualityName(_ q: AVSpeechSynthesisVoiceQuality) -> String {
        switch q {
        case .premium: return "premium"
        case .enhanced: return "enhanced"
        default: return "default"
        }
    }

    // MARK: the sequence (build())

    static func plan() -> [Step] {
        var s: [Step] = [.silence(2)]
        for line in intro {
            switch line {
            case "<cue>": s += [.cue, .silence(1.5)]
            case "<pause>": s += [.silence(5)]
            default: s += [.say(line), .silence(1.2)]
            }
        }
        for p in prompts { s += [.silence(3), .cue, .silence(2.5), .say(p), .silence(Double.random(in: gap))] }
        for _ in 0..<silentCues { s += [.cue, .silence(Double.random(in: gap))] }
        for line in outro { s += [.say(line), .silence(1.0)] }
        s += [.cue, .silence(3)]
        return s
    }

    /// seconds a step takes (speech: ~13 characters a second at rate 0.45), for the time left
    static func estimate(_ st: Step) -> Double {
        switch st {
        case let .silence(d): return d
        case .cue: return 0.72
        case let .say(t): return Double(t.count) / 13
        }
    }

    // MARK: the cue (cue(), amplitude 0.5)

    static let fs = 44100.0

    static func makeCue() -> AVAudioPCMBuffer? {
        let fs = Int(Self.fs)
        let tone = fs * 18 / 100, gap = fs * 6 / 100
        guard let fmt = AVAudioFormat(standardFormatWithSampleRate: Self.fs, channels: 1),
              let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(3 * (tone + gap))),
              let out = buf.floatChannelData?[0] else { return nil }
        var i = 0
        for f in [659.26, 830.61, 987.77] {
            for n in 0..<tone {
                let t = Double(n) / Self.fs
                let env = min(t / 0.03, 1.0) * min(Double(tone - n) / Self.fs / 0.06, 1.0)
                out[i] = Float(0.5 * env * sin(2 * Double.pi * f * t))
                i += 1
            }
            for _ in 0..<gap { out[i] = 0; i += 1 }
        }
        buf.frameLength = AVAudioFrameCount(i)
        return buf
    }

    private func startAudio() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
        try session.setActive(true)
        if !wired {
            cueBuffer = Self.makeCue()
            guard let fmt = cueBuffer?.format else { throw NSError(domain: "lucid", code: 1) }
            silentBuffer = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(Self.fs))
            silentBuffer?.frameLength = AVAudioFrameCount(Self.fs)   // one second of silence
            if let z = silentBuffer?.floatChannelData?[0] { z.update(repeating: 0, count: Int(Self.fs)) }
            engine.attach(cueNode)
            engine.attach(keepAlive)
            engine.attach(voiceNode)
            engine.connect(voiceNode, to: engine.mainMixerNode, format: Self.voiceFormat)
            engine.connect(cueNode, to: engine.mainMixerNode, format: fmt)
            engine.connect(keepAlive, to: engine.mainMixerNode, format: fmt)
            wired = true
            // a route change (AirPods in / out) or an interruption (a call) stops the engine: start it again
            let nc = NotificationCenter.default
            observers.append(nc.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.resumeAudio() }
            })
            observers.append(nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] n in
                let ended = (n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt) == AVAudioSession.InterruptionType.ended.rawValue
                if ended { Task { @MainActor in self?.resumeAudio() } }
            })
            observers.append(nc.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.route = Self.outputName() }
            })
        }
        if !engine.isRunning { try engine.start() }
        if !keepAlive.isPlaying, let s = silentBuffer {
            keepAlive.scheduleBuffer(s, at: nil, options: .loops)
            keepAlive.play()
        }
        if !cueNode.isPlaying { cueNode.play() }
        if !voiceNode.isPlaying { voiceNode.play() }
    }

    private func resumeAudio() {
        guard running else { return }
        try? AVAudioSession.sharedInstance().setActive(true)
        keepAlive.stop()
        cueNode.stop()
        voiceNode.stop()
        try? startAudio()
    }

    private func stopAudio() {
        keepAlive.stop()
        cueNode.stop()
        voiceNode.stop()
        engine.stop()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    static func outputName() -> String? {
        AVAudioSession.sharedInstance().currentRoute.outputs.first?.portName
    }

    /// the cue alone (the "Hear the cue" button)
    func playCue() {
        guard !running else { return }
        do {
            try startAudio()
            guard let b = cueBuffer else { return }
            cueNode.scheduleBuffer(b, completionCallbackType: .dataPlayedBack) { [weak self] _ in
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    guard let self, !self.running else { return }
                    self.stopAudio()
                }
            }
        } catch {
            self.error = "Audio: \(APIError.describe(error))"
        }
    }

    private func cue() async {
        guard let b = cueBuffer else { return }
        if !engine.isRunning { resumeAudio() }
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            let once = Once(c)
            cueNode.scheduleBuffer(b, completionCallbackType: .dataPlayedBack) { _ in once.fire() }
            // an engine that didn't come back (a failed restart) never plays it: go on after 3 s
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { once.fire() }
        }
    }

    /// a recorded line (24 kHz mono), or nil: the line has no file (the iPhone voice reads it)
    static func clip(_ text: String) -> AVAudioPCMBuffer? {
        guard let name = natural?.lines[text],
              let url = Bundle.main.url(forResource: (name as NSString).deletingPathExtension, withExtension: "wav"),
              let f = try? AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false),
              f.processingFormat.sampleRate == 24000, f.processingFormat.channelCount == 1,
              let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(f.length)),
              (try? f.read(into: b)) != nil else { return nil }
        return b
    }

    private func say(_ text: String) async {
        if useNatural, let b = Self.clip(text) {
            if !engine.isRunning { resumeAudio() }
            voiceNode.volume = 0.8   // build(): speech x 0.8, the cue x 0.5
            let wait = Double(b.frameLength) / 24000 + 3
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                let once = Once(c)
                voiceNode.scheduleBuffer(b, completionCallbackType: .dataPlayedBack) { _ in once.fire() }
                DispatchQueue.main.asyncAfter(deadline: .now() + wait) { once.fire() }   // an engine that didn't come back
            }
            return
        }
        let u = AVSpeechUtterance(string: text)
        u.voice = voice ?? AVSpeechSynthesisVoice(language: "en-US")
        u.rate = 0.45
        u.volume = 0.8   // build(): speech x 0.8, the cue x 0.5
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            spoken = c
            synth.speak(u)
        }
    }

    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) {
        Task { @MainActor in self.spokenDone() }
    }

    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didCancel u: AVSpeechUtterance) {
        Task { @MainActor in self.spokenDone() }
    }

    private func spokenDone() {
        spoken?.resume()
        spoken = nil
    }

    // MARK: run

    func start(voice: AVSpeechSynthesisVoice?, natural: Bool = false, creds: Credentials) {
        guard !running else { return }
        do { try startAudio() } catch {
            self.error = "Audio: \(APIError.describe(error))"
            return
        }
        self.voice = voice
        self.useNatural = natural && Self.natural != nil
        self.creds = creds
        let steps = Self.plan()
        running = true
        finished = nil
        error = nil
        step = 0
        total = steps.count
        timeLeft = steps.map(Self.estimate).reduce(0, +)
        now = ""
        route = Self.outputName()
        runId = nil
        pendingLog = [:]
        logging = false
        runToken = UUID()
        let started = Date()
        task = Task { [weak self] in
            guard let self else { return }
            let nat = self.useNatural
            // in the background: a slow network mustn't hold the training at step 0 (#1111)
            Task { await self.log(["p_started_at": Self.iso(started),
                            "p_voice_id": nat ? Self.naturalId : voice?.identifier,
                            "p_voice_name": nat ? Self.natural?.voice : voice?.name,
                            "p_voice_quality": nat ? "neural" : voice.map { Self.qualityName($0.quality) },
                            "p_route": self.route, "p_steps_total": steps.count]) }
            for (i, st) in steps.enumerated() {
                if Task.isCancelled { break }
                self.step = i + 1
                switch st {
                case let .silence(d):
                    try? await Task.sleep(for: .seconds(d))
                case .cue:
                    self.now = "♪ the cue"
                    await self.cue()
                case let .say(t):
                    self.now = t
                    if t == Self.practiceLine { Task { await self.log(["p_practice_at": Self.iso(Date())]) } }
                    await self.say(t)
                }
                self.timeLeft = max(0, self.timeLeft - Self.estimate(st))
            }
            await self.end(completed: !Task.isCancelled)
        }
    }

    func stop() {
        guard running else { return }
        task?.cancel()
        synth.stopSpeaking(at: .immediate)
        cueNode.stop()   // a cue mid-play: its .dataPlayedBack callback fires on stop
        voiceNode.stop()   // the same for a recorded line
    }

    private func end(completed: Bool) async {
        running = false
        finished = completed
        timeLeft = 0
        now = completed ? "Sleep well." : ""
        stopAudio()
        await log(["p_ended_at": Self.iso(Date()), "p_completed": completed, "p_steps_done": step])
    }

    /// public.app_lucid_training_log: the first call creates the run (returns its id), later ones update it.
    /// Fields wait in pendingLog until a call succeeds, so a failed start (weak network at bedtime) is retried and
    /// sent together with the practice / end fields instead of losing the run (#1111).
    private func log(_ fields: [String: Any?]) async {
        for (k, v) in fields.compactMapValues({ $0 }) { pendingLog[k] = v }
        await flushLog()
    }

    private func flushLog() async {
        guard let creds, !logging else { return }
        let run = runToken
        logging = true
        defer { if run == runToken { logging = false } }
        var tries = 0
        while run == runToken, !pendingLog.isEmpty, runId != nil || pendingLog["p_started_at"] != nil, tries < 3 {
            tries += 1
            let sent = pendingLog
            var json = sent
            if let runId { json["p_id"] = runId }
            do {
                let d = try await API(creds: creds).rpc("app_lucid_training_log", json: json)
                guard run == runToken else { return }
                if runId == nil, let id = (try? JSONSerialization.jsonObject(with: d, options: .fragmentsAllowed)) as? NSNumber {
                    runId = id.intValue
                }
                for k in sent.keys { pendingLog[k] = nil }
                tries = 0
            } catch {
                guard run == runToken else { return }
                self.error = "Not logged: \(APIError.describe(error))"
                if tries < 3 { try? await Task.sleep(for: .seconds(5 * tries)) }
            }
        }
    }

    static func iso(_ d: Date) -> String { ISO8601DateFormatter().string(from: d) }
}

/// resumes a continuation once, whichever of two callbacks comes first
private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var c: CheckedContinuation<Void, Never>?

    init(_ c: CheckedContinuation<Void, Never>) { self.c = c }

    func fire() {
        lock.lock()
        let k = c
        c = nil
        lock.unlock()
        k?.resume()
    }
}
