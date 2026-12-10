import AppIntents
import WidgetKit
#if canImport(WatchKit)
import WatchKit
#endif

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

/// Start the habit watch (2026-12-02): a workout session can only start from the app in front, so this opens it with
/// the start queued (HomeView takes it).
struct StartHabitWatchIntent: AppIntent {
    static let title: LocalizedStringResource = "Start habit watch"
    static let description = IntentDescription("Starts the habit watch (hand-to-face habit detection) in the Habits app.")
    static let openAppWhenRun = true

    func perform() async throws -> some IntentResult {
        SharedFace.queueAction("start")
        return .result()
    }
}

/// Symptom (feature request 139): opens the watch app on its symptom buttons (Palpitations / Chest / Twitch / Other),
/// which log with the heart rate and motion of the last 5 min and prompt an ECG (Watch/Symptoms.swift).
struct LogSymptomIntent: AppIntent {
    static let title: LocalizedStringResource = "Log a symptom"
    static let description = IntentDescription("Opens the symptom buttons: palpitations, chest, twitch or other, logged with your heart rate.")
    static let openAppWhenRun = true

    func perform() async throws -> some IntentResult {
        SharedFace.queueAction("symptom")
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

/// Log medication (feature request 65): the chosen dose (Settings > Medication button; empty: the server's usual dose) through
/// public.app_dose_log, with no app launch: a success tap and "Logged" when it arrived, a double tap and "Saved" when
/// there's no network (queued with its time, sent by the next press or when the watch app runs).
struct LogMedicationIntent: AppIntent {
    static let title: LocalizedStringResource = "Log medication"
    static let description = IntentDescription("Logs your medication dose now (Habits > Settings > Medication button).")

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let name = SharedFace.medicationName
        SharedFace.queuedDoses = SharedFace.queuedDoses + [SharedFace.QueuedDose(name: name, at: Date())]
        let (waiting, refused) = await SharedFace.flushDoses()
        #if canImport(WatchKit)
        WKInterfaceDevice.current().play(refused != nil ? .failure : waiting == 0 ? .success : .retry)
        #endif
        let what = name.isEmpty ? "your dose" : name
        if let refused { return .result(dialog: "Not logged: \(refused)") }
        if waiting == 0 { return .result(dialog: "Logged \(what)") }
        return .result(dialog: "Saved \(what): sends when online")
    }
}
