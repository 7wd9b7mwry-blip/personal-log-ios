import HealthKit
import SwiftUI
import WatchKit

final class AppDelegate: NSObject, WKApplicationDelegate {
    /// the "habit watch is off" reminders and their Start button (SessionKeeper)
    func applicationDidFinishLaunching() {
        MainActor.assumeIsolated { SessionKeeper.shared.setup() }
    }

    /// The iPhone app's "Start on watch" (HKHealthStore.startWatchApp) lands here, also with the app already running.
    func handle(_ workoutConfiguration: HKWorkoutConfiguration) {
        Task { @MainActor in await Monitor.shared.startFromPhone() }
    }

    /// Relaunched with a session still live (the app ended mid-session): take it back (Monitor.recovered), so it is
    /// never left for the system to save as a workout.
    func handleActiveWorkoutRecovery() {
        HKHealthStore().recoverActiveWorkoutSession { session, _ in
            guard let session else { return }
            Task { @MainActor in Monitor.shared.recovered(session) }
        }
    }
}

@main
struct HabitWatchApp: App {
    @WKApplicationDelegateAdaptor(AppDelegate.self) var delegate

    var body: some Scene {
        WindowGroup { NavigationStack { HomeView() } }
    }
}

/// Home: the time big (a wrist raise lands here while the habit watch runs: watchOS brings a workout app forward),
/// then a chore nudge, "Not a habit" after a buzz, and the rest a scroll down.
struct HomeView: View {
    @ObservedObject var mon = Monitor.shared
    @ObservedObject var up = Uploader.shared
    @ObservedObject var chores = ChoreAlerts.shared
    @ObservedObject var vibes = VibePlayer.shared
    @ObservedObject var pacer = PacerPrompt.shared
    @ObservedObject var beacons = Beacons.shared
    @Environment(\.scenePhase) private var phase
    @State private var symptomOpen = false   // the Symptom control opens the app here

    /// A habit buzz's own prompts are up (Not a habit for 60 s, the competing response for 2 min).
    private var recentBuzzPrompt: Bool {
        (mon.lastAlert.map { Date().timeIntervalSince($0.at) < 60 } ?? false)
            || (mon.crPrompt.map { Date().timeIntervalSince($0.at) < 120 } ?? false)
            || mon.labelPrompt != nil
    }

