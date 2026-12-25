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
    /// Labs 'habit_buzz_trial' (#86): in buzz + competing response weeks, the instruction shown at a bout's first buzz.
    @Published private(set) var crPrompt: (at: Date, text: String)?
    /// Lab 'habit_label_prompts' (#1154): the open Yes / No label prompt on a random detected bout or a random awake
    /// moment (the detector's precision and misses; the It was / Not a habit taps only come when a buzz annoys)
    @Published private(set) var labelPrompt: LabelPrompt?
    struct LabelPrompt { let id: String; let at: Date; let sample: String; let region: String? }
    @Published var vibrate: Bool { didSet { defaults.set(vibrate, forKey: "vibrate"); response.enabled = vibrate } }
    @Published var smartVibesOn: Bool { didSet { defaults.set(smartVibesOn, forKey: "smartVibes") } }
    /// How a habit buzz feels: light taps went unnoticed (2026-11-30: 40 alerts an hour, none felt), the old haptics
    /// were "too noisy". Firm is the default; the watch's Silent Mode takes the sound off any of them.
    @Published var buzzStrength: BuzzStrength { didSet { defaults.set(buzzStrength.rawValue, forKey: "buzzStrength") } }
    /// Habit buzzes paused by hand until then (2026-12-05: "I click stop for habits but I intend for Bluetooth etc to
    /// still work"). Only the buzzes stop: the session, the minute rows (heart rate, motion), beacons, chores and BM
    /// capture carry on, and episodes are still detected and recorded (paused: true; their alerts as alert_quiet why
    /// 'paused', never a trial's silent arm). Kept across restarts of the session.
    @Published private(set) var buzzPausedUntil: Date?

    private let defaults = UserDefaults.standard
    private let health = HKHealthStore()
    private let motion = CMMotionManager()
    private let motionQueue: OperationQueue = { let q = OperationQueue(); q.maxConcurrentOperationCount = 1; return q }()
    nonisolated(unsafe) private var batch: [(HVec, HVec)] = []   // touched only on motionQueue (serial)
    private var session: HKWorkoutSession?
    private var builder: HKLiveWorkoutBuilder?
    private let detector: HabitDetector
    private var response = HabitResponse()
    private var negatives: HabitNegatives
    private var t0 = Date()
    private var vibratingUntil = 0
    private var lastWindow: [Int]?
    private var lastAlertRegion = HabitRegion.none
    // Labs 'watch_habit_bouts': episodes less than boutGapMs apart are one bout, buzzed at most boutMaxBuzzes times
    private let boutGapMs = 60_000, boutMaxBuzzes = 3
    private var boutBuzzes = 0
    // Labs 'watch_buzz_trial': each bout gets Light, Firm or Strong at random (nil: the picker's strength), so the
    // daily run can compare them like the vibe trials (analysis/vibe_trials.py)
    private var boutStrength: BuzzStrength?
    /// Labs 'habit_buzz_trial' option 'mrt' (#165): this episode's draw (id, p, buzz / silent / unavailable), logged
    /// on its start, end and alerts so analysis/habit_mrt.py can pair them offline
    private var mrt: (id: String, p: Double, arm: String, why: String?)?
    /// Labs 'habit_cap_mrt' (#2149): this episode's draw at its first alert past the bout cap (buzz / silent), logged
    /// on that alert and the episode's end; nil until the episode hits the cap
    private var capMrt: (id: String, p: Double, arm: String)?
    private var lastEpisodeEndMs = Int.min / 2
    /// Labs 'habit_raw_windows' (#170): the open bout (episodes under a minute apart), whose raw motion goes up when it
    /// closes (75 s after its last episode, past the 60 s an It was / Not a habit tap can take)
    private struct HabitBout {
        var first: Date
        var last: Date
        var episodes = 0
        var regions = Set<String>()
        var taps: [String] = []
    }
    private var habitBout: HabitBout?
    /// Habit buzzes in the last hour, for the shared budget's habit_per_hour (Uploader.budget)
    private var buzzTimes: [Date] = []
    private var runningSince = Date()
    /// a start in progress (the phone's handle and a resume on open both landing at once made two sessions, the second
    /// ending the first)
    private var starting = false
    private var autoRestarts: [Date] = []
    /// watching minutes in a row, off the charger, with no heart rate: the session can stay 'running' while its
    /// builder delivers none (12-07 18:57 ET on, 8 days, no state change after a Hevy lift; #981), so 90 of them
    /// recycle it (longer than a lift, so another app's workout isn't ended by ours). Only moving minutes count
    /// (motion >= 10: worn 21 d median 77-99, on a charger / table 1-2), so a watch lying off the wrist never
    /// recycles; still minutes neither count nor reset. At most 3 recycles a day: a real HR outage the restart
    /// doesn't fix isn't ended every 90 min (#1364).
    private var hrQuietMin = 0
    /// the last flushed minute was on the charger: smart vibes skip that minute and the next (the flag can lag, #2387)
    private var lastMinuteCharging = false
    private var hrQuietStops: [Date] = []
    /// how and when the last session ended (in memory)
    private(set) var lastEnd: (why: String, at: Date)?
    /// another app's workout took the session in the last 90 min: an open of this app doesn't start ours over it
    var yieldingToWorkout: Bool {
        guard let e = lastEnd, e.why == "another_workout" else { return false }
        return Date().timeIntervalSince(e.at) < 5400
    }
    /// the last HKWorkoutSession error, so an end that follows it is recorded with its reason
    private var lastSessionError: (at: Date, why: String, code: Int, text: String)?
    private var seq = 0
    // the current minute's sums
    private var minuteStart = Date()
    private var mMotion = 0, mGyro = 0, mN = 0, mNear = 0
    private var mGrav = [0, 0, 0]
    private var mHr = 0, mHrN = 0
    /// when the last heart rate came in, and when a stale battery state was last recorded (#2263)
    private var lastHrAt: Date?
    private var batteryStaleLogged: Date?
    /// when battery monitoring was last re-armed: at most every 10 min (#2387; the getter runs every flush and BM check)
    private var batteryRearmedAt: Date?
    private var smart: SmartVibes

    override init() {
        let cfg = (try? JSONDecoder().decode(HabitConfig.self, from: defaults.data(forKey: "habitConfig") ?? Data()))
            ?? HabitConfig.pebbleDefaults
        detector = HabitDetector(cfg: cfg)
        negatives = (try? JSONDecoder().decode(HabitNegatives.self, from: defaults.data(forKey: "negatives") ?? Data()))
            ?? HabitNegatives()
        vibrate = defaults.object(forKey: "vibrate") as? Bool ?? true
        smartVibesOn = defaults.object(forKey: "smartVibes") as? Bool ?? true
        buzzStrength = BuzzStrength(rawValue: defaults.string(forKey: "buzzStrength") ?? "") ?? .firm
        smart = (try? JSONDecoder().decode(SmartVibes.self, from: defaults.data(forKey: "smart") ?? Data())) ?? SmartVibes()
        buzzPausedUntil = defaults.object(forKey: "buzzPausedUntil") as? Date
        super.init()
        detector.negatives = negatives
        response.enabled = vibrate
        motionQueue.maxConcurrentOperationCount = 1
        WKInterfaceDevice.current().isBatteryMonitoringEnabled = true
    }

    var regions: [RegionProto] { detector.cfg.regions }
    var calibratedAny: Bool { defaults.bool(forKey: "calibrated") }

    // MARK: session

    /// via: how it was started (hand, phone, resume, reminder, control, bm, auto), recorded with session_start.
    /// A start that fails is recorded too ('session_start_failed': the step and the error), since 2026-12-04 the
    /// phone's startWatchApp (ok) at 14:58 left no trace of why no session followed.
    func start(via: String = "hand") async {
        guard !running, !starting else {
            if via == "phone" || via == "auto" { record("start_skipped", ["via": via, "running": running, "starting": starting]) }
            return
        }
        starting = true
        defer { starting = false }
        var step = "authorize"
        var made: HKWorkoutSession?
        do {
            // already allowed: no request (a launch in the background by the phone can't show its sheet)
            if health.authorizationStatus(for: HKObjectType.workoutType()) != .sharingAuthorized {
                let share: Set<HKSampleType> = [HKObjectType.workoutType()]
                let read: Set<HKObjectType> = [HKQuantityType(.heartRate)]
                try await health.requestAuthorization(toShare: share, read: read)
            }
            step = "create"
            let conf = HKWorkoutConfiguration()
            conf.activityType = sessionActivityType
            conf.locationType = .indoor
            let s = try HKWorkoutSession(healthStore: health, configuration: conf)
            made = s
            let b = s.associatedWorkoutBuilder()
            b.dataSource = HKLiveWorkoutDataSource(healthStore: health, workoutConfiguration: conf)
            let energy = applyEnergyLab(b, type: conf.activityType)
            s.delegate = self
            b.delegate = self
            session = s
            builder = b
            step = "begin"
            s.startActivity(with: Date())
            try await b.beginCollection(at: Date())
            startMotion()
            Beacons.shared.start()
            running = true
            status = "Watching"
            runningSince = Date()
            if let lost = SessionKeeper.shared.takeLost() { record("session_lost", lost) }   // the last run died
            SessionKeeper.shared.started()
            var sf: [String: Any] = ["battery": battery, "energy": energy, "via": via, "chore_buzz": ChoreAlerts.shared.buzz]
            if let u = buzzPausedUntil, buzzesPaused { sf["buzz_paused_until"] = Uploader.iso(u) }
            record("session_start", sf)
            expireBuzzPause()
            if let f = SessionKeeper.shared.minute(battery: battery, charging: charging, runningSince: runningSince) {
                record("alive", f)
            }
            Uploader.shared.flush()
        } catch {
            let ns = error as NSError
            made?.end()   // started but not collecting: not left running unwatched (its callbacks no longer match)
            session = nil
            builder = nil
            status = "Couldn't start: \(error.localizedDescription)"
            record("session_start_failed", ["via": via, "step": step, "domain": ns.domain, "code": ns.code,
                                            "error": String(ns.localizedDescription.prefix(200)), "battery": battery,
                                            "app_state": WKApplication.shared().applicationState.rawValue])
            Uploader.shared.flush()
        }
    }

    /// The iPhone's startWatchApp landed (AppDelegate.handle): logged, so a phone_start ok with no session after it
    /// says whether the watch side was reached at all. A start from the phone also overrides a stop by hand.
    func startFromPhone() async {
        record("phone_handle", ["running": running, "starting": starting,
                                "app_state": WKApplication.shared().applicationState.rawValue])
        if running { Uploader.shared.flush(); return }
        await start(via: "phone")
    }

    /// Labs 'watch_session_energy' (the poll's labs.session_no_energy), #48. The flat ~4.1 kcal/min floor (apple_health
    /// .flat_energy_minutes) is the Watch's own energy for a Mind and Body session: Health has it under "<name>'s Apple
    /// Watch", never under this app (which may only share workouts, so its builder never collected energy), and turning
    /// collection off ("on") left the floor as it was (53.8 floor min / session hour vs 48.3, 2026-12-04). The floor at
    /// or above a brisk walk is also what credits every session minute as exercise. So the other options change the
    /// session's activity type, whose energy model is what writes the floor: "walking" (indoor walk: steps and heart
    /// rate) or "cooldown". Motion, heart rate and the background runtime are the same for any workout session.
    private var sessionActivityType: HKWorkoutActivityType {
        switch Uploader.shared.labs["session_no_energy"] {
        case "walking": return .walking
        case "cooldown": return .cooldown
        default: return .mindAndBody
        }
    }

    /// Collection off for every option but "off" (Lab off: as before); returns the label recorded with the session
    /// start / recovery for the Lab's comparison (applewatch.session_windows): "on" (Mind and Body, energy collected),
    /// "off" (Mind and Body, collection off), "walking" or "cooldown" (the session's type, collection off).
    private func applyEnergyLab(_ b: HKLiveWorkoutBuilder, type: HKWorkoutActivityType) -> String {
        let label = type == .walking ? "walking" : type == .cooldown ? "cooldown"
            : Uploader.shared.labs["session_no_energy"] == "on" ? "off" : "on"
        guard label != "on", let ds = b.dataSource else { return label == "off" ? "on" : label }
        ds.disableCollection(for: HKQuantityType(.activeEnergyBurned))
        ds.disableCollection(for: HKQuantityType(.basalEnergyBurned))
        return label
    }

    /// watchOS relaunched the app after it ended mid-session (a crash or the system ending it): the session is still
    /// live. Before, nothing took it back, and the system later saved it as a Mind and Body workout (11-30 11:22-15:54,
    /// 12-01 8:56-13:45 reached Health; Oura imported them as activity). Now it carries on as the habit watch; one
    /// started meanwhile wins and the recovered one is ended and discarded.
    func recovered(_ s: HKWorkoutSession) {
        let b = s.associatedWorkoutBuilder()
        if running || starting {
            s.end()
            Task { try? await b.endCollection(at: Date()); b.discardWorkout() }
            record("session_recovered", ["kept": false])
            return
        }
        if b.dataSource == nil {
            b.dataSource = HKLiveWorkoutDataSource(healthStore: health, workoutConfiguration: s.workoutConfiguration)
        }
        let energy = applyEnergyLab(b, type: s.workoutConfiguration.activityType)
        s.delegate = self
        b.delegate = self
        session = s
        builder = b
        startMotion()
        Beacons.shared.start()
        running = true
        status = "Watching"
        runningSince = Date()
        var f: [String: Any] = ["kept": true, "battery": battery, "energy": energy, "chore_buzz": ChoreAlerts.shared.buzz]
        if let lost = SessionKeeper.shared.takeLost() { f["lost"] = lost }
        SessionKeeper.shared.started()
        record("session_recovered", f)
        Uploader.shared.flush()
    }

    // MARK: habit buzz pause

    /// Paused now (a pause whose time has passed is over; expireBuzzPause records its end on the next minute).
    var buzzesPaused: Bool { buzzPausedUntil.map { Date() < $0 } ?? false }

    /// Pause the habit buzzes until `until` (choice: "1h" / "3h" / "5am"; via: home / settings). Recorded as
    /// 'habit_pause' (until, via, choice, running); a new pause replaces the one before.
    func pauseBuzzes(until: Date, choice: String, via: String) {
        buzzPausedUntil = until
        defaults.set(until, forKey: "buzzPausedUntil")
        record("habit_pause", ["until": Uploader.iso(until), "choice": choice, "via": via, "running": running,
                               "min": Int((until.timeIntervalSinceNow / 60).rounded())])
        lastAlert = nil
        crPrompt = nil
        WKInterfaceDevice.current().play(.click)
        Uploader.shared.flush()
    }

    /// Buzzes back on (via: home / settings by hand, "expired" when the pause ran out, "start" for a pause cleared by a
    /// new session that found it over). Recorded as 'habit_resume'.
    func resumeBuzzes(via: String) {
        guard let until = buzzPausedUntil else { return }
        buzzPausedUntil = nil
        defaults.removeObject(forKey: "buzzPausedUntil")
        record("habit_resume", ["via": via, "until": Uploader.iso(until), "early": Date() < until])
        if via != "expired" { WKInterfaceDevice.current().play(.click) }
        Uploader.shared.flush()
    }

    /// Every minute: a pause whose time has passed ends (recorded once).
    private func expireBuzzPause() {
        if let u = buzzPausedUntil, Date() >= u { resumeBuzzes(via: "expired") }
    }

    /// Ends the session: every log stops (minutes, beacons, habits). why: "user" only from the confirmed "Stop all
    /// logging" (Settings, "Stop all logging until 5 AM?", detail confirmed: true; the home screen only pauses the
    /// habit buzzes since 2026-12-05), "bm_capture_done" when a bowel-movement capture ends the session it started; otherwise how it
    /// ended: "another_workout" (another app's workout took over: HKError 8), "system_user_exit" (ended from the
    /// system's workout UI: HKError 9), "system_ended" / "system_stopped" (the state changed without an error),
    /// "failed" (any other error; its domain / code in the record). 2026-12-04: a one-tap Stop 8 s after a buzz
    /// logged 'user' and kept it off all evening, so every reason but those two comes back by itself (restartSoon,
    /// the reminders, the phone's keeper).
    func stop(_ why: String, detail: [String: Any] = [:]) {
        guard running else { return }
        closeHabitBout()
        motion.stopDeviceMotionUpdates()
        VibePlayer.shared.stop(why: "session_end")
        Beacons.shared.stop()
        session?.end()
        let b = builder
        Task { try? await b?.endCollection(at: Date()); b?.discardWorkout() }   // not a workout: keep it out of Health
        session = nil
        builder = nil
        running = false
        let byUser = why == "user" || why == "bm_capture_done"
        lastEnd = (why, Date())
        status = byUser ? "Off" : "Stopped (\(why))"
        flushMinute()
        // by hand: no "habit watch is off" reminders until tomorrow; otherwise they go off (SessionKeeper)
        SessionKeeper.shared.stopped(byUser: byUser)
        var f: [String: Any] = ["why": why, "battery": battery, "ran_min": Int(Date().timeIntervalSince(runningSince) / 60),
                                "app_state": WKApplication.shared().applicationState.rawValue]
        for (k, v) in detail { f[k] = v }
        record("session_end", f)
        Uploader.shared.flush()
        // not by hand: back on by itself, except over another app's workout (starting ours would end it; the
        // reminders and the phone, on that workout reaching Health, bring it back) or the system's own end button
        if !byUser && why != "another_workout" && why != "system_user_exit" { restartSoon(after: why) }
    }

    /// A few seconds after an end that wasn't by hand: start again (works while the app is in front or still has its
    /// background time; otherwise the failure is recorded and the reminders / the phone take over). At most 3 in 30
    /// min, so a session that keeps failing doesn't loop.
    private func restartSoon(after why: String) {
        autoRestarts.removeAll { Date().timeIntervalSince($0) > 1800 }
        guard autoRestarts.count < 3 else {
            record("auto_restart_skipped", ["after": why, "recent": autoRestarts.count])
            return
        }
        autoRestarts.append(Date())
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(3))
            guard !self.running, SessionKeeper.shared.wanted else { return }
            await self.start(via: "auto")
        }
    }

    private var battery: Int {
        let l = WKInterfaceDevice.current().batteryLevel
        return l < 0 ? -1 : Int((l * 100).rounded())
    }

    private var charging: Bool {
        let s = WKInterfaceDevice.current().batteryState
        return s == .charging || s == .full
    }

    /// On the charger the Watch reads no heart rate, so a charging / full state with heart rate in the last 2 min is
    /// stale (#2263: 38 h of 'charging' at a frozen 100 % while worn, 12-18). Then the battery monitoring is re-armed
    /// so watchOS refreshes the state (at most every 10 min, #2387), a 'battery_stale' record goes up at most once an
    /// hour, and it counts as worn. Callers that log the level read it before this (a fresh re-arm can read -1).
    var onCharger: Bool {
        guard charging else { return false }
        guard let h = lastHrAt, Date().timeIntervalSince(h) < 120 else { return true }
        guard batteryRearmedAt.map({ Date().timeIntervalSince($0) > 600 }) ?? true else { return false }
        batteryRearmedAt = Date()
        let dev = WKInterfaceDevice.current()
        let state = dev.batteryState.rawValue, level = battery
        dev.isBatteryMonitoringEnabled = false
        dev.isBatteryMonitoringEnabled = true
        if batteryStaleLogged.map({ Date().timeIntervalSince($0) > 3600 }) ?? true {
            batteryStaleLogged = Date()
            record("battery_stale", ["state": state, "battery": level, "after": dev.batteryState.rawValue,
                                     "battery_after": battery])
        }
        return false
    }

    // MARK: motion

    private func startMotion() {
        guard motion.isDeviceMotionAvailable else { status = "No motion sensors"; return }
        t0 = Date()
        minuteStart = Date()
        motion.deviceMotionUpdateInterval = 1.0 / Double(detector.cfg.sampleHz)
        motion.startDeviceMotionUpdates(to: motionQueue) { [weak self] m, _ in
            guard let m else { return }
            MotionRing.shared.append(m)   // the last hour, for bowel movement windows (BMCapture.swift)
            // gravity + user acceleration = what an accelerometer reads, in g -> mG (gravity's direction, as Pebble)
            let a = HVec(x: Int(((m.gravity.x + m.userAcceleration.x) * 1000).rounded()),
                         y: Int(((m.gravity.y + m.userAcceleration.y) * 1000).rounded()),
                         z: Int(((m.gravity.z + m.userAcceleration.z) * 1000).rounded()))
            let k = 180 / Double.pi * 10
            let g = HVec(x: Int((m.rotationRate.x * k).rounded()), y: Int((m.rotationRate.y * k).rounded()),
                         z: Int((m.rotationRate.z * k).rounded()))
            // to the main actor five at a time (every 200 ms), not one task per sample: 25 tasks a second kept the
            // main thread busy enough that the app sometimes wouldn't open while watching (2026-11-30)
            guard let self else { return }
            self.batch.append((a, g))
            if self.batch.count >= 5 {
                let b = self.batch
                self.batch.removeAll(keepingCapacity: true)
                Task { @MainActor in for (a, g) in b { self.sample(a, g) } }
            }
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
                if t - lastEpisodeEndMs > boutGapMs {   // a new bout
                    boutBuzzes = 0
                    boutStrength = Uploader.shared.labs["buzz_trial"] == "on" ? BuzzStrength.allCases.randomElement() : nil
                }
                var f: [String: Any] = ["region": ep.region.name, "ms": ep.durationMs, "conf": ep.confidence]
                if let w = lastWindow { f["features"] = w }
                if buzzesPaused { f["paused"] = true }   // buzzes paused by hand: no buzz, not a trial's silent arm
                mrt = drawMrt()
                capMrt = nil
                if let m = mrt {
                    f["mrt"] = m.id; f["mrt_p"] = m.p; f["mrt_arm"] = m.arm; f["mrt_avail"] = m.arm == "unavailable" ? 0 : 1
                    if let w = m.why { f["mrt_why"] = w }   // why no draw (#165 round 2: availability by reason)
                    f["mrt_bout_buzzes"] = boutBuzzes       // buzzes earlier in this bout (decision-time context)
                }
                record("episode_start", f)
                if let b = habitBout, Date().timeIntervalSince(b.last) > Double(boutGapMs) / 1000 { closeHabitBout() }
                if habitBout == nil {
                    habitBout = HabitBout(first: Date().addingTimeInterval(-Double(ep.durationMs) / 1000), last: Date())
                    askLabel(sample: "detected", region: ep.region.name)
                }
                habitBout?.episodes += 1
                habitBout?.regions.insert(ep.region.name)
            case .end:
                lastEpisodeEndMs = t
                habitBout?.last = Date()
                var f: [String: Any] = ["region": ep.region.name, "ms": ep.durationMs, "conf": ep.confidence]
                if let m = mrt { f["mrt"] = m.id }
                if let c = capMrt { f["cap_mrt"] = c.id; f["cap_mrt_p"] = c.p; f["cap_mrt_arm"] = c.arm }
                record("episode_end", f)
            default: break
            }
        }
        if let level = response.on(e, tMs: t, episode: ep) { alert(level, region: ep?.region ?? detector.region, t: t) }
        if Date().timeIntervalSince(minuteStart) >= 60 { flushMinute() }
    }

    /// Why habit buzzes are quiet now: paused by hand ("paused", first: the MRT logs it as unavailable and the week
    /// trial leaves it out), asleep (the smart-vibes rule), or in bed / the bathroom (Home Assistant, polled every
    /// minute; a poll older than 3 min doesn't count). nil: buzz.
    var quietReason: String? {
        if buzzesPaused { return "paused" }
        if smart.asleep { return "asleep" }
        if let q = Uploader.shared.serverQuiet, Date().timeIntervalSince(q.at) < 180 { return q.reason }
        return nil
    }

    /// Labs 'habit_buzz_trial' (#86): this week's arm from the poll (buzz / buzz_cr / silent), kept offline until the
    /// week it was drawn for ends; nil when the trial is off.
    var buzzArm: String? {
        let l = Uploader.shared.labs
        guard let arm = l["habit_buzz_arm"], arm != "off",
              let until = Double(l["habit_buzz_until"] ?? ""), Date().timeIntervalSince1970 < until else { return nil }
        return arm
    }

    /// Labs 'habit_buzz_trial' option 'mrt' (#165): the poll's buzz probability per episode (0: off). Never with the
    /// week blocks: one Lab value picks one design, and a week arm still held offline wins.
    private var mrtP: Double {
        guard buzzArm == nil, let p = Double(Uploader.shared.labs["habit_mrt_p"] ?? ""), p > 0, p < 1 else { return 0 }
        return p
    }

    /// Labs 'habit_cap_mrt' (#2149): the poll's buzz probability at an episode's first past-cap alert (0: off). Never
    /// with the per-episode MRT or a week arm, so each decision has one design.
    private var capMrtP: Double {
        guard buzzArm == nil, mrtP == 0, let p = Double(Uploader.shared.labs["habit_cap_mrt_p"] ?? ""), p > 0, p < 1
        else { return 0 }
        return p
    }

    /// At an episode start: buzz with probability p or stay silent, drawn only when a buzz could play (habit buzz on,
    /// not quiet, inside the budget, under the bout cap); otherwise 'unavailable' (logged, not a decision point).
    private func drawMrt() -> (id: String, p: Double, arm: String, why: String?)? {
        let p = mrtP
        guard p > 0 else { return nil }
        buzzTimes.removeAll { Date().timeIntervalSince($0) > 3600 }
        let up = Uploader.shared
        var why: String? = nil
        if !vibrate { why = "vibrate_off" }
        else if let q = quietReason { why = q }
        else if up.budgetMaxPriority < 3 { why = "budget" }
        else if buzzTimes.count >= (up.budgetInt("habit_per_hour") ?? 120) { why = "hourly_cap" }
        else if up.labs["habit_bouts"] == "on" && boutBuzzes >= boutMaxBuzzes { why = "bout_cap" }
        let arm = why == nil ? (Double.random(in: 0..<1) < p ? "buzz" : "silent") : "unavailable"
        return (String(Int(Date().timeIntervalSince1970 * 1000)), p, arm, why)
    }

    private func alert(_ level: Int, region: HabitRegion, t: Int) {
        let arm = buzzArm
        let mrtSilent = mrt?.arm == "silent" ? "mrt_silent" : nil
        if let why = quietReason ?? (arm == "silent" ? "trial_silent" : mrtSilent) {   // still logged, so the episode counts; no buzz
            lastAlertRegion = region
            var f: [String: Any] = ["level": level, "region": region.name, "why": why]
            if let arm { f["arm"] = arm }
            if let m = mrt { f["mrt"] = m.id }
            record("alert_quiet", f)
            return
        }
        // Labs 'watch_habit_bouts' (2026-12-01): a bout of episodes (gaps under a minute) buzzes at most 3 times,
        // rising across the bout; the first evening's 231 buzzes would have been 105. The rest are logged, not buzzed.
        // the shared notification budget (2026-12-03): habit buzzes are priority 3; held when a quiet window lets
        // less through (the default night lets them through) or over the hourly cap. Logged, not buzzed.
        buzzTimes.removeAll { Date().timeIntervalSince($0) > 3600 }
        let up = Uploader.shared
        if up.budgetMaxPriority < 3 || buzzTimes.count >= (up.budgetInt("habit_per_hour") ?? 120) {
            lastAlertRegion = region
            record("alert_quiet", ["level": level, "region": region.name, "why": "budget",
                                   "window": up.budget["window"] as? String ?? ""])
            return
        }
        let bouts = Uploader.shared.labs["habit_bouts"] == "on"
        var capBuzz = false
        if bouts && boutBuzzes >= boutMaxBuzzes {
            // #2149: the episode's first capped alert draws buzz / silent (silent = today's behaviour); later capped
            // alerts in the same episode stay quiet whatever the draw
            let capP = capMrtP
            if capMrt == nil && capP > 0 {
                capMrt = (String(Int(Date().timeIntervalSince1970 * 1000)), capP, Double.random(in: 0..<1) < capP ? "buzz" : "silent")
                capBuzz = capMrt?.arm == "buzz"
            }
            if !capBuzz {
                lastAlertRegion = region
                var f: [String: Any] = ["level": level, "region": region.name, "why": "bout_cap"]
                if let c = capMrt { f["cap_mrt"] = c.id; f["cap_mrt_arm"] = c.arm }
                record("alert_quiet", f)
                return
            }
        }
        // one tap, then two, then three as the episode escalates (Strong: the old rising / retry / notification)
        let dev = WKInterfaceDevice.current()
        let n = capBuzz ? boutMaxBuzzes : bouts ? boutBuzzes + 1 : min(max(level, 1), 3)
        if bouts && !capBuzz { boutBuzzes += 1 }
        let strength = boutStrength ?? buzzStrength
        let p = strength.pattern(level: n)
        for (k, h) in p.enumerated() {
            DispatchQueue.main.asyncAfter(deadline: .now() + strength.gap * Double(k)) { dev.play(h) }
        }
        let ms = Int(strength.gap * 1000) * p.count + 400
        vibratingUntil = t + ms   // the motor shakes the accelerometer: not motion
        VibePlayer.shared.quietUntil = Date().addingTimeInterval(Double(ms) / 1000 + 0.2)   // over a wave; it carries on
        lastAlert = (Date(), region)
        lastAlertRegion = region
        buzzTimes.append(Date())
        var f: [String: Any] = ["level": level, "region": region.name, "strength": strength.rawValue]
        if bouts && !capBuzz { f["bout_buzz"] = n }
        if boutStrength != nil { f["trial"] = 1 }
        if let arm { f["arm"] = arm }
        if let m = mrt { f["mrt"] = m.id }
        if capBuzz, let c = capMrt { f["cap_mrt"] = c.id; f["cap_mrt_arm"] = c.arm }
        record("alert", f)
        if arm == "buzz_cr" && n == 1 {   // the bout's first buzz: the competing response, once
            let text = Uploader.shared.labs["habit_buzz_cr"] ?? "Clench your fists for 1 min"
            crPrompt = (Date(), text)
            record("cr_prompt", ["region": region.name, "text": text])
        }
        Uploader.shared.flush()
    }

    /// "Done" on the competing-response instruction (habit buzz trial).
    func crDone() {
        guard let p = crPrompt else { return }
        record("cr_done", ["after_s": Int(Date().timeIntervalSince(p.at))])
        crPrompt = nil
        WKInterfaceDevice.current().play(.click)
        Uploader.shared.flush()
    }

    /// "It was": within a minute of an alert, the buzz was right (the labels for the detector's precision).
    func confirmHabit() {
        guard let a = lastAlert, Date().timeIntervalSince(a.at) < 60 else { return }
        record("habit_confirm", ["region": a.region.name, "after_s": Int(Date().timeIntervalSince(a.at))])
        habitBout?.taps.append("habit")
        lastAlert = nil
        WKInterfaceDevice.current().play(.click)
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
        habitBout?.taps.append("not_habit")
        lastAlert = nil
        WKInterfaceDevice.current().play(.success)
        Uploader.shared.flush()
    }

    /// Lab 'habit_label_prompts' (#1154): ask with the poll's probability (detected: per new bout, habit_label_p;
    /// random: per worn minute with no bout open, habit_label_rand_h / 60), only when a habit buzz could play (not
    /// quiet, budget lets priority 3 through) and no prompt is open. The prompt and its p are logged, so
    /// analysis.habit_label_sample can weight by 1 / p; unanswered after 60 s it's logged skipped.
    private func askLabel(sample: String, region: String?) {
        let l = Uploader.shared.labs
        let p = sample == "detected" ? Double(l["habit_label_p"] ?? "") ?? 0
                                     : (Double(l["habit_label_rand_h"] ?? "") ?? 0) / 60
        guard p > 0, p < 1, labelPrompt == nil, quietReason == nil, Uploader.shared.budgetMaxPriority >= 3,
              Double.random(in: 0..<1) < p else { return }
        let id = String(Int(Date().timeIntervalSince1970 * 1000))
        labelPrompt = LabelPrompt(id: id, at: Date(), sample: sample, region: region)
        var f: [String: Any] = ["id": id, "sample": sample, "p": p]
        if let region { f["region"] = region }
        record("label_prompt", f)
        WKInterfaceDevice.current().play(.click)   // a light tap, not a habit buzz
        Uploader.shared.flush()
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(60))
            self?.answerLabel(nil, id: id)
        }
    }

    /// Yes / No on the label prompt (nil: skipped, also the 60 s timeout for that prompt's id).
    func answerLabel(_ yes: Bool?, id: String? = nil) {
        guard let q = labelPrompt, id == nil || q.id == id else { return }
        labelPrompt = nil
        record("label_answer", ["id": q.id, "answer": yes.map { $0 ? "yes" : "no" } ?? "skipped",
                                "after_s": Int(Date().timeIntervalSince(q.at))])
        if yes != nil { WKInterfaceDevice.current().play(.click) }
        Uploader.shared.flush()
    }

    /// The bout's raw motion to BMSession (Labs 'habit_raw_windows'; nothing goes up while it's off).
    private func closeHabitBout() {
        guard let b = habitBout else { return }
        habitBout = nil
        var meta: [String: Any] = ["episodes": b.episodes, "regions": b.regions.sorted()]
        if !b.taps.isEmpty { meta["taps"] = b.taps }
        BMSession.shared.captureHabitBout(first: b.first, last: b.last, meta: meta, labelled: !b.taps.isEmpty)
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

    // MARK: smart vibes

    private func smartMinute(hr: Int?, motion: Int) {
        if let hr { VibePlayer.shared.heartBpm = hr }
        let req = smart.onMinute(at: Date(), hr: hr, motion: motion)
        defaults.set(try? JSONEncoder().encode(smart), forKey: "smart")
        guard let req, smartVibesOn, VibePlayer.shared.playing == nil else { return }
        let program: WaveProgram = req == .calm ? .calm : .sleep
        let fields: [String: Any] = ["program": program.rawValue, "source": "smart", "hr": hr ?? 0, "motion": motion,
                                     "rest_hr": Int(smart.restHr), "sleep_hr": Int(smart.sleepHr), "asleep": smart.asleep]
        if Double.random(in: 0..<1) < SmartVibes.holdout {
            record("holdout", fields)   // the trial's other arm: logged, nothing played
        } else {
            record("smart", fields)
            VibePlayer.shared.play(program, minutes: req == .calm ? 3 : 2, source: "smart")
        }
    }

    var smartBaselines: (rest: Int, sleep: Int, asleep: Bool) { (Int(smart.restHr), Int(smart.sleepHr), smart.asleep) }

    private func saveConfig() { defaults.set(try? JSONEncoder().encode(detector.cfg), forKey: "habitConfig") }

    /// Motion sensing for calibrating while the session is off.
    func ensureMotionForCalibration() {
        if !running && !motion.isDeviceMotionActive { startMotion() }
    }

    func stopCalibrationMotion() {
        if !running { motion.stopDeviceMotionUpdates() }
    }

    /// The motor is about to run for `ms` (a wave's tap, a chore buzz): its shake isn't the wearer's motion.
    func motorBusy(ms: Int) {
        let t = Int(Date().timeIntervalSince(t0) * 1000)
        vibratingUntil = max(vibratingUntil, t + ms)
    }

    // MARK: session state

    fileprivate func sessionChanged(_ s: HKWorkoutSession, to: HKWorkoutSessionState, from: HKWorkoutSessionState) {
        let current = s === session
        record("session_state", ["from": Self.stateName(from), "to": Self.stateName(to), "current": current,
                                 "running": running, "app_state": WKApplication.shared().applicationState.rawValue])
        guard current, running else { return }
        if to == .paused && from == .running {   // nothing here pauses it: carry on
            s.resume()
            return
        }
        guard to == .ended || to == .stopped else { return }
        // an error that explains the end can come just after it: wait a moment so its reason is the one recorded
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(700))
            guard s === self.session, self.running else { return }
            if let e = self.lastSessionError, Date().timeIntervalSince(e.at) < 5 {
                self.stop(e.why, detail: ["code": e.code, "error": e.text, "state_from": Self.stateName(from)])
            } else {
                self.stop("system_" + Self.stateName(to), detail: ["state_from": Self.stateName(from)])
            }
        }
    }

    fileprivate func sessionFailed(_ s: HKWorkoutSession, _ e: NSError) {
        let why = Self.failReason(e)
        let text = String(e.localizedDescription.prefix(200))
        lastSessionError = (Date(), why, e.code, text)
        let current = s === session
        record("session_error", ["why": why, "domain": e.domain, "code": e.code, "error": text, "current": current,
                                 "state": Self.stateName(s.state)])
        guard current, running else { return }
        // an error with the session still running (a failed pause / resume) doesn't end it
        guard s.state != .running else { return }
        stop(why, detail: ["code": e.code, "error": text])
    }

    static func failReason(_ e: NSError) -> String {
        guard e.domain == HKErrorDomain else { return "failed" }
        if e.code == HKError.Code.errorAnotherWorkoutSessionStarted.rawValue { return "another_workout" }   // 8
        if e.code == HKError.Code.errorUserExitedWorkoutSession.rawValue { return "system_user_exit" }   // 9
        return "failed"
    }

    static func stateName(_ s: HKWorkoutSessionState) -> String {
        switch s {
        case .notStarted: return "not_started"
        case .prepared: return "prepared"
        case .running: return "running"
        case .paused: return "paused"
        case .stopped: return "stopped"
        case .ended: return "ended"
        @unknown default: return "s\(s.rawValue)"
        }
    }

    // MARK: logging

    func log(_ kind: String, _ fields: [String: Any]) { record(kind, fields) }

    private func record(_ kind: String, _ fields: [String: Any]) {
        seq += 1
        var fields = fields
        // which watch wrote it (2026-12-08, #94: the old Series 10 and the new Series 12 are both paired, same name)
        if Self.modelKinds.contains(kind) { fields["model"] = Self.model }
        Uploader.shared.add(record: ["at": Uploader.iso(Date()), "kind": kind, "seq": seq % 100000, "fields": fields])
    }

    private static let modelKinds: Set<String> = ["session_start", "session_start_failed", "session_recovered", "alive"]
    /// the hardware identifier, e.g. "Watch7,9" (Series 10)
    static let model: String = {
        var u = utsname()
        uname(&u)
        return withUnsafeBytes(of: &u.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }()

    private func flushMinute() {
        guard mN > 0 else { minuteStart = Date(); return }
        let level = battery   // before onCharger: its re-arm can leave the level at -1 for a moment (#2387)
        let charging = onCharger
        var m: [String: Any] = ["at": Uploader.iso(minuteStart), "motion": mMotion / mN, "gyro": mGyro / mN,
                                "gx": mGrav[0] / mN, "gy": mGrav[1] / mN, "gz": mGrav[2] / mN,
                                "battery": level, "charging": charging, "near_s": mNear / detector.cfg.sampleHz,
                                "state": running ? "watching" : "off"]
        let hr = mHrN > 0 ? Int((Double(mHr) / Double(mHrN)).rounded()) : nil
        if let hr { m["hr"] = hr }
        let b = Beacons.shared.take()
        if !b.isEmpty { m["beacons"] = b }
        Uploader.shared.add(minute: m)
        expireBuzzPause()
        // on the charger the optical HR is noise and a still Watch looks asleep: no waves, no baseline learning (#2614)
        if running, !charging, !lastMinuteCharging { smartMinute(hr: hr, motion: mMotion / mN) }
        lastMinuteCharging = charging
        if !running || charging || hr != nil { hrQuietMin = 0 } else if mMotion / mN >= 10 { hrQuietMin += 1 }
        if hrQuietMin >= 90 {   // after this flush, not inside it: stop() flushes the minute itself
            hrQuietMin = 0
            hrQuietStops.removeAll { Date().timeIntervalSince($0) > 86400 }
            if hrQuietStops.count < 3 {
                hrQuietStops.append(Date())
                Task { @MainActor in self.stop("hr_quiet", detail: ["quiet_min": 90, "today": self.hrQuietStops.count]) }
            } else {
                record("hr_quiet_skipped", ["recent": hrQuietStops.count])
            }
        }
        if let b = habitBout, Date().timeIntervalSince(b.last) > 75, detector.state == .idle { closeHabitBout() }
        // a random worn minute with no bout open: the misses side of the label prompts (#1154)
        if running, !charging, mMotion / mN >= 10, habitBout == nil, detector.state == .idle {
            askLabel(sample: "random", region: nil)
        }
        if running, let f = SessionKeeper.shared.minute(battery: level, charging: charging, runningSince: runningSince) {
            record("alive", f)   // memory / CPU every 15 min: why a session dies (SessionKeeper)
        }
        mMotion = 0; mGyro = 0; mN = 0; mNear = 0; mGrav = [0, 0, 0]; mHr = 0; mHrN = 0
        minuteStart = Date()
        Uploader.shared.poll()   // chore nudges
        BMSession.shared.poll()   // bowel movement sessions / presses to capture, queued windows
        if Calendar.current.component(.minute, from: minuteStart) % 5 == 0 {
            Uploader.shared.flush()
            if !SharedFace.queuedDoses.isEmpty { Task { await SharedFace.flushDoses() } }   // Log medication offline
            Task { await PillTag.shared.refresh(); await PillTag.shared.flush() }   // the pill case tag's setting / onsets
        }
    }
}

