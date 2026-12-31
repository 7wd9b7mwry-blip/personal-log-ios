import SwiftUI

/// Log's Training screen (Hevy sessions + the muscle and whole-body models), as a value of Log's navigation.
struct WorkoutsPage: Hashable {}

// MARK: - Models (public.app_hevy / app_hevy_templates; hevy.workout_draft)

/// Weights are shown in lb and distances in miles (short sled-type distances in m); Hevy stores kg / m.
enum HevyUnits {
    static let lb = 0.45359237
    static let mile = 1609.344

    /// "27:00", "27" (minutes), "1:05:30" -> seconds.
    static func seconds(_ text: String) -> Int? {
        let parts = text.trimmingCharacters(in: .whitespaces).split(separator: ":").map { Double($0.replacingOccurrences(of: ",", with: ".")) }
        guard !parts.isEmpty, parts.allSatisfy({ $0 != nil }) else { return nil }
        let p = parts.compactMap { $0 }
        switch p.count {
        case 1: return Int((p[0] * 60).rounded())
        case 2: return Int((p[0] * 60 + p[1]).rounded())
        default: return Int((p[0] * 3600 + p[1] * 60 + p[2]).rounded())
        }
    }

    static func clock(_ s: Int) -> String {
        s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }

    static func number(_ text: String) -> Double? {
        Double(text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: "."))
    }

    static func date(_ any: Any?) -> Date? {
        guard let s = any as? String else { return nil }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)
    }

    static func dbl(_ any: Any?) -> Double? { (any as? NSNumber)?.doubleValue }
}

/// Which fields a Hevy exercise type takes (as hevy.type_fields).
struct HevyFields {
    let weight: Bool, reps: Bool, duration: Bool, distance: Bool, custom: Bool
    let weightLabel: String      // lb / +lb / assist lb
    let distanceInMeters: Bool   // short_distance_weight: m; else miles
    let customLabel: String

    init(_ type: String) {
        switch type {
        case "weight_reps": self.init(w: true, r: true, wl: "lb")
        case "reps_only", "bodyweight_reps": self.init(r: true)
        case "bodyweight_weighted": self.init(w: true, r: true, wl: "+lb")
        case "bodyweight_assisted", "bodyweight_assisted_reps": self.init(w: true, r: true, wl: "assist lb")
        case "duration": self.init(t: true)
        case "weight_duration": self.init(w: true, t: true, wl: "lb")
        case "distance_duration": self.init(t: true, d: true)
        case "short_distance_weight": self.init(w: true, d: true, wl: "lb", m: true)
        case "floors_duration": self.init(t: true, c: true, cl: "floors")
        case "steps_duration": self.init(t: true, c: true, cl: "steps")
        default: self.init(w: true, r: true, t: true, d: true, wl: "lb")
        }
    }

    private init(w: Bool = false, r: Bool = false, t: Bool = false, d: Bool = false, c: Bool = false,
                 wl: String = "lb", m: Bool = false, cl: String = "") {
        weight = w; reps = r; duration = t; distance = d; custom = c
        weightLabel = wl; distanceInMeters = m; customLabel = cl
    }
}

/// One set, as text while it's edited (lb, miles, m:ss); `json` gives Hevy's fields.
struct HevySet: Identifiable, Hashable {
    let id = UUID()
    var type = "normal"     // normal | warmup | failure | dropset
    var lb = ""
    var reps = ""
    var time = ""
    var distance = ""
    var custom = ""
    var rpe: Double?

    init() {}

    init(_ j: [String: Any], meters: Bool) {
        type = j["type"] as? String ?? "normal"
        if let kg = HevyUnits.dbl(j["weight_kg"]) { lb = Fmt.num((kg / HevyUnits.lb * 10).rounded() / 10) }
        if let r = HevyUnits.dbl(j["reps"]) { reps = Fmt.num(r) }
        if let s = HevyUnits.dbl(j["duration_seconds"]) { time = HevyUnits.clock(Int(s)) }
        if let m = HevyUnits.dbl(j["distance_meters"]) { distance = meters ? Fmt.num(m) : Fmt.num((m / HevyUnits.mile * 100).rounded() / 100) }
        if let c = HevyUnits.dbl(j["custom_metric"]) { custom = Fmt.num(c) }
        rpe = HevyUnits.dbl(j["rpe"])
    }

