import Foundation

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

/// The watch app's last face, shared with the complications through the App Group (its id in Info.plist,
/// PDBAppGroup = group.<bundle id>): the app writes it after each poll, the widgets only read it.
enum SharedFace {
    static let group = Bundle.main.object(forInfoDictionaryKey: "PDBAppGroup") as? String
    static var defaults: UserDefaults? { group.flatMap { UserDefaults(suiteName: $0) } }

    static func load() -> WatchFace? {
        defaults?.data(forKey: "face").flatMap { try? JSONDecoder().decode(WatchFace.self, from: $0) }
    }

    static func save(_ data: Data?) { defaults?.set(data, forKey: "face") }
}
