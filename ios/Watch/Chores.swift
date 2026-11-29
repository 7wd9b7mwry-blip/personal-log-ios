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
    @Published var buzz: Bool { didSet { UserDefaults.standard.set(buzz, forKey: "choreBuzz") } }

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
        if buzz { VibePlayer.shared.chore(level: n.level) }
        Monitor.shared.log("chore_nudge", ["nudge": n.id, "chore": n.choreId, "level": n.level])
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
                message = error.localizedDescription
                WKInterfaceDevice.current().play(.failure)
            }
        }
    }
}
