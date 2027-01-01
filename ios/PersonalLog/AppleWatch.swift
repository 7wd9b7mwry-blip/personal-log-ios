import Foundation
import HealthKit
import UIKit
import UserNotifications
import WatchConnectivity

/// The Apple Watch side of the app: sends the database settings to the watch app (it posts its habit detections
/// itself), starts its habit watch from the phone (HKHealthStore.startWatchApp), and copies the watch's ECG
/// recordings from Apple Health into the database (public.app_apple_ecg_add: classification, heart rate, the
/// lead I trace), newest first, only those newer than the database's newest.
@MainActor
final class AppleWatch: NSObject, ObservableObject, WCSessionDelegate {
    static let shared = AppleWatch()

    @Published private(set) var paired = false
    @Published private(set) var installed = false
    @Published private(set) var ecgSent = 0
    @Published var message: String?
    @Published var watchSettings: String?   // how the last hand-off of the database settings went

    private let health = HKHealthStore()
    private var creds = Credentials()
    private var syncing = false

    override init() {
        super.init()
        if WCSession.isSupported() {
            WCSession.default.delegate = self
            WCSession.default.activate()
        }
    }

    /// On every foreground: settings to the watch, new ECGs to the database.
    func sync(_ c: Credentials) {
        creds = c
        Task {
            await refreshWatchToken()
            pushCredentials()
            await importECGs()
        }
    }

    /// #4741: the watch gets its own narrow token (public.app_watch_client_token: only the RPCs the watch calls), not
    /// the main one. Cached in the Keychain for the watch's own asks; only a definite refusal (#4764: 404 = old server
    /// without the function, 401 / 403 = refused) drops the cache so the main token goes instead. A 5xx, 429 or
    /// network error keeps the last one, so one server hiccup doesn't hand the watch the main token.
    private func refreshWatchToken() async {
        guard creds.isComplete else { return }
        do {
            let d = try await API(creds: creds).rpc("app_watch_client_token", timeout: 15)
            let t = (try? JSONSerialization.jsonObject(with: d, options: .fragmentsAllowed)) as? String ?? ""
            Keychain.set("watch_token", t)
        } catch {
            if case let APIError.http(code, _) = error, [401, 403, 404].contains(code) { Keychain.set("watch_token", "") }
        }
    }

    /// #4765: set when the watch reports its narrow token refused (401 / 403 on its own calls; since #4774 not for a
    /// 42501 'may not call X', which the watch logs as 'token_scope' and keeps the narrow token); the main token goes
    /// for a day, then the narrow one is tried again
    nonisolated private static let refusedKey = "watchTokenRefusedAt"

    /// what the watch gets as "token": the narrow one when the phone has it and the watch hasn't had it refused in the
    /// last day, else the main one
    nonisolated private static func watchToken(_ c: Credentials) -> String {
        let t = Keychain.get("watch_token") ?? ""
        let refused = UserDefaults.standard.object(forKey: refusedKey) as? Date
        if let r = refused, Date().timeIntervalSince(r) < 86_400 { return c.token }
        return t.isEmpty ? c.token : t
    }

    private func pushCredentials() {
        let s = WCSession.default
        guard WCSession.isSupported(), s.activationState == .activated, creds.isComplete else { return }
        paired = s.isPaired
        installed = s.isWatchAppInstalled
        guard s.isPaired, s.isWatchAppInstalled else { return }
        // three ways, since the context alone never reached the watch (2026-11-30: its Upload row still asked for the
        // settings): the latest context, a queued user info (delivered even if the watch app isn't running) and, when
        // the watch app is open, a direct message
        let c: [String: Any] = ["url": creds.url, "key": creds.key, "token": Self.watchToken(creds)]
        do {
            try s.updateApplicationContext(c)
            watchSettings = "sent"
        } catch {
            watchSettings = "context failed: \(APIError.describe(error))"
        }
        s.transferUserInfo(c)
        if s.isReachable {
            s.sendMessage(c, replyHandler: { _ in Task { @MainActor in self.watchSettings = "received by the watch" } },
                          errorHandler: { e in Task { @MainActor in self.watchSettings = "message failed: \(APIError.describe(e))" } })
        }
    }

