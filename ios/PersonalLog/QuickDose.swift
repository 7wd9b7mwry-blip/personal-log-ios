import AppIntents
import SwiftUI

// Discreet medication logging (feature request 65, 2026-12-02): "auto log when I take adderall or a pill at work.
// Discrete, not tied to desk ... can't look too hacky". The iPhone side: an App Intent that logs the chosen dose in the
// background (no app launch, no Shortcuts screen), offered as the App Shortcut "Log Medication" so Back Tap
// (Settings > Accessibility > Touch > Back Tap) can run it with a double / triple tap on the back of the phone. The
// watch has the same as a Control (Watch/QuickIntents.swift LogMedicationIntent). Both go through public.app_dose_log
// (source manual; the same dose within its merge window isn't stored twice, so a retry is harmless) and queue the dose
// with the time it was taken when there's no network.

/// Doses waiting to be sent (dose_queue in UserDefaults), oldest first.
@MainActor
final class DoseQueue: ObservableObject {
    static let shared = DoseQueue()

    struct Item: Codable, Identifiable {
        var id = UUID()
        let name: String
        let at: Date
    }

    @Published private(set) var items: [Item] = []
    @Published var message: String?
    private var flushing = false
    private static let key = "dose_queue"

    /// The dose the quick actions log (Doses > Quick log): Adderall, the work-time one, unless changed.
    static var quickName: String {
        get { UserDefaults.standard.string(forKey: "quick_dose") ?? "Adderall" }
        set { UserDefaults.standard.set(newValue, forKey: "quick_dose") }
    }

    init() {
        items = (UserDefaults.standard.data(forKey: Self.key))
            .flatMap { try? JSONDecoder().decode([Item].self, from: $0) } ?? []
    }

    private func save() {
        UserDefaults.standard.set(try? JSONEncoder().encode(items), forKey: Self.key)
    }

    func add(_ name: String, at: Date = Date()) {
        items.append(Item(name: name, at: at))
        save()
    }

    /// Sends what's waiting; a dose the server refuses (not a dose any more) is dropped with a message. The number left.
    @discardableResult
    func flush() async -> Int {
        let creds = Store.shared.creds
        guard !flushing, !items.isEmpty, creds.isComplete else { return items.count }
        flushing = true
        defer { flushing = false }
        let api = API(creds: creds)
        for it in items {
            do {
                _ = try await api.rpc("app_dose_log", json: ["p_name": it.name, "p_at": Fmt.iso(it.at),
                                                             "p_notes": "logged with the quick action"])
                items.removeAll { $0.id == it.id }
                message = nil
            } catch APIError.http(let code, let body) where (400..<500).contains(code) && code != 401 && code != 408 {
                items.removeAll { $0.id == it.id }
                message = "Dose refused (\(it.name)): \(APIError.friendly(code, body))"
            } catch {
                break   // offline or the server is busy: the rest wait too
            }
        }
        save()
        return items.count
    }
}

/// Logs a dose now, in the background (the app doesn't open). For Back Tap: the App Shortcut "Log Medication".
struct LogMedicationIntent: AppIntent {
    static var title: LocalizedStringResource = "Log Medication"
    static var description = IntentDescription(
        "Logs your medication dose now without opening the app (Doses > Quick log picks which; sent later when offline).")
    static var openAppWhenRun = false

    @Parameter(title: "Dose", description: "Leave empty for the one picked in Doses > Quick log")
    var dose: String?

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let given = dose?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let name = given.isEmpty ? DoseQueue.quickName : given
        let q = DoseQueue.shared
        q.add(name)
        let left = await q.flush()
        if let m = q.message { return .result(dialog: "\(m)") }
        return .result(dialog: left == 0 ? "Logged \(name)" : "Saved \(name): sends when online")
    }
}

/// Doses > Quick log: which dose the Back Tap action and the watch's control log, what's waiting, and the setup.
struct QuickDoseSection: View {
    let names: [String]
    @ObservedObject private var q = DoseQueue.shared
    @State private var choice = DoseQueue.quickName

    var body: some View {
        Section {
            Picker("Back Tap logs", selection: $choice) {
                ForEach(names.contains(choice) ? names : names + [choice], id: \.self) { Text($0).tag($0) }
            }
            .pickerStyle(.menu)
            .onChange(of: choice) { _, v in DoseQueue.quickName = v }
            if !q.items.isEmpty {
                HStack {
                    Text("Waiting to send: \(q.items.count)")
                    Spacer()
                    Button("Send") { Task { await q.flush() } }.buttonStyle(.bordered).controlSize(.small)
                }
            }
            if let m = q.message { Text(m).font(.footnote).foregroundStyle(.red) }
            DisclosureGroup("Set up Back Tap") {
                Text("""
                1. Shortcuts app: tap +, search "Log Medication" (this app), add it, Done. One time only.
                2. Settings > Accessibility > Touch > Back Tap > Double Tap (or Triple Tap) > pick Log Medication.
                3. Double-tap the back of the phone (screen on, lock screen is fine). It runs in the background: \
                iOS shows a small banner at the top ("Logged Adderall"); the Shortcuts app doesn't open.
                No signal: it's saved with the time and sent when the phone is online again.
                """)
                .font(.footnote)
            }
            DisclosureGroup("Apple Watch") {
                Text("""
                Press the side button for Control Center > Edit (bottom) > Add a Control > "Log medication" (Habits). \
                One tap logs it with a tap on the wrist; no app opens. It can go in the Smart Stack too. \
                Which dose: Habits > Settings > Medication button. \
                Offline, it's saved and sent later.
                """)
                .font(.footnote)
            }
        } header: {
            Text("Quick log")
        } footer: {
            Text("A second tap within a few minutes isn't counted twice. With the morning pack the same day, Adderall counts once.")
        }
    }
}
