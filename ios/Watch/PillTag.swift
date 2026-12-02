import Foundation
import WatchKit

/// The pill case tag (feature request 65, 2026-12-02: "a normal-looking pill case that logs when opened"): a Minew E8
/// accelerometer tag inside the case, set in the phone app (Doses > Quick log > Pill case tag; analysis.setting
/// pill_tag). The beacon scans (Beacons.swift) pass its frames here: service data 0xFFE1, frame A1 03, battery %, x / y
/// / z (big endian 8.8 fixed point, g), then its MAC reversed (scripts/minew_tags.py parses the same frame at home;
/// watchOS hides MACs, so the frame's own copy identifies the tag). At the end of each scan: moving = consecutive
/// samples differ by move_g or more, or the tag tilted tilt_deg from its last still reading. An onset (moving after a
/// still scan, or moving and now loud after a quiet report) goes to public.app_pill_tag_open with the scan's loudest
/// RSSI: the server logs the dose when it's loud enough (the case in your hand by the watch, not in the backpack on
/// your back), once a day, and keeps every onset for tuning. Onsets queue with their time when offline.
@MainActor
final class PillTag: ObservableObject {
    static let shared = PillTag()

    struct Config: Codable {
        var enabled = false
        var mac: String?
        var dose = "Adderall"
        var rssi_min = -62
        var move_g = 0.06
        var tilt_deg = 25.0
        var min_gap_s = 120.0
        var scan_every_s = 20.0
    }

    struct Onset: Codable { let at: Date; let rssi: Int; let motion: Double; let tilt: Double }

    @Published private(set) var config: Config
    @Published private(set) var lastHeard: Date?
    @Published private(set) var lastRssi: Int?
    @Published private(set) var battery: Int?
    @Published private(set) var lastOnset: String?
    @Published private(set) var pending: [Onset]

    private var samples: [(x: Double, y: Double, z: Double, rssi: Int)] = []
    private var stillRef: (Double, Double, Double)?
    private var wasStill = true
    private var lastReport: Date?
    private var lastReportLoud = false
    private var fetchedAt: Date?
    private var sending = false

    /// The tag's MAC when it's on (what Beacons listens for).
    var activeMac: String? { config.enabled ? config.mac?.uppercased() : nil }

    init() {
        config = UserDefaults.standard.data(forKey: "pill_tag_config")
            .flatMap { try? JSONDecoder().decode(Config.self, from: $0) } ?? Config()
        pending = UserDefaults.standard.data(forKey: "pill_tag_pending")
            .flatMap { try? JSONDecoder().decode([Onset].self, from: $0) } ?? []
    }

    /// (battery, x, y, z, MAC) from the 0xFFE1 service data (without the UUID), else nil.
    nonisolated static func parse(_ d: Data) -> (Int, Double, Double, Double, String)? {
        let b = [UInt8](d)
        guard b.count >= 15, b[0] == 0xA1, b[1] == 0x03 else { return nil }
        func g(_ i: Int) -> Double {
            let v = Int(b[i]) << 8 | Int(b[i + 1])
            return Double(v > 32767 ? v - 65536 : v) / 256.0
        }
        let mac = b[9..<15].reversed().map { String(format: "%02X", $0) }.joined(separator: ":")
        return (Int(b[2]), g(3), g(5), g(7), mac)
    }

    /// A frame of the tag heard in the current scan.
    func heard(battery: Int, x: Double, y: Double, z: Double, rssi: Int) {
        samples.append((x, y, z, rssi))
        self.battery = battery
        lastHeard = Date()
        lastRssi = rssi
    }

