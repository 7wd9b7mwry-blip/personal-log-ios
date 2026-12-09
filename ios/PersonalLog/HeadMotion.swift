import AVFoundation
import CoreMotion
import Foundation
import SwiftUI

/// AirPods head tilt as a posture signal (Labs 'airpods_posture', feature request #6, 2026-12-01). While the Lab is
/// on and headphones that track head motion (AirPods Pro / Max / 3rd gen and later) are connected, this reads
/// CMHeadphoneMotionManager, keeps about one sample a second, and summarises each minute: mean / p90 forward tilt
/// (degrees forward of the upright reference set in the card; head down positive), mean roll, the share of samples
/// beyond the threshold, the sample count. Minutes are queued in a file and sent in batches to
/// public.app_head_minutes (posture.head_minute; daily metrics while the Lab is on).
/// Limitation: the app's only background mode is fetch (no audio), and iOS gives headphone motion to an app in the
/// background only while it plays audio, so this captures only while the Log app is open in front. A minute left
/// part-way (the app goes to the background, the AirPods come out) is closed there, and capture starts again at the
/// next whole minute, so a minute is never sent in two parts.
@MainActor
final class HeadMotion: NSObject, ObservableObject, CMHeadphoneMotionManagerDelegate {
    static let shared = HeadMotion()
    static let labKey = "airpods_posture"

    /// the Lab, as last read from the server (kept, so it holds offline)
    @Published private(set) var enabled = UserDefaults.standard.bool(forKey: "head.lab")
    @Published private(set) var status = "off"
    @Published private(set) var connected = false
    /// the latest forward tilt (degrees, after the upright reference), for the card
    @Published private(set) var tilt: Double?
    /// today so far, from the server (minutes, forward_minutes, pitch_mean)
    @Published private(set) var today: [String: Any] = [:]
    @Published private(set) var lastSent: Date?

    /// the raw pitch (degrees) taken as upright: the card's "Set upright"
    @Published var upright: Double = UserDefaults.standard.double(forKey: "head.upright") {
        didSet { UserDefaults.standard.set(upright, forKey: "head.upright") }
    }
    /// forward = -pitch by default; the card can flip it if looking down reads negative
    @Published var flipped: Bool = UserDefaults.standard.bool(forKey: "head.flipped") {
        didSet { UserDefaults.standard.set(flipped, forKey: "head.flipped") }
    }
    /// degrees forward of upright that count as forward head
    @Published var threshold: Double = (UserDefaults.standard.object(forKey: "head.threshold") as? Double) ?? 20 {
        didSet { UserDefaults.standard.set(threshold, forKey: "head.threshold") }
    }

    private let manager = CMHeadphoneMotionManager()
    private var active = false   // the app is in front
    private var lastRaw: Double?
    private var lastSampleAt = Date.distantPast
    private var minuteStart: Date?
    private var skipUntil = Date.distantPast
    private var pitches: [Double] = []
    private var rolls: [Double] = []
    private var queue: [[String: Any]] = []
    private var sending = false
    private let file = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("head_queue.json")
    private static let minSamples = 10   // a minute with fewer (the app open a few seconds) isn't kept

    override init() {
        super.init()
        if let d = try? Data(contentsOf: file), let q = try? JSONSerialization.jsonObject(with: d) as? [[String: Any]] {
            queue = q
        }
        manager.delegate = self
    }

    // MARK: app state

