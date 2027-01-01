import AppIntents

/// The app's actions in Shortcuts, for three iOS automations (Run Immediately): Arrive at Work -> "Arrived at Work";
/// Leave Work -> "Left Work"; weekdays at 10:00 (and later times for late arrivals) -> "Office Food", then Run Shortcut
/// "Log Foods From App" with its result. Office and the office food are logged only after a 20-min stay.
struct ArrivedAtWorkIntent: AppIntent {
    static var title: LocalizedStringResource = "Arrived at Work"
    static var description = IntentDescription("Notes the arrival at Work (Office Food checks how long the stay lasted).")

    @MainActor
    func perform() async throws -> some IntentResult {
        Store.shared.arrivedAtWork()
        return .result()
    }
}

struct LeftWorkIntent: AppIntent {
    static var title: LocalizedStringResource = "Left Work"
    static var description = IntentDescription("Notes leaving Work.")

    @MainActor
    func perform() async throws -> some IntentResult {
        Store.shared.leftWork()
        return .result()
    }
}

struct OfficeFoodIntent: AppIntent {
    static var title: LocalizedStringResource = "Office Food"
    static var description = IntentDescription(
        "On a working day after a 20-min stay at Work: logs Office and returns the office food for Log Foods From App (once a day).")

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let store = Store.shared
        await store.refresh()   // holidays and recipes, when online
        let input = store.officeFood()
        await store.flush(fromIntent: true)
        return .result(value: input)
    }
}

/// Food queued for MacroFactor from elsewhere (the watch, Muse; public.app_food_queue_*), for the Shortcut run by the
/// automation "When I receive a notification from Home Assistant, title contains Log food" (Run Immediately):
/// Take Queued Food -> if it has a value: Run Shortcut "Log Foods From App" with it -> Mark Queued Food Logged.
/// Take returns every open item as one input of Log Foods From App ("" when there's nothing) and remembers their ids
/// for Mark; an item never marked is pushed again after 10 min.
struct TakeQueuedFoodIntent: AppIntent {
    static var title: LocalizedStringResource = "Take Queued Food"
    static var description = IntentDescription("Everything queued for MacroFactor, as the input of Log Foods From App (empty when none).")

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let creds = Store.shared.creds
        guard creds.isComplete else { return .result(value: "") }
        let data = try await API(creds: creds).rpc("app_food_queue_take", json: [:])
        let r = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard let ids = r["ids"] as? [NSNumber], let input = r["input"],
              let json = try? JSONSerialization.data(withJSONObject: input),
              let text = String(data: json, encoding: .utf8) else { return .result(value: "") }
        UserDefaults.standard.set(ids.map(\.int64Value), forKey: "foodQueueTaken")
        return .result(value: text)
    }
}

struct MarkQueuedFoodLoggedIntent: AppIntent {
    static var title: LocalizedStringResource = "Mark Queued Food Logged"
    static var description = IntentDescription("Marks what Take Queued Food returned as logged in MacroFactor.")

    @MainActor
    func perform() async throws -> some IntentResult {
        let ids = (UserDefaults.standard.array(forKey: "foodQueueTaken") as? [Int64]) ?? []
        guard !ids.isEmpty, Store.shared.creds.isComplete else { return .result() }
        _ = try await API(creds: Store.shared.creds).rpc("app_food_queue_done", json: ["p_ids": ids])
        UserDefaults.standard.removeObject(forKey: "foodQueueTaken")
        return .result()
    }
}

/// One event through the app's own queue (sent now, or when back online): for the app open / close and place
/// automations, in place of a Shortcut keeping its own queue file. Kind log, or a session's start / end.
struct LogEventIntent: AppIntent {
    static var title: LocalizedStringResource = "Log Event"
    static var description = IntentDescription("Logs an event to the database through the app's queue (sent when online).")

    @Parameter(title: "Name") var name: String
    @Parameter(title: "Kind", default: .log) var kind: EventKind

    @MainActor
    func perform() async throws -> some IntentResult {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty else { return .result() }
        let store = Store.shared
        store.enqueue(OutEvent(name: n, kind: kind.rawValue, at: Date()), autoFlush: false)
        await store.flush(fromIntent: true)   // #1603 part 3 & #1605: no background app_chores refresh; guarded 8 s Intent flush
        return .result()
    }
}

enum EventKind: String, AppEnum {
    case log, start, end

    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Kind"
    static var caseDisplayRepresentations: [EventKind: DisplayRepresentation] = [.log: "Log", .start: "Start", .end: "End"]
}

