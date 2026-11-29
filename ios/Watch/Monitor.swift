import CoreMotion
import Foundation
import HealthKit
import WatchKit

/// Habit watch: a workout session (the only way a watchOS app keeps the motion sensors and can buzz with the screen
/// off) feeding the Pebble's detector at 25 Hz, buzzing on an episode, and logging to the database
/// (public.app_applewatch_log): episodes, alerts, false alarms with their window's features, and a row per minute with
/// heart rate, motion and battery, so the trial can tell what it costs in battery per hour.
@MainActor
final class Monitor: NSObject, ObservableObject {
    static let shared = Monitor()

    @Published private(set) var running = false
    @Published private(set) var status = "Off"
    @Published private(set) var heartRate: Int?
    @Published private(set) var lastAlert: (at: Date, region: HabitRegion)?
    @Published private(set) var episodesToday = 0
    @Published private(set) var liveRegion = HabitRegion.none
    @Published var vibrate: Bool { didSet { defaults.set(vibrate, forKey: "vibrate"); response.enabled = vibrate } }

    private let defaults = UserDefaults.standard
    private let health = HKHealthStore()
    private let motion = CMMotionManager()
    private let motionQueue = OperationQueue()
    private var session: HKWorkoutSession?
    private var builder: HKLiveWorkoutBuilder?
    private let detector: HabitDetector
    private var response = HabitResponse()
    private var negatives: HabitNegatives
    private var t0 = Date()
    private var vibratingUntil = 0
    private var lastWindow: [Int]?
    private var lastAlertRegion = HabitRegion.none
    private var seq = 0
    // the current minute's sums
    private var minuteStart = Date()
    private var mMotion = 0, mGyro = 0, mN = 0, mNear = 0
    private var mGrav = [0, 0, 0]

    override init() {
        let cfg = (try? JSONDecoder().decode(HabitConfig.self, from: defaults.data(forKey: "habitConfig") ?? Data()))
            ?? HabitConfig.pebbleDefaults
        detector = HabitDetector(cfg: cfg)
        negatives = (try? JSONDecoder().decode(HabitNegatives.self, from: defaults.data(forKey: "negatives") ?? Data()))
            ?? HabitNegatives()
        vibrate = defaults.object(forKey: "vibrate") as? Bool ?? true
        super.init()
        detector.negatives = negatives
        response.enabled = vibrate
        motionQueue.maxConcurrentOperationCount = 1
        WKInterfaceDevice.current().isBatteryMonitoringEnabled = true
    }

    var regions: [RegionProto] { detector.cfg.regions }
    var calibratedAny: Bool { defaults.bool(forKey: "calibrated") }

    // MARK: session

    func start() async {
        guard !running else { return }
        let share: Set<HKSampleType> = [HKObjectType.workoutType()]
        let read: Set<HKObjectType> = [HKQuantityType(.heartRate)]
        do {
            try await health.requestAuthorization(toShare: share, read: read)
            let conf = HKWorkoutConfiguration()
            conf.activityType = .mindAndBody
            conf.locationType = .indoor
            let s = try HKWorkoutSession(healthStore: health, configuration: conf)
            let b = s.associatedWorkoutBuilder()
            b.dataSource = HKLiveWorkoutDataSource(healthStore: health, workoutConfiguration: conf)
            s.delegate = self
            b.delegate = self
            session = s
            builder = b
            s.startActivity(with: Date())
            try await b.beginCollection(at: Date())
            startMotion()
            running = true
            status = "Watching"
            record("session_start", ["battery": battery])
            Uploader.shared.flush()
        } catch {
            status = "Couldn't start: \(error.localizedDescription)"
        }
    }

    func stop(_ why: String = "user") {
        guard running else { return }
        motion.stopDeviceMotionUpdates()
        session?.end()
        let b = builder
        Task { try? await b?.endCollection(at: Date()); b?.discardWorkout() }   // not a workout: keep it out of Health
        session = nil
        builder = nil
        running = false
        status = "Off"
        flushMinute()
        record("session_end", ["why": why, "battery": battery])
        Uploader.shared.flush()
    }

