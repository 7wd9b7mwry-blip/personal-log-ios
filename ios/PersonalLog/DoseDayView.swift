import SwiftUI

/// Doses by hand: log one (now or a chosen time) or skip one with a reason, for Morning / Night Supplements and each
/// bottle-tracked item (each from events.dose_items). public.app_dose_day shows a day's status per item;
/// public.app_dose_log stores the dose as the same event the pill-bottle sensor makes (source manual; the same dose
/// within the sensor's merge minutes isn't stored twice); public.app_dose_skip records a skip (not a dose: the analysis
/// tells taken, skipped and missed apart) and stops that day's reminder; undo takes it back. "Not all of it…" marks
/// components of a dose not taken that day (public.app_dose_except: e.g. supplements taken while away but not the
/// prescription ones): the food log and the analysis count only the rest.
/// Shown on the Log tab (Supplements: Morning / Night today) and as a screen (every item, any day) from there and Doses.
struct DoseDay: Codable {
    let day: String
    let today: Bool
    @LossyArray var items: [DoseItem]   // a malformed item is left out, not the whole day
    @LossyOptionalArray var confirm: [DoseConfirm]? = nil   // open questions about too-long sensor opens (any day, last 30)
}

/// A bottle / box off its sensor longer than the long-open limit (6 h) isn't logged as a dose (it usually fell); the
/// sensor asks instead (events.dose_confirm): "Supplement box was off its sensor 12:12 PM-11:33 PM. Did you take
/// Night Supplements at 11:33 PM?" Yes logs it at that time, Different time at the one picked, No (or no answer)
/// leaves it not counted. public.app_dose_confirm.
struct DoseConfirm: Codable, Hashable, Identifiable {
    struct Item: Codable, Hashable, Identifiable {
        let name: String
        let at: Date
        let edge: String     // on: the dose the open began; off: the one at the box's return
        let open: Bool       // still to answer (not logged, skipped or answered)
        var id: String { name + "|" + edge }
        var time: String { at.formatted(.dateTime.month(.abbreviated).day().hour().minute()) }
    }

    let id: Int
    let label: String?
    let question: String
    @LossyArray var items: [Item]

    var openItems: [Item] { items.filter(\.open) }
}

struct DoseItem: Codable, Hashable, Identifiable {
    struct Taken: Codable, Hashable, Identifiable {
        let id: Int
        let at: Date
        let source: String?
        let notes: String?
    }

    struct Skip: Codable, Hashable {
        let id: Int
        let reason: String?
        let at: Date
    }

    /// A component of the dose (a supplement / medication taken with it) and whether it was left out that day.
    struct Component: Codable, Hashable, Identifiable {
        let key: String
        let name: String
        let kind: String?
        let except: Bool
        var id: String { key }
    }

    /// One time its sensor (the box / bottle) was lifted that day and for how long (public.app_dose_day 'opens', from
    /// home.state_change): a few seconds is usually a bump or a fall, the dose usually the longer one.
    struct Open: Codable, Hashable, Identifiable {
        let at: Date
        let minutes: Double?
        var id: Date { at }

        /// "15 s", "47 min", "still off"
        var length: String {
            guard let m = minutes else { return "still off" }
            return m < 1 ? "\(Int((m * 60).rounded())) s" : "\(Int(m.rounded())) min"
        }
    }

    let name: String
    let slot: String?        // morning | night (the supplement box), else nil
    @LossyArray var taken: [Taken]
    @LossyOptional var skip: Skip? = nil
    let excepted: [String]?      // component names not taken that day
    @LossyOptionalArray var components: [Component]? = nil
    @LossyOptionalArray var opens: [Open]? = nil   // its sensor's opens that day (to move a dose to the right one)
    let after: String?       // its chore's start time (HH:MM), when it has one
    let status: String       // taken | skipped | asked | due | later | missed | none

    var id: String { name }

    enum CodingKeys: String, CodingKey {
        case name, slot, taken, skip, components, opens, after, status
        case excepted = "except"
    }

    /// " · not A, B" when components were left out.
    var exceptText: String {
        guard let e = excepted, !e.isEmpty else { return "" }
        return " · not " + e.joined(separator: ", ")
    }

    /// Morning / Night on the Log tab, the event name elsewhere.
    var short: String { slot == "morning" ? "Morning" : slot == "night" ? "Night" : name }

