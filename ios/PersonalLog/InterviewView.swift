import SwiftUI

/// More > Resume > Interview answers (phone request #112): common interview questions and the open-ended application
/// questions, each with an answer the PC keeps improving from the knowledge bank (scripts/interview_worker.py): the AI
/// review scores it on interview aspects and a rewrite replaces it only past the aspect gate, like the resume. Your
/// notes for a question steer the next try; its own ideas board. RPCs: app_interview, app_interview_versions,
/// app_interview_save.
@MainActor
final class InterviewModel: ObservableObject {
    struct Question: Identifiable {
        let id: Int; let question: String; let category: String; let source: String; let notes: String?
        let tries: Int; let lastTry: Date?; let lastWhy: String?
        let answer: String?; let answerID: Int?; let at: Date?; let total: Double?
        let aspects: [(String, Double)]; let feedback: String?; let strengths: String?; let top: [String]; let model: String?
        let lines: [Line]
    }
    /// One answer line (phone request #129): a question keeps several answers with different stories / angles, each
    /// refined and scored on its own; the best one is the question's answer.
    struct Line: Identifiable {
        let line: Int; let answerID: Int?; let answer: String?; let at: Date?; let total: Double?
        let aspects: [(String, Double)]; let feedback: String?; let tries: Int; let best: Bool
        var id: Int { line }
    }
    struct Version: Identifiable {
        let id: Int; let at: Date?; let body: String; let accepted: Bool; let total: Double?
        let aspects: [(String, Double)]; let feedback: String?; let note: String?; let revised: Int
        var line = 1
    }

    struct Gap: Identifiable {
        let id: Int; let story: String; let prompt: String; let questions: [(Int, String)]
        let marketPostings: Int; let marketTerms: [String]
    }

    @Published var questions: [Question] = []
    @Published var gaps: [Gap] = []   // #1356: grouped [bracket] prompts from app_interview_gaps
    @Published var ideas: [ResumeModel.Idea] = []
    @Published var ideaQuestion: [Int: Int] = [:]   // idea id -> its question (none: about every answer)
    @Published var error: String?
    @Published var loaded = false

    static let aspectNames = [("relevance", "Relevance"), ("specificity", "Specificity"), ("structure", "Structure"),
                              ("impact", "Impact"), ("ownership", "Ownership"), ("insight", "Insight"),
                              ("delivery", "Delivery"), ("accuracy", "Accuracy")]
    static let categories = [("about_me", "About you"), ("motivation", "Motivation"), ("behavioral", "Behavioral"),
                             ("technical", "Technical"), ("situational", "Situational"),
                             ("open_ended", "Application questions"), ("other", "Other")]

    static func aspects(_ v: Any?) -> [(String, Double)] {
        let a = v as? [String: Any] ?? [:]
        return aspectNames.compactMap { k, n in ResumeModel.num((a[k] as? [String: Any])?["mean"]).map { (n, $0) } }
    }