    var body: some View {
        ScrollViewReader { proxy in
            List {
                ClockRow().id("clock").listRowBackground(Color.clear)
                if !mon.running {   // off: Start right under the time, not four sections down
                    Button { Task { await mon.start() } } label: {
                        Label("Start habit watch", systemImage: "play.circle.fill")
                    }
                    .tint(.green)
                }
                if let n = chores.showing {
                    Section {
                        Text(n.message).font(.headline)
                        Button { chores.act("done") } label: { Label("Done", systemImage: "checkmark.circle") }
                            .handGestureShortcut(.primaryAction, isEnabled: mon.lastAlert == nil)
                        Button { chores.act("later", minutes: 30) } label: { Label("In 30 min", systemImage: "clock") }
                    }
                } else if let m = chores.message {
                    Text(m).font(.footnote)
                }
                if let q = mon.labelPrompt {   // Lab 'habit_label_prompts' (#1154): Yes / No on a sampled moment
                    Section {
                        Text(q.sample == "random" ? "Biting or picking just now?"
                             : "Hand at your \(q.region ?? "mouth") just now?")
                            .font(.headline)
                        Button { mon.answerLabel(true) } label: { Label("Yes", systemImage: "checkmark") }
                        Button { mon.answerLabel(false) } label: { Label("No", systemImage: "xmark") }
                    }
                }
                if let a = mon.lastAlert {
                    TimelineView(.periodic(from: .now, by: 5)) { ctx in
                        if ctx.date.timeIntervalSince(a.at) < 60 {
                            Button(role: .destructive) { mon.falseAlarm() } label: {
                                Label("Not a habit", systemImage: "hand.raised.slash")
                            }
                            .handGestureShortcut(.primaryAction)   // double tap marks it
                            Button { mon.confirmHabit() } label: {   // the right buzzes: precision labels
                                Label("It was", systemImage: "checkmark")
                            }
                        }
                    }
                }
                if let c = mon.crPrompt {   // habit buzz trial: the competing response (shown 2 min)
                    TimelineView(.periodic(from: .now, by: 5)) { ctx in
                        if ctx.date.timeIntervalSince(c.at) < 120 {
                            Section {
                                Text(c.text).font(.headline)
                                Button { mon.crDone() } label: { Label("Did it", systemImage: "checkmark.circle") }
                            }
                        }
                    }
                }
                // Labs 'breath_pacer_trial': tonight's breathing prompt, not stacked under a chore or a buzz's prompts
                // (it waits for them; PacerPrompt.check doesn't buzz over them either)
                if let o = pacer.showing, chores.showing == nil, !recentBuzzPrompt {
                    Section {
                        Text("Breathe with the taps, \(Int(o.minutes)) min").font(.headline)
                        Text("In as the taps build, out as they fade").font(.footnote)
                        Button { pacer.start() } label: { Label("Start", systemImage: "wind") }
                        Button { pacer.skip() } label: { Label("Not tonight", systemImage: "xmark.circle") }
                    }
                }
                if let p = vibes.playing {
                    Button { vibes.stop() } label: { Label("Stop \(p.label)", systemImage: "stop.circle") }
                }
                Section {
                    BMRow()
                    NavigationLink { SymptomView() } label: { Label("Symptom", systemImage: "heart.text.square") }
                    NavigationLink { ChoresListView() } label: { Label("Chores", systemImage: "checklist") }
                    NavigationLink { FoodView() } label: { Label("Food", systemImage: "fork.knife") }
                    NavigationLink { VibesView() } label: { Label("Vibes", systemImage: "water.waves") }
                }
                Section {
                    // pauses only the habit buzzes (2026-12-05: "I click stop for habits but I intend for Bluetooth
                    // etc to still work"); stopping all logging is at the bottom of Settings (StopLoggingRow)
                    if mon.running || mon.buzzesPaused { BuzzPauseRow() }
                    LabeledContent("Status", value: mon.status)
                    if let hr = mon.heartRate { LabeledContent("Heart rate", value: "\(hr)") }
                    if mon.running {
                        LabeledContent("Hand", value: mon.liveRegion == .none ? "—" : mon.liveRegion.label)
                        LabeledContent("Episodes", value: "\(mon.episodesToday)")
                        LabeledContent("Beacons", value: beacons.lastHeard.isEmpty ? beacons.state
                                       : beacons.lastHeard.sorted { $0.value > $1.value }.prefix(2)
                                           .map { "\($0.key): \($0.value)" }.joined(separator: ", "))
                    }
                }
                Section {
                    // the buzz / button settings and the upload state, one tap away (the home list was ten rows of
                    // settings under the status); a missing database login or an upload error shows here too
                    NavigationLink { WatchSettingsView() } label: { Label("Settings", systemImage: "gearshape") }
                    if !up.configured {
                        Text("Open the Log app on the iPhone once to send the database settings.").font(.footnote)
                    } else if let e = up.lastError ?? up.pollError.map({ "Server: " + $0 }) {
                        Text(e).font(.footnote).foregroundStyle(.red).lineLimit(3)
                    }
                }
            }
            // a Control's action that needs this app (Watch/QuickIntents.swift): taken on opening and, while open,
            // every 1.5 s (a Control run with the app already in front doesn't change the scene phase)
            .task(id: phase) {
                while phase == .active && !Task.isCancelled {
                    switch SharedFace.takeAction() {
                    case "bm"?: if BMSession.shared.active == nil { BMSession.shared.startManual() }
                    case "not_habit"?: mon.falseAlarm()
                    case "start"?: if !mon.running { await mon.start(via: "control") }
                    case "symptom"?: symptomOpen = true
                    default: break
                    }
                    try? await Task.sleep(for: .seconds(1.5))
                }
            }
            .navigationDestination(isPresented: $symptomOpen) { SymptomView() }
            .onChange(of: phase) { _, p in
                if p == .active {
                    proxy.scrollTo("clock", anchor: .top)
                    Uploader.shared.poll()
                    Uploader.shared.flush()   // what's waiting goes on every open too, not only while watching
                    Task { await SharedFace.flushDoses() }   // the Log medication control's offline doses
                    Task { await PillTag.shared.refresh(force: true) }   // the pill case tag (set in the phone app)
                    Uploader.shared.askPhone()   // no settings yet: ask the phone
                    BMSession.shared.poll()
                    // it stopped by itself (not by hand): any open starts it again. After a short wait, so a
                    // session watchOS hands back on relaunch (handleActiveWorkoutRecovery) is taken first.
                    // (not over another app's workout: starting ours would end it; Start does that by hand)
                    if !mon.running && SessionKeeper.shared.wanted && !mon.yieldingToWorkout {
                        Task {
                            try? await Task.sleep(for: .seconds(2))
                            if !mon.running && SessionKeeper.shared.wanted { await mon.start(via: "resume") }
                        }
                    }
                }
            }
        }
    }
}

