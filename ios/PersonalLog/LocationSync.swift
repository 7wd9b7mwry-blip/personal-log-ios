import BackgroundTasks
import CoreLocation
import Foundation
import UIKit

/// Location from the Log app itself, in place of Overland (2026-11-30, the user). Low power: iOS visits (arrival /
/// departure), significant location changes (about every 500 m), and a geofence around each key place
/// (public.app_key_places): crossing one asks for a single precise fix, so the arrival / departure keeps its minute.
/// None needs the app open: iOS relaunches it in the background for each, which is why `resume()` runs at launch.
/// Fixes and visits go to public.ingest_location in Overland's payload (device_id "log-app"), queued in a file until
/// a post succeeds, so location.point and everything derived from it stay as they were.
@MainActor
final class LocationSync: NSObject, ObservableObject, CLLocationManagerDelegate {
    static let shared = LocationSync()

    @Published private(set) var status = "off"
    @Published private(set) var lastSent: Date?
    private var manager: CLLocationManager?
    private var queue: [[String: Any]] = []
    private var sending = false
    /// Count of items from the currently in-flight batch that are still at the front of `queue`.
    /// Decremented if cap-trimming drops from the front while a request is in flight (#2006).
    private var inFlightCount = 0
    private let file = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("location_queue.json")
    private static let device = "log-app"

    override init() {
        super.init()
        if let d = try? Data(contentsOf: file), let q = try? JSONSerialization.jsonObject(with: d) as? [[String: Any]] {
            queue = q
        }
    }

    /// At launch (also a background relaunch for a location event) and on every foreground: the manager and its
    /// delegate, the monitoring, the places' geofences, and what's queued sent.
    func resume(_ creds: Credentials) {
        guard creds.isComplete else { return }
        UIDevice.current.isBatteryMonitoringEnabled = true
        let m = manager ?? CLLocationManager()
        if manager == nil {
            m.delegate = self
            m.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
            manager = m
        }
        switch m.authorizationStatus {
        case .notDetermined:
            m.requestWhenInUseAuthorization()   // then Always (iOS asks in two steps)
        case .authorizedWhenInUse:
            m.requestAlwaysAuthorization()
            start(m)
        case .authorizedAlways:
            start(m)
        default:
            status = "not allowed (Settings > Log > Location: Always)"
        }
        Task { await refreshRegions(creds) }
        flush(creds)
    }

    private func activeStatus() -> String {
        guard let m = manager else { return "on" }
        switch m.authorizationStatus {
        case .authorizedAlways: return "on"
        case .authorizedWhenInUse: return "on while the app is open (allow Always)"
        default: return "not allowed (Settings > Log > Location: Always)"
        }
    }

    private func start(_ m: CLLocationManager) {
        m.startMonitoringSignificantLocationChanges()
        m.startMonitoringVisits()
        status = activeStatus()
    }

    private func refreshRegions(_ creds: Credentials) async {
        guard let m = manager, CLLocationManager.isMonitoringAvailable(for: CLCircularRegion.self),
              let d = try? await API(creds: creds).rpc("app_key_places"),
              let places = try? JSONSerialization.jsonObject(with: d) as? [[String: Any]] else { return }
        let want = places.prefix(20).compactMap { p -> CLCircularRegion? in
            guard let name = p["name"] as? String, let lat = p["lat"] as? Double, let lon = p["lon"] as? Double else { return nil }
            let r = CLCircularRegion(center: CLLocationCoordinate2D(latitude: lat, longitude: lon),
                                     radius: min(max((p["radius_m"] as? Double) ?? 100, 100), m.maximumRegionMonitoringDistance),
                                     identifier: "place:" + name)
            r.notifyOnEntry = true
            r.notifyOnExit = true
            return r
        }
        let ids = Set(want.map(\.identifier))
        for r in m.monitoredRegions where r.identifier.hasPrefix("place:") && !ids.contains(r.identifier) {
            m.stopMonitoring(for: r)
        }
        for r in want { m.startMonitoring(for: r) }
    }

    // MARK: delegate

    nonisolated func locationManagerDidChangeAuthorization(_ m: CLLocationManager) {
        Task { @MainActor in self.resume(Credentials.load()) }
    }

    nonisolated func locationManager(_ m: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        let feats = locations.map { Self.feature($0) }
        Task { @MainActor in self.add(feats) }
    }

    nonisolated func locationManager(_ m: CLLocationManager, didVisit v: CLVisit) {
        let f = Self.visit(v)
        Task { @MainActor in self.add([f]) }
    }