/// The app open / close automations ("When TikTok is opened / closed", Run Immediately), one action each instead of a
/// Shortcut that builds the event and posts it: the event goes through the app's queue (sent now, or when back online)
/// with the time it ran, so the sessions (events.app_intervals) and the chores' distraction buzzes
/// (routine.distracted) see it. Name the app as in analysis.setting apps.names / routine.distracting.
struct AppOpenedIntent: AppIntent {
    static var title: LocalizedStringResource = "App Opened"
    static var description = IntentDescription("Logs that an app was opened (the start of its session), for the app automations.")

    @Parameter(title: "App") var app: String

    static var parameterSummary: some ParameterSummary { Summary("\(\.$app) opened") }

    @MainActor
    func perform() async throws -> some IntentResult {
        await AppSessionLog.log(app, "start")
        return .result()
    }
}

struct AppClosedIntent: AppIntent {
    static var title: LocalizedStringResource = "App Closed"
    static var description = IntentDescription("Logs that an app was closed (the end of its session), for the app automations.")

    @Parameter(title: "App") var app: String

    static var parameterSummary: some ParameterSummary { Summary("\(\.$app) closed") }

    @MainActor
    func perform() async throws -> some IntentResult {
        await AppSessionLog.log(app, "end")
        return .result()
    }
}

/// Whatever a Shortcut hands it (a MacroFactor action's result, ...), saved as given (ingest.shortcut_payload) to be
/// read and parsed on the server.
struct SaveToLogIntent: AppIntent {
    static var title: LocalizedStringResource = "Save to Personal Log"
    static var description = IntentDescription("Saves the input as it is (text, a dictionary, an action's result) for the database to read.")

    @Parameter(title: "Input") var input: String
    @Parameter(title: "Source", default: "MacroFactor") var source: String

    static var parameterSummary: some ParameterSummary { Summary("Save \(\.$input) from \(\.$source)") }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let creds = Store.shared.creds
        guard creds.isComplete else { throw APIError.notConfigured }
        _ = try await API(creds: creds).rpc("app_shortcut_payload", json: ["p_source": source, "p_payload": input])
        return .result(value: "Saved")
    }
}

/// One received text message, for the Messages automation ("When I get a message", Run Immediately; set up once in
/// Settings under Shortcuts, #1506): the automation passes the message's Sender and Content here, and it goes to
/// messages.message with the app's own credentials (ingest_message, #1467), so no URL or token is typed into
/// Shortcuts. Muse reads them by sender from there.
struct SaveTextMessageIntent: AppIntent {
    static var title: LocalizedStringResource = "Save Text Message"
    static var description = IntentDescription("Saves one text message you received (sender and text) to the database.")

    @Parameter(title: "Sender") var sender: String
    @Parameter(title: "Text") var text: String

    static var parameterSummary: some ParameterSummary { Summary("Save text \(\.$text) from \(\.$sender)") }

    @MainActor
    func perform() async throws -> some IntentResult {
        try await TextMessageLog.save(sender: sender, text: text)
        return .result()
    }
}

/// The ingest_message call behind SaveTextMessageIntent and the Settings test button (#1506).
/// #4316: each text is kept on the phone (with the time it arrived) until the server has it, so a text received while
/// offline goes with the next one or when the app comes to the front instead of being lost with the failed run.
/// Re-sending is safe: ingest_message skips a sender + text + minute it already has.
@MainActor
enum TextMessageLog {
    private static let key = "textMessageQueue"
    private static var sending = false
    private static var pending: [[String: String]] {
        get { UserDefaults.standard.array(forKey: key) as? [[String: String]] ?? [] }
        set { UserDefaults.standard.set(Array(newValue.suffix(500)), forKey: key) }
    }

    /// #4745: texts dropped unsent (a week old, or refused by the server on their own), told once in the next result.
    private static var lost: Int {
        get { UserDefaults.standard.integer(forKey: "textMessageLost") }
        set { UserDefaults.standard.set(newValue, forKey: "textMessageLost") }
    }

    struct MissingSender: LocalizedError {
        var errorDescription: String? { "The automation passed no sender: set Sender to the message's Sender." }
    }