    func json(_ f: HevyFields) -> [String: Any] {
        var j: [String: Any] = ["type": type]
        if f.weight, let v = HevyUnits.number(lb) { j["weight_kg"] = (v * HevyUnits.lb * 10000).rounded() / 10000 }
        if f.reps, let v = HevyUnits.number(reps) { j["reps"] = Int(v.rounded()) }
        if f.duration, let v = HevyUnits.seconds(time) { j["duration_seconds"] = v }
        if f.distance, let v = HevyUnits.number(distance) { j["distance_meters"] = Int((f.distanceInMeters ? v : v * HevyUnits.mile).rounded()) }
        if f.custom, let v = HevyUnits.number(custom) { j["custom_metric"] = v }
        if let rpe { j["rpe"] = rpe }
        return j
    }

    /// "135 lb × 8", "3.1 mi in 27:00"
    func line(_ f: HevyFields) -> String {
        var parts: [String] = []
        if f.weight, !lb.isEmpty { parts.append("\(lb) \(f.weightLabel)") }
        if f.reps, !reps.isEmpty { parts.append(parts.isEmpty ? "\(reps) reps" : "× \(reps)") }
        if f.distance, !distance.isEmpty { parts.append(distance + (f.distanceInMeters ? " m" : " mi")) }
        if f.duration, !time.isEmpty { parts.append((parts.isEmpty ? "" : "in ") + time) }
        if f.custom, !custom.isEmpty { parts.append("\(custom) \(f.customLabel)") }
        if let rpe { parts.append("@\(Fmt.num(rpe))") }
        let kind = type == "warmup" ? "W " : type == "failure" ? "F " : type == "dropset" ? "D " : ""
        return kind + parts.joined(separator: " ")
    }
}

struct HevyExercise: Identifiable, Hashable {
    let id = UUID()
    var templateId: String
    var title: String
    var type: String
    var notes = ""
    var supersetId: Int?
    var guessed: String?
    var sets: [HevySet]

    var fields: HevyFields { HevyFields(type) }

    init(templateId: String, title: String, type: String, sets: [HevySet]) {
        self.templateId = templateId; self.title = title; self.type = type; self.sets = sets
    }

    init(_ j: [String: Any]) {
        templateId = j["template_id"] as? String ?? ""
        title = j["title"] as? String ?? templateId
        type = j["type"] as? String ?? ""
        notes = j["notes"] as? String ?? ""
        supersetId = (j["superset_id"] as? NSNumber)?.intValue
        guessed = j["guessed"] as? String
        let meters = HevyFields(type).distanceInMeters
        sets = (j["sets"] as? [[String: Any]] ?? []).map { HevySet($0, meters: meters) }
    }

    var json: [String: Any] {
        var j: [String: Any] = ["template_id": templateId, "title": title, "type": type,
                                "sets": sets.map { $0.json(fields) }]
        if !notes.trimmingCharacters(in: .whitespaces).isEmpty { j["notes"] = notes }
        if let supersetId { j["superset_id"] = supersetId }
        if let guessed { j["guessed"] = guessed }
        return j
    }
}

/// A workout in Hevy (public.app_hevy workouts).
struct HevyWorkout: Identifiable, Hashable {
    let id: String
    let title: String
    let description: String
    let start: Date
    let end: Date
    let routine: String?
    let hasRoutine: Bool
    let fromApp: Bool
    let exercises: [HevyExercise]

    init?(_ j: [String: Any]) {
        guard let id = j["id"] as? String, let s = HevyUnits.date(j["start_time"]), let e = HevyUnits.date(j["end_time"]) else { return nil }
        self.id = id
        title = j["title"] as? String ?? "Workout"
        description = j["description"] as? String ?? ""
        start = s; end = e
        routine = j["routine"] as? String
        hasRoutine = (j["routine_id"] as? String) != nil
        fromApp = j["from_app"] as? Bool ?? false
        exercises = (j["exercises"] as? [[String: Any]] ?? []).map(HevyExercise.init)
    }

    var summary: String {
        let sets = exercises.reduce(0) { $0 + $1.sets.count }
        return "\(exercises.count) exercise\(exercises.count == 1 ? "" : "s") · \(sets) set\(sets == 1 ? "" : "s") · \(Int(end.timeIntervalSince(start) / 60)) min"
    }
}

