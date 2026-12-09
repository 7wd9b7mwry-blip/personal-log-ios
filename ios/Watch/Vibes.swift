import Foundation
import WatchKit

/// The Pebble's wave programs (pebble/services/habit/vibe_program.c, Apollo-style: one wave a breath) on a watch that
/// has no amplitude control: watchOS plays only Apple's preset taps (no Core Haptics), so a wave is a tap train whose
/// taps come closer together and firmer as the envelope swells and thin out to silence as it ebbs. The envelopes are
/// the Pebble's (raised-cosine swell and ebb, the same lengths and strengths 0-100).
enum WaveProgram: String, CaseIterable, Identifiable {
    case calm, relax, meditate, sleep, focus, energy, coherent, exhale, rocking, heart

    var id: String { rawValue }

    var label: String {
        switch self {
        case .calm: "Calm"
        case .relax: "Relax"
        case .meditate: "Meditate"
        case .sleep: "Sleep"
        case .focus: "Focus"
        case .energy: "Energy"
        case .coherent: "Coherent breathing"
        case .exhale: "Long exhale"
        case .rocking: "Rocking"
        case .heart: "Slow heartbeat"
        }
    }

    var detail: String {
        switch self {
        case .calm: "4 s swell, 5 s ebb, ~6 a minute"
        case .relax: "softer, ~4.6 a minute"
        case .meditate: "resonance, 5.5 a minute"
        case .sleep: "very gentle, ~4 a minute"
        case .focus: "ripples, 25 a minute"
        case .energy: "brisk, ~43 a minute"
        case .coherent: "5.5 s in, 5.5 s out"
        case .exhale: "4 s in, 8 s out"
        case .rocking: "soft 4 s rise and fall"
        case .heart: "a beat slower than mine"
        }
    }

    /// rise, fall and rest (s) and the envelope's low and peak (0-100), as the Pebble's tables
    var shape: (rise: Double, fall: Double, rest: Double, low: Double, peak: Double) {
        switch self {
        case .calm: (4.0, 5.0, 1.5, 6, 85)
        case .relax: (5.0, 6.0, 2.0, 5, 70)
        case .meditate: (5.45, 5.45, 0, 6, 80)
        case .sleep: (6.0, 7.0, 3.0, 4, 45)
        case .focus: (1.0, 1.4, 0, 15, 55)
        case .energy: (0.6, 0.8, 0, 25, 90)
        case .coherent: (5.45, 5.45, 0, 6, 85)
        case .exhale: (4.0, 8.0, 0, 6, 85)
        case .rocking: (2.0, 2.0, 0, 4, 35)
        case .heart: (0, 0, 0, 0, 0)
        }
    }

    /// Envelope strength 0-100 at `t` seconds.
    func strength(at t: Double) -> Double {
        let s = shape
        let period = s.rise + s.fall + s.rest
        guard period > 0 else { return 0 }
        let u = t.truncatingRemainder(dividingBy: period)
        let ease = { (x: Double) in (1 - cos(Double.pi * x)) / 2 }
        if u < s.rise { return s.low + (s.peak - s.low) * ease(u / s.rise) }
        if u < s.rise + s.fall { return s.peak - (s.peak - s.low) * ease((u - s.rise) / s.fall) }
        return s.low
    }
}

@MainActor
final class VibePlayer: ObservableObject {
    static let shared = VibePlayer()

    @Published private(set) var playing: WaveProgram?
    @Published private(set) var endsAt: Date?
    /// Who started the wave playing now ("pacer", "smart", "app"), nil when none.
    var playingSource: String? { playing == nil ? nil : source }
    /// A habit alert or a chore buzz plays over a wave: the wave's taps wait until then (and carry on after).
    var quietUntil = Date.distantPast
    /// Heart rate for the slowed heartbeat (Doppel-style: ~10 % slower than mine, 40-90).
    var heartBpm = 70

    private var task: Task<Void, Never>?
    private var source = "app"
    private var started = Date()

    /// Softest envelope strength that taps at all; below it the wave rests in silence.
    private let floor = 14.0

    func play(_ p: WaveProgram, minutes: Double, source: String) {
        stop(why: "replaced")
        playing = p
        self.source = source
        started = Date()
        let end = Date().addingTimeInterval(minutes * 60)
        endsAt = end
        Monitor.shared.log("play", ["program": p.rawValue, "source": source, "ms": Int(minutes * 60_000)])
        task = Task { [weak self] in
            while let self, !Task.isCancelled, Date() < end {
                let wait = self.tick(p)
                try? await Task.sleep(for: .seconds(wait))
            }
            guard let self, !Task.isCancelled else { return }
            self.finish(why: "done")
        }
    }

    func stop(why: String = "user") {
        guard task != nil else { return }
        task?.cancel()
        finish(why: why)
    }

    private func finish(why: String) {
        if let p = playing {
            Monitor.shared.log("play_end", ["program": p.rawValue, "source": source, "why": why,
                                            "ms": Int(Date().timeIntervalSince(started) * 1000)])
        }
        task = nil
        playing = nil
        endsAt = nil
    }

