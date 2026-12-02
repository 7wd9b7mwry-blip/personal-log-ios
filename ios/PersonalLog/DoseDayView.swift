import SwiftUI

/// Doses by hand: log one (now or a chosen time) or skip one with a reason, for Morning / Night Supplements and each
/// bottle-tracked item (Iron, Naproxen, Hydr Pam ...). public.app_dose_day shows a day's status per item;
/// public.app_dose_log stores the dose as the same event the pill-bottle sensor makes (source manual; the same dose
/// within the sensor's merge minutes isn't stored twice); public.app_dose_skip records a skip (not a dose: the analysis
/// tells taken, skipped and missed apart) and stops that day's reminder; undo takes it back.
/// Shown on the Log tab (Supplements: Morning / Night today) and as a screen (every item, any day) from there and Doses.
struct DoseDay: Codable {
    let day: String
    let today: Bool
    let items: [DoseItem]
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

    let name: String
    let slot: String?        // morning | night (the supplement box), else nil
    let taken: [Taken]
    let skip: Skip?
    let after: String?       // its chore's start time (HH:MM), when it has one
    let status: String       // taken | skipped | due | later | missed | none

    var id: String { name }

    /// Morning / Night on the Log tab, the event name elsewhere.
    var short: String { slot == "morning" ? "Morning" : slot == "night" ? "Night" : name }

    func statusText(times: Bool) -> String {
        switch status {
        case "taken":
            guard times else { return "Taken" }
            return "Taken " + taken.map { $0.at.formatted(date: .omitted, time: .shortened) + " · " + Self.sourceName($0.source) }
                .joined(separator: ", ")
        case "skipped":
            return "Skipped" + (skip?.reason.map { " · " + $0 } ?? "")
        case "due":
            return "Due"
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
        case "missed": return .red
        default: return .secondary
        }
    }

    static func sourceName(_ s: String?) -> String {
        switch s ?? "other" {
        case "sensor": return "sensor"
        case "manual": return "by hand"
        case "app": return "Log button"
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

/// One item: its status, and Log / Skip (Undo when skipped). Tap and hold for "Log at a time…".
struct DoseLine: View {
    let item: DoseItem
    let title: String
    let times: Bool
    let log: () -> Void
    let logAt: () -> Void
    let skip: () -> Void
    let unskip: () -> Void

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
            if item.status == "taken" { Button("Log another now", systemImage: "plus", action: log) }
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

    var body: some View {
        Section("Supplements") {
            ForEach((model.data?.items ?? []).filter { $0.slot != nil }) { item in
                DoseLine(item: item, title: item.short, times: true,
                         log: {
                             let at = store.backdate ?? Date()
                             store.backdate = nil
                             Task { await model.log(API(creds: store.creds), item, at: at) }
                         },
                         logAt: { loggingAt = item },
                         skip: { skipping = item },
                         unskip: { Task { await model.skip(API(creds: store.creds), item, reason: nil, undo: true) } })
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
            .task { await model.load(API(creds: store.creds), day: nil) }
            .onChange(of: store.refreshedAt) { _, _ in Task { await model.load(API(creds: store.creds), day: nil) } }
        }
    }
}

/// Every dose item on any day: log (today now; another day at a time you pick), skip with a reason or undo, swipe a
/// dose to delete it (it stays deleted, a sensor's too).
struct DoseDayView: View {
    @EnvironmentObject var store: Store
    @StateObject private var model = DoseModel()
    @State private var day = LogDay.today()
    @State private var skipping: DoseItem?
    @State private var loggingAt: DoseItem?

    private var isToday: Bool { day == LogDay.today() }

    var body: some View {
        List {
            Section {
                DayPicker(day: $day).frame(maxWidth: .infinity)
            } footer: {
                Text("Log a dose (tap and hold for a time), skip one with a reason, swipe a dose to delete it. A skip isn't a dose: the analysis tells taken, skipped and missed apart.")
            }
            if let note = model.note { Text(note).font(.footnote).foregroundStyle(.secondary) }
            if let error = model.error { Text(error).font(.footnote).foregroundStyle(.red) }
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
                             unskip: { Task { await model.skip(API(creds: store.creds), item, reason: nil, undo: true) } })
                    ForEach(item.taken) { t in
                        HStack {
                            Text(t.at.formatted(date: .omitted, time: .shortened))
                            Spacer()
                            Text(DoseItem.sourceName(t.source)).foregroundStyle(.secondary)
                        }
                        .font(.subheadline)
                        .swipeActions {
                            Button("Delete", role: .destructive) {
                                Task {
                                    if let e = await store.editEvent(t.id, delete: true) { model.error = e }
                                    await model.load(API(creds: store.creds), day: LogDay.key(day))
                                }
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("Doses · " + LogDay.title(day))
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $skipping) { i in
            DoseSkipSheet(item: i) { reason in await model.skip(API(creds: store.creds), i, reason: reason) }
        }
        .sheet(item: $loggingAt) { i in
            DoseTimeSheet(item: i, day: day) { at in await model.log(API(creds: store.creds), i, at: at) }
        }
        .refreshable { await model.load(API(creds: store.creds), day: LogDay.key(day)) }
        .task(id: LogDay.key(day)) { await model.load(API(creds: store.creds), day: LogDay.key(day)) }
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
        NavigationStack {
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
        NavigationStack {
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