    /// a geofence crossed: one precise fix for the time and place
    nonisolated func locationManager(_ m: CLLocationManager, didEnterRegion region: CLRegion) { m.requestLocation() }
    nonisolated func locationManager(_ m: CLLocationManager, didExitRegion region: CLRegion) { m.requestLocation() }
    nonisolated func locationManager(_ m: CLLocationManager, didFailWithError error: Error) {}

    // MARK: queue

    private func add(_ feats: [[String: Any]]) {
        queue.append(contentsOf: feats)
        if queue.count > 5000 {
            let drop = queue.count - 5000
            queue.removeFirst(drop)
            inFlightCount = max(0, inFlightCount - drop)
        }
        save()
        flush(Credentials.load())
    }

    private func save() {
        if let d = try? JSONSerialization.data(withJSONObject: queue) { d.writeUnbacked(to: file) }
    }

    private static func parseISO(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)
    }

    func flush(_ creds: Credentials) {
        Task { await send(creds) }
    }

    /// (#2956) The retry for a send that failed: few fixes come while the phone sits still, so a failed post used to
    /// wait for the next one (10-20 h at home). iOS wakes the app for this now and then (not before 15 min).
    nonisolated static let retryTask = "location-flush"

    private func scheduleRetry() {
        let r = BGAppRefreshTaskRequest(identifier: Self.retryTask)
        r.earliestBeginDate = Date().addingTimeInterval(15 * 60)
        try? BGTaskScheduler.shared.submit(r)
    }

    /// Sends the queue in batches; awaitable for the background refresh. A failed post is tried once more a few
    /// seconds later (most failures are a 10 s timeout or a dropped connection), then left to `retryTask`.
    func send(_ creds: Credentials) async {
        guard !sending, !queue.isEmpty, creds.isComplete else { return }
        sending = true
        do {
            let bg = BackgroundHold("PersonalLog.LocationFlush")
            defer {
                bg.end()
                inFlightCount = 0
                sending = false
            }
            var batches = 0
            var retried = false
            while !queue.isEmpty && batches < 12 {
                let batch = Array(queue.prefix(500))
                inFlightCount = batch.count
                let hasStale = batch.contains { feat in
                    guard let props = feat["properties"] as? [String: Any],
                          let ts = props["timestamp"] as? String,
                          let d = Self.parseISO(ts) else { return false }
                    return Date().timeIntervalSince(d) > 1800
                }
                do {
                    _ = try await API(creds: creds).rpc(
                        "ingest_location",
                        json: ["p_body": ["locations": batch], "p_token": creds.token],
                        timeout: retried ? 15 : 10,
                        screen: "Location",
                        ignoreTransientTimeout: !hasStale
                    )
                    let remove = min(inFlightCount, queue.count)
                    if remove > 0 { queue.removeFirst(remove) }
                    inFlightCount = 0
                    save()
                    lastSent = Date()
                    status = activeStatus()
                    batches += 1
                } catch {
                    status = "send failed: \(APIError.describe(error))"
                    if !retried {
                        retried = true
                        try? await Task.sleep(for: .seconds(4))
                        continue
                    }
                    scheduleRetry()
                    break
                }
            }
            // #2054: a backlog past the cap goes on in the next pass instead of waiting for a location event
            if batches >= 12 && !queue.isEmpty {
                scheduleRetry()
                Task { [weak self] in
                    try? await Task.sleep(for: .seconds(5))
                    await self?.send(creds)
                }
            }
        }
    }

    // MARK: Overland's payload

    private nonisolated static func iso(_ d: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.string(from: d)
    }

    private nonisolated static func battery() -> Double? {
        let l = UIDevice.current.batteryLevel
        return l < 0 ? nil : Double(l)
    }

    private nonisolated static func feature(_ l: CLLocation) -> [String: Any] {
        var p: [String: Any] = ["timestamp": iso(l.timestamp), "horizontal_accuracy": l.horizontalAccuracy,
                                "altitude": l.altitude, "vertical_accuracy": l.verticalAccuracy,
                                "speed": l.speed, "course": l.course, "device_id": device]
        if let b = battery() { p["battery_level"] = b }
        return ["type": "Feature", "geometry": ["type": "Point", "coordinates": [l.coordinate.longitude, l.coordinate.latitude]],
                "properties": p]
    }

    private nonisolated static func visit(_ v: CLVisit) -> [String: Any] {
        var p: [String: Any] = ["type": "visit", "timestamp": iso(Date()), "horizontal_accuracy": v.horizontalAccuracy,
                                "device_id": device]
        if v.arrivalDate != .distantPast { p["arrival_date"] = iso(v.arrivalDate) }
        if v.departureDate != .distantFuture { p["departure_date"] = iso(v.departureDate) }
        return ["type": "Feature", "geometry": ["type": "Point", "coordinates": [v.coordinate.longitude, v.coordinate.latitude]],
                "properties": p]
    }
}
