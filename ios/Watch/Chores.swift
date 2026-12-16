import Foundation
import WatchKit

/// Chore buzzes: the nudges routine.tick sends the phone (and the Pebble), polled once a minute while the habit watch
/// runs (public.app_applewatch_poll). A nudge rings the doorbell buzz and shows the chore on the home screen with Done
/// and Later (public.app_chore_action), until done or 10 minutes old (the next nudge brings it back).
@MainActor
final class ChoreAlerts: ObservableObject {
    static let shared = ChoreAlerts()

    struct Nudge: Identifiable {
        let id: Int, choreId: Int, level: Int, message: String, at: Date
    }

    @Published private(set) var current: Nudge?
    @Published var message: String?
    /// Logged on change (and with each session start), so Labs 'watch_one_buzz' (#131) only skips the phone push while
    /// the watch's own chore buzz is on
    @Published var buzz: Bool {
        didSet {
            UserDefaults.standard.set(buzz, forKey: "choreBuzz")
            if buzz != oldValue { Monitor.shared.log("chore_buzz", ["on": buzz]) }
        }
    }

    init() { buzz = UserDefaults.standard.object(forKey: "choreBuzz") as? Bool ?? true }

    var showing: Nudge? {
        guard let c = current, Date().timeIntervalSince(c.at) < 600 else { return nil }
        return c
    }

    func nudged(_ j: [String: Any]) {
        guard let id = j["id"] as? Int, let chore = j["chore_id"] as? Int else { return }
        let n = Nudge(id: id, choreId: chore, level: j["level"] as? Int ?? 1, message: j["message"] as? String ?? "Chore",
                      at: (j["at"] as? Double).map { Date(timeIntervalSince1970: $0) } ?? Date())
        current = n
        message = nil
        // during the breathing pacer's wave a level-1 nudge only shows (the doorbell would break the exercise); the
        // card stays and the next nudge buzzes
        let pacing = VibePlayer.shared.playingSource == "pacer" && n.level < 2
        if buzz && !pacing { VibePlayer.shared.chore(level: n.level) }
        var f: [String: Any] = ["nudge": n.id, "chore": n.choreId, "level": n.level]
        if pacing { f["silent"] = "pacer" }
        Monitor.shared.log("chore_nudge", f)
    }

    func act(_ action: String, minutes: Int? = nil) {
        guard let c = current else { return }
        Task {
            do {
                try await Uploader.shared.choreAction(c.choreId, action, minutes: minutes)
                current = nil
                message = action == "done" ? "Done" : "Later"
                WKInterfaceDevice.current().play(.success)
                Monitor.shared.log("chore_action", ["chore": c.choreId, "action": action])
            } catch {
                message = Uploader.shared.failed("app_chore_action", error)
                WKInterfaceDevice.current().play(.failure)
            }
        }
    }
}

/// Today's chores on the watch (public.app_chores: the plan's days, today first), each with Done / In 30 min /
/// Tomorrow (app_chore_action), like the iPhone's Chores tab.
struct WatchChore: Identifiable, Hashable {
    let choreId: Int, name: String, start: Date, minutes: Int, room: String?, late: Bool, day: String
    var id: String { "\(choreId)-\(start.timeIntervalSince1970)" }
}

@MainActor
final class ChoreList: ObservableObject {
    static let shared = ChoreList()
    @Published private(set) var items: [WatchChore] = []
    @Published private(set) var loading = false
    @Published var message: String?

    func refresh() async {
        loading = true
        defer { loading = false }
        do {
            let d = try await Uploader.shared.rpc("app_chores")
            guard let j = try JSONSerialization.jsonObject(with: d) as? [String: Any],
                  let plan = j["plan"] as? [String: Any], let days = plan["days"] as? [[String: Any]] else { return }
            let iso = ISO8601DateFormatter()
            var out: [WatchChore] = []
            for day in days.prefix(2) {
                let dayName = day["day"] as? String ?? ""
                for x in day["items"] as? [[String: Any]] ?? [] {
                    guard let id = (x["chore_id"] as? NSNumber)?.intValue, let name = x["name"] as? String,
                          let s = (x["start"] as? String).flatMap({ iso.date(from: $0) }) else { continue }
                    out.append(WatchChore(choreId: id, name: name, start: s, minutes: (x["minutes"] as? NSNumber)?.intValue ?? 0,
                                          room: x["room"] as? String, late: x["late"] as? Bool ?? false, day: dayName))
                }
            }
            items = out
            message = nil
        } catch {
            message = Uploader.shared.failed("app_chores", error)
        }
    }

    func act(_ c: WatchChore, _ action: String, minutes: Int? = nil) async {
        do {
            try await Uploader.shared.choreAction(c.choreId, action, minutes: minutes)
            WKInterfaceDevice.current().play(.success)
            Monitor.shared.log("chore_action", ["chore": c.choreId, "action": action])
            items.removeAll { $0.choreId == c.choreId }
            await refresh()
        } catch {
            message = Uploader.shared.failed("app_chore_action", error)
            WKInterfaceDevice.current().play(.failure)
        }
    }
}