    func statusText(times: Bool) -> String {
        switch status {
        case "taken":
            guard times else { return "Taken" + exceptText }
            let when = taken.map { $0.at.formatted(date: .omitted, time: .shortened) + " · " + Self.sourceName($0.source) }
            return "Taken " + when.joined(separator: ", ") + exceptText
        case "skipped":
            return "Skipped" + (skip?.reason.map { " · " + $0 } ?? "")
        case "due":
            return "Due"
        case "asked":   // the supplement box was lifted: its "Did you take it?" question is open above
            return "Taken? Answer above"
        case "later":
            return after.map { "From " + Self.clock($0) } ?? "Later"
        case "missed":
            return "Missed"
        default:
            return "Not logged"
        }
    }

    var statusColor: Color {
        switch status {
        case "taken": return .green
        case "due": return .orange
        case "asked": return .blue
        case "missed": return .red
        default: return .secondary
        }
    }

    static func sourceName(_ s: String?) -> String {
        switch s ?? "other" {
        case "sensor": return "sensor"
        case "manual": return "by hand"
        case "app": return "Log button"
        case "muse": return "Muse"
        case let x: return x
        }
    }

    /// "19:00" as the phone shows times (7:00 PM).
    static func clock(_ hm: String) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm"
        guard let d = f.date(from: hm) else { return hm }
        return d.formatted(date: .omitted, time: .shortened)
    }
}

/// A day's doses and the actions on them; reloads the shown day after each change.
@MainActor
final class DoseModel: ObservableObject {
    @Published var data: DoseDay?
    @Published var error: String?
    @Published var note: String?
    private var day: String?

    private struct LogResult: Decodable {
        let duplicateOf: Int?
        let at: Date?
        let source: String?
        enum CodingKeys: String, CodingKey {
            case at, source
            case duplicateOf = "duplicate_of"
        }
    }

    func load(_ api: API, day: String?) async {
        self.day = day
        var args: [String: Any] = [:]
        if let day { args["p_day"] = day }
        do {
            data = try Store.isoDecoder.decode(DoseDay.self, from: try await api.rpc("app_dose_day", json: args))
            error = nil
        } catch {
            self.error = APIError.describe(error)
        }
    }

    /// nil when done, else the error.
    @discardableResult
    func log(_ api: API, _ item: DoseItem, at: Date) async -> String? {
        do {
            let d = try await api.rpc("app_dose_log", json: ["p_name": item.name, "p_at": Fmt.iso(at)])
            let r = try Store.isoDecoder.decode(LogResult.self, from: d)
            if r.duplicateOf != nil, let t = r.at {
                note = "\(item.name) was already logged at \(t.formatted(date: .omitted, time: .shortened)) (\(DoseItem.sourceName(r.source))): kept that one."
            } else {
                note = nil
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            }
            await load(api, day: day)
            return nil
        } catch {
            let e = APIError.describe(error)
            self.error = e
            return e
        }
    }

    /// Sets which components weren't taken that day (the exact set; empty = all taken).
    @discardableResult
    func except(_ api: API, _ item: DoseItem, keys: [String]) async -> String? {
        var args: [String: Any] = ["p_name": item.name, "p_keys": keys]
        if let d = data?.day ?? day { args["p_day"] = d }
        do {
            _ = try await api.rpc("app_dose_except", json: args)
            note = nil
            await load(api, day: day)
            return nil
        } catch {
            let e = APIError.describe(error)
            self.error = e
            return e
        }
    }

    /// Answers one question: [{name, edge, answer: yes | no | at, at}].
    @discardableResult
    func confirm(_ api: API, _ id: Int, answers: [[String: Any]]) async -> String? {
        do {
            _ = try await api.rpc("app_dose_confirm", json: ["p_id": id, "p_answers": answers])
            note = nil
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            await load(api, day: day)
            return nil
        } catch {
            let e = APIError.describe(error)
            self.error = e
            return e
        }
    }

    @discardableResult
    func skip(_ api: API, _ item: DoseItem, reason: String?, undo: Bool = false) async -> String? {
        var args: [String: Any] = ["p_name": item.name, "p_undo": undo]
        if let d = data?.day ?? day { args["p_day"] = d }
        if let reason, !reason.trimmingCharacters(in: .whitespaces).isEmpty { args["p_reason"] = reason }
        do {
            _ = try await api.rpc("app_dose_skip", json: args)
            note = nil
            await load(api, day: day)
            return nil
        } catch {
            let e = APIError.describe(error)
            self.error = e
            return e
        }
    }
}

