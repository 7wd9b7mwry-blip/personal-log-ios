import EventKit
import SwiftUI

/// A reading a rule can use (public.app_sensors).
struct SensorInfo: Identifiable, Hashable {
    let entity: String
    let name: String
    let state: String
    let unit: String?
    var id: String { entity }
    var numeric: Bool { Double(state) != nil }
    /// "22.5 %", "on"
    var reading: String {
        let v = Double(state).map { Fmt.amount(($0 * 10).rounded() / 10) } ?? state
        return v + (unit.map { " " + $0 } ?? "")
    }
}

/// One chore from public.app_chores(): how often (every N days, on weekdays, once, or when a sensor says so), when
/// (after / by a clock time), where, what goes first, and its state (last done, deferred).
struct Chore: Identifiable, Hashable {
    var id: Int?
    var name = ""
    var room = ""
    var minutes = 10
    var waitMinutes = 0                // after the active part: the washer, the dryer (free for other chores)
    var everyDays: Double?
    var weekdays: [Int] = []          // ISO: 1 = Monday
    var dueDate: Date?
    var afterTime: String?            // HH:mm
    var byTime: String?
    var priority = "normal"           // must | normal | low
    var dependsOn: [String] = []
    var doneEvent = ""
    var source = "user"               // user | sensor (set up from a sensor; its trigger stays)
    var active = true
    var notes = ""
    var lastDone: Date?
    var deferredUntil: Date?
    var due: ChoreCondition?          // due while this holds (trigger)
    var triggerFixed = false          // a due rule the editor can't show (a group of entities, event counts): kept
    var start: ChoreCondition?        // not before (start_when)
    var deadline: ChoreCondition?     // past its deadline once this holds (deadline_when)
    var done: ChoreCondition?         // done when this happens (done_trigger)
    var alarm = false                 // the wake alarm handles it (Morning photos)
    var awayOk = false                // travels with me: still pushed while away (#3031, away_ok)
    var groupId: Int?                 // in a group (ChoreGroup): due on the group's schedule, in groupOrder
    var groupOrder = 0
    var measureCount = 0              // numbers it records (routine.chore.measures): tapping it opens ChoreMeasureView

    var isSensor: Bool { source == "sensor" }
    var hasMeasures: Bool { measureCount > 0 }

    /// How often, in words.
    var schedule: String {
        if let d = due { return "when " + d.summary([]) }
        if triggerFixed || isSensor { return notes.isEmpty ? "when its sensor says so" : notes }
        if let d = Chore.cadence(everyDays, weekdays) { return d }
        if let d = dueDate { return "once, by " + d.formatted(.dateTime.weekday(.abbreviated).month().day()) }
        return "once"
    }

    /// "weekly", "once a week, Sat or Sun", "Mon, Wed"; nil: no cadence.
    static func cadence(_ everyDays: Double?, _ weekdays: [Int]) -> String? {
        if !weekdays.isEmpty {
            let names = ["", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]
            let days = weekdays.sorted().map { names[$0] }
            if let n = everyDays, n >= 2 {   // one of these days, once every n days
                return (n == 7 ? "once a week" : "every \(Fmt.amount(n)) days") + ", " + days.joined(separator: " or ")
            }
            return days.joined(separator: ", ")
        }
        if let n = everyDays { return n == 1 ? "daily" : n == 7 ? "weekly" : "every \(Fmt.amount(n)) days" }
        return nil
    }

    init() {}

    init(_ j: [String: Any]) {
        id = (j["id"] as? NSNumber)?.intValue
        name = j["name"] as? String ?? ""
        room = j["room"] as? String ?? ""
        minutes = (j["minutes"] as? NSNumber)?.intValue ?? 10
        waitMinutes = (j["wait_minutes"] as? NSNumber)?.intValue ?? 0
        everyDays = (j["every_days"] as? NSNumber)?.doubleValue
        weekdays = (j["weekdays"] as? [NSNumber])?.map(\.intValue) ?? []
        dueDate = (j["due_date"] as? String).flatMap(ChoreTime.day)
        afterTime = (j["after_time"] as? String).map(ChoreTime.short)
        byTime = (j["by_time"] as? String).map(ChoreTime.short)
        priority = j["priority"] as? String ?? "normal"
        dependsOn = j["depends_on"] as? [String] ?? []
        doneEvent = j["done_event"] as? String ?? ""
        source = j["source"] as? String ?? "user"
        active = j["active"] as? Bool ?? true
        notes = j["notes"] as? String ?? ""
        lastDone = (j["last_done"] as? String).flatMap(ChoreTime.instant)
        deferredUntil = (j["deferred_until"] as? String).flatMap(ChoreTime.instant)
        if let t = j["trigger"] as? [String: Any] {
            if t["events"] != nil || t["entity_like"] != nil { triggerFixed = true } else { due = ChoreCondition(t) }
        }
        start = ChoreCondition(j["start_when"])
        deadline = ChoreCondition(j["deadline_when"])
        done = ChoreCondition(j["done_trigger"])
        alarm = j["alarm"] as? Bool ?? false
        awayOk = j["away_ok"] as? Bool ?? false
        groupId = (j["group_id"] as? NSNumber)?.intValue
        groupOrder = (j["group_order"] as? NSNumber)?.intValue ?? 0
        measureCount = (j["measures"] as? [Any])?.count ?? 0
    }

    /// The body of public.app_chore_save.
    var payload: [String: Any] {
        var p: [String: Any] = ["name": name, "room": room, "minutes": minutes, "wait_minutes": waitMinutes, "priority": priority,
                                "weekdays": weekdays, "depends_on": dependsOn, "done_event": doneEvent,
                                "active": active, "notes": notes, "away_ok": awayOk]
        if let id { p["id"] = id }
        p["every_days"] = everyDays.map { $0 as Any } ?? ""
        p["due_date"] = dueDate.map(ChoreTime.dayString) ?? ""
        p["after_time"] = afterTime ?? ""
        p["by_time"] = byTime ?? ""
        if !triggerFixed { p["trigger"] = due?.json ?? NSNull() }
        p["start_when"] = start?.json ?? NSNull()
        p["deadline_when"] = deadline?.json ?? NSNull()
        p["done_trigger"] = done?.json ?? NSNull()
        p["group_id"] = groupId.map { $0 as Any } ?? ""
        return p
    }
}

/// Several chores scheduled together (routine.chore_group): the group's cadence and window drive its members, which
/// are due on one day in order; each is still done on its own (or by its rule); the group is done once all are.
struct ChoreGroup: Identifiable, Hashable {
    var id: Int?
    var name = ""
    var room = ""
    var everyDays: Double? = 7
    var weekdays: [Int] = []
    var afterTime: String?
    var byTime: String?
    var notes = ""
    var active = true
    var members: [Int] = []           // chore ids, in order
    var pending: [Int] = []           // members not done this cycle
    var lastComplete: Date?
    var dueFrom: Date?
    var dueDay: Date?
    var factsLines: [String] = []     // routine.group_facts (the Longevity checkup: VO2max in METs, days at 7k+ steps)

    var schedule: String { Chore.cadence(everyDays, weekdays) ?? "once" }

    init() {}

    init(_ j: [String: Any]) {
        id = (j["id"] as? NSNumber)?.intValue
        name = j["name"] as? String ?? ""
        room = j["room"] as? String ?? ""
        everyDays = (j["every_days"] as? NSNumber)?.doubleValue
        weekdays = (j["weekdays"] as? [NSNumber])?.map(\.intValue) ?? []
        afterTime = (j["after_time"] as? String).map(ChoreTime.short)
        byTime = (j["by_time"] as? String).map(ChoreTime.short)
        notes = j["notes"] as? String ?? ""
        active = j["active"] as? Bool ?? true
        members = (j["members"] as? [NSNumber])?.map(\.intValue) ?? []
        pending = (j["pending"] as? [NSNumber])?.map(\.intValue) ?? []
        lastComplete = (j["last_complete"] as? String).flatMap(ChoreTime.instant)
        dueFrom = (j["due_from"] as? String).flatMap(ChoreTime.day)
        dueDay = (j["due_day"] as? String).flatMap(ChoreTime.day)
        factsLines = j["facts_lines"] as? [String] ?? []
    }

    /// The body of public.app_chore_group_save.
    var payload: [String: Any] {
        var p: [String: Any] = ["name": name, "room": room, "weekdays": weekdays, "notes": notes, "active": active,
                                "members": members]
        if let id { p["id"] = id }
        p["every_days"] = everyDays.map { $0 as Any } ?? ""
        p["after_time"] = afterTime ?? ""
        p["by_time"] = byTime ?? ""
        return p
    }
}

/// A chore placed in the plan.
struct PlanItem: Identifiable, Hashable {
    let choreId: Int
    let name: String
    let room: String?
    let minutes: Int
    let waitMinutes: Int
    let priority: String
    let start: Date
    let end: Date
    let late: Bool
    let moved: Bool
    let reason: String
    let note: String?                 // why / what to do (prediction chores: Labs predict_*)
    let options: [PlanOption]         // prediction chores: the options; tapping one records it and completes the chore
    let groupId: Int?                 // due as part of a group (one card in the plan)
    let ready: Date?                  // active part + wait over (the washer / dryer is done)
    let readyFrom: Date?              // follows another: that one is done and its wait is over (can start from)
    let after: String?                // the chore it follows
    let overdueDays: Int              // count chore (every N days of an event): days past its due day (#3586)
    let dueSince: Date?               // count chore: the day it fell due
    var id: String { "\(choreId)-\(start.timeIntervalSince1970)" }

