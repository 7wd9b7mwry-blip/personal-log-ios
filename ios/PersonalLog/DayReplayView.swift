import SwiftUI

/// One past day replayed in time order (public.app_day_replay, feature request #100): the night's sleep that ended
/// that morning, rooms (the room model), places and outings, what was logged (doses, chores, symptoms, devices,
/// sessions), food, habit episodes from the watches, vibes, bathroom visits, workouts, music, what was watched, and
/// phone use. Runs of rooms, habit episodes and phone sessions fold into one row (tap to open). Tap a logged event or a
/// food log to change it, swipe to delete, + adds something to the day.
struct DayReplay: Decodable {
    struct Ref: Decodable, Hashable {
        var event_id: Int?
        var start_id: Int?
        var end_id: Int?
        var name: String?
        var ekind: String?
        var value: Double?
        var unit: String?
        var notes: String?
        var log_id: String?
        var servings: Double?
        var recipe: String?
        var area: String?
        var source: String?    // media rows: the title (opens its session timeline)
        var item_id: String?
        var guest_share: Double?
    }
    struct Item: Decodable, Hashable {
        let kind: String
        let title: String
        var detail: String?
        let start: Date
        var end: Date?
        var minutes: Double?
        @LossyOptional var ref: Ref? = nil
    }
    struct Summary: Decodable {
        var day_type: String?
        var habit_alerts: Int?
        var sleep_score: Double?
        var kcal: Double?
        @LossyOptional var counts: [String: Int]? = nil

        /// "Weekend · sleep score 82 · 1493 kcal · 58 habit episodes" (the replay's footer, Log's Today's replay row)
        var line: String? {
            var parts: [String] = []
            if let t = day_type { parts.append(t) }
            if let sc = sleep_score { parts.append("sleep score \(Int(sc))") }
            if let k = kcal { parts.append("\(Int(k).formatted()) kcal") }
            let habits = counts?["habit"] ?? 0
            if habits > 0 || (habit_alerts ?? 0) > 0 {
                parts.append("\(habits) habit episode\(habits == 1 ? "" : "s")"
                             + ((habit_alerts ?? 0) > 0 ? ", \(habit_alerts!) alerts" : ""))
            }
            return parts.isEmpty ? nil : parts.joined(separator: " · ")
        }
    }
    let day: String
    let from: Date
    @LossyArray var items: [Item]   // a malformed row is left out, not the whole day
    let summary: Summary
}

/// How each kind looks: icon, color, and its name in a folded run.
enum ReplayKind {
    static func icon(_ k: String) -> String {
        switch k {
        case "sleep": return "bed.double.fill"
        case "room": return "house.fill"
        case "place": return "mappin.and.ellipse"
        case "outing": return "airplane"
        case "dose": return "pills.fill"
        case "chore": return "checkmark.circle.fill"
        case "habit": return "hand.raised.fill"
        case "vibe": return "waveform"
        case "food": return "fork.knife"
        case "bathroom": return "drop.fill"
        case "workout": return "dumbbell.fill"
        case "media": return "play.tv.fill"
        case "music": return "music.note"
        case "phone": return "iphone"
        case "pc": return "desktopcomputer"
        case "device": return "powerplug.fill"
        default: return "list.bullet"
        }
    }

    static func color(_ k: String) -> Color {
        switch k {
        case "sleep": return .indigo
        case "room": return .teal
        case "place", "outing": return .red
        case "dose": return .purple
        case "chore", "food": return .green
        case "habit": return .orange
        case "vibe": return .pink
        case "bathroom": return .blue
        case "workout": return .mint
        case "media", "music": return .cyan
        case "phone", "pc": return .gray
        case "device": return .brown
        default: return Theme.accent
        }
    }

    /// Kinds that fold into one row when several come in a row.
    static let foldable: Set<String> = ["room", "habit", "phone"]

    /// The Show menu (one menu row, no segmented control): which kinds each choice keeps.
    static let filters: [(String, String)] = [
        ("all", "Everything"), ("body", "Sleep, food, doses, habits"), ("where", "Rooms and places"),
        ("logs", "Logged events"), ("screens", "Phone, PC, media"),
    ]
    static func keeps(_ filter: String, _ k: String) -> Bool {
        switch filter {
        case "body": return ["sleep", "food", "dose", "habit", "vibe", "workout", "bathroom"].contains(k)
        case "where": return ["room", "place", "outing"].contains(k)
        case "logs": return ["log", "dose", "chore", "device", "vibe"].contains(k)
        case "screens": return ["phone", "pc", "media", "music"].contains(k)
        default: return true
        }
    }
}

struct DayReplayView: View {
    @EnvironmentObject var store: Store
    @State private var day: Date
    @State private var data: DayReplay?
    @State private var loading = false
    @State private var editing: LoggedEvent?
    @State private var amount: FoodAmountEdit?
    @State private var adding = false
    @State private var error: String?
    @State private var loadError: String?   // why the day didn't load (not shown as "Nothing for this day")
    @AppStorage("replayFilter") private var filter = "all"