    /// The end of a scan: an onset is reported, otherwise the still reading kept.
    func endScan() {
        defer { samples = [] }
        guard config.enabled, !samples.isEmpty else { return }
        // frames repeat between the tag's samples: only changes count as samples
        var s: [(Double, Double, Double)] = []
        for v in samples where s.last.map({ $0 != (v.x, v.y, v.z) }) ?? true { s.append((v.x, v.y, v.z)) }
        var motion = 0.0
        for i in s.indices.dropFirst() {
            let (a, b) = (s[i - 1], s[i])
            motion = max(motion, ((a.0 - b.0) * (a.0 - b.0) + (a.1 - b.1) * (a.1 - b.1) + (a.2 - b.2) * (a.2 - b.2)).squareRoot())
        }
        let n = Double(s.count)
        let mean = (s.reduce(0) { $0 + $1.0 } / n, s.reduce(0) { $0 + $1.1 } / n, s.reduce(0) { $0 + $1.2 } / n)
        let tilt = stillRef.flatMap { Self.angle($0, mean) } ?? 0
        let rssi = samples.map { $0.rssi }.max() ?? -127
        let moving = motion >= config.move_g || tilt >= config.tilt_deg
        guard moving else {
            stillRef = mean
            wasStill = true
            lastReportLoud = false
            return
        }
        let loud = rssi >= config.rssi_min
        let gapOK = lastReport.map { Date().timeIntervalSince($0) >= config.min_gap_s } ?? true
        defer { wasStill = false }
        guard gapOK, wasStill || (loud && !lastReportLoud), rssi >= config.rssi_min - 20 else { return }
        lastReport = Date()
        lastReportLoud = loud
        pending.append(Onset(at: Date(), rssi: rssi, motion: (motion * 1000).rounded() / 1000, tilt: tilt.rounded()))
        savePending()
        Task { await flush() }
    }

    static func angle(_ a: (Double, Double, Double), _ b: (Double, Double, Double)) -> Double? {
        let na = (a.0 * a.0 + a.1 * a.1 + a.2 * a.2).squareRoot(), nb = (b.0 * b.0 + b.1 * b.1 + b.2 * b.2).squareRoot()
        guard na > 0.3, nb > 0.3 else { return nil }
        let c = max(-1, min(1, (a.0 * b.0 + a.1 * b.1 + a.2 * b.2) / (na * nb)))
        return acos(c) * 180 / .pi
    }

    private func savePending() {
        UserDefaults.standard.set(try? JSONEncoder().encode(pending), forKey: "pill_tag_pending")
    }

    /// Sends the onsets waiting (oldest first; over 6 days old they're dropped: the server takes the last week).
    func flush() async {
        guard !sending, !pending.isEmpty else { return }
        sending = true
        defer { sending = false }
        pending.removeAll { Date().timeIntervalSince($0.at) > 6 * 86400 }
        while let o = pending.first {
            guard let d = await SharedFace.rpc("app_pill_tag_open", ["p_at": Uploader.iso(o.at), "p_rssi": o.rssi,
                                                                    "p_motion": o.motion, "p_tilt": o.tilt]) else { break }
            pending.removeFirst()
            let j = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any]
            let reason = j?["reason"] as? String ?? "sent"
            lastOnset = o.at.formatted(date: .omitted, time: .shortened) + " · \(o.rssi) dBm · " + reason
            if j?["logged"] as? Bool == true {
                WKInterfaceDevice.current().play(.success)   // logged: a tap on the wrist
            }
        }
        savePending()
    }

    /// The setting from the server (app open and every 30 min while watching).
    func refresh(force: Bool = false) async {
        if !force, let f = fetchedAt, Date().timeIntervalSince(f) < 1800 { return }
        guard let d = await SharedFace.rpc("app_pill_tag", [:]),
              let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let s = j["setting"] as? [String: Any] else { return }
        fetchedAt = Date()
        var c = Config()
        c.enabled = s["enabled"] as? Bool ?? false
        c.mac = (s["mac"] as? String)?.uppercased()
        c.dose = s["dose"] as? String ?? "Adderall"
        c.rssi_min = (s["rssi_min"] as? NSNumber)?.intValue ?? -62
        c.move_g = (s["move_g"] as? NSNumber)?.doubleValue ?? 0.06
        c.tilt_deg = (s["tilt_deg"] as? NSNumber)?.doubleValue ?? 25
        c.min_gap_s = (s["min_gap_s"] as? NSNumber)?.doubleValue ?? 120
        c.scan_every_s = max(10, (s["scan_every_s"] as? NSNumber)?.doubleValue ?? 20)
        config = c
        UserDefaults.standard.set(try? JSONEncoder().encode(c), forKey: "pill_tag_config")
        await flush()
    }
}