/// One item: its status, and Log / Skip (Undo when skipped). Tap and hold for "Log at a time…" (and, taken, "Change
/// time…").
struct DoseLine: View {
    let item: DoseItem
    let title: String
    let times: Bool
    let log: () -> Void
    let logAt: () -> Void
    let skip: () -> Void
    let unskip: () -> Void
    var move: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(item.statusText(times: times)).font(.caption).foregroundStyle(item.statusColor).lineLimit(2)
            }
            Spacer()
            if item.status == "skipped" {
                Button("Undo", action: unskip).buttonStyle(.bordered)
            } else if item.status == "taken" {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            } else {
                Button("Skip", action: skip).buttonStyle(.bordered)
                Button("Log", action: log).buttonStyle(.borderedProminent)
            }
        }
        .controlSize(.small)
        .contextMenu {
            Button("Log at a time…", systemImage: "clock", action: logAt)
            if item.status == "taken" {
                if let move { Button("Change time…", systemImage: "clock.arrow.circlepath", action: move) }
                Button("Log another now", systemImage: "plus", action: log)
            }
        }
    }
}

/// The Log tab's value for the dose day screen (pushed by value, like Food: a plain link in the list was rebuilt on
/// every refresh).
struct DoseDayPage: Hashable {}

/// The Log tab's Supplements: today's Morning / Night (Log uses the time bar's "Earlier…" time when set), and a link
/// to every item on any day.
struct SupplementsSection: View {
    @EnvironmentObject var store: Store
    @StateObject private var model = DoseModel()
    @State private var skipping: DoseItem?
    @State private var loggingAt: DoseItem?
    @State private var moving: DoseMove?

    var body: some View {
        // "Today's doses", not "Supplements": the Log tab also has a Supplements button group (walkthrough 2026-12-03)
        Section("Today's doses") {
            ForEach(model.data?.confirm ?? []) { c in DoseConfirmRow(c: c, model: model) }
            ForEach((model.data?.items ?? []).filter { $0.slot != nil }) { item in
                DoseLine(item: item, title: item.short, times: true,
                         log: {
                             let at = store.backdate ?? Date()
                             store.backdate = nil
                             Task { await model.log(API(creds: store.creds), item, at: at) }
                         },
                         logAt: { loggingAt = item },
                         skip: { skipping = item },
                         unskip: { Task { await model.skip(API(creds: store.creds), item, reason: nil, undo: true) } },
                         move: item.taken.last.map { t -> () -> Void in { moving = DoseMove(item: item, dose: t) } })
            }
            if let note = model.note { Text(note).font(.footnote).foregroundStyle(.secondary) }
            if let error = model.error { Text(error).font(.footnote).foregroundStyle(.red) }
            // the sheets and loading hang on this row: it's always there
            NavigationLink(value: DoseDayPage()) {
                Label("All doses, any day", systemImage: "pills")
            }
            .sheet(item: $skipping) { i in
                DoseSkipSheet(item: i) { reason in await model.skip(API(creds: store.creds), i, reason: reason) }
            }
            .sheet(item: $loggingAt) { i in
                DoseTimeSheet(item: i, day: LogDay.today()) { at in await model.log(API(creds: store.creds), i, at: at) }
            }
            .sheet(item: $moving) { m in
                DoseMoveSheet(move: m) { at in
                    if let e = await store.editEvent(m.dose.id, at: at) { return e }
                    await model.load(API(creds: store.creds), day: nil)
                    return nil
                }
            }
            .task { await model.load(API(creds: store.creds), day: nil) }
            .onChange(of: store.refreshedAt) { _, _ in Task { await model.load(API(creds: store.creds), day: nil) } }
        }
    }
}

/// Every dose item on any day: log (today now; another day at a time you pick), skip with a reason or undo, swipe a
/// dose to delete it (it stays deleted, a sensor's too, until Undo or Recently deleted's Restore brings it back).
struct DoseDayView: View {
    @EnvironmentObject var store: Store
    @StateObject private var model = DoseModel()
    @State private var day = LogDay.today()
    @State private var skipping: DoseItem?
    @State private var loggingAt: DoseItem?
    @State private var partial: DoseItem?
    @State private var moving: DoseMove?

    private var isToday: Bool { day == LogDay.today() }