/// A draft (hevy.workout_draft): edited here, sent to Hevy once confirmed.
struct HevyDraft: Identifiable, Hashable {
    var id: Int?
    var status = "draft"         // draft | confirmed (sending) | posted | failed
    var mode = "create"          // create | update (an edit of hevyWorkoutId)
    var hevyWorkoutId: String?
    var source = "manual"        // manual | ai | copy
    var request: String?
    var title = ""
    var description = ""
    var start = Date().addingTimeInterval(-3600)
    var end = Date()
    var isPrivate = false
    var exercises: [HevyExercise] = []
    var aiNotes: String?
    var error: String?
    var problems: [String] = []
    var taskId: Int?
    var postedAt: Date?

    init() {}

    init(_ j: [String: Any]) {
        id = (j["id"] as? NSNumber)?.intValue
        status = j["status"] as? String ?? "draft"
        mode = j["mode"] as? String ?? "create"
        hevyWorkoutId = j["hevy_workout_id"] as? String
        source = j["source"] as? String ?? "manual"
        request = j["request"] as? String
        title = j["title"] as? String ?? ""
        description = j["description"] as? String ?? ""
        start = HevyUnits.date(j["start_time"]) ?? Date().addingTimeInterval(-3600)
        end = HevyUnits.date(j["end_time"]) ?? Date()
        isPrivate = j["is_private"] as? Bool ?? false
        exercises = (j["exercises"] as? [[String: Any]] ?? []).map(HevyExercise.init)
        aiNotes = j["ai_notes"] as? String
        error = j["error"] as? String
        problems = j["problems"] as? [String] ?? []
        taskId = (j["task_id"] as? NSNumber)?.intValue
        postedAt = HevyUnits.date(j["posted_at"])
    }

    /// A past workout as a new one (now, same length) or as an edit of it.
    init(from w: HevyWorkout, edit: Bool) {
        mode = edit ? "update" : "create"
        hevyWorkoutId = edit ? w.id : nil
        source = edit ? "manual" : "copy"
        title = w.title
        description = edit ? w.description : ""
        if edit {
            start = w.start; end = w.end
        } else {
            let len = max(w.end.timeIntervalSince(w.start), 600)
            end = Date(); start = end.addingTimeInterval(-len)
        }
        exercises = w.exercises
    }

    var editable: Bool { status == "draft" || status == "failed" }

    var json: [String: Any] {
        var j: [String: Any] = ["mode": mode, "source": source, "title": title, "description": description,
                                "start_time": Fmt.iso(start), "end_time": Fmt.iso(end), "is_private": isPrivate,
                                "exercises": exercises.map(\.json)]
        if let id { j["id"] = id }
        if let hevyWorkoutId { j["hevy_workout_id"] = hevyWorkoutId }
        return j
    }
}

struct HevyTemplate: Identifiable, Hashable {
    let id: String
    let title: String
    let type: String
    let equipment: String
    let muscle: String
    let uses: Int

    init?(_ j: [String: Any]) {
        guard let id = j["id"] as? String else { return nil }
        self.id = id
        title = j["title"] as? String ?? id
        type = j["type"] as? String ?? ""
        equipment = j["equipment"] as? String ?? ""
        muscle = j["muscle"] as? String ?? ""
        uses = (j["uses"] as? NSNumber)?.intValue ?? 0
    }
}

// MARK: - The screen

/// Log > Training (Workouts and Training merged, 2026-12-06): sessions on top (the latest few, all behind "All
/// sessions"), then the per-muscle recovery (TrainingMuscleSection), whole-body readiness (TrainingBodySection) and the
/// fitness-fatigue load chart (TrainingLoadSection).
/// Sessions: the recent ones in Hevy (read from the database's Hevy sync), drafts, and logging new ones to Hevy:
/// by hand (+) or by describing it to the AI (sparkles; Claude on the PC reads the past workouts and drafts it).
/// Every workout is a draft until Send, which queues it; the database posts it to Hevy within a minute
/// (hevy.post_pending), and it shows in the list as soon as Hevy has it. Past workouts can be copied as a new one,
/// or edited in Hevy (not routine ones). Hevy's API has no delete: a workout is deleted in Hevy itself.
struct WorkoutsView: View {
    @EnvironmentObject var store: Store
    @State private var workouts: [HevyWorkout] = []
    @State private var drafts: [HevyDraft] = []
    @State private var templates: [HevyTemplate] = []
    @State private var editing: HevyDraft?
    @State private var askAI = false
    @State private var aiKnown: Set<Int> = []
    @State private var openAfterAI: HevyDraft?
    @State private var error: String?
    @State private var loaded = false
    @StateObject private var training = TrainingModel()
    @Environment(\.musclePush) private var musclePush
    @State private var fallbackMuscle: String?   // a stack without a path to append to (not Log's)