    /// Plays this moment's tap (if any) and returns the seconds to the next.
    private func tick(_ p: WaveProgram) -> Double {
        if Date() < quietUntil { return 0.2 }
        let dev = WKInterfaceDevice.current()
        if p == .heart {   // lub, dub, rest
            let period = 60.0 / Double(min(90, max(40, Int(Double(heartBpm) * 0.9))))
            tap(.start)
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(0.22))
                guard let self, self.playing == .heart, Date() >= self.quietUntil else { return }
                dev.play(.click)
            }
            return period
        }
        let s = p.strength(at: Date().timeIntervalSince(started))
        guard s >= floor else { return 0.15 }
        let x = (s - floor) / (100 - floor)   // 0 at the floor, 1 at full strength
        let t: WKHapticType = x < 0.35 ? .click : (x < 0.7 ? .directionDown : .directionUp)
        tap(t)
        return 0.75 - 0.55 * x   // ~1.3 taps a second at the softest, ~5 at the peak
    }

    private func tap(_ t: WKHapticType) {
        WKInterfaceDevice.current().play(t)
        Monitor.shared.motorBusy(ms: 150)
    }

    /// A chore to do now: a doorbell (ding-dong twice), unlike the habit taps and the waves; level 2 rings louder.
    func chore(level: Int) {
        let dev = WKInterfaceDevice.current()
        quietUntil = Date().addingTimeInterval(3)
        Monitor.shared.motorBusy(ms: 2800)
        var rings: [(Double, WKHapticType)] = [(0, WKHapticType.directionUp), (0.4, WKHapticType.directionDown),
                                               (1.2, WKHapticType.directionUp), (1.6, WKHapticType.directionDown)]
        if level >= 2 { rings.append((2.3, WKHapticType.notification)) }
        for (t, h) in rings { DispatchQueue.main.asyncAfter(deadline: .now() + t) { dev.play(h) } }
    }
}

/// Smart vibes, the Pebble's (habit_policy.c smart_vibes_on_minute): awake, a calm wave after 3 minutes at rest with the
/// heart rate 15 bpm over the resting baseline (at most 8 a day, 30 min apart); asleep, a sleep wave on an arousal
/// (motion, or the heart rate 8 over the sleeping baseline; at most 6 a night, 20 min apart). The Apple Watch gives no
/// beat-to-beat intervals live, so heart rate only (the Pebble also uses HRV). Asleep: no sleep state either, so 20
/// still minutes between 21:00 and 11:00, until 5 moving minutes. A quarter are held out at random (logged, nothing
/// played) as on the Pebble, for the trial (analysis/vibe_trials.py).
struct SmartVibes: Codable {
    var restHr = 0.0, sleepHr = 0.0
    var restN = 0, sleepN = 0
    var stressedRun = 0
    var lastDay: Date?, lastSleep: Date?
    var dayCount = 0, nightCount = 0
    var dayOf = "", nightOf = ""
    var stillRun = 0, movingRun = 0
    var asleep = false

    static let stillMotion = 30, arousalMotion = 80
    static let stressHrOver = 15.0, arousalHrOver = 8.0
    static let holdout = 0.25

    enum Request { case calm, sleep }

    private static func baseline(_ b: inout Double, _ n: inout Int, _ x: Double) {
        b = n == 0 ? x : b + (x - b) / Double(min(n + 1, 60))
        n += 1
    }

    /// One minute: mean heart rate (nil: no reading) and mean fine motion (mG).
    mutating func onMinute(at now: Date, hr: Int?, motion: Int) -> Request? {
        let cal = Calendar.current
        let day = ISO8601DateFormatter.string(from: now, timeZone: .current, formatOptions: [.withFullDate])
        let hour = cal.component(.hour, from: now)
        let night = ISO8601DateFormatter.string(from: hour >= 12 ? now.addingTimeInterval(86400) : now,
                                                timeZone: .current, formatOptions: [.withFullDate])
        if day != dayOf { dayOf = day; dayCount = 0 }
        if night != nightOf { nightOf = night; nightCount = 0 }

        // asleep, roughly
        if motion <= Self.stillMotion { stillRun += 1; movingRun = 0 } else { movingRun += 1; stillRun = 0 }
        let nightHours = hour >= 21 || hour < 11
        if !asleep && nightHours && stillRun >= 20 { asleep = true }
        if asleep && (!nightHours || movingRun >= 5) { asleep = false }

        guard let hr, hr > 0 else { return nil }
        let bpm = Double(hr)
        if asleep {
            stressedRun = 0
            let known = sleepN >= 20
            let arousal = motion > Self.arousalMotion || (known && bpm > sleepHr + Self.arousalHrOver)
            if !arousal && motion <= Self.stillMotion { Self.baseline(&sleepHr, &sleepN, bpm) }
            if known && arousal && nightCount < 6 && (lastSleep.map { now.timeIntervalSince($0) >= 20 * 60 } ?? true) {
                lastSleep = now
                nightCount += 1
                return .sleep
            }
            return nil
        }
        guard motion <= Self.stillMotion else { stressedRun = 0; return nil }   // exercise raises heart rate for good reasons
        let stressed = restN >= 30 && bpm > restHr + Self.stressHrOver
        guard stressed else { Self.baseline(&restHr, &restN, bpm); stressedRun = 0; return nil }
        stressedRun += 1
        if stressedRun >= 3 && dayCount < 8 && (lastDay.map { now.timeIntervalSince($0) >= 30 * 60 } ?? true) {
            lastDay = now
            dayCount += 1
            stressedRun = 0
            return .calm
        }
        return nil
    }
}
