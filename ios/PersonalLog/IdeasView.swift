import SwiftUI

/// A feature request or idea (analysis.feature_request): logged even when it is only an idea, with how sure we are:
/// idea, likely, ready (go ahead: Claude may build it).
struct Feature: Codable, Hashable, Identifiable {
    let id: Int
    var title: String
    var details: String
    var area: String?
    var confidence: String   // idea | likely | ready
    var status: String       // open | in progress | done | declined
    let source: String
    let updated_at: Date
    var effort: String?      // S | M | L
    var value: String?       // low | medium | high
    var risk: String?        // low | medium | high
    let score: Double?       // value x confidence x risk / effort (app_features)
    let rank: Int?           // 1 = do next: its place in the shared backlog of ideas + issues (analysis.work_backlog)
    let priority: Int?       // 1-100, higher = sooner (the filing agent, the daily AI re-rank or a formula)
    let priority_reason: String?   // the AI re-rank's one line on why
    var comment_count: Int?  // analysis.item_comment (CommentsView.swift)
    var details_cut: Bool?   // the list's details are cut to 240 characters (app_ideas_list); IdeaView loads the full row
    var lane: String?        // build | polish (analysis.idea_lane, app_ideas_list): polish rows wait behind one row (#3585)
    var payoff: String?      // how the payoff is measured (the value gate's line)
    var payoff_due: String?  // done + 7 d (analysis.payoff_due); a date, kept as text
    var payoff_result: String?   // met | missed | partial | unmeasurable (analysis.payoff_record, #2523)
    var payoff_note: String?     // the numbers behind it
    @LossyOptionalArray var history: [Event]? = nil   // added / status / effort changes, oldest first

    struct Event: Codable, Hashable { var at: String?; var change: String?; var note: String? }

    /// The history as thread entries between the comments: "Status in progress"
    var events: [ThreadEvent] {
        (history ?? []).compactMap { (e: Event) -> ThreadEvent? in
            let t = [e.change, e.note].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
            return t.isEmpty ? nil : ThreadEvent(at: ThreadEvent.date(e.at), text: t.prefix(1).capitalized + String(t.dropFirst()))
        }
    }

    static let efforts = ["S", "M", "L"]
    static let levels = ["low", "medium", "high"]
    static func effortLabel(_ e: String) -> String {
        switch e { case "S": return "Small"; case "M": return "Medium"; default: return "Large" }
    }

    /// "#3 · small · high value · medium risk"
    var sizing: String? {
        let parts = [rank.map { "#\($0)" }, effort.map { Self.effortLabel($0).lowercased() },
                     value.map { "\($0) value" }, risk.flatMap { $0 == "low" ? nil : "\($0) risk" }].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    static let confidences = ["idea", "likely", "ready"]
    static let statuses = ["open", "in progress", "done", "declined"]

    var closed: Bool { status == "done" || status == "declined" }
    var polish: Bool { lane == "polish" && !closed }

    static func label(_ c: String) -> String {
        switch c {
        case "ready": return "Ready: go ahead"
        case "likely": return "Likely: needs a decision"
        default: return "Idea"
        }
    }
}

/// The ideas and feature requests (public.app_features): ready ones first, then likely, then ideas; done and declined
/// at the bottom. In each group the shared backlog order comes first (#rank across all open ideas + issues); the toolbar
/// menu switches to one ranked list. Swipe right to make one ready, left to delete; tap to open it (comments, history,
/// its attributes; IdeaView); + to add one.
struct IdeasView: View {
    @EnvironmentObject var store: Store
    @State private var features: [Feature] = []
    @State private var adding = false
    @State private var error: String?
    @State private var ranked = false
    @State private var closedTotal = 0
    @State private var allClosed = false
    @State private var showPolish = false

    private func reload() async { (features, closedTotal) = await store.fetchFeatures(allClosed: allClosed) }

