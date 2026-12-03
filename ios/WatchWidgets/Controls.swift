import AppIntents
import SwiftUI
import WidgetKit

// Controls (watchOS 26: Control Center, the Smart Stack, the Action button): one tap each, running the intents in
// Watch/QuickIntents.swift. Listed in HabitWidgets' bundle only on watchOS 26 or later.

@available(watchOS 26.0, *)
struct WaterControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.personaldb.log.control.water") {
            ControlWidgetButton(action: LogWaterIntent()) {
                Label("Water", systemImage: "drop.fill")
            }
        }
        .displayName("Log water")
        .description("Logs your usual glass of water.")
    }
}

@available(watchOS 26.0, *)
struct BowelMovementControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.personaldb.log.control.bm") {
            ControlWidgetButton(action: StartBowelMovementIntent()) {
                Label("Bowel movement", systemImage: "toilet")
            }
        }
        .displayName("Bowel movement")
        .description("Starts a bowel movement session in the Habits app.")
    }
}

@available(watchOS 26.0, *)
struct StartHabitWatchControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.personaldb.log.control.habitwatch") {
            ControlWidgetButton(action: StartHabitWatchIntent()) {
                Label("Habit watch", systemImage: "hand.raised.fingers.spread")
            }
        }
        .displayName("Start habit watch")
        .description("Starts nail biting / skin picking detection when it has stopped.")
    }
}

@available(watchOS 26.0, *)
struct NotAHabitControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.personaldb.log.control.nothabit") {
            ControlWidgetButton(action: NotAHabitIntent()) {
                Label("Not a habit", systemImage: "hand.raised.slash")
            }
        }
        .displayName("Not a habit")
        .description("Marks the last habit buzz as a false alarm.")
    }
}

@available(watchOS 26.0, *)
struct MedicationControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.personaldb.log.control.medication") {
            ControlWidgetButton(action: LogMedicationIntent()) {
                Label("Medication", systemImage: "pills.fill")
            }
        }
        .displayName("Log medication")
        .description("Logs your medication dose now, without opening the app.")
    }
}

@available(watchOS 26.0, *)
struct SymptomControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.personaldb.log.control.symptom") {
            ControlWidgetButton(action: LogSymptomIntent()) {
                Label("Symptom", systemImage: "heart.text.square")
            }
        }
        .displayName("Log a symptom")
        .description("Palpitations, chest, twitch or other: logged with your heart rate, then an ECG prompt.")
    }
}
