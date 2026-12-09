import SwiftUI

/// Why I take a supplement (food.supplement_reason), on every supplement sheet: my reasons with the measures that track
/// each (mapped from the words, or picked by the AI) and my own numbers for them (days on vs off), and what research
/// says for that use (the PC's research worker, weekly and whenever a reason is added or edited). Add / edit / delete
/// here (public.app_supplement_reasons / _save / _delete); the Changes review, the AI summaries and the questions use them.
struct SupplementReasonsSection: View {
    @EnvironmentObject var store: Store
    let key: String
    var taken = true
    var version = 0                     // bumped when a reason is saved elsewhere (an AI answer's "Remember")
    @State private var reasons: [[String: Any]] = []
    @State private var editing: ReasonEdit?
    @State private var error: String?

    var body: some View {
        Group {
        Section {
            if reasons.isEmpty {
                Text(taken ? "No reason saved yet. Add why you take it: the reviews and the AI judge it against that, not only your outcome groups."
                           : "No reason saved. Add why you'd take it: the AI answers use it.")
                    .font(.system(size: 13)).foregroundStyle(Theme.muted)
            }
            ForEach(Array(reasons.enumerated()), id: \.offset) { _, r in
                Button { editing = ReasonEdit(raw: r) } label: { row(r) }.buttonStyle(.plain)
            }
            Button { editing = ReasonEdit(raw: [:]) } label: { Label("Add a reason", systemImage: "plus") }
            if let error { Text(error).font(.system(size: 12)).foregroundStyle(.red) }
        } header: {
            Text(taken ? "Why I take it" : "Why I'd take it")
        } footer: {
            Text("Tap one to edit or delete it.")
        }
        .task(id: version) { await load() }
        .sheet(item: $editing) { e in ReasonEditSheet(key: key, edit: e) { await load() } }
        RecentlyDeletedSection(area: "reasons", include: { $0.key == key }, limit: 5)   // this supplement's, with Restore
        }
        .onChange(of: store.deletedChange) { _, _ in Task { await load() } }   // an Undo / Restore
        .loadsRecentlyDeleted("reasons")
    }

