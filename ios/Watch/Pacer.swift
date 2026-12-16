import Foundation
import WatchKit

/// Labs 'breath_pacer_trial' (feature request #97, research Labs round 3): on nights the database drew 'pace'
/// (applewatch.pacer_state via the poll's labs pacer_*), a prompt from the wind-down until an hour after bed:
/// "Breathe with the taps, 5 min". Start plays the Coherent breathing wave (5.5 s in, 5.5 s out) for 5 min; "Not
/// tonight" dismisses it. One reminder if unanswered. 'none' nights show nothing. Every step is logged
/// (pacer_prompt / pacer_reminder / pacer_start / pacer_skip, and the wave's play / play_end with source "pacer"), so
/// the daily run (analysis/trials.py) can tell how often the pacer was used on the drawn nights.
@MainActor
final class PacerPrompt: ObservableObject {
    static let shared = PacerPrompt()

    struct Offer: Equatable {
        let night: String
        let minutes: Double
        let program: WaveProgram
    }

    @Published private(set) var showing: Offer?
    private let defaults = UserDefaults.standard
    private var shownAt: Date?
    private var reminded = false

    /// After every poll: show tonight's prompt once (a notification tap), remind once, hide when the window ends.
    func check() {
        let l = Uploader.shared.labs
        guard l["pacer_arm"] == "pace", let night = l["pacer_night"], !night.isEmpty,
              let until = Double(l["pacer_until"] ?? ""), Date().timeIntervalSince1970 < until,
              defaults.string(forKey: "pacerAnswered") != night else {
            if showing != nil { showing = nil }
            return
        }
        // not on top of another prompt: a habit buzz in the last minute (its Not a habit / competing response), a chore
        // card, or a wave playing. The next poll (a minute later) tries again.
        let mon = Monitor.shared
        let busy = (mon.lastAlert.map { Date().timeIntervalSince($0.at) < 60 } ?? false)
            || (mon.crPrompt.map { Date().timeIntervalSince($0.at) < 120 } ?? false) || mon.labelPrompt != nil
            || ChoreAlerts.shared.showing != nil || VibePlayer.shared.playing != nil
        if showing?.night != night {
            if busy { return }
            showing = Offer(night: night, minutes: Double(l["pacer_min"] ?? "") ?? 5,
                            program: WaveProgram(rawValue: l["pacer_program"] ?? "") ?? .coherent)
            shownAt = Date()
            reminded = false
            Monitor.shared.log("pacer_prompt", ["night": night])
            WKInterfaceDevice.current().play(.notification)
        } else if !reminded, !busy, let s = shownAt,
                  Date().timeIntervalSince(s) > (Double(l["pacer_reminder_min"] ?? "") ?? 20) * 60 {
            reminded = true
            Monitor.shared.log("pacer_reminder", ["night": night])
            WKInterfaceDevice.current().play(.notification)
        }
    }

    func start() {
        guard let s = showing else { return }
        defaults.set(s.night, forKey: "pacerAnswered")
        Monitor.shared.log("pacer_start", ["night": s.night])
        VibePlayer.shared.play(s.program, minutes: s.minutes, source: "pacer")
        showing = nil
        Uploader.shared.flush()
    }

    func skip() {
        guard let s = showing else { return }
        defaults.set(s.night, forKey: "pacerAnswered")
        Monitor.shared.log("pacer_skip", ["night": s.night])
        showing = nil
        Uploader.shared.flush()
    }
}