    init?(_ j: [String: Any]) {
        guard let c = (j["chore_id"] as? NSNumber)?.intValue, let s = (j["start"] as? String).flatMap(ChoreTime.instant),
              let e = (j["end"] as? String).flatMap(ChoreTime.instant) else { return nil }
        choreId = c; start = s; end = e
        name = j["name"] as? String ?? ""
        room = j["room"] as? String
        minutes = (j["minutes"] as? NSNumber)?.intValue ?? 0
        waitMinutes = (j["wait_minutes"] as? NSNumber)?.intValue ?? 0
        priority = j["priority"] as? String ?? "normal"
        late = j["late"] as? Bool ?? false
        moved = j["moved"] as? Bool ?? false
        reason = j["reason"] as? String ?? ""
        note = j["note"] as? String
        options = (j["options"] as? [[String: Any]] ?? []).compactMap(PlanOption.init)
        groupId = (j["group_id"] as? NSNumber)?.intValue
        ready = (j["ready"] as? String).flatMap(ChoreTime.instant)
        readyFrom = (j["ready_from"] as? String).flatMap(ChoreTime.instant)
        after = (j["detail"] as? [String: Any])?["after"] as? String
        overdueDays = ((j["detail"] as? [String: Any])?["overdue_days"] as? NSNumber)?.intValue ?? 0
        dueSince = ((j["detail"] as? [String: Any])?["due_since"] as? String).flatMap(ChoreTime.day)
    }
}

/// One option of a prediction chore (routine.chore_options): which one I did goes to app_predict_pick.
struct PlanOption: Identifiable, Hashable {
    let kind: String
    let key: String
    let text: String
    var id: String { key }

    init?(_ j: [String: Any]) {
        guard let k = j["kind"] as? String, let key = j["key"] as? String, let t = j["text"] as? String else { return nil }
        kind = k; self.key = key; text = t
    }
}

/// Where a goal chore is today (routine.chore_progress): water from the bottles, calories eaten...
struct GoalProgress: Hashable {
    let label: String
    let now: Double
    let goal: Double      // the target, as Log / Food show it
    let doneAt: Double    // the amount that marks the chore done (e.g. 95 % of the target)
    let donePct: Double?  // set when done comes before the target
    let unit: String
    let target: Double?   // water (#964): the full food target when the goal is sized to measured days
    let offline: [String] // water (#964): bottles that haven't reported in a day (their sips aren't counted)

    init?(_ j: Any?) {
        guard let j = j as? [String: Any], let g = (j["goal"] as? NSNumber)?.doubleValue, g > 0 else { return nil }
        label = j["label"] as? String ?? ""
        now = (j["now"] as? NSNumber)?.doubleValue ?? 0
        goal = g
        doneAt = (j["done_at"] as? NSNumber)?.doubleValue ?? g
        donePct = (j["done_pct"] as? NSNumber)?.doubleValue
        unit = j["unit"] as? String ?? ""
        target = (j["target"] as? NSNumber)?.doubleValue
        offline = j["offline"] as? [String] ?? []
    }

    /// a food goal (calories, protein...): tapping its task opens the food log
    var isFood: Bool { unit == "kcal" || unit == "g" }

    var reached: Bool { now >= doneAt }

    var text: String {
        let left = doneAt - now
        return "\(Int(now).formatted()) of \(Int(goal).formatted()) \(unit)"
            + (target.map { " (target \(Int($0).formatted()))" } ?? "")
            + (donePct.map { " · done at \(Int($0)) %" } ?? "")
            + (left > 0 ? " · \(Int(left).formatted()) to go" : " · reached")
            + (offline.isEmpty ? "" : " · bottle\(offline.count > 1 ? "s" : "") \(offline.joined(separator: ", ")) offline")
    }
}

/// The goal's bar and numbers, under a chore's name.
struct GoalBar: View {
    let p: GoalProgress
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            ProgressView(value: min(p.now, p.goal), total: p.goal).tint(p.reached ? .green : .accentColor)
            Text(p.text).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }
        .padding(.top, 2)
    }
}

struct DoneChore: Identifiable, Hashable {
    let doneId: Int
    let choreId: Int
    let name: String
    let at: Date
    let how: String
    var id: Int { doneId }
}

/// Something the plan works around (routine.day_blocks): a calendar busy time, a hold, a place I'm at or was at.
struct PlanBlock: Identifiable, Hashable {
    let kind: String      // busy | hold | place
    let label: String
    let start: Date
    let end: Date?        // nil: still going
    let away: Bool        // a calendar event not at home: stops blocking once I'm home
    let key: String?      // the calendar event (every occurrence), to mark it home / away
    let cutHome: Bool     // ended early: I got home
    var id: String { "\(kind)-\(start.timeIntervalSince1970)-\(key ?? label)" }

    init?(_ j: [String: Any]) {
        guard let s = (j["start"] as? String).flatMap(ChoreTime.instant) else { return nil }
        kind = j["kind"] as? String ?? "busy"
        label = j["label"] as? String ?? ""
        start = s
        end = (j["end"] as? String).flatMap(ChoreTime.instant)
        away = j["away"] as? Bool ?? false
        key = j["key"] as? String
        cutHome = (j["cut"] as? String) == "home"
    }

    var icon: String { kind == "place" ? "mappin.and.ellipse" : kind == "hold" ? "pause.circle" : "calendar" }
}

/// A chore or a block in time order, for one list.
enum PlanRow: Identifiable {
    case item(PlanItem)
    case block(PlanBlock)
    case group(Int, [PlanItem])       // a group's members planned that day, in plan order
    var id: String {
        switch self {
        case .item(let i): return "i" + i.id
        case .block(let b): return "b" + b.id
        case .group(let g, let items): return "g\(g)-" + (items.first?.id ?? "")
        }
    }
    var start: Date {
        switch self {
        case .item(let i): return i.start
        case .block(let b): return b.start
        case .group(_, let items): return items.first?.start ?? .distantFuture
        }
    }
}

/// A chore in the plan on each of the last 7 days and never done (public.app_chores_stale, #2260), or a one-off 14+
/// days past due that left the plan for Someday (public.app_chores_someday, Labs chore_someday).
struct StaleChore: Identifiable, Hashable {
    let id: Int
    let name: String
    let room: String
    let minutes: Int
    let lastDone: Date?
    let overdueDays: Int?

    init?(_ j: [String: Any]) {
        guard let id = (j["id"] as? NSNumber)?.intValue, let name = j["name"] as? String else { return nil }
        self.id = id
        self.name = name
        room = j["room"] as? String ?? ""
        minutes = (j["minutes"] as? NSNumber)?.intValue ?? 0
        lastDone = (j["last_done"] as? String).flatMap { ChoreTime.instant($0) ?? ChoreTime.day($0) }
        overdueDays = (j["overdue_days"] as? NSNumber)?.intValue
    }

    /// "Kitchen · 30 min · last done Dec 11" / "45 min · never done" / "Office · 15 min · 18 days overdue"
    var line: String {
        var parts: [String] = []
        if !room.isEmpty { parts.append(room) }
        if minutes > 0 { parts.append("\(minutes) min") }
        if let d = overdueDays { parts.append("\(d) days overdue") }
        else { parts.append(lastDone.map { "last done " + $0.formatted(.dateTime.month(.abbreviated).day()) } ?? "never done") }
        return parts.joined(separator: " · ")
    }

    static func list(_ data: Data?) -> [StaleChore]? {
        guard let data, let rows = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else { return nil }
        return rows.compactMap(StaleChore.init)
    }
}

struct PlanDay: Identifiable, Hashable {
    let day: Date
    let weekend: Bool
    let freeMinutes: Int
    let plannedMinutes: Int
    let items: [PlanItem]
    var blocks: [PlanBlock] = []
    var id: Date { day }

    /// Chores and blocks in time order; a group's members that day as one row (at its first member's time).
    var rows: [PlanRow] {
        var out = blocks.map { PlanRow.block($0) }
        var seen = Set<Int>()
        for it in items {
            if let g = it.groupId {
                if seen.insert(g).inserted { out.append(.group(g, items.filter { $0.groupId == g })) }
            } else {
                out.append(.item(it))
            }
        }
        return out.sorted { $0.start < $1.start }
    }
}

enum ChoreTime {
    static func instant(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)
    }

    private static let dayFormat: DateFormatter = {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    static func day(_ s: String) -> Date? { dayFormat.date(from: String(s.prefix(10))) }
    static func dayString(_ d: Date) -> String { dayFormat.string(from: d) }

    /// "21:30:00" -> "21:30"
    static func short(_ s: String) -> String { String(s.prefix(5)) }

    /// "21:30" as a time today, for a picker.
    static func clock(_ s: String?) -> Date {
        let p = (s ?? "21:00").split(separator: ":").compactMap { Int($0) }
        return Calendar.current.date(bySettingHour: p.first ?? 21, minute: p.count > 1 ? p[1] : 0, second: 0, of: Date()) ?? Date()
    }

    static func hhmm(_ d: Date) -> String {
        let c = Calendar.current.dateComponents([.hour, .minute], from: d)
        return String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
    }
}

