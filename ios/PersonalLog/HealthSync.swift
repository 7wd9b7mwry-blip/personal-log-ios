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
/// Runs on every foreground (at most every 15 min) and in the app's background refresh.
@MainActor
final class HealthSync {
    static let shared = HealthSync()
    private let health = HKHealthStore()
    private var running = false
    private var lastRun: Date?
    private(set) var lastResult: String?

    private static let types: [(HKQuantityTypeIdentifier, String)] = [
        (.activeEnergyBurned, "active_energy"), (.heartRate, "heart_rate"),
        (.headphoneAudioExposure, "headphone_audio_exposure"), (.physicalEffort, "physical_effort"),
        (.dietaryWater, "dietary_water"),
    ]

    func sync(_ creds: Credentials, force: Bool = false) async {
        guard !running, creds.isComplete, HKHealthStore.isHealthDataAvailable() else { return }
        // Health can't be read while the phone is locked ("Protected health data is inaccessible": a background
        // refresh then failed): skipped, the next unlocked open does it
        guard UIApplication.shared.isProtectedDataAvailable else { return }
        if !force, let l = lastRun, Date().timeIntervalSince(l) < 15 * 60 { return }
        running = true
        defer { running = false }
        do {
            let read = Set(Self.types.map { HKQuantityType($0.0) as HKObjectType })
            try await health.requestAuthorization(toShare: [], read: read)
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
            while from < Date() {
                let to = min(cal.date(byAdding: .day, value: backfilled ? 2 : 1, to: from)!, Date())
                let metrics = try await payload(from, to)
                if !metrics.isEmpty {
                    _ = try await API(creds: creds).post("/rest/v1/rpc/ingest_health_auto_export",
                                                         json: ["data": ["metrics": metrics]], timeout: 90)
                    sent += metrics.map { "\($0["name"]!) \(($0["data"] as? [Any])?.count ?? 0)" }
                }
                if !backfilled, to < today { UserDefaults.standard.set(to, forKey: "healthBackfilledThrough") }
                from = to
            }
            UserDefaults.standard.set(true, forKey: "healthBackfilled")
            lastRun = Date()
            lastResult = (sent.isEmpty ? "nothing to send" : "sent " + sent.joined(separator: ", "))
                + " · " + Date().formatted(date: .omitted, time: .shortened)
        } catch {
            lastResult = "failed: \(error.localizedDescription) · " + Date().formatted(date: .omitted, time: .shortened)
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

    /// Health Auto Export's time format, e.g. "2026-11-28 01:12:31 -0500"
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
                    if (error as? HKError)?.code == .errorNoData { cont.resume(returning: []) } else { cont.resume(throwing: error) }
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

    /// each sample with its start, end and source (the device's name)
    private func samples(_ id: HKQuantityTypeIdentifier, _ unit: HKUnit, _ from: Date, _ to: Date) async throws -> [[String: Any]] {
        let type = HKQuantityType(id)
        let pred = HKQuery.predicateForSamples(withStart: from, end: to, options: .strictStartDate)
        return try await withCheckedThrowingContinuation { cont in
            let q = HKSampleQuery(sampleType: type, predicate: pred, limit: HKObjectQueryNoLimit,
                                  sortDescriptors: [NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: true)]) { _, s, error in
                if let error {
                    if (error as? HKError)?.code == .errorNoData { cont.resume(returning: []) } else { cont.resume(throwing: error) }
                    return
                }
                let out: [[String: Any]] = (s as? [HKQuantitySample] ?? []).map { x in
                    ["date": Self.fmt.string(from: x.startDate), "start": Self.fmt.string(from: x.startDate),
                     "end": Self.fmt.string(from: x.endDate), "qty": x.quantity.doubleValue(for: unit),
                     "source": x.sourceRevision.source.name]
                }
                cont.resume(returning: out)
            }
            health.execute(q)
        }
    }
}
