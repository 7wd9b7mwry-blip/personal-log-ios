import CoreMotion
import Foundation
import SwiftUI
import WatchKit

// Bowel movement sessions that end when walking starts (2026-12-01, for work: no bathroom button there), and the
// wrist's motion around each labelled bowel movement for a future auto-detector (motion.labelled_window).
//
// - "Bowel movement" on the home screen starts a session (event 'Bowel Movement' start, key bm_walk:<uuid>, through
//   public.app_bm_session). It ends at the walking onset: the pedometer's steps, at least `steps` (15) within
//   `window_seconds` (30) once `arm_seconds` (60) have passed since the start (walking in to sit down doesn't count);
//   the end is when the steps began, not when it was noticed. Also a Stop row, and a 45-min cap.
// - A session started on the phone (the Log app's Bowel Movement button) is seen in the minute's poll
//   (public.app_bm_poll) and gets the same walking end, as does a bowel movement press of the bathroom button at home
//   (capture only: analysis/bathroom.py writes that visit's events from the door).
// - MotionRing keeps the last 60 min of the habit watch's 25 Hz device motion (only while its workout session runs, so
//   no extra sensing); a session's window, 5 min before the start to 2 min after the end, is uploaded (delta-coded
//   int16, DEFLATE, public.app_motion_window). A few random low-step windows a day are uploaded as controls (Labs
//   'bm_control_windows').

/// The last hour of device motion at the habit watch's rate (25 Hz): accel (gravity + user acceleration, mG), rotation
/// rate (0.1 deg/s) and gravity (mG), int16, with each sample's Unix time. ~2.3 MB. Appended on Monitor's motion
/// queue, read from the main actor, hence the lock.
final class MotionRing: @unchecked Sendable {
    static let shared = MotionRing()
    static let columns = ["ax", "ay", "az", "gx", "gy", "gz", "grx", "gry", "grz"]
    static let width = 9
    let capacity = 25 * 60 * 60
    private let lock = NSLock()
    private var times: [Double]
    private var vals: [Int16]
    private var head = 0, count = 0

    init() {
        times = Array(repeating: 0, count: capacity)
        vals = Array(repeating: 0, count: capacity * Self.width)
    }

    private static func c16(_ x: Double) -> Int16 { Int16(max(-32767, min(32767, x.rounded()))) }

    func append(_ m: CMDeviceMotion) {
        // the sample's time: CoreMotion's timestamp is on the uptime clock
        let t = Date().timeIntervalSince1970 - (ProcessInfo.processInfo.systemUptime - m.timestamp)
        let k = 180 / Double.pi * 10
        let row: [Int16] = [
            Self.c16((m.gravity.x + m.userAcceleration.x) * 1000), Self.c16((m.gravity.y + m.userAcceleration.y) * 1000),
            Self.c16((m.gravity.z + m.userAcceleration.z) * 1000),
            Self.c16(m.rotationRate.x * k), Self.c16(m.rotationRate.y * k), Self.c16(m.rotationRate.z * k),
            Self.c16(m.gravity.x * 1000), Self.c16(m.gravity.y * 1000), Self.c16(m.gravity.z * 1000),
        ]
        lock.lock()
        times[head] = t
        let b = head * Self.width
        for j in 0..<Self.width { vals[b + j] = row[j] }
        head = (head + 1) % capacity
        count = min(count + 1, capacity)
        lock.unlock()
    }

    /// The oldest sample's time (nil: empty).
    var oldest: Double? {
        lock.lock(); defer { lock.unlock() }
        return count == 0 ? nil : times[(head - count + capacity) % capacity]
    }

    /// The samples with a <= t <= b, oldest first: times and rows (width values each).
    func window(from a: Double, to b: Double) -> (t: [Double], v: [Int16]) {
        lock.lock(); defer { lock.unlock() }
        var t: [Double] = [], v: [Int16] = []
        let first = (head - count + capacity) % capacity
        for k in 0..<count {
            let i = (first + k) % capacity
            let ti = times[i]
            if ti < a { continue }
            if ti > b { break }
            t.append(ti)
            v.append(contentsOf: vals[(i * Self.width)..<(i * Self.width + Self.width)])
        }
        return (t, v)
    }
}