    /// the watch asks for the settings when it's open without them, or (reason "denied", #4765) when the server refused
    /// its token: then the main one, so its queued uploads go
    nonisolated func session(_ s: WCSession, didReceiveMessage message: [String: Any], replyHandler: @escaping ([String: Any]) -> Void) {
        if message["reason"] as? String == "denied" { UserDefaults.standard.set(Date(), forKey: Self.refusedKey) }
        let c = Credentials.load()
        replyHandler(message["want"] as? String == "settings" && c.isComplete ? ["url": c.url, "key": c.key, "token": Self.watchToken(c)] : [:])
        Task { @MainActor in self.watchSettings = "asked for by the watch" }
    }

    func startOnWatch() {
        Task {
            let (ok, err) = await startWatch()
            message = ok ? "Starting on the watch" : (err ?? "Couldn't start")
            if ok { UserDefaults.standard.set(Date(), forKey: "keeperTry") }
            if ok && creds.isComplete { await verifyStarted(API(creds: creds)) }
        }
    }

    private func startWatch() async -> (Bool, String?) {
        let conf = HKWorkoutConfiguration()
        conf.activityType = .mindAndBody
        conf.locationType = .indoor
        return await withCheckedContinuation { cont in
            health.startWatchApp(with: conf) { ok, error in cont.resume(returning: (ok, error?.localizedDescription)) }
        }
    }

    // MARK: keeping the habit watch running (2026-12-02, 2026-12-05)

    /// The habit watch stopped by itself three times in its first days and once stayed off 20 h, ~8 of them worn.
    /// On every foreground, background refresh, Health's (hourly) heart rate delivery and a workout reaching Health:
    /// when the database has no minute from it in 10 min, it wasn't stopped by hand today (a confirmed Stop on the
    /// watch: public.app_applewatch_keeper), another app's workout isn't holding it, it's 8 AM-11 PM and the watch is on
    /// the wrist (a heart rate from it in the last 15 min, when Health is readable: not while the phone is locked, then
    /// it tries anyway), start it from here (startWatchApp). Each try is logged (applewatch.record 'phone_start' with
    /// ok / error / background / reason).
    /// iOS refuses startWatchApp with the app in the background ("Cannot start watch app when phone app is in
    /// background", every background try so far), so then a notification asks for a tap ("Watch logging stopped"),
    /// which opens the app and tries in front (at most every 45 min). In front, the try is checked 90 s later.
    private var keeping = false
    private var observingHr = false
    private var observingWorkouts = false
    /// the session's state from the database (applewatch.session_health), shown in Settings
    @Published private(set) var keeperStatus: String?
    nonisolated static let downNotification = "watch-session-down"