    @ViewBuilder
    private func muscleDetail(_ name: String, dim: String?) -> some View {
        if let m = training.muscles.first(where: { ($0["muscle"] as? String) == name }) {
            MuscleDetailView(m: m, range: training.range, parts: training.parts(name), focus: dim,
                             region: training.regionData(forMuscle: name))
        } else {
            Text("No sets for \(name) in the last 120 days.").foregroundStyle(.secondary)
        }
    }

    /// sessions shown above the muscles; the rest behind "All sessions"
    private static let recentShown = 5

    var body: some View {
        ScrollViewReader { proxy in
        List {
            if let error { Text(error).font(.footnote).foregroundStyle(.red) }
            HubInsightCard(report: "Strength", starters: ["What's most worth changing in my training?",
                                                          "Which lifts are stalling, and what goes with it?"])
                .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
            if !drafts.isEmpty {
                Section("Drafts and sent") {
                    ForEach(drafts) { d in
                        Button { if d.editable { editing = d } } label: { draftRow(d) }
                            .buttonStyle(.plain)
                            .swipeActions {
                                if d.editable {
                                    Button("Delete", role: .destructive) {   // at once, with Undo (UndoDelete.swift)
                                        Task { await delete(d) }
                                    }
                                }
                            }
                    }
                }
            }
            Section {
                if !loaded {
                    HStack { ProgressView(); Text("Loading…").foregroundStyle(.secondary) }
                } else if workouts.isEmpty {
                    Text("No workouts synced from Hevy yet. + logs one, the sparkles describe one to the AI.")
                        .foregroundStyle(.secondary)
                }
                ForEach(workouts.prefix(Self.recentShown)) { w in sessionLink(w) }
                if workouts.count > Self.recentShown {
                    NavigationLink {
                        HevySessionsList(workouts: workouts) { draft in editing = draft }
                    } label: {
                        Text("All sessions (\(workouts.count))")
                    }
                }
            } header: {
                Text("Sessions")
            } footer: {
                Text("From Hevy (Apple Watch heart rate in the load below). Tap a session to copy it or edit it in Hevy.")
            }
            TrainingMuscleSection(model: training)
            TrainingOverloadSection(model: training)
            TrainingBodySection(model: training)
            TrainingLoadSection()   // Banister fitness / fatigue / form (ModelCharts.swift)
            RecentlyDeletedSection(area: "training")   // deleted drafts, with Restore (UndoDelete.swift)
        }
        .onChange(of: store.deletedChange) { _, _ in Task { await load() } }   // an Undo / Restore brings a draft back
        .loadsRecentlyDeleted("training")
        .onChange(of: training.scrollTick) {
            withAnimation { proxy.scrollTo("bodymap", anchor: .top) }   // a list group's map button
        }
        }
        .navigationTitle("Training")
        .navigationBarTitleDisplayMode(.inline)
        // muscle pages by value (MuscleRoute, TrainingSection.swift): list rows link to it, the map card's Details and
        // strip symbols set openMuscle, which appends it to Log's path
        .navigationDestination(for: MuscleRoute.self) { p in muscleDetail(p.name, dim: p.dim) }
        .navigationDestination(item: $fallbackMuscle) { name in muscleDetail(name, dim: training.openDim) }
        .onChange(of: training.openMuscle) {
            guard let n = training.openMuscle else { return }
            training.openMuscle = nil
            if let musclePush {
                musclePush.push(MuscleRoute(name: n, dim: training.openDim))
            } else {
                fallbackMuscle = n
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    aiKnown = Set(drafts.filter { $0.source == "ai" }.compactMap(\.id))
                    askAI = true
                } label: { Image(systemName: "sparkles") }
                Button { editing = HevyDraft() } label: { Image(systemName: "plus") }
            }
        }
        .refreshable {
            await load()
            await training.load(store.creds)
        }
        .task { await poll() }
        .task { await training.load(store.creds) }
        .sheet(item: $editing, onDismiss: { Task { await load() } }) { d in
            WorkoutEditView(draft: d, templates: templates, workouts: workouts)
        }
        .sheet(isPresented: $askAI, onDismiss: {
            if let d = openAfterAI { openAfterAI = nil; editing = d }
        }) {
            AskAIView(kind: "workout") {
                await load()
                // the AI's draft opens in the editor for review as soon as it's ready
                if let d = drafts.first(where: { $0.source == "ai" && $0.editable && !aiKnown.contains($0.id ?? -1) }) {
                    openAfterAI = d
                    askAI = false
                }
            }
        }
    }

    private func sessionLink(_ w: HevyWorkout) -> some View {
        NavigationLink {
            HevyWorkoutDetail(workout: w) { draft in editing = draft }
        } label: {
            HevySessionRow(workout: w)
        }
    }

    private func draftRow(_ d: HevyDraft) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                if d.source == "ai" { Image(systemName: "sparkles").font(.caption).foregroundStyle(Theme.accent) }
                Text(d.title.isEmpty ? "Untitled workout" : d.title).font(.subheadline.weight(.semibold))
                Spacer()
                statusBadge(d)
            }
            Text(d.start.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().hour().minute())
                 + " · \(d.exercises.count) exercise\(d.exercises.count == 1 ? "" : "s")"
                 + (d.mode == "update" ? " · edit" : ""))
                .font(.caption).foregroundStyle(.secondary)
            if d.status == "failed" || (d.status == "confirmed" && d.error != nil), let e = d.error {
                Text(e).font(.caption2).foregroundStyle(d.status == "failed" ? .red : .orange).lineLimit(3)
            } else if d.editable, !d.problems.isEmpty {
                Text(d.problems.joined(separator: "; ")).font(.caption2).foregroundStyle(.orange).lineLimit(2)
            }
        }
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private func statusBadge(_ d: HevyDraft) -> some View {
        switch d.status {
        case "confirmed":
            HStack(spacing: 4) { ProgressView().controlSize(.mini); Text("Sending").font(.caption2) }.foregroundStyle(.secondary)
        case "posted":
            Label("In Hevy", systemImage: "checkmark.circle.fill").font(.caption2).foregroundStyle(.green)
        case "failed":
            Label("Failed", systemImage: "exclamationmark.triangle.fill").font(.caption2).foregroundStyle(.red)
        default:
            Text("Draft").font(.caption2).foregroundStyle(.secondary)
        }
    }

    private func load() async {
        do {
            let d = try await API(creds: store.creds).rpc("app_hevy", json: ["p_limit": 60])
            guard let j = try JSONSerialization.jsonObject(with: d) as? [String: Any] else { return }
            workouts = (j["workouts"] as? [[String: Any]] ?? []).compactMap(HevyWorkout.init)
            drafts = (j["drafts"] as? [[String: Any]] ?? []).map(HevyDraft.init)
            error = nil
        } catch {
            self.error = APIError.describe(error)
        }
        loaded = true
        if templates.isEmpty,
           let d = try? await API(creds: store.creds).rpc("app_hevy_templates"),
           let rows = (try? JSONSerialization.jsonObject(with: d)) as? [[String: Any]] {
            templates = rows.compactMap(HevyTemplate.init)
        }
    }

    /// Every 5 s while a draft is being sent (else every minute), while the screen is open.
    private func poll() async {
        while !Task.isCancelled {
            if editing == nil { await load() }
            let sending = drafts.contains { $0.status == "confirmed" }
            try? await Task.sleep(nanoseconds: (sending ? 5 : 60) * 1_000_000_000)
        }
    }

    private func delete(_ d: HevyDraft) async {
        guard let id = d.id else { return }
        do {
            store.offerUndo(try await API(creds: store.creds).rpc("app_hevy_draft_delete", json: ["p_id": id]), fallback: "draft")
            await load()
        } catch {
            self.error = APIError.describe(error)
        }
    }
}