    private var battery: Int {
        let l = WKInterfaceDevice.current().batteryLevel
        return l < 0 ? -1 : Int((l * 100).rounded())
    }

    private var charging: Bool {
        let s = WKInterfaceDevice.current().batteryState
        return s == .charging || s == .full
    }

    // MARK: motion

    private func startMotion() {
        guard motion.isDeviceMotionAvailable else { status = "No motion sensors"; return }
        t0 = Date()
        minuteStart = Date()
        motion.deviceMotionUpdateInterval = 1.0 / Double(detector.cfg.sampleHz)
        motion.startDeviceMotionUpdates(to: motionQueue) { [weak self] m, _ in
            guard let m else { return }
            // gravity + user acceleration = what an accelerometer reads, in g -> mG (gravity's direction, as Pebble)
            let a = HVec(x: Int(((m.gravity.x + m.userAcceleration.x) * 1000).rounded()),
                         y: Int(((m.gravity.y + m.userAcceleration.y) * 1000).rounded()),
                         z: Int(((m.gravity.z + m.userAcceleration.z) * 1000).rounded()))
            let k = 180 / Double.pi * 10
            let g = HVec(x: Int((m.rotationRate.x * k).rounded()), y: Int((m.rotationRate.y * k).rounded()),
                         z: Int((m.rotationRate.z * k).rounded()))
            Task { @MainActor in self?.sample(a, g) }
        }
    }

    private func sample(_ a: HVec, _ g: HVec) {
        let t = Int(Date().timeIntervalSince(t0) * 1000)
        let (e, ep) = detector.feed(tMs: t, accel: a, gyro: g, vibrating: t < vibratingUntil)
        if let w = detector.takeWindow() { lastWindow = w }
        guard running else { return }   // calibrating with the session off: only the gravity estimate matters
        let lr = detector.state == .idle ? HabitRegion.none : detector.region
        if lr != liveRegion { liveRegion = lr }   // published only on a change (25 Hz otherwise)
        mMotion += detector.fineMg
        mGyro += detector.gyroFineDps10
        let gv = detector.gravity
        mGrav[0] += gv.x; mGrav[1] += gv.y; mGrav[2] += gv.z
        if detector.currentRegion != .none { mNear += 1 }
        mN += 1
        if let ep {
            switch e {
            case .start:
                episodesToday += 1
                var f: [String: Any] = ["region": ep.region.name, "ms": ep.durationMs, "conf": ep.confidence]
                if let w = lastWindow { f["features"] = w }
                record("episode_start", f)
            case .end:
                record("episode_end", ["region": ep.region.name, "ms": ep.durationMs, "conf": ep.confidence])
            default: break
            }
        }
        if let level = response.on(e, tMs: t, episode: ep) { alert(level, region: ep?.region ?? detector.region, t: t) }
        if Date().timeIntervalSince(minuteStart) >= 60 { flushMinute() }
    }

    private func alert(_ level: Int, region: HabitRegion, t: Int) {
        let dev = WKInterfaceDevice.current()
        switch level {
        case 1: dev.play(.directionUp)
        case 2: dev.play(.retry)
        default:
            dev.play(.notification)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { dev.play(.notification) }
        }
        vibratingUntil = t + (level >= 3 ? 1400 : 700)   // the motor shakes the accelerometer: not motion
        lastAlert = (Date(), region)
        lastAlertRegion = region
        record("alert", ["level": level, "region": region.name])
        Uploader.shared.flush()
    }

    /// "Not a habit": within a minute of an alert; the window is remembered so the same motion there doesn't start one.
    func falseAlarm() {
        guard let a = lastAlert, Date().timeIntervalSince(a.at) < 60 else { return }
        var f: [String: Any] = ["region": a.region.name, "after_s": Int(Date().timeIntervalSince(a.at))]
        if let w = lastWindow {
            negatives.add(a.region, w)
            detector.negatives = negatives
            defaults.set(try? JSONEncoder().encode(negatives), forKey: "negatives")
            f["features"] = w
        }
        record("false_alarm", f)
        lastAlert = nil
        WKInterfaceDevice.current().play(.success)
        Uploader.shared.flush()
    }