    func keepRunning(_ c: Credentials, background: Bool, reason: String? = nil) async {
        let s = WCSession.default
        guard !keeping, c.isComplete else { return }
        // each decision that ends without a try goes to applewatch.client_seen 'phone_keeper': 12-07 the session was
        // down from 12:07 with the app opened and nothing logged why it wasn't restarted (#60)
        guard WCSession.isSupported(), s.activationState == .activated, s.isPaired, s.isWatchAppInstalled else {
            if !background {
                // paired but not installed: the iPhone's active watch is one without the app (#94: the old Series 10,
                // still paired, wins Auto Switch at times; the phone only talks to the active watch)
                let worn = await lastWatchHeartRate()
                await seen(c, ["skip": "watch_link", "activated": s.activationState == .activated, "paired": s.isPaired,
                               "installed": s.isWatchAppInstalled, "watch_model": (worn?.model).map { $0 as Any } ?? NSNull()])
            }
            return
        }
        let h = Calendar.current.component(.hour, from: Date())
        guard h >= 8 && h < 23 else { return }
        // in front: every 3 min at most, and a refused background try doesn't hold the next open back; else 20 min
        let d = UserDefaults.standard
        let lastFront = d.object(forKey: "keeperTry") as? Date ?? .distantPast
        let lastBack = d.object(forKey: "keeperTryBg") as? Date ?? .distantPast
        let sinceTry = Date().timeIntervalSince(background ? max(lastFront, lastBack) : lastFront)
        let minGap: TimeInterval = background ? 20 * 60 : 3 * 60
        if sinceTry < minGap { return }
        keeping = true
        defer { keeping = false }
        let api = API(creds: c)
        guard let j = await keeperState(api) else { await seen(c, ["skip": "no_state", "background": background]); return }
        if j["running"] as? Bool == true {
            clearDownNotification()
            return
        }
        if j["user_stopped"] as? Bool == true { await seen(c, ["skip": "user_stopped", "background": background]); return }
        if j["yield"] as? Bool == true && reason != "workout_ended" {   // another app's workout has it
            await seen(c, ["skip": "yield", "background": background])
            return
        }
        var attempt: [String: Any] = ["background": background]
        if let reason { attempt["reason"] = reason }
        if UIApplication.shared.isProtectedDataAvailable {
            let newest = await lastWatchHeartRate()
            guard let hr = newest?.at, Date().timeIntervalSince(hr) < 15 * 60 else {   // not worn
                await seen(c, ["skip": "not_worn", "background": background,
                               "watch_hr_age_s": newest.map { Int(Date().timeIntervalSince($0.at)) as Any } ?? NSNull()])
                return
            }
            attempt["hr_age_s"] = Int(Date().timeIntervalSince(hr))
            if let m = newest?.model { attempt["watch_model"] = m }   // the worn watch (#94)
        } else {
            attempt["locked"] = true
        }
        d.set(Date(), forKey: background ? "keeperTryBg" : "keeperTry")
        let (ok, err) = await startWatch()
        attempt["ok"] = ok
        if let err { attempt["error"] = err }
        if !background { message = ok ? "The habit watch had stopped: started it on the watch" : nil }
        // worn (or the database says down while worn) and refused: ask for a tap
        let dbHealth = j["health"] as? [String: Any]
        if !ok && (attempt["hr_age_s"] != nil || dbHealth?["state"] as? String == "down_worn") {
            attempt["notified"] = await notifyDown(dbHealth, afterWorkout: reason == "workout_ended")
        }
        _ = try? await api.rpc("app_applewatch_keeper", json: ["p_attempt": attempt])
        if ok && !background { await verifyStarted(api) }
    }

    /// a keeper decision to the database (errors ignored)
    private func seen(_ c: Credentials, _ detail: [String: Any]) async {
        _ = try? await API(creds: c).rpc("app_client_seen", json: ["p_kind": "phone_keeper", "p_detail": detail])
    }

