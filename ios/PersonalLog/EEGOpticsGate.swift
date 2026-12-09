import SwiftUI

/// The headband's red light (optics preset) is on only for short structured tasks: before a brain check, behavior
/// task / game or Fun lab game the app asks the PC's receiver for it (app_eeg_optics_request) and waits here while it
/// switches and warms up (~60 s of rest: the blood-flow signal needs a resting baseline). The receiver publishes the
/// gate (eeg.live.optics, read through app_eeg_optics_status): switching / pending / warming wait; ready, no_optics
/// (battery under the floor: the task runs on EEG only), off and no_headband go at once. If the band is already warm
/// or isn't streaming, nothing shows (Gatekeeper / Freeze rounds start at once). "Start without it" skips the wait
/// (shown within 3 s even while the PC hasn't answered); after MAX_S it goes on anyway. Each task's blood flow (forehead
/// activation vs this warm-up, optics heart rate) shows in its Results and trends (analysis/task_blood.py).
/// RPCs: app_eeg_optics_request, app_eeg_optics_status.
struct OpticsGate<Content: View>: View {
    let what: String
    let cancel: () -> Void
    @ViewBuilder let content: () -> Content
    @EnvironmentObject var store: Store
    @State private var ready = false
    @State private var shown = false     // the wait screen only once the receiver says it has to wait
    @State private var status: [String: Any] = [:]
    @State private var readyAt: Date?
    private static var maxS: Double { 150 }

    var body: some View {
        Group {
            if ready {
                content()
            } else {
                ZStack {
                    Theme.page.ignoresSafeArea()
                    if shown { waitScreen } else { ProgressView() }
                }
                .task { await run() }
            }
        }
    }

    private var waitScreen: some View {
        VStack(spacing: 18) {
            HStack {
                Button("Cancel") { cancel() }.font(.system(size: 16, weight: .semibold))
                Spacer()
            }
            .padding(.horizontal, 20)
            Spacer()
            Image(systemName: "light.max").font(.system(size: 40)).foregroundStyle(.red.opacity(0.8))
            Text(OpticsGate.title(status["state"] as? String ?? ""))
                .font(.system(size: 26, weight: .bold)).foregroundStyle(Theme.text)
                .multilineTextAlignment(.center)
            Text("Sit still and relax with your eyes open: the blood-flow signal needs a minute of rest before the task.")
                .font(.system(size: 16)).foregroundStyle(Theme.muted)
                .multilineTextAlignment(.center).padding(.horizontal, 30)
            if let readyAt {
                TimelineView(.periodic(from: .now, by: 1)) { ctx in
                    let left = max(0, Int(readyAt.timeIntervalSince(ctx.date).rounded()))
                    Text(left > 0 ? "Ready in \(left) s" : "Ready in a moment")
                        .font(.system(size: 17, weight: .semibold)).monospacedDigit().foregroundStyle(Theme.text)
                }
            }
            Spacer()
            Button("Start without it") { ready = true }
                .font(.system(size: 16, weight: .semibold)).foregroundStyle(Theme.accent)
                .padding(.bottom, 30)
        }
    }

    static func title(_ state: String) -> String {
        switch state {
        case "switching": return "Turning the red light on…"
        case "pending": return "Asking the PC…"
        default: return "Red light warming up"
        }
    }

    private func apply(_ o: [String: Any]) -> Bool {
        status = o
        if o["error"] != nil { return true }          // an older database / no connection: don't block the task
        if o["ready"] as? Bool == true { return true }
        if let w = EEGView.num(o["wait_s"]) { readyAt = Date().addingTimeInterval(w) }
        if (o["state"] as? String) != "pending" { shown = true }   // pending: the PC answers in ~2 s, often "go"
        return false
    }

    private func run() async {
        let begun = Date()
        if apply(await Play.call(store.creds, "app_eeg_optics_request", ["p_what": what])) { ready = true; return }
        while !Task.isCancelled && !ready && Date().timeIntervalSince(begun) < OpticsGate.maxS {
            try? await Task.sleep(for: .seconds(1))
            if apply(await Play.call(store.creds, "app_eeg_optics_status")) { ready = true; return }
            if !shown && Date().timeIntervalSince(begun) > 3 { shown = true }   // the PC slow to answer: the skip button shows
        }
        ready = true
    }
}