    var body: some View {
        List {
            if let error { Text(error).foregroundStyle(.red).font(.footnote) }
            if ranked {
                let rows = features.filter { !$0.closed && !$0.polish }.sorted { ($0.rank ?? Int.max, $0.id) < ($1.rank ?? Int.max, $1.id) }
                Section {
                    ForEach(rows) { row($0) }
                } header: { Text("Do next first") } footer: {
                    Text("#rank is the place in one order across ideas and issues: the agent that files an item gives it a priority and an AI re-ranks them all together every day (Ideas & issues > By priority shows the bugs between them).")
                }
            } else {
                ForEach(Feature.confidences.reversed(), id: \.self) { c in
                    let rows = features.filter { !$0.closed && !$0.polish && $0.confidence == c }
                    if !rows.isEmpty {
                        Section(Feature.label(c)) { ForEach(rows) { row($0) } }
                    }
                }
            }
            // #3585: polish-lane ideas (value low or no decision / payoff; builders skip them) behind one row
            let polish = features.filter(\.polish).sorted { ($0.rank ?? Int.max, $0.id) < ($1.rank ?? Int.max, $1.id) }
            if !polish.isEmpty {
                Section {
                    DisclosureGroup("Polish (\(polish.count))", isExpanded: $showPolish) {
                        ForEach(polish) { row($0) }
                    }
                } footer: {
                    Text("Low value or no decision / payoff stated yet: builders skip these until one is filled in.")
                }
            }
            let closed = features.filter(\.closed)
            if !closed.isEmpty {
                Section("Done or declined") {
                    ForEach(closed) { row($0) }
                    if closed.count < closedTotal {
                        Button("Show all \(closedTotal)") { allClosed = true; Task { await reload() } }
                    }
                }
            }
            RecentlyDeletedSection(area: "ideas")   // deleted ideas, with Restore (UndoDelete.swift)
        }
        .overlay { if features.isEmpty { ContentUnavailableView("No ideas yet", systemImage: "lightbulb") } }
        .navigationTitle("Ideas")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Picker("Order", selection: $ranked) {
                        Text("By how sure").tag(false)
                        Text("One ranked list").tag(true)
                    }
                } label: { Image(systemName: "arrow.up.arrow.down") }
            }
            ToolbarItem(placement: .topBarTrailing) { Button { adding = true } label: { Image(systemName: "plus") } }
        }
        .sheet(isPresented: $adding, onDismiss: { Task { await reload() } }) { FeatureEditView(feature: nil) }
        .refreshable { await reload() }
        .task { await reload() }
        .onChange(of: store.deletedChange) { _, _ in Task { await reload() } }   // an Undo / Restore
        .loadsRecentlyDeleted("ideas")
    }

    private func row(_ f: Feature) -> some View {
        NavigationLink { IdeaView(feature: f) } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline) {
                    Text(f.title).foregroundStyle(f.closed ? .secondary : .primary)
                    Spacer(minLength: 4)
                    if let n = f.comment_count, n > 0 {
                        Label("\(n)", systemImage: "bubble.left").font(.caption2).foregroundStyle(.secondary)
                            .labelStyle(.titleAndIcon)
                    }
                }
                if !f.details.isEmpty {
                    Text(f.details).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                Text([f.sizing, f.area, f.status == "open" ? nil : f.status, f.source == "claude" ? "from a conversation" : nil]
                        .compactMap { $0 }.joined(separator: " · "))
                    .font(.caption2).foregroundStyle(.tertiary)
            }
        }
        .swipeActions(edge: .leading) {
            if f.confidence != "ready" && !f.closed {
                Button("Ready") { Task { error = await store.saveFeature(["id": f.id, "confidence": "ready"]); await reload() } }
                    .tint(.green)
            }
        }
        .swipeActions {
            Button("Delete", role: .destructive) {
                Task { error = await store.saveFeature(["id": f.id, "delete": true]); await reload() }
            }
            if !f.closed {
                Button("Decline") { Task { error = await store.saveFeature(["id": f.id, "status": "declined"]); await reload() } }
            }
        }
    }
}