/// The upload format (codec delta-le-deflate, migration 20261201001690): raw DEFLATE of n int32 ms since the first
/// sample, then each column as n int16, little-endian, each delta-coded (wrapping).
enum MotionCodec {
    static func encode(t: [Double], v: [Int16], width: Int) -> Data? {
        let n = t.count
        guard n > 0 else { return nil }
        var out = Data(capacity: n * (4 + 2 * width))
        var prevT: Int32 = 0
        for i in 0..<n {
            let ms = Int32(clamping: Int64(((t[i] - t[0]) * 1000).rounded()))
            let d = (ms &- prevT).littleEndian
            prevT = ms
            withUnsafeBytes(of: d) { out.append(contentsOf: $0) }
        }
        for c in 0..<width {
            var prev: Int16 = 0
            for i in 0..<n {
                let x = v[i * width + c]
                let d = (x &- prev).littleEndian
                prev = x
                withUnsafeBytes(of: d) { out.append(contentsOf: $0) }
            }
        }
        return try? (out as NSData).compressed(using: .zlib) as Data
    }

    static func iso(_ d: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.string(from: d)
    }
}

@MainActor
final class BMSession: ObservableObject {
    static let shared = BMSession()

    struct Capture: Codable {
        var key: String            // the session's event key (or the button press's bathroom:button|<UTC>)
        var source: String         // watch / phone (started there) / button
        var start: Date
        var emits: Bool            // this watch sends the session's end event (not for the button's)
        var startedMonitor = false // the habit watch was off: started for this, stopped after
        var end: Date?
        var endBy: String?         // walking / stop / cap / external (ended elsewhere)
        var detectedAt: Date?
        var steps: Int?
    }

    @Published private(set) var active: Capture?
    @Published private(set) var lastNote: String?

    private let defaults = UserDefaults.standard
    private let pedometer = CMPedometer()
    private let queryPedometer = CMPedometer()
    private var samples: [(t: Date, s: Int)] = []
    private var armAt = Date.distantFuture
    /// the step count at arming is known (a sample at armAt): before that no walking end (a late first update could
    /// carry the walk in)
    private var baselineReady = false
    private var baselineAsked = false
    private var timer: Timer?
    private var polling = false
    private var sendingOps = false
    private var uploading = false
    /// when each control skip reason was last logged (bm_control_skip, at most hourly per reason)
    private var controlSkipLogged: [String: Date] = [:]
    /// session / press keys already taken (or seen during another), so none is captured twice
    private var handled: [String: Date]
    private var lastCaptureEnd: Date

    private var cfg: [String: Any]
    /// Labs 'habit_raw_windows' (#170): raw motion around habit bouts for the shadow detector v2, and its settings
    private(set) var habitWindows = UserDefaults.standard.bool(forKey: "habitWindows")
    private var habitCfg: [String: Any] = UserDefaults.standard.dictionary(forKey: "habitWinCfg") ?? [:]
    private func hnum(_ k: String, _ d: Double) -> Double { (habitCfg[k] as? NSNumber)?.doubleValue ?? d }
    private func num(_ k: String, _ d: Double) -> Double { (cfg[k] as? NSNumber)?.doubleValue ?? d }
    private var cap: TimeInterval { num("cap_minutes", 45) * 60 }
    private var arm: TimeInterval { num("arm_seconds", 60) }
    private var stepsNeeded: Int { Int(num("steps", 15)) }
    private var stepWindow: TimeInterval { num("window_seconds", 30) }
    private var pre: TimeInterval { num("pre_minutes", 5) * 60 }
    private var post: TimeInterval { num("post_minutes", 2) * 60 }

