import SwiftUI

/// More > Resume > Job applications (phone request #31): DRY RUN ONLY, nothing is ever submitted (the database refuses
/// it). Postings added by link are read from their ATS on the PC (scripts/job_apply.py), every question is matched to
/// the application-question bank and drafted from the resume bank; questions it hasn't seen wait here for one answer,
/// reused on every later form. A complete draft waits for one tap: Approve (frozen answers + what a submission would send,
/// still not sent: phone request #59) or Not applying. Also the job-board assessment (captcha, account walls). RPCs:
/// public.app_jobs, app_job_answer, app_job_add, app_job_decide.
@MainActor
final class JobsModel: ObservableObject {
    struct Question: Identifiable { let id: Int; let question: String; let category: String; let mode: String
                                    let options: [String]; let suggested: String?; let answer: String?; let seen: Int }
    struct Answer: Identifiable { let id: Int; let label: String; let answer: String?; let source: String; let required: Bool; let why: String? }
    struct Posting: Identifiable { let id: Int; let company: String; let title: String; let ats: String; let status: String
                                   let note: String?; let url: String; let answers: [Answer]; let captcha: [String]
                                   let preview: Preview? }
    /// what a submission of an approved posting would send (dry run: nothing is sent)
    struct Preview { let route: String; let fields: Int; let files: [String]; let blockers: [String] }
    struct Board: Identifiable { let key: String; let name: String; let difficulty: String; let account: Bool?
                                 let captcha: String; let notes: String; let probe: String?; var id: String { key } }

    @Published var questions: [Question] = []
    @Published var answered: [Question] = []
    @Published var postings: [Posting] = []
    @Published var boards: [Board] = []
    @Published var error: String?

    private static func num(_ v: Any?) -> Int? { (v as? NSNumber)?.intValue ?? (v as? String).flatMap { Int($0) } }

    private static func question(_ o: [String: Any]) -> Question? {
        guard let id = num(o["id"]), let q = o["question"] as? String else { return nil }
        return Question(id: id, question: q, category: o["category"] as? String ?? "", mode: o["mode"] as? String ?? "fixed",
                        options: o["options"] as? [String] ?? [], suggested: o["suggested"] as? String,
                        answer: o["answer"] as? String, seen: num(o["seen"]) ?? 0)
    }

    private static func probeText(_ p: [String: Any]?) -> String? {
        guard let p = p, !p.isEmpty else { return nil }
        var parts: [String] = []
        if let c = p["captcha"] as? [String: Any] { parts.append(c.isEmpty ? "no captcha seen" : "captcha: " + c.keys.sorted().joined(separator: ", ")) }
        if let f = p["form_fetch"] as? String {
            parts.append(f == "ok" ? "form read (\(num(p["fields"]) ?? 0) fields, \(num(p["required"]) ?? 0) required)" : f)
        }
        if let s = p["static_form"] as? Bool, !s { parts.append("form built by JavaScript") }
        if let a = p["at"] as? String { parts.append("measured \(a)") }
        return parts.joined(separator: " · ")
    }