/// The chores' state on the phone: the plan (public.app_chores), the actions on it, the calendar's busy times
/// (sent with app_busy on each refresh, so the plan only uses free time) and the shared Reminders list "Chores".
@MainActor
final class Chores: ObservableObject {
    static let shared = Chores()
    @Published var days: [PlanDay] = []
    @Published var chores: [Chore] = []
    @Published var groups: [ChoreGroup] = []
    @Published var rooms: [String] = []
    @Published var zones: [String] = []   // the home's zones (Couch, Left desk, Bed right...): where a chore is, "I'm in"
    @Published var doneToday: [DoneChore] = []
    @Published var progress: [Int: GoalProgress] = [:]   // goal chores: where they are today
    @Published var holdUntil: Date?
    @Published var error: String?
    @Published var loadedAt: Date?
    @Published var sensors: [SensorInfo] = []
    private var sensorsAt: Date?
    @Published var morning = MorningSettings()
    @Published var showMorningPhotos = false   // the alarm's "Take photos" (OpenMorningPhotosIntent)
    /// Refill the supplement box (10) / Pack supplements & travel gear (986) just marked done: Tasks asks for the pills
    /// left in each bottle (BottleCountSheet, #3919).
    @Published var countBottles = false
    static let bottleCountChores: Set<Int> = [10, 986]

