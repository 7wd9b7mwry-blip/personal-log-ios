import SwiftUI

/// The button groups of the server's `app` setting as a menu (tap one for its buttons), Food first (the recipes
/// screen), with the sessions running now
/// on top so they can be stopped in one tap. A session button shows how long it has been running; the others when
/// they were last logged.
/// Log's Food screen, as a value of Log's navigation.
struct FoodPage: Hashable {}
/// Log's ECG recordings (ECGView.swift), as a value of Log's navigation.
struct ECGListPage: Hashable {}
struct EEGPage: Hashable {}

struct LogView: View {
    @EnvironmentObject var store: Store
    @State private var amountFor: ButtonSpec?
    @State private var askAI = false
    @State private var stoolPending: [Date] = []     // bowel movements without a stool type (StoolForm.swift)
    @State private var stoolPrompt: StoolPrompt?
    @AppStorage("stoolSkipped") private var stoolSkipped = ""

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                TimeBar()
                StatusLine()
                List {
                    // sessions running now stay first, so they stop in one tap (walkthrough 2026-12-03)
                    let running = store.config.groups.flatMap(\.buttons).filter { store.running[$0.name] != nil }
                    if !running.isEmpty {
                        Section("Running") {
                            ButtonGrid(buttons: running, amountFor: $amountFor, stoolFor: $stoolPrompt)
                                .listRowInsets(EdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8))
                        }
                    }
                    // last night: hours vs the target and what the smart wake did, from the wake-up until noon or
                    // until opened (LastNight.swift, public.app_last_night); always on the Sleep screen
                    LastNightSection()
                    // heart flags without a symptom tap: night HR jump, HR high at rest, Apple notifications, ECG
                    // findings; nothing shows when there's nothing (HeartFlags.swift, public.app_heart_flags)
                    HeartFlagsSection()
                    // a bowel movement that ended on the watch / the bathroom button without a stool type (#182)
                    StoolPendingRows(pending: stoolPending, prompt: $stoolPrompt)
                    // Today (#145): one line each for sleep, food, doses, workouts, training, what's logged, each
                    // opening its screen (LogToday.swift, public.app_log_today). It replaced the stacked Tonight's
                    // sleep (now on the Sleep screen, SleepView.swift), Today's doses (Doses) and Training sections,
                    // and the Food / Workouts links that sat with the buttons.
                    LogTodaySection()
                    Section {
                        // weekly urine test strip: photo, the PC's reading, corrections (UrineView.swift)
                        NavigationLink(value: UrinePage()) {
                            Label("Urine strip", systemImage: "testtube.2")
                        }
                        // Body Scan / Apple Watch recordings: strip, beat analysis, symptoms near them
                        NavigationLink(value: ECGListPage()) {
                            Label("ECG", systemImage: "waveform.path.ecg")
                        }
                        // Muse headband: live signal, contact, brain waves, sessions (EEGView.swift), day or night
                        NavigationLink(value: EEGPage()) {
                            Label("EEG", systemImage: "brain.head.profile")
                        }
                        ForEach(store.config.groups) { g in
                            NavigationLink(value: g) {
                                LabeledContent {
                                    Text(summary(g))
                                } label: {
                                    Label(g.title, systemImage: Self.icon(g.title))
                                }
                            }
                        }
                    }
                }
                .overlay {
                    if store.config.groups.isEmpty {
                        ContentUnavailableView("No buttons yet", systemImage: "square.grid.2x2",
                                               description: Text("Pull to refresh once connected."))
                    }
                }
                .refreshable { await store.refresh(); await store.flush(); stoolPending = await Bristol.pending(store) }
                .task { stoolPending = await Bristol.pending(store) }
            }
            .navigationTitle("Log")
            .navigationBarTitleDisplayMode(.inline)
            // Food by value, its destination here at the stack's root: pushed by a plain link from inside the list, it
            // was rebuilt whenever the list refreshed and its categories sent you back to it
            .navigationDestination(for: FoodPage.self) { _ in FoodView(embedded: true) }
            .navigationDestination(for: DoseDayPage.self) { _ in DoseDayView() }
            .navigationDestination(for: UrinePage.self) { _ in UrineView() }
            .navigationDestination(for: WorkoutsPage.self) { _ in WorkoutsView() }
            .navigationDestination(for: ECGListPage.self) { _ in ECGListView() }
            .navigationDestination(for: EEGPage.self) { _ in EEGView() }
            // soreness to expect, lighter next sessions (TrainingSection.swift), from the Today block
            .navigationDestination(for: TrainingPage.self) { _ in
                List { TrainingSection() }
                    .navigationTitle("Training")
                    .navigationBarTitleDisplayMode(.inline)
            }
            // the Sleep screen (#118) and the report pages its rows open (SleepView.swift)
            .navigationDestination(for: Route.self) { route in LogRouteView(route: route) }
            .navigationDestination(for: ButtonGroup.self) { g in
                VStack(spacing: 0) {
                    TimeBar()
                    StatusLine()
                    ScrollView {
                        ButtonGrid(buttons: g.buttons, amountFor: $amountFor, stoolFor: $stoolPrompt).padding()
                        // symptoms with what was going on (watch HR, dose, last lift, ECG): SymptomsView.swift
                        if g.title == "Symptoms" { SymptomHistory().padding(.horizontal) }
                    }
                    .refreshable { await store.refresh(); await store.flush() }
                }
                .navigationTitle(g.title)
                .navigationBarTitleDisplayMode(.inline)
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { askAI = true } label: { Image(systemName: "sparkles") }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink { RecentView() } label: { Label("History", systemImage: "clock.arrow.circlepath").labelStyle(.titleAndIcon) }
                }
            }
        }
        .sheet(item: $amountFor) { b in AmountSheet(button: b) }
        // a stool type: a Bowel Movement just stopped (ButtonGrid, here so it shows from any Log screen) or a pending
        // one (StoolPendingRows); either way it's no longer offered on this phone afterwards
        .sheet(item: $stoolPrompt, onDismiss: { Task { stoolPending = await Bristol.pending(store) } }) { p in
            StoolFormSheet(at: p.at) {
                let kept = stoolSkipped.split(separator: ",").suffix(20).map(String.init)
                stoolSkipped = (kept + [StoolPendingRows.key(p.at)]).joined(separator: ",")
            }
        }
        .sheet(isPresented: $askAI) { AskAIView(kind: "event") { await store.refresh() } }
    }

    /// What's running in the group, else the last thing logged in it today.
    private func summary(_ g: ButtonGroup) -> String {
        if let r = g.buttons.first(where: { store.running[$0.name] != nil }) { return "● " + r.name }
        let today = g.buttons.compactMap { b in store.last[b.name].map { (b.name, $0) } }
            .filter { Calendar.current.isDateInToday($0.1) }.max { $0.1 < $1.1 }
        return today?.0 ?? ""
    }

    static func icon(_ title: String) -> String {
        switch title.lowercased() {
        case "day": return "calendar"
        case "sessions": return "stopwatch"
        case "routine": return "checklist"
        case "medication": return "pills"
        case "symptoms": return "cross.case"
        case "supplements": return "leaf"
        default: return "square.grid.2x2"
        }
    }
}