    var body: some View {
        List {
            Section {
                DayPicker(day: $day).frame(maxWidth: .infinity)
            } footer: {   // the how-to folds away (#3587): it sat between the picker and the first dose
                DisclosureGroup("Tap to log, hold for a time, swipe to delete") {
                    Text("Skip one with a reason, tap a dose's time to move it (e.g. to the box's second open when the first was a fall). A skip isn't a dose: the analysis tells taken, skipped and missed apart. \"Not all of it…\" leaves out parts of a dose that day (e.g. the medication while away).")
                }
            }
            if let note = model.note { Text(note).font(.footnote).foregroundStyle(.secondary) }
            if let error = model.error {
                Label(error, systemImage: "exclamationmark.triangle").font(.subheadline).foregroundStyle(.red)
            }
            if model.data == nil && model.error == nil {
                HStack { Spacer(); ProgressView(); Spacer() }
            } else if let d = model.data, d.items.isEmpty {
                Text("No doses set up for this day.").foregroundStyle(.secondary)
            }
            if let cs = model.data?.confirm, !cs.isEmpty {
                Section("Did you take it?") {
                    ForEach(cs) { c in DoseConfirmRow(c: c, model: model) }
                }
            }
            if isToday { QuickDoseSection(names: (model.data?.items ?? []).map(\.name)) }
            ForEach(model.data?.items ?? []) { item in
                Section {
                    DoseLine(item: item, title: item.name, times: false,
                             log: {
                                 if isToday { Task { await model.log(API(creds: store.creds), item, at: Date()) } }
                                 else { loggingAt = item }
                             },
                             logAt: { loggingAt = item },
                             skip: { skipping = item },
                             unskip: { Task { await model.skip(API(creds: store.creds), item, reason: nil, undo: true) } },
                             move: item.taken.last.map { t -> () -> Void in { moving = DoseMove(item: item, dose: t) } })
                    if (item.components?.count ?? 0) > 1 && item.status != "skipped" {
                        Button {
                            partial = item
                        } label: {
                            Label(partLabel(item), systemImage: "minus.circle").font(.subheadline)
                        }
                    }
                    ForEach(item.taken) { t in
                        Button {   // tap: move it (e.g. to the box's second open, when the first was a fall)
                            moving = DoseMove(item: item, dose: t)
                        } label: {
                            HStack {
                                Text(t.at.formatted(date: .omitted, time: .shortened)).foregroundStyle(.primary)
                                Spacer()
                                Text(DoseItem.sourceName(t.source)).foregroundStyle(.secondary)
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                            }
                        }
                        .font(.subheadline)
                        .swipeActions {
                            Button("Delete", role: .destructive) {   // at once, with Undo (UndoDelete.swift)
                                Task {
                                    if let e = await store.editEvent(t.id, delete: true) { model.error = e }
                                    await model.load(API(creds: store.creds), day: LogDay.key(day))
                                }
                            }
                        }
                    }
                }
            }
            // dose times deleted lately (this screen's items), with Restore
            let names = Set((model.data?.items ?? []).map(\.name))
            RecentlyDeletedSection(area: "event", include: { names.contains($0.label) })
        }
        .navigationTitle("Doses · " + LogDay.title(day))
        .onChange(of: store.deletedChange) { _, _ in Task { await model.load(API(creds: store.creds), day: LogDay.key(day)) } }
        .loadsRecentlyDeleted("event")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $skipping) { i in
            DoseSkipSheet(item: i) { reason in await model.skip(API(creds: store.creds), i, reason: reason) }
        }
        .sheet(item: $loggingAt) { i in
            DoseTimeSheet(item: i, day: day) { at in await model.log(API(creds: store.creds), i, at: at) }
        }
        .sheet(item: $partial) { i in
            DosePartSheet(item: i, day: day) { keys in await model.except(API(creds: store.creds), i, keys: keys) }
        }
        .sheet(item: $moving) { m in
            DoseMoveSheet(move: m) { at in
                if let e = await store.editEvent(m.dose.id, at: at) { return e }
                await model.load(API(creds: store.creds), day: LogDay.key(day))
                return nil
            }
        }
        .refreshable { await model.load(API(creds: store.creds), day: LogDay.key(day)) }
        .task(id: LogDay.key(day)) { await model.load(API(creds: store.creds), day: LogDay.key(day)) }
    }
}

extension DoseDayView {
    /// "Not all of it…", or what was left out that day.
    func partLabel(_ item: DoseItem) -> String {
        let e = item.excepted ?? []
        return e.isEmpty ? "Not all of it…" : "Left out: " + e.joined(separator: ", ")
    }
}

/// Skip a dose: an optional reason.
struct DoseSkipSheet: View {
    @Environment(\.dismiss) private var dismiss
    let item: DoseItem
    let save: (String) async -> String?
    @State private var reason = ""
    @State private var error: String?
    @State private var busy = false