    /// The keeper's answer; its health detail goes to keeperStatus.
    private func keeperState(_ api: API) async -> [String: Any]? {
        guard let d = try? await api.rpc("app_applewatch_keeper"),
              let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return nil }
        keeperStatus = (j["health"] as? [String: Any])?["detail"] as? String
        return j
    }

    /// 90 s after a start from here: did a minute arrive? 2026-12-04 14:58 an ok start left no session and nothing
    /// said so. Logged as a 'phone_start' with verify (and shown under the button).
    private func verifyStarted(_ api: API) async {
        try? await Task.sleep(for: .seconds(90))
        guard let j = await keeperState(api) else { return }
        let running = j["running"] as? Bool == true
        if running {
            clearDownNotification()
        } else {
            message = "The watch didn't start logging: open Habits on the watch and tap Start habit watch"
        }
        _ = try? await api.rpc("app_applewatch_keeper", json: ["p_attempt": ["verify": true, "running": running]])
    }

    /// "Watch logging stopped: tap to restart" (one at a time, at most every 45 min). The tap opens the app, whose
    /// foreground keeper starts the watch app.
    private func notifyDown(_ state: [String: Any]?, afterWorkout: Bool) async -> Bool {
        let d = UserDefaults.standard
        if let last = d.object(forKey: "keeperNotified") as? Date, Date().timeIntervalSince(last) < 45 * 60 { return false }
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else { return false }
        let content = UNMutableNotificationContent()
        content.title = afterWorkout ? "Workout over: watch logging is off" : "Watch logging stopped"
        content.body = (state?["detail"] as? String).map { "Tap to restart the habit watch (\($0))." }
            ?? "Tap to restart the habit watch."
        content.sound = .default
        do {
            try await center.add(UNNotificationRequest(identifier: Self.downNotification, content: content, trigger: nil))
        } catch {
            return false
        }
        d.set(Date(), forKey: "keeperNotified")
        return true
    }

    private func clearDownNotification() {
        let center = UNUserNotificationCenter.current()
        center.removeDeliveredNotifications(withIdentifiers: [Self.downNotification])
        center.removePendingNotificationRequests(withIdentifiers: [Self.downNotification])
    }

    /// Once, in front: permission for the "Watch logging stopped" notification.
    func askNotifications() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    /// The newest heart rate sample from an Apple Watch (in the last hour) and that watch's model ("Watch7,x": Series 10).
    private func lastWatchHeartRate() async -> (at: Date, model: String?)? {
        await withCheckedContinuation { cont in
            let pred = HKQuery.predicateForSamples(withStart: Date().addingTimeInterval(-3600), end: nil)
            let q = HKSampleQuery(sampleType: HKQuantityType(.heartRate), predicate: pred, limit: 20,
                                  sortDescriptors: [NSSortDescriptor(key: HKSampleSortIdentifierEndDate, ascending: false)]) { _, s, _ in
                let w = (s ?? []).first { ($0.sourceRevision.productType ?? "").hasPrefix("Watch") || $0.device?.model == "Watch" }
                cont.resume(returning: w.map { ($0.endDate, $0.sourceRevision.productType) })
            }
            health.execute(q)
        }
    }

    /// The end of the newest workout in Health that ended in the last 15 min (another app's: the habit watch's own
    /// sessions are discarded, never saved).
    private func recentWorkoutEnd() async -> Date? {
        await withCheckedContinuation { cont in
            let pred = HKQuery.predicateForSamples(withStart: Date().addingTimeInterval(-6 * 3600), end: nil)
            let q = HKSampleQuery(sampleType: HKObjectType.workoutType(), predicate: pred, limit: 1,
                                  sortDescriptors: [NSSortDescriptor(key: HKSampleSortIdentifierEndDate, ascending: false)]) { _, s, _ in
                let end = s?.first?.endDate
                cont.resume(returning: end.flatMap { Date().timeIntervalSince($0) < 15 * 60 ? $0 : nil })
            }
            health.execute(q)
        }
    }

    /// Health's background deliveries of heart rate (hourly at most) run the keeper with the app in the background.
    func observeHeartRate() {
        guard !observingHr, HKHealthStore.isHealthDataAvailable() else { return }
        observingHr = true
        let t = HKQuantityType(.heartRate)
        let q = HKObserverQuery(sampleType: t, predicate: nil) { _, done, error in
            Task { @MainActor in
                if error == nil {
                    await AppleWatch.shared.keepRunning(Credentials.load(),
                                                        background: UIApplication.shared.applicationState != .active)
                }
                done()
            }
        }
        health.execute(q)
        health.enableBackgroundDelivery(for: t, frequency: .hourly) { _, _ in }
        observeWorkouts()
    }

    /// Another app's workout (Workout, Hevy) ends the habit watch's session; when it reaches Health (delivered right
    /// away), the keeper runs with reason workout_ended, which passes the hold the database keeps for 90 min after
    /// such an end. Only for a workout that ended in the last 15 min (the query also fires at launch).
    private func observeWorkouts() {
        guard !observingWorkouts else { return }
        observingWorkouts = true
        let t = HKObjectType.workoutType()
        let q = HKObserverQuery(sampleType: t, predicate: nil) { _, done, error in
            Task { @MainActor in
                if error == nil, await AppleWatch.shared.recentWorkoutEnd() != nil {
                    await AppleWatch.shared.keepRunning(Credentials.load(),
                                                        background: UIApplication.shared.applicationState != .active,
                                                        reason: "workout_ended")
                }
                done()
            }
        }
        health.execute(q)
        health.enableBackgroundDelivery(for: t, frequency: .immediate) { _, _ in }
    }

    // MARK: ECG

    func importECGs() async {
        guard !syncing, creds.isComplete, HKHealthStore.isHealthDataAvailable() else { return }
        syncing = true
        defer { syncing = false }
        let type = HKObjectType.electrocardiogramType()
        do {
            try await health.requestAuthorization(toShare: [], read: [type])
            let api = API(creds: creds)
            let latestData = try await api.rpc("app_apple_ecg_latest")
            let latest = (try? JSONDecoder().decode(Double?.self, from: latestData)) ?? nil   // epoch seconds
            let since = Date(timeIntervalSince1970: latest ?? 0)
            let ecgs = try await recordings(after: since)
            var batch: [[String: Any]] = []
            for e in ecgs {
                batch.append(try await row(e))
                if batch.count >= 5 { ecgSent += try await send(api, batch); batch = [] }
            }
            if !batch.isEmpty { ecgSent += try await send(api, batch) }
        } catch {
            message = "ECG import: \(APIError.describe(error))"
        }
    }

    private func send(_ api: API, _ rows: [[String: Any]]) async throws -> Int {
        let d = try await api.rpc("app_apple_ecg_add", json: ["p": rows])
        return (try? JSONDecoder().decode(Int.self, from: d)) ?? 0
    }

    private func recordings(after: Date) async throws -> [HKElectrocardiogram] {
        try await withCheckedThrowingContinuation { cont in
            let pred = HKQuery.predicateForSamples(withStart: after.addingTimeInterval(1), end: nil)
            let q = HKSampleQuery(sampleType: HKObjectType.electrocardiogramType(), predicate: pred, limit: 200,
                                  sortDescriptors: [NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: true)]) { _, s, err in
                if let err { cont.resume(throwing: err) } else { cont.resume(returning: (s as? [HKElectrocardiogram]) ?? []) }
            }
            health.execute(q)
        }
    }

    private func row(_ e: HKElectrocardiogram) async throws -> [String: Any] {
        let volts: [Double] = try await withCheckedThrowingContinuation { cont in
            var out: [Double] = []
            let q = HKElectrocardiogramQuery(e) { _, result in
                switch result {
                case .measurement(let m):
                    if let v = m.quantity(for: .appleWatchSimilarToLeadI) {
                        out.append(v.doubleValue(for: .voltUnit(with: .micro)))
                    }
                case .done: cont.resume(returning: out)
                case .error(let err): cont.resume(throwing: err)
                @unknown default: break
                }
            }
            health.execute(q)
        }
        let cls: String = switch e.classification {
        case .sinusRhythm: "sinus rhythm"
        case .atrialFibrillation: "atrial fibrillation"
        case .inconclusiveLowHeartRate: "inconclusive: low heart rate"
        case .inconclusiveHighHeartRate: "inconclusive: high heart rate"
        case .inconclusivePoorReading: "inconclusive: poor recording"
        case .inconclusiveOther: "inconclusive"
        case .unrecognized: "unrecognized"
        case .notSet: "not set"
        @unknown default: "unknown"
        }
        var r: [String: Any] = ["uuid": e.uuid.uuidString, "at": Self.iso(e.startDate), "classification": cls,
                                "symptoms": e.symptomsStatus == .present ? "present" : (e.symptomsStatus == HKElectrocardiogram.SymptomsStatus.none ? "none" : "not set"),
                                "signal": volts.map { $0.rounded() }]
        if let hr = e.averageHeartRate { r["heart_rate"] = hr.doubleValue(for: .count().unitDivided(by: .minute())) }
        if let hz = e.samplingFrequency { r["hz"] = hz.doubleValue(for: .hertz()) }
        return r
    }

    private static func iso(_ d: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.string(from: d)
    }

    // MARK: WCSessionDelegate

    nonisolated func session(_ s: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {
        Task { @MainActor in self.pushCredentials() }
    }

    nonisolated func sessionDidBecomeInactive(_ s: WCSession) {}

    nonisolated func sessionDidDeactivate(_ s: WCSession) { s.activate() }

    nonisolated func sessionWatchStateDidChange(_ s: WCSession) {
        Task { @MainActor in self.pushCredentials() }
    }
}