    /// The app came to the front: read the Lab (and today's numbers), then capture if it's on.
    func resume(_ creds: Credentials) async {
        active = true
        if creds.isComplete, let d = try? await API(creds: creds).rpc("app_head_today"),
           let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
            enabled = (j["lab"] as? String) == "on"
            UserDefaults.standard.set(enabled, forKey: "head.lab")
            today = j
        }
        if enabled && active { start() } else { stop("off") }
        flush(creds)
    }

    /// The app left the front: close the minute and send what's queued.
    func pause() {
        active = false
        stop(enabled ? "paused: the Log app isn't open" : "off")
        flush(Credentials.load())
    }

    private func start() {
        guard manager.isDeviceMotionAvailable else { status = "this iPhone can't read headphone motion"; return }
        switch CMHeadphoneMotionManager.authorizationStatus() {
        case .denied, .restricted:
            status = "not allowed (Settings > Log > Motion & Fitness)"
            return
        default: break
        }
        guard !manager.isDeviceMotionActive else { return }
        status = "waiting for AirPods with head tracking"
        manager.startDeviceMotionUpdates(to: .main) { [weak self] motion, _ in
            guard let motion else { return }
            let pitch = motion.attitude.pitch * 180 / .pi
            let roll = motion.attitude.roll * 180 / .pi
            MainActor.assumeIsolated { self?.sample(pitch: pitch, roll: roll) }
        }
    }

    private func stop(_ why: String) {
        if manager.isDeviceMotionActive { manager.stopDeviceMotionUpdates() }
        closeMinute(partial: true)
        connected = false
        tilt = nil
        status = why
    }

    // MARK: delegate (connect / disconnect)

    nonisolated func headphoneMotionManagerDidConnect(_ manager: CMHeadphoneMotionManager) {
        Task { @MainActor in
            self.connected = true
            self.status = "on"
        }
    }

    nonisolated func headphoneMotionManagerDidDisconnect(_ manager: CMHeadphoneMotionManager) {
        Task { @MainActor in
            self.connected = false
            self.tilt = nil
            self.closeMinute(partial: true)
            if self.enabled && self.active { self.status = "waiting for AirPods with head tracking" }
            self.flush(Credentials.load())
        }
    }

    // MARK: samples and minutes

    /// the card's "Set upright": the current head pitch is upright from now on
    func setUpright() {
        if let r = lastRaw { upright = r }
    }

    private func forward(_ raw: Double) -> Double { (flipped ? 1 : -1) * (raw - upright) }

    private func sample(pitch raw: Double, roll: Double) {
        let now = Date()
        connected = true
        if status != "on" { status = "on" }
        lastRaw = raw
        guard now.timeIntervalSince(lastSampleAt) >= 0.9 else { return }   // about 1 a second
        lastSampleAt = now
        let f = forward(raw)
        tilt = f
        guard now >= skipUntil else { return }
        let m = Date(timeIntervalSince1970: (now.timeIntervalSince1970 / 60).rounded(.down) * 60)
        if let s = minuteStart, s != m { closeMinute(partial: false) }
        minuteStart = m
        pitches.append(f)
        rolls.append(roll)
    }

    /// The minute so far into the queue (if it has enough samples). Partial: capture stopped inside the minute, so
    /// it doesn't start again until the next whole minute.
    private func closeMinute(partial: Bool) {
        defer {
            pitches = []
            rolls = []
            minuteStart = nil
        }
        guard let s = minuteStart else { return }
        if partial { skipUntil = s.addingTimeInterval(60) }
        guard pitches.count >= Self.minSamples else { return }
        let sorted = pitches.sorted()
        let p90 = sorted[min(sorted.count - 1, Int((Double(sorted.count - 1) * 0.9).rounded()))]
        let mean = pitches.reduce(0, +) / Double(pitches.count)
        let roll = rolls.reduce(0, +) / Double(max(rolls.count, 1))
        let fwd = Double(pitches.filter { $0 >= threshold }.count) / Double(pitches.count)
        var row: [String: Any] = ["minute": Self.iso(s), "samples": pitches.count, "pitch_mean": Self.r(mean),
                                  "pitch_p90": Self.r(p90), "roll_mean": Self.r(roll), "forward_frac": Self.r(fwd),
                                  "threshold_deg": threshold]
        if let name = AVAudioSession.sharedInstance().currentRoute.outputs.first?.portName { row["device"] = name }
        queue.append(row)
        if queue.count > 5000 { queue.removeFirst(queue.count - 5000) }
        save()
        if queue.count >= 5 { flush(Credentials.load()) }   // batches of about 5 minutes while open
    }

    // MARK: queue

    private func save() {
        if let d = try? JSONSerialization.data(withJSONObject: queue) { try? d.write(to: file, options: .atomic) }
    }

    func flush(_ creds: Credentials) {
        guard !sending, !queue.isEmpty, creds.isComplete else { return }
        sending = true
        let batch = Array(queue.prefix(500))
        Task {
            defer { sending = false }
            do {
                let d = try await API(creds: creds).rpc("app_head_minutes", json: ["p_rows": batch])
                queue.removeFirst(min(batch.count, queue.count))
                save()
                lastSent = Date()
                if let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                   let t = j["today"] as? [String: Any] {
                    today = t.merging(["lab": enabled ? "on" : "off"]) { a, _ in a }
                }
                if !queue.isEmpty { flush(creds) }
            } catch {
                status = "send failed: \(APIError.describe(error))"
            }
        }
    }

    private static func iso(_ d: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f.string(from: d)
    }

    private static func r(_ x: Double) -> Double { (x * 100).rounded() / 100 }
}

/// The Labs screen's card: today's forward-head minutes, the live tilt, the upright reference and the threshold.
struct HeadPostureCard: View {
    @ObservedObject private var head = HeadMotion.shared

    var body: some View {
        Section {
            HStack(alignment: .firstTextBaseline) {
                Text("\(head.today["forward_minutes"] as? Int ?? 0)").font(.title.bold())
                Text("forward-head min today").foregroundStyle(.secondary)
                Spacer()
                if let m = head.today["minutes"] as? Int, m > 0 {
                    Text("of \(m) tracked").font(.footnote).foregroundStyle(.secondary)
                }
            }
            if let p = head.today["pitch_mean"] as? Double {
                Text(String(format: "Mean head pitch %.1f° forward", p)).font(.footnote).foregroundStyle(.secondary)
            }
            HStack {
                Circle().fill(head.connected ? Color.green : Color.secondary).frame(width: 8, height: 8)
                Text(head.status).font(.footnote)
                Spacer()
                if let t = head.tilt {
                    Text(String(format: "%.0f°", t)).font(.body.monospacedDigit())
                        .foregroundStyle(t >= head.threshold ? Color.orange : Color.primary)
                }
            }
            if head.connected {
                Button("Set upright (sit straight, look ahead, tap)") { head.setUpright() }
                Toggle("Looking down reads negative: flip", isOn: $head.flipped)
            }
            Stepper(value: $head.threshold, in: 5...45, step: 5) {
                Text("Forward head beyond \(Int(head.threshold))°")
            }
        } header: {
            Text("AirPods head tilt")
        } footer: {
            Text("Only while the Log app is open in front: iOS gives headphone motion to apps in the background only when they play audio. A minute counts as forward head when at least half its samples are beyond the threshold.")
        }
    }
}