    private let dir: URL = {
        let d = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("bm_windows", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    init() {
        cfg = defaults.dictionary(forKey: "bmCfg") ?? [:]
        handled = (defaults.dictionary(forKey: "bmHandled") as? [String: Date]) ?? [:]
        lastCaptureEnd = defaults.object(forKey: "bmLastEnd") as? Date ?? .distantPast
        if let d = defaults.data(forKey: "bmActive"), let c = try? JSONDecoder().decode(Capture.self, from: d),
           Date().timeIntervalSince(c.start) < 3 * 3600 {
            active = c
            Task { @MainActor in self.resume() }   // the app was relaunched mid-session: watch for walking again
        }
    }

    // MARK: start / stop

    /// The home screen's "Bowel movement".
    func startManual() {
        guard active == nil else { return }
        let id = UUID().uuidString
        let now = Date()
        enqueueOp(["action": "start", "id": id, "at": MotionCodec.iso(now), "device": "watch"])
        WKInterfaceDevice.current().play(.start)
        begin(Capture(key: "bm_walk:" + id, source: "watch", start: now, emits: true))
    }

    /// The Stop row: ends it now (the motion keeps recording for the 2 min after).
    func stop() {
        guard var c = active, c.end == nil else { return }
        c.end = Date()
        c.endBy = "stop"
        active = c
        save()
        pedometer.stopUpdates()
        sendEnd(c)
        WKInterfaceDevice.current().play(.stop)
    }

    private func begin(_ c: Capture) {
        var c = c
        handled[c.key] = Date()
        if !Monitor.shared.running {   // the motion and the pedometer need the workout session to run screen-off
            c.startedMonitor = true
            Task { await Monitor.shared.start() }
        }
        active = c
        save()
        resume()
    }

    /// Pedometer and timer for the active session (also after a relaunch). A session that started a while ago (on the
    /// phone, a press seen in the poll, a relaunch) counts its steps up to now as the baseline: only walking from
    /// here on ends it.
    private func resume() {
        guard let c = active else { return }
        samples = []
        armAt = c.start.addingTimeInterval(arm)
        baselineReady = false
        baselineAsked = false
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        guard c.end == nil, CMPedometer.isStepCountingAvailable() else { return }
        if Date().timeIntervalSince(c.start) > 10 {
            armAt = max(armAt, Date())
            askBaseline()
        }
        pedometer.startUpdates(from: c.start) { [weak self] d, _ in
            guard let d else { return }
            let t = d.endDate, s = d.numberOfSteps.intValue
            Task { @MainActor in self?.stepSample(t, s) }
        }
    }

    /// The steps from the start to armAt (the pedometer's history), as a sample at armAt.
    private func askBaseline() {
        guard !baselineAsked, let c = active else { return }
        baselineAsked = true
        let at = armAt
        queryPedometer.queryPedometerData(from: c.start, to: at) { [weak self] d, _ in
            let s = d?.numberOfSteps.intValue ?? 0
            Task { @MainActor in
                guard let self else { return }
                self.samples.append((at, s))
                self.samples.sort { $0.t < $1.t }
                self.baselineReady = true
            }
        }
    }

    private func stepsAt(_ x: Date) -> Int { samples.last { $0.t <= x }?.s ?? 0 }

    /// A pedometer update (steps since the start): walking once `steps` came within `window_seconds` after arming.
    private func stepSample(_ t: Date, _ s: Int) {
        guard var c = active, c.end == nil else { return }
        samples.append((t, s))
        if samples.count > 2000 { samples.removeFirst(samples.count - 2000) }
        guard t > armAt, baselineReady else { return }
        let recent = s - max(stepsAt(t.addingTimeInterval(-stepWindow)), stepsAt(armAt))
        guard recent >= stepsNeeded else { return }
        // the onset: back through the run of rising counts (updates no more than 12 s apart, after arming) to its
        // first rise, which began at most rise / 1.8 steps a second before that update, and not before the update
        // ahead of it; never before arming nor after now
        var i = samples.count - 1
        while i >= 1, samples[i].s == samples[i - 1].s { i -= 1 }
        while i >= 2, samples[i - 1].s > samples[i - 2].s, samples[i - 1].t > armAt,
              samples[i].t.timeIntervalSince(samples[i - 1].t) <= 12 {
            i -= 1
        }
        let prevT = i > 0 ? samples[i - 1].t : c.start
        let rise = Double(samples[i].s - (i > 0 ? samples[i - 1].s : 0))
        let onset = min(max(prevT, samples[i].t.addingTimeInterval(-rise / 1.8), armAt), t)
        c.end = max(onset, c.start)
        c.endBy = "walking"
        c.detectedAt = Date()
        c.steps = recent
        active = c
        save()
        pedometer.stopUpdates()
        sendEnd(c)
        WKInterfaceDevice.current().play(.stop)
        Monitor.shared.log("bm_end", ["by": "walking", "key": c.key, "steps": recent,
                                      "lag_s": Int(Date().timeIntervalSince(c.end!))])
    }

    private func sendEnd(_ c: Capture) {
        guard c.emits, let e = c.end else { return }
        var op: [String: Any] = ["action": "end", "start_key": c.key, "at": MotionCodec.iso(e),
                                 "by": c.endBy ?? "stop", "device": "watch"]
        if let d = c.detectedAt { op["detected_at"] = MotionCodec.iso(d) }
        if let s = c.steps { op["steps"] = s }
        enqueueOp(op)
    }

    private func tick() {
        guard var c = active else { timer?.invalidate(); timer = nil; return }
        let now = Date()
        if c.end == nil && now >= armAt { askBaseline() }
        if c.end == nil && now.timeIntervalSince(c.start) >= cap {
            c.end = c.start.addingTimeInterval(cap)
            c.endBy = "cap"
            active = c
            save()
            pedometer.stopUpdates()
            sendEnd(c)
        }
        if let e = c.end, now.timeIntervalSince(e) >= post { finish() }
    }

    /// Over (2 min after the end): the window goes up, the habit watch stops if it was started for this.
    private func finish() {
        guard let c = active, let e = c.end else { return }
        timer?.invalidate()
        timer = nil
        pedometer.stopUpdates()
        let to = min(Date(), e.addingTimeInterval(post))
        var meta: [String: Any] = ["steps": c.steps ?? -1, "monitor_started": c.startedMonitor]
        if let d = c.detectedAt { meta["detected_at"] = MotionCodec.iso(d) }
        capture(key: c.key, label: "bowel_movement", source: c.source,
                from: c.start.addingTimeInterval(-pre), to: to,
                session: (c.start, e), endBy: c.endBy, meta: meta)
        if c.startedMonitor && Monitor.shared.running { Monitor.shared.stop("bm_capture_done") }
        lastCaptureEnd = Date()
        defaults.set(lastCaptureEnd, forKey: "bmLastEnd")
        lastNote = "Bowel movement \(c.endBy == "walking" ? "ended walking" : "ended") at "
            + e.formatted(date: .omitted, time: .shortened)
        active = nil
        save()
    }

    private func save() {
        if let c = active, let d = try? JSONEncoder().encode(c) { defaults.set(d, forKey: "bmActive") }
        else { defaults.removeObject(forKey: "bmActive") }
        let cut = Date().addingTimeInterval(-6 * 3600)
        handled = handled.filter { $0.value > cut }
        defaults.set(handled, forKey: "bmHandled")
    }

    // MARK: server

    /// Each minute while the habit watch runs (Monitor.flushMinute), and on opening: the open session, presses,
    /// whether ours ended elsewhere, the control Lab; then queued calls and windows go up.
    func poll() {
        flushOps()
        uploadPending()
        guard !polling, Uploader.creds() != nil else { return }
        polling = true
        let key = active?.key
        Task {
            defer { polling = false }
            var arg: [String: Any] = [:]
            if let key { arg["key"] = key }
            let body: [String: Any] = ["p": arg]
            guard let d = try? await Uploader.shared.rpc("app_bm_poll", body),
                  let j = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { return }
            if let c = j["cfg"] as? [String: Any] {
                cfg = c
                defaults.set(c, forKey: "bmCfg")
            }
            habitWindows = j["habit_windows"] as? String == "on"
            defaults.set(habitWindows, forKey: "habitWindows")
            if let hc = j["habit_cfg"] as? [String: Any] {
                habitCfg = hc
                defaults.set(hc, forKey: "habitWinCfg")
            }
            let open = j["open"] as? [String: Any]
            let presses = j["presses"] as? [[String: Any]] ?? []
            let now = Date()
            if var c = active {
                if c.key == key, c.end == nil, c.emits, let s = j["ended_at"] as? String, let e = Self.date(s) {
                    c.end = max(e, c.start)   // stopped on the phone (or the app)
                    c.endBy = "external"
                    active = c
                    save()
                    pedometer.stopUpdates()
                }
                // what shows up during this one is this one
                if let k = open?["key"] as? String { handled[k] = now }
                for p in presses { if let k = p["key"] as? String { handled[k] = now } }
                save()
            } else if Monitor.shared.running {
                if let k = open?["key"] as? String, handled[k] == nil, let s = open?["at"] as? String,
                   let at = Self.date(s), at > lastCaptureEnd, now.timeIntervalSince(at) < cap {
                    begin(Capture(key: k, source: "phone", start: at, emits: true))
                } else if let p = presses.first(where: { p in
                    guard let k = p["key"] as? String, handled[k] == nil, let s = p["at"] as? String,
                          let at = Self.date(s) else { return false }
                    return at > lastCaptureEnd
                }), let k = p["key"] as? String, let at = (p["at"] as? String).flatMap(Self.date) {
                    begin(Capture(key: k, source: "button", start: at, emits: false))
                } else if j["controls"] as? String == "on" {
                    await maybeControl()
                }
            } else if j["controls"] as? String == "on" {
                controlSkip("not_running")
            }
        }
    }

    /// The server's times (Postgres: microseconds, +00:00); the formatter takes up to 3 fraction digits.
    private static func date(_ s: String) -> Date? {
        var s = s
        if let dot = s.firstIndex(of: "."),
           let end = s[s.index(after: dot)...].firstIndex(where: { !$0.isNumber }),
           s.distance(from: dot, to: end) > 4 {
            s.removeSubrange(s.index(dot, offsetBy: 4)..<end)
        }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)
    }

    /// Start / end calls, kept (UserDefaults) until sent, in order; one the server refuses (4xx) is dropped.
    private func enqueueOp(_ op: [String: Any]) {
        var ops = defaults.array(forKey: "bmOps") as? [[String: Any]] ?? []
        ops.append(op)
        defaults.set(ops, forKey: "bmOps")
        flushOps()
    }

    private func flushOps() {
        guard !sendingOps, Uploader.creds() != nil else { return }
        let ops = defaults.array(forKey: "bmOps") as? [[String: Any]] ?? []
        guard let op = ops.first else { return }
        sendingOps = true
        Task {
            var drop = false
            do {
                _ = try await Uploader.shared.rpc("app_bm_session", ["p": op])
                drop = true
            } catch let e as Uploader.HTTPError where (400..<500).contains(e.code) {
                drop = true
            } catch {}
            sendingOps = false
            if drop {
                var rest = defaults.array(forKey: "bmOps") as? [[String: Any]] ?? []
                if !rest.isEmpty { rest.removeFirst() }
                defaults.set(rest, forKey: "bmOps")
                flushOps()
            }
        }
    }

    // MARK: windows

    /// The ring's samples over [from, to] as one window, encoded off the main thread and queued as a file.
    private func capture(key: String, label: String, source: String, from: Date, to: Date,
                         session: (Date, Date)?, endBy: String?, meta: [String: Any],
                         minSamples: Int = 25 * 30, prefix: String = "") {
        let w = MotionRing.shared.window(from: from.timeIntervalSince1970, to: to.timeIntervalSince1970)
        guard w.t.count >= minSamples else {   // too little motion (30 s by default): the habit watch wasn't running
            Monitor.shared.log("bm_window_skip", ["key": key, "n": w.t.count])
            return
        }
        let dir = self.dir
        var baseMeta = meta
        baseMeta["build"] = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""
        let fixedMeta = baseMeta
        Task.detached(priority: .utility) {
            var meta = fixedMeta
            guard let blob = MotionCodec.encode(t: w.t, v: w.v, width: MotionRing.width) else { return }
            let n = w.t.count
            let t0 = Date(timeIntervalSince1970: w.t[0]), tn = Date(timeIntervalSince1970: w.t[n - 1])
            // gaps over 1 s (the session paused): [ms since start, length ms]
            var gaps: [[Int]] = []
            for i in 1..<n where w.t[i] - w.t[i - 1] > 1 {
                gaps.append([Int((w.t[i - 1] - w.t[0]) * 1000), Int((w.t[i] - w.t[i - 1]) * 1000)])
            }
            meta["gaps"] = Array(gaps.prefix(50))
            meta["raw_bytes"] = n * (4 + 2 * MotionRing.width)
            var p: [String: Any] = [
                "session_key": key, "label": label, "source": source, "device": "watch",
                "start_at": MotionCodec.iso(t0), "end_at": MotionCodec.iso(tn),
                "hz": n > 1 ? Double(n - 1) / max(tn.timeIntervalSince(t0), 1) : 25, "n": n,
                "columns": MotionRing.columns, "codec": "delta-le-deflate",
                "data": blob.base64EncodedString(), "meta": meta,
            ]
            if let s = session {
                p["session_start"] = MotionCodec.iso(s.0)
                p["session_end"] = MotionCodec.iso(s.1)
            }
            if let endBy { p["end_by"] = endBy }
            if let d = try? JSONSerialization.data(withJSONObject: p) {
                let name = prefix + String(format: "%.0f", Date().timeIntervalSince1970) + "-" + UUID().uuidString + ".json"
                try? d.write(to: dir.appendingPathComponent(name), options: .atomic)
            }
            await MainActor.run { BMSession.shared.uploadPending() }
        }
    }

    /// Queued windows, oldest first, one at a time; at most 12 bowel movement / control windows and 40 habit bout
    /// windows ("h-" files, sent after the others) kept (the oldest go).
    func uploadPending() {
        guard !uploading, Uploader.creds() != nil else { return }
        let all = ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        let habit = all.filter { $0.lastPathComponent.hasPrefix("h-") }
        let other = all.filter { !$0.lastPathComponent.hasPrefix("h-") }
        for f in other.dropLast(12) + habit.dropLast(40) { try? FileManager.default.removeItem(at: f) }
        let files = Array(other.suffix(12)) + Array(habit.suffix(40))
        guard let f = files.first else { return }
        let more = files.count > 1
        uploading = true
        Task {
            defer { uploading = false }
            guard let d = try? Data(contentsOf: f),
                  let p = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else {
                try? FileManager.default.removeItem(at: f)
                return
            }
            do {
                _ = try await Uploader.shared.rpc("app_motion_window", ["p": p])
                try? FileManager.default.removeItem(at: f)
                Monitor.shared.log("bm_window", ["key": p["session_key"] ?? "", "n": p["n"] ?? 0, "bytes": d.count])
            } catch let e as Uploader.HTTPError where (400..<500).contains(e.code) {
                try? FileManager.default.removeItem(at: f)   // refused: sending again won't help
                Monitor.shared.log("bm_window_refused", ["error": e.body.prefix(200).description])
                return
            } catch {
                return
            }
            if more { Task { @MainActor in self.uploadPending() } }
        }
    }

    /// Labs 'habit_raw_windows' (#170): the raw motion of one habit bout (pre_s before its first episode to post_s
    /// after its last, at most max_bout_s), at most max_per_day a day; a bout with an It was / Not a habit tap is the
    /// most useful (a label) and may go up to twice the cap. Shadow only: nothing on the watch changes.
    func captureHabitBout(first: Date, last: Date, meta: [String: Any], labelled: Bool) {
        guard habitWindows else { return }
        let day = Calendar.current.startOfDay(for: Date())
        var n = defaults.integer(forKey: "habitWinCount")
        if (defaults.object(forKey: "habitWinDay") as? Date) != day { n = 0 }
        let cap = hnum("max_per_day", 40)
        guard Double(n) < (labelled ? 2 * cap : cap) else { return }
        guard labelled || Double.random(in: 0..<1) < hnum("p_unlabelled", 1) else { return }
        defaults.set(day, forKey: "habitWinDay")
        defaults.set(n + 1, forKey: "habitWinCount")
        let from = first.addingTimeInterval(-hnum("pre_s", 15))
        let to = min(last.addingTimeInterval(hnum("post_s", 10)), first.addingTimeInterval(hnum("max_bout_s", 300)))
        capture(key: "habit:" + UUID().uuidString, label: "habit_bout", source: "habit", from: from, to: to,
                session: (first, last), endBy: nil, meta: meta, minSamples: 25 * 10, prefix: "h-")
    }

    /// Labs 'bm_control_windows': now and then (about controls_per_day a day while the habit watch runs, at random
    /// minutes) the last control_minutes go up as a control when the wrist took few steps in them (sitting), not on the
    /// charger, and no bowel movement in the last hour.
    private func maybeControl() async {
        let perDay = num("controls_per_day", 3), minutes = num("control_minutes", 15)
        let day = Calendar.current.startOfDay(for: Date())
        var n = defaults.integer(forKey: "bmControlCount")
        if (defaults.object(forKey: "bmControlDay") as? Date) != day { n = 0 }
        guard Double(n) < perDay, Double.random(in: 0..<1) < perDay / (16 * 60) else { return }
        guard Date().timeIntervalSince(lastCaptureEnd) > 3600 else { return controlSkip("recent_bm") }
        let st = WKInterfaceDevice.current().batteryState
        guard st != .charging, st != .full else { return controlSkip("charging") }
        let to = Date(), from = to.addingTimeInterval(-minutes * 60)
        guard let oldest = MotionRing.shared.oldest, oldest <= from.timeIntervalSince1970 else {
            return controlSkip("ring_short", ["ring_s": MotionRing.shared.oldest.map { Int(to.timeIntervalSince1970 - $0) } ?? -1])
        }
        var steps = -1
        if CMPedometer.isStepCountingAvailable() {
            let qp = queryPedometer
            steps = await withCheckedContinuation { cont in
                qp.queryPedometerData(from: from, to: to) { d, _ in
                    cont.resume(returning: d?.numberOfSteps.intValue ?? -1)
                }
            }
            guard steps >= 0, Double(steps) <= num("control_max_steps", 40) else {
                return controlSkip("steps", ["steps": steps])
            }
        }
        defaults.set(day, forKey: "bmControlDay")
        defaults.set(n + 1, forKey: "bmControlCount")
        capture(key: "control:" + UUID().uuidString, label: "control", source: "control", from: from, to: to,
                session: nil, endBy: nil, meta: ["steps": steps])
    }

    /// Why a control window wasn't taken (none since 2026-12-13 on build 438), logged at most hourly per reason.
    private func controlSkip(_ reason: String, _ fields: [String: Any] = [:]) {
        if let t = controlSkipLogged[reason], Date().timeIntervalSince(t) < 3600 { return }
        controlSkipLogged[reason] = Date()
        Monitor.shared.log("bm_control_skip", fields.merging(["reason": reason]) { a, _ in a })
    }
}

/// The home screen's row: "Bowel movement" to start; while one runs, how long and Stop; then a note while its motion
/// is still recording.
struct BMRow: View {
    @ObservedObject var bm = BMSession.shared

    var body: some View {
        if let c = bm.active {
            if c.end == nil {
                Button(role: .destructive) { bm.stop() } label: {
                    HStack {
                        Label("Stop BM", systemImage: "stop.circle")
                        Spacer()
                        Text(c.start, style: .timer).monospacedDigit().font(.caption)
                    }
                }
                Text(c.source == "button" ? "From the bathroom button: recording motion until you walk."
                     : "Ends when you start walking.").font(.caption2).foregroundStyle(.secondary)
            } else {
                Label("BM ended \(c.end!.formatted(date: .omitted, time: .shortened)) (\(c.endBy ?? "")), saving motion",
                      systemImage: "waveform.path").font(.footnote)
            }
        } else {
            Button { bm.startManual() } label: { Label("Bowel movement", systemImage: "toilet") }
            if let n = bm.lastNote { Text(n).font(.caption2).foregroundStyle(.secondary) }
        }
    }
}
