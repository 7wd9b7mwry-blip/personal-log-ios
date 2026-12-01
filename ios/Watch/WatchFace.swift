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
        // readable while the watch is locked (the complications refresh then)
        let attrs: [String: Any] = [kSecValueData as String: data,
                                    kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock]
        if SecItemUpdate(q as CFDictionary, attrs as CFDictionary) == errSecItemNotFound {
            SecItemAdd(q.merging(attrs) { $1 } as CFDictionary, nil)
        }
    }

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
