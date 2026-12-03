import SwiftUI

/// The shared notification budget (public.app_notify_budget, migration 20261203047500): what was held in the last
/// 24 h and why, what's been sent today by priority, and the numbers (max per hour / per day by priority, the highest
/// priority that passes in the wind-down, the night and at work). Priorities: 1 safety > 2 time-critical chores >
/// 3 habit buzzes > 4 nudges > 5 suggestions. Opened from Tasks ("Quiet: N held") and Settings > Notifications.
@MainActor
final class NotifyBudget: ObservableObject {
    static let shared = NotifyBudget()

    struct Held: Identifiable {
        let id: String, at: Date, message: String, reason: String, count: Int, priority: Int
    }

    @Published private(set) var settings: [String: Any] = [:]
    @Published private(set) var state: [String: Any] = [:]
    @Published private(set) var held: [Held] = []
    @Published private(set) var watchHeld = 0
    @Published private(set) var sentToday: [String: Int] = [:]
    @Published var error: String?

    var heldCount: Int { held.reduce(0) { $0 + $1.count } + watchHeld }

    func load(_ creds: Credentials) async {
        do {
            take(try await API(creds: creds).rpc("app_notify_budget"))
        } catch {
            self.error = error.localizedDescription
        }
    }

    func save(_ creds: Credentials, _ p: [String: Any]) async {
        do {
            take(try await API(creds: creds).rpc("app_notify_budget_save", json: ["p": p]))
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func take(_ d: Data) {
        guard let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return }
        settings = j["settings"] as? [String: Any] ?? [:]
        state = j["state"] as? [String: Any] ?? [:]
        watchHeld = (j["watch_held"] as? NSNumber)?.intValue ?? 0
        sentToday = (j["sent_today"] as? [String: Any] ?? [:]).compactMapValues { ($0 as? NSNumber)?.intValue }
        held = (j["held"] as? [[String: Any]] ?? []).enumerated().map { i, h in
            let t = (h["last_at"] as? NSNumber)?.doubleValue ?? Date().timeIntervalSince1970   // epoch s
            return Held(id: "\(i)-\(t)", at: Date(timeIntervalSince1970: t),
                        message: h["message"] as? String ?? (h["topic"] as? String ?? ""),
                        reason: h["reason"] as? String ?? "", count: (h["count"] as? NSNumber)?.intValue ?? 1,
                        priority: (h["priority"] as? NSNumber)?.intValue ?? 5)
        }
        error = nil
    }

    static let names = [1: "Safety alerts", 2: "Time-critical chores", 3: "Habit buzzes", 4: "Nudges", 5: "Suggestions"]

    static func reasonText(_ r: String) -> String {
        switch r {
        case "night": "night (bedtime to wake-up)"
        case "wind_down": "wind-down"
        case "work": "at work"
        case "per_hour": "hourly limit"
        case "per_day": "daily limit"
        case "dedupe": "already sent recently"
        case "budget": "limit reached"
        default: r
        }
    }

    /// "Quiet now: night until 8:00 AM, nudges and suggestions held" / nil when nothing is held now.
    var nowLine: String? {
        guard let w = state["window"] as? String, let mx = (state["max_priority"] as? NSNumber)?.intValue, mx < 5 else { return nil }
        let until = (state["until"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }
        let what = (mx + 1...5).compactMap { Self.names[$0]?.lowercased() }.joined(separator: " and ")
        return "Quiet now: " + Self.reasonText(w) + (until.map { " until " + $0.formatted(date: .omitted, time: .shortened) } ?? "")
            + ", " + what + " held"
    }
}

struct NotifyBudgetView: View {
    @EnvironmentObject var store: Store
    @ObservedObject private var b = NotifyBudget.shared
    @State private var saving = false

    var body: some View {
        Form {
            if let e = b.error { Text(e).font(.footnote).foregroundStyle(.red) }
            Section {
                if let n = b.nowLine { Text(n) } else { Text("Nothing held right now.").foregroundStyle(.secondary) }
                if b.held.isEmpty && b.watchHeld == 0 {
                    Text("Nothing held in the last 24 hours.").foregroundStyle(.secondary)
                }
                ForEach(b.held) { h in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(h.message).lineLimit(2)
                        Text(h.at.formatted(date: .omitted, time: .shortened) + " · " + NotifyBudget.reasonText(h.reason)
                             + (h.count > 1 ? " · \(h.count) times" : ""))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                if b.watchHeld > 0 {
                    Text("\(b.watchHeld) habit buzzes over the hourly limit (logged on the watch, not buzzed)")
                        .font(.footnote)
                }
            } header: { Text("Held (last 24 h)") } footer: {
                Text("Held ones are logged, not lost: a chore nudge held at night goes out at the wake-up.")
            }
            Section("Sent today") {
                ForEach(2...5, id: \.self) { p in
                    LabeledContent(NotifyBudget.names[p] ?? "\(p)", value: "\(b.sentToday[String(p)] ?? 0)")
                }
            }
            Section {
                Toggle("Budget on", isOn: Binding(get: { b.settings["enabled"] as? Bool ?? true },
                                                  set: { v in save(["enabled": v]) }))
                ForEach(2...5, id: \.self) { p in limitRow(p) }
            } header: { Text("Limits") } footer: {
                Text("Per hour / per day, counted over what was sent at that priority. Safety alerts are never held.")
            }
            Section {
                levelPicker("Wind-down", key: "wind_down_max_priority", def: 4)
                levelPicker("Night", key: "night_max_priority", def: 3)
                levelPicker("At work", key: "work_max_priority", def: 4)
            } header: { Text("Quiet times: what still gets through") } footer: {
                Text("Wind-down = from the wind-down time to bedtime; night = bedtime (or into bed after the wind-down) to the wake-up. The breathing pacer, alarms and the Log food Shortcut are always let through.")
            }
        }
        .navigationTitle("Notifications")
        .disabled(saving)
        .task { await b.load(store.creds) }
        .refreshable { await b.load(store.creds) }
    }

    private func num(_ key: String, _ p: Int) -> Int? {
        ((b.settings[key] as? [String: Any])?[String(p)] as? NSNumber)?.intValue
    }

    private func limitRow(_ p: Int) -> some View {
        let hour = num("per_hour", p) ?? 0, day = num("per_day", p) ?? 0
        return VStack(alignment: .leading, spacing: 4) {
            Text(NotifyBudget.names[p] ?? "\(p)")
            Stepper("\(hour) an hour", value: Binding(get: { hour }, set: { save(["per_hour": [String(p): $0]]) }),
                    in: 0...200, step: p == 3 ? 10 : 1)
                .font(.footnote)
            Stepper("\(day) a day", value: Binding(get: { day }, set: { save(["per_day": [String(p): $0]]) }),
                    in: 0...1000, step: p == 3 ? 50 : (p >= 4 ? 5 : 1))
                .font(.footnote)
        }
    }

    private func levelPicker(_ label: String, key: String, def: Int) -> some View {
        Picker(label, selection: Binding(get: { (b.settings[key] as? NSNumber)?.intValue ?? def },
                                         set: { save([key: $0]) })) {
            ForEach(1...5, id: \.self) { p in Text(p == 5 ? "Everything" : "Up to " + (NotifyBudget.names[p] ?? "")).tag(p) }
        }
    }

    private func save(_ p: [String: Any]) {
        saving = true
        Task {
            await b.save(store.creds, p)
            saving = false
        }
    }
}

/// The Tasks tab's line: "Quiet: 3 held" (today's held notifications), opening the budget screen.
struct NotifyHeldRow: View {
    @ObservedObject private var b = NotifyBudget.shared

    var body: some View {
        // loaded with the Tasks tab (ChoresView's task / refresh); shown only when something is or was held
        if b.heldCount > 0 || b.nowLine != nil {
            NavigationLink { NotifyBudgetView() } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Label(b.heldCount > 0 ? "Quiet: \(b.heldCount) held" : "Quiet now", systemImage: "bell.slash")
                    if let n = b.nowLine { Text(n).font(.caption).foregroundStyle(.secondary) }
                }
            }
        }
    }
}