/// One session in a list: title, when, what was done.
struct HevySessionRow: View {
    let workout: HevyWorkout

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(workout.title).font(.subheadline.weight(.semibold))
                if workout.fromApp { Image(systemName: "iphone").font(.caption2).foregroundStyle(.secondary) }
            }
            Text(workout.start.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().hour().minute()))
                .font(.caption).foregroundStyle(.secondary)
            Text(workout.summary).font(.caption2).foregroundStyle(.secondary)
        }
    }
}

/// Every synced session (the Training screen shows the latest few above the muscles).
struct HevySessionsList: View {
    let workouts: [HevyWorkout]
    let onEdit: (HevyDraft) -> Void

    var body: some View {
        List {
            ForEach(workouts) { w in
                NavigationLink {
                    HevyWorkoutDetail(workout: w, open: onEdit)
                } label: {
                    HevySessionRow(workout: w)
                }
            }
        }
        .navigationTitle("Sessions")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// One workout from Hevy: its exercises and sets; copy it as a new workout, or edit it in Hevy.
struct HevyWorkoutDetail: View {
    let workout: HevyWorkout
    let open: (HevyDraft) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            Section {
                LabeledContent("When", value: workout.start.formatted(.dateTime.weekday(.wide).month().day().hour().minute()))
                LabeledContent("Length", value: "\(Int(workout.end.timeIntervalSince(workout.start) / 60)) min")
                if let r = workout.routine { LabeledContent("Routine", value: r) }
                if !workout.description.isEmpty { Text(workout.description).font(.footnote) }
            }
            ForEach(workout.exercises) { e in
                Section(e.title) {
                    ForEach(Array(e.sets.enumerated()), id: \.offset) { i, s in
                        HStack {
                            Text("\(i + 1)").font(.caption).foregroundStyle(.secondary).frame(width: 18)
                            Text(s.line(e.fields)).font(.subheadline)
                        }
                    }
                    if !e.notes.isEmpty { Text(e.notes).font(.caption).foregroundStyle(.secondary) }
                }
            }
            Section {
                Button { dismiss(); open(HevyDraft(from: workout, edit: false)) } label: {
                    Label("Copy as a new workout", systemImage: "doc.on.doc")
                }
                Button { dismiss(); open(HevyDraft(from: workout, edit: true)) } label: {
                    Label("Edit in Hevy", systemImage: "pencil")
                }
                .disabled(workout.hasRoutine)
            } footer: {
                Text(workout.hasRoutine
                     ? "A routine workout is edited in Hevy itself (Hevy's API can't keep its routine link, which the machine series per gym rely on). Copy works. Deleting is in Hevy too."
                     : "Edit sends the changed workout to Hevy after you confirm. Deleting a workout is only in Hevy (its API has no delete).")
            }
        }
        .navigationTitle(workout.title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - The editor

/// Add / edit a workout (a draft): title, start and end (any past day), exercises from Hevy's templates (the ones
/// used most first) with their sets in lb / reps / time / miles by the exercise's type. Save keeps it as a draft;
/// Send asks first, then queues it for Hevy.
struct WorkoutEditView: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    @State var draft: HevyDraft
    let templates: [HevyTemplate]
    let workouts: [HevyWorkout]
    @State private var picking = false
    @State private var confirmSend = false
    @State private var busy = false
    @State private var error: String?

    private let rpes: [Double] = [6, 7, 7.5, 8, 8.5, 9, 9.5, 10]

    var body: some View {
        OwnStack {
            Form {
                if draft.source == "ai" && (draft.request != nil || draft.aiNotes != nil) {
                    Section {
                        if let r = draft.request { Text("“\(r)”").font(.footnote) }
                        if let n = draft.aiNotes {
                            Label(n, systemImage: "questionmark.circle").font(.footnote).foregroundStyle(Theme.warn)
                        }
                    } header: { Text("Drafted by the AI") } footer: { Text("Check what it guessed, then Send.") }
                }
                if let e = error ?? (draft.status == "failed" ? draft.error : nil) {
                    Section { Text(e).font(.footnote).foregroundStyle(.red) }
                }
                if !draft.problems.isEmpty && error == nil {
                    Section("To fix") {
                        ForEach(draft.problems, id: \.self) { Text($0).font(.footnote).foregroundStyle(.orange) }
                    }
                }
                Section {
                    TextField("Title", text: $draft.title)
                    DatePicker("Start", selection: $draft.start, in: ...Date())
                    DatePicker("End", selection: $draft.end, in: draft.start...max(draft.start, Date()))
                    TextField("Notes", text: $draft.description, axis: .vertical).lineLimit(1...4)
                    Toggle("Private in Hevy", isOn: $draft.isPrivate)
                } footer: {
                    if draft.mode == "update" { Text("An edit of the workout already in Hevy: Send replaces it there.") }
                }
                ForEach($draft.exercises) { $e in
                    Section {
                        ForEach($e.sets) { $s in setRow($s, fields: e.fields, index: e.sets.firstIndex(where: { $0.id == s.id }) ?? 0) }
                            .onDelete { $e.wrappedValue.sets.remove(atOffsets: $0) }
                        Button {
                            $e.wrappedValue.sets.append(e.sets.last.map { HevySet(copying: $0) } ?? HevySet())
                        } label: { Label("Add set", systemImage: "plus") }
                        TextField("Exercise notes", text: $e.notes)
                            .font(.footnote)
                        if let g = e.guessed {
                            Label("Guessed: \(g)", systemImage: "questionmark.circle").font(.caption).foregroundStyle(Theme.warn)
                        }
                    } header: {
                        HStack {
                            Text(e.title)
                            Spacer()
                            Menu {
                                Button("Move up") { move(e.id, by: -1) }
                                Button("Move down") { move(e.id, by: 1) }
                                Button("Remove exercise", role: .destructive) { draft.exercises.removeAll { $0.id == e.id } }
                            } label: { Image(systemName: "ellipsis.circle") }
                        }
                    }
                }
                Section {
                    Button { picking = true } label: { Label("Add exercise", systemImage: "plus.circle") }
                }
                Section {
                    Button {
                        confirmSend = true
                    } label: {
                        Label(draft.mode == "update" ? "Send the edit to Hevy" : "Send to Hevy", systemImage: "paperplane")
                    }
                    .disabled(busy || draft.exercises.isEmpty || draft.title.trimmingCharacters(in: .whitespaces).isEmpty)
                    if draft.id != nil {
                        Button("Delete draft", role: .destructive) { Task { await deleteDraft() } }.disabled(busy)   // Undo follows
                    }
                } footer: {
                    Text("Nothing goes to Hevy until you confirm. Then it's sent within a minute and shows under In Hevy.")
                }
            }
            .navigationTitle(draft.id == nil ? (draft.mode == "update" ? "Edit workout" : "New workout") : "Draft")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save draft") { Task { if await save() != nil { dismiss() } } }.disabled(busy)
                }
            }
            .sheet(isPresented: $picking) {
                HevyTemplatePicker(templates: templates) { t in add(t) }
            }
            .confirmationDialog(draft.mode == "update" ? "Replace this workout in Hevy?" : "Send this workout to Hevy?",
                                isPresented: $confirmSend, titleVisibility: .visible) {
                Button(draft.mode == "update" ? "Send the edit" : "Send") { Task { await send() } }
            } message: {
                Text("\(draft.title), \(draft.start.formatted(date: .abbreviated, time: .shortened)): \(draft.exercises.count) exercises, \(draft.exercises.reduce(0) { $0 + $1.sets.count }) sets.")
            }
        }
    }

