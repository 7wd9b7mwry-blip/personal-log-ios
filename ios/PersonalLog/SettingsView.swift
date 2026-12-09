import SwiftUI

/// The setup: the database connection, the send queue, the MacroFactor Shortcut. History is in HistoryView.swift.
struct SettingsView: View {
    @EnvironmentObject var store: Store
    @ObservedObject private var watch = AppleWatch.shared
    @ObservedObject private var location = LocationSync.shared
    @State private var draft = Credentials()
    @State private var testing = false
    @State private var healthSyncing = false
    @State private var healthResult: String?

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
                    ShareLink(item: file) { Label("Add the shortcut", systemImage: "square.and.arrow.down") }
                }
                Text("""
                Foods go to MacroFactor through the Shortcut "\(store.config.foodShortcut)". To install it, tap \
                Add the shortcut, then Shortcuts in the share sheet.
                """)
                .font(.footnote)
            } header: {
                Text("MacroFactor")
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
