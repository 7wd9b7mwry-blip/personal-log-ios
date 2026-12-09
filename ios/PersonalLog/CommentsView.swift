import SwiftUI

/// A comment on an idea or an issue (analysis.item_comment, 2026-12-06): written by me, a Claude session or an agent.
/// Sessions read the thread before working on the item (analysis.feature_request_with_comments, fix_issues.py), so a
/// comment steers the work; they may add progress notes.
struct ItemComment: Decodable, Identifiable, Hashable {
    let id: Int
    let author: String   // me | claude | agent
    let body: String
    let at: Date
    let edited_at: Date?

    var who: String {
        switch author { case "me": return "You"; case "claude": return "Claude"; default: return "Agent" }
    }
}

/// A status change / edit in an item's history, shown in the thread between the comments.
struct ThreadEvent: Hashable {
    let at: Date?
    let text: String

    /// "2026-12-01" or a full timestamp
    static func date(_ s: String?) -> Date? {
        guard let s else { return nil }
        if let d = ModelSkillView.date(s) { return d }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.date(from: String(s.prefix(10)))
    }
}

extension Store {
    /// The live thread of one idea / issue, oldest first (public.app_comments).
    func fetchComments(kind: String, id: Int) async throws -> [ItemComment] {
        let data = try await API(creds: creds).rpc("app_comments", json: ["p_kind": kind, "p_id": id])
        return try Lenient.array(ItemComment.self, from: data, decoder: Self.isoDecoder)
    }

    /// Add {kind, item_id, body}, edit {id, body} or delete {id, delete: true} a comment (public.app_comment_save);
    /// nil when saved, else the error. A delete offers Undo.
    func saveComment(_ p: [String: Any]) async -> String? {
        do {
            let r = try await API(creds: creds).rpc("app_comment_save", json: ["p": p])
            if p["delete"] as? Bool == true { offerUndo(r, fallback: "comment") }   // Undo (UndoDelete.swift)
            return nil
        } catch {
            return APIError.describe(error)
        }
    }
}

/// The comment thread of an idea or issue, with its history (status changes) in between, oldest first; a box to add
/// one at the end. Long-press a comment to edit or delete it (Undo in the toast).
struct CommentThread: View {
    @EnvironmentObject var store: Store
    let kind: String     // idea | issue
    let itemID: Int
    var events: [ThreadEvent] = []
    @State private var comments: [ItemComment] = []
    @State private var draft = ""
    @State private var editing: ItemComment?
    @State private var editText = ""
    @State private var error: String?
    @State private var busy = false

    private enum Entry: Hashable { case comment(ItemComment), event(ThreadEvent) }

    private var entries: [Entry] {
        let all = comments.map { (Optional($0.at), Entry.comment($0)) } + events.map { ($0.at, Entry.event($0)) }
        return all.enumerated().sorted { a, b in
            (a.element.0 ?? .distantPast, a.offset) < (b.element.0 ?? .distantPast, b.offset)
        }.map(\.element.1)
    }

    var body: some View {
        Card(title: "Comments" + (comments.isEmpty ? "" : " · \(comments.count)"),
             intro: "Claude reads these before working on it.") {
            if entries.isEmpty { CardRow { Muted(text: "No comments or changes yet.") } }
            ForEach(entries, id: \.self) { e in
                switch e {
                case .comment(let c): commentRow(c)
                case .event(let ev):
                    CardRow {
                        Text((ev.at.map { Self.when($0) + " · " } ?? "") + ev.text)
                            .font(.system(size: 12)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            CardRow {
                HStack(alignment: .bottom, spacing: 8) {
                    TextField("Add a comment", text: $draft, axis: .vertical).lineLimit(1...6)
                        .font(.system(size: 14)).textFieldStyle(.roundedBorder)
                    Button { Task { await add() } } label: { Image(systemName: "arrow.up.circle.fill").font(.system(size: 26)) }
                        .disabled(busy || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                if let error { Text(error).font(.system(size: 12)).foregroundStyle(.red) }
            }
        }
        .task(id: itemID) { await reload() }
        .onChange(of: store.deletedChange) { _, _ in Task { await reload() } }   // a delete / Undo
        .sheet(item: $editing) { c in
            NavigationStack {
                Form { TextField("Comment", text: $editText, axis: .vertical).lineLimit(3...12) }
                    .navigationTitle("Edit comment").navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("Cancel") { editing = nil } }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Save") {
                                Task {
                                    error = await store.saveComment(["id": c.id, "body": editText])
                                    editing = nil
                                    await reload()
                                }
                            }
                            .disabled(editText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }
            }
            .presentationDetents([.medium, .large])
        }
    }

    private func commentRow(_ c: ItemComment) -> some View {
        CardRow {
            HStack(spacing: 6) {
                Text(c.who).font(.system(size: 12, weight: .semibold)).foregroundStyle(c.author == "me" ? Theme.accent : Theme.sub)
                Text(Self.when(c.at) + (c.edited_at == nil ? "" : " · edited")).font(.system(size: 12)).foregroundStyle(Theme.muted)
            }
            Text(c.body).font(.system(size: 14)).foregroundStyle(Theme.text).fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
        .contextMenu {
            Button { editText = c.body; editing = c } label: { Label("Edit", systemImage: "pencil") }
            Button(role: .destructive) {
                Task { error = await store.saveComment(["id": c.id, "delete": true]); await reload() }
            } label: { Label("Delete", systemImage: "trash") }
        }
    }

    private func reload() async {
        do { comments = try await store.fetchComments(kind: kind, id: itemID); error = nil }
        catch { self.error = APIError.describe(error) }
    }

    private func add() async {
        busy = true
        defer { busy = false }
        if let e = await store.saveComment(["kind": kind, "item_id": itemID, "body": draft]) { error = e; return }
        draft = ""
        await reload()
    }

    /// "Dec 6, 9:41 PM", or "Dec 1" for a day-only history entry
    static func when(_ d: Date) -> String {
        Calendar.current.component(.hour, from: d) == 0 && Calendar.current.component(.minute, from: d) == 0
            ? d.formatted(.dateTime.month(.abbreviated).day())
            : d.formatted(.dateTime.month(.abbreviated).day().hour().minute())
    }
}