    private func setRow(_ s: Binding<HevySet>, fields f: HevyFields, index: Int) -> some View {
        HStack(spacing: 8) {
            Menu {
                Button("Normal") { s.wrappedValue.type = "normal" }
                Button("Warm-up") { s.wrappedValue.type = "warmup" }
                Button("Failure") { s.wrappedValue.type = "failure" }
                Button("Drop set") { s.wrappedValue.type = "dropset" }
            } label: {
                Text(s.wrappedValue.type == "warmup" ? "W" : s.wrappedValue.type == "failure" ? "F"
                     : s.wrappedValue.type == "dropset" ? "D" : "\(index + 1)")
                    .font(.subheadline.monospacedDigit().weight(.semibold))
                    .foregroundStyle(s.wrappedValue.type == "normal" ? Color.primary : Color.orange)
                    .frame(width: 22)
            }
            if f.weight { field(f.weightLabel, text: s.lb, decimal: true) }
            if f.reps { field("reps", text: s.reps, decimal: false) }
            if f.distance { field(f.distanceInMeters ? "m" : "mi", text: s.distance, decimal: true) }
            if f.duration { field("m:ss", text: s.time, decimal: true, width: 64) }
            if f.custom { field(f.customLabel, text: s.custom, decimal: false) }
            Spacer(minLength: 0)
            Menu {
                Button("No RPE") { s.wrappedValue.rpe = nil }
                ForEach(rpes, id: \.self) { r in Button("RPE \(Fmt.num(r))") { s.wrappedValue.rpe = r } }
            } label: {
                Text(s.wrappedValue.rpe.map { "@" + Fmt.num($0) } ?? "RPE")
                    .font(.caption).foregroundStyle(s.wrappedValue.rpe == nil ? Color.secondary : Color.primary)
            }
        }
    }