    var body: some View {
        OwnStack {
            Form {
                if let error { Text(error).foregroundStyle(.red).font(.footnote) }
                Section {
                    TextField("Reason (optional)", text: $reason, axis: .vertical)
                } footer: {
                    Text("Kept as skipped, not missed, and today's reminder for it stops. Undo any time.")
                }
                Section {
                    ForEach(["Ran out", "Not needed today", "Away from home", "Felt unwell"], id: \.self) { r in
                        Button(r) { reason = r }
                    }
                }
            }
            .navigationTitle("Skip " + item.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Skip") {
                        busy = true
                        Task {
                            if let e = await save(reason) { error = e; busy = false } else { dismiss() }
                        }
                    }
                    .disabled(busy)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

/// Log a dose at a chosen time: today now, another day at the slot's usual time (8 AM / 10 PM / noon).
struct DoseTimeSheet: View {
    @Environment(\.dismiss) private var dismiss
    let item: DoseItem
    let day: Date
    let save: (Date) async -> String?
    @State private var at = Date()
    @State private var error: String?
    @State private var busy = false

    var body: some View {
        OwnStack {
            Form {
                if let error { Text(error).foregroundStyle(.red).font(.footnote) }
                DatePicker("Taken at", selection: $at, in: ...Date())
            }
            .navigationTitle("Log " + item.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Log") {
                        busy = true
                        Task {
                            if let e = await save(at) { error = e; busy = false } else { dismiss() }
                        }
                    }
                    .disabled(busy)
                }
            }
            .onAppear {
                guard day != LogDay.today() else { at = Date(); return }
                let hour = item.slot == "morning" ? 8 : item.slot == "night" ? 22 : 12
                let t = Calendar.current.date(bySettingHour: hour, minute: 0, second: 0, of: day) ?? day
                at = min(t, Date())
            }
        }
        .presentationDetents([.medium])
    }
}

/// A logged dose to move to another time.
struct DoseMove: Identifiable {
    let item: DoseItem
    let dose: DoseItem.Taken
    var id: Int { dose.id }
}

/// Change a dose's time: one of its sensor's opens that day (the box fell at 8:10, the pills were taken at the 9:43
/// open: request #38) or any time. Moves the same event (app_event_edit), so the sensor sync keeps it where it's put.
struct DoseMoveSheet: View {
    @Environment(\.dismiss) private var dismiss
    let move: DoseMove
    let save: (Date) async -> String?
    @State private var at = Date()
    @State private var other = false
    @State private var error: String?
    @State private var busy = false

    private var opens: [DoseItem.Open] { move.item.opens ?? [] }

    var body: some View {
        OwnStack {
            Form {
                if let error { Text(error).foregroundStyle(.red).font(.footnote) }
                if !opens.isEmpty {
                    Section {
                        ForEach(opens) { o in
                            Button {
                                at = o.at
                                other = false
                            } label: {
                                HStack {
                                    Text(o.at.formatted(date: .omitted, time: .shortened)).foregroundStyle(.primary)
                                    Text("off its sensor " + o.length).foregroundStyle(.secondary)
                                    Spacer()
                                    if !other && abs(at.timeIntervalSince(o.at)) < 1 {
                                        Image(systemName: "checkmark").foregroundStyle(.tint)
                                    }
                                }
                            }
                        }
                    } header: {
                        Text("Sensor opens that day")
                    } footer: {
                        Text("Only the first open of the morning / night counts by itself; if it was a bump or a fall, pick the one you took it at.")
                    }
                }
                Section {
                    Toggle("Another time", isOn: $other)
                    if other { DatePicker("Taken at", selection: $at, in: ...Date()) }
                }
            }
            .navigationTitle("Move " + move.item.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        busy = true
                        Task {
                            if let e = await save(at) { error = e; busy = false } else { dismiss() }
                        }
                    }
                    .disabled(busy || abs(at.timeIntervalSince(move.dose.at)) < 1)
                }
            }
            .onAppear {
                at = move.dose.at
                other = !opens.contains { abs($0.at.timeIntervalSince(move.dose.at)) < 1 }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

/// Which parts of a dose weren't taken that day (public.app_dose_except): unticked = left out. Medications first.
struct DosePartSheet: View {
    @Environment(\.dismiss) private var dismiss
    let item: DoseItem
    let day: Date
    let save: ([String]) async -> String?
    @State private var left: Set<String> = []
    @State private var error: String?
    @State private var busy = false

    var body: some View {
        OwnStack {
            Form {
                if let error { Text(error).foregroundStyle(.red).font(.footnote) }
                Section {
                    ForEach(item.components ?? []) { c in
                        Toggle(c.name, isOn: binding(c.key))
                    }
                } header: {
                    Text(LogDay.title(day))
                } footer: {
                    Text("Untick what you didn't take with this dose. The food log and the analysis count only the rest that day.")
                }
            }
            .navigationTitle("What was taken")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        busy = true
                        Task {
                            if let e = await save(Array(left).sorted()) { error = e; busy = false } else { dismiss() }
                        }
                    }
                    .disabled(busy)
                }
            }
            .onAppear { left = Set((item.components ?? []).filter { $0.except }.map { $0.key }) }
        }
        .presentationDetents([.medium, .large])
    }

