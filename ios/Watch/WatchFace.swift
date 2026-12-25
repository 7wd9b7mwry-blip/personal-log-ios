import Foundation
import Security

// Shared by the watch app and its complications (the HabitWidgets extension, ios/WatchWidgets).

/// What the time screen shows under the clock (applewatch.face): today's calories and water against the targets,
/// the weather now, the room model's room, and the next chore or calendar event.
struct WatchFace: Codable {
    struct Next: Codable { let kind: String, title: String, at: Double }
    var kcal: Int?, kcalTarget: Int?, waterMl: Int?, waterTarget: Int?
    var tempF: Int?, weatherCode: Int?, weather: String?, isDay: Bool?
    var room: String?
    var next: Next?
    var at: Date?

    enum CodingKeys: String, CodingKey {
        case kcal, room, next, weather, at
        case kcalTarget = "kcal_target", waterMl = "water_ml", waterTarget = "water_target", tempF = "temp_f"
        case weatherCode = "weather_code", isDay = "is_day"
    }

    var weatherSymbol: String {
        let day = isDay ?? true
        switch weatherCode ?? -1 {
        case 0: return day ? "sun.max.fill" : "moon.stars.fill"
        case 1, 2: return day ? "cloud.sun.fill" : "cloud.moon.fill"
        case 3: return "cloud.fill"
        case 45, 48: return "cloud.fog.fill"
        case 51...57: return "cloud.drizzle.fill"
        case 61...67: return "cloud.rain.fill"
        case 71...77, 85, 86: return "cloud.snow.fill"
        case 80...82: return "cloud.heavyrain.fill"
        case 95...99: return "cloud.bolt.rain.fill"
        default: return "thermometer.medium"
        }
    }
}

/// What the watch app shares with its complications (the HabitWidgets extension): the last face and the database
/// login, in a shared Keychain access group (keychain-access-groups = <team>.<bundle id>.shared, first in both
/// targets' entitlements, so it is where items go by default and reads search it). A Keychain group needs nothing
/// registered in the developer portal, unlike an App Group (cloud signing couldn't create one: 2026-12-01). Items
/// carry their own service so they never mix with the watch's own login items (Uploader's Keychain).
enum SharedFace {
    private static let service = "pdb.shared"

    static func get(_ account: String) -> Data? {
        _ = moved
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account, kSecReturnData as String: true,
                                kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess else { return nil }
        return out as? Data
    }

    static func set(_ account: String, _ data: Data?) {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account]
        guard let data else { SecItemDelete(q as CFDictionary); return }
        // readable while the watch is locked (the complications refresh then), never restored to another device
        let attrs: [String: Any] = [kSecValueData as String: data,
                                    kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        if SecItemUpdate(q as CFDictionary, attrs as CFDictionary) == errSecItemNotFound {
            SecItemAdd(q.merging(attrs) { $1 } as CFDictionary, nil)
        }
    }

    /// Items saved before #2823 move to ...ThisDeviceOnly in place (the value is kept), once a run.
    private static let moved: Void = {
        for a in ["face", "login"] {
            let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecAttrAccount as String: a]
            SecItemUpdate(q as CFDictionary,
                          [kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly] as CFDictionary)
        }
    }()

    static func load() -> WatchFace? {
        get("face").flatMap { try? JSONDecoder().decode(WatchFace.self, from: $0) }
    }

    static func save(_ data: Data?) { set("face", data) }

    /// The database's URL, key and ingest token (the watch app copies them here when it gets them from the phone)
    static func saveLogin(url: String, key: String, token: String) {
        let d = try? JSONSerialization.data(withJSONObject: ["url": url, "key": key, "token": token])
        if d != get("login") { set("login", d) }
    }

    /// The face straight from the database (public.app_applewatch_face: read-only, unlike the watch app's poll), for
    /// a complication refreshing while the watch app isn't running; saved for the next read.
    static func fetch() async -> WatchFace? {
        guard let d = get("login"), let c = try? JSONSerialization.jsonObject(with: d) as? [String: String],
              var base = c["url"], let key = c["key"], let token = c["token"] else { return nil }
        while base.hasSuffix("/") { base.removeLast() }
        guard let url = URL(string: base + "/rest/v1/rpc/app_applewatch_face") else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 15
        req.setValue(key, forHTTPHeaderField: "apikey")
        req.setValue(token, forHTTPHeaderField: "x-ingest-token")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = Data("{}".utf8)
        guard let r = try? await URLSession.shared.data(for: req),
              ((r.1 as? HTTPURLResponse)?.statusCode ?? 0) / 100 == 2,
              var f = try? JSONDecoder().decode(WatchFace.self, from: r.0) else { return nil }
        f.at = Date()
        save(try? JSONEncoder().encode(f))
        return f
    }
}

// MARK: - Quick actions (Controls / App Intents, 2026-12-01): shared by the watch app and the HabitWidgets extension

extension SharedFace {
    /// The recipe the Log water control logs (the watch app's Settings > Water button; default the usual glass).
    static var waterRecipe: String {
        get { SharedFace.get("water_recipe").flatMap { String(data: $0, encoding: .utf8) } ?? "12oz Water" }
        set { SharedFace.set("water_recipe", Data(newValue.utf8)) }
    }