extension Monitor: HKWorkoutSessionDelegate, HKLiveWorkoutBuilderDelegate {
    // Every state change and error is recorded ('session_state', 'session_error'), and only the current session's
    // end stops the habit watch: a late callback from an ended one used to stop the one that replaced it.
    nonisolated func workoutSession(_ s: HKWorkoutSession, didChangeTo to: HKWorkoutSessionState,
                                    from: HKWorkoutSessionState, date: Date) {
        Task { @MainActor in self.sessionChanged(s, to: to, from: from) }
    }

    nonisolated func workoutSession(_ s: HKWorkoutSession, didFailWithError error: Error) {
        Task { @MainActor in self.sessionFailed(s, error as NSError) }
    }

    nonisolated func workoutBuilderDidCollectEvent(_ b: HKLiveWorkoutBuilder) {}

    nonisolated func workoutBuilder(_ b: HKLiveWorkoutBuilder, didCollectDataOf types: Set<HKSampleType>) {
        let hrType = HKQuantityType(.heartRate)
        guard types.contains(hrType),
              let q = b.statistics(for: hrType)?.mostRecentQuantity() else { return }
        let bpm = Int(q.doubleValue(for: HKUnit.count().unitDivided(by: .minute())).rounded())
        Task { @MainActor in self.heartRate = bpm; self.mHr += bpm; self.mHrN += 1; self.lastHrAt = Date() }
    }
}

enum BuzzStrength: String, CaseIterable, Identifiable {
    case light, firm, strong
    var id: String { rawValue }
    var label: String { rawValue.capitalized }
    var gap: Double { self == .light ? 0.35 : 0.6 }

    func pattern(level: Int) -> [WKHapticType] {
        switch self {
        case .light: return Array(repeating: .click, count: level)
        case .firm: return Array(repeating: .start, count: level)
        case .strong: return level == 1 ? [.directionUp] : level == 2 ? [.retry] : [.notification, .notification]
        }
    }
}