/// The buzz and button settings, and the upload state (moved off the home list, 2026-12-03).
struct WatchSettingsView: View {
    @ObservedObject var mon = Monitor.shared
    @ObservedObject var up = Uploader.shared
    @ObservedObject var chores = ChoreAlerts.shared

    var body: some View {
        List {
            Section {
                Toggle("Habit buzz", isOn: $mon.vibrate)
                Picker("Buzz strength", selection: $mon.buzzStrength) {
                    ForEach(BuzzStrength.allCases) { Text($0.label).tag($0) }
                }
                Toggle("Smart vibes", isOn: $mon.smartVibesOn)
                Toggle("Chore buzz", isOn: $chores.buzz)
                if let w = up.budget["window"] as? String, up.budgetMaxPriority < 5 {
                    Text("Quiet now (\(["wind_down": "wind-down", "work": "at work"][w] ?? w)): only what matters more gets through; set in the phone app, Settings > Notifications.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            Section {
                WaterButtonPicker()
                MedicationButtonPicker()
                PillTagRow()
                NavigationLink("Calibrate") { CalibrateView() }
            }
            Section("Upload") {
                if !up.configured {
                    Text("Open the Log app on the iPhone once to send the database settings.").font(.footnote)
                } else {
                    LabeledContent("Waiting", value: "\(up.pending)")
                    if let s = up.lastSent { LabeledContent("Sent", value: s.formatted(date: .omitted, time: .shortened)) }
                    if let e = up.lastError { Text(e).font(.footnote).foregroundStyle(.red) }
                    if let p = up.lastPoll { LabeledContent("Server", value: p.formatted(date: .omitted, time: .shortened)) }
                    if let e = up.pollError { Text("Server: \(e)").font(.footnote).foregroundStyle(.red) }
                }
            }
            if mon.running {
                Section { StopLoggingRow() }
            }
        }
        .navigationTitle("Settings")
    }
}

/// The home screen's habit control: pause only the habit buzzes (1 h / 3 h / until 5 AM) or resume them. Heart rate,
/// motion, beacons / rooms, chores and BM capture keep logging, and episodes are still recorded (paused: true).
struct BuzzPauseRow: View {
    @ObservedObject var mon = Monitor.shared
    @State private var asking = false

    private var untilText: String {
        guard let u = mon.buzzPausedUntil else { return "" }
        let t = u.formatted(date: .omitted, time: .shortened)
        return Calendar.current.isDateInToday(u) ? t : "tmrw " + t
    }

    var body: some View {
        Button { asking = true } label: { rowLabel }
            .confirmationDialog(mon.buzzesPaused ? "Buzzes paused until \(untilText)" : "Pause habit buzzes?",
                                isPresented: $asking, titleVisibility: .visible) {
                choices
            } message: {
                Text("Heart rate, rooms, chores and BM keep logging; habits are still recorded, just no buzz.")
            }
    }

    @ViewBuilder private var rowLabel: some View {
        if mon.buzzesPaused {
            VStack(alignment: .leading, spacing: 1) {
                Label("Buzzes paused", systemImage: "bell.slash.fill").foregroundStyle(.orange)
                Text("until \(untilText) · tap to resume").font(.caption2).foregroundStyle(.secondary)
            }
        } else {
            Label("Pause habit buzzes", systemImage: "bell.slash")
        }
    }

    @ViewBuilder private var choices: some View {
        if mon.buzzesPaused {
            Button("Resume buzzes now") { mon.resumeBuzzes(via: "home") }
        }
        Button("1 hour") { pause(hours: 1, choice: "1h") }
        Button("3 hours") { pause(hours: 3, choice: "3h") }
        Button("Until 5 AM") {
            mon.pauseBuzzes(until: SessionKeeper.nextMorning(after: Date()), choice: "5am", via: "home")
        }
        Button("Cancel", role: .cancel) {}
    }

    private func pause(hours: Double, choice: String) {
        mon.pauseBuzzes(until: Date().addingTimeInterval(hours * 3600), choice: choice, via: "home")
    }
}

/// Settings, last row: stop ALL logging (the workout session ends: no heart rate, motion, beacons, habits or chore
/// buzzes). Asked first; only this records session_end why 'user' with confirmed, which the watch and the phone's
/// keeper leave off until 5 AM. A dialog answered more than 30 s after it opened (left up, then brushed) asks again.
struct StopLoggingRow: View {
    @ObservedObject var mon = Monitor.shared
    @State private var asking = false
    @State private var askedAt = Date.distantPast

    var body: some View {
        Button(role: .destructive) { ask() } label: { Label("Stop all logging", systemImage: "stop.circle") }
            .confirmationDialog("Stop all logging until 5 AM?", isPresented: $asking, titleVisibility: .visible) {
                Button("Stop until 5 AM", role: .destructive) { confirmStop() }
                Button("Only pause buzzes") {
                    mon.pauseBuzzes(until: SessionKeeper.nextMorning(after: Date()), choice: "5am", via: "settings")
                }
                Button("Keep logging", role: .cancel) {}
            } message: {
                Text("No heart rate, rooms / Bluetooth, habits or chore buzzes until then.")
            }
    }

    private func ask() {
        askedAt = Date()
        asking = true
    }

    private func confirmStop() {
        let waited = Date().timeIntervalSince(askedAt)
        guard waited < 30 else {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(600))
                ask()
            }
            return
        }
        mon.stop("user", detail: ["confirmed": true, "confirm_s": Int(waited.rounded()), "via": "settings"])
    }
}

