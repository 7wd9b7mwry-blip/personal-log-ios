import Foundation
import HealthKit
import UIKit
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
        pushCredentials()
        Task { await importECGs() }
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
        let c: [String: Any] = ["url": creds.url, "key": creds.key, "token": creds.token]
        do {
            try s.updateApplicationContext(c)
            watchSettings = "sent"
        } catch {
            watchSettings = "context failed: \(error.localizedDescription)"
        }
        s.transferUserInfo(c)
        if s.isReachable {
            s.sendMessage(c, replyHandler: { _ in Task { @MainActor in self.watchSettings = "received by the watch" } },
                          errorHandler: { e in Task { @MainActor in self.watchSettings = "message failed: \(e.localizedDescription)" } })
        }
    }

    /// the watch asks for the settings when it's open without them
    nonisolated func session(_ s: WCSession, didReceiveMessage message: [String: Any], replyHandler: @escaping ([String: Any]) -> Void) {
        let c = Credentials.load()
        replyHandler(message["want"] as? String == "settings" && c.isComplete ? ["url": c.url, "key": c.key, "token": c.token] : [:])
        Task { @MainActor in self.watchSettings = "asked for by the watch" }
    }

    func startOnWatch() {
        Task {
            let (ok, err) = await startWatch()
            message = ok ? "Starting on the watch" : (err ?? "Couldn't start")
            if ok { UserDefaults.standard.set(Date(), forKey: "keeperTry") }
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

    // MARK: keeping the habit watch running (2026-12-02)

    /// The habit watch stopped by itself three times in its first days and once stayed off 20 h, ~8 of them worn.
    /// On every foreground, background refresh and Health's (hourly) heart rate delivery: when the database has no
    /// minute from it in 10 min, it wasn't stopped by hand today (public.app_applewatch_keeper), it's 8 AM-11 PM and
    /// the watch is on the wrist (a heart rate from it in the last 15 min, when Health is readable: not while the phone
    /// is locked, then it tries anyway), start it from here (startWatchApp; at most every 20 min). Each try is logged
    /// (applewatch.record 'phone_start' with ok / error / background), so the data says whether iOS lets it work from
    /// the background.
    private var keeping = false
    private var observingHr = false

    func keepRunning(_ c: Credentials, background: Bool) async {
        let s = WCSession.default
        guard !keeping, c.isComplete, WCSession.isSupported(), s.activationState == .activated, s.isPaired,
              s.isWatchAppInstalled else { return }
        let h = Calendar.current.component(.hour, from: Date())
        guard h >= 8 && h < 23 else { return }
        if let last = UserDefaults.standard.object(forKey: "keeperTry") as? Date, Date().timeIntervalSince(last) < 20 * 60 { return }
        keeping = true
        defer { keeping = false }
        let api = API(creds: c)
        guard let d = try? await api.rpc("app_applewatch_keeper"),
              let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return }
        if j["running"] as? Bool == true || j["user_stopped"] as? Bool == true { return }
        var attempt: [String: Any] = ["background": background]
        if UIApplication.shared.isProtectedDataAvailable {
            guard let hr = await lastWatchHeartRate(), Date().timeIntervalSince(hr) < 15 * 60 else { return }   // not worn
            attempt["hr_age_s"] = Int(Date().timeIntervalSince(hr))
        } else {
            attempt["locked"] = true
        }
        UserDefaults.standard.set(Date(), forKey: "keeperTry")
        let (ok, err) = await startWatch()
        attempt["ok"] = ok
        if let err { attempt["error"] = err }
        if !background { message = ok ? "The habit watch had stopped: started it on the watch" : nil }
        _ = try? await api.rpc("app_applewatch_keeper", json: ["p_attempt": attempt])
    }

    /// The newest heart rate sample from an Apple Watch (in the last hour).
    private func lastWatchHeartRate() async -> Date? {
        await withCheckedContinuation { cont in
            let pred = HKQuery.predicateForSamples(withStart: Date().addingTimeInterval(-3600), end: nil)
            let q = HKSampleQuery(sampleType: HKQuantityType(.heartRate), predicate: pred, limit: 20,
                                  sortDescriptors: [NSSortDescriptor(key: HKSampleSortIdentifierEndDate, ascending: false)]) { _, s, _ in
                let w = (s ?? []).first { ($0.sourceRevision.productType ?? "").hasPrefix("Watch") || $0.device?.model == "Watch" }
                cont.resume(returning: w?.endDate)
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
            message = "ECG import: \(error.localizedDescription)"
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