    /// A NUL makes a JSON body the database can't parse (#4745: it failed every send queued behind it).
    private static func clean(_ s: String) -> String {
        s.replacingOccurrences(of: "\u{0}", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A 4xx about the request itself, not the login / rate limit (those keep the texts queued).
    private static func refused(_ code: Int) -> Bool { (400..<500).contains(code) && ![401, 403, 408, 429].contains(code) }

    private static func lostNote() -> String {
        let n = lost
        guard n > 0 else { return "" }
        lost = 0
        return " (\(n) older text\(n == 1 ? "" : "s") dropped unsent)"
    }

    @discardableResult
    static func save(sender: String, text: String) async throws -> String {
        let s = clean(sender)
        let t = clean(text)
        guard !s.isEmpty else { throw MissingSender() }   // #4315: a mis-set automation shows, not a silent skip
        guard !t.isEmpty else { return "Nothing to save" }   // a photo-only message has no text
        pending.append(["sender": s, "text": t, "time": ISO8601DateFormatter().string(from: Date())])
        do {
            guard let stored = try await flush() else { return "Queued: goes right after the send under way" + lostNote() }
            return (stored > 0 ? "Saved" : "Already saved") + lostNote()
        } catch is URLError {
            return "Queued (\(pending.count)): sends when the phone is back online" + lostNote()
        }
    }

    /// Sends every waiting text in one call; they stay queued when it fails (a week at most). When the server refuses
    /// the batch, they go one at a time so one bad text can't hold the rest (#4745). Texts queued during a send go in
    /// another round right after it (#4746). Returns how many were new, nil when nothing was sent (none waiting, or a
    /// send already under way).
    @discardableResult
    static func flush() async throws -> Int? {
        let week = ISO8601DateFormatter().string(from: Date().addingTimeInterval(-7 * 86400))
        let queued = pending
        pending = queued.filter { ($0["time"] ?? "") > week }.map { $0.mapValues(clean) }
        lost += queued.count - pending.count
        guard !pending.isEmpty, !sending else { return nil }
        let creds = Store.shared.creds
        guard creds.isComplete else { throw APIError.notConfigured }
        sending = true
        defer { sending = false }
        let api = API(creds: creds)
        var n = 0
        for _ in 0..<5 {   // each round sends or drops its whole batch (or throws); only texts added meanwhile remain
            let batch = pending
            if batch.isEmpty { break }
            n += try await send(batch, api)
        }
        return n
    }

    private static func send(_ batch: [[String: String]], _ api: API) async throws -> Int {
        func stored(_ data: Data) -> Int {
            let r = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            return (r?["stored"] as? NSNumber)?.intValue ?? 0
        }
        do {
            let data = try await api.rpc("ingest_message", json: ["messages": batch])
            pending.removeAll { batch.contains($0) }   // texts added meanwhile stay for the next round
            return stored(data)
        } catch APIError.http(let code, _) where refused(code) {
            if batch.count == 1 {   // #4761: a lone refused text is dropped and counted, not retried for a week
                lost += 1
                pending.removeAll { $0 == batch[0] }
                return 0
            }
            var n = 0
            for m in batch {   // a network / login error stops here and keeps the rest queued
                do {
                    n += stored(try await api.rpc("ingest_message", json: ["messages": [m]]))
                } catch APIError.http(let code, _) where refused(code) {
                    lost += 1
                }
                pending.removeAll { $0 == m }
            }
            return n
        }
    }
}

/// Sit or stand up straight with the posture card on, then run this: its reading becomes "upright" (the add-on
/// takes it within 10 s; leaning 15 degrees from it for 45 s sends "Sit up").
struct CalibratePostureIntent: AppIntent {
    static var title: LocalizedStringResource = "Calibrate Posture"
    static var description = IntentDescription("Sit up straight with the posture card on, then run: its reading becomes upright.")

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let creds = Store.shared.creds
        guard creds.isComplete else { throw APIError.notConfigured }
        _ = try await API(creds: creds).rpc("app_home_action", json: ["p_action": "posture_calibrate"])
        return .result(value: "Calibrating: hold still for 10 seconds")
    }
}

@MainActor
enum AppSessionLog {
    static func log(_ app: String, _ kind: String) async {
        let n = app.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty else { return }
        let store = Store.shared
        store.enqueue(OutEvent(name: n, kind: kind, at: Date()), autoFlush: false)
        await store.flush(fromIntent: true)
    }
}

/// The actions show up in Shortcuts under the app without building a shortcut first.
struct LogShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: AppOpenedIntent(), phrases: ["Log an app opened in \(.applicationName)"],
                    shortTitle: "App Opened", systemImageName: "arrow.up.forward.app")
        AppShortcut(intent: AppClosedIntent(), phrases: ["Log an app closed in \(.applicationName)"],
                    shortTitle: "App Closed", systemImageName: "xmark.app")
        AppShortcut(intent: LogEventIntent(), phrases: ["Log an event in \(.applicationName)"],
                    shortTitle: "Log Event", systemImageName: "square.and.pencil")
        AppShortcut(intent: CalibratePostureIntent(), phrases: ["Calibrate posture in \(.applicationName)"],
                    shortTitle: "Calibrate Posture", systemImageName: "figure.stand")
        AppShortcut(intent: SaveToLogIntent(), phrases: ["Save to \(.applicationName)"],
                    shortTitle: "Save to Personal Log", systemImageName: "tray.and.arrow.down")
    }
}