/// Add an idea (feature nil) or change one.
struct FeatureEditView: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    let feature: Feature?
    @State private var title = ""
    @State private var details = ""
    @State private var area = ""
    @State private var confidence = "idea"
    @State private var status = "open"
    @State private var effort = ""
    @State private var value = ""
    @State private var risk = ""
    @State private var error: String?
    @State private var claude = false

    var body: some View {
        OwnStack {
            Form {
                Section {
                    TextField("What", text: $title)
                    TextField("Details", text: $details, axis: .vertical).lineLimit(3...8)
                    TextField("Area (app, watch, home, food ...)", text: $area)
                        .textInputAutocapitalization(.never)
                }
                Section {
                    Picker("How sure", selection: $confidence) {
                        ForEach(Feature.confidences, id: \.self) { Text(Feature.label($0)).tag($0) }
                    }
                    if feature != nil {
                        Picker("Status", selection: $status) {
                            ForEach(Feature.statuses, id: \.self) { Text($0.capitalized).tag($0) }
                        }
                    }
                } footer: { Text("Ready means Claude may go ahead and build it.") }
                Section {
                    Picker("Effort", selection: $effort) {
                        Text("Not set").tag("")
                        ForEach(Feature.efforts, id: \.self) { Text(Feature.effortLabel($0)).tag($0) }
                    }
                    Picker("Value", selection: $value) {
                        Text("Not set").tag("")
                        ForEach(Feature.levels, id: \.self) { Text($0.capitalized).tag($0) }
                    }
                    Picker("Risk", selection: $risk) {
                        Text("Not set").tag("")
                        ForEach(Feature.levels, id: \.self) { Text($0.capitalized).tag($0) }
                    }
                } footer: { Text("Its rank comes from one priority order across ideas and issues, re-ranked by an AI every day.") }
                if let f = feature, !f.closed {
                    Section {
                        Button { claude = true } label: { Label("Have Claude do this now", systemImage: "hammer") }
                    } footer: { Text("A Claude session on the PC builds it now: the Claude API first, up to $8.") }
                }
                if let error { Text(error).foregroundStyle(.red) }
            }
            .navigationTitle(feature == nil ? "New idea" : "Idea")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        Task {
                            var p: [String: Any] = ["title": title, "details": details, "area": area,
                                                    "confidence": confidence, "status": status,
                                                    "effort": effort, "value": value, "risk": risk]
                            if let feature { p["id"] = feature.id }
                            if let e = await store.saveFeature(p) { error = e } else { dismiss() }
                        }
                    }
                    .disabled(title.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .sheet(isPresented: $claude) {
                if let f = feature {
                    ClaudeDoView(featureID: f.id, issueID: nil, context: f.details.isEmpty ? f.title : "\(f.title)\n\(f.details)")
                }
            }
            .onAppear {
                if let f = feature {
                    title = f.title; details = f.details; area = f.area ?? ""; confidence = f.confidence; status = f.status
                    effort = f.effort ?? ""; value = f.value ?? ""; risk = f.risk ?? ""
                }
            }
        }
    }
}

/// One idea, laid out like an issue (IssueView): what it is, Have Claude do this now, its attributes as rows that save
/// at once (how sure, status, effort, value, risk, area, source), then the comment thread with its history in between
/// (CommentsView.swift). Edit changes the title and details.
struct IdeaView: View {
    @EnvironmentObject var store: Store
    @State var feature: Feature
    @State private var claude = false
    @State private var editing = false
    @State private var area = ""
    @State private var source = ""
    @State private var error: String?