    func load(_ creds: Credentials) async {
        do {
            let d = try await API(creds: creds).rpc("app_interview")
            let o = (try JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
            questions = (o["questions"] as? [[String: Any]] ?? []).compactMap {
                guard let id = ResumeModel.num($0["id"]), let q = $0["question"] as? String else { return nil }
                return Question(id: Int(id), question: q, category: $0["category"] as? String ?? "other",
                                source: $0["source"] as? String ?? "seed", notes: $0["notes"] as? String,
                                tries: Int(ResumeModel.num($0["tries"]) ?? 0), lastTry: ResumeModel.date($0["last_try"]),
                                lastWhy: $0["last_why"] as? String, answer: $0["answer"] as? String,
                                answerID: ResumeModel.num($0["answer_id"]).map { Int($0) }, at: ResumeModel.date($0["at"]),
                                total: ResumeModel.num($0["total"]), aspects: Self.aspects($0["aspects"]),
                                feedback: $0["feedback"] as? String, strengths: $0["strengths"] as? String,
                                top: $0["top"] as? [String] ?? [], model: $0["model"] as? String,
                                lines: ($0["lines"] as? [[String: Any]] ?? []).compactMap { (l: [String: Any]) -> Line? in
                                    guard let n = ResumeModel.num(l["line"]) else { return nil }
                                    return Line(line: Int(n), answerID: ResumeModel.num(l["answer_id"]).map { Int($0) },
                                                answer: l["answer"] as? String, at: ResumeModel.date(l["at"]),
                                                total: ResumeModel.num(l["total"]), aspects: Self.aspects(l["aspects"]),
                                                feedback: l["feedback"] as? String,
                                                tries: Int(ResumeModel.num(l["tries"]) ?? 0), best: l["best"] as? Bool ?? false)
                                })
            }
            var iq: [Int: Int] = [:]
            for x in o["ideas"] as? [[String: Any]] ?? [] {
                if let i = ResumeModel.num(x["id"]), let q = ResumeModel.num(x["question_id"]) { iq[Int(i)] = Int(q) }
            }
            ideaQuestion = iq
            ideas = (o["ideas"] as? [[String: Any]] ?? []).compactMap {
                guard let id = ResumeModel.num($0["id"]), let t = $0["title"] as? String else { return nil }
                return ResumeModel.Idea(id: Int(id), kind: $0["kind"] as? String ?? "idea", title: t, body: $0["body"] as? String,
                            example: $0["example"] as? String, author: $0["author"] as? String ?? "",
                            status: $0["status"] as? String ?? "open", statusNote: $0["status_note"] as? String,
                            tried: Int(ResumeModel.num($0["tried"]) ?? 0), at: ResumeModel.date($0["at"]),
                            comments: ($0["comments"] as? [[String: Any]] ?? []).compactMap { c in
                                guard let cid = ResumeModel.num(c["id"]), let b = c["body"] as? String else { return nil }
                                return ResumeModel.IdeaComment(id: Int(cid), author: c["author"] as? String ?? "",
                                                               stance: c["stance"] as? String ?? "note", body: b,
                                                               example: c["example"] as? String, at: ResumeModel.date(c["at"]))
                            })
            }
            error = nil
            await loadGaps(creds)
        } catch {
            self.error = APIError.describe(error)
        }
        loaded = true
    }

    func loadGaps(_ creds: Credentials) async {
        do {
            let d = try await API(creds: creds).rpc("app_interview_gaps")
            let o = (try JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
            gaps = (o["gaps"] as? [[String: Any]] ?? []).compactMap { g in
                guard let id = ResumeModel.num(g["id"]), let p = g["prompt"] as? String else { return nil }
                let qs = (g["questions"] as? [[String: Any]] ?? []).compactMap { q -> (Int, String)? in
                    guard let qid = ResumeModel.num(q["id"]), let qt = q["question"] as? String else { return nil }
                    return (Int(qid), qt)
                }
                return Gap(id: Int(id), story: g["story"] as? String ?? "Story", prompt: p, questions: qs,
                           marketPostings: Int(ResumeModel.num(g["market_postings"]) ?? 0),
                           marketTerms: g["market_terms"] as? [String] ?? [])
            }
        } catch {
            // Keep existing questions usable even if gaps fail to load
        }
    }

    func saveGap(id: Int, answer: String? = nil, skip: Bool = false, _ creds: Credentials) async -> Bool {
        var p: [String: Any] = ["id": id]
        if skip { p["skip"] = true }
        if let answer { p["answer"] = answer }
        do {
            _ = try await API(creds: creds).rpc("app_interview_gap_save", json: ["p": p])
            gaps.removeAll { $0.id == id }
            if !skip { await load(creds) }
            return true
        } catch {
            self.error = APIError.describe(error)
            return false
        }
    }

    func save(_ p: [String: Any], _ creds: Credentials) async -> Bool {
        do {
            _ = try await API(creds: creds).rpc("app_interview_save", json: ["p": p])
            await load(creds)
            return true
        } catch {
            self.error = APIError.describe(error)
            return false
        }
    }
}

private func interviewColor(_ v: Double) -> Color { v >= 70 ? .green : v >= 45 ? .orange : .red }

struct InterviewView: View {
    @EnvironmentObject var store: Store
    @StateObject private var model = InterviewModel()
    @State private var adding = false

    var body: some View {
        List {
            if let e = model.error { Text(e).font(.footnote).foregroundStyle(.red) }
            Section {
                let scored = model.questions.compactMap(\.total)
                HStack {
                    Text(scored.isEmpty ? "–" : String(format: "%.1f", scored.reduce(0, +) / Double(scored.count)))
                        .font(.title2.monospacedDigit().bold())
                    Text("mean of \(scored.count) answered / \(model.questions.count)").font(.caption).foregroundStyle(.secondary)
                }
                if !model.gaps.isEmpty {
                    NavigationLink { InterviewGapsPage(model: model) } label: {
                        Label("Fill the gaps (\(model.gaps.count))", systemImage: "square.and.pencil")
                    }
                }
                if !model.ideas.isEmpty {
                    NavigationLink { InterviewIdeasPage(model: model) } label: {
                        Label("Ideas board (\(model.ideas.filter { $0.status == "open" }.count) open)", systemImage: "lightbulb")
                    }
                }
                Button { adding = true } label: { Label("Add a question", systemImage: "plus.circle") }
            } footer: {
                Text("The PC drafts each answer from your knowledge bank, an AI review scores it, and a rewrite replaces it only when it scores clearly better (every 12 hours a question; after you add notes within ~10 min). Each question keeps two answers with different stories or angles, each improved on its own; the better one is shown and used. Answers are drafts, not a source of truth: missing pieces show in [brackets]. One marked Draft has nothing from you yet, so other answers and application drafts don't build on it; add notes to push back or change direction.")
            }
            ForEach(InterviewModel.categories, id: \.0) { key, name in
                let qs = model.questions.filter { $0.category == key }
                if !qs.isEmpty {
                    Section(name) {
                        ForEach(qs) { q in
                            NavigationLink { InterviewQuestionPage(model: model, id: q.id) } label: { row(q) }
                        }
                    }
                }
            }
        }
        .navigationTitle("Interview answers")
        .refreshable { await model.load(store.creds) }
        .task { await model.load(store.creds) }
        .sheet(isPresented: $adding) {
            ResumeSheet(title: "Add a question", prompt: "The question, as an interviewer or a form asks it") { text in
                await model.save(["question": text, "category": "behavioral"], store.creds)
            }
        }
    }

    private func row(_ q: InterviewModel.Question) -> some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(q.question)
                Text(q.answer.map { String($0.prefix(90)) } ?? (q.tries > 0 ? "No accepted answer yet" : "Waiting for the first draft"))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 4)
            if q.answer != nil && q.notes == nil {
                Text("Draft").font(.caption2).foregroundStyle(.secondary)
            }
            if let t = q.total {
                Text("\(Int(t.rounded()))").font(.caption.monospacedDigit().bold())
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(interviewColor(t).opacity(0.18), in: Capsule()).foregroundStyle(interviewColor(t))
            }
        }
    }
}

