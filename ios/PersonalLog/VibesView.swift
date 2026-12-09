import CoreHaptics
import SwiftUI

/// The Pebble's wave programs (pebble/services/habit/vibe_program.c, in the spirit of Apollo Neuro's vibes) on the
/// iPhone's Taptic Engine. Unlike the watch (preset taps only), Core Haptics plays a continuous vibration whose
/// intensity follows a curve, so each wave really swells and ebbs, like the Pebble's motor. The envelopes are the
/// Pebble's (raised-cosine swell and ebb, strengths 0-100), mapped above a floor where the vibration is still felt.
/// Plays while the app is open (Core Haptics stops in the background): lay the phone on the chest or hold it.
enum PhoneWave: String, CaseIterable, Identifiable {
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
        case .calm: "4 s swell, 5 s ebb, a rest: ~6 a minute"
        case .relax: "softer, ~4.6 a minute"
        case .meditate: "resonance breathing, 5.5 a minute"
        case .sleep: "very gentle, ~4 a minute"
        case .focus: "gentle ripples, 25 a minute"
        case .energy: "brisk swells, ~43 a minute"
        case .coherent: "5.5 s in, 5.5 s out"
        case .exhale: "4 s in, 8 s out"
        case .rocking: "a soft 4 s rise and fall"
        case .heart: "a heartbeat, 60 a minute"
        }
    }

    /// rise, fall and rest (s), envelope low and peak (0-100), as the Pebble's tables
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

    var period: Double { shape.rise + shape.fall + shape.rest }

    /// Envelope 0-100 at `t` s into a pass.
    func strength(at t: Double) -> Double {
        let s = shape
        let ease = { (x: Double) in (1 - cos(Double.pi * x)) / 2 }
        if t < s.rise { return s.low + (s.peak - s.low) * ease(t / s.rise) }
        if t < s.rise + s.fall { return s.peak - (s.peak - s.low) * ease((t - s.rise) / s.fall) }
        return s.low
    }
}

@MainActor
final class PhoneVibes: ObservableObject {
    static let shared = PhoneVibes()

    @Published private(set) var playing: PhoneWave?
    @Published private(set) var endsAt: Date?
    @Published var message: String?
    @Published var intensity: Double { didSet { UserDefaults.standard.set(intensity, forKey: "vibeIntensity") } }
    @Published var sharpness: Double { didSet { UserDefaults.standard.set(sharpness, forKey: "vibeSharpness") } }

    private var engine: CHHapticEngine?
    private var player: CHHapticAdvancedPatternPlayer?
    private var stopTask: Task<Void, Never>?

    /// Weakest intensity that's still felt; a non-zero envelope maps above it (the Pebble's 12 % floor).
    private let floor = 0.12

    init() {
        intensity = UserDefaults.standard.object(forKey: "vibeIntensity") as? Double ?? 0.8
        sharpness = UserDefaults.standard.object(forKey: "vibeSharpness") as? Double ?? 0.15
    }

    var supported: Bool { CHHapticEngine.capabilitiesForHardware().supportsHaptics }

