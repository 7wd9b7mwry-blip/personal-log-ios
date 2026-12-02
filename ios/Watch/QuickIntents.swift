import AppIntents
import WidgetKit

// The watch's quick actions as App Intents (2026-12-01), run by its Controls (Control Center / Smart Stack,
// WatchWidgets/Controls.swift, watchOS 26) and Shortcuts. In both the watch app and the HabitWidgets extension
// (project.yml), so they only use what both share (SharedFace). Log water writes the food log itself; a bowel
// movement and "Not a habit" need the watch app (its motion capture, its last buzz), so they open it with the action
// queued (HomeView takes it).

struct LogWaterIntent: AppIntent {
    static let title: LocalizedStringResource = "Log water"
    static let description = IntentDescription("Logs your usual glass of water (Habits > Settings > Water button).")

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let name = SharedFace.waterRecipe
        guard await SharedFace.logFood(name, servings: 1) else {
            return .result(dialog: "Couldn't log \(name): open the Habits app once to sign in.")
        }
        WidgetCenter.shared.reloadAllTimelines()
        return .result(dialog: "Logged \(name)")
    }
}

struct StartBowelMovementIntent: AppIntent {
    static let title: LocalizedStringResource = "Bowel movement"
    static let description = IntentDescription("Starts a bowel movement session in the Habits app (it ends when you walk).")
    static let openAppWhenRun = true

    func perform() async throws -> some IntentResult {
        SharedFace.queueAction("bm")
        return .result()
    }
}

struct NotAHabitIntent: AppIntent {
    static let title: LocalizedStringResource = "Not a habit"
    static let description = IntentDescription("Marks the last habit buzz (within a minute) as a false alarm.")
    static let openAppWhenRun = true

    func perform() async throws -> some IntentResult {
        SharedFace.queueAction("not_habit")
        return .result()
    }
}