    private func field(_ unit: String, text: Binding<String>, decimal: Bool, width: CGFloat = 54) -> some View {
        HStack(spacing: 2) {
            TextField(unit, text: text)
                .keyboardType(decimal ? (unit == "m:ss" ? .numbersAndPunctuation : .decimalPad) : .numberPad)
                .multilineTextAlignment(.trailing)
                .frame(width: width)
            Text(unit).font(.caption2).foregroundStyle(.secondary)
        }
    }

    private func move(_ id: UUID, by d: Int) {
        guard let i = draft.exercises.firstIndex(where: { $0.id == id }) else { return }
        let j = i + d
        guard j >= 0, j < draft.exercises.count else { return }
        draft.exercises.swapAt(i, j)
    }

    /// A new exercise starts with the last session's sets of it (or one empty set).
    private func add(_ t: HevyTemplate) {
        let last = workouts.lazy.compactMap { w in w.exercises.first { $0.templateId == t.id } }.first
        let sets = last?.sets.map { HevySet(copying: $0) } ?? [HevySet()]
        draft.exercises.append(HevyExercise(templateId: t.id, title: t.title, type: t.type, sets: sets))
    }

    @discardableResult
    private func save() async -> HevyDraft? {
        busy = true
        defer { busy = false }
        do {
            let d = try await API(creds: store.creds).rpc("app_hevy_draft_save", json: ["p": draft.json])
            guard let j = try JSONSerialization.jsonObject(with: d) as? [String: Any] else { return nil }
            let saved = HevyDraft(j)
            draft.id = saved.id
            draft.status = saved.status
            draft.problems = saved.problems
            error = nil
            return saved
        } catch {
            self.error = Self.message(error)
            return nil
        }
    }