/// One question: the current answer, its review (aspects, feedback), your notes, past tries and its ideas.
struct InterviewQuestionPage: View {
    @EnvironmentObject var store: Store
    @ObservedObject var model: InterviewModel
    let id: Int
    @State private var versions: [InterviewModel.Version] = []
    @State private var editing = false

    var body: some View {
        List {
            if let q = model.questions.first(where: { $0.id == id }) {
                Section {
                    Text(q.question).font(.headline)
                    if let a = q.answer { Text(a).font(.callout).textSelection(.enabled) }
                    else { Text("No accepted answer yet.").foregroundStyle(.secondary) }
                } footer: {
                    VStack(alignment: .leading, spacing: 4) {
                        if q.answer != nil && q.notes == nil {
                            Text("Draft: nothing from you yet. Not a source of truth, and not used for other answers or application drafts until you add notes.")
                                .foregroundStyle(.orange)
                        }
                        if let at = q.at { Text("Accepted \(at.formatted(.dateTime.month().day().hour().minute())) · \(q.tries) tries" + (q.model.map { " · reviewed by \($0)" } ?? "")) }
                    }
                }
                if q.lines.count > 1 {
                    Section {
                        ForEach(q.lines) { l in
                            NavigationLink { InterviewVersionPage(v: lineVersion(l)) } label: { lineRow(l) }
                        }
                    } header: { Text("Answer lines") } footer: {
                        Text("Each line tells a different story or angle and is refined and scored on its own; tries go to the line with the most potential (its score plus its recent pace). The best line is the answer above and the one application drafts use. A line well behind that stopped improving is retired for a fresh angle.")
                    }
                }
                if !q.aspects.isEmpty {
                    Section("AI review") {
                        if let t = q.total {
                            HStack { Text(String(format: "%.1f", t)).font(.title3.monospacedDigit().bold()); Text("/ 100").foregroundStyle(.secondary) }
                        }
                        ForEach(q.aspects, id: \.0) { n, v in ResumeBar(name: n, v: v) }
                        if let s = q.strengths, !s.isEmpty { Text("Strengths: " + s).font(.caption) }
                        if let f = q.feedback, !f.isEmpty { Text("Next: " + f).font(.caption) }
                        ForEach(q.top, id: \.self) { Text("• " + $0).font(.caption).foregroundStyle(.secondary) }
                    }
                }
                Section {
                    Button { editing = true } label: {
                        Label(q.notes == nil ? "Add notes / push back" : "Edit your notes", systemImage: "square.and.pencil")
                    }
                    if let n = q.notes { Text(n).font(.callout).foregroundStyle(.secondary) }
                } footer: {
                    Text("The story, angle or points you want this answer to use, fill-ins for the [brackets], or push-back (\"that isn't true\", \"go a different direction\"): newer notes replace the answer without it having to out-score the one they correct. The next try follows within ~10 minutes.")
                }
                let mine = model.ideas.filter { $0.status == "open" && (model.ideaQuestion[$0.id] ?? id) == id }
                if !mine.isEmpty {
                    Section("Open ideas") {
                        ForEach(mine.prefix(6)) { i in NavigationLink { ResumeIdeaView(idea: i) } label: { ResumeIdeaRow(idea: i) } }
                    }
                }
                if !versions.isEmpty {
                    Section("Tries") {
                        ForEach(versions) { v in NavigationLink { InterviewVersionPage(v: v) } label: { versionRow(v) } }
                    }
                }
                if let w = q.lastWhy { Section { Text("Last try: " + w).font(.caption).foregroundStyle(.secondary) } }
                Section {
                    Button("Retire this question", role: .destructive) {
                        Task { _ = await model.save(["id": id, "retire": true], store.creds) }
                    }
                }
                .sheet(isPresented: $editing) {
                    ResumeSheet(title: "Your notes", prompt: q.question, initial: q.notes ?? "") { text in
                        await model.save(["id": id, "notes": text], store.creds)
                    }
                }
            }
        }
        .navigationTitle("Question")
        .navigationBarTitleDisplayMode(.inline)
        .task { await loadVersions() }
        .refreshable { await model.load(store.creds); await loadVersions() }
    }