    /// One RPC with the shared login (as the watch app's Uploader.rpc), from either process.
    static func rpc(_ name: String, _ body: [String: Any]) async -> Data? {
        guard let d = get("login"), let c = try? JSONSerialization.jsonObject(with: d) as? [String: String],
              var base = c["url"], let key = c["key"], let token = c["token"],
              let payload = try? JSONSerialization.data(withJSONObject: body) else { return nil }
        while base.hasSuffix("/") { base.removeLast() }
        guard let url = URL(string: base + "/rest/v1/rpc/" + name) else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 20
        req.setValue(key, forHTTPHeaderField: "apikey")
        req.setValue(token, forHTTPHeaderField: "x-ingest-token")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = payload
        guard let r = try? await URLSession.shared.data(for: req),
              ((r.1 as? HTTPURLResponse)?.statusCode ?? 0) / 100 == 2 else { return nil }
        return r.0
    }

    /// A food log straight to public.app_applewatch_log (what the watch app's queue sends): true once stored.
    static func logFood(_ name: String, servings: Double, at: Date = Date()) async -> Bool {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let item: [String: Any] = ["id": UUID().uuidString, "name": name, "servings": servings, "at": f.string(from: at)]
        guard let d = await rpc("app_applewatch_log", ["p": ["records": [], "minutes": [], "foods": [item]]]) else { return false }
        if let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
           let bad = j["refused"] as? [[String: Any]], !bad.isEmpty { return false }
        return true
    }

    /// An action only the watch app can do (it needs its sensors / its last buzz): a control leaves it here and opens
    /// the app, which takes it (HomeView) within 2 min.
    static func queueAction(_ name: String) {
        set("action", try? JSONSerialization.data(withJSONObject: ["name": name, "at": Date().timeIntervalSince1970]))
    }

    static func takeAction() -> String? {
        guard let d = get("action") else { return nil }
        set("action", nil)
        guard let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any], let n = j["name"] as? String,
              let at = j["at"] as? Double, Date().timeIntervalSince1970 - at < 120 else { return nil }
        return n
    }
}

// MARK: - Medication (feature request 65, 2026-12-02): the "Log medication" Control logs a dose with no app launch

extension SharedFace {
    /// The dose the Log medication control logs (the watch app's Settings > Medication button; empty: the
    /// server's usual dose, setting pill_tag.dose). Any of events.dose_items (public.app_dose_day's items).
    static var medicationName: String {
        get { SharedFace.get("medication_name").flatMap { String(data: $0, encoding: .utf8) } ?? "" }
        set { SharedFace.set("medication_name", Data(newValue.utf8)) }
    }

    struct QueuedDose: Codable { let name: String; let at: Date }

    /// Doses not sent yet (no network): kept in the shared Keychain with the time they were taken, sent by the next
    /// control press or the watch app (on opening and every 5 min while it watches).
    static var queuedDoses: [QueuedDose] {
        get { SharedFace.get("dose_queue").flatMap { try? JSONDecoder().decode([QueuedDose].self, from: $0) } ?? [] }
        set { SharedFace.set("dose_queue", newValue.isEmpty ? nil : try? JSONEncoder().encode(newValue)) }
    }

    enum DoseSend { case sent, refused(String), offline }

    /// public.app_dose_log with the taken time: the same dose within its merge window isn't stored twice, so a retry of
    /// one that did arrive is harmless.
    static func sendDose(_ d: QueuedDose) async -> DoseSend {
        guard let lg = get("login"), let c = try? JSONSerialization.jsonObject(with: lg) as? [String: String],
              var base = c["url"], let key = c["key"], let token = c["token"] else { return .offline }
        while base.hasSuffix("/") { base.removeLast() }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        guard let url = URL(string: base + "/rest/v1/rpc/app_dose_log"),
              let body = try? JSONSerialization.data(withJSONObject: ["p_name": d.name, "p_at": f.string(from: d.at),
                                                                      "p_notes": "logged on the watch"])
        else { return .offline }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 15
        req.setValue(key, forHTTPHeaderField: "apikey")
        req.setValue(token, forHTTPHeaderField: "x-ingest-token")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = body
        guard let r = try? await URLSession.shared.data(for: req) else { return .offline }
        let code = (r.1 as? HTTPURLResponse)?.statusCode ?? 0
        if code / 100 == 2 { return .sent }
        if code == 400 {   // not a dose (renamed / removed): dropping it beats retrying forever
            let msg = (try? JSONSerialization.jsonObject(with: r.0) as? [String: Any])?["message"] as? String
            return .refused(msg ?? "refused")
        }
        return .offline   // 401 (token), 5xx, timeouts: keep it
    }

    /// Sends the queued doses, oldest first; stops at the first one that can't go now. The number still waiting and
    /// the server's message for the last dose it refused (review #525: e.g. no dose picked), dropped either way.
    @discardableResult
    static func flushDoses() async -> (waiting: Int, refused: String?) {
        var q = queuedDoses
        var refused: String?
        while let d = q.first {
            switch await sendDose(d) {
            case .sent: q.removeFirst()
            case .refused(let msg): q.removeFirst(); refused = msg
            case .offline: queuedDoses = q; return (q.count, refused)
            }
        }
        queuedDoses = []
        return (0, refused)
    }
}