    init(day: Date = LogDay.today()) { _day = State(initialValue: day) }

    /// A shown line: one item, or a run of foldable ones.
    private enum Row: Identifiable {
        case one(Int, DayReplay.Item)
        case run(Int, [DayReplay.Item])
        var id: Int { switch self { case .one(let i, _), .run(let i, _): return i } }
    }

    private var rows: [Row] {
        let items = (data?.items ?? []).filter { ReplayKind.keeps(filter, $0.kind) }
        var out: [Row] = []
        var run: [DayReplay.Item] = []
        var i = 0
        func flush() {
            if run.count == 1 { out.append(.one(i, run[0])) } else if !run.isEmpty { out.append(.run(i, run)) }
            i += 1
            run = []
        }
        for it in items {
            if ReplayKind.foldable.contains(it.kind) {
                run.append(it)
            } else {
                flush()
                out.append(.one(i, it))
                i += 1
            }
        }
        flush()
        return out
    }

    private func reload() async {
        loading = true
        let r = await store.dayReplayResult(LogDay.key(day))
        if Task.isCancelled { return }
        switch r {
        case let .success(d):
            data = d
            loadError = nil
        case let .failure(e):
            data = nil
            loadError = APIError.describe(e)
        }
        loading = false
    }

    var body: some View {
        List {
            Section {
                DayPicker(day: $day).frame(maxWidth: .infinity)
                PickerRow(label: "Show", selection: $filter, options: ReplayKind.filters)
            } footer: {
                if let s = summaryText { Text(s) }
            }
            if let error { Text(error).foregroundStyle(.red).font(.footnote) }
            Section {
                ForEach(rows) { r in
                    switch r {
                    case .one(_, let it): itemRow(it)
                    case .run(_, let items): runRow(items)
                    }
                }
            } footer: {
                Text("Tap something you logged or ate to change it, swipe to delete. Rooms come from the room model; runs of rooms, habit episodes and phone use are folded (tap to open).")
            }
        }
        .overlay {
            if let loadError, !loading {
                LoadFailedView(error: loadError) { await reload() }
            } else if !loading && rows.isEmpty {
                ContentUnavailableView("Nothing for this day", systemImage: "clock",
                                       description: Text("Tap + to add something to it."))
            } else if loading && data == nil {
                ProgressView()
            }
        }
        .navigationTitle("Replay · " + LogDay.title(day))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { adding = true } label: { Image(systemName: "plus") }
            }
        }
        .sheet(item: $editing, onDismiss: { Task { await reload() } }) { e in EventEditView(event: e) }
        .sheet(item: $amount, onDismiss: { Task { await reload() } }) { a in FoodAmountView(edit: a, mirror: false) }
        .sheet(isPresented: $adding, onDismiss: { Task { await reload() } }) { EventAddView(day: day) }
        .refreshable { await reload() }
        .task(id: LogDay.key(day)) { await reload() }
        .onChange(of: store.deletedChange) { _, _ in Task { await reload() } }   // an Undo / Restore
    }

    private var summaryText: String? { data?.summary.line }

    // MARK: rows

    private func timeLabel(_ d: Date) -> String {
        if let from = data?.from, d < from {
            // began the day before (last night's sleep, a place since yesterday)
            return d.formatted(.dateTime.weekday(.abbreviated)) + " " + d.formatted(date: .omitted, time: .shortened)
        }
        return d.formatted(date: .omitted, time: .shortened)
    }

    static func duration(_ minutes: Double?) -> String? {
        guard let m = minutes else { return nil }
        if m < 1 { return "<1 min" }
        if m < 60 { return "\(Int(m)) min" }
        let h = Int(m) / 60, r = Int(m) % 60
        return r == 0 ? "\(h) h" : "\(h) h \(r) min"
    }

    private func icon(_ kind: String) -> some View {
        Image(systemName: ReplayKind.icon(kind))
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 28, height: 28)
            .background(Circle().fill(ReplayKind.color(kind)))
    }

    private func line(_ it: DayReplay.Item) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(timeLabel(it.start))
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                .frame(width: 66, alignment: .trailing).padding(.top, 6)
            icon(it.kind)
            VStack(alignment: .leading, spacing: 2) {
                Text(it.title).foregroundStyle(.primary)
                if let d = it.detail, !d.isEmpty {
                    Text(d).font(.caption).foregroundStyle(.secondary).lineLimit(3)
                }
                if let g = it.ref?.guest_share, g > 0 {
                    Text("guest played \(Int((g * 100).rounded()))% (left out of my stats)")
                        .font(.caption2).foregroundStyle(.orange)
                }
                if let end = it.end, let dur = Self.duration(it.minutes), (it.minutes ?? 0) > 0 || end > it.start {
                    Text(dur + " · until " + end.formatted(date: .omitted, time: .shortened))
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            if isEditable(it) {
                Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary).padding(.top, 8)
            }
        }
    }

    private func isEditable(_ it: DayReplay.Item) -> Bool {
        it.ref?.event_id != nil || it.ref?.log_id != nil
    }

    @ViewBuilder
    private func itemRow(_ it: DayReplay.Item) -> some View {
        if it.kind == "media", let src = it.ref?.source, let item = it.ref?.item_id, src != "youtube" {
            NavigationLink {
                MediaTimelineView(source: src, item: item, title: it.title, start: it.start, end: it.end ?? it.start)
            } label: { line(it) }
        } else if isEditable(it) {
            Button { open(it) } label: { line(it) }
                .swipeActions {
                    Button("Delete", role: .destructive) { Task { await delete(it) } }
                    if let eid = it.ref?.end_id, it.ref?.start_id != nil, let end = it.end {
                        Button("Stop") { editing = loggedEvent(it, id: eid, kind: "end", at: end) }.tint(.blue)
                    }
                }
        } else {
            line(it)
        }
    }

    private func runRow(_ items: [DayReplay.Item]) -> some View {
        DisclosureGroup {
            ForEach(Array(items.enumerated()), id: \.offset) { _, it in itemRow(it) }
        } label: {
            HStack(alignment: .top, spacing: 10) {
                Text(timeLabel(items[0].start))
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    .frame(width: 66, alignment: .trailing).padding(.top, 6)
                HStack(spacing: -8) {
                    ForEach(kindsIn(items), id: \.self) { k in icon(k).overlay(Circle().stroke(Color(.systemBackground), lineWidth: 2)) }
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(runTitle(items)).foregroundStyle(.primary).lineLimit(2)
                    let end = items.map { $0.end ?? $0.start }.max() ?? items[0].start
                    Text("until " + end.formatted(date: .omitted, time: .shortened))
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func kindsIn(_ items: [DayReplay.Item]) -> [String] {
        var seen: [String] = []
        for it in items where !seen.contains(it.kind) { seen.append(it.kind) }
        return seen
    }

    /// "Desk 2 h, Bed 30 min · 14 habit episodes · 3 phone sessions"
    private func runTitle(_ items: [DayReplay.Item]) -> String {
        var parts: [String] = []
        let rooms = items.filter { $0.kind == "room" }
        if !rooms.isEmpty {
            var mins: [String: Double] = [:]
            for r in rooms { mins[r.title, default: 0] += r.minutes ?? 0 }
            let top = mins.sorted { $0.value > $1.value }.prefix(3)
                .map { $0.key + (Self.duration($0.value).map { " " + $0 } ?? "") }
            parts.append(top.joined(separator: ", ") + (mins.count > 3 ? " +\(mins.count - 3)" : ""))
        }
        let habits = items.filter { $0.kind == "habit" }.count
        if habits > 0 { parts.append("\(habits) habit episode\(habits == 1 ? "" : "s")") }
        let phone = items.filter { $0.kind == "phone" }
        if !phone.isEmpty {
            let m = phone.reduce(0) { $0 + ($1.minutes ?? 0) }
            parts.append("phone \(phone.count)×" + (m >= 1 ? ", " + (Self.duration(m) ?? "") : ""))
        }
        return parts.joined(separator: " · ")
    }

    // MARK: edits (the existing sheets)

    private func loggedEvent(_ it: DayReplay.Item, id: Int, kind: String, at: Date) -> LoggedEvent {
        LoggedEvent(id: id, name: it.ref?.name ?? it.title, kind: kind, at: at, value: it.ref?.value,
                    unit: it.ref?.unit, editable: true, from: "app", guava: false, notes: it.ref?.notes, source: nil)
    }

    private func open(_ it: DayReplay.Item) {
        guard let ref = it.ref else { return }
        if let log = ref.log_id {
            amount = FoodAmountEdit(title: ref.recipe ?? it.title, unit: "servings", value: ref.servings ?? 1,
                                    log: log, at: it.start)
        } else if let id = ref.event_id {
            let kind = ref.ekind ?? "log"
            editing = loggedEvent(it, id: id, kind: kind, at: kind == "end" ? (it.end ?? it.start) : it.start)
        }
    }

    private func delete(_ it: DayReplay.Item) async {
        guard let ref = it.ref else { return }
        if let log = ref.log_id {
            await store.deleteFood(log: log)
        } else {
            // a session is two entries: its start and its stop
            for id in Set([ref.event_id, ref.start_id, ref.end_id].compactMap { $0 }) {
                if let e = await store.editEvent(id, delete: true) { error = e }
            }
        }
        await reload()
    }
}
