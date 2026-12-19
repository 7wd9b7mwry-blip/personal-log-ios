import SwiftUI

/// Muse inbox (public.app_muse_notes, migration 20261224610500): notes Claude or the system left for Meta Muse
/// (scripts/muse_note.py), which Muse reads with its connector tool `notes` ("check your Claude notes") and marks
/// read with an optional reply. Read-only here: unread first, then each note's read time and Muse's reply.
/// Opened from Work sessions.
struct MuseInboxView: View {
    struct Note: Identifiable {
        let id: Int, at: Date, author: String, title: String, body: String, tags: [String], high: Bool
        let expires: Date?, readAt: Date?, readNote: String?, ref: String?
        var expired: Bool { readAt == nil && (expires.map { $0 < Date() } ?? false) }
    }

    @EnvironmentObject var store: Store
    @State private var notes: [Note] = []
    @State private var error: String?
    @State private var loaded = false

    private func date(_ v: Any?) -> Date? { (v as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) } }

    private func load() async {
        do {
            let d = try await API(creds: store.creds).rpc("app_muse_notes")
            let rows = (try? JSONSerialization.jsonObject(with: d) as? [[String: Any]]) ?? []
            notes = rows.compactMap { r in
                guard let id = (r["id"] as? NSNumber)?.intValue else { return nil }
                return Note(id: id, at: date(r["at"]) ?? Date(), author: r["author"] as? String ?? "",
                            title: r["title"] as? String ?? "", body: r["body"] as? String ?? "",
                            tags: r["tags"] as? [String] ?? [], high: (r["priority"] as? String) == "high",
                            expires: date(r["expires_at"]), readAt: date(r["read_at"]),
                            readNote: r["read_note"] as? String, ref: r["ref"] as? String)
            }
            error = nil
        } catch {
            self.error = APIError.describe(error)
        }
        loaded = true
    }

    var body: some View {
        let unread = notes.filter { $0.readAt == nil && !$0.expired }
        let rest = notes.filter { $0.readAt != nil || $0.expired }
        List {
            if let e = error { Text(e).font(.footnote).foregroundStyle(.red) }
            Section {
                if unread.isEmpty && loaded { Text("Nothing waiting for Muse.").foregroundStyle(.secondary) }
                ForEach(unread) { row($0) }
            } header: {
                Text("Unread by Muse")
            } footer: {
                Text("Ask Muse \"check your Claude notes\": it reads these, acts on them or tells you, and marks each read.")
            }
            if !rest.isEmpty {
                Section("Read") { ForEach(rest) { row($0) } }
            }
        }
        .navigationTitle("Muse inbox")
        .task { await load() }
        .refreshable { await load() }
    }

    @ViewBuilder private func row(_ n: Note) -> some View {
        NavigationLink {
            List {
                Section {
                    Text(n.title).font(.headline)
                    if let md = try? AttributedString(markdown: n.body, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) {
                        Text(md)
                    } else {
                        Text(n.body)
                    }
                }
                Section {
                    LabeledContent("From", value: n.author)
                    LabeledContent("Left", value: Fmt.ago(n.at))
                    if n.high { LabeledContent("Priority", value: "high") }
                    if !n.tags.isEmpty { LabeledContent("Tags", value: n.tags.joined(separator: ", ")) }
                    if let e = n.expires { LabeledContent(n.expired ? "Expired" : "Expires", value: Fmt.ago(e)) }
                    if let r = n.ref, !r.isEmpty { LabeledContent("Ref", value: r) }
                }
                Section("Muse") {
                    if let r = n.readAt {
                        LabeledContent("Read", value: Fmt.ago(r))
                        if let t = n.readNote, !t.isEmpty { Text(t) }
                    } else {
                        Text(n.expired ? "Expired before Muse read it." : "Not read yet.").foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("Note #\(n.id)")
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    if n.high { Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange) }
                    Text(n.title).lineLimit(2)
                }
                Text("\(n.author) · \(Fmt.ago(n.at))" + (n.readAt != nil ? " · read" : n.expired ? " · expired" : ""))
                    .font(.caption).foregroundStyle(.secondary)
                if let t = n.readNote, !t.isEmpty {
                    Text("Muse: " + t).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
            }
        }
    }
}