    /// The morning settings (public.app_morning), then the wake alarms rescheduled from them.
    func refreshMorning() async {
        guard Store.shared.creds.isComplete,
              let data = try? await api.rpc("app_morning"),
              let j = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }
        morning = MorningSettings(j)
        await MorningAlarms.sync(morning)
    }

    func saveMorning(_ m: MorningSettings) async {
        guard let data = try? await api.rpc("app_morning_save", json: ["p": m.payload]),
              let j = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            error = "Couldn't save the morning settings"
            return
        }
        morning = MorningSettings(j)
        await MorningAlarms.sync(morning)
        await call("app_chores", [:])
    }
    private let calendar = EKEventStore()

    /// The readings a sensor rule can use (public.app_sensors), at most every 2 min.
    func loadSensors() async {
        if let t = sensorsAt, Date().timeIntervalSince(t) < 120, !sensors.isEmpty { return }
        guard Store.shared.creds.isComplete, let data = try? await api.rpc("app_sensors"),
              let rows = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else { return }
        sensors = rows.compactMap { r in
            guard let e = r["entity"] as? String else { return nil }
            return SensorInfo(entity: e, name: r["name"] as? String ?? e, state: r["state"] as? String ?? "", unit: r["unit"] as? String)
        }
        sensorsAt = Date()
    }

    private var api: API { API(creds: Store.shared.creds) }

    func refresh() async {
        await syncCalendar()
        await call("app_chores", [:])
        async let morning: Void = refreshMorning()
        async let lists: Void = loadStale()
        _ = await (morning, lists)
    }

    /// Stuck in the plan (planned 7 of 7 days, never done) and Someday (long-overdue one-offs), #2260.
    @Published var stuck: [StaleChore] = []
    @Published var someday: [StaleChore] = []

    func loadStale() async {
        guard Store.shared.creds.isComplete else { return }
        let api = api
        async let s = try? api.rpc("app_chores_stale")
        async let d = try? api.rpc("app_chores_someday")
        let (sd, dd) = await (s, d)
        if let l = StaleChore.list(sd) { stuck = l }
        if let l = StaleChore.list(dd) { someday = l }
    }

    /// today (back on today's plan) | push (2 weeks) | drop (switched off, nothing deleted): one answer per chore,
    /// the card stays quiet on it for 7 days.
    func actStale(_ id: Int, _ choice: String) async {
        guard Store.shared.creds.isComplete else { return }
        stuck.removeAll { $0.id == id }   // gone at once; the answer below brings the server's list
        someday.removeAll { $0.id == id }
        do {
            let data = try await api.rpc("app_chore_stale_act", json: ["p_id": id, "p_choice": choice])
            if let l = StaleChore.list(data) { stuck = l }
            if choice == "today" { UINotificationFeedbackGenerator().notificationOccurred(.success) }
        } catch {
            self.error = APIError.describe(error)
        }
        await call("app_chores", [:])
        await loadStale()
    }

    func save(_ c: Chore) async { await call("app_chore_save", ["p_chore": c.payload]) }
    func saveGroup(_ g: ChoreGroup) async { await call("app_chore_group_save", ["p_group": g.payload]) }
    func deleteGroup(_ g: ChoreGroup) async { if let id = g.id { await call("app_chore_group_delete", ["p_id": id]) } }

    /// done | tomorrow | later (minutes): on each of the group's tasks still open
    func actGroup(_ groupId: Int, _ action: String, minutes: Int? = nil) async {
        var body: [String: Any] = ["p_id": groupId, "p_action": action]
        if let minutes { body["p_minutes"] = minutes }
        if action == "done" { UINotificationFeedbackGenerator().notificationOccurred(.success) }
        await call("app_chore_group_action", body)
    }
    func delete(_ c: Chore) async { if let id = c.id { await call("app_chore_delete", ["p_id": id]) } }

    /// done | done_at (until: done back then) | undo | tomorrow | later (minutes) | until (until)
    /// Not done after all (one of Done today): stays unmarked; the sensor / event that marked it doesn't mark it again.
    func undo(_ d: DoneChore) async { await call("app_chore_action", ["p_id": d.choreId, "p_action": "undo_done", "p_minutes": d.doneId]) }

    func act(_ choreId: Int, _ action: String, minutes: Int? = nil, until: Date? = nil) async {
        var body: [String: Any] = ["p_id": choreId, "p_action": action]
        if let minutes { body["p_minutes"] = minutes }
        if let until { body["p_until"] = Fmt.iso(until) }
        if action == "done" || action == "done_at" { UINotificationFeedbackGenerator().notificationOccurred(.success) }
        await call("app_chore_action", body)
        if (action == "done" || action == "done_at") && Self.bottleCountChores.contains(choreId) && error == nil {
            countBottles = true
        }
    }

    /// A prediction chore's option done: recorded on its alert (which option, for the effect analysis) and the chore done.
    func pick(_ o: PlanOption) async {
        guard Store.shared.creds.isComplete else { return }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        _ = try? await api.rpc("app_predict_pick", json: ["p_kind": o.kind, "p_option": o.key])
        await refresh()
    }

    /// "Need N min first" (0 ends the hold).
    func hold(_ minutes: Int) async { await call("app_claim", ["p_minutes": minutes]) }

    /// A calendar event (all its occurrences) at home (blocks chores throughout) or away (stops blocking when I get
    /// home); nil: back to the guess from its location and title.
    func markEvent(_ key: String, away: Bool?) async {
        await call("app_busy_mark", ["p_key": key, "p_away": away.map { $0 as Any } ?? NSNull()])
    }

    /// A refresh if the last one is over 15 min old (the Log Event action calls it, so the shared list stays current).
    func refreshIfStale() async {
        if loadedAt.map({ Date().timeIntervalSince($0) > 900 }) ?? true { await refresh() }
    }

    private func call(_ rpc: String, _ body: [String: Any]) async {
        guard Store.shared.creds.isComplete else { return }
        do {
            let data = try await api.rpc(rpc, json: body)
            let r = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
            apply(r)
            if r["plan"] != nil { try? data.write(to: Chores.cacheURL, options: .atomic) }
            error = nil
            stale = false
            await syncReminders()
        } catch {
            // keep what's on screen (or the cached copy) and say how old it is, instead of an empty list
            stale = loadedAt != nil
            self.error = APIError.describe(error)
        }
    }

    /// The last good app_chores answer on disk: shown at launch until the first refresh, and kept when one fails
    /// (2026-11-30: a statement timeout left Tasks empty with a raw database error).
    @Published var stale = false
    private static var cacheURL: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("chores.json")
    }

    init() {
        if let data = try? Data(contentsOf: Chores.cacheURL),
           let r = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            apply(r)
            loadedAt = (try? FileManager.default.attributesOfItem(atPath: Chores.cacheURL.path)[.modificationDate]) as? Date
            stale = true
        }
    }

    private func apply(_ r: [String: Any]) {
        let plan = r["plan"] as? [String: Any] ?? [:]
        days = ((plan["days"] as? [[String: Any]]) ?? []).compactMap { d in
            guard let day = (d["day"] as? String).flatMap(ChoreTime.day) else { return nil }
            return PlanDay(day: day, weekend: d["weekend"] as? Bool ?? false,
                           freeMinutes: (d["free_minutes"] as? NSNumber)?.intValue ?? 0,
                           plannedMinutes: (d["planned_minutes"] as? NSNumber)?.intValue ?? 0,
                           items: ((d["items"] as? [[String: Any]]) ?? []).compactMap(PlanItem.init),
                           blocks: ((d["blocks"] as? [[String: Any]]) ?? []).compactMap(PlanBlock.init))
        }
        holdUntil = ((plan["claim"] as? [String: Any])?["end"] as? String).flatMap(ChoreTime.instant)
        chores = ((r["chores"] as? [[String: Any]]) ?? []).map(Chore.init)
        groups = ((r["groups"] as? [[String: Any]]) ?? []).map(ChoreGroup.init)
        rooms = r["rooms"] as? [String] ?? []
        zones = r["zones"] as? [String] ?? []
        progress = Dictionary(uniqueKeysWithValues: ((r["progress"] as? [String: Any]) ?? [:]).compactMap { k, v in
            Int(k).flatMap { id in GoalProgress(v).map { (id, $0) } }
        })
        doneToday = ((r["done_today"] as? [[String: Any]]) ?? []).compactMap { x in
            guard let n = x["name"] as? String, let at = (x["at"] as? String).flatMap(ChoreTime.instant),
                  let did = (x["id"] as? NSNumber)?.intValue, let cid = (x["chore_id"] as? NSNumber)?.intValue
            else { return nil }
            return DoneChore(doneId: did, choreId: cid, name: n, at: at, how: x["how"] as? String ?? "")
        }
        loadedAt = Date()
    }

    /// Per-calendar include filter for Calendar sync (#445): stores excluded calendar identifiers so every calendar is
    /// included by default (zero setup) while shared or other people's calendars can be unchecked in Settings.
    enum CalendarSyncPrefs {
        static let excludedKey = "excludedCalendarIds"

        static var excludedIds: Set<String> {
            get { Set(UserDefaults.standard.stringArray(forKey: excludedKey) ?? []) }
            set { UserDefaults.standard.set(Array(newValue).sorted(), forKey: excludedKey) }
        }

        static func isIncluded(_ id: String) -> Bool { !excludedIds.contains(id) }

        static func setIncluded(_ id: String, _ on: Bool) {
            var s = excludedIds
            if on { s.remove(id) } else { s.insert(id) }
            excludedIds = s
        }

        static func includedCalendars(in store: EKEventStore) -> [EKCalendar] {
            let ex = excludedIds
            return store.calendars(for: .event).filter { !ex.contains($0.calendarIdentifier) }
        }
    }

    enum CalendarSyncResult: Equatable {
        case synced(Int)
        case cleared
        case denied
        case notConfigured
        case failed(String)
    }

    @discardableResult
    func syncCalendarNow() async -> CalendarSyncResult { await syncCalendar() }

    /// The next 8 days' busy events from included calendars on the phone (not ones marked free), plus the next 30 days'
    /// all-day events (trips, days off; often marked free) with all_day true: the server keeps them out of chore
    /// planning and reads them as planned away days (#445). When every calendar is excluded, sending an empty list to
    /// app_busy intentionally clears server-side source='calendar' busy/away rows so previously synced excluded events
    /// do not linger (#1951).
    @discardableResult
    private func syncCalendar() async -> CalendarSyncResult {
        if EKEventStore.authorizationStatus(for: .event) == .notDetermined {
            do {
                _ = try await calendar.requestFullAccessToEvents()
            } catch {
                return .failed(error.localizedDescription)
            }
        }
        guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else { return .denied }
        guard Store.shared.creds.isComplete else { return .notConfigured }
        let from = Calendar.current.startOfDay(for: Date())
        let timedTo = from.addingTimeInterval(8 * 86400)
        let to = from.addingTimeInterval(30 * 86400)
        let excluded = CalendarSyncPrefs.excludedIds
        let events: [EKEvent]
        var allExcluded = false
        if excluded.isEmpty {
            events = calendar.events(matching: calendar.predicateForEvents(withStart: from, end: to, calendars: nil))
        } else {
            let cals = CalendarSyncPrefs.includedCalendars(in: calendar)
            allExcluded = cals.isEmpty
            events = cals.isEmpty ? [] : calendar.events(matching: calendar.predicateForEvents(withStart: from, end: to, calendars: cals))
        }
        let blocks: [[String: Any]] = events
            .filter { $0.isAllDay || ($0.availability != .free && $0.startDate < timedTo) }
            .map { e -> [String: Any] in
                ["start": Fmt.iso(e.startDate), "end": Fmt.iso(e.endDate), "title": e.title ?? "",
                 "location": e.location ?? "", "key": e.calendarItemIdentifier, "all_day": e.isAllDay]
            }
        do {
            _ = try await api.rpc("app_busy", json: ["p_from": Fmt.iso(from), "p_to": Fmt.iso(to), "p_blocks": blocks])
            return allExcluded ? .cleared : .synced(blocks.count)
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    // MARK: the shared Reminders list

    private var syncingReminders = false

    /// The Reminders list "Chores" (made in the default reminders account, iCloud, the first time; share it from the
    /// Reminders app): the next `listDays` days of the plan, one reminder per chore and day, titled with its planned
    /// time and room, in plan order, without due dates (no alerts). Each carries personallog://chore/<id>/<day>, so a
    /// reminder checked off there (by anyone the list is shared with) marks the chore done here, once; ones no longer
    /// in the plan are removed, completed ones after 3 days.
    private func syncReminders(listDays: Int = 3) async {
        guard !syncingReminders else { return }
        syncingReminders = true
        defer { syncingReminders = false }
        if EKEventStore.authorizationStatus(for: .reminder) == .notDetermined {
            _ = try? await calendar.requestFullAccessToReminders()
        }
        guard EKEventStore.authorizationStatus(for: .reminder) == .fullAccess, let list = choresList() else { return }

        var reported = Set(UserDefaults.standard.stringArray(forKey: "choreRemindersDone") ?? [])
        var open: [String: EKReminder] = [:]
        var doneIds = Set<Int>()
        for r in await reminders(in: list) {
            guard let url = r.url, url.scheme == "personallog", url.host == "chore" else { continue }
            let key = url.absoluteString
            if r.isCompleted {
                if !reported.contains(key), url.pathComponents.count > 1, let id = Int(url.pathComponents[1]) {
                    doneIds.insert(id)
                    reported.insert(key)
                }
                if let c = r.completionDate, Date().timeIntervalSince(c) > 3 * 86400 { try? calendar.remove(r, commit: false) }
            } else {
                open[key] = r
            }
        }
        UserDefaults.standard.set(Array(reported.suffix(300)), forKey: "choreRemindersDone")
        for id in doneIds {   // checked off in the shared list: done (and the plan reloaded)
            if let data = try? await api.rpc("app_chore_action", json: ["p_id": id, "p_action": "done"]) {
                apply((try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:])
            }
        }

        var wanted: [(key: String, title: String, notes: String)] = []
        for d in days.prefix(listDays) {
            let today = Calendar.current.isDateInToday(d.day)
            for it in d.items {
                let key = "personallog://chore/\(it.choreId)/\(ChoreTime.dayString(d.day))"
                guard !wanted.contains(where: { $0.key == key }) else { continue }
                let when = (today ? "" : d.day.formatted(.dateTime.weekday(.abbreviated)) + " ")
                    + it.start.formatted(date: .omitted, time: .shortened)
                wanted.append((key, "\(when) · \(it.name)" + (it.room.map { $0.isEmpty ? "" : " (\($0))" } ?? ""),
                               "\(it.minutes) min" + (it.priority == "must" ? ", must do" : "")))
            }
        }
        for (key, r) in open where !wanted.contains(where: { $0.key == key }) { try? calendar.remove(r, commit: false) }
        for w in wanted {
            if let r = open[w.key] {
                if r.title != w.title || r.notes != w.notes {
                    r.title = w.title
                    r.notes = w.notes
                    try? calendar.save(r, commit: false)
                }
            } else {
                let r = EKReminder(eventStore: calendar)
                r.calendar = list
                r.title = w.title
                r.notes = w.notes
                r.url = URL(string: w.key)
                try? calendar.save(r, commit: false)
            }
        }
        try? calendar.commit()
    }

    private func choresList() -> EKCalendar? {
        let d = UserDefaults.standard
        if let id = d.string(forKey: "choresListId"), let c = calendar.calendar(withIdentifier: id) { return c }
        if let c = calendar.calendars(for: .reminder).first(where: { $0.title == "Chores" }) {
            d.set(c.calendarIdentifier, forKey: "choresListId")
            return c
        }
        guard let source = calendar.defaultCalendarForNewReminders()?.source else { return nil }
        let c = EKCalendar(for: .reminder, eventStore: calendar)
        c.title = "Chores"
        c.source = source
        guard (try? calendar.saveCalendar(c, commit: true)) != nil else { return nil }
        d.set(c.calendarIdentifier, forKey: "choresListId")
        return c
    }

    private func reminders(in list: EKCalendar) async -> [EKReminder] {
        await withCheckedContinuation { cont in
            calendar.fetchReminders(matching: calendar.predicateForReminders(in: [list])) { cont.resume(returning: $0 ?? []) }
        }
    }
}

/// Today's plan (what's next, in order, with Done / later / tomorrow), a "need N min first" hold, and the next days.
struct ChoresView: View {
    @EnvironmentObject var store: Store
    @StateObject private var chores = Chores.shared
    @State private var mediaToRate = 0   // titles watched / games played and not rated (MediaToRateView)
    @State private var editing: Chore?
    @State private var editingGroup: ChoreGroup?
    @State private var measuring: Chore?   // a task with numbers to enter (ChoreMeasureView)
    @State private var askAI = false
    @State private var morningSettings = false
    @State private var path = NavigationPath()   // a food goal's task pushes the food page by value: an isPresented push
                                                 // misroutes its own value links (Today / calories reopened the same page)
    @State private var effects: [String: EffectInfo] = [:]   // chore name -> its effect badge (app_entity_badges)
    @State private var effectOpen: EffectTarget?
    @AppStorage("tasksEarlierOpenDay") private var earlierOpenDay = ""   // the day "Earlier today" was opened: collapsed each new day

    var body: some View {
        NavigationStack(path: $path) {
            List {
                if let e = chores.error {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(e).font(.footnote).foregroundStyle(chores.stale ? Color.orange : Color.red)
                        if chores.stale, let t = chores.loadedAt {
                            Text("Showing the chores as of \(t.formatted(date: .omitted, time: .shortened)).")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        Button("Try again") { Task { await chores.refresh() } }.font(.footnote)
                    }
                }
                Section {
                    if !chores.morning.photosDoneToday {
                        Button { chores.showMorningPhotos = true } label: {
                            Label("Take the morning photos", systemImage: "camera.fill")
                        }
                    }
                    Button { morningSettings = true } label: {
                        LabeledContent("Wake up", value: chores.morning.fromHomeAssistant
                                       ? (chores.morning.upcoming.isEmpty ? "from Home Assistant" : chores.morning.upcoming)
                                       : "\(chores.morning.weekday) weekdays, \(chores.morning.weekend) weekends")
                    }
                } header: { Text("Morning") } footer: {
                    Text(chores.morning.alarmOn
                         ? "An alarm every \(chores.morning.everyMinutes) min until the morning photos are taken."
                         : "The wake alarm is off.")
                }
                holdSection
                if !chores.stuck.isEmpty { stuckSection }
                NotifyHeldRow()   // the shared notification budget: "Quiet: N held" (NotifyBudgetView.swift)
                if mediaToRate > 0 {
                    Section {
                        NavigationLink { MediaToRateView() } label: {
                            LabeledContent {
                                Text("\(mediaToRate)")
                            } label: {
                                Label("Media to rate", systemImage: "star.leadinghalf.filled")
                            }
                        }
                    } footer: { Text("What you've watched or played and haven't rated, \(MediaToRateView.batch) at a time.") }
                }
                if chores.days.first != nil || !chores.doneToday.isEmpty {
                    let today = chores.days.first
                    Section {
                        // done and planned in one time order, a thin "now" line between them;
                        // what's over (done, finished blocks) folds into one row, missed ones stay out
                        let rows = Self.todayRows(today?.rows ?? [], done: chores.doneToday)
                        let fold = Self.earlierFold(rows)
                        if !fold.ids.isEmpty { earlierRow(fold) }
                        ForEach(rows.filter { earlierOpen || !fold.ids.contains($0.id) }) { r in
                            switch r {
                            case .plan(let p): planRow(p, today: true)
                            case .done(let d): doneRow(d)
                            case .now(let t): nowDivider(t)
                            }
                        }
                        if today?.items.isEmpty ?? true {
                            Text(chores.doneToday.isEmpty ? "Nothing left today" : "Nothing left today: all done")
                                .foregroundStyle(.secondary)
                        }
                    } header: {
                        HStack {
                            Text("Today")
                            Spacer()
                            // the whole day in order (places, rooms, logs, media): History's film view
                            NavigationLink(value: EntityRoute.day(Calendar.current.startOfDay(for: Date()))) {
                                Label("Day timeline", systemImage: "film").font(.caption)
                            }
                        }
                    } footer: {
                        VStack(alignment: .leading, spacing: 4) {
                            if let today {
                                Text(Self.freeLine(planned: today.plannedMinutes, free: today.freeMinutes, suffix: " planned"))
                            }
                            if !chores.doneToday.isEmpty {
                                Text("Swipe or hold a done one that isn't: it goes back on the plan; its sensor won't mark it again from the same reading.")
                            }
                        }
                    }
                }
                ForEach(chores.days.dropFirst()) { d in
                    if !d.items.isEmpty || !d.blocks.isEmpty {
                        Section {
                            ForEach(d.rows) { r in planRow(r, today: false) }
                        } header: {
                            Text(d.day.formatted(.dateTime.weekday(.wide).month().day()))
                        } footer: {
                            Text(Self.freeLine(planned: d.plannedMinutes, free: d.freeMinutes, suffix: ""))
                        }
                    }
                }
            }
            .environment(\.defaultMinListRowHeight, 12)   // the thin "now" line in Today
            .refreshable {
                await chores.refresh(); mediaToRate = await MediaToRateView.titles(store).count
                effects = await EffectInfo.load(store, kind: "chore")
                await NotifyBudget.shared.load(store.creds)
            }
            .navigationTitle("Tasks")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    NavigationLink { ChoreListView() } label: { Image(systemName: "list.bullet") }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { askAI = true } label: { Image(systemName: "sparkles") }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { editing = Chore() } label: { Image(systemName: "plus") }
                }
            }
            .sheet(item: $editing) { c in ChoreEditView(chore: c) }
            .sheet(item: $editingGroup) { g in ChoreGroupEditView(group: g) }
            .sheet(item: $measuring) { c in ChoreMeasureView(choreId: c.id ?? 0, name: c.name) }
            // report pages (metric / pair rows) pushed inside this tab, e.g. from the headband's brain health markers
            .navigationDestination(for: EntityRoute.self) { $0.destination }   // a metric's own page (MetricView), by value
            .navigationDestination(for: Route.self) { route in LogRouteView(route: route) }
            .sheet(isPresented: $askAI) { AskAIView(kind: "chore") { await chores.refresh() } }
            .sheet(isPresented: $morningSettings) { MorningSettingsView() }
            .sheet(isPresented: $chores.countBottles) { BottleCountSheet() }
            .pushPage(item: $effectOpen) { .effect($0) }
            .task {
                // independent calls, together (#3532): the plan, titles to rate, effect badges, the buzz budget
                async let plan: Void = refreshIfStale()
                async let titles = MediaToRateView.titles(store)
                async let badges = EffectInfo.load(store, kind: "chore")
                async let budget: Void = NotifyBudget.shared.load(store.creds)
                mediaToRate = await titles.count
                effects = await badges
                _ = await (plan, budget)
            }
        }
        .pushRoutes($path)   // detail pages pushed by value (pushPage, #252)
    }

    @ViewBuilder
    private var holdSection: some View {
        Section {
            if let until = chores.holdUntil {
                HStack {
                    Label("Holding until \(until.formatted(date: .omitted, time: .shortened))", systemImage: "pause.circle")
                    Spacer()
                    Button("End") { Task { await chores.hold(0) } }
                }
            } else {
                HStack {
                    Text("Need first").foregroundStyle(.secondary)
                    Spacer()
                    ForEach([15, 30, 60], id: \.self) { m in
                        Button("\(m) min") { Task { await chores.hold(m) } }.buttonStyle(.bordered)
                    }
                }
            }
        } footer: {
            Text("A hold moves the plan after it; opening a distracting app ends it.")
        }
    }

    /// Chores in the plan all of the last 7 days and never done (#2260): keep for today, push 2 weeks or drop.
    private var stuckSection: some View {
        Section {
            ForEach(chores.stuck) { s in
                VStack(alignment: .leading, spacing: 6) {
                    Text(s.name)
                    Text(s.line).font(.caption).foregroundStyle(.secondary)
                    HStack {
                        Button("Do today") { Task { await chores.actStale(s.id, "today") } }
                        Button("Push 2 weeks") { Task { await chores.actStale(s.id, "push") } }
                        Button("Drop", role: .destructive) { Task { await chores.actStale(s.id, "drop") } }
                    }
                    .buttonStyle(.bordered).controlSize(.small)
                }
            }
        } header: {
            Text("Stuck in the plan")
        } footer: {
            let total = chores.stuck.reduce(0) { $0 + $1.minutes }
            Text("Planned every day for a week, never done\(total > 0 ? ": \(total) min a day" : ""). Drop switches the task off (All tasks can switch it back on).")
        }
    }

    /// The plan, unless it loaded in the last minute.
    private func refreshIfStale() async {
        if chores.loadedAt == nil || Date().timeIntervalSince(chores.loadedAt!) > 60 { await chores.refresh() }
    }

    @ViewBuilder
    private func planRow(_ r: PlanRow, today: Bool) -> some View {
        switch r {
        case .item(let it): row(it, today: today)
        case .block(let b): blockRow(b)
        case .group(let g, let items): groupRow(g, items, today: today)
        }
    }

    /// Today's list: done chores at their done time, the plan at its times, and "now" between the past and what's next.
    enum TodayRow: Identifiable {
        case plan(PlanRow)
        case done(DoneChore)
        case now(Date)
        var id: String {
            switch self {
            case .plan(let p): return p.id
            case .done(let d): return "d\(d.doneId)"
            case .now: return "now"
            }
        }
        var at: Date {
            switch self {
            case .plan(let p): return p.start
            case .done(let d): return d.at
            case .now(let t): return t
            }
        }
    }

    static func todayRows(_ plan: [PlanRow], done: [DoneChore], now: Date = Date()) -> [TodayRow] {
        let rows = (plan.map { TodayRow.plan($0) } + done.map { TodayRow.done($0) }).sorted { $0.at < $1.at }
        // the line only where there's something on both sides of it
        guard let i = rows.firstIndex(where: { $0.at > now }), i > 0 else { return rows }
        return Array(rows[..<i]) + [.now(now)] + Array(rows[i...])
    }

    /// The past part of Today that folds away: done chores and blocks that have ended, before the "now" line.
    /// A planned item whose time has passed (missed) isn't folded: it still needs doing.
    struct EarlierFold { var ids: Set<String> = []; var done = 0; var missed = 0; var blocks = 0 }

    static func earlierFold(_ rows: [TodayRow], now: Date = Date()) -> EarlierFold {
        var f = EarlierFold()
        for r in rows {
            if case .now = r { break }
            guard r.at <= now else { break }
            switch r {
            case .done: f.ids.insert(r.id); f.done += 1
            case .plan(.block(let b)):
                if let e = b.end, e <= now { f.ids.insert(r.id); f.blocks += 1 }
            case .plan: f.missed += 1
            case .now: break
            }
        }
        return f
    }

    private var earlierOpen: Bool { earlierOpenDay == Self.dayKey(Date()) }
    private static func dayKey(_ d: Date) -> String { ISO8601DateFormatter.string(from: d, timeZone: .current, formatOptions: [.withFullDate]) }

    static func earlierLabel(_ f: EarlierFold) -> String {
        var parts = ["Earlier today"]
        if f.done > 0 { parts.append("\(f.done) done") } else if f.blocks > 0 { parts.append("\(f.blocks) past") }
        if f.missed > 0 { parts.append("\(f.missed) missed") }
        return parts.joined(separator: " · ")
    }

    /// "Earlier today · 8 done · 1 missed": taps open / close the past rows in place.
    private func earlierRow(_ f: EarlierFold) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.25)) { earlierOpenDay = earlierOpen ? "" : Self.dayKey(Date()) }
        } label: {
            HStack {
                Text(Self.earlierLabel(f))
                    .font(.subheadline).foregroundStyle(.secondary)
                Spacer()
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                    .rotationEffect(.degrees(earlierOpen ? 90 : 0))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint(earlierOpen ? "Hides the earlier tasks" : "Shows the earlier tasks")
    }

    /// A done chore in Today: checked, muted, its done time ("· auto" when a sensor / photo / scan marked it).
    private func doneRow(_ d: DoneChore) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(d.at.formatted(date: .omitted, time: .shortened))
                .font(.subheadline.monospacedDigit()).frame(width: 72, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(d.name) + Text(d.how == "tap" ? "" : " · auto").font(.caption)
                if let p = chores.progress[d.choreId] { Text(p.text).font(.caption.monospacedDigit()) }
            }
            Spacer()
            Image(systemName: "checkmark.circle.fill").font(.title2).foregroundStyle(.green)
        }
        .foregroundStyle(.secondary)
        .swipeActions {
            Button("Not done") { Task { await chores.undo(d) } }.tint(.orange)
        }
        .contextMenu {
            Button("Not done", systemImage: "arrow.uturn.backward") { Task { await chores.undo(d) } }
        }
    }

    private func nowDivider(_ t: Date) -> some View {
        HStack(spacing: 6) {
            Text("Now").font(.caption2.weight(.semibold))
            Rectangle().frame(height: 1)
        }
        .foregroundStyle(.red)
        .listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20))
        .frame(height: 10)
    }

    /// "14 of 90 free min planned"; with no free time left (late, or the day is over) not "14 of 0".
    static func freeLine(planned: Int, free: Int, suffix: String) -> String {
        if free > 0 { return "\(planned) of \(free) free min\(suffix)" }
        return planned > 0 ? "\(planned) min planned, no free time left" : "No free time left"
    }

    /// What the plan works around: gray, with its time span.
    private func blockRow(_ b: PlanBlock) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(b.start.formatted(date: .omitted, time: .shortened))
                .font(.subheadline.monospacedDigit()).frame(width: 72, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Label(b.label, systemImage: b.icon)
                if b.kind == "busy" {
                    Text(b.cutHome ? "Away, ended when you got home" : b.away ? "Away: stops blocking once you're home"
                         : "At home: blocks tasks throughout").font(.caption2)
                }
            }
            Spacer()
            Text(b.end.map { "until " + $0.formatted(date: .omitted, time: .shortened) } ?? "now")
                .font(.caption)
        }
        .foregroundStyle(.secondary)
        .contextMenu {
            if b.kind == "busy", let key = b.key {
                Button("At home (blocks tasks)", systemImage: "house") { Task { await chores.markEvent(key, away: false) } }
                Button("Away (stops when I'm home)", systemImage: "car") { Task { await chores.markEvent(key, away: true) } }
                Button("Guess from the location", systemImage: "wand.and.stars") { Task { await chores.markEvent(key, away: nil) } }
            }
        }
    }

    /// A group as one card: its name, how many of its tasks are done, Done-all / later / tomorrow for the open ones,
    /// and each task under it (done ones checked, "auto" when its sensor / photo / scan marked it).
    @ViewBuilder
    private func groupRow(_ gid: Int, _ items: [PlanItem], today: Bool) -> some View {
        let group = chores.groups.first { $0.id == gid }
        let byId = Dictionary(chores.chores.compactMap { c in c.id.map { ($0, c) } }, uniquingKeysWith: { a, _ in a })
        let memberIds = (group?.members ?? items.map(\.choreId)).filter { byId[$0]?.active ?? true }
        let open = Set(group?.pending ?? items.map(\.choreId))
        let doneCount = memberIds.filter { !open.contains($0) }.count
        let start = items.first?.start ?? Date()
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(start.formatted(date: .omitted, time: .shortened))
                    .font(.subheadline.monospacedDigit()).foregroundStyle(.secondary).frame(width: 72, alignment: .leading)
                VStack(alignment: .leading, spacing: 2) {
                    Label(group?.name ?? "Group", systemImage: "square.stack").fontWeight(.semibold)
                    HStack(spacing: 6) {
                        Text("\(doneCount) of \(memberIds.count) done")
                        Text("\(items.reduce(0) { $0 + $1.minutes }) min")
                        if let r = items.first?.room, !r.isEmpty { Text(r) }
                        if items.contains(where: { $0.moved }) { Text("moved").foregroundStyle(.orange) }
                        if items.contains(where: { $0.reason == "overdue" }) { Text("overdue").foregroundStyle(.red) }
                    }
                    .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if today {
                    Button { Task { await chores.actGroup(gid, "done") } } label: {
                        Image(systemName: "checkmark.circle").font(.title2)
                    }
                    .buttonStyle(.borderless)
                }
            }
            ForEach(memberIds, id: \.self) { cid in
                memberRow(cid, chore: byId[cid], planned: items.first { $0.choreId == cid }, isDone: !open.contains(cid),
                          today: today)
            }
            if let facts = group?.factsLines, !facts.isEmpty { groupFacts(facts) }
        }
        .swipeActions(edge: .trailing) {
            Button("Tomorrow") { Task { await chores.actGroup(gid, "tomorrow") } }.tint(.indigo)
            Button("1 h") { Task { await chores.actGroup(gid, "later", minutes: 60) } }.tint(.orange)
        }
        .swipeActions(edge: .leading) {
            Button("All done") { Task { await chores.actGroup(gid, "done") } }.tint(.green)
        }
        .contextMenu {
            Button("All done") { Task { await chores.actGroup(gid, "done") } }
            Button("In 1 hour") { Task { await chores.actGroup(gid, "later", minutes: 60) } }
            Button("In 3 hours") { Task { await chores.actGroup(gid, "later", minutes: 180) } }
            Button("Tomorrow") { Task { await chores.actGroup(gid, "tomorrow") } }
            if let group { Button("Edit group…") { editingGroup = group } }
        }
    }

    /// The group's numbers (routine.group_facts), e.g. the Longevity checkup's VO2max in METs and days at 7k+ steps.
    private func groupFacts(_ facts: [String]) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(facts, id: \.self) { f in
                Label { Text(f).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: "heart.text.square") }
            }
        }
        .font(.caption2).foregroundStyle(.secondary).padding(.leading, 80)
    }

    /// One task under its group: a check when done (and "auto" when a rule marked it), else a circle to mark it done.
    private func memberRow(_ cid: Int, chore c: Chore?, planned: PlanItem?, isDone: Bool, today: Bool) -> some View {
        let how = chores.doneToday.last { $0.choreId == cid }?.how
        let numbers = c?.hasMeasures == true
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            if isDone {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            } else if today, planned != nil {
                Button {
                    if numbers { measuring = c } else { Task { await chores.act(cid, "done") } }
                } label: { Image(systemName: numbers ? "number.circle" : "circle") }
                    .buttonStyle(.borderless)
            } else {
                Image(systemName: "circle").foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(c?.name ?? planned?.name ?? "Task").foregroundStyle(isDone ? Color.secondary : Color.primary)
                Text(memberDetail(c, planned: planned, isDone: isDone, how: how, today: today))
                    .font(.caption2).foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
            .onTapGesture { if numbers { measuring = c } }
            Spacer()
            if !isDone && ChoresView.opensEEG(c) {
                // the brain check / behavior task run from the EEG screen: one tap to get there
                Button { path.append(EntityRoute.eeg) } label: {   // by value: an isPresented push misroutes EEGView's own links (#447)
                    Text("Start").font(.caption.weight(.semibold))
                }
                .buttonStyle(.borderless)
            }
        }
        .padding(.leading, 80)
    }

    /// a task done by the EEG screen's brain check or behavior task (done_trigger brain_check / behavior_task)
    static func opensEEG(_ c: Chore?) -> Bool {
        guard let leaves = c?.done?.leaves else { return false }
        return leaves.contains { $0.kind == "brain_check" || $0.kind == "behavior_task" }
    }

    /// "4 min · marks itself done" / "done 8:12 AM · auto" / "Sat 10:00 AM"
    private func memberDetail(_ c: Chore?, planned: PlanItem?, isDone: Bool, how: String?, today: Bool) -> String {
        if isDone {
            var when = ""
            if let d = c?.lastDone {
                when = Calendar.current.isDateInToday(d) ? d.formatted(date: .omitted, time: .shortened)
                    : d.formatted(.dateTime.weekday(.abbreviated))
            }
            let auto: String = (how != nil && how != "tap") ? " · auto" : ""
            return (when.isEmpty ? "done" : "done " + when) + auto
        }
        var parts = ["\(planned?.minutes ?? c?.minutes ?? 0) min"]
        if let p = planned {
            if !today { parts.append(p.start.formatted(date: .omitted, time: .shortened)) }
        } else {
            parts.append("planned another day")
        }
        if c?.done != nil { parts.append("marks itself done") }
        if c?.hasMeasures == true { parts.append("tap to enter the numbers") }
        return parts.joined(separator: " · ")
    }

    private func row(_ it: PlanItem, today: Bool) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(it.start.formatted(date: .omitted, time: .shortened))
                .font(.subheadline.monospacedDigit()).foregroundStyle(.secondary).frame(width: 72, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(it.name).fontWeight(it.priority == "must" ? .semibold : .regular)
                    // its best option for my goal outcomes (do it, earlier, later...); tap: every option, what each helps and hurts
                    if let e = effects[it.name], e.badge, e.action != nil {   // (#3130) only a lean past 0.5 sd
                        EffectBadge(info: e, showAction: true)
                            .onTapGesture { effectOpen = EffectTarget(kind: "chore", key: it.name, title: it.name) }
                    }
                }
                HStack(spacing: 6) {
                    Text("\(it.minutes) min" + (it.waitMinutes > 0 ? ", then \(it.waitMinutes) min wait" : "")
                         + (it.waitMinutes > 0 ? (it.ready.map { ", done \($0.formatted(date: .omitted, time: .shortened))" } ?? "") : ""))
                    if let r = it.room, !r.isEmpty { Text(r) }
                    if it.late { Text("late").foregroundStyle(.orange) }
                    if it.moved { Text("moved").foregroundStyle(.orange) }
                    if it.reason == "overdue" { Text("overdue").foregroundStyle(.red) }
                    if it.overdueDays > 0 { Text("\(it.overdueDays) \(it.overdueDays == 1 ? "day" : "days") overdue").foregroundStyle(.red) }
                }
                .font(.caption).foregroundStyle(.secondary)
                // follows another (dry after wash): when that one's wait is over, so it's clear when to move it on
                if let f = it.readyFrom, let a = it.after {
                    Text(f > Date() ? "\(a) done at \(f.formatted(date: .omitted, time: .shortened))"
                                    : "Ready since \(f.formatted(date: .omitted, time: .shortened)) (\(a.lowercased()) done)")
                        .font(.caption).foregroundStyle(f > Date() ? Color.secondary : Color.green)
                }
                if let n = it.note, !n.isEmpty {
                    // with tappable options, the note's own "Options: ..." line is left out
                    Text(it.options.isEmpty || !today ? n : String(n.split(separator: "\n").first ?? ""))
                        .font(.caption).foregroundStyle(.secondary)
                }
                if today, !it.options.isEmpty {
                    Text("Tap the one you did:").font(.caption).foregroundStyle(.secondary)
                    ForEach(it.options) { o in
                        Button { Task { await chores.pick(o) } } label: {
                            Label(o.text, systemImage: "circle").font(.caption).multilineTextAlignment(.leading)
                        }
                        .buttonStyle(.borderless)
                    }
                }
                if today, it.reason == "count", it.overdueDays >= 7 { doneAlready(it) }
                if today, let p = chores.progress[it.choreId] { GoalBar(p: p) }
            }
            .contentShape(Rectangle())
            .onTapGesture {
                if let c = measureChore(it.choreId) { measuring = c }
                else if today, chores.progress[it.choreId]?.isFood == true { path.append(EntityRoute.food) }
            }
            Spacer()
            if today {
                Button {
                    if let c = measureChore(it.choreId) { measuring = c } else { Task { await chores.act(it.choreId, "done") } }
                } label: {
                    Image(systemName: measureChore(it.choreId) != nil ? "number.circle" : "checkmark.circle").font(.title2)
                }
                .buttonStyle(.borderless)
            }
        }
        .swipeActions(edge: .trailing) {
            Button("Tomorrow") { Task { await chores.act(it.choreId, "tomorrow") } }.tint(.indigo)
            Button("1 h") { Task { await chores.act(it.choreId, "later", minutes: 60) } }.tint(.orange)
        }
        .swipeActions(edge: .leading) {
            Button("Done") { Task { await chores.act(it.choreId, "done") } }.tint(.green)
        }
        .contextMenu {
            Button("Done") { Task { await chores.act(it.choreId, "done") } }
            Button("In 1 hour") { Task { await chores.act(it.choreId, "later", minutes: 60) } }
            Button("In 3 hours") { Task { await chores.act(it.choreId, "later", minutes: 180) } }
            Button("Tomorrow") { Task { await chores.act(it.choreId, "tomorrow") } }
            if let c = measureChore(it.choreId) { Button("Enter numbers…") { measuring = c } }
            if let c = chores.chores.first(where: { $0.id == it.choreId }) {
                Button("Edit…") { editing = c }
            }
        }
    }

    /// A count chore a week or more overdue (the supplement box) asks once whether it was done and the tap skipped
    /// (#3586): Done back on its due day, Done today, or Not yet (asks again in 3 days if still due).
    private func doneAlready(_ it: PlanItem) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Done already?").font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 12) {
                if let d = it.dueSince, let noon = Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: d) {
                    Button("Yes, around \(d.formatted(.dateTime.month(.abbreviated).day()))") {
                        Task { await chores.act(it.choreId, "done_at", until: noon) }
                    }
                }
                Button("Yes, today") { Task { await chores.act(it.choreId, "done") } }
                Button("Not yet") { Task { await chores.act(it.choreId, "until", until: Date().addingTimeInterval(3 * 86400)) } }
            }
            .font(.caption).buttonStyle(.borderless)
        }
    }

    /// The task, when it records numbers.
    private func measureChore(_ id: Int) -> Chore? {
        chores.chores.first { $0.id == id && $0.hasMeasures }
    }
}