    private func binding(_ key: String) -> Binding<Bool> {
        Binding(get: { !left.contains(key) },
                set: { on in
                    if on { left.remove(key) } else { left.insert(key) }
                })
    }
}

/// One sensor question: the text, and Yes / No / Different time… (one dose asked), or Answer… (two).
struct DoseConfirmRow: View {
    @EnvironmentObject var store: Store
    let c: DoseConfirm
    @ObservedObject var model: DoseModel
    @State private var answering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(c.question, systemImage: "questionmark.circle").font(.subheadline)
            HStack {
                if c.openItems.count == 1, let i = c.openItems.first {
                    Button("Yes") { send([answer(i, "yes")]) }.buttonStyle(.borderedProminent)
                    Button("No") { send([answer(i, "no")]) }.buttonStyle(.bordered)
                    Button("Other time…") { answering = true }.buttonStyle(.bordered)
                } else {
                    Button("Answer…") { answering = true }.buttonStyle(.borderedProminent)
                }
            }
            .controlSize(.small)
        }
        .sheet(isPresented: $answering) {
            DoseConfirmSheet(c: c) { a in await model.confirm(API(creds: store.creds), c.id, answers: a) }
        }
    }

    private func answer(_ i: DoseConfirm.Item, _ a: String) -> [String: Any] {
        ["name": i.name, "edge": i.edge, "answer": a]
    }

    private func send(_ a: [[String: Any]]) {
        Task { await model.confirm(API(creds: store.creds), c.id, answers: a) }
    }
}

/// Each asked dose: Yes (at the sensor's time) / No / Different time. Unanswered ones stay asked.
struct DoseConfirmSheet: View {
    @Environment(\.dismiss) private var dismiss
    let c: DoseConfirm
    let save: ([[String: Any]]) async -> String?
    @State private var choice: [String: String] = [:]
    @State private var times: [String: Date] = [:]
    @State private var error: String?
    @State private var busy = false

    var body: some View {
        OwnStack {
            Form {
                if let error { Text(error).foregroundStyle(.red).font(.footnote) }
                Section {
                    Text(c.question).font(.footnote)
                } footer: {
                    Text("Too long off its sensor usually means it fell, so nothing is counted unless you say so.")
                }
                ForEach(c.openItems) { i in
                    Section(i.name) {
                        Picker("Taken?", selection: pick(i)) {
                            Text("Choose").tag("")
                            Text("Yes, " + i.time).tag("yes")
                            Text("No").tag("no")
                            Text("Different time").tag("at")
                        }
                        .pickerStyle(.menu)
                        if choice[i.id] == "at" {
                            DatePicker("Taken at", selection: when(i), in: ...Date())
                        }
                    }
                }
            }
            .navigationTitle("Did you take it?")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        busy = true
                        let a: [[String: Any]] = c.openItems.compactMap { i in
                            guard let v = choice[i.id], !v.isEmpty else { return nil }
                            var x: [String: Any] = ["name": i.name, "edge": i.edge, "answer": v]
                            if v == "at" { x["at"] = Fmt.iso(times[i.id] ?? i.at) }
                            return x
                        }
                        Task {
                            if let e = await save(a) { error = e; busy = false } else { dismiss() }
                        }
                    }
                    .disabled(busy || choice.values.allSatisfy { $0.isEmpty })
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func pick(_ i: DoseConfirm.Item) -> Binding<String> {
        Binding(get: { choice[i.id] ?? "" }, set: { choice[i.id] = $0 })
    }

    private func when(_ i: DoseConfirm.Item) -> Binding<Date> {
        Binding(get: { times[i.id] ?? min(i.at, Date()) }, set: { times[i.id] = $0 })
    }
}