    private func send() async {
        guard let saved = await save(), let id = saved.id else { return }
        busy = true
        defer { busy = false }
        do {
            _ = try await API(creds: store.creds).rpc("app_hevy_draft_confirm", json: ["p_id": id])
            dismiss()
        } catch {
            self.error = Self.message(error)
        }
    }

    private func deleteDraft() async {
        guard let id = draft.id else { dismiss(); return }
        do {
            store.offerUndo(try await API(creds: store.creds).rpc("app_hevy_draft_delete", json: ["p_id": id]), fallback: "draft")
            dismiss()
        } catch {
            self.error = Self.message(error)
        }
    }

    /// PostgREST's {"message": ...} when there is one.
    static func message(_ e: Error) -> String {
        if let api = e as? APIError, case .http(_, let body) = api, let d = body.data(using: .utf8),
           let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any], let m = j["message"] as? String {
            return m
        }
        return APIError.describe(e)
    }
}

extension HevySet {
    /// The same values under a new id (a copied set is its own row).
    init(copying s: HevySet) {
        self.init()
        type = s.type; lb = s.lb; reps = s.reps; time = s.time; distance = s.distance; custom = s.custom; rpe = s.rpe
    }
}

/// Hevy's exercise templates, searchable; the ones done before first (most often first), then all of them.
struct HevyTemplatePicker: View {
    let templates: [HevyTemplate]
    let pick: (HevyTemplate) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""

    private var matches: [HevyTemplate] {
        let words = search.lowercased().split(separator: " ")
        return words.isEmpty ? templates : templates.filter { t in
            let hay = (t.title + " " + t.equipment + " " + t.muscle).lowercased()
            return words.allSatisfy { hay.contains($0) }
        }
    }

    var body: some View {
        OwnStack {
            List {
                let used = matches.filter { $0.uses > 0 }
                let rest = matches.filter { $0.uses == 0 }
                if !used.isEmpty {
                    Section("Done before") { ForEach(used) { row($0) } }
                }
                Section(used.isEmpty ? "Exercises" : "All exercises") { ForEach(rest) { row($0) } }
            }
            .overlay {
                if templates.isEmpty { ContentUnavailableView("Loading Hevy's exercises…", systemImage: "dumbbell") }
            }
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Bench, curl, run…")
            .navigationTitle("Add exercise")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }

    private func row(_ t: HevyTemplate) -> some View {
        Button {
            pick(t)
            dismiss()
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(t.title).font(.subheadline).foregroundStyle(.primary)
                Text([t.muscle.replacingOccurrences(of: "_", with: " "), t.equipment.replacingOccurrences(of: "_", with: " "),
                      t.uses > 0 ? "done \(t.uses)×" : ""].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
    }
}
