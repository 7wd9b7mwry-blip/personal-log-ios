import CoreLocation
import Foundation
import HealthKit
import UIKit

/// Apple Health read by the app itself (2026-11-30, the user: Health Auto Export no longer needed). Each sync sends
/// yesterday and today whole, in Health Auto Export's payload shape, to the same endpoint
/// (public.ingest_health_auto_export -> apple_health.payload -> process_pending), so everything downstream is
/// unchanged. A payload covers whole days: what it doesn't hold for a day is removed there, so a day is always sent
/// complete.
///   active_energy             kcal per minute, Health's own de-duplicated sum (the Watch and Oura both write it)
///   heart_rate                per minute: average and max (workout heart rate, issue 16), de-duplicated
///   headphone_audio_exposure  each sample with its start and end (the audio day metrics are time-weighted)
///   physical_effort           each sample
///   dietary_water             each entry (fl oz) with its app: the HidrateSpark bottles and the drinks logged here
/// Everything else the Apple Watch measures (2026-12-01: the user may drop the Oura ring for the Watch), each with its
/// device as the source so the Watch, the iPhone and Oura (it writes to Health too) stay apart (see
/// supabase/migrations/20261201001810_watch_health_metrics.sql for the daily metrics):
///   cumulative (steps, distance, energy, ring minutes, flights, daylight): Health's de-duplicated hourly sums
///     (source "Apple Health") and a total per device per day
///   discrete (resting / walking HR, HRV SDNN, HR recovery, respiratory rate, SpO2, wrist temperature, VO2 max, AFib
///     burden, breathing disturbances, steadiness): each sample; walking / running metrics: hourly means per device;
///     heart_rate_5min: the Watch's own heart rate per 5 min (and the Happy Ring's, 2026-12-03); blood pressure, EDA and
///     body temperature (the Happy Ring or a cuff, if their apps save them)
///   category: sleep stages (sleep_core / _deep / _rem / _awake / _in_bed / _asleep_unspecified, minutes), mindful
///     sessions, stand hours, heart / audio / steadiness / sleep apnea notifications, state of mind (valence),
///     handwashing and toothbrushing (seconds each)
///   also AirPods hearing protection (environmental_sound_reduction, dB) and falls (number_of_times_fallen)
///   workouts with their route (public.app_health_workouts)
/// The new types' history is backfilled once from 2026-08-01 (the Watch's earlier trial and Oura overlap), 20 days a
/// sync. Runs on every foreground (at most every 15 min), in the app's background refresh and when Health has new
/// sleep, HRV, resting HR, wrist temperature or a workout (background delivery, hourly at most).
@MainActor
final class HealthSync {
    static let shared = HealthSync()
    private let health = HKHealthStore()
    private var running = false
    private var runStarted: Date?
    private var observing = false
    private var lastRun: Date?
    private(set) var lastResult: String?
    private var stage: String?   // where the current run is (reported when a later run finds it unfinished)

    private static let types: [(HKQuantityTypeIdentifier, String)] = [
        (.activeEnergyBurned, "active_energy"), (.heartRate, "heart_rate"),
        (.headphoneAudioExposure, "headphone_audio_exposure"), (.physicalEffort, "physical_effort"),
        (.dietaryWater, "dietary_water"),
    ]

    private enum Kind { case cumulative, discrete, hourly }
    private struct QType {
        let id: HKQuantityTypeIdentifier
        let name: String
        let unit: HKUnit
        let units: String
        var scale: Double = 1
        let kind: Kind
    }