    var body: some View {
        let f = feature
        ScrollView {
            VStack(spacing: 12) {
                Card(title: "#\(f.id) \(f.title)") {
                    HStack(spacing: 6) {
                        Pill(text: Feature.label(f.confidence), kind: f.closed ? .good : f.confidence == "ready" ? .warn : .info)
                        Text([f.sizing, f.status].compactMap { $0 }.joined(separator: " · "))
                            .font(.system(size: 13)).foregroundStyle(Theme.muted)
                    }
                    .padding(.bottom, 6)
                    if !f.details.isEmpty {
                        CardRow {
                            Text(f.details).font(.system(size: 14)).foregroundStyle(Theme.text)
                                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                        }
                    }
                    CardRow { Muted(text: "Updated \(CommentThread.when(f.updated_at))") }
                    if !f.closed {
                        CardRow {
                            Button { claude = true } label: { Label("Have Claude do this now", systemImage: "hammer") }
                                .font(.system(size: 14, weight: .semibold))
                        }
                    }
                }
                Card(title: "About it", intro: "Its #rank is its place among all open ideas and issues, re-ranked by an AI every day.") {
                    if !f.closed, let p = f.priority {
                        CardRow { Muted(text: "Priority \(p)" + (f.rank.map { " · #\($0)" } ?? "") + (f.priority_reason.map { ": \($0)" } ?? "")) }
                    }
                    // #2523: did the built idea's payoff land? (measured a week after done by the ideas shifts)
                    if let r = f.payoff_result, !r.isEmpty {
                        CardRow {
                            VStack(alignment: .leading, spacing: 4) {
                                Pill(text: "Payoff " + r, kind: r == "met" ? .good : r == "unmeasurable" ? .info : .warn)
                                if let n = f.payoff_note, !n.isEmpty {
                                    Text(n).font(.system(size: 13)).foregroundStyle(Theme.muted)
                                        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                                }
                            }
                        }
                    } else if let p = f.payoff, !p.isEmpty {
                        CardRow {
                            Muted(text: (f.status == "done" ? "Payoff not checked yet" + (f.payoff_due.map { " (due \($0.prefix(10)))" } ?? "")
                                                            : "Payoff") + ": " + p)
                        }
                    }
                    CardRow { PickerRow(label: "How sure", selection: bind("confidence", f.confidence),
                                        options: Feature.confidences.map { ($0, Feature.label($0)) }) }
                    CardRow { PickerRow(label: "Status", selection: bind("status", f.status),
                                        options: Feature.statuses.map { ($0, $0.capitalized) }) }
                    CardRow { PickerRow(label: "Effort", selection: bind("effort", f.effort ?? ""),
                                        options: [("", "Not set")] + Feature.efforts.map { ($0, Feature.effortLabel($0)) }) }
                    CardRow { PickerRow(label: "Value", selection: bind("value", f.value ?? ""),
                                        options: [("", "Not set")] + Feature.levels.map { ($0, $0.capitalized) }) }
                    CardRow { PickerRow(label: "Risk", selection: bind("risk", f.risk ?? ""),
                                        options: [("", "Not set")] + Feature.levels.map { ($0, $0.capitalized) }) }
                    CardRow { textRow("Area", $area, key: "area", placeholder: "app, watch, home, food ...") }
                    CardRow { textRow("Source", $source, key: "source", placeholder: "me, claude, research ...") }
                    if let error { Text(error).font(.system(size: 12)).foregroundStyle(.red) }
                }
                CommentThread(kind: "idea", itemID: f.id, events: f.events)
            }
            .padding(16)
        }
        .background(Theme.page.ignoresSafeArea())
        .navigationTitle("Idea")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Edit") { editing = true }.disabled(f.details_cut == true) } }
        .sheet(isPresented: $editing, onDismiss: { Task { await reload() } }) { FeatureEditView(feature: feature) }
        .sheet(isPresented: $claude) {   // DevRequestView.swift
            ClaudeDoView(featureID: f.id, issueID: nil, context: f.details.isEmpty ? f.title : "\(f.title)\n\(f.details)")
        }
        .onAppear { area = feature.area ?? ""; source = feature.source }
        .task { if feature.details_cut == true || feature.history == nil { await reload() } }   // the list's row is cut
        .refreshable { await reload() }
    }

    /// A menu row that saves its attribute as soon as it changes.
    private func bind(_ key: String, _ current: String) -> Binding<String> {
        Binding(get: { current }, set: { v in
            guard v != current else { return }
            Task { await save([key: v]) }
        })
    }

    private func textRow(_ label: String, _ text: Binding<String>, key: String, placeholder: String) -> some View {
        HStack {
            Text(label).font(.system(size: 14)).foregroundStyle(Theme.muted)
            TextField(placeholder, text: text).font(.system(size: 14)).multilineTextAlignment(.trailing)
                .textInputAutocapitalization(.never).submitLabel(.done)
                .onSubmit { Task { await save([key: text.wrappedValue]) } }
        }
    }

    private func save(_ p: [String: Any]) async {
        var p = p
        p["id"] = feature.id
        error = await store.saveFeature(p)
        await reload()
    }

    private func reload() async {
        if let f = await store.fetchFeature(feature.id) {
            feature = f
            area = f.area ?? ""
            source = f.source
        }
    }
}
