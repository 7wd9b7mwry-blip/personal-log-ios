import EventKit
import SwiftUI

/// The setup: the database connection, the send queue, the Shortcuts (MacroFactor food, text messages). History is in HistoryView.swift.
struct SettingsView: View {
    @EnvironmentObject var store: Store
    @ObservedObject private var watch = AppleWatch.shared
    @ObservedObject private var location = LocationSync.shared
    @State private var draft = Credentials()
    @State private var testing = false
    @State private var healthSyncing = false
    @State private var healthResult: String?
    @State private var textTestSending = false
    @State private var textTestResult: String?

    var body: some View {
        Form {
            Section {
                TextField("https://<project>.supabase.co", text: $draft.url)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                TextField("Publishable key", text: $draft.key)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                SecureField("Ingest token", text: $draft.token)
                Button(testing ? "Connecting…" : "Save and connect") {
                    testing = true
                    Task { await store.saveCredentials(draft); testing = false }
                }
                .disabled(!draft.isComplete || testing)
            } header: {
                Text("Database")
            } footer: {
                Text("The same URL, key and token as the Shortcuts. Stored in the Keychain on this phone.")
            }
            Section {
                LabeledContent("Location", value: location.status)
                if let t = location.lastSent { LabeledContent("Last sent", value: Fmt.ago(t)) }
            } header: {
                Text("Location")
            } footer: {
                Text("Visits, big moves and a fence around each of your places, sent to the database in place of Overland (you can delete Overland).")
            }
            Section {
                NavigationLink { CalendarSyncView() } label: { Label("Calendars synced", systemImage: "calendar") }
            } header: {
                Text("Calendar")
            } footer: {
                Text("Choose which phone calendars count as your busy time and planned trips; unchecked shared calendars stay out of chore planning.")
            }
            Section("Status") {
                if let m = store.message { Text(m).font(.footnote) }
                LabeledContent("Waiting to send", value: "\(store.queue.count)")
                if let r = store.refreshedAt { LabeledContent("Updated", value: Fmt.ago(r)) }
                Button("Send now") { Task { await store.flush() } }.disabled(store.queue.isEmpty)
                Button("Refresh buttons and recipes") { Task { await store.refresh() } }
            }
            Section {
                NavigationLink { NotifyBudgetView() } label: { Label("Notifications", systemImage: "bell.badge") }
            } footer: {
                Text("One budget for the phone, the watch and Home Assistant: quiet times, limits by priority, and what was held.")
            }
            Section {
                if let file = Bundle.main.url(forResource: "Log Foods From App", withExtension: "shortcut") {
                    ShareLink(item: file) { Label("Add the food shortcut", systemImage: "square.and.arrow.down") }
                }
                Text("""
                This is the one place shortcuts are updated. The food shortcut "\(store.config.foodShortcut)" only \
                sends foods to MacroFactor; it does nothing with messages. Tap Add the food shortcut, then \
                Shortcuts in the share sheet, to install or update it. The automations themselves (what runs \
                when) are made and changed in Apple's Shortcuts app, under Automation.

                Text messages need no shortcut file: this app's "Save Text Message" action does it, and it updates \
                with the app. Set it up once in the Shortcuts app: Automation > + > Message (any sender, Run \
                Immediately) > add this app's Save Text Message action > set Sender to the message's Sender and \
                Text to its Content. From then on each text you receive is saved to the database, where Muse \
                can read it by sender.
                """)
                .font(.footnote)
                Button(textTestSending ? "Sending a test text…" : "Send a test text") {
                    textTestSending = true
                    Task {
                        do {
                            textTestResult = try await TextMessageLog.save(
                                sender: "Setup test", text: "Test from Settings (the text-message setup works)")
                        } catch {
                            textTestResult = APIError.describe(error)
                        }
                        textTestSending = false
                    }
                }
                .disabled(textTestSending)
                if let r = textTestResult { Text(r).font(.footnote) }
            } header: {
                Text("Shortcuts")
            }
            Section {
                LabeledContent("Watch app", value: watch.installed ? "installed" : (watch.paired ? "not installed" : "no watch"))
                if watch.paired && !watch.installed {
                    Text("The iPhone's active watch doesn't have Habits. If the old watch is still paired, the iPhone may have switched to it: Watch app > All Watches, pick the new one and turn Auto Switch off (or unpair the old one).")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Button("Send settings to the watch") { watch.sync(store.creds) }
                if let w = watch.watchSettings { LabeledContent("Settings", value: w) }
                Button("Start habit watch on the watch") { watch.startOnWatch() }.disabled(!watch.installed)
                if let k = watch.keeperStatus { LabeledContent("Habit watch", value: k) }
                Button("Send Apple Watch ECGs now") { watch.sync(store.creds) }
                Button(healthSyncing ? "Syncing Apple Health…" : "Sync Apple Health now") {
                    healthSyncing = true
                    Task {
                        await HealthSync.shared.sync(store.creds, force: true)
                        healthResult = HealthSync.shared.lastResult
                        healthSyncing = false
                    }
                }
                .disabled(healthSyncing)
                if let r = healthResult ?? HealthSync.shared.lastResult { Text(r).font(.footnote) }
                if watch.ecgSent > 0 { LabeledContent("ECGs sent", value: "\(watch.ecgSent)") }
                if let m = watch.message { Text(m).font(.footnote) }
            } header: {
                Text("Apple Watch")
            } footer: {
                Text("The watch app gets the database settings from here. ECGs, active energy, heart rate, headphone audio and physical effort are copied from Apple Health each time the app opens (Health Auto Export isn't needed).")
            }
            Section {
                Text("Buttons come from the database (analysis.setting 'app'); change them there and refresh.")
                    .font(.footnote)
            }
        }
        .navigationTitle("Settings")
        .onAppear { draft = store.creds }
    }
}

/// Per-calendar include list for routine.busy / planned-trip calendar sync (#445, #1951, #1952).
struct CalendarSyncView: View {
    @State private var eventStore = EKEventStore()
    @State private var authStatus = EKEventStore.authorizationStatus(for: .event)
    @State private var excluded: Set<String> = Chores.CalendarSyncPrefs.excludedIds
    @State private var syncing = false
    @State private var debounce: Task<Void, Never>?
    @State private var lastSync: Task<Void, Never>?
    @State private var note: String?
    @State private var noteIsError = false