    private func lineVersion(_ l: InterviewModel.Line) -> InterviewModel.Version {
        InterviewModel.Version(id: l.answerID ?? 0, at: l.at, body: l.answer ?? "No accepted answer in this line yet.",
                               accepted: l.answerID != nil, total: l.total, aspects: l.aspects, feedback: l.feedback,
                               note: nil, revised: 0, line: l.line)
    }

    private func lineRow(_ l: InterviewModel.Line) -> some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Line \(l.line)" + (l.best ? " · best" : "")).fontWeight(l.best ? .semibold : .regular)
                Text(l.answer.map { String($0.prefix(90)) } ?? "First try didn't pass yet").font(.caption)
                    .foregroundStyle(.secondary).lineLimit(1)
                Text("\(l.tries) tries").font(.caption2).foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            if let t = l.total { Text(String(format: "%.1f", t)).font(.caption.monospacedDigit().bold()) }
        }
    }

    private func versionRow(_ v: InterviewModel.Version) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("#\(v.id) · line \(v.line) · " + (v.accepted ? "accepted" : "not accepted")).foregroundStyle(v.accepted ? .primary : .secondary)
                if let at = v.at { Text(at, format: .dateTime.month().day().hour().minute()).font(.caption2).foregroundStyle(.secondary) }
            }
            Spacer()
            if let t = v.total { Text(String(format: "%.1f", t)).font(.caption.monospacedDigit()) }
        }
    }

    private func loadVersions() async {
        do {
            let d = try await API(creds: store.creds).rpc("app_interview_versions", json: ["p": ["id": id]])
            let a = (try JSONSerialization.jsonObject(with: d) as? [[String: Any]]) ?? []
            versions = a.compactMap {
                guard let vid = ResumeModel.num($0["id"]), let b = $0["body"] as? String else { return nil }
                return InterviewModel.Version(id: Int(vid), at: ResumeModel.date($0["at"]), body: b,
                                              accepted: $0["accepted"] as? Bool ?? false, total: ResumeModel.num($0["total"]),
                                              aspects: InterviewModel.aspects($0["aspects"]), feedback: $0["feedback"] as? String,
                                              note: $0["note"] as? String, revised: ($0["revised"] as? [Any])?.count ?? 0,
                                              line: Int(ResumeModel.num($0["line"]) ?? 1))
            }
        } catch {
            model.error = APIError.describe(error)
        }
    }
}