    private static let bpm = HKUnit.count().unitDivided(by: .minute())
    private static let mps = HKUnit.meter().unitDivided(by: .second())
    /// the Watch's types; Apple's own RMSSD from iOS 27 (Series 12 measures HRV up to every 5 min), next to SDNN
    private static var watchTypes: [QType] {
        var t = baseWatchTypes
        if #available(iOS 27, *), let rmssd = rmssdType {
            t.append(QType(id: rmssd, name: "heart_rate_variability_rmssd", unit: .secondUnit(with: .milli), units: "ms",
                           kind: .discrete))
        }
        return t
    }

    /// HKQuantityTypeIdentifier.heartRateVariabilityRMSSD (iOS 27) by its raw value, so the app still builds on an
    /// older SDK; nil when this iOS doesn't know it (HKQuantityType(id) would crash on an unknown one)
    private static let rmssdType: HKQuantityTypeIdentifier? = {
        let id = HKQuantityTypeIdentifier(rawValue: "HKQuantityTypeIdentifierHeartRateVariabilityRMSSD")
        return HKObjectType.quantityType(forIdentifier: id) == nil ? nil : id
    }()

    private static let baseWatchTypes: [QType] = [
        QType(id: .stepCount, name: "step_count", unit: .count(), units: "count", kind: .cumulative),
        QType(id: .distanceWalkingRunning, name: "distance_walking_running", unit: .meter(), units: "m", kind: .cumulative),
        QType(id: .distanceCycling, name: "distance_cycling", unit: .meter(), units: "m", kind: .cumulative),
        QType(id: .basalEnergyBurned, name: "basal_energy_burned", unit: .kilocalorie(), units: "kcal", kind: .cumulative),
        QType(id: .appleExerciseTime, name: "apple_exercise_time", unit: .minute(), units: "min", kind: .cumulative),
        QType(id: .appleStandTime, name: "apple_stand_time", unit: .minute(), units: "min", kind: .cumulative),
        QType(id: .appleMoveTime, name: "apple_move_time", unit: .minute(), units: "min", kind: .cumulative),
        QType(id: .flightsClimbed, name: "flights_climbed", unit: .count(), units: "count", kind: .cumulative),
        QType(id: .timeInDaylight, name: "time_in_daylight", unit: .minute(), units: "min", kind: .cumulative),
        QType(id: .restingHeartRate, name: "resting_heart_rate", unit: bpm, units: "count/min", kind: .discrete),
        QType(id: .walkingHeartRateAverage, name: "walking_heart_rate_average", unit: bpm, units: "count/min", kind: .discrete),
        QType(id: .heartRateVariabilitySDNN, name: "heart_rate_variability", unit: .secondUnit(with: .milli), units: "ms", kind: .discrete),
        QType(id: .heartRateRecoveryOneMinute, name: "heart_rate_recovery_one_minute", unit: bpm, units: "count/min", kind: .discrete),
        QType(id: .respiratoryRate, name: "respiratory_rate", unit: bpm, units: "count/min", kind: .discrete),
        QType(id: .oxygenSaturation, name: "oxygen_saturation", unit: .percent(), units: "%", scale: 100, kind: .discrete),
        QType(id: .appleSleepingWristTemperature, name: "apple_sleeping_wrist_temperature", unit: .degreeCelsius(), units: "degC", kind: .discrete),
        QType(id: .vo2Max, name: "vo2_max", unit: HKUnit(from: "ml/kg*min"), units: "ml/kg*min", kind: .discrete),
        QType(id: .atrialFibrillationBurden, name: "atrial_fibrillation_burden", unit: .percent(), units: "%", scale: 100, kind: .discrete),
        QType(id: .appleSleepingBreathingDisturbances, name: "apple_sleeping_breathing_disturbances", unit: .count(), units: "count", kind: .discrete),
        QType(id: .appleWalkingSteadiness, name: "apple_walking_steadiness", unit: .percent(), units: "%", scale: 100, kind: .discrete),
        QType(id: .sixMinuteWalkTestDistance, name: "six_minute_walk_test_distance", unit: .meter(), units: "m", kind: .discrete),
        QType(id: .environmentalSoundReduction, name: "environmental_sound_reduction", unit: .decibelAWeightedSoundPressureLevel(), units: "dB", kind: .discrete),
        QType(id: .numberOfTimesFallen, name: "number_of_times_fallen", unit: .count(), units: "count", kind: .discrete),
        QType(id: .walkingSpeed, name: "walking_speed", unit: mps, units: "m/s", kind: .hourly),
        QType(id: .walkingStepLength, name: "walking_step_length", unit: .meter(), units: "m", kind: .hourly),
        QType(id: .walkingAsymmetryPercentage, name: "walking_asymmetry_percentage", unit: .percent(), units: "%", scale: 100, kind: .hourly),
        QType(id: .walkingDoubleSupportPercentage, name: "walking_double_support_percentage", unit: .percent(), units: "%", scale: 100, kind: .hourly),
        QType(id: .stairAscentSpeed, name: "stair_ascent_speed", unit: mps, units: "m/s", kind: .hourly),
        QType(id: .stairDescentSpeed, name: "stair_descent_speed", unit: mps, units: "m/s", kind: .hourly),
        QType(id: .runningSpeed, name: "running_speed", unit: mps, units: "m/s", kind: .hourly),
        QType(id: .runningPower, name: "running_power", unit: .watt(), units: "W", kind: .hourly),
        QType(id: .runningStrideLength, name: "running_stride_length", unit: .meter(), units: "m", kind: .hourly),
        QType(id: .runningVerticalOscillation, name: "running_vertical_oscillation", unit: .meterUnit(with: .centi), units: "cm", kind: .hourly),
        QType(id: .runningGroundContactTime, name: "running_ground_contact_time", unit: .secondUnit(with: .milli), units: "ms", kind: .hourly),
        // the Happy Ring (2026-12-03, ordered): blood pressure, skin conductance (EDA), skin / body temperature, if its
        // app saves them to Health; a cuff's readings arrive the same way (the check against the ring). Each sample with
        // its source; the daily metrics are apple_health.derive_happy (supabase/migrations/20261203055500_*).
        QType(id: .bloodPressureSystolic, name: "blood_pressure_systolic", unit: .millimeterOfMercury(), units: "mmHg", kind: .discrete),
        QType(id: .bloodPressureDiastolic, name: "blood_pressure_diastolic", unit: .millimeterOfMercury(), units: "mmHg", kind: .discrete),
        QType(id: .electrodermalActivity, name: "electrodermal_activity", unit: .siemenUnit(with: .micro), units: "uS", kind: .discrete),
        QType(id: .bodyTemperature, name: "body_temperature", unit: .degreeCelsius(), units: "degC", kind: .discrete),
    ]

    /// category types other than sleep: qty = minutes (mindful), seconds (handwashing, toothbrushing), 1 for a stood
    /// hour (0 idle), 1 per notification
    private static var categories: [(HKCategoryTypeIdentifier, String)] {
        var c = baseCategories
        if #available(iOS 26.2, *) { c.append((.hypertensionEvent, "hypertension_event")) }
        return c
    }

    private static let baseCategories: [(HKCategoryTypeIdentifier, String)] = [
        (.mindfulSession, "mindful_session"), (.appleStandHour, "apple_stand_hour"),
        (.irregularHeartRhythmEvent, "irregular_heart_rhythm_event"), (.highHeartRateEvent, "high_heart_rate_event"),
        (.lowHeartRateEvent, "low_heart_rate_event"), (.lowCardioFitnessEvent, "low_cardio_fitness_event"),
        (.appleWalkingSteadinessEvent, "walking_steadiness_event"),
        (.environmentalAudioExposureEvent, "environmental_audio_exposure_event"),
        (.headphoneAudioExposureEvent, "headphone_audio_exposure_event"), (.sleepApneaEvent, "sleep_apnea_event"),
        (.handwashingEvent, "handwashing_event"), (.toothbrushingEvent, "toothbrushing_event"),
        // watchOS / iOS 26 (the SDK has no Apple sleep score type: checked in the CI build log, 2026-12-02)
        // (hypertension notifications from iOS 26.2: added in `categories`)
        (.sleepChanges, "sleep_changes"),
    ]

    /// the new types' history: from here, once
    private static let backfillStart = DateComponents(calendar: .current, year: 2026, month: 8, day: 1).date!

    private static var readTypes: Set<HKObjectType> {
        var s = Set(types.map { HKQuantityType($0.0) as HKObjectType })
        s.formUnion(watchTypes.map { HKQuantityType($0.id) as HKObjectType })
        s.formUnion(categories.map { HKCategoryType($0.0) as HKObjectType })
        s.insert(HKCategoryType(.sleepAnalysis))
        s.insert(HKQuantityType(.environmentalAudioExposure))
        s.insert(HKSampleType.stateOfMindType())
        s.insert(HKObjectType.workoutType())
        s.insert(HKSeriesType.workoutRoute())
        return s
    }

    /// Health tells the app when these change (also in the background, hourly at most): a night's sleep, HRV, resting
    /// HR, wrist temperature, a workout. Called at launch, so a background launch for a delivery finds its query.
    func observe() {
        guard !observing, HKHealthStore.isHealthDataAvailable() else { return }
        observing = true
        var watched: [HKSampleType] = [HKCategoryType(.sleepAnalysis), HKQuantityType(.heartRateVariabilitySDNN),
                                       HKQuantityType(.restingHeartRate), HKQuantityType(.appleSleepingWristTemperature),
                                       HKQuantityType(.bloodPressureSystolic), HKObjectType.workoutType()]
        if #available(iOS 27, *), let rmssd = Self.rmssdType { watched.append(HKQuantityType(rmssd)) }
        for t in watched {
            let q = HKObserverQuery(sampleType: t, predicate: nil) { _, done, error in
                Task { @MainActor in
                    if error == nil { await HealthSync.shared.sync(Credentials.load()) }
                    done()
                }
            }
            health.execute(q)
            health.enableBackgroundDelivery(for: t, frequency: .hourly) { _, _ in }
        }
    }

    func sync(_ creds: Credentials, force: Bool = false) async {
        // a run that never finished (12-06 14:46: nothing sent for a day while the app was opened) no longer blocks
        // every later one: after 10 min a new run goes ahead
        if running, let s = runStarted, Date().timeIntervalSince(s) < 10 * 60 { return }
        guard creds.isComplete, HKHealthStore.isHealthDataAvailable() else { return }
        // Health can't be read while the phone is locked ("Protected health data is inaccessible": a background
        // refresh then failed): skipped, the next unlocked open does it
        guard UIApplication.shared.isProtectedDataAvailable else { return }
        if !force, let l = lastRun, Date().timeIntervalSince(l) < 15 * 60 { return }
        running = true
        runStarted = Date()
        // a run started by a background delivery was suspended mid-upload and failed on resume as "took too long"
        // (12-11 01:17 start -> 01:22 timeout at day 12-09, every run unfinished so the backfill never completed,
        // #171): iOS's extra background time keeps it going; when that runs out the result says so
        let hold = BackgroundHold("Health sync")
        defer { running = false; hold.end() }
        // what the server sees of each run (applewatch.client_seen 'phone_health_start' / 'phone_health_result'):
        // nothing reached the database after 12-06 14:46 and a failure only showed in Settings (#60)
        let unfinished = stage
        stage = "authorize"
        await report(creds, "phone_health_start", ["unfinished": unfinished ?? "", "force": force,
                                                   "front": UIApplication.shared.applicationState == .active])
        do {
            // the permission sheet only in front (new types since the last ask show it once)
            // (not waited on past 30 s: a sheet that never answers would hold the sync forever)
            if UIApplication.shared.applicationState == .active {
                let read = Self.readTypes
                await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                    let once = ResumeOnce(c)
                    health.requestAuthorization(toShare: [], read: read) { _, _ in once.resume() }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 30) { once.resume() }
                }
            }
            let cal = Calendar.current
            let today = cal.startOfDay(for: Date())
            // the first time: the last 21 days (water had nothing since 2026-11-14; Auto Export's payloads failed from
            // 11-21), a day per payload, the progress kept after each (a big upload can outlast the reply's wait while
            // the server takes it: before, a timeout meant starting over); after that yesterday and today
            let doneThrough = UserDefaults.standard.object(forKey: "healthBackfilledThrough") as? Date
            let backfilled = UserDefaults.standard.bool(forKey: "healthBackfilled")
            var from = backfilled ? cal.date(byAdding: .day, value: -1, to: today)!
                                  : max(doneThrough ?? .distantPast, cal.date(byAdding: .day, value: -21, to: today)!)
            var sent: [String] = []
            // one 'now' for the loop: with Date() each time, the last pass was a sub-second window (from = to at the
            // payload's seconds) that app_health_workouts rejected, failing every run from 12-07 (#171)
            let now = Date()
            while from < now {
                stage = "day " + Self.fmt.string(from: from)
                let to = min(cal.date(byAdding: .day, value: backfilled ? 2 : 1, to: from)!, now)
                var metrics = try await payload(from, to)
                metrics += await watchPayload(from, to)
                if !metrics.isEmpty {
                    _ = try await API(creds: creds).post("/rest/v1/rpc/ingest_health_auto_export",
                                                         json: ["data": ["metrics": metrics]], timeout: 90)
                    sent += metrics.map { "\($0["name"]!) \(($0["data"] as? [Any])?.count ?? 0)" }
                }
                let w = try await sendWorkouts(creds, from, to)
                if w > 0 { sent.append("workouts \(w)") }
                if !backfilled, to < today { UserDefaults.standard.set(to, forKey: "healthBackfilledThrough") }
                from = to
            }
            UserDefaults.standard.set(true, forKey: "healthBackfilled")
            // the Watch types' history, a day per payload, 20 days a sync, up to the day before yesterday (the
            // regular payload has yesterday and today)
            if !UserDefaults.standard.bool(forKey: "healthWatchBackfilled") {
                stage = "history"
                var day = (UserDefaults.standard.object(forKey: "healthWatchBackfilledThrough") as? Date) ?? Self.backfillStart
                let end = cal.date(byAdding: .day, value: -1, to: today)!
                var n = 0
                while day < end, n < 20 {
                    let next = cal.date(byAdding: .day, value: 1, to: day)!
                    let metrics = await watchPayload(day, next)
                    if !metrics.isEmpty {
                        _ = try await API(creds: creds).post("/rest/v1/rpc/ingest_health_auto_export",
                                                             json: ["data": ["metrics": metrics]], timeout: 90)
                    }
                    _ = try await sendWorkouts(creds, day, next, always: false)
                    UserDefaults.standard.set(next, forKey: "healthWatchBackfilledThrough")
                    day = next
                    n += 1
                }
                if day >= end { UserDefaults.standard.set(true, forKey: "healthWatchBackfilled") }
                if n > 0 { sent.append("history \(n) days to \(day.formatted(date: .abbreviated, time: .omitted))") }
            }
            lastRun = Date()
            lastResult = (sent.isEmpty ? "nothing to send" : "sent " + sent.joined(separator: ", "))
                + " · " + Date().formatted(date: .omitted, time: .shortened)
            await report(creds, "phone_health_result", ["ok": true, "result": lastResult ?? ""])
        } catch {
            lastResult = "failed: \(error.localizedDescription) · " + Date().formatted(date: .omitted, time: .shortened)
            await report(creds, "phone_health_result", ["ok": false, "stage": stage ?? "", "bg_expired": hold.expired,
                                                        "error": String(APIError.describe(error).prefix(300))])
        }
        stage = nil
    }

    /// A run's start / result to the database with what explains a silent one: this build, iOS, whether Health
    /// would still show its permission sheet, and the newest heart rate the app can read (none at all: read access
    /// is off, Health hides that from apps). Never throws; one small call.
    private func report(_ creds: Credentials, _ kind: String, _ detail: [String: Any]) async {
        var d = detail
        let info = Bundle.main.infoDictionary
        d["app"] = "\(info?["CFBundleShortVersionString"] as? String ?? "?") (\(info?["CFBundleVersion"] as? String ?? "?"))"
        d["ios"] = UIDevice.current.systemVersion
        if kind == "phone_health_start" {
            let status = try? await health.statusForAuthorizationRequest(toShare: [], read: Self.readTypes)
            let request: String = switch status {
                case .unnecessary: "unnecessary"
                case .shouldRequest: "should_request"
                default: "unknown"
            }
            d["read_request"] = request
            if let hr = await newestHeartRate() {
                d["hr_age_s"] = Int(Date().timeIntervalSince(hr.at))
                d["hr_source"] = hr.source
                if let m = hr.model { d["hr_model"] = m }   // "Watch7,x" = the old Series 10 (#94)
            }
            d["backfilled"] = UserDefaults.standard.bool(forKey: "healthBackfilled")
        }
        _ = try? await API(creds: creds).rpc("app_client_seen", json: ["p_kind": kind, "p_detail": d])
    }

    /// the newest heart rate sample of the last day (any device), its device's name and hardware model
    private func newestHeartRate() async -> (at: Date, source: String, model: String?)? {
        await withCheckedContinuation { cont in
            let pred = HKQuery.predicateForSamples(withStart: Date().addingTimeInterval(-86400), end: nil)
            let q = HKSampleQuery(sampleType: HKQuantityType(.heartRate), predicate: pred, limit: 1,
                                  sortDescriptors: [NSSortDescriptor(key: HKSampleSortIdentifierEndDate, ascending: false)]) { _, s, _ in
                cont.resume(returning: s?.first.map { (at: $0.endDate, source: $0.sourceRevision.source.name,
                                                       model: $0.sourceRevision.productType) })
            }
            health.execute(q)
        }
    }

    /// One payload's metrics for [from, to): whole days (a payload replaces what it covers).
    private func payload(_ from: Date, _ to: Date) async throws -> [[String: Any]] {
        var metrics: [[String: Any]] = []
        if let d = try await perMinute(.activeEnergyBurned, .kilocalorie(), from, to, sum: true), !d.isEmpty {
            metrics.append(["name": "active_energy", "units": "kcal", "data": d])
        }
        if let d = try await perMinute(.heartRate, HKUnit.count().unitDivided(by: .minute()), from, to, sum: false), !d.isEmpty {
            metrics.append(["name": "heart_rate", "units": "count/min", "data": d])
        }
        let audio = try await samples(.headphoneAudioExposure, .decibelAWeightedSoundPressureLevel(), from, to)
        if !audio.isEmpty { metrics.append(["name": "headphone_audio_exposure", "units": "dBASPL", "data": audio]) }
        let effort = try await samples(.physicalEffort,
                                       HKUnit.kilocalorie().unitDivided(by: HKUnit.hour().unitMultiplied(by: .gramUnit(with: .kilo))),
                                       from, to)
        if !effort.isEmpty { metrics.append(["name": "physical_effort", "units": "kcal/hr·kg", "data": effort]) }
        // water: the HidrateSpark bottles' sips and the drinks logged here, each saved to Health by its app (the
        // water metrics had nothing since Guava stopped on 2026-11-14)
        let water = try await samples(.dietaryWater, .fluidOunceUS(), from, to)
        if !water.isEmpty { metrics.append(["name": "dietary_water", "units": "fl_oz_us", "data": water]) }
        return metrics
    }

    /// The Watch's types for [from, to). Each type on its own: one that fails (not allowed, nothing there) is left out
    /// and the rest still go.
    private func watchPayload(_ from: Date, _ to: Date) async -> [[String: Any]] {
        var metrics: [[String: Any]] = []
        func add(_ name: String, _ units: String, _ data: [[String: Any]]?) {
            if let data, !data.isEmpty { metrics.append(["name": name, "units": units, "data": data]) }
        }
        for t in Self.watchTypes {
            switch t.kind {
            case .cumulative: add(t.name, t.units, try? await cumulative(t, from, to))
            case .hourly: add(t.name, t.units, try? await bySource(t.id, t.unit, t.scale, from, to, minutes: 60, only: nil))
            case .discrete: add(t.name, t.units, try? await samples(t.id, t.unit, from, to, scale: t.scale))
            }
        }
        // active energy per device per day (the merged per-minute sum is active_energy, above)
        add("active_energy_by_source", "kcal",
            (try? await cumulative(QType(id: .activeEnergyBurned, name: "active_energy_by_source", unit: .kilocalorie(),
                                         units: "kcal", kind: .cumulative), from, to, hourly: false)))
        // the Watch's and the Happy Ring's own heart rate (not the iPhone's or Oura's: Oura's comes from its API)
        add("heart_rate_5min", "count/min", try? await bySource(.heartRate, Self.bpm, 1, from, to, minutes: 5, only: ["watch", "happy"]))
        add("environmental_audio_exposure", "dBASPL",
            try? await samples(.environmentalAudioExposure, .decibelAWeightedSoundPressureLevel(), from, to))
        if let sleep = try? await sleepStages(from, to) {
            for (name, rows) in sleep.sorted(by: { $0.key < $1.key }) { add(name, "min", rows) }
        }
        for (id, name) in Self.categories {
            let units = name == "mindful_session" ? "min" : (id == .handwashingEvent || id == .toothbrushingEvent) ? "s" : "count"
            add(name, units, try? await category(id, name, from, to))
        }
        if let mood = try? await stateOfMind(from, to) {
            for (name, rows) in mood.sorted(by: { $0.key < $1.key }) { add(name, "valence", rows) }
        }
        return metrics
    }

    /// Health Auto Export's time format, e.g. "2026-11-28 01:12:31 -0500"
    /// a query that found nothing to read: no data of the type, or (iOS 27, a statistics query over a type no device
    /// writes) "Unable to invalidate interval: no data source available", which failed every run from 12-06 on
    nonisolated private static func noData(_ error: Error) -> Bool {
        (error as? HKError)?.code == .errorNoData || error.localizedDescription.contains("no data source available")
    }

    private static let fmt: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss Z"
        return f
    }()

    /// one value per minute with data: the sum (energy) or {Avg, Max, Min} (heart rate), Health's de-duplicated statistics
    private func perMinute(_ id: HKQuantityTypeIdentifier, _ unit: HKUnit, _ from: Date, _ to: Date,
                           sum: Bool) async throws -> [[String: Any]]? {
        let type = HKQuantityType(id)
        let pred = HKQuery.predicateForSamples(withStart: from, end: to, options: .strictStartDate)
        let opts: HKStatisticsOptions = sum ? .cumulativeSum : [.discreteAverage, .discreteMax, .discreteMin]
        return try await withCheckedThrowingContinuation { cont in
            let q = HKStatisticsCollectionQuery(quantityType: type, quantitySamplePredicate: pred, options: opts,
                                                anchorDate: Calendar.current.startOfDay(for: from),
                                                intervalComponents: DateComponents(minute: 1))
            q.initialResultsHandler = { _, result, error in
                if let error {
                    // no data of the type at all (or not allowed to read it): nothing to send
                    if Self.noData(error) { cont.resume(returning: []) } else { cont.resume(throwing: error) }
                    return
                }
                var out: [[String: Any]] = []
                result?.enumerateStatistics(from: from, to: to) { s, _ in
                    let date = Self.fmt.string(from: s.startDate)
                    if sum {
                        if let v = s.sumQuantity()?.doubleValue(for: unit), v > 0 {
                            out.append(["date": date, "qty": v, "source": "Apple Health"])
                        }
                    } else if let avg = s.averageQuantity()?.doubleValue(for: unit) {
                        out.append(["date": date, "Avg": avg, "Max": s.maximumQuantity()?.doubleValue(for: unit) ?? avg,
                                    "Min": s.minimumQuantity()?.doubleValue(for: unit) ?? avg, "source": "Apple Health"])
                    }
                }
                cont.resume(returning: out)
            }
            health.execute(q)
        }
    }

    /// each sample with its start, end and source (the device's name); qty x scale (fractions as percent)
    private func samples(_ id: HKQuantityTypeIdentifier, _ unit: HKUnit, _ from: Date, _ to: Date,
                         scale: Double = 1) async throws -> [[String: Any]] {
        let type = HKQuantityType(id)
        let pred = HKQuery.predicateForSamples(withStart: from, end: to, options: .strictStartDate)
        return try await withCheckedThrowingContinuation { cont in
            let q = HKSampleQuery(sampleType: type, predicate: pred, limit: HKObjectQueryNoLimit,
                                  sortDescriptors: [NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: true)]) { _, s, error in
                if let error {
                    if Self.noData(error) { cont.resume(returning: []) } else { cont.resume(throwing: error) }
                    return
                }
                let out: [[String: Any]] = (s as? [HKQuantitySample] ?? []).map { x in
                    ["date": Self.fmt.string(from: x.startDate), "start": Self.fmt.string(from: x.startDate),
                     "end": Self.fmt.string(from: x.endDate), "qty": x.quantity.doubleValue(for: unit) * scale,
                     "source": x.sourceRevision.source.name]
                }
                cont.resume(returning: out)
            }
            health.execute(q)
        }
    }

    /// a cumulative type: Health's de-duplicated sum per hour (source "Apple Health"; left out when hourly is false)
    /// and each device's total per day (date the day's start, end the next)
    private func cumulative(_ t: QType, _ from: Date, _ to: Date, hourly: Bool = true) async throws -> [[String: Any]] {
        let type = HKQuantityType(t.id)
        let unit = t.unit
        let pred = HKQuery.predicateForSamples(withStart: from, end: to, options: .strictStartDate)
        return try await withCheckedThrowingContinuation { cont in
            let q = HKStatisticsCollectionQuery(quantityType: type, quantitySamplePredicate: pred,
                                                options: [.cumulativeSum, .separateBySource],
                                                anchorDate: Calendar.current.startOfDay(for: from),
                                                intervalComponents: DateComponents(hour: 1))
            q.initialResultsHandler = { _, result, error in
                if let error {
                    if Self.noData(error) { cont.resume(returning: []) } else { cont.resume(throwing: error) }
                    return
                }
                var out: [[String: Any]] = []
                var perDay: [Date: [String: Double]] = [:]
                let cal = Calendar.current
                result?.enumerateStatistics(from: from, to: to) { s, _ in
                    if hourly, let v = s.sumQuantity()?.doubleValue(for: unit), v > 0 {
                        out.append(["date": Self.fmt.string(from: s.startDate), "qty": v, "source": "Apple Health"])
                    }
                    let day = cal.startOfDay(for: s.startDate)
                    for src in s.sources ?? [] {
                        if let v = s.sumQuantity(for: src)?.doubleValue(for: unit), v > 0 {
                            perDay[day, default: [:]][src.name, default: 0] += v
                        }
                    }
                }
                for (day, bySrc) in perDay {
                    let next = cal.date(byAdding: .day, value: 1, to: day)!
                    for (name, v) in bySrc {
                        out.append(["date": Self.fmt.string(from: day), "end": Self.fmt.string(from: next), "qty": v, "source": name])
                    }
                }
                cont.resume(returning: out)
            }
            health.execute(q)
        }
    }

    /// a discrete type's mean per device per interval (walking metrics hourly; the Watch's and the Happy Ring's heart
    /// rate per 5 min); only: the devices whose name contains one of these (nil: all)
    private func bySource(_ id: HKQuantityTypeIdentifier, _ unit: HKUnit, _ scale: Double, _ from: Date, _ to: Date,
                          minutes: Int, only: [String]?) async throws -> [[String: Any]] {
        let type = HKQuantityType(id)
        let pred = HKQuery.predicateForSamples(withStart: from, end: to, options: .strictStartDate)
        return try await withCheckedThrowingContinuation { cont in
            let q = HKStatisticsCollectionQuery(quantityType: type, quantitySamplePredicate: pred,
                                                options: [.discreteAverage, .separateBySource],
                                                anchorDate: Calendar.current.startOfDay(for: from),
                                                intervalComponents: DateComponents(minute: minutes))
            q.initialResultsHandler = { _, result, error in
                if let error {
                    if Self.noData(error) { cont.resume(returning: []) } else { cont.resume(throwing: error) }
                    return
                }
                var out: [[String: Any]] = []
                result?.enumerateStatistics(from: from, to: to) { s, _ in
                    var seen = Set<String>()
                    for src in s.sources ?? [] {
                        if let only, !only.contains(where: { src.name.localizedCaseInsensitiveContains($0) }) { continue }
                        guard !seen.contains(src.name), let v = s.averageQuantity(for: src)?.doubleValue(for: unit) else { continue }
                        seen.insert(src.name)
                        out.append(["date": Self.fmt.string(from: s.startDate), "qty": v * scale, "source": src.name])
                    }
                }
                cont.resume(returning: out)
            }
            health.execute(q)
        }
    }

    private func categorySamples(_ type: HKSampleType, _ from: Date, _ to: Date) async throws -> [HKSample] {
        let pred = HKQuery.predicateForSamples(withStart: from, end: to, options: .strictStartDate)
        return try await withCheckedThrowingContinuation { cont in
            let q = HKSampleQuery(sampleType: type, predicate: pred, limit: HKObjectQueryNoLimit,
                                  sortDescriptors: [NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: true)]) { _, s, error in
                if let error {
                    if Self.noData(error) { cont.resume(returning: []) } else { cont.resume(throwing: error) }
                    return
                }
                cont.resume(returning: s ?? [])
            }
            health.execute(q)
        }
    }

    private func row(_ x: HKSample, _ qty: Double) -> [String: Any] {
        ["date": Self.fmt.string(from: x.startDate), "start": Self.fmt.string(from: x.startDate),
         "end": Self.fmt.string(from: x.endDate), "qty": qty, "source": x.sourceRevision.source.name]
    }

    /// sleep stages as their own metrics (sleep_core, ...), qty = minutes, with the device (the Watch, the iPhone's
    /// in-bed schedule, Oura)
    private func sleepStages(_ from: Date, _ to: Date) async throws -> [String: [[String: Any]]] {
        let all = try await categorySamples(HKCategoryType(.sleepAnalysis), from, to)
        var out: [String: [[String: Any]]] = [:]
        for case let x as HKCategorySample in all {
            let name: String
            switch HKCategoryValueSleepAnalysis(rawValue: x.value) ?? .asleepUnspecified {
            case .inBed: name = "sleep_in_bed"
            case .awake: name = "sleep_awake"
            case .asleepCore: name = "sleep_core"
            case .asleepDeep: name = "sleep_deep"
            case .asleepREM: name = "sleep_rem"
            default: name = "sleep_asleep_unspecified"
            }
            out[name, default: []].append(row(x, x.endDate.timeIntervalSince(x.startDate) / 60))
        }
        return out
    }

    private func category(_ id: HKCategoryTypeIdentifier, _ name: String, _ from: Date, _ to: Date) async throws -> [[String: Any]] {
        let all = try await categorySamples(HKCategoryType(id), from, to)
        return all.compactMap { s -> [String: Any]? in
            guard let x = s as? HKCategorySample else { return nil }
            switch id {
            case .mindfulSession: return row(x, x.endDate.timeIntervalSince(x.startDate) / 60)
            case .handwashingEvent, .toothbrushingEvent: return row(x, x.endDate.timeIntervalSince(x.startDate))
            case .appleStandHour: return row(x, x.value == HKCategoryValueAppleStandHour.stood.rawValue ? 1 : 0)
            default: return row(x, 1)
            }
        }
    }

    /// State of Mind (logged in Health or the Mindfulness app): valence -1..1, daily mood and momentary emotions apart
    private func stateOfMind(_ from: Date, _ to: Date) async throws -> [String: [[String: Any]]] {
        let all = try await categorySamples(HKSampleType.stateOfMindType(), from, to)
        var out: [String: [[String: Any]]] = [:]
        for case let x as HKStateOfMind in all {
            let name = x.kind == .dailyMood ? "state_of_mind_daily_mood" : "state_of_mind_momentary"
            out[name, default: []].append(row(x, x.valence))
        }
        return out
    }

    // MARK: workouts

    /// the workouts that started in [from, to), all of them (one deleted in Health goes there too); the count sent.
    /// always: send an empty list too (the regular days); the history skips days without any
    private func sendWorkouts(_ creds: Credentials, _ from: Date, _ to: Date, always: Bool = true) async throws -> Int {
        guard let ws = try? await categorySamples(HKObjectType.workoutType(), from, to) else { return 0 }
        var out: [[String: Any]] = []
        for case let w as HKWorkout in ws {
            var d: [String: Any] = [
                "uuid": w.uuid.uuidString, "activity": Self.activityName(w.workoutActivityType),
                "activity_type": Int(w.workoutActivityType.rawValue),
                "start": Self.fmt.string(from: w.startDate), "end": Self.fmt.string(from: w.endDate),
                "duration_s": w.duration, "source": w.sourceRevision.source.name,
            ]
            if let e = w.statistics(for: HKQuantityType(.activeEnergyBurned))?.sumQuantity() {
                d["energy_kcal"] = e.doubleValue(for: .kilocalorie())
            }
            for id in [HKQuantityTypeIdentifier.distanceWalkingRunning, .distanceCycling, .distanceSwimming] {
                if let m = w.statistics(for: HKQuantityType(id))?.sumQuantity() { d["distance_m"] = m.doubleValue(for: .meter()); break }
            }
            if let hr = w.statistics(for: HKQuantityType(.heartRate)) {
                if let a = hr.averageQuantity() { d["avg_hr"] = a.doubleValue(for: Self.bpm) }
                if let m = hr.maximumQuantity() { d["max_hr"] = m.doubleValue(for: Self.bpm) }
            }
            if let dev = w.device { d["device"] = [dev.name, dev.model, dev.hardwareVersion].compactMap { $0 }.joined(separator: " ") }
            if let indoor = w.metadata?[HKMetadataKeyIndoorWorkout] as? Bool { d["indoor"] = indoor }
            var meta: [String: Any] = [:]
            for (k, v) in w.metadata ?? [:] {
                if let s = v as? String { meta[k] = s } else if let n = v as? NSNumber { meta[k] = n } else { meta[k] = String(describing: v) }
            }
            if !meta.isEmpty { d["metadata"] = meta }
            if let r = await route(w) {
                d["route"] = r.points
                d["route_points"] = r.count
            }
            out.append(d)
        }
        if out.isEmpty && !always { return 0 }
        _ = try await API(creds: creds).post("/rest/v1/rpc/app_health_workouts",
                                             json: ["p": ["from": Self.fmt.string(from: from), "to": Self.fmt.string(from: to),
                                                          "workouts": out]], timeout: 60)
        return out.count
    }

    /// the route, at most a point per 5 s and 2000 points: [lat, lon, altitude m, seconds from the start]
    private func route(_ w: HKWorkout) async -> (points: [[Double]], count: Int)? {
        let routes = (try? await withCheckedThrowingContinuation { (cont: CheckedContinuation<[HKWorkoutRoute], Error>) in
            let q = HKSampleQuery(sampleType: HKSeriesType.workoutRoute(), predicate: HKQuery.predicateForObjects(from: w),
                                  limit: HKObjectQueryNoLimit, sortDescriptors: nil) { _, s, error in
                if let error { cont.resume(throwing: error) } else { cont.resume(returning: s as? [HKWorkoutRoute] ?? []) }
            }
            health.execute(q)
        }) ?? []
        var locs: [CLLocation] = []
        for r in routes {
            let part = (try? await withCheckedThrowingContinuation { (cont: CheckedContinuation<[CLLocation], Error>) in
                var acc: [CLLocation] = []
                var finished = false
                let q = HKWorkoutRouteQuery(route: r) { _, batch, done, error in
                    if finished { return }
                    if let error { finished = true; cont.resume(throwing: error); return }
                    acc.append(contentsOf: batch ?? [])
                    if done { finished = true; cont.resume(returning: acc) }
                }
                health.execute(q)
            }) ?? []
            locs += part
        }
        guard !locs.isEmpty else { return nil }
        locs.sort { $0.timestamp < $1.timestamp }
        var kept: [CLLocation] = []
        for l in locs where kept.last.map({ l.timestamp.timeIntervalSince($0.timestamp) >= 5 }) ?? true { kept.append(l) }
        if kept.count > 2000 {
            let step = Double(kept.count) / 2000
            kept = (0..<2000).map { kept[Int(Double($0) * step)] }
        }
        let t0 = w.startDate
        let pts = kept.map { l in
            [(l.coordinate.latitude * 1e6).rounded() / 1e6, (l.coordinate.longitude * 1e6).rounded() / 1e6,
             (l.altitude * 10).rounded() / 10, l.timestamp.timeIntervalSince(t0).rounded()]
        }
        return (pts, locs.count)
    }

    private static func activityName(_ t: HKWorkoutActivityType) -> String {
        switch t {
        case .walking: return "walking"
        case .running: return "running"
        case .cycling: return "cycling"
        case .hiking: return "hiking"
        case .swimming: return "swimming"
        case .traditionalStrengthTraining: return "traditional_strength_training"
        case .functionalStrengthTraining: return "functional_strength_training"
        case .highIntensityIntervalTraining: return "hiit"
        case .coreTraining: return "core_training"
        case .elliptical: return "elliptical"
        case .rowing: return "rowing"
        case .stairClimbing: return "stair_climbing"
        case .yoga: return "yoga"
        case .pilates: return "pilates"
        case .mindAndBody: return "mind_and_body"
        case .flexibility: return "flexibility"
        case .cooldown: return "cooldown"
        case .mixedCardio: return "mixed_cardio"
        case .other: return "other"
        default: return "type_\(t.rawValue)"
        }
    }
}

/// iOS background time for one run (UIApplication.beginBackgroundTask): ended once, by the run or by iOS's expiry
@MainActor
private final class BackgroundHold {
    private var id: UIBackgroundTaskIdentifier = .invalid
    private(set) var expired = false
    init(_ name: String) {
        id = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            MainActor.assumeIsolated {
                self?.expired = true
                self?.end()
            }
        }
    }
    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}

/// resumes its continuation the first time only (the authorization reply or the 30 s timeout, whichever comes first)
private final class ResumeOnce: @unchecked Sendable {
    private var c: CheckedContinuation<Void, Never>?
    private let lock = NSLock()
    init(_ c: CheckedContinuation<Void, Never>) { self.c = c }
    func resume() {
        lock.lock()
        let k = c
        c = nil
        lock.unlock()
        k?.resume()
    }
}