    func play(_ w: PhoneWave, minutes: Double) {
        stop()
        guard supported else { message = "This iPhone has no Taptic Engine haptics."; return }
        do {
            let e = try engine ?? CHHapticEngine()
            e.playsHapticsOnly = true
            e.isAutoShutdownEnabled = false
            e.resetHandler = { [weak self] in
                Task { @MainActor in if let p = self?.playing, let end = self?.endsAt {
                    self?.play(p, minutes: max(0.1, end.timeIntervalSinceNow / 60)) } }
            }
            e.stoppedHandler = { [weak self] _ in Task { @MainActor in self?.finish() } }
            try e.start()
            engine = e
            let p = try e.makeAdvancedPlayer(with: try pattern(w))
            p.loopEnabled = true
            try p.start(atTime: CHHapticTimeImmediate)
            player = p
            playing = w
            message = nil
            let end = Date().addingTimeInterval(minutes * 60)
            endsAt = end
            stopTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(minutes * 60))
                guard !Task.isCancelled else { return }
                self?.stop()
            }
        } catch {
            message = "Couldn't play: \(error.localizedDescription)"
            finish()
        }
    }

    func stop() {
        stopTask?.cancel()
        try? player?.stop(atTime: CHHapticTimeImmediate)
        finish()
    }

    private func finish() {
        player = nil
        playing = nil
        endsAt = nil
    }

    private func level(_ s: Double) -> Float {
        s <= 0 ? 0 : Float(floor + (1 - floor) * min(1, s / 100) * intensity)
    }

    /// One pass: a continuous vibration the length of the wave, its intensity a curve through the envelope.
    private func pattern(_ w: PhoneWave) throws -> CHHapticPattern {
        if w == .heart {   // lub, dub, rest at 60 a minute (a calming beat below the resting rate)
            let lub = CHHapticEvent(eventType: .hapticTransient, parameters: [
                CHHapticEventParameter(parameterID: .hapticIntensity, value: Float(0.9 * intensity)),
                CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.2)], relativeTime: 0)
            let dub = CHHapticEvent(eventType: .hapticTransient, parameters: [
                CHHapticEventParameter(parameterID: .hapticIntensity, value: Float(0.5 * intensity)),
                CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.1)], relativeTime: 0.2)
            let rest = CHHapticEvent(eventType: .hapticContinuous, parameters: [
                CHHapticEventParameter(parameterID: .hapticIntensity, value: 0)], relativeTime: 0.25, duration: 0.75)
            return try CHHapticPattern(events: [lub, dub, rest], parameters: [])
        }
        let period = w.period
        let body = CHHapticEvent(eventType: .hapticContinuous, parameters: [
            CHHapticEventParameter(parameterID: .hapticIntensity, value: 1),
            CHHapticEventParameter(parameterID: .hapticSharpness, value: Float(sharpness))],
            relativeTime: 0, duration: period)
        // the intensity control multiplies the event's intensity; curves hold up to 16 points, so one curve per 15 steps
        let step = min(0.25, period / 16)
        var points: [CHHapticParameterCurve.ControlPoint] = []
        var t = 0.0
        while t <= period + 1e-6 {
            points.append(.init(relativeTime: t, value: level(w.strength(at: min(t, period - 1e-6)))))
            t += step
        }
        var curves: [CHHapticParameterCurve] = []
        var i = 0
        while i < points.count - 1 {
            let chunk = Array(points[i...min(i + 15, points.count - 1)])
            let start = chunk[0].relativeTime
            curves.append(CHHapticParameterCurve(parameterID: .hapticIntensityControl,
                                                 controlPoints: chunk.map { .init(relativeTime: $0.relativeTime - start, value: $0.value) },
                                                 relativeTime: start))
            i += 15
        }
        return try CHHapticPattern(events: [body], parameterCurves: curves)
    }
}

struct VibesView: View {
    var embedded = false   // pushed from More: the More stack's bar, not a second one
    @ObservedObject var vibes = PhoneVibes.shared
    @State private var minutes = 5

    var body: some View {
        RootStack(embedded: embedded) {
            List {
                if let p = vibes.playing {
                    Section {
                        Button(role: .destructive) { vibes.stop() } label: {
                            Label("Stop \(p.label)", systemImage: "stop.circle")
                        }
                        if let end = vibes.endsAt {
                            Text("Until \(end.formatted(date: .omitted, time: .shortened)); keep the app open")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
                Section {
                    Picker("Minutes", selection: $minutes) {
                        ForEach([1, 3, 5, 10, 15, 30, 60], id: \.self) { Text("\($0) min").tag($0) }
                    }
                    VStack(alignment: .leading) {
                        Text("Strength \(Int(vibes.intensity * 100))%")
                        Slider(value: $vibes.intensity, in: 0.2...1)
                    }
                    VStack(alignment: .leading) {
                        Text(vibes.sharpness < 0.35 ? "Feel: soft rumble" : vibes.sharpness < 0.65 ? "Feel: medium" : "Feel: crisp buzz")
                        Slider(value: $vibes.sharpness, in: 0...1)
                    }
                } footer: {
                    Text("Changes apply from the next start.")
                }
                Section {
                    ForEach(PhoneWave.allCases) { w in
                        Button { vibes.play(w, minutes: Double(minutes)) } label: {
                            VStack(alignment: .leading) {
                                Text(w.label).foregroundStyle(.primary)
                                Text(w.detail).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                } footer: {
                    Text("The Pebble's wave programs as smooth swells on the iPhone's Taptic Engine. Lay the phone on your chest or hold it; they play while the app is open.")
                }
                if let m = vibes.message { Text(m).foregroundStyle(.red) }
            }
            .navigationTitle("Vibes")
        }
    }
}