    private func row(_ r: [String: Any]) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text((r["target"] as? String).map { "For " + $0 } ?? (r["reason"] as? String ?? ""))
                .font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text)
            if r["target"] as? String != nil, let why = r["reason"] as? String {
                Text(why).font(.system(size: 13)).foregroundStyle(Theme.sub)
            }
            if let res = r["research"] as? [String: Any], let g = res["grade"] as? String {
                HStack(spacing: 6) {
                    Text("Research for it").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.muted)
                    if let e = (res["effect"] as? NSNumber)?.doubleValue, g != "none" {
                        Text(String(format: "%+.2f", e)).font(.system(size: 12).monospacedDigit())
                            .foregroundStyle(e > 0 ? Theme.good : e < 0 ? Color.red : Theme.muted)
                    }
                    Pill(text: g, kind: g == "strong" ? .good : g == "moderate" ? .info : .warn)
                }
                if let s = res["summary"] as? String, !s.isEmpty { Text(s).font(.system(size: 12)).foregroundStyle(Theme.muted) }
                ForEach(Array((res["citations"] as? [[String: Any]] ?? []).enumerated()), id: \.offset) { _, c in
                    let t = (c["title"] as? String ?? "") + ((c["year"] as? NSNumber).map { " (\($0.intValue))" } ?? "")
                    if let u = DiscoverySheet.link(c) { Link(t, destination: u).font(.system(size: 12)) }
                    else { Text(t).font(.system(size: 12)).foregroundStyle(Theme.muted) }
                }
            } else if taken {
                Text("Research for this use: the PC's research job adds it shortly.").font(.system(size: 12)).foregroundStyle(Theme.muted)
            }
            ForEach(Array((r["metrics"] as? [[String: Any]] ?? []).enumerated()), id: \.offset) { _, m in
                Text(Self.ownLine(m)).font(.system(size: 12)).foregroundStyle(Theme.muted)
            }
            if (r["metrics"] as? [[String: Any]] ?? []).isEmpty {
                Text("No tracked measure matched this reason.").font(.system(size: 12)).foregroundStyle(Theme.muted)
            }
        }
        .padding(.vertical, 2)
    }

    /// "Deep Sleep (Watch) Minutes: 13.4 on days on (17), no days off · last 30 days 21.3"
    static func ownLine(_ m: [String: Any]) -> String {
        func n(_ k: String) -> Double? { (m[k] as? NSNumber)?.doubleValue }
        func f(_ v: Double) -> String { abs(v) >= 100 ? String(format: "%.0f", v) : String(format: "%.1f", v) }
        let name = m["name"] as? String ?? "?"
        let days = (m["days"] as? NSNumber)?.intValue ?? 0
        if days == 0 { return name + ": no days logged yet" }
        let on = (m["days_on"] as? NSNumber)?.intValue ?? 0, off = (m["days_off"] as? NSNumber)?.intValue ?? 0
        var parts: [String] = []
        if let a = n("mean_on") { parts.append("\(f(a)) on days taken (\(on))") }
        if let b = n("mean_off") { parts.append("\(f(b)) on days off (\(off))") } else { parts.append("no days off to compare") }
        if let r = n("mean_30d") { parts.append("last 30 days \(f(r))") }
        return name + ": " + parts.joined(separator: " · ")
    }

    private func load() async {
        do {
            let d = try await API(creds: store.creds).rpc("app_supplement_reasons", json: ["p_key": key])
            reasons = (try JSONSerialization.jsonObject(with: d) as? [[String: Any]]) ?? []
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}

struct ReasonEdit: Identifiable {
    let raw: [String: Any]
    var id: String { (raw["id"] as? NSNumber).map { "\($0.intValue)" } ?? "new" }
    var rid: Int? { (raw["id"] as? NSNumber)?.intValue }
}

/// Add or edit one reason: my words, and what it's for in a few words (that picks the measures that track it).
struct ReasonEditSheet: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    let key: String
    let edit: ReasonEdit
    var saved: () async -> Void
    @State private var reason = ""
    @State private var target = ""
    @State private var error: String?
    @State private var busy = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("What it's for (e.g. sleep)", text: $target)
                    TextField("Why, in your words", text: $reason, axis: .vertical).lineLimit(2...5)
                } footer: {
                    Text("What it's for picks the measures that track it (e.g. sleep: the watch's sleep stages) and is what the research job looks up.")
                }
                if edit.rid != nil {
                    Section { Button("Delete this reason", role: .destructive) { delete() } }
                }
                if let error { Section { Text(error).foregroundStyle(.red) } }
            }
            .navigationTitle(edit.rid == nil ? "Add a reason" : "Edit reason")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .disabled(busy || (reason.trimmingCharacters(in: .whitespaces).isEmpty && target.trimmingCharacters(in: .whitespaces).isEmpty))
                }
            }
            .onAppear {
                reason = edit.raw["reason"] as? String ?? ""
                target = edit.raw["target"] as? String ?? ""
            }
        }
    }

    private func save() {
        busy = true
        Task {
            let t = target.trimmingCharacters(in: .whitespacesAndNewlines)
            let r = reason.trimmingCharacters(in: .whitespacesAndNewlines)
            var body: [String: Any] = ["p_key": key, "p_reason": r.isEmpty ? t : r]
            if !t.isEmpty { body["p_target"] = t }
            if let id = edit.rid { body["p_id"] = id }
            do {
                _ = try await API(creds: store.creds).rpc("app_supplement_reason_save", json: body)
                await saved()
                dismiss()
            } catch {
                self.error = error.localizedDescription
            }
            busy = false
        }
    }

    private func delete() {
        guard let id = edit.rid else { return }
        Task {
            do {
                store.offerUndo(try await API(creds: store.creds).rpc("app_supplement_reason_delete", json: ["p_id": id]),
                                fallback: "reason")   // Undo (UndoDelete.swift)
                await saved()
                dismiss()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

/// Questions about one supplement (app-insight 'recs' ask with its key): research rows, my data, dose, price,
/// interactions, my reasons and their measures as context; web search for other uses and the papers; an answer that
/// hears a reason offers "Remember" (saved to Why I take it).
struct SupplementAskSection: View {
    let page: String                     // supplements | supplements_discovery
    let key: String
    let name: String
    var taken = true
    var onRemember: () async -> Void

    var body: some View {
        Section {
            SectionAsk(page: .recs(page), section: ISection(type: "supplement", title: name, followups: starters),
                       item: key, startExpanded: true, onRemember: onRemember)
        } header: {
            Text("Ask AI")
        } footer: {
            Text("Answers use the research, your data and why you take it, and search the papers. Say why you take it in a question and it offers to remember it.")
        }
    }

    private var starters: [String] {
        taken ? ["What else is \(name) used for?", "Is my dose right for why I take it?", "What does my own data show for \(name)?"]
              : ["Would \(name) help with why I'd take it?", "What dose and form do the trials use?", "Does \(name) interact with what I take?"]
    }
}