struct InterviewVersionPage: View {
    let v: InterviewModel.Version
    var body: some View {
        List {
            Section { Text(v.body).font(.callout).textSelection(.enabled) }
            if !v.aspects.isEmpty {
                Section("AI review" + (v.total.map { String(format: " · %.1f", $0) } ?? "")) {
                    ForEach(v.aspects, id: \.0) { n, x in ResumeBar(name: n, v: x) }
                    if let f = v.feedback, !f.isEmpty { Text(f).font(.caption) }
                }
            }
            if let n = v.note { Section("What changed and the gate") { Text(n).font(.caption) } }
            if v.revised > 0 { Section { Text("\(v.revised) sentence(s) revised by the accuracy check").font(.caption) } }
        }
        .navigationTitle(v.id > 0 ? "#\(v.id) · line \(v.line)" : "Line \(v.line)")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct InterviewIdeasPage: View {
    @ObservedObject var model: InterviewModel
    var body: some View {
        List {
            Section {
                ForEach(model.ideas) { i in NavigationLink { ResumeIdeaView(idea: i) } label: { ResumeIdeaRow(idea: i) } }
            } footer: {
                Text("Ideas, problems, stories and phrasings the answer rewrites and Claude sessions put up, with agree / disagree / tried comments. Separate from the resume's board.")
            }
        }
        .navigationTitle("Interview ideas")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// #1356: Grouped missing-fact prompts across all Draft interview answers (app_interview_gaps / app_interview_gap_save).
struct InterviewGapsPage: View {
    @EnvironmentObject var store: Store
    @ObservedObject var model: InterviewModel
    @State private var draft = ""
    @State private var saving = false

    var body: some View {
        List {
            if let e = model.error { Text(e).font(.footnote).foregroundStyle(.red) }
            if let g = model.gaps.first {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(g.story).font(.caption.bold()).foregroundStyle(.blue)
                            Spacer()
                            Text("\(model.gaps.count) left").font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                        }
                        Text(g.prompt).font(.body)
                        if g.marketPostings > 0 {
                            let terms = g.marketTerms.prefix(3).joined(separator: ", ")
                            Text("High market demand (\(g.marketPostings) postings" + (terms.isEmpty ? ")" : ": \(terms))"))
                                .font(.caption2).foregroundStyle(.orange)
                        }
                    }
                    .padding(.vertical, 2)
                    TextField("Your answer (appended as notes to every linked question)", text: $draft, axis: .vertical)
                        .lineLimit(3...8)
                    HStack {
                        Button("Skip") {
                            Task {
                                saving = true
                                _ = await model.saveGap(id: g.id, skip: true, store.creds)
                                draft = ""
                                saving = false
                            }
                        }
                        .foregroundStyle(.secondary)
                        .disabled(saving)
                        Spacer()
                        Button("Save to \(g.questions.count) question\(g.questions.count == 1 ? "" : "s")") {
                            let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !text.isEmpty else { return }
                            Task {
                                saving = true
                                if await model.saveGap(id: g.id, answer: text, store.creds) {
                                    draft = ""
                                }
                                saving = false
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(saving || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                } header: {
                    Text("Next missing fact")
                } footer: {
                    Text("Saving appends your answer to the notes of every question below so they leave Draft and get rewritten within ~10 min.")
                }
                if !g.questions.isEmpty {
                    Section("Used in (\(g.questions.count))") {
                        ForEach(g.questions, id: \.0) { _, q in
                            Text(q).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            } else {
                Section {
                    Text("No open bracket prompts left across your active interview answers.").foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("Fill the gaps")
        .navigationBarTitleDisplayMode(.inline)
        .trackScreen("Interview gaps")
        .refreshable { await model.loadGaps(store.creds) }
        .task { if model.gaps.isEmpty { await model.loadGaps(store.creds) } }
    }
}