    func load(_ creds: Credentials) async {
        do {
            let d = try await API(creds: creds).rpc("app_jobs")
            let o = (try JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
            questions = (o["questions"] as? [[String: Any]] ?? []).compactMap(Self.question)
            answered = (o["answered"] as? [[String: Any]] ?? []).compactMap(Self.question)
            postings = (o["postings"] as? [[String: Any]] ?? []).compactMap { p in
                guard let id = Self.num(p["id"]) else { return nil }
                let ans = (p["answers"] as? [[String: Any]] ?? []).enumerated().map { i, a in
                    Answer(id: i, label: a["label"] as? String ?? "", answer: a["answer"] as? String,
                           source: a["source"] as? String ?? "none", required: a["required"] as? Bool ?? false, why: a["why"] as? String)
                }
                return Posting(id: id, company: p["company"] as? String ?? "", title: p["title"] as? String ?? "(reading…)",
                               ats: p["ats"] as? String ?? "", status: p["status"] as? String ?? "", note: p["note"] as? String,
                               url: p["url"] as? String ?? "", answers: ans,
                               captcha: ((p["captcha"] as? [String: Any]) ?? [:]).keys.sorted(),
                               preview: (p["submit_preview"] as? [String: Any]).map { v in
                                   Preview(route: v["route"] as? String ?? "", fields: (v["fields"] as? [Any])?.count ?? 0,
                                           files: (v["files"] as? [[String: Any]] ?? []).compactMap { $0["label"] as? String },
                                           blockers: v["blockers"] as? [String] ?? [])
                               })
            }
            boards = (o["boards"] as? [[String: Any]] ?? []).compactMap { b in
                guard let k = b["key"] as? String else { return nil }
                return Board(key: k, name: b["name"] as? String ?? k, difficulty: b["difficulty"] as? String ?? "",
                             account: b["account"] as? Bool, captcha: b["captcha"] as? String ?? "",
                             notes: b["notes"] as? String ?? "", probe: Self.probeText(b["probe"] as? [String: Any]))
            }
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    func call(_ name: String, _ p: [String: Any], _ creds: Credentials) async -> Bool {
        do {
            _ = try await API(creds: creds).rpc(name, json: ["p": p])
            await load(creds)
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }
}

struct JobsView: View {
    @EnvironmentObject var store: Store
    @StateObject private var model = JobsModel()
    @State private var answering: JobsModel.Question?
    @State private var addingLink = false

    var body: some View {
        List {
            if let e = model.error { Text(e).font(.footnote).foregroundStyle(.red) }
            Section {
                Label("Dry run: nothing is ever submitted, approved ones included", systemImage: "lock.shield").foregroundStyle(.orange)
                Button { addingLink = true } label: { Label("Add a posting link", systemImage: "link.badge.plus") }
            } footer: {
                Text("Greenhouse, Lever and Ashby forms are read and drafted on the PC (Lab \"Job applications: nightly dry-run drafts\", or by hand). Workday, iCIMS and Taleo need an account per employer, so they're only recorded.")
            }
            if !model.questions.isEmpty {
                Section {
                    ForEach(model.questions) { q in
                        Button { answering = q } label: { questionRow(q, detail: q.suggested.map { "Suggested: " + $0 }) }
                            .swipeActions {
                                Button("Dismiss", role: .destructive) {
                                    Task { _ = await model.call("app_job_answer", ["id": q.id, "dismiss": true], store.creds) }
                                }
                            }
                    }
                } header: { Text("Questions to answer (\(model.questions.count))") } footer: {
                    Text("Answer once; every later form asking the same thing (any wording) reuses it. \"Write per job\" questions take guidance the AI follows for each company.")
                }
            }
            if !model.postings.isEmpty {
                Section("Postings") {
                    ForEach(model.postings) { p in
                        DisclosureGroup {
                            if let u = URL(string: p.url) { Link("Open posting", destination: u).font(.caption) }
                            decision(p)
                            ForEach(p.answers) { a in
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(a.label + (a.required ? " *" : "")).font(.caption).foregroundStyle(.secondary)
                                    Text(a.answer ?? (a.why ?? "needs your answer")).font(.callout)
                                        .foregroundStyle(a.answer == nil ? (a.required ? Color.red : Color.secondary) : Color.primary)
                                        .lineLimit(6)
                                }
                            }
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(p.title).lineLimit(2)
                                Text("\(p.company) · \(p.ats) · \(p.status.replacingOccurrences(of: "_", with: " "))")
                                    .font(.caption).foregroundStyle(statusColor(p.status))
                                if let n = p.note, !n.isEmpty { Text(n).font(.caption2).foregroundStyle(.secondary).lineLimit(3) }
                                if !p.captcha.isEmpty { Text("Captcha on the page: " + p.captcha.joined(separator: ", ")).font(.caption2).foregroundStyle(.orange) }
                            }
                        }
                    }
                }
            }
            if !model.answered.isEmpty {
                Section("Saved answers (\(model.answered.count))") {
                    ForEach(model.answered) { q in
                        Button { answering = q } label: { questionRow(q, detail: q.answer) }
                    }
                }
            }
            if !model.boards.isEmpty {
                Section {
                    ForEach(model.boards) { b in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text(b.name).font(.subheadline.bold())
                                Spacer()
                                Text(b.difficulty.capitalized).font(.caption.bold()).foregroundStyle(difficultyColor(b.difficulty))
                            }
                            if let p = b.probe { Text(p).font(.caption).foregroundStyle(.blue) }
                            Text((b.account == true ? "Account needed. " : "") + "Captcha: " + b.captcha).font(.caption).foregroundStyle(.secondary)
                            Text(b.notes).font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                } header: { Text("Job boards") } footer: {
                    Text("Blue lines were measured on a live posting (python scripts/job_apply.py probe); the rest is the prior from public knowledge.")
                }
            }
        }
        .navigationTitle("Job applications")
        .refreshable { await model.load(store.creds) }
        .task { await model.load(store.creds) }
        .sheet(item: $answering) { q in
            ResumeSheet(title: q.mode == "guide" ? "Guidance" : "Answer",
                        prompt: q.question + (q.mode == "guide" ? " (written per job from this guidance)" : ""),
                        context: q.options.isEmpty ? nil : q.options.prefix(12).joined(separator: " / "),
                        initial: q.answer ?? q.suggested ?? "") { text in
                await model.call("app_job_answer", ["id": q.id, "answer": text], store.creds)
            }
        }
        .sheet(isPresented: $addingLink) {
            ResumeSheet(title: "Add a posting", prompt: "The posting's link (Greenhouse, Lever, Ashby, Workday, ...)") { text in
                await model.call("app_job_add", ["url": text.trimmingCharacters(in: .whitespacesAndNewlines)], store.creds)
            }
        }
    }

    /// One tap per complete draft: approve (dry run, nothing sent) or not applying; undo either.
    @ViewBuilder private func decision(_ p: JobsModel.Posting) -> some View {
        switch p.status {
        case "drafted", "needs_input", "fetched":
            HStack {
                if p.status == "drafted" {
                    Button { decide(p, "approve") } label: { Label("Approve", systemImage: "checkmark.circle") }
                        .buttonStyle(.borderedProminent)
                }
                Button(role: .destructive) { decide(p, "decline") } label: { Text("Not applying") }
                    .buttonStyle(.bordered)
            }
            .font(.callout)
        case "approved":
            if let v = p.preview {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Would send \(v.fields) answers" + (v.files.isEmpty ? "" : " + " + v.files.joined(separator: ", ")))
                        .font(.caption.bold())
                    Text(v.route).font(.caption2).foregroundStyle(.secondary)
                    ForEach(v.blockers, id: \.self) { Text("• " + $0).font(.caption2).foregroundStyle(.orange) }
                }
            }
            Button { decide(p, "undo") } label: { Label("Undo approval", systemImage: "arrow.uturn.backward") }.font(.callout)
        case "declined":
            Button { decide(p, "undo") } label: { Label("Undo: draft it again", systemImage: "arrow.uturn.backward") }.font(.callout)
        default:
            EmptyView()
        }
    }

    private func decide(_ p: JobsModel.Posting, _ action: String) {
        Task { _ = await model.call("app_job_decide", ["id": p.id, "action": action], store.creds) }
    }

    private func questionRow(_ q: JobsModel.Question, detail: String?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(q.question).foregroundStyle(.primary)
            if let d = detail, !d.isEmpty { Text(d).font(.caption).foregroundStyle(.secondary).lineLimit(3) }
            Text([q.category.capitalized, q.mode == "guide" ? "Write per job" : nil, q.seen > 0 ? "seen on \(q.seen) form\(q.seen == 1 ? "" : "s")" : nil]
                    .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                .font(.caption2).foregroundStyle(.blue)
        }
    }

    private func statusColor(_ s: String) -> Color {
        switch s {
        case "drafted": return .green
        case "approved": return .blue
        case "needs_input": return .orange
        case "error", "unsupported": return .red
        default: return .secondary
        }
    }

    private func difficultyColor(_ d: String) -> Color {
        switch d {
        case "easy": return .green
        case "medium": return .orange
        default: return .red
        }
    }
}

extension JobsModel.Question: Hashable {
    static func == (a: Self, b: Self) -> Bool { a.id == b.id }
    func hash(into h: inout Hasher) { h.combine(id) }
}