    // MARK: calibration

    var gravityNow: HVec { detector.gravity }

    func calibrate(_ r: HabitRegion) {
        if !calibratedAny {   // the first calibrated region replaces the Pebble's defaults
            for i in detector.cfg.regions.indices { detector.cfg.regions[i].enabled = false }
            defaults.set(true, forKey: "calibrated")
        }
        detector.calibrate(r)
        saveConfig()
        let g = detector.gravity
        record("calibrate", ["region": r.name, "gx": g.x, "gy": g.y, "gz": g.z])
        objectWillChange.send()
    }

    func resetCalibration() {
        detector.cfg = HabitConfig.pebbleDefaults
        defaults.set(false, forKey: "calibrated")
        negatives = HabitNegatives()
        detector.negatives = negatives
        defaults.removeObject(forKey: "negatives")
        saveConfig()
        record("calibrate", ["region": "reset"])
        objectWillChange.send()
    }

    private func saveConfig() { defaults.set(try? JSONEncoder().encode(detector.cfg), forKey: "habitConfig") }

    /// Motion sensing for calibrating while the session is off.
    func ensureMotionForCalibration() {
        if !running && !motion.isDeviceMotionActive { startMotion() }
    }

    func stopCalibrationMotion() {
        if !running { motion.stopDeviceMotionUpdates() }
    }

    // MARK: logging

    private func record(_ kind: String, _ fields: [String: Any]) {
        seq += 1
        Uploader.shared.add(record: ["at": Uploader.iso(Date()), "kind": kind, "seq": seq % 100000, "fields": fields])
    }

    private func flushMinute() {
        guard mN > 0 else { minuteStart = Date(); return }
        var m: [String: Any] = ["at": Uploader.iso(minuteStart), "motion": mMotion / mN, "gyro": mGyro / mN,
                                "gx": mGrav[0] / mN, "gy": mGrav[1] / mN, "gz": mGrav[2] / mN,
                                "battery": battery, "charging": charging, "near_s": mNear / detector.cfg.sampleHz,
                                "state": running ? "watching" : "off"]
        if let hr = heartRate { m["hr"] = hr }
        Uploader.shared.add(minute: m)
        mMotion = 0; mGyro = 0; mN = 0; mNear = 0; mGrav = [0, 0, 0]
        minuteStart = Date()
        if Calendar.current.component(.minute, from: minuteStart) % 5 == 0 { Uploader.shared.flush() }
    }
}

extension Monitor: HKWorkoutSessionDelegate, HKLiveWorkoutBuilderDelegate {
    nonisolated func workoutSession(_ s: HKWorkoutSession, didChangeTo to: HKWorkoutSessionState,
                                    from: HKWorkoutSessionState, date: Date) {
        if to == .ended || to == .stopped {
            Task { @MainActor in if self.running { self.stop("system: session \(to.rawValue)") } }
        }
    }

    nonisolated func workoutSession(_ s: HKWorkoutSession, didFailWithError error: Error) {
        Task { @MainActor in self.stop("failed: \(error.localizedDescription)") }
    }

    nonisolated func workoutBuilderDidCollectEvent(_ b: HKLiveWorkoutBuilder) {}

    nonisolated func workoutBuilder(_ b: HKLiveWorkoutBuilder, didCollectDataOf types: Set<HKSampleType>) {
        let hrType = HKQuantityType(.heartRate)
        guard types.contains(hrType),
              let q = b.statistics(for: hrType)?.mostRecentQuantity() else { return }
        let bpm = Int(q.doubleValue(for: HKUnit.count().unitDivided(by: .minute())).rounded())
        Task { @MainActor in self.heartRate = bpm }
    }
}