/// The time, then the day and the weather, today's calories / water / battery, the room, and the next chore or
/// calendar event (applewatch.face, from the minute's poll; older than 2 h it isn't shown).
struct ClockRow: View {
    @ObservedObject var mon = Monitor.shared
    @ObservedObject var vibes = VibePlayer.shared
    @ObservedObject var up = Uploader.shared

    // one line each, nothing wraps (2026-11-30: the first layout ran off a Watch 10's screen): the clock, day +
    // weather, calories / water / battery in compact numbers, the next chore or event (its title truncates, the
    // time doesn't), and the room ahead of the habit status
    var body: some View {
        TimelineView(.everyMinute) { ctx in
            VStack(alignment: .leading, spacing: 1) {
                Text(ctx.date, format: .dateTime.hour().minute())
                    .font(.system(size: 52, weight: .semibold, design: .rounded))
                    .minimumScaleFactor(0.5)
                    .lineLimit(1)
                let f = face(ctx.date)
                HStack(spacing: 4) {
                    Text(ctx.date, format: .dateTime.weekday(.abbreviated).month(.abbreviated).day())
                        .foregroundStyle(.secondary)
                    if let f, let t = f.tempF {
                        Label("\(t)°" + (f.weather.map { " " + $0 } ?? ""), systemImage: f.weatherSymbol)
                            .symbolRenderingMode(.multicolor)
                    }
                }
                .font(.caption).lineLimit(1).minimumScaleFactor(0.6)
                // 2026-12-01: "2.7k/3.…" cut off on a 46 mm Watch 10: calories as what's left, every label at its full
                // width, the battery dropped from this line only when the rest doesn't fit
                ViewThatFits(in: .horizontal) {
                    statsRow(f, withBattery: true)
                    statsRow(f, withBattery: false)
                }
                .font(.caption2).lineLimit(1).labelStyle(TightLabel())
                if let n = f?.next {
                    HStack(alignment: .firstTextBaseline, spacing: 2) {
                        Image(systemName: n.kind == "event" ? "calendar" : "checklist")
                        Text(n.title).lineLimit(2).truncationMode(.tail).minimumScaleFactor(0.85)
                        Text("· " + when(Date(timeIntervalSince1970: n.at), now: ctx.date)).fixedSize()
                    }
                    .font(.caption2)
                }
                Text(statusLine(room: f?.room)).font(.caption2).lineLimit(1).minimumScaleFactor(0.7)
                    .foregroundStyle(mon.running ? (mon.buzzesPaused ? Color.orange : Color.green) : Color.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder private func statsRow(_ f: WatchFace?, withBattery: Bool) -> some View {
        HStack(spacing: 6) {
            if let f, let k = f.kcal {
                Label(f.kcalTarget.map { $0 - k >= 0 ? kilo($0 - k) + " left" : kilo(k - $0) + " over" } ?? kilo(k),
                      systemImage: "flame.fill")
                    .foregroundStyle(.orange).fixedSize()
            }
            if let f, let w = f.waterMl {
                Label(liters(w) + (f.waterTarget.map { "/" + liters($0) } ?? "") + "L", systemImage: "drop.fill")
                    .foregroundStyle(.cyan).fixedSize()
            }
            if withBattery { battery.fixedSize() }
        }
    }

    private func face(_ now: Date) -> WatchFace? {
        guard let f = up.face, let at = f.at, now.timeIntervalSince(at) < 7200 else { return nil }
        return f
    }

    private func liters(_ ml: Int) -> String { String(format: "%.1f", Double(ml) / 1000) }
    private func kilo(_ n: Int) -> String { n >= 1000 ? String(format: "%.1fk", Double(n) / 1000) : "\(n)" }

    private func when(_ d: Date, now: Date) -> String {
        let m = Int(d.timeIntervalSince(now) / 60)
        if m <= 0 { return "now" }
        if m < 60 { return "\(m)m" }
        let t = d.formatted(date: .omitted, time: .shortened)
        return Calendar.current.isDate(d, inSameDayAs: now) ? t : "tmrw " + t
    }

    @ViewBuilder private var battery: some View {
        let dev = WKInterfaceDevice.current()
        let l = dev.batteryLevel
        if l >= 0 {
            let pct = Int((l * 100).rounded())
            let charging = dev.batteryState == .charging || dev.batteryState == .full
            Label("\(pct)%", systemImage: charging ? "battery.100.bolt"
                  : pct > 87 ? "battery.100" : pct > 62 ? "battery.75" : pct > 37 ? "battery.50" : pct > 12 ? "battery.25" : "battery.0")
                .foregroundStyle(pct <= 20 && !charging ? Color.red : Color.primary)
        }
    }

    private func statusLine(room: String?) -> String {
        var parts = room.map { [$0] } ?? []
        if mon.running, mon.buzzesPaused, let u = mon.buzzPausedUntil {
            parts.append("Buzzes paused till " + u.formatted(date: .omitted, time: .shortened))
        } else {
            parts.append(mon.running ? "Watching" : "Habit watch off")
        }
        if let hr = mon.heartRate, mon.running { parts.append("\(hr) bpm") }
        if mon.running, !mon.buzzesPaused, let q = mon.quietReason { parts.append("quiet: " + q) }
        if let p = vibes.playing { parts.append(p.label) }
        return parts.joined(separator: " · ")
    }
}

/// Icon and text close together (the default spacing is wide for a row of three on the watch).
struct TightLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 2) { configuration.icon; configuration.title }
    }
}

/// The wave programs by hand (the Pebble's Vibes app), for a few minutes.
struct VibesView: View {
    @ObservedObject var vibes = VibePlayer.shared
    @State private var minutes = 3

