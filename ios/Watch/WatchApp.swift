import HealthKit
import SwiftUI
import WatchKit

final class AppDelegate: NSObject, WKApplicationDelegate {
    /// The iPhone app's "Start on watch" (HKHealthStore.startWatchApp) lands here.
    func handle(_ workoutConfiguration: HKWorkoutConfiguration) {
        Task { @MainActor in await Monitor.shared.start() }
    }
}

@main
struct HabitWatchApp: App {
    @WKApplicationDelegateAdaptor(AppDelegate.self) var delegate

    var body: some Scene {
        WindowGroup { NavigationStack { HomeView() } }
    }
}

struct HomeView: View {
    @ObservedObject var mon = Monitor.shared
    @ObservedObject var up = Uploader.shared

    var body: some View {
        List {
            if let a = mon.lastAlert {
                TimelineView(.periodic(from: .now, by: 5)) { ctx in
                    if ctx.date.timeIntervalSince(a.at) < 60 {
                        Button(role: .destructive) { mon.falseAlarm() } label: {
                            Label("Not a habit", systemImage: "hand.raised.slash")
                        }
                        .handGestureShortcut(.primaryAction)   // double tap marks it
                    }
                }
            }
            Section {
                Button {
                    if mon.running { mon.stop() } else { Task { await mon.start() } }
                } label: {
                    Label(mon.running ? "Stop" : "Start habit watch",
                          systemImage: mon.running ? "stop.circle" : "play.circle")
                }
                LabeledContent("Status", value: mon.status)
                if let hr = mon.heartRate { LabeledContent("Heart rate", value: "\(hr)") }
                if mon.running {
                    LabeledContent("Hand", value: mon.liveRegion == .none ? "—" : mon.liveRegion.label)
                    LabeledContent("Episodes", value: "\(mon.episodesToday)")
                }
            }
            Section {
                Toggle("Vibrate", isOn: $mon.vibrate)
                NavigationLink("Calibrate") { CalibrateView() }
            }
            Section("Upload") {
                if !up.configured {
                    Text("Open the Log app on the iPhone once to send the database settings.").font(.footnote)
                } else {
                    LabeledContent("Waiting", value: "\(up.pending)")
                    if let s = up.lastSent { LabeledContent("Sent", value: s.formatted(date: .omitted, time: .shortened)) }
                    if let e = up.lastError { Text(e).font(.footnote).foregroundStyle(.red) }
                }
            }
        }
        .navigationTitle("Habits")
    }
}

/// Hold the hand where the habit happens: after a 3 s countdown the forearm's direction over the next 3 s becomes the
/// region (a ~20 deg cone). The first calibrated region replaces the Pebble's defaults.
struct CalibrateView: View {
    @ObservedObject var mon = Monitor.shared
    @State private var busy: HabitRegion?
    @State private var countdown = 0

    var body: some View {
        List {
            ForEach(HabitRegion.allCases.filter { $0 != .none }, id: \.self) { r in
                Button {
                    run(r)
                } label: {
                    HStack {
                        Text(r.label)
                        Spacer()
                        if busy == r { Text(countdown > 0 ? "\(countdown)" : "hold").monospacedDigit() }
                        else if mon.calibratedAny && mon.regions[r.rawValue].enabled { Image(systemName: "checkmark") }
                    }
                }
                .disabled(busy != nil)
            }
            Section {
                Text(mon.calibratedAny ? "Calibrated on this watch." : "Using the Pebble's settings until you calibrate.")
                    .font(.footnote)
                Button("Reset", role: .destructive) { mon.resetCalibration() }.disabled(busy != nil)
            }
        }
        .navigationTitle("Calibrate")
        .onAppear { mon.ensureMotionForCalibration() }
        .onDisappear { mon.stopCalibrationMotion() }
    }

    private func run(_ r: HabitRegion) {
        busy = r
        Task { @MainActor in
            for i in stride(from: 3, through: 1, by: -1) {
                countdown = i
                WKInterfaceDevice.current().play(.click)
                try? await Task.sleep(for: .seconds(1))
            }
            countdown = 0
            WKInterfaceDevice.current().play(.start)
            try? await Task.sleep(for: .seconds(3))
            mon.calibrate(r)
            WKInterfaceDevice.current().play(.success)
            busy = nil
        }
    }
}