    private struct Group: Identifiable {
        let source: String
        let calendars: [EKCalendar]
        var id: String { source }
    }

    private var allCalendars: [EKCalendar] { eventStore.calendars(for: .event) }

    private var allCalendarsOff: Bool {
        !allCalendars.isEmpty && allCalendars.allSatisfy { excluded.contains($0.calendarIdentifier) }
    }

    private var groups: [Group] {
        let bySource = Dictionary(grouping: allCalendars) { $0.source?.title ?? "Other" }
        return bySource.keys.sorted().map { src in
            Group(source: src, calendars: (bySource[src] ?? []).sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending })
        }
    }

    var body: some View {
        List {
            if authStatus != .fullAccess {
                Section {
                    if authStatus == .notDetermined {
                        Button("Allow Calendar access") {
                            Task { await requestAccess() }
                        }
                    } else {
                        Text("Calendar access isn't enabled. Turn on Full Access in iOS Settings > Privacy & Security > Calendars.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    if let note {
                        Text(note).font(.footnote).foregroundStyle(noteIsError ? Color.orange : Color.secondary)
                    }
                }
            } else {
                if allCalendarsOff {
                    Section {
                        Label("All calendars are off. Syncing clears calendar busy times and planned away days on the server.",
                              systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(Color.orange)
                    }
                }
                ForEach(groups) { g in
                    Section(g.source) {
                        ForEach(g.calendars, id: \.calendarIdentifier) { cal in
                            Toggle(isOn: Binding(
                                get: { !excluded.contains(cal.calendarIdentifier) },
                                set: { on in
                                    Chores.CalendarSyncPrefs.setIncluded(cal.calendarIdentifier, on)
                                    excluded = Chores.CalendarSyncPrefs.excludedIds
                                    debounce?.cancel()
                                    debounce = Task {
                                        try? await Task.sleep(for: .seconds(1.5))
                                        if !Task.isCancelled { queueSync() }
                                    }
                                }
                            )) {
                                HStack(spacing: 8) {
                                    let cg: CGColor? = cal.cgColor
                                    Circle()
                                        .fill(cg.map { Color(cgColor: $0) } ?? Color.accentColor)
                                        .frame(width: 10, height: 10)
                                    Text(cal.title)
                                }
                            }
                        }
                    }
                }
                Section {
                    Button(syncing ? "Syncing…" : "Sync calendars now") { queueSync() }
                    .disabled(syncing)
                    if let note {
                        Text(note).font(.footnote).foregroundStyle(noteIsError ? Color.orange : Color.secondary)
                    }
                } footer: {
                    Text("All calendars are included by default. Turning off a shared or partner calendar keeps its events from blocking your chore windows.")
                }
            }
        }
        .navigationTitle("Calendars synced")
        .navigationBarTitleDisplayMode(.inline)
        .trackScreen("Calendar sync")
        .task {
            if authStatus == .notDetermined {
                await requestAccess()
            } else {
                authStatus = EKEventStore.authorizationStatus(for: .event)
            }
            excluded = Chores.CalendarSyncPrefs.excludedIds
        }
    }

    private func requestAccess() async {
        do {
            let granted = try await eventStore.requestFullAccessToEvents()
            authStatus = EKEventStore.authorizationStatus(for: .event)
            if !granted && authStatus != .fullAccess {
                noteIsError = true
                note = "Calendar access wasn't granted."
            } else {
                note = nil
                noteIsError = false
            }
        } catch {
            authStatus = EKEventStore.authorizationStatus(for: .event)
            noteIsError = true
            note = "Calendar access failed: \(error.localizedDescription)"
        }
    }

    /// #1953: toggles sync once after 1.5 s of quiet, and each sync waits for the one before it, so an older
    /// include list can't land on the server last.
    private func queueSync() {
        let prev = lastSync
        lastSync = Task {
            await prev?.value
            await resync()
        }
    }

    private func resync() async {
        syncing = true
        defer { syncing = false }
        let result = await Chores.shared.syncCalendarNow()
        authStatus = EKEventStore.authorizationStatus(for: .event)
        let t = Date().formatted(date: .omitted, time: .shortened)
        switch result {
        case .synced(let n):
            noteIsError = false
            note = "Synced \(n) calendar \(n == 1 ? "event" : "events") at \(t)."
        case .cleared:
            noteIsError = false
            note = "Cleared server calendar events at \(t) (all calendars off)."
        case .denied:
            noteIsError = true
            note = "Calendar access isn't enabled. Turn on Full Access in iOS Settings."
        case .notConfigured:
            noteIsError = true
            note = "Server connection isn't configured."
        case .failed(let msg):
            noteIsError = true
            note = "Sync failed: \(msg)"
        }
    }
}