    var body: some View {
        List {
            if let p = vibes.playing {
                Button { vibes.stop() } label: { Label("Stop \(p.label)", systemImage: "stop.circle") }
            }
            Picker("Minutes", selection: $minutes) {
                ForEach([1, 3, 5, 10, 15, 30], id: \.self) { Text("\($0) min").tag($0) }
            }
            ForEach(WaveProgram.allCases) { p in
                Button { vibes.play(p, minutes: Double(minutes), source: "app") } label: {
                    VStack(alignment: .leading) {
                        Text(p.label)
                        Text(p.detail).font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
            Button("Chore buzz") { VibePlayer.shared.chore(level: 1) }
        }
        .navigationTitle("Vibes")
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

/// Settings: which recipe the Log water Control logs (SharedFace.waterRecipe): the foods with "water" in their name.
struct WaterButtonPicker: View {
    @ObservedObject var up = Uploader.shared
    @State private var choice = SharedFace.waterRecipe

    var body: some View {
        let options = Array(Set(up.foods.map(\.name).filter { $0.localizedCaseInsensitiveContains("water") } + [choice])).sorted()
        Picker("Water button", selection: $choice) {
            ForEach(options, id: \.self) { Text($0).tag($0) }
        }
        .onChange(of: choice) { _, v in SharedFace.waterRecipe = v }
    }
}

/// Settings: which dose the Log medication Control logs (SharedFace.medicationName): the dose items of
/// public.app_dose_day (Morning / Night Supplements, the Medication buttons, the bottles).
struct MedicationButtonPicker: View {
    @State private var choice = SharedFace.medicationName
    @State private var names: [String] = []

    var body: some View {
        let options = names.contains(choice) ? names : names + [choice]
        Picker("Medication button", selection: $choice) {
            ForEach(options, id: \.self) { Text($0.isEmpty ? "Usual dose" : $0).tag($0) }
        }
        .onChange(of: choice) { _, v in SharedFace.medicationName = v }
        .task {
            guard let d = await SharedFace.rpc("app_dose_day", [:]),
                  let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                  let items = j["items"] as? [[String: Any]] else { return }
            names = items.compactMap { $0["name"] as? String }
        }
    }
}

/// Settings: the pill case tag (set in the phone app: Doses > Quick log > Pill case tag), what the scans hear of it.
struct PillTagRow: View {
    @ObservedObject var tag = PillTag.shared

    var body: some View {
        if tag.activeMac != nil {
            VStack(alignment: .leading, spacing: 2) {
                Text("Pill case tag")
                Group {
                    if let h = tag.lastHeard {
                        Text("Heard \(h.formatted(date: .omitted, time: .shortened))"
                             + (tag.lastRssi.map { " · \($0) dBm" } ?? "") + (tag.battery.map { " · \($0)%" } ?? ""))
                    } else {
                        Text("Not heard yet (it's heard while the habit watch runs)")
                    }
                    if let o = tag.lastOnset { Text("Last opened: " + o) }
                    if !tag.pending.isEmpty { Text("Waiting to send: \(tag.pending.count)") }
                }
                .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }
}
