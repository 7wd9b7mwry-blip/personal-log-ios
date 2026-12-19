import SwiftUI

/// MVP blockers (the user, 2026-12-18: "any blockers on the MVP (not just marketing but if a step is needed to make
/// further progress on MVP)"): venture.blocker via app_venture_blocker. A prototype shift files one when the next
/// step needs a decision, an account, a device test, a review...; the user answers here, the next shift acts on it.
enum VenBlocker {
    static func whoLabel(_ w: String) -> String {
        switch w {
        case "user": return "Needs you"
        case "outside": return "Waiting on someone else"
        default: return "Agents working on it"
        }
    }
    static func color(_ b: [String: Any]) -> Color {
        let st = b["status"] as? String ?? "open"
        if st == "resolved" { return .green }
        if st == "dropped" { return .secondary }
        if st == "answered" { return .blue }
        return (b["who"] as? String) == "user" ? .orange : .secondary
    }
}

/// The idea page's blockers: open ones first, the rest under a disclosure.
struct VentureBlockersSection: View {
    let items: [[String: Any]]
    let changed: () async -> Void

    var body: some View {
        let live = items.filter { ["open", "answered"].contains($0["status"] as? String ?? "") }
        let past = items.filter { !["open", "answered"].contains($0["status"] as? String ?? "") }
        if !items.isEmpty {
            Section {
                if live.isEmpty { Text("Nothing blocking the MVP right now.").foregroundStyle(.secondary) }
                ForEach(Array(live.enumerated()), id: \.offset) { _, b in VentureBlockerRow(b: b, changed: changed) }
                if !past.isEmpty {
                    DisclosureGroup("Resolved (\(past.count))") {
                        ForEach(Array(past.enumerated()), id: \.offset) { _, b in VentureBlockerRow(b: b, changed: changed) }
                    }
                }
            } header: { Text("Blockers") }
        }
    }
}

/// Every line's live blockers, the ones that need you first.
struct VentureBlockersView: View {
    @EnvironmentObject var store: Store
    @State private var items: [[String: Any]] = []
    @State private var error: String?

    var body: some View {
        List {
            if let error { Text(error).font(.footnote).foregroundStyle(.red) }
            if items.isEmpty { Text("Nothing is blocking an MVP.").foregroundStyle(.secondary) }
            ForEach(Array(items.enumerated()), id: \.offset) { _, b in
                Section { VentureBlockerRow(b: b, showLine: true) { await load() } }
            }
        }
        .navigationTitle("MVP blockers")
        .task { await load() }
        .refreshable { await load() }
        .trackScreen("Venture blockers")
    }

    private func load() async {
        do {
            items = try await Ven.call("app_venture_blocker", ["status": "live"], store.creds) as? [[String: Any]] ?? []
            error = nil
        } catch { self.error = APIError.describe(error) }
    }
}

/// One blocker: what it blocks and exactly what would unblock it; answer (or tap an option), mark done or not doing.
struct VentureBlockerRow: View {
    @EnvironmentObject var store: Store
    let b: [String: Any]
    var showLine = false
    let changed: () async -> Void
    @State private var answer = ""
    @State private var error: String?
    @State private var busy = false

    var body: some View {
        let status = b["status"] as? String ?? "open"
        let who = b["who"] as? String ?? "user"
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top) {
                Text(b["title"] as? String ?? "").font(.subheadline.bold())
                Spacer()
                Text(status == "open" ? VenBlocker.whoLabel(who) : Hunt.cap(status)).font(.caption.bold())
                    .foregroundStyle(VenBlocker.color(b))
            }
            if showLine, let id = Hunt.int(b["line_id"]) {
                HStack(spacing: 6) {
                    if let st = b["line_stage"] as? String {
                        Text(Ven.stageLabel(st)).font(.caption2.bold()).foregroundStyle(Ven.stageColor(st))
                    }
                    NavigationLink { VentureLineView(id: id) } label: {
                        Text(b["line_title"] as? String ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }
            Text(b["need"] as? String ?? "").font(.callout).textSelection(.enabled)
            if let w = b["why"] as? String { Text(w).font(.caption).foregroundStyle(.secondary) }
            if let a = b["answer"] as? String { Text("You: " + a).font(.caption).foregroundStyle(.blue) }
            if let n = b["resolved_note"] as? String { Text("Done: " + n).font(.caption).foregroundStyle(.green) }
            if let at = Hunt.ago(b["created_at"]) { Text("Filed " + at).font(.caption2).foregroundStyle(.secondary) }
            if let error { Text(error).font(.footnote).foregroundStyle(.red) }
            if status == "open" || status == "answered" {
                let opts = b["options"] as? [String] ?? []
                if !opts.isEmpty && status == "open" {
                    HStack {
                        ForEach(opts, id: \.self) { o in
                            Button(o) { Task { await send(["answer": o]) } }.buttonStyle(.bordered).disabled(busy)
                        }
                    }
                }
                HStack {
                    TextField(status == "answered" ? "Add to your answer" : "Answer or what you did", text: $answer, axis: .vertical)
                        .textFieldStyle(.roundedBorder)
                    Button("Send") { Task { await send(["answer": answer]) } }
                        .disabled(busy || answer.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                HStack {
                    Button { Task { await send(["status": "resolved", "note": "Marked done in the app"]) } } label: {
                        Label("Done", systemImage: "checkmark")
                    }.buttonStyle(.bordered).tint(.green).disabled(busy)
                    Button { Task { await send(["status": "dropped", "note": "Not doing this (the app)"]) } } label: {
                        Label("Not doing", systemImage: "xmark")
                    }.buttonStyle(.bordered).disabled(busy)
                }
            }
        }
    }

    private func send(_ p: [String: Any]) async {
        busy = true
        defer { busy = false }
        do {
            _ = try await Ven.call("app_venture_blocker", p.merging(["id": Hunt.int(b["id"]) ?? 0]) { a, _ in a }, store.creds)
            answer = ""
            error = nil
            await changed()
        } catch { self.error = APIError.describe(error) }
    }
}