/// Buttons as tiles.
struct ButtonGrid: View {
    @EnvironmentObject var store: Store
    let buttons: [ButtonSpec]
    @Binding var amountFor: ButtonSpec?
    @State private var askFor: ButtonSpec?   // a button with choices (Palpitations: where / how)
    @Binding var stoolFor: StoolPrompt?   // a bowel movement just stopped: its stool type (#182), shown by LogView

    private let columns = [GridItem(.adaptive(minimum: 104), spacing: 10)]

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { ctx in
            LazyVGrid(columns: columns, spacing: 10) {
                ForEach(buttons) { b in tile(b, now: ctx.date) }
            }
        }
        .sheet(item: $askFor, onDismiss: { store.backdate = nil }) { b in
            SymptomLogSheet(name: b.name, choices: b.ask ?? [], at: store.backdate ?? Date())
        }
    }

    @ViewBuilder
    private func tile(_ b: ButtonSpec, now: Date) -> some View {
        let started = store.running[b.name]
        Button {
            if b.kind == "session" && b.name == Bristol.bowelMovement && started != nil {
                let end = store.backdate ?? Date()   // the stop's time (tap uses the picked earlier time once)
                store.tap(b)
                if Bristol.prompts { stoolFor = StoolPrompt(at: end) }
            } else if b.kind == "val" { amountFor = b } else if let a = b.ask, !a.isEmpty, b.kind == "log" { askFor = b } else { store.tap(b) }
        } label: {
            VStack(spacing: 4) {
                Text(b.name).font(.subheadline.weight(.semibold)).multilineTextAlignment(.center).lineLimit(2)
                    .minimumScaleFactor(0.8)
                Group {
                    if let s = started {
                        Text("● " + Fmt.elapsed(since: s, now: now))
                    } else if b.kind == "session" {
                        Text("Start")
                    } else if let l = store.last[b.name] {
                        Text(Fmt.ago(l, now: now))
                    } else {
                        Text(" ")
                    }
                }
                .font(.caption2).foregroundStyle(started != nil ? Color.white : Color.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 64)
            .padding(6)
            .background(started != nil ? Color.red.opacity(0.85) : Color(.secondarySystemBackground),
                        in: RoundedRectangle(cornerRadius: 12))
            .foregroundStyle(started != nil ? Color.white : Color.primary)
        }
        .buttonStyle(.plain)
    }
}

struct AmountSheet: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    let button: ButtonSpec
    @State private var text = ""

    var body: some View {
        NavigationStack {
            Form {
                HStack {
                    TextField("Amount", text: $text).keyboardType(.decimalPad).font(.title2)
                    Text(button.unit ?? "").foregroundStyle(.secondary)
                }
                Section { TimeBar() }
            }
            .navigationTitle(button.name)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Log") {
                        if let v = Double(text.replacingOccurrences(of: ",", with: ".")) { store.logAmount(button, v) }
                        dismiss()
                    }
                    .disabled(Double(text.replacingOccurrences(of: ",", with: ".")) == nil)
                }
            }
            .onAppear { text = button.value.map(Fmt.amount) ?? "" }
        }
        .presentationDetents([.medium])
    }
}