/// Every chore, by room, to edit or add.
struct ChoreListView: View {
    @ObservedObject private var chores = Chores.shared
    @State private var editing: Chore?
    @State private var editingGroup: ChoreGroup?

    var body: some View {
        List {
            if !chores.someday.isEmpty {
                // one-offs 14+ days past due, out of the day plan while Labs chore_someday is on (#2260)
                Section {
                    ForEach(chores.someday) { s in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(s.name)
                                Text(s.line).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Menu {
                                Button("Do today", systemImage: "sun.max") { Task { await chores.actStale(s.id, "today") } }
                                Button("Push 2 weeks", systemImage: "calendar.badge.clock") { Task { await chores.actStale(s.id, "push") } }
                                Button("Drop", systemImage: "xmark.circle", role: .destructive) { Task { await chores.actStale(s.id, "drop") } }
                                if let c = chores.chores.first(where: { $0.id == s.id }) {
                                    Button("Edit", systemImage: "pencil") { editing = c }
                                }
                            } label: { Image(systemName: "ellipsis.circle") }
                        }
                    }
                } header: { Text("Someday") } footer: {
                    Text("One-off tasks two weeks past due stay off the day plan until you pick one for today, set a new due date or drop it.")
                }
            }
            Section {
                if chores.groups.isEmpty { Text("No groups yet").foregroundStyle(.secondary) }
                ForEach(chores.groups) { g in
                    Button { editingGroup = g } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Label(g.name, systemImage: "square.stack").foregroundStyle(g.active ? Color.primary : Color.secondary)
                            Text(groupLine(g)).font(.caption).foregroundStyle(.secondary)
                            ForEach(g.factsLines, id: \.self) { f in
                                Text(f).font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
            } header: { Text("Groups") } footer: {
                Text("A group's tasks are due together on its schedule, in order; each can still be done on its own.")
            }
            let rooms = Array(Set(chores.chores.map(\.room))).sorted { ($0.isEmpty ? "~" : $0) < ($1.isEmpty ? "~" : $1) }
            ForEach(rooms, id: \.self) { room in
                Section(room.isEmpty ? "Anywhere" : room) {
                    ForEach(chores.chores.filter { $0.room == room }) { c in
                        Button { editing = c } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack {
                                    Text(c.name).foregroundStyle(c.active ? Color.primary : Color.secondary)
                                    if c.isSensor { Image(systemName: "sensor").font(.caption).foregroundStyle(.secondary) }
                                }
                                Text(taskLine(c))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("All tasks")
        .task { await chores.loadStale() }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("New task", systemImage: "checklist") { editing = Chore() }
                    Button("New group", systemImage: "square.stack") { editingGroup = ChoreGroup() }
                } label: { Image(systemName: "plus") }
            }
        }
        .sheet(item: $editing) { c in ChoreEditView(chore: c) }
        .sheet(item: $editingGroup) { g in ChoreGroupEditView(group: g) }
    }

    /// "in Longevity checkup · 4 min · done 3 days ago" / "weekly · 10 min"
    private func taskLine(_ c: Chore) -> String {
        var first: String = c.schedule
        if let gid = c.groupId, let g = chores.groups.first(where: { $0.id == gid }) { first = "in " + g.name }
        var parts: [String] = [first, "\(c.minutes) min"]
        if let l = c.lastDone { parts.append("done " + Fmt.ago(l)) }
        return parts.joined(separator: " · ")
    }

    /// "once a week, Sat or Sun · 2 tasks · next Sat" / "done Sun"
    private func groupLine(_ g: ChoreGroup) -> String {
        let n = g.members.count
        var parts = [g.schedule, "\(n) task" + (n == 1 ? "" : "s")]
        if let d = g.dueFrom { parts.append("next " + d.formatted(.dateTime.weekday(.abbreviated).month().day())) }
        if let l = g.lastComplete { parts.append("all done " + Fmt.ago(l)) }
        if !g.active { parts.append("off") }
        return parts.joined(separator: " · ")
    }
}

/// Add or edit a chore. A sensor chore keeps its trigger: only where, how long, priority and on / off change.
struct ChoreEditView: View {
    @ObservedObject private var chores = Chores.shared
    @Environment(\.dismiss) private var dismiss
    @State var chore: Chore
    @State private var mode = "every"     // every | weekdays | once
    @State private var hasAfter = false
    @State private var hasBy = false
    @State private var hasDue = false
    @State private var confirmDelete = false
    @State private var enterNumbers = false
    @State private var effectOpen: EffectTarget?   // what the task does for the goal outcomes (EntityEffectSheet)

    private let weekdayNames = [(1, "M"), (2, "T"), (3, "W"), (4, "T"), (5, "F"), (6, "S"), (7, "S")]

    var body: some View {
        OwnStack {
            Form {
                Section {
                    TextField("Name", text: $chore.name)
                    HStack {
                        TextField("Zone", text: $chore.room)
                        Menu {   // the home's zones, then the places outside it already used (gym, outside...)
                            ForEach(chores.zones + Array(Set(chores.rooms).subtracting(chores.zones)).sorted(),
                                    id: \.self) { r in Button(r) { chore.room = r } }
                        } label: { Image(systemName: "chevron.down.circle") }
                    }
                    Stepper("\(chore.minutes) min active", value: $chore.minutes, in: 1...240, step: chore.minutes < 10 ? 1 : 5)
                    Stepper(chore.waitMinutes == 0 ? "No wait after" : "Then \(chore.waitMinutes) min wait (free meanwhile)",
                            value: $chore.waitMinutes, in: 0...480, step: 5)
                    Picker("Priority", selection: $chore.priority) {
                        Text("Must").tag("must")
                        Text("Normal").tag("normal")
                        Text("Low").tag("low")
                    }
                }
                if !chores.groups.isEmpty || chore.groupId != nil {
                    Section {
                        Picker("Group", selection: $chore.groupId) {
                            Text("None").tag(Int?.none)
                            ForEach(chores.groups) { g in Text(g.name).tag(g.id) }
                        }
                    } footer: {
                        if chore.groupId != nil { Text("Due with the group's other tasks, on its schedule.") }
                    }
                }
                if let g = chores.groups.first(where: { $0.id != nil && $0.id == chore.groupId }), g.active {
                    Section("How often") { Text("With \(g.name): \(g.schedule)").foregroundStyle(.secondary) }
                } else if chore.triggerFixed {
                    Section("Due") { Text(chore.schedule).foregroundStyle(.secondary) }
                } else {
                    Section {
                        Picker("Repeat", selection: $mode) {
                            Text("Every").tag("every")
                            Text("Weekdays").tag("weekdays")
                            Text("Once").tag("once")
                            Text("When").tag("sensor")
                        }
                        .pickerStyle(.segmented)
                        switch mode {
                        case "sensor":
                            ConditionEditor(cond: $chore.due)
                        case "every":
                            Stepper(chore.everyDays.map { $0 == 1 ? "Daily" : "Every \(Fmt.amount($0)) days" } ?? "Every day",
                                    value: Binding(get: { chore.everyDays ?? 1 }, set: { chore.everyDays = $0 }), in: 1...180, step: 1)
                        case "weekdays":
                            HStack {
                                ForEach(weekdayNames, id: \.0) { d in
                                    let on = chore.weekdays.contains(d.0)
                                    Button(d.1) {
                                        if on { chore.weekdays.removeAll { $0 == d.0 } } else { chore.weekdays.append(d.0) }
                                    }
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 6)
                                    .background(on ? Color.accentColor : Color(.secondarySystemBackground), in: Circle())
                                    .foregroundStyle(on ? Color.white : Color.primary)
                                    .buttonStyle(.plain)
                                }
                            }
                            Toggle("Just one of these days a week", isOn: Binding(get: { chore.everyDays != nil },
                                                                                  set: { chore.everyDays = $0 ? 7 : nil }))
                        default:
                            Toggle("By a date", isOn: $hasDue)
                            if hasDue {
                                DatePicker("Due", selection: Binding(get: { chore.dueDate ?? Date() }, set: { chore.dueDate = $0 }),
                                           displayedComponents: .date)
                            }
                        }
                    } header: { Text("How often") } footer: {
                        if mode == "sensor" { Text("Due whenever these hold, e.g. humidifier water below 20, or PM2.5 above 35 for 10 min.") }
                    }
                }
                Section {
                    Toggle("At a time", isOn: $hasAfter)
                    if hasAfter {
                        DatePicker("After", selection: Binding(get: { ChoreTime.clock(chore.afterTime) },
                                                               set: { chore.afterTime = ChoreTime.hhmm($0) }),
                                   displayedComponents: .hourAndMinute)
                    }
                    ConditionEditor(cond: $chore.start)
                } header: { Text("Not before") } footer: {
                    Text("Today it waits until these hold, e.g. I'm in the kitchen for 5 min, or Shower logged.")
                }
                Section {
                    Toggle("At a time", isOn: $hasBy)
                    if hasBy {
                        DatePicker("By", selection: Binding(get: { ChoreTime.clock(chore.byTime) },
                                                            set: { chore.byTime = ChoreTime.hhmm($0) }),
                                   displayedComponents: .hourAndMinute)
                    }
                    ConditionEditor(cond: $chore.deadline)
                } header: { Text("Deadline") } footer: {
                    Text("Past it once these hold, e.g. I get into bed. A 'must' task past its deadline sets off an alarm; the others only buzz.")
                }
                Section {
                    let others = chores.chores.map(\.name).filter { $0 != chore.name }.sorted()
                    if others.isEmpty { Text("No other tasks yet").foregroundStyle(.secondary) }
                    ForEach(others, id: \.self) { n in
                        Button {
                            if chore.dependsOn.contains(n) { chore.dependsOn.removeAll { $0 == n } } else { chore.dependsOn.append(n) }
                        } label: {
                            HStack {
                                Text(n).foregroundStyle(Color.primary)
                                Spacer()
                                if chore.dependsOn.contains(n) { Image(systemName: "checkmark") }
                            }
                        }
                    }
                } header: { Text("After these (same day)") }
                Section {
                    ConditionEditor(cond: $chore.done)
                    TextField("Or when this event is logged", text: $chore.doneEvent)
                } header: { Text("Done when") } footer: {
                    Text("It happened since the task was due, e.g. the dishwasher door opened, or I was in the bathroom and its humidity rose. Leave empty to tap Done yourself.")
                }
                Section {
                    Toggle("Active", isOn: $chore.active)
                    Toggle("Also when I'm away", isOn: $chore.awayOk)
                    if !chore.isSensor { TextField("Notes", text: $chore.notes, axis: .vertical) }
                }
                if chore.id != nil, chore.hasMeasures {
                    Section {
                        Button { enterNumbers = true } label: {
                            Label("Enter or edit numbers (\(chore.measureCount))", systemImage: "number")
                        }
                    } footer: {
                        Text("Its numbers go to the trends; saving one marks the task done at that time.")
                    }
                }
                if chore.id != nil {
                    // the same effect the Tasks row's badge opens (analysis/out/app_cohesion_2026-12-06.md)
                    Section {
                        Button { effectOpen = EffectTarget(kind: "chore", key: chore.name, title: chore.name) } label: {
                            Label("What it does: helps, hurts, options", systemImage: "arrow.up.arrow.down")
                        }
                    }
                    Section {
                        Button(chore.isSensor ? "Turn off" : "Delete", role: .destructive) { confirmDelete = true }
                    }
                }
            }
            .navigationTitle(chore.id == nil ? "New task" : chore.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        var c = chore
                        if !c.triggerFixed {
                            if mode != "every" && mode != "weekdays" { c.everyDays = nil }   // weekdays + every: one of them
                            if mode != "weekdays" { c.weekdays = [] }
                            if mode != "once" || !hasDue { c.dueDate = nil }
                            if mode != "sensor" { c.due = nil }
                            if mode == "every" && c.everyDays == nil { c.everyDays = 1 }
                        }
                        if !hasAfter { c.afterTime = nil }
                        if !hasBy { c.byTime = nil }
                        Task { await chores.save(c); dismiss() }
                    }
                    .disabled(chore.name.trimmingCharacters(in: .whitespaces).isEmpty
                              || (mode == "sensor" && !chore.triggerFixed && !(chore.due?.isComplete ?? false))
                              || [chore.start, chore.deadline, chore.done].contains { $0 != nil && !($0?.isComplete ?? true) })
                }
            }
            .sheet(isPresented: $enterNumbers) { ChoreMeasureView(choreId: chore.id ?? 0, name: chore.name) }
            .pushPage(item: $effectOpen) { .effect($0) }
            .confirmationDialog("Remove \(chore.name)?", isPresented: $confirmDelete) {
                Button(chore.isSensor ? "Turn off" : "Delete", role: .destructive) {
                    Task { await chores.delete(chore); dismiss() }
                }
            }
            .onAppear {
                mode = chore.due != nil ? "sensor"
                    : !chore.weekdays.isEmpty ? "weekdays" : (chore.everyDays != nil || chore.id == nil) ? "every" : "once"
                hasAfter = chore.afterTime != nil
                hasBy = chore.byTime != nil
                hasDue = chore.dueDate != nil
            }
            .task { await chores.loadSensors() }
        }
        .pushRoutes(nil)   // a sheet: its effect page opens inside it, not on the tab under it
    }
}

/// Every reading a rule can use (public.app_sensors), searchable, with its current value.
struct SensorPicker: View {
    @ObservedObject private var chores = Chores.shared
    @Environment(\.dismiss) private var dismiss
    let pick: (SensorInfo) -> Void
    @State private var search = ""

    var body: some View {
        let shown = chores.sensors.filter {
            search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) || $0.entity.localizedCaseInsensitiveContains(search)
        }
        List(shown) { s in
            Button {
                pick(s)
                dismiss()
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(s.name).foregroundStyle(Color.primary)
                    Text("\(s.reading) · \(s.entity)").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .searchable(text: $search, prompt: "CO2, humidifier, door…")
        .navigationTitle("Sensor")
        .navigationBarTitleDisplayMode(.inline)
        .overlay { if chores.sensors.isEmpty { ProgressView() } }
        .task { await chores.loadSensors() }
    }
}
