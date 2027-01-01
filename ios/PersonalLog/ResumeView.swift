import PDFKit
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// More > Resume: the self-improving resume (phone request #30). The knowledge bank (resume.fact: the pasted resume,
/// details, answers) feeds a rewrite every 30 min on the PC (scripts/resume_worker.py) that must beat the current resume on
/// the per-sentence vector scores (technical / impact / ownership / quantified / concise) and pass an accuracy check
/// against the bank; what it would need to say more goes to the question bank. RPCs: public.app_resume,
/// app_resume_add, app_resume_answer. Files (phone request #39): an Overleaf zip / .tex / PDF / photo / .docx goes in
/// via app_resume_upload; the first .tex is the template every version is typeset in (LaTeX + PDF, ATS dry runs);
/// app_resume_version opens any past version in full.
@MainActor
final class ResumeModel: ObservableObject {
    /// One sentence's scores: the vector checks and (when reviewed) the AI review's rubric with its feedback.
    struct Sentence {
        let total: Double; let dims: [(String, Double)]
        var reviewTotal: Double? = nil; var reviewDims: [(String, Double)] = []; var feedback: String? = nil
        /// Only the counted checks (Labs resume_vector_counted, phone request #243): their total isn't a quality score.
        var counted: Bool { !dims.isEmpty && !dims.contains { $0.0 == "Technical" } }
    }
    /// An Experience / Projects entry's (or the summary's) AI review score as a whole (phone request #233): its
    /// overlapping bullets count once (so overlap shows as a lower score, #239), next to the mean of its bullets' scores.
    struct ItemScore { let total: Double; let whole: Bool; let bullets: Double?; let dims: [(String, Double)] }
    /// The AI review of a version (phone request #58): rubric means, the overall read per attribute, the top changes.
    struct Review { let total: Double?; let dims: [(String, Double)]; let overall: [(String, String)]; let top: [String] }
    struct Question: Identifiable { let id: Int; let angle: String; let bullet: String?; let question: String }
    /// A bank fact: a note of yours (resume / detail / answer) or an AI-maintained tree node (kind 'bank', phone
    /// request #67: parent, title, type, the full understanding in body (first line = its path) and phrasings in framing).
    struct Fact: Identifiable { let id: Int; let kind: String; let body: String; let at: Date?
        var parentID: Int? = nil; var title: String? = nil; var type: String? = nil; var framing: String? = nil
        var sources: [Int] = []
        /// The body without the path line a tree node starts with.
        var detail: String { title != nil ? (body.split(separator: "\n", maxSplits: 1).dropFirst().first.map(String.init) ?? "") : body }
    }
    struct Version: Identifiable { let id: Int; let at: Date?; let score: Double?; let ats: Double?; let hasPDF: Bool; let accepted: Bool; let note: String
        var review: Double? = nil; var original = false; var hasDiff = false; var track = "general"
        /// The RPC's per-version score_counted (#947, the same value its page uses); older servers: nil -> the model's.
        var counted: Bool? = nil
        /// The try's Tried / Worked / Didn't summary and how many attempts it made (phone request #297); older tries: nil / 0.
        var summary: String? = nil; var attempts = 0
        /// The AI review total when it was made (the review column is the rescored one when there is one, #326 sorts).
        var reviewThen: Double? = nil
        /// Specialty fit and the review's run-to-run sd (phone request #331, Progress by specialty).
        var fit: Double? = nil; var reviewSD: Double? = nil
        /// Each entry's whole-item score in this version, {"experience/google": 80.5} (resume.version_items, phone request #334).
        var items: [String: Double] = [:] }
    /// One resume per specialty (phone request #90): each track's current version, its AI review total and fit.
    struct Track: Identifiable { let key: String; let name: String; let focus: String; let tries: Int; let lastTry: Date?
        let currentID: Int?; let review: Double?; let fit: Double?; let ats: Double?; var id: String { key } }
    struct Upload: Identifiable { let id: Int; let name: String; let status: String; let note: String?; let at: Date? }
    /// The ideas board (phone request #88): ideas, problems, next steps, plans, bullet / project changes the resume
    /// writer and Claude sessions put up; open until adopted in an accepted version or dropped, with comments.
    /// versionID: the resume version the idea / comment was made on (resume writer #N), tappable (phone request #260)
    struct IdeaComment: Identifiable { let id: Int; let author: String; let stance: String; let body: String; let example: String?; let at: Date?
        var versionID: Int? = nil
        /// A tried comment's verdict as data (phone request #297): accepted, review vs the current, chosen round.
        var accepted: Bool? = nil; var review: Double? = nil; var currentReview: Double? = nil
        /// Specialties / entries it is about (resume.idea_comment tracks / items, phone request #326).
        var tracks: [String] = []; var items: [String] = [] }
    struct Idea: Identifiable { let id: Int; let kind: String; let title: String; let body: String?; let example: String?
        let author: String; let status: String; let statusNote: String?; let tried: Int; let at: Date?; let comments: [IdeaComment]
        var versionID: Int? = nil
        /// The specialty it was started in, its specialty / entry tags and last change (phone request #326).
        var track = "general"; var tracks: [String] = []; var items: [String] = []; var updated: Date? = nil
        /// What it does to the resume (resume.idea.change, phone requests #385, #395): add / remove a subsection,
        /// add / remove / replace content, other; and the score or criterion it aims to raise (resume.idea.reason).
        var change = "other"; var reason: String? = nil }

    @Published var markdown: String?
    @Published var score: Double?
    /// The vector score is only the counted checks (quantified, concise; phone request #243): the AI review leads.
    var counted: Bool { !dims.isEmpty && !dims.contains { $0.0 == "Technical" } }
    /// The headline score: the AI review's total when the vector score is only the counted checks.
    var headline: Double? { counted ? review?.total : score }
    /// One lead rule for the list, the version page and the header (#896): the AI review leads (and the vector score
    /// is hidden) when the shown vector score is only the counted checks and there is a review total.
    static func leadsWithReview(counted: Bool, review: Double?) -> Bool { counted && review != nil }
    @Published var updated: Date?
    @Published var currentID: Int?
    @Published var ats: Double?
    @Published var hasPDF = false
    @Published var template: String?
    @Published var uploads: [Upload] = []
    @Published var dims: [(String, Double)] = []
    @Published var sentences: [String: Sentence] = [:]
    @Published var items: [String: ItemScore] = [:]
    @Published var review: Review?
    @Published var questions: [Question] = []
    @Published var facts: [Fact] = []
    @Published var history: [Version] = []
    @Published var versionItems: [Int: [String: Double]] = [:]   // #1234: loaded lazily via app_resume_version_items
    @Published var loadingVersionItems = false
    private var versionItemsLoaded = false
    @Published var ideas: [Idea] = []   // the Ideas board's, loaded when it opens (loadIdeas, #2323)
    private var ideasLoaded = false
    @Published var ideaCounts: [String: Int] = [:]   // exact per status from app_resume (12-18: the board stuck at 1000)
    @Published var tracks: [Track] = []
    @Published var error: String?
    @Published var ideasError: String?   // the Ideas board's own load (loadIdeas)
    @Published var loaded = false

    static let dimNames = [("technical", "Technical"), ("impact", "Impact"), ("ownership", "Ownership"),
                           ("quantified", "Quantified"), ("concise", "Concise")]
    static let reviewNames = [("technical", "Technical"), ("complexity", "Complexity"), ("impact", "Impact"),
                              ("ownership", "Ownership"), ("clarity", "Clarity"), ("accuracy", "Accuracy")]
    /// Whole-document scores (phone request #88), in the review's aspects; level / breadth of experience and competence
    /// rate the body of work as a whole, clean & simple dropped (phone request #211).
    static let docNames = [("space", "Uses space"), ("fit", "Specialty fit"), ("level", "Level of experience"),
                           ("breadth", "Breadth of experience"), ("competence", "Level of competence")]

    /// text -> scores, from a version's scores (vector) and review (AI rubric) JSON.
    static func sentenceMap(_ scores: Any?, _ review: Any?) -> [String: Sentence] {
        var m: [String: Sentence] = [:]
        for s in (scores as? [String: Any])?["sentences"] as? [[String: Any]] ?? [] {
            guard let t = s["text"] as? String else { continue }
            m[t] = Sentence(total: num(s["total"]) ?? 0, dims: dimNames.compactMap { k, n in num(s[k]).map { (n, $0) } })
        }
        for s in (review as? [String: Any])?["sentences"] as? [[String: Any]] ?? [] {
            guard let t = s["text"] as? String else { continue }
            var x = m[t] ?? Sentence(total: 0, dims: [])
            x.reviewTotal = num(s["total"])
            x.reviewDims = (s["claim"] as? Bool == false ? reviewNames.filter { $0.0 == "clarity" || $0.0 == "accuracy" } : reviewNames)
                .compactMap { k, n in num(s[k]).map { (n, $0) } }
            x.feedback = (s["feedback"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            m[t] = x
        }
        return m
    }

    /// item heading (as the markdown writes it) -> its score, from a version's items (phone request #233: its re-score
    /// under the current scoring, else its own review; #239).
    static func itemMap(_ items: Any?) -> [String: ItemScore] {
        var m: [String: ItemScore] = [:]
        for (_, v) in items as? [String: Any] ?? [:] {
            guard let x = v as? [String: Any], let h = x["head"] as? String,
                  let t = num((x["total"] as? [String: Any])?["mean"]) else { continue }
            m[h] = ItemScore(total: t, whole: x["basis"] as? String == "whole",
                             bullets: num((x["bullets"] as? [String: Any])?["mean"]),
                             dims: reviewNames.compactMap { k, n in num((x[k] as? [String: Any])?["mean"]).map { (n, $0) } })
        }
        return m
    }

    static func review(_ v: Any?) -> Review? {
        guard let r = v as? [String: Any] else { return nil }
        let d = r["dims"] as? [String: Any] ?? [:]
        let o = r["overall"] as? [String: Any] ?? [:]
        let a = r["aspects"] as? [String: Any] ?? [:]
        return Review(total: num(r["total"]), dims: reviewNames.compactMap { k, n in num(d[k]).map { (n, $0) } } +
                          docNames.compactMap { k, n in num((a[k] as? [String: Any])?["mean"]).map { (n, $0) } },
                      overall: (reviewNames + docNames).compactMap { k, n in (o[k] as? String).flatMap { $0.isEmpty ? nil : (n, $0) } },
                      top: r["top"] as? [String] ?? [])
    }

    static func date(_ v: Any?) -> Date? {
        guard let s = v as? String else { return nil }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)
    }

    nonisolated static func num(_ v: Any?) -> Double? { (v as? NSNumber)?.doubleValue ?? (v as? String).flatMap(Double.init) }

    /// #1234: lazy-loads per-version entry scores only when the user picks the "One entry's score" sort.
    func loadVersionItems(_ creds: Credentials) async {
        guard !versionItemsLoaded, !loadingVersionItems, creds.isComplete else { return }
        loadingVersionItems = true
        defer { loadingVersionItems = false }
        do {
            let d = try await API(creds: creds).rpc("app_resume_version_items", json: ["p": [String: Any]()])
            let raw = (try JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
            var out: [Int: [String: Double]] = [:]
            for (k, v) in raw {
                guard let id = Int(k), let m = v as? [String: Any] else { continue }
                out[id] = m.compactMapValues { Self.num($0) }
            }
            versionItems = out
            versionItemsLoaded = true
        } catch {
            // Fall back silently to any inline items already on history rows
        }
    }

    func load(_ creds: Credentials) async {
        do {
            let d = try await API(creds: creds).rpc("app_resume_core")   // app_resume without the ideas (#2323)
            let o = (try JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
            let cur = o["current"] as? [String: Any]
            markdown = cur?["markdown"] as? String
            score = Self.num(cur?["score"])
            updated = Self.date(cur?["at"])
            currentID = Self.num(cur?["id"]).map { Int($0) }
            ats = Self.num(cur?["ats_score"])
            hasPDF = cur?["has_pdf"] as? Bool ?? false
            template = cur?["template"] as? String
            uploads = (o["uploads"] as? [[String: Any]] ?? []).compactMap {
                guard let id = Self.num($0["id"]) else { return nil }
                return Upload(id: Int(id), name: $0["name"] as? String ?? "file", status: $0["status"] as? String ?? "pending",
                              note: $0["note"] as? String, at: Self.date($0["at"]))
            }
            let sc = cur?["scores"] as? [String: Any] ?? [:]
            let dd = sc["dims"] as? [String: Any] ?? [:]
            dims = Self.dimNames.compactMap { k, n in Self.num(dd[k]).map { (n, $0) } }
            sentences = Self.sentenceMap(sc, cur?["review"])
            items = Self.itemMap(cur?["items"] ?? (cur?["review"] as? [String: Any])?["items"])
            review = Self.review(cur?["review"])
            questions = (o["questions"] as? [[String: Any]] ?? []).compactMap {
                guard let id = Self.num($0["id"]), let q = $0["question"] as? String else { return nil }
                return Question(id: Int(id), angle: $0["angle"] as? String ?? "other", bullet: $0["bullet"] as? String, question: q)
            }
            facts = (o["facts"] as? [[String: Any]] ?? []).compactMap {
                guard let id = Self.num($0["id"]), let b = $0["body"] as? String else { return nil }
                return Fact(id: Int(id), kind: $0["kind"] as? String ?? "detail", body: b, at: Self.date($0["at"]),
                            parentID: Self.num($0["parent_id"]).map { Int($0) }, title: $0["title"] as? String,
                            type: $0["type"] as? String, framing: $0["framing"] as? String,
                            sources: ($0["sources"] as? [Any] ?? []).compactMap { Self.num($0).map { Int($0) } })
            }
            versionItemsLoaded = false
            history = (o["history"] as? [[String: Any]] ?? []).compactMap {
                guard let id = Self.num($0["id"]) else { return nil }
                return Version(id: Int(id), at: Self.date($0["at"]), score: Self.num($0["score"]), ats: Self.num($0["ats_score"]),
                               hasPDF: $0["has_pdf"] as? Bool ?? false,
                               accepted: $0["accepted"] as? Bool ?? false, note: $0["note"] as? String ?? "",
                               review: Self.num($0["review_total"]), original: $0["original"] as? Bool ?? false,
                               hasDiff: $0["has_diff"] as? Bool ?? false, track: $0["track"] as? String ?? "general",
                               counted: $0["score_counted"] as? Bool, summary: $0["summary"] as? String,
                               attempts: Int(Self.num($0["attempts"]) ?? 0), reviewThen: Self.num($0["review_total_then"]),
                               fit: Self.num($0["fit"]), reviewSD: Self.num($0["review_sd"]),
                               items: ($0["items"] as? [String: Any] ?? [:]).compactMapValues { Self.num($0) })
            }
            tracks = (o["tracks"] as? [[String: Any]] ?? []).compactMap {
                guard let k = $0["key"] as? String, $0["enabled"] as? Bool ?? true else { return nil }
                let c = $0["current"] as? [String: Any]
                return Track(key: k, name: $0["name"] as? String ?? k, focus: $0["focus"] as? String ?? "",
                             tries: Int(Self.num($0["tries"]) ?? 0), lastTry: Self.date($0["last_try"]),
                             currentID: Self.num(c?["id"]).map { Int($0) }, review: Self.num(c?["review_total"]),
                             fit: Self.num(c?["fit"]), ats: Self.num(c?["ats_score"]))
            }
            ideaCounts = (o["idea_counts"] as? [String: Any] ?? [:]).compactMapValues { Self.num($0).map { Int($0) } }
            error = nil
        } catch {
            self.error = APIError.describe(error)
        }
        loaded = true
        if ideasLoaded { await loadIdeas(creds) }   // the board was opened: keep it fresh after an action
    }

    /// The Ideas board's ideas with their comments (app_resume_ideas, ~2.3 MB): only when the board opens, not on every
    /// Resume open (#2323); the Resume screen shows ideaCounts.
    func loadIdeas(_ creds: Credentials) async {
        guard creds.isComplete else { return }
        let o: [String: Any]
        do {   // #2389: a failed load says so on the board instead of showing it empty
            let d = try await API(creds: creds).rpc("app_resume_ideas")
            o = (try JSONSerialization.jsonObject(with: d)) as? [String: Any] ?? [:]
            ideasError = nil
        } catch {
            ideasError = "Couldn't load the ideas: " + APIError.describe(error)
            return
        }
        ideas = (o["ideas"] as? [[String: Any]] ?? []).compactMap {
            guard let id = Self.num($0["id"]), let t = $0["title"] as? String else { return nil }
            return Idea(id: Int(id), kind: $0["kind"] as? String ?? "idea", title: t, body: $0["body"] as? String,
                        example: $0["example"] as? String, author: $0["author"] as? String ?? "",
                        status: $0["status"] as? String ?? "open", statusNote: $0["status_note"] as? String,
                        tried: Int(Self.num($0["tried"]) ?? 0), at: Self.date($0["at"]),
                        comments: ($0["comments"] as? [[String: Any]] ?? []).compactMap { c in
                            guard let cid = Self.num(c["id"]), let b = c["body"] as? String else { return nil }
                            return IdeaComment(id: Int(cid), author: c["author"] as? String ?? "", stance: c["stance"] as? String ?? "note",
                                               body: b, example: c["example"] as? String, at: Self.date(c["at"]),
                                               versionID: Self.num(c["version_id"]).map { Int($0) },
                                               accepted: (c["data"] as? [String: Any])?["accepted"] as? Bool,
                                               review: Self.num((c["data"] as? [String: Any])?["review"]),
                                               currentReview: Self.num((c["data"] as? [String: Any])?["current_review"]),
                                               tracks: c["tracks"] as? [String] ?? [], items: c["items"] as? [String] ?? [])
                        }, versionID: Self.num($0["version_id"]).map { Int($0) }, track: $0["track"] as? String ?? "general",
                        tracks: $0["tracks"] as? [String] ?? [], items: $0["items"] as? [String] ?? [],
                        updated: Self.date($0["updated_at"]), change: $0["change"] as? String ?? "other",
                        reason: $0["reason"] as? String)
        }
        ideasLoaded = true
    }

    /// Uploads files one by one (app_resume_upload); the PC reads them within ~10 minutes. kind "detail": a file for
    /// the knowledge bank (read in as a detail, never the resume / template; phone request #215). `sent` fires per file
    /// that went through, so a retry after a partial failure re-sends only the rest (#779).
    func upload(_ files: [PickedFile], _ creds: Credentials, kind: String = "resume",
                sent: ((PickedFile) -> Void)? = nil) async -> Bool {
        do {
            for f in files {
                var p = f.payload
                p["kind"] = kind
                _ = try await API(creds: creds).rpc("app_resume_upload", json: ["p": p])
                sent?(f)
            }
            await load(creds)
            return true
        } catch {
            self.error = APIError.describe(error)
            return false
        }
    }

    func call(_ name: String, _ p: [String: Any], _ creds: Credentials) async -> Bool {
        do {
            _ = try await API(creds: creds).rpc(name, json: ["p": p])
            await load(creds)
            return true
        } catch {
            self.error = APIError.describe(error)
            return false
        }
    }
}

/// The overview is compact (phone request #103): the score in one row and one link per part (scores, the resume text,
/// questions, specialties, versions, ideas, bank, notes, adding / uploading); each opens its own page.
struct ResumeView: View {
    @EnvironmentObject var store: Store
    @StateObject private var model = ResumeModel()
    @State private var adding: String?          // "resume" | "detail"

    var body: some View {
        List {
            if let e = model.error { Text(e).font(.footnote).foregroundStyle(.red) }
            if model.markdown == nil && model.loaded {
                Section {
                    Button { adding = "resume" } label: { Label("Paste your resume", systemImage: "doc.on.clipboard") }
                    ResumeUploadRows(model: model)
                } footer: {
                    Text(model.facts.isEmpty
                         ? "Upload or paste your current resume once: an Overleaf zip or .tex (the first one becomes the LaTeX template), a PDF, a photo or a .docx. The PC builds the first version within ~10 minutes, then tries to improve one specialty resume an hour, in turn."
                         : "Your resume is in the bank: the first version is built within ~10 minutes.")
                }
            }
            if model.markdown != nil {
                Section {
                    NavigationLink { ResumeScoresPage(model: model) } label: { scoreRow }
                    NavigationLink { ResumeTextPage(model: model) } label: { Label("Resume", systemImage: "doc.text") }
                    if let id = model.currentID {
                        NavigationLink { ResumeVersionView(id: id) } label: {
                            Label(model.hasPDF ? "PDF, LaTeX and ATS dry runs" : "Full version", systemImage: "doc.richtext")
                        }
                    }
                }
            }
            if !model.questions.isEmpty {
                Section {
                    NavigationLink { ResumeQuestionsPage(model: model) } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Label("Questions (\(model.questions.count))", systemImage: "questionmark.bubble")
                            if let q = model.questions.first {
                                Text(q.question).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                    }
                }
            }
            Section {
                if model.tracks.count > 1 {
                    NavigationLink { ResumeTracksPage(model: model) } label: {
                        row("Specialty resumes", "square.stack.3d.up", "\(model.tracks.count)")
                    }
                }
                if !model.history.isEmpty {
                    NavigationLink { ResumeProgressPage(model: model) } label: {
                        Label("Progress by specialty", systemImage: "chart.line.uptrend.xyaxis")
                    }
                    NavigationLink { ResumeVersionsPage(model: model) } label: {
                        row("Versions", "clock.arrow.circlepath", "\(model.history.count)")
                    }
                }
                if model.ideaCounts.values.reduce(0, +) > 0 || !model.ideas.isEmpty {
                    NavigationLink { ResumeIdeasPage(model: model) } label: {
                        row("Ideas board", "lightbulb", "\(model.ideaCounts["open"] ?? model.ideas.filter { $0.status == "open" }.count) open")
                    }
                }
                let nodes = model.facts.filter { $0.kind == "bank" }
                let notes = model.facts.filter { $0.kind != "bank" }
                if !nodes.isEmpty {
                    NavigationLink { ResumeBankPage(model: model) } label: {
                        row("Knowledge bank", "books.vertical", "\(nodes.count)")
                    }
                }
                if !notes.isEmpty {
                    NavigationLink { ResumeNotesPage(model: model) } label: {
                        row("Your notes", "note.text", "\(notes.count)")
                    }
                }
                NavigationLink { ResumeMarketFitPage() } label: { Label("Market fit & skill ROI", systemImage: "scope") }
                NavigationLink { JobsView() } label: { Label("Job applications (dry run)", systemImage: "briefcase") }
                NavigationLink { InterviewView() } label: { Label("Interview answers", systemImage: "person.wave.2") }
            }
            Section {
                Button { adding = "detail" } label: { Label("Add to the knowledge bank", systemImage: "plus.circle") }
                if model.markdown != nil {
                    NavigationLink { ResumeAddPage(model: model) } label: {
                        Label("Paste or upload a resume", systemImage: "square.and.arrow.up")
                    }
                }
            }
        }
        .navigationTitle("Resume")
        .refreshable { await model.load(store.creds) }
        .task { await model.load(store.creds) }
        .sheet(item: Binding(get: { adding.map { ResumeSheet.Mode(kind: $0) } }, set: { adding = $0?.kind })) { m in
            ResumeAddSheet(model: model, kind: m.kind)
        }
    }

    /// Score, AI review and ATS in one line; the bars and the review open behind it.
    private var scoreRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(model.headline.map { String(format: "%.1f", $0) } ?? "–").font(.title2.monospacedDigit().bold())
            Text(model.counted ? "/ 100 AI" : "/ 100").font(.caption).foregroundStyle(.secondary)
            if !model.counted, let t = model.review?.total { chip("AI", t) }
            if let a = model.ats { chip("ATS", a) }
            Spacer(minLength: 4)
            if let u = model.updated { Text(u, format: .dateTime.month().day().hour().minute()).font(.caption2).foregroundStyle(.secondary) }
        }
    }

    private func chip(_ name: String, _ v: Double) -> some View {
        Text("\(name) \(Int(v.rounded()))").font(.caption.monospacedDigit().bold())
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(resumeColor(v).opacity(0.18), in: Capsule())
            .foregroundStyle(resumeColor(v))
    }

    private func row(_ title: String, _ icon: String, _ value: String) -> some View {
        HStack {
            Label(title, systemImage: icon)
            Spacer()
            Text(value).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
        }
    }
}

/// The add / answer sheet bound to the model (paste a resume, add a detail). A detail can also be files or photos
/// (phone request #215): the PC reads them in as details and folds them into the knowledge bank tree.
struct ResumeAddSheet: View {
    @EnvironmentObject var store: Store
    @ObservedObject var model: ResumeModel
    let kind: String
    var body: some View {
        ResumeSheet(title: kind == "resume" ? "Paste your resume" : "Add to the bank",
                    prompt: kind == "resume" ? "The whole resume, as text" : "A project, a number, a tool, an outcome, a link…",
                    attach: kind == "resume" ? nil : { files in
                        await model.upload(files, store.creds, kind: "detail")
                    }) { text in
            await model.call("app_resume_add", ["body": text, "kind": kind], store.creds)
        }
    }
}

/// Scores: the vector checks as bars and the AI review.
struct ResumeScoresPage: View {
    @ObservedObject var model: ResumeModel
    var body: some View {
        List {
            Section {
                HStack {
                    Text(model.headline.map { String(format: "%.1f", $0) } ?? "–").font(.title2.monospacedDigit().bold())
                    Text(model.counted ? "/ 100 AI review" : "/ 100").foregroundStyle(.secondary)
                    Spacer()
                    if let u = model.updated { Text(u, format: .dateTime.month().day().hour().minute()).font(.caption).foregroundStyle(.secondary) }
                }
                if let a = model.ats { ResumeBar(name: "ATS", v: a) }
                ForEach(model.dims, id: \.0) { n, v in ResumeBar(name: n, v: v) }
            } header: { Text("Score") } footer: {
                Text((model.counted ? "Counted checks: quantified (numbers in a line) and concise (words past 32 cost) only. The vector checks for technical, impact and ownership were dropped: on 529 reviewed lines they agreed with the AI review at 0.08-0.49 (Spearman), new technical terms no worse than known ones, and they had blocked rewrites the review passed. They never gate a rewrite; the AI review below rates each attribute. " : "Vector checks: each sentence's similarity to strong vs weak example bullets (technical, impact, ownership; so it rewards resembling the examples, not the attribute itself); quantified and concise are counted. The AI review below rates the attribute directly. ") + "A rewrite (one an hour, the specialties in turn) replaces the resume only when it scores higher and passes a separate accuracy check against your knowledge bank. Hard limits: it fits on one page and doesn't read worse in the ATS dry runs (3 PDF text readers + a parser; the worst one counts). It's typeset in LaTeX" + (model.template.map { " from your template (\($0))" } ?? "") + ".")
            }
            ResumeItemsSection(items: model.items, markdown: model.markdown)
            if let r = model.review { ResumeReviewSection(r: r) }
        }
        .navigationTitle("Scores")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct ResumeBar: View {
    let name: String
    let v: Double
    var body: some View {
        HStack {
            Text(name).font(.caption).frame(width: 82, alignment: .leading)
            ProgressView(value: min(max(v, 0), 100), total: 100).tint(resumeColor(v))
            Text(String(format: "%.0f", v)).font(.caption.monospacedDigit()).frame(width: 28, alignment: .trailing)
        }
    }
}

/// The current resume as text, each bullet with its score badge (tap for the breakdown).
struct ResumeTextPage: View {
    @ObservedObject var model: ResumeModel
    var body: some View {
        List {
            Section {
                ForEach(Array((model.markdown ?? "").components(separatedBy: "\n").enumerated()), id: \.offset) { _, line in
                    lineView(line)
                }
            }
        }
        .navigationTitle("Resume")
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder private func lineView(_ line: String) -> some View {
        let t = line.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("# ") {
            Text(t.dropFirst(2)).font(.title3.bold())
        } else if t.hasPrefix("## ") {
            Text(t.dropFirst(3)).font(.headline)
        } else if t.hasPrefix("### ") {
            HStack(alignment: .firstTextBaseline) {
                Text(t.dropFirst(4)).font(.subheadline.bold())
                Spacer(minLength: 4)
                if let sc = model.items[String(t.dropFirst(4))] { ResumeItemBadge(s: sc) }
            }
        } else if t.hasPrefix("- ") {
            let s = String(t.dropFirst(2))
            HStack(alignment: .firstTextBaseline) {
                Text("•")
                Text(s).font(.callout).textSelection(.enabled)
                Spacer(minLength: 4)
                if let sc = model.sentences[s] { ResumeScoreBadge(s: sc) }
            }
        } else if !t.isEmpty {
            Text(t.replacingOccurrences(of: "**", with: "")).font(.callout).textSelection(.enabled)
        }
    }
}

struct ResumeQuestionsPage: View {
    @EnvironmentObject var store: Store
    @ObservedObject var model: ResumeModel
    @State private var answering: ResumeModel.Question?
    var body: some View {
        List {
            ForEach(model.questions) { q in
                Button { answering = q } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(q.question).foregroundStyle(.primary)
                        if let b = q.bullet, !b.isEmpty { Text(b).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
                        Text(q.angle.capitalized).font(.caption2).foregroundStyle(.blue)
                    }
                }
                .swipeActions {
                    Button("Dismiss", role: .destructive) {
                        Task { _ = await model.call("app_resume_answer", ["id": q.id, "dismiss": true], store.creds) }
                    }
                }
            }
        }
        .navigationTitle("Questions")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $answering) { q in
            ResumeSheet(title: "Answer", prompt: q.question, context: q.bullet) { text in
                await model.call("app_resume_answer", ["id": q.id, "answer": text], store.creds)
            }
        }
    }
}

/// One resume per specialty (phone request #90): the tries rotate through them, each gated on its own.
struct ResumeTracksPage: View {
    @ObservedObject var model: ResumeModel
    var body: some View {
        List {
            Section {
                ForEach(model.tracks) { t in
                    if let id = t.currentID {
                        NavigationLink { ResumeVersionView(id: id) } label: { trackRow(t) }
                    } else {
                        trackRow(t)
                    }
                }
            } footer: {
                Text("Each specialty keeps its own resume from the same knowledge bank. A try works on one of them in turn and is scored the same way plus its fit to the specialty; it replaces that specialty's resume only when it passes the gate. A specialty without one yet starts from General SWE.")
            }
        }
        .navigationTitle("Specialty resumes")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func trackRow(_ t: ResumeModel.Track) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(t.name)
                Spacer()
                if let r = t.review { Text("AI \(Int(r.rounded()))").font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
                if let f = t.fit { Text("Fit \(Int(f.rounded()))").font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
                if let a = t.ats { Text("ATS \(Int(a.rounded()))").font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
            }
            Text(t.currentID == nil ? (t.tries == 0 ? "No version yet: starts from General SWE on its turn" : "\(t.tries) tries, none passed its gate yet")
                 : "\(t.tries) tries" + (t.lastTry.map { ", last " + $0.formatted(.dateTime.month().day().hour().minute()) } ?? ""))
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// Text and tag matching shared by the Versions and Ideas board filters, the app side of the resume writer's lookups
/// (resume.top_versions / find_ideas / find_comments / text_matches, phone request #326).
enum ResumeFind {
    /// The phrase anywhere (case-insensitive) or, with allWords, every word somewhere (resume.text_matches).
    static func matches(_ texts: [String?], _ q: String, allWords: Bool = false) -> Bool {
        let q = q.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return true }
        let t = texts.compactMap { $0 }.joined(separator: "\n")
        guard allWords else { return t.localizedCaseInsensitiveContains(q) }
        return q.split(whereSeparator: \.isWhitespace).allSatisfy { t.localizedCaseInsensitiveContains(String($0)) }
    }
    /// "projects/rapid rebut" -> "Projects: Rapid Rebut"
    static func entryTitle(_ k: String) -> String {
        let p = k.split(separator: "/", maxSplits: 1).map { String($0).capitalized }
        return p.count == 2 ? "\(p[0]): \(p[1])" : k.capitalized
    }
    /// "resume writer #90" -> "Resume writer": the writer's runs count as one author.
    static func authorGroup(_ a: String) -> String {
        let s = a.replacingOccurrences(of: #"\s*#\d+$"#, with: "", options: .regularExpression)
        return s.prefix(1).uppercased() + s.dropFirst()
    }
    /// ("all", "All") + every specialty, the disabled ones that still have rows too.
    @MainActor static func trackOptions(_ model: ResumeModel, extra: [String]) -> [(String, String)] {
        let known = model.tracks.map { ($0.key, $0.name) }
        let more = Set(extra).subtracting(known.map(\.0)).sorted().map { ($0, $0.replacingOccurrences(of: "_", with: " ").capitalized) }
        return [("all", "All")] + known + more
    }
    static func kindTitle(_ k: String) -> String { k.replacingOccurrences(of: "_", with: " ").capitalized }
}

/// Versions with the writer's resume.top_versions as sort / filter rows (phone request #326): sort by newest, the AI
/// review (rescored), the review when made, the vector score or ATS, or one entry's score (an Experience / Projects
/// entry's whole-item score in each version, resume.top_versions(sort_by => 'item'), phone request #334); one
/// specialty; accepted, rejected or each specialty's current one; words in the note / summary.
struct ResumeVersionsPage: View {
    @EnvironmentObject var store: Store
    @ObservedObject var model: ResumeModel
    @State private var sort = "newest"
    @State private var track = "all"
    @State private var status = "all"
    @State private var search = ""
    @State private var entry = ""

    static let sorts = [("newest", "Newest"), ("review", "AI review"), ("review_then", "AI review when made"),
                        ("vector", "Vector score"), ("ats", "ATS"), ("entry", "One entry's score")]

    private func itemsFor(_ v: ResumeModel.Version) -> [String: Double] {
        model.versionItems[v.id] ?? v.items
    }

    /// The entries any version has a score for, Experience first (as on the resume), then by name.
    private var entryOptions: [(String, String)] {
        let order = ["experience", "projects", "education"]
        func rank(_ k: String) -> Int { order.firstIndex(of: String(k.split(separator: "/").first ?? "")) ?? order.count }
        let keys = Set(model.history.flatMap { Array(itemsFor($0).keys) }).sorted { (rank($0), $0) < (rank($1), $1) }
        return keys.map { ($0, ResumeFind.entryTitle($0)) }
    }
    private var entryKey: String { entry.isEmpty ? (entryOptions.first?.0 ?? "") : entry }
    static let statuses = [("all", "All"), ("accepted", "Accepted"), ("rejected", "Not accepted"),
                           ("current", "Each specialty's current")]

    private var rows: [ResumeModel.Version] {
        // current = the server's current version per specialty (Track.currentID, as on Specialties); the newest accepted
        // version only for a specialty the server gives none (#1179)
        let known = Set(model.tracks.filter { $0.currentID != nil }.map(\.key))
        let cur = Set(model.tracks.compactMap(\.currentID)).union(
            Dictionary(grouping: model.history.filter { $0.accepted && !known.contains($0.track) }, by: \.track)
                .values.compactMap { $0.map(\.id).max() })
        let rows = model.history.filter { v in
            (track == "all" || v.track == track)
            && (status == "all" || (status == "accepted" ? v.accepted : status == "rejected" ? !v.accepted : cur.contains(v.id)))
            && ResumeFind.matches([v.note, v.summary], search)
        }
        guard sort != "newest" else { return rows }
        func key(_ v: ResumeModel.Version) -> Double? {
            switch sort {
            case "review": return v.review
            case "review_then": return v.reviewThen ?? v.review
            case "vector": return v.score
            case "entry": return itemsFor(v)[entryKey]
            default: return v.ats
            }
        }
        return rows.sorted { a, b in
            let x = key(a), y = key(b)
            if x == y { return a.id > b.id }
            guard let x else { return false }
            guard let y else { return true }
            return x > y
        }
    }

    var body: some View {
        let shown = rows
        List {
            Section {
                PickerRow(label: "Sort", selection: $sort, options: Self.sorts)
                if sort == "entry" {
                    if model.loadingVersionItems && entryOptions.isEmpty {
                        HStack { Text("Entry"); Spacer(); ProgressView() }
                    } else {
                        PickerRow(label: "Entry", selection: Binding(get: { entryKey }, set: { entry = $0 }), options: entryOptions)
                    }
                }
                PickerRow(label: "Specialty", selection: $track, options: ResumeFind.trackOptions(model, extra: model.history.map(\.track)))
                PickerRow(label: "Show", selection: $status, options: Self.statuses)
            } footer: {
                Text("\(shown.count) of \(model.history.count) versions" + (sort == "entry"
                     ? ". By the entry's own score in each version (its wording's mean over the reviews in that specialty); versions without one last." : ""))
            }
            Section {
                ForEach(shown) { v in
                    NavigationLink { ResumeVersionView(id: v.id) } label: { versionRow(v) }
                }
            }
        }
        .searchable(text: $search, prompt: "Words in the note")
        .navigationTitle("Versions")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: sort) { _, s in
            if s == "entry" { Task { await model.loadVersionItems(store.creds) } }
        }
        .task {
            if sort == "entry" { await model.loadVersionItems(store.creds) }
        }
    }

    private func versionRow(_ v: ResumeModel.Version) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Image(systemName: v.accepted ? "checkmark.circle.fill" : "minus.circle").foregroundStyle(v.accepted ? .green : .secondary)
                if v.original { Text("Original").font(.caption.bold()).foregroundStyle(.blue) }
                if v.track != "general" { Text(model.tracks.first { $0.key == v.track }?.name ?? v.track).font(.caption.bold()).foregroundStyle(.purple) }
                if !ResumeModel.leadsWithReview(counted: v.counted ?? model.counted, review: v.review) { Text(v.score.map { String(format: "%.1f", $0) } ?? "–").monospacedDigit() }
                if let r = v.review { Text("AI \(Int(r.rounded()))").font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
                if let a = v.ats { Text("ATS \(Int(a.rounded()))").font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
                if sort == "entry", let e = itemsFor(v)[entryKey] { Text("Entry \(String(format: "%.1f", e))").font(.caption.bold().monospacedDigit()).foregroundStyle(.orange) }
                if v.hasPDF { Image(systemName: "doc.richtext").font(.caption).foregroundStyle(.secondary) }
                if v.hasDiff { Image(systemName: "arrow.left.arrow.right").font(.caption).foregroundStyle(.secondary) }
                if v.attempts > 1 { Text("\(v.attempts) attempts").font(.caption2).foregroundStyle(.secondary) }
                Spacer()
                if let a = v.at { Text(a, format: .dateTime.month().day().hour().minute()).font(.caption).foregroundStyle(.secondary) }
            }
            Text(v.summary ?? v.note).font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// The ideas board the rewrites and Claude sessions keep (phone request #88), with the writer's resume.find_ideas /
/// find_comments as filters (phone request #326): ideas by status, kind, specialty, entry and words (in the idea or
/// any of its comments, or the idea's own only), sorted; or every comment across the board by stance, specialty,
/// entry, author and words. A specialty / entry / words filter matches like find_ideas: all of them on the idea
/// itself or all of them on one of its comments. Ideas come in groups by the change they make (add / remove a
/// subsection, add / remove / replace content, other; resume.idea.change, phone requests #385, #395), filterable by
/// that, by the score or criterion they aim at (resume.idea.reason, #395) and by the resume section they touch.
struct ResumeIdeasPage: View {
    @EnvironmentObject var store: Store
    @ObservedObject var model: ResumeModel
    @State private var mode = "ideas"
    @State private var sort = "board"
    @State private var status = "all"
    @State private var kind = "all"
    @State private var change = "all"
    @State private var reason = "all"
    @State private var section = "all"
    @State private var track = "all"
    @State private var entry = "all"
    @State private var lookIn = "comments"
    @State private var words = "phrase"
    @State private var stance = "all"
    @State private var author = "all"
    @State private var commentSort = "newest"
    @State private var search = ""
    @State private var moreFilters = false

    static let sorts = [("board", "Open first, recently changed"), ("newest", "Newest"), ("active", "Last activity"),
                        ("comments", "Most comments"), ("tried", "Most tried")]
    static let statuses = [("all", "All"), ("open", "Open"), ("adopted", "Adopted"), ("dropped", "Dropped")]
    static let stances = [("all", "All"), ("agree", "Agree"), ("disagree", "Disagree"), ("note", "Note"), ("tried", "Tried")]
    // subsection = a whole experience / project entry or section; content = what sits inside one (phone request #395)
    static let changes = [("add_subsection", "Add subsection"), ("remove_subsection", "Remove subsection"),
                          ("add_content", "Add content"), ("remove_content", "Remove content"),
                          ("replace_content", "Replace content"), ("other", "Other")]
    static let changeNotes = ["add_subsection": "A new experience or project entry, or a section",
                              "remove_subsection": "Takes a whole experience or project entry, or a section, out",
                              "add_content": "A line, bullet, number, skill or course into an existing entry",
                              "remove_content": "A line, bullet, skill or course out of an existing entry",
                              "replace_content": "Rewords, reorders, merges, splits or swaps what's there",
                              "other": "Strategy and process"]
    /// The score or criterion an idea aims to raise (resume.idea.reason, phone request #395): the AI review's aspects,
    /// then ATS, one page and layout.
    static let reasons = [("technical", "Technical"), ("complexity", "Complexity"), ("impact", "Impact"),
                          ("ownership", "Ownership"), ("clarity", "Clarity"), ("accuracy", "Accuracy"),
                          ("space", "Uses space"), ("fit", "Specialty fit"), ("level", "Level of experience"),
                          ("breadth", "Breadth of experience"), ("competence", "Level of competence"),
                          ("ats", "ATS"), ("length", "One page"), ("look", "Clean layout")]
    static let sections = [("all", "All"), ("experience", "Experience"), ("projects", "Projects"), ("skills", "Skills"),
                           ("education", "Education")]

    private func tagsHit(_ tracks: [String], _ items: [String]) -> Bool {
        (track == "all" || tracks.contains(track)) && (entry == "all" || items.contains(entry))
    }
    private func commentHit(_ c: ResumeModel.IdeaComment) -> Bool {
        tagsHit(c.tracks, c.items) && ResumeFind.matches([c.body, c.example], search, allWords: words == "all_words")
    }

    private var ideaRows: [ResumeModel.Idea] {
        let rows = model.ideas.filter { i in
            guard status == "all" || i.status == status, kind == "all" || i.kind == kind,
                  change == "all" || i.change == change, reason == "all" || i.reason == reason,
                  section == "all" || i.items.contains(where: { $0.hasPrefix(section + "/") }) else { return false }
            let own = tagsHit(i.tracks, i.items) && ResumeFind.matches([i.title, i.body, i.example], search, allWords: words == "all_words")
            return own || (lookIn == "comments" && i.comments.contains(where: commentHit))
        }
        func active(_ i: ResumeModel.Idea) -> Date {
            max(i.updated ?? i.at ?? .distantPast, i.comments.compactMap(\.at).max() ?? .distantPast)
        }
        switch sort {
        case "newest": return rows.sorted { $0.id > $1.id }
        case "active": return rows.sorted { active($0) > active($1) }
        case "comments": return rows.sorted { ($0.comments.count, $0.id) > ($1.comments.count, $1.id) }
        case "tried": return rows.sorted { ($0.tried, $0.id) > ($1.tried, $1.id) }
        default: return rows   // the RPC's order: open first, then recently changed
        }
    }

    private var commentRows: [(ResumeModel.Idea, ResumeModel.IdeaComment)] {
        let rows = model.ideas.flatMap { i in
            i.comments.filter { c in
                (stance == "all" || c.stance == stance) && (author == "all" || ResumeFind.authorGroup(c.author) == author)
                && commentHit(c)
            }.map { (i, $0) }
        }
        return rows.sorted { commentSort == "oldest" ? $0.1.id < $1.1.id : $0.1.id > $1.1.id }
    }

    private var entryOptions: [(String, String)] {
        let keys = Set(model.ideas.flatMap { $0.items + $0.comments.flatMap(\.items) })
        return [("all", "All")] + keys.sorted().map { ($0, ResumeFind.entryTitle($0)) }
    }

    var body: some View {
        let ideas = mode == "ideas" ? ideaRows : []
        let comments = mode == "comments" ? commentRows : []
        List {
            Section {
                if let e = model.ideasError { Text(e).font(.footnote).foregroundStyle(.red) }
                Picker("Show", selection: $mode) {
                    Text("Ideas").tag("ideas")
                    Text("Comments").tag("comments")
                }
                .pickerStyle(.segmented)
                if mode == "ideas" {
                    PickerRow(label: "Change", selection: $change, options: [("all", "All, in groups")] + Self.changes)
                    PickerRow(label: "Reason", selection: $reason, options: [("all", "All")] + Self.reasons)
                    PickerRow(label: "Section", selection: $section, options: Self.sections)
                    PickerRow(label: "Sort", selection: $sort, options: Self.sorts)
                    PickerRow(label: "Status", selection: $status, options: Self.statuses)
                } else {
                    PickerRow(label: "Sort", selection: $commentSort, options: [("newest", "Newest"), ("oldest", "Oldest")])
                    PickerRow(label: "Stance", selection: $stance, options: Self.stances)
                }
                PickerRow(label: "Specialty", selection: $track,
                          options: ResumeFind.trackOptions(model, extra: model.ideas.flatMap { $0.tracks + $0.comments.flatMap(\.tracks) }))
                DisclosureGroup("More filters", isExpanded: $moreFilters) {
                    PickerRow(label: "Entry", selection: $entry, options: entryOptions)
                    if mode == "ideas" {
                        PickerRow(label: "Kind", selection: $kind,
                                  options: [("all", "All")] + Set(model.ideas.map(\.kind)).sorted().map { ($0, ResumeFind.kindTitle($0)) })
                        PickerRow(label: "Match in", selection: $lookIn, options: [("comments", "Idea or its comments"), ("own", "The idea only")])
                    } else {
                        PickerRow(label: "Author", selection: $author,
                                  options: [("all", "All")] + Set(model.ideas.flatMap { $0.comments.map { ResumeFind.authorGroup($0.author) } }).sorted().map { ($0, $0) })
                    }
                    PickerRow(label: "Words", selection: $words, options: [("phrase", "Exact phrase"), ("all_words", "All the words")])
                }
            } footer: {
                if mode == "ideas" {
                    Text("\(ideas.count) of \(model.ideas.count) ideas. Ideas, problems, next steps and plans the rewrites put up, with comments. An idea from a rejected try stays open for the next ones.")
                } else {
                    Text("\(comments.count) comments across the board")
                }
            }
            if mode == "ideas" {
                // one group per change (subsection / content / other), each in the chosen sort
                ForEach(Self.changes, id: \.0) { c in
                    let group = ideas.filter { $0.change == c.0 }
                    if !group.isEmpty {
                        Section {
                            ForEach(group) { i in
                                NavigationLink { ResumeIdeaView(idea: i) } label: { ResumeIdeaRow(idea: i) }
                            }
                        } header: {
                            Text("\(c.1) (\(group.count))")
                        } footer: {
                            Text(Self.changeNotes[c.0] ?? "")
                        }
                    }
                }
            } else {
                Section {
                    ForEach(comments, id: \.1.id) { pair in
                        NavigationLink { ResumeIdeaView(idea: pair.0) } label: { commentRow(pair.0, pair.1) }
                    }
                }
            }
        }
        .searchable(text: $search, prompt: mode == "ideas" ? "Words in ideas and comments" : "Words in comments")
        .navigationTitle("Ideas board")
        .navigationBarTitleDisplayMode(.inline)
        .task { await model.loadIdeas(store.creds) }
        .refreshable { await model.loadIdeas(store.creds) }
    }

    private func commentRow(_ i: ResumeModel.Idea, _ c: ResumeModel.IdeaComment) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(c.stance.capitalized).font(.caption.bold())
                    .foregroundStyle(c.stance == "agree" ? .green : c.stance == "disagree" ? .red : c.stance == "tried" ? .blue : .secondary)
                Text(c.author).font(.caption).foregroundStyle(.secondary)
                Spacer()
                if let a = c.at { Text(a, format: .dateTime.month().day().hour().minute()).font(.caption2).foregroundStyle(.secondary) }
            }
            Text(c.body).font(.callout).lineLimit(3)
            Text("On: \(i.title)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
    }
}

/// AI-maintained tree (kind 'bank', rebuilt from your notes when they change): its top level is the sections
/// (Experience, Projects, Education...), each opens its detail, phrasings and children (phone requests #67, #83).
struct ResumeBankPage: View {
    @ObservedObject var model: ResumeModel
    var body: some View {
        let nodes = model.facts.filter { $0.kind == "bank" }
        List {
            ForEach(nodes.filter { n in n.parentID == nil || !nodes.contains { $0.id == n.parentID } }) { n in
                NavigationLink { BankNodeView(node: n, all: model.facts) } label: { BankNodeRow(node: n, all: nodes) }
            }
        }
        .navigationTitle("Knowledge bank")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Your own raw notes, word for word; the bank is built from these.
struct ResumeNotesPage: View {
    @EnvironmentObject var store: Store
    @ObservedObject var model: ResumeModel
    var body: some View {
        List {
            Section {
                ForEach(model.facts.filter { $0.kind != "bank" }) { f in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(f.body).font(.callout).lineLimit(8).textSelection(.enabled)
                        Text("Your " + f.kind + (f.at.map { " · " + $0.formatted(.dateTime.month().day()) } ?? ""))
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                    .swipeActions {
                        Button("Remove", role: .destructive) {
                            Task { _ = await model.call("app_resume_answer", ["fact_id": f.id, "remove": true], store.creds) }
                        }
                    }
                }
            } footer: {
                Text("What you pasted, uploaded or answered, word for word; the knowledge bank is built from these.")
            }
        }
        .navigationTitle("Your notes")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Paste or upload a new resume, with the latest uploads' status.
struct ResumeAddPage: View {
    @ObservedObject var model: ResumeModel
    @State private var pasting = false
    var body: some View {
        List {
            Section {
                Button { pasting = true } label: { Label("Paste a resume", systemImage: "doc.on.clipboard") }
                ResumeUploadRows(model: model)
            } footer: {
                Text("An Overleaf zip or .tex (the first one becomes the LaTeX template), a PDF, a photo or a .docx; the PC reads it within ~10 minutes. Nothing here is ever stored in the repo.")
            }
        }
        .navigationTitle("Paste or upload")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $pasting) { ResumeAddSheet(model: model, kind: "resume") }
    }
}

/// Upload a file (Files) or a photo; each upload's status under them.
struct ResumeUploadRows: View {
    @EnvironmentObject var store: Store
    @ObservedObject var model: ResumeModel
    @State private var files: [PickedFile] = []
    @State private var photo: PhotosPickerItem?
    @State private var uploading = false

    var body: some View {
        FileAttachPicker(files: $files, title: "Upload a file (Overleaf zip, .tex, PDF, .docx)",
                         types: [.zip, .pdf, .plainText, .text, .image, UTType(filenameExtension: "tex") ?? .text,
                                 UTType(filenameExtension: "docx") ?? .data, .data], maxFiles: 3, maxBytes: 14_000_000)
        PhotosPicker(selection: $photo, matching: .images) { Label("Upload a photo of it", systemImage: "camera") }
            .buttonStyle(.borderless)
            .onChange(of: photo) { _, item in
                guard let item else { return }
                Task {
                    if let d = try? await item.loadTransferable(type: Data.self), let img = UIImage(data: d),
                       let jpg = img.resized(width: 2000).jpegData(compressionQuality: 0.85) {
                        uploading = true
                        _ = await model.upload([PickedFile(name: "resume_photo.jpg", mime: "image/jpeg", data: jpg)], store.creds)
                        uploading = false
                    }
                    photo = nil
                }
            }
        if !files.isEmpty {
            Button(uploading ? "Uploading…" : "Upload \(files.count == 1 ? "it" : "them")") {
                uploading = true
                Task {
                    _ = await model.upload(files, store.creds) { f in files.removeAll { $0.id == f.id } }
                    uploading = false
                }
            }
            .disabled(uploading)
        }
        ForEach(model.uploads.prefix(5)) { u in
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Image(systemName: u.status == "done" ? "checkmark.circle" : u.status == "failed" ? "exclamationmark.triangle" : "clock")
                        .foregroundStyle(u.status == "done" ? .green : u.status == "failed" ? .orange : .secondary)
                    Text(u.name).font(.callout).lineLimit(1)
                    Spacer()
                    if let a = u.at { Text(a, format: .dateTime.month().day().hour().minute()).font(.caption2).foregroundStyle(.secondary) }
                }
                Text(u.status == "pending" ? "Waiting for the PC (within ~10 min)" : u.note ?? u.status)
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

private func resumeColor(_ v: Double) -> Color { v >= 70 ? .green : v >= 45 ? .orange : .red }

/// A sentence's score capsule: the vector total, and the AI review's total next to it; tap for the breakdown.
struct ResumeScoreBadge: View {
    let s: ResumeModel.Sentence
    var body: some View {
        Menu {
            Section(s.counted ? "Counted checks" : "Vector checks") { ForEach(s.dims, id: \.0) { n, v in Text("\(n): \(Int(v.rounded()))") } }
            if !s.reviewDims.isEmpty {
                Section("AI review") { ForEach(s.reviewDims, id: \.0) { n, v in Text("\(n): \(Int(v.rounded()))") } }
            }
            if let f = s.feedback { Section("Feedback") { Text(f) } }
        } label: {
            HStack(spacing: 3) {
                // the counted checks' total isn't a quality score (phone request #243): the AI review's only
                if !s.counted || s.reviewTotal == nil { capsule(s.total) }
                if let r = s.reviewTotal { capsule(r, ai: true) }
            }
        }
    }
    private func capsule(_ v: Double, ai: Bool = false) -> some View {
        HStack(spacing: 1) {
            if ai { Image(systemName: "sparkles").font(.system(size: 8)) }
            Text("\(Int(v.rounded()))").font(.caption.monospacedDigit().bold())
        }
        .padding(.horizontal, 6).padding(.vertical, 2)
        .background(resumeColor(v).opacity(0.18), in: Capsule())
        .foregroundStyle(resumeColor(v))
    }
}

/// An item's score as a whole (phone request #233); tap for its breakdown next to its bullets' mean.
struct ResumeItemBadge: View {
    let s: ResumeModel.ItemScore
    var body: some View {
        Menu {
            Section(s.whole ? "AI review, the item as a whole" : "AI review, mean of its bullets") {
                ForEach(s.dims, id: \.0) { n, v in Text("\(n): \(Int(v.rounded()))") }
            }
            if s.whole, let b = s.bullets { Text("Its bullets on their own: \(Int(b.rounded()))") }
        } label: {
            HStack(spacing: 2) {
                Image(systemName: "square.stack").font(.system(size: 8))
                Text("\(Int(s.total.rounded()))").font(.caption.monospacedDigit().bold())
            }
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(resumeColor(s.total).opacity(0.18), in: Capsule())
            .foregroundStyle(resumeColor(s.total))
        }
    }
}

/// Each Experience / Projects entry and the summary with its score as a whole (phone request #239), in resume order.
struct ResumeItemsSection: View {
    let items: [String: ResumeModel.ItemScore]
    let markdown: String?
    var body: some View {
        let heads = (markdown ?? "").components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.hasPrefix("### ") }.map { String($0.dropFirst(4)) }
        let order = ["Summary"] + heads
        let rows = order.filter { items[$0] != nil } + items.keys.filter { !order.contains($0) }.sorted()
        if !rows.isEmpty {
            Section {
                ForEach(rows, id: \.self) { h in
                    HStack(alignment: .firstTextBaseline) {
                        Text(h).font(.callout)
                        Spacer(minLength: 4)
                        if let sc = items[h] { ResumeItemBadge(s: sc) }
                    }
                }
            } header: { Text("Experience & projects") } footer: {
                Text("Each entry rated as a whole by the AI review, its heading (role, tools) included, so a one-line entry has its own score too: lines that repeat each other count once, so overlap shows as a lower score. Tap a score for its breakdown and its bullets' own average.")
            }
        }
    }
}

/// One sentence with its full breakdown inline (a version's page): the text, both score sets and the feedback.
struct ResumeSentenceRow: View {
    let text: String
    let s: ResumeModel.Sentence?
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(text).font(.callout).textSelection(.enabled)
                Spacer(minLength: 4)
                if let s { ResumeScoreBadge(s: s) }
            }
            if let s {
                dimLine(s.dims)
                if !s.reviewDims.isEmpty { dimLine(s.reviewDims, ai: true) }
                if let f = s.feedback { Text(f).font(.caption).foregroundStyle(.secondary) }
            }
        }
    }
    private func dimLine(_ d: [(String, Double)], ai: Bool = false) -> some View {
        var t = Text(ai ? "AI  " : d.contains(where: { $0.0 == "Technical" }) ? "Vec  " : "Count  ").foregroundColor(.secondary)
        for (i, x) in d.enumerated() {
            let label = Text((i > 0 ? " · " : "") + x.0 + " ")
            let value = Text(String(Int(x.1.rounded()))).foregroundColor(resumeColor(x.1)).bold()
            t = t + label + value
        }
        return t.font(.caption2.monospacedDigit())
    }
}

/// The AI review section: rubric means as bars, the overall read per attribute and the most valuable changes.
struct ResumeIdeaRow: View {
    let idea: ResumeModel.Idea
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(idea.title).foregroundStyle(idea.status == "open" ? .primary : .secondary)
            HStack(spacing: 6) {
                Text(idea.kind.replacingOccurrences(of: "_", with: " ").capitalized).foregroundStyle(.blue)
                if let r = idea.reason { Text(ResumeIdeasPage.reasons.first { $0.0 == r }?.1 ?? r).foregroundStyle(.purple) }
                if idea.status != "open" { Text(idea.status.capitalized) }
                if idea.tried > 0 { Text("tried \(idea.tried)x") }
                if !idea.comments.isEmpty { Label("\(idea.comments.count)", systemImage: "bubble.left") }
            }.font(.caption2).foregroundStyle(.secondary)
        }
    }
}

struct ResumeIdeaView: View {
    let idea: ResumeModel.Idea
    var body: some View {
        List {
            Section {
                Text(idea.title).font(.headline)
                if let b = idea.body, !b.isEmpty { Text(b).font(.callout).textSelection(.enabled) }
                if let e = idea.example, !e.isEmpty {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Example").font(.caption.bold())
                        Text(e).font(.callout).textSelection(.enabled)
                    }
                }
            } footer: {
                Text("\(idea.kind.replacingOccurrences(of: "_", with: " ").capitalized) by \(idea.author) · \(idea.status)" +
                     (idea.statusNote.map { ": \($0)" } ?? ""))
            }
            // the version the poster made (phone request #260)
            if let vid = idea.versionID {
                Section {
                    NavigationLink { ResumeVersionView(id: vid) } label: {
                        Label("Version #\(vid) it was made on", systemImage: "doc.text.magnifyingglass")
                    }
                }
            }
            if !idea.comments.isEmpty {
                Section("Comments") {
                    ForEach(idea.comments) { c in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text(c.stance.capitalized).font(.caption.bold())
                                    .foregroundStyle(c.stance == "agree" ? .green : c.stance == "disagree" ? .red : c.stance == "tried" ? .blue : .secondary)
                                Text(c.author).font(.caption).foregroundStyle(.secondary)
                                Spacer()
                                if let a = c.at { Text(a, format: .dateTime.month().day().hour().minute()).font(.caption2).foregroundStyle(.secondary) }
                            }
                            if !c.body.isEmpty { Text(c.body).font(.callout).textSelection(.enabled) }
                            if let acc = c.accepted {
                                HStack(spacing: 6) {
                                    Text(acc ? "accepted" : "not accepted").font(.caption.bold()).foregroundStyle(acc ? .green : .secondary)
                                    if let r = c.review {
                                        Text("AI \(String(format: "%.1f", r))" + (c.currentReview.map { " vs \(String(format: "%.1f", $0))" } ?? ""))
                                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                    }
                                }
                            }
                            if let e = c.example, !e.isEmpty { Text(e).font(.callout.italic()).foregroundStyle(.secondary).textSelection(.enabled) }
                            if let vid = c.versionID {
                                NavigationLink { ResumeVersionView(id: vid) } label: {
                                    Label("Version #\(vid)", systemImage: "doc.text.magnifyingglass").font(.caption)
                                }
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("Idea")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct ResumeReviewSection: View {
    let r: ResumeModel.Review
    var body: some View {
        Section {
            if let t = r.total {
                HStack {
                    Text(String(format: "%.1f", t)).font(.title3.monospacedDigit().bold())
                    Text("/ 100").foregroundStyle(.secondary)
                }
            }
            ForEach(r.dims, id: \.0) { n, v in
                HStack {
                    Text(n).font(.caption).frame(width: 82, alignment: .leading)
                    ProgressView(value: min(max(v, 0), 100), total: 100).tint(resumeColor(v))
                    Text(String(format: "%.0f", v)).font(.caption.monospacedDigit()).frame(width: 28, alignment: .trailing)
                }
            }
            ForEach(r.overall, id: \.0) { n, t in
                VStack(alignment: .leading, spacing: 2) {
                    Text(n).font(.caption.bold())
                    Text(t).font(.callout)
                }
            }
            if !r.top.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Most valuable changes").font(.caption.bold())
                    ForEach(Array(r.top.enumerated()), id: \.offset) { i, t in Text("\(i + 1). \(t)").font(.callout) }
                }
            }
        } header: { Text("AI review") } footer: {
            Text("A separate model rates each claim 0-100 on the attribute itself (technical depth, complexity of the problem, impact, ownership, clarity, technical accuracy: only clearly wrong details cost), as a hiring manager would, with a line of feedback; it rates the whole resume on using its space (every detail adds value), level of experience, breadth of experience (how many distinct contributions are each impactful and technically complex) and level of competence. Degree lines and skill lists count for clarity and accuracy only.")
        }
    }
}

/// A text sheet for the bank: paste a resume, add a detail, answer a question.
struct ResumeSheet: View {
    struct Mode: Identifiable { let kind: String; var id: String { kind } }
    let title: String
    let prompt: String
    var context: String? = nil
    var initial: String = ""
    /// Set: files / photos can go along with (or instead of) the text, uploaded on Save.
    var attach: (([PickedFile]) async -> Bool)? = nil
    let save: (String) async -> Bool
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var saving = false
    @State private var files: [PickedFile] = []
    @State private var photos: [PhotosPickerItem] = []
    @State private var photoError: String?

    var body: some View {
        OwnStack {
            Form {
                Section {
                    TextEditor(text: $text).frame(minHeight: 240)
                } header: {
                    Text(prompt).textCase(nil)
                } footer: {
                    if let c = context, !c.isEmpty { Text("For: " + c) }
                }
                if attach != nil {
                    Section {
                        FileAttachPicker(files: $files, title: "Add files (PDF, .docx, text, images…)", maxFiles: 6,
                                         maxBytes: 14_000_000)
                        PhotosPicker(selection: $photos, maxSelectionCount: 6, matching: .images) {
                            Label("Add photos", systemImage: "photo.on.rectangle")
                        }
                        .buttonStyle(.borderless)
                        .onChange(of: photos) { _, items in
                            guard !items.isEmpty else { return }
                            Task {
                                for (i, item) in items.enumerated() where files.count < 6 {
                                    if let d = try? await item.loadTransferable(type: Data.self), let img = UIImage(data: d),
                                       let jpg = img.resized(width: 2000).jpegData(compressionQuality: 0.85) {
                                        files.append(PickedFile(name: "photo_\(i + 1).jpg", mime: "image/jpeg", data: jpg))
                                    } else {
                                        photoError = "Couldn't read a photo"
                                    }
                                }
                                photos = []
                            }
                        }
                        if let photoError { Text(photoError).font(.caption).foregroundStyle(.red) }
                    } footer: {
                        Text("Certificates, project write-ups, reviews, screenshots… The PC reads them within ~10 minutes and adds them to the knowledge bank tree.")
                    }
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .onAppear { if text.isEmpty { text = initial } }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(saving ? "Saving…" : "Save") {
                        saving = true
                        Task {
                            let hasText = !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            var ok = true
                            if hasText {
                                ok = await save(text)
                                if ok { text = "" }  // a retry after a failed upload doesn't add the text twice (#779)
                            }
                            if let attach {
                                // One file at a time, each dropped once it's through: a retry sends only what failed.
                                while ok, let f = files.first {
                                    ok = await attach([f])
                                    if ok { files.removeFirst() }
                                }
                            }
                            if ok { dismiss() }
                            saving = false
                        }
                    }
                    .disabled(saving || (text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && files.isEmpty))
                }
            }
        }
    }
}

extension ResumeModel.Question: Hashable {
    static func == (a: Self, b: Self) -> Bool { a.id == b.id }
    func hash(into h: inout Hasher) { h.combine(id) }
}

/// One resume version in full (app_resume_version): the PDF, the LaTeX (shareable as .tex / .pdf), the ATS dry runs,
/// the claims the accuracy check removed, and the per-sentence scores.
struct ResumeVersionView: View {
    @EnvironmentObject var store: Store
    let id: Int
    @State private var v: [String: Any]?
    @State private var pdf: Data?
    @State private var pdfURL: URL?
    @State private var texURL: URL?
    @State private var diffPDF: Data?
    @State private var diffURL: URL?
    @State private var showDiff = false
    @State private var error: String?

    private static func num(_ x: Any?) -> Double? { ResumeModel.num(x) }
    /// The shown vector score is only the counted checks (phone request #243): not a quality score. The RPC's
    /// score_counted describes the scoring behind the shown (re-)score (#896); older servers: the stored sentences.
    private var counted: Bool {
        if let c = v?["score_counted"] as? Bool { return c }
        let s = (v?["scores"] as? [String: Any])?["sentences"] as? [[String: Any]] ?? []
        return !s.isEmpty && !s.contains { $0["technical"] != nil }
    }

    var body: some View {
        List {
            if let e = error { Text(e).font(.footnote).foregroundStyle(.red) }
            if let v {
                Section {
                    HStack {
                        Image(systemName: v["accepted"] as? Bool == true ? "checkmark.circle.fill" : "minus.circle")
                            .foregroundStyle(v["accepted"] as? Bool == true ? .green : .secondary)
                        // the same numbers as the Versions list (phone request #247): the AI review total under the
                        // current scoring leads; the vector score only when it's more than the counted checks (#243)
                        let review = Self.num(v["review_total"])
                        let lead = ResumeModel.leadsWithReview(counted: counted, review: review)
                        if !lead {
                            Text(Self.num(v["score"]).map { String(format: "%.1f", $0) } ?? "–").font(.title3.monospacedDigit().bold())
                        }
                        if let r = review {
                            Text("AI \(String(format: "%.1f", r))").font(lead ? .title3.monospacedDigit().bold() : .body.monospacedDigit())
                                .foregroundStyle(lead ? .primary : .secondary)
                        }
                        if let a = Self.num(v["ats_score"]) { Text("ATS \(String(format: "%.0f", a))").monospacedDigit().foregroundStyle(.secondary) }
                        Spacer()
                        if let a = ResumeModel.date(v["at"]) { Text(a, format: .dateTime.month().day().hour().minute()).font(.caption).foregroundStyle(.secondary) }
                    }
                    if let t = v["track_name"] as? String, v["track"] as? String != "general" {
                        Text(t + " resume").font(.caption.bold()).foregroundStyle(.purple)
                    }
                    // the try's Tried / Worked / Didn't (phone request #297); the gate's full note one tap away
                    if let sm = (v["attempts"] as? [String: Any])?["summary"] as? String {
                        Text(sm).font(.callout)
                        if let n = v["note"] as? String {
                            DisclosureGroup("Gate details") { Text(n).font(.caption).foregroundStyle(.secondary) }.font(.caption)
                        }
                    } else if let n = v["note"] as? String { Text(n).font(.caption).foregroundStyle(.secondary) }
                    if pdfURL != nil || texURL != nil {
                        HStack {
                            if let u = pdfURL { ShareLink(item: u) { Label("PDF", systemImage: "square.and.arrow.up") } }
                            Spacer()
                            if let u = diffURL { ShareLink(item: u) { Label("Changes", systemImage: "arrow.left.arrow.right") } }
                            Spacer()
                            if let u = texURL { ShareLink(item: u) { Label(".tex", systemImage: "chevron.left.forwardslash.chevron.right") } }
                        }
                        .buttonStyle(.borderless)
                    }
                }
                if let g = (v["attempts"] as? [String: Any])?["gate"] as? [String: Any], g["verdict"] is String {
                    ResumeGateSection(gate: g)
                }
                if let pdf {
                    Section {
                        if diffPDF != nil {
                            Picker("Show", selection: $showDiff) {
                                Text("This version").tag(false)
                                Text("What changed").tag(true)
                            }
                            .pickerStyle(.segmented)
                        }
                        PDFKitView(data: showDiff ? (diffPDF ?? pdf) : pdf).id(showDiff).frame(height: 560).listRowInsets(EdgeInsets())
                    } header: { Text("PDF") } footer: {
                        if showDiff, diffPDF != nil {
                            Text("Against \(v["diff_base_original"] as? Bool == true ? "your original resume" : "version #\(Self.num(v["diff_base_id"]).map { String(Int($0)) } ?? "?")"): removed text in red struck through, added text in blue underlined.")
                        }
                    }
                } else if v["latex"] is String {
                    Section { Text("The LaTeX didn't compile on the PC; the .tex is above.").font(.footnote).foregroundStyle(.secondary) }
                }
                if let att = v["attempts"] as? [String: Any], let list = att["list"] as? [[String: Any]], !list.isEmpty {
                    let cur = att["current"] as? [String: Any] ?? [:]
                    let kept = att["accepted"] as? Bool ?? (v["accepted"] as? Bool == true)
                    Section {
                        ForEach(Array(list.enumerated()), id: \.offset) { _, a in
                            NavigationLink { ResumeAttemptView(a: a, current: cur, versionID: id, accepted: kept, gate: att["gate"] as? [String: Any]) } label: { ResumeAttemptRow(a: a, current: cur) }
                        }
                    } header: { Text("Attempts") } footer: {
                        // one quick review run per attempt vs the current's mean of several: a single run swings a few
                        // points, so the best quick score is the luckiest as much as the best (phone request #305)
                        if att["full"] as? Bool == true {
                            // every attempt fully reviewed and gated (Labs resume_full_attempts, phone request #306)
                            Text("Each attempt is the writer's rewrite of the one before, typeset and scored by the full AI review (the mean of several runs) and judged by the gate against the current resume's full review, so no attempt is reviewed again. This version is " + (((att["gate"] as? [String: Any])?["merged"] as? [String: Any]) != nil && kept
                                ? "the current with only the entries the item gate took from the best attempt (none passed whole): that merge replaced the current."
                                : kept ? "the best attempt that passed: it replaced the current." : "the best attempt; none passed, so the current was kept."))
                        } else {
                            Text("Each attempt is the writer's rewrite of the one before, scored by ONE AI review run against the current resume's full review (the mean of several runs); one run swings a few points. The best one was sent to the full gate (several runs) and is this version: " + (kept ? "it beat the current there and replaced it." : "it didn't beat the current there, so the current was kept."))
                        }
                    }
                }
                if let ats = v["ats"] as? [String: Any] {
                    Section {
                        ForEach(Array((ats["runs"] as? [[String: Any]] ?? []).enumerated()), id: \.offset) { _, r in
                            HStack {
                                Text(r["engine"] as? String ?? "?").font(.callout)
                                Spacer()
                                Text(Self.num(r["score"]).map { String(format: "%.0f", $0) } ?? "–").monospacedDigit()
                            }
                        }
                        ForEach(Array((ats["issues"] as? [String] ?? []).enumerated()), id: \.offset) { _, i in
                            Text(i).font(.caption).foregroundStyle(.orange)
                        }
                    } header: { Text("ATS dry runs") } footer: {
                        Text("Each reads the PDF's text as an applicant tracking system does (poppler in reading order, poppler by layout, pypdf), then checks the text comes out in order, the headings, contact, dates and glyphs. The score is the worst reader's.")
                    }
                }
                ResumeItemsSection(items: ResumeModel.itemMap(v["items"] ?? (v["review"] as? [String: Any])?["items"]),
                                   markdown: v["markdown"] as? String)
                if let r = ResumeModel.review(v["review"]) { ResumeReviewSection(r: r) }
                if let ch = (v["review"] as? [String: Any])?["changes"] as? [String: Any] {
                    let changed = ch["changed"] as? [[String: Any]] ?? []
                    let added = ch["added"] as? [String] ?? [], removed = ch["removed"] as? [String] ?? []
                    Section {
                        ForEach(Array(changed.enumerated()), id: \.offset) { _, c in
                            VStack(alignment: .leading, spacing: 3) {
                                Text(c["from"] as? String ?? "").font(.caption).strikethrough().foregroundStyle(.red)
                                Text(c["to"] as? String ?? "").font(.callout)
                            }
                        }
                        ForEach(Array(added.enumerated()), id: \.offset) { _, t in
                            Label { Text(t).font(.callout) } icon: { Image(systemName: "plus").foregroundStyle(.blue) }
                        }
                        ForEach(Array(removed.enumerated()), id: \.offset) { _, t in
                            Label { Text(t).font(.callout).strikethrough().foregroundStyle(.secondary) } icon: { Image(systemName: "minus").foregroundStyle(.red) }
                        }
                        if changed.isEmpty && added.isEmpty && removed.isEmpty { Text("No sentence changed.").foregroundStyle(.secondary) }
                    } header: {
                        Text(v["diff_base_original"] as? Bool == true ? "Changes vs your original" :
                                "Changes vs #\(Self.num(ch["base_id"]).map { String(Int($0)) } ?? "?")")
                    } footer: {
                        Text("\(changed.count) reworded, \(added.count) added, \(removed.count) removed, \(Self.num(ch["same"]).map { String(Int($0)) } ?? "0") the same.")
                    }
                }
                if let dropped = v["dropped"] as? [[String: Any]], !dropped.isEmpty {
                    Section {
                        ForEach(Array(dropped.enumerated()), id: \.offset) { _, d in
                            VStack(alignment: .leading, spacing: 3) {
                                if let r = d["revised"] as? String, !r.isEmpty {
                                    Text(d["text"] as? String ?? "").font(.caption).strikethrough().foregroundStyle(.red)
                                    Text(r).font(.callout)
                                } else {
                                    Text(d["text"] as? String ?? "").font(.callout).strikethrough()
                                }
                                if let w = d["why"] as? String, !w.isEmpty { Text(w).font(.caption).foregroundStyle(.secondary) }
                            }
                        }
                    } header: { Text("Accuracy check") } footer: {
                        Text("A claim the knowledge bank doesn't support is revised with the smallest change that makes it true (re-checked); only one with nothing supported is removed.")
                    }
                }
                if let sc = (v["scores"] as? [String: Any])?["sentences"] as? [[String: Any]], !sc.isEmpty {
                    let m = ResumeModel.sentenceMap(v["scores"], v["review"])
                    Section("Sentences") {
                        ForEach(Array(sc.enumerated()), id: \.offset) { _, s in
                            let t = s["text"] as? String ?? ""
                            ResumeSentenceRow(text: t, s: m[t])
                        }
                    }
                }
            } else if error == nil {
                ProgressView()
            }
        }
        .navigationTitle("Version #\(id)")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
    }

    private func load() async {
        do {
            let d = try await API(creds: store.creds).rpc("app_resume_version", json: ["p": ["id": id]])
            let o = (try JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
            let dir = FileManager.default.temporaryDirectory
            if let b = o["pdf"] as? String, let data = Data(base64Encoded: b, options: .ignoreUnknownCharacters) {
                pdf = data
                let u = dir.appendingPathComponent("resume_v\(id).pdf")
                try? data.write(to: u)
                pdfURL = u
            }
            if let b = o["diff_pdf"] as? String, let data = Data(base64Encoded: b, options: .ignoreUnknownCharacters) {
                diffPDF = data
                let u = dir.appendingPathComponent("resume_v\(id)_changes.pdf")
                try? data.write(to: u)
                diffURL = u
            }
            if let t = o["latex"] as? String {
                let u = dir.appendingPathComponent("resume_v\(id).tex")
                try? t.data(using: .utf8)?.write(to: u)
                texURL = u
            }
            v = o
            error = nil
        } catch {
            self.error = APIError.describe(error)
        }
    }
}

/// The gate's verdict and each requirement it checked, what the try got and whether it was met (phone request #403):
/// the whole attempt's, the item-merged resume's when the attempt fell short, then the typeset page's.
struct ResumeGateSection: View {
    let gate: [String: Any]
    var body: some View {
        let verdict = gate["verdict"] as? String ?? ""
        let accepted = verdict.hasPrefix("Accepted")
        let merged = (gate["merged"] as? [String: Any])?["checks"] as? [[String: Any]] ?? []
        Section {
            Label(verdict, systemImage: accepted ? "checkmark.seal.fill" : "xmark.seal.fill")
                .font(.callout.bold()).foregroundStyle(accepted ? .green : .orange)
            ForEach(Array((gate["checks"] as? [[String: Any]] ?? []).enumerated()), id: \.offset) { _, c in Self.row(c) }
            if !merged.isEmpty {
                Text("The entries the item gate took, as a merged resume:").font(.caption.bold()).foregroundStyle(.secondary)
                ForEach(Array(merged.enumerated()), id: \.offset) { _, c in Self.row(c) }
            }
            ForEach(Array((gate["page_checks"] as? [[String: Any]] ?? []).enumerated()), id: \.offset) { _, c in Self.row(c) }
        } header: { Text("Gate") } footer: {
            Text("Each requirement in the order the gate checks it; a dash means it wasn't reached because an earlier one already decided.")
        }
    }

    @ViewBuilder static func row(_ c: [String: Any]) -> some View {
        let met = c["met"] as? Bool
        HStack(alignment: .firstTextBaseline) {
            Image(systemName: met == true ? "checkmark.circle.fill" : met == false ? "xmark.circle.fill" : "minus.circle")
                .foregroundStyle(met == true ? .green : met == false ? .red : .secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(c["req"] as? String ?? "").font(.callout)
                if let got = c["got"] as? String, !got.isEmpty {
                    Text(got).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                }
            }
        }
    }
}

/// One attempt of a try (phone request #297): its number, its quick AI review against the current resume's, and
/// whether it was the one chosen for the gate.
struct ResumeAttemptRow: View {
    let a: [String: Any]
    let current: [String: Any]
    var body: some View {
        let (mine, theirs, label) = ResumeAttemptRow.compare(a, current)
        HStack {
            Text("Attempt \(Int(ResumeModel.num(a["n"]) ?? 0))")
            // a fully gated attempt (phone request #306) shows whether it passed; the chosen one is this version
            if let p = a["passed"] as? Bool {
                if a["chosen"] as? Bool == true { Text("chosen").font(.caption.bold()).foregroundStyle(.blue) }
                if p { Text("passed").font(.caption.bold()).foregroundStyle(.green) }
            } else if a["chosen"] as? Bool == true { Text("sent to gate").font(.caption.bold()).foregroundStyle(.blue) }
            if a["fits"] as? Bool == false { Text("over 1 page").font(.caption).foregroundStyle(.orange) }
            Spacer()
            if let m = mine {
                Text("\(label) \(String(format: "%.1f", m))").font(.callout.monospacedDigit())
                if let t = theirs {
                    let d = m - t
                    Text("vs \(String(format: "%.1f", t))").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    Text(String(format: "%+.1f", d)).font(.caption.monospacedDigit().bold())
                        .foregroundStyle(d > 0 ? .green : d < 0 ? .red : .secondary)
                }
            } else {
                Text("not scored").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    /// The attempt's quick AI review vs the current's; without one (a single-round try) its full gate review, else
    /// the vector score when it's more than the counted checks.
    static func compare(_ a: [String: Any], _ cur: [String: Any]) -> (Double?, Double?, String) {
        if let r = ResumeModel.num(a["review"]) { return (r, ResumeModel.num(cur["review"]), "AI") }
        if let g = ResumeModel.num(a["gate_review"]) { return (g, ResumeModel.num(cur["review"]), "AI") }
        if a["vector_counted"] as? Bool != true, let v = ResumeModel.num(a["vector"]) { return (v, ResumeModel.num(cur["vector"]), "Vec") }
        return (nil, nil, "")
    }
}

/// The resume text one attempt tried, with its scores against the current and the writer's note on it.
struct ResumeAttemptView: View {
    let a: [String: Any]
    let current: [String: Any]
    let versionID: Int
    /// Whether the gate took this try (phone request #305): the chosen attempt's gate line says how it came out.
    var accepted: Bool? = nil
    /// How the gate decided (phone request #314): whole_passed, need (the review gain it needed), merged {taken, review}
    var gate: [String: Any]? = nil

    /// The whole attempt against the review gain it needed; one that fell short may still give entries to the current
    /// through the item gate, and then the version is that merge (phone request #314).
    static func verdict(whole: Bool, gate: [String: Any], accepted: Bool?) -> String {
        let need: String = ResumeModel.num(gate["need"]).map { "the +" + String(format: "%.1f", $0) + " it needed" } ?? "the gate"
        if whole {
            return ", clearing " + need + (accepted == true ? ": it replaced the current." : ", but a page check kept the current.")
        }
        guard let m = gate["merged"] as? [String: Any], accepted == true else {
            return ", short of " + need + ": the current was kept."
        }
        let taken: [String] = (m["taken"] as? [String] ?? []).map { $0.components(separatedBy: "/").last ?? $0 }
        var t = ", short of " + need + ", so the attempt itself didn't pass. The item gate then took only its "
        t += taken.joined(separator: ", ") + (taken.count == 1 ? " entry" : " entries")
        t += " into the current resume (the rest of the current unchanged); that merge"
        if let r = ResumeModel.num(m["review"]) { t += " reviewed " + String(format: "%.1f", r) + " and" }
        return t + " replaced the current."
    }

    var body: some View {
        let dropped = Int(ResumeModel.num(a["dropped"]) ?? 0)
        let merged = gate?["merged"] as? [String: Any]
        List {
            Section {
                ResumeAttemptRow(a: a, current: current)
                if let g = ResumeModel.num(a["gate_review"]) {
                    let c = ResumeModel.num(current["review"])
                    let head = "Full gate review (mean of several runs): \(String(format: "%.1f", g))" + (c.map { " vs the current's \(String(format: "%.1f", $0))" } ?? "")
                    if let whole = gate?["whole_passed"] as? Bool {
                        Text(head + Self.verdict(whole: whole, gate: gate ?? [:], accepted: accepted))
                            .font(.caption.bold()).foregroundStyle(whole && accepted == true ? .green : merged != nil && accepted == true ? .blue : .orange)
                    } else {
                        Text(head + (accepted == true ? ": it replaced the current" : accepted == false ? ": the current was kept" : ""))
                            .font(.caption.bold()).foregroundStyle(accepted == true ? .green : .orange)
                    }
                    if ResumeModel.num(a["review"]) != nil, a["passed"] == nil {
                        Text("The score in the row above is one quick review run; the gate's mean of several decides.").font(.caption).foregroundStyle(.secondary)
                    }
                }
                if let acc = ResumeModel.num(a["accuracy"]) {
                    Text("Accuracy \(Int(acc.rounded()))" + (dropped > 0 ? " · \(dropped) claims revised or removed by the accuracy check" : ""))
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let p = a["passed"] as? Bool, a["chosen"] as? Bool != true {
                    Text("Full AI review (mean of \(Int(ResumeModel.num(a["runs"]) ?? 0)) runs)" + (p ? ": it passed the gate, but another attempt scored higher." : ": it didn't pass the gate."))
                        .font(.caption).foregroundStyle(.secondary)
                }
                if a["chosen"] as? Bool == true {
                    Text(merged != nil && accepted == true
                         ? "Version #\(versionID) is that merge (the current plus the entries above), not this attempt's text; its PDF and sentence scores are the merge's."
                         : "This attempt is the version: its PDF and sentence scores are on version #\(versionID)" + (accepted == false ? ", which wasn't kept." : ".")).font(.caption).foregroundStyle(.secondary)
                }
            }
            Section("What it tried") {
                ForEach(Array((a["markdown"] as? String ?? "").components(separatedBy: "\n").enumerated()), id: \.offset) { _, line in
                    lineView(line)
                }
            }
            if let c = a["changes"] as? String, !c.isEmpty {
                Section("The writer's note") { Text(c).font(.caption).foregroundStyle(.secondary) }
            }
        }
        .navigationTitle("Attempt \(Int(ResumeModel.num(a["n"]) ?? 0))")
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder private func lineView(_ line: String) -> some View {
        let t = line.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("# ") {
            Text(t.dropFirst(2)).font(.title3.bold())
        } else if t.hasPrefix("## ") {
            Text(t.dropFirst(3)).font(.headline)
        } else if t.hasPrefix("### ") {
            Text(t.dropFirst(4)).font(.subheadline.bold())
        } else if t.hasPrefix("- ") {
            HStack(alignment: .firstTextBaseline) {
                Text("•")
                Text(t.dropFirst(2)).font(.callout).textSelection(.enabled)
            }
        } else if !t.isEmpty {
            Text(t.replacingOccurrences(of: "**", with: "")).font(.callout).textSelection(.enabled)
        }
    }
}

struct PDFKitView: UIViewRepresentable {
    let data: Data
    func makeUIView(context: Context) -> PDFView {
        let v = PDFView()
        v.autoScales = true
        v.displayMode = .singlePageContinuous
        v.document = PDFDocument(data: data)
        return v
    }
    func updateUIView(_ v: PDFView, context: Context) {}
}

/// One knowledge-bank node in a list: its title, type and how much sits under it.
struct BankNodeRow: View {
    let node: ResumeModel.Fact
    let all: [ResumeModel.Fact]

    var body: some View {
        let kids = all.filter { $0.parentID == node.id }.count
        VStack(alignment: .leading, spacing: 2) {
            Text(node.title ?? String(node.body.prefix(80))).font(.callout)
            Text([node.type?.capitalized, kids > 0 ? "\(kids) under it" : nil].compactMap { $0 }.joined(separator: " · "))
                .font(.caption2).foregroundStyle(.secondary)
        }
    }
}

/// A knowledge-bank node (phone request #67): the AI's full understanding of it, ways to phrase it, what sits under
/// it (Google > its role > each project), and the notes it was built from.
struct BankNodeView: View {
    let node: ResumeModel.Fact
    let all: [ResumeModel.Fact]

    var body: some View {
        let kids = all.filter { $0.kind == "bank" && $0.parentID == node.id }
        let path = node.title != nil ? String(node.body.split(separator: "\n", maxSplits: 1).first ?? "") : ""
        let srcs = all.filter { node.sources.contains($0.id) }
        List {
            if path.contains(" > ") {
                Text(path).font(.caption).foregroundStyle(.secondary)
            }
            if !node.detail.isEmpty {
                Section("What it knows") { Text(node.detail).font(.callout).textSelection(.enabled) }
            }
            if let f = node.framing, !f.isEmpty {
                Section {
                    Text(f).font(.callout).textSelection(.enabled)
                } header: { Text("Ways to phrase it") } footer: {
                    Text("Only from what's above; the resume writer sees these, the accuracy check still checks against your notes.")
                }
            }
            if !kids.isEmpty {
                Section("Under it") {
                    ForEach(kids) { k in
                        NavigationLink { BankNodeView(node: k, all: all) } label: { BankNodeRow(node: k, all: all) }
                    }
                }
            }
            if !srcs.isEmpty || !node.sources.isEmpty {
                Section("Built from") {
                    ForEach(srcs) { f in
                        Text("Your " + f.kind + (f.at.map { " · " + $0.formatted(.dateTime.month().day()) } ?? "")
                             + " · " + String(f.body.prefix(60)).replacingOccurrences(of: "\n", with: " ") + "…")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if srcs.count < node.sources.count {
                        Text("\(node.sources.count - srcs.count) removed note(s)").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .navigationTitle(node.title ?? "Bank entry")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// More > Resume > Market fit & skill ROI (#1588, public.app_market_fit): coverage against real target-company
/// postings per specialty track, plus the marginal Market-ROI ranker (skills already in your bank to surface first,
/// and the highest-ROI missing gaps).
struct ResumeMarketFitPage: View {
    @EnvironmentObject var store: Store
    @State private var data: Payload?
    @State private var loading = false
    @State private var error: String?

    struct TrackTerm: Decodable, Hashable {
        var term: String?
        var n: Int?
        var share: Double?
        var status: String?
    }
    struct TrackFit: Decodable, Identifiable, Hashable {
        var track: String
        var name: String?
        var postings: Int?
        var coverage: Double?
        var prev_coverage: Double?
        var terms: [TrackTerm]?
        var id: String { track }
    }
    struct CoverageSnapshot: Decodable, Hashable {
        var postings: Int?
        var avg_coverage: Double?
        var ge75: Int?
        var ge80: Int?
    }
    struct ROITerm: Decodable, Hashable {
        var term: String
        var share: Double?
        var postings: Int?
        var technical: Bool?
        var delta_ge75: Int?
        var delta_ge80: Int?
        var avg_lift_pp: Double?
    }
    struct ROI: Decodable, Hashable {
        var computed_at: String?
        var baseline: CoverageSnapshot?
        var combined_top5_bank_top4_gap: CoverageSnapshot?
        @LossyOptionalArray var bank_terms: [ROITerm]? = nil   // #1760: one bad term is skipped, not the page
        @LossyOptionalArray var gap_terms: [ROITerm]? = nil
    }
    struct Payload: Decodable {
        @LossyOptionalArray var tracks: [TrackFit]? = nil
        var roi: ROI?
    }

    var body: some View {
        List {
            if let error { Text(error).font(.footnote).foregroundStyle(.red) }
            if let roi = data?.roi {
                if let base = roi.baseline {
                    Section {
                        LabeledContent("Current resumes") {
                            Text(Self.snapText(base)).font(.callout.monospacedDigit())
                        }
                        if let comb = roi.combined_top5_bank_top4_gap {
                            LabeledContent("Top 5 bank + top 4 gaps") {
                                Text(Self.snapText(comb)).font(.callout.monospacedDigit()).foregroundStyle(.green)
                            }
                        }
                    } header: {
                        Text("Market ROI (\(base.postings ?? 0) postings)")
                    } footer: {
                        Text("Counterfactual coverage across deduplicated target postings with ≥ 3 technical terms.")
                    }
                }
                if let bank = roi.bank_terms, !bank.isEmpty {
                    Section {
                        ForEach(Array(bank.prefix(8).enumerated()), id: \.offset) { _, t in roiTermRow(t, inBank: true) }
                    } header: {
                        Text("Already in your bank — surface first")
                    } footer: {
                        Text("Skills evidenced in your knowledge bank that aren't emphasized on your current resumes.")
                    }
                }
                if let gaps = roi.gap_terms, !gaps.isEmpty {
                    Section {
                        ForEach(Array(gaps.prefix(10).enumerated()), id: \.offset) { _, t in roiTermRow(t, inBank: false) }
                    } header: {
                        Text("Highest-ROI missing gaps")
                    }
                }
            }
            if let tracks = data?.tracks, !tracks.isEmpty {
                Section("Coverage by specialty track") {
                    ForEach(tracks) { tr in
                        DisclosureGroup {
                            ForEach(Array((tr.terms ?? []).prefix(12).enumerated()), id: \.offset) { _, tm in
                                HStack(spacing: 6) {
                                    Text(tm.term ?? "").font(.caption)
                                    Spacer()
                                    if let st = tm.status {
                                        Pill(text: st, kind: st == "resume" ? .good : st == "bank" ? .info : .warn)
                                    }
                                    if let sh = tm.share {
                                        Text("\(Int((sh * 100).rounded()))%")
                                            .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(tr.name ?? tr.track).font(.callout)
                                    if let n = tr.postings {
                                        Text("\(n) postings").font(.caption2).foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                if let cov = tr.coverage {
                                    Text(Self.coverageText(cov, prev: tr.prev_coverage))
                                        .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            } else if !loading && error == nil {
                Text("No market fit data yet.").foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Market fit & ROI")
        .navigationBarTitleDisplayMode(.inline)
        .trackScreen("Resume market fit")
        .refreshable { await load() }
        .task { await load() }
        .overlay { if loading && data == nil { ProgressView() } }
    }

    private func roiTermRow(_ t: ROITerm, inBank: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(t.term).font(.callout.weight(.medium))
                if t.technical == true { Pill(text: "tech", kind: inBank ? .good : .info) }
                Spacer()
                if let lift = t.avg_lift_pp {
                    Text(String(format: "+%.2f pp", lift))
                        .font(.caption.monospacedDigit().weight(.semibold))
                        .foregroundStyle(inBank ? .green : .accentColor)
                }
            }
            Text(Self.roiSubline(t)).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }

    private static func snapText(_ s: CoverageSnapshot) -> String {
        let avg = s.avg_coverage.map { String(format: "%.1f%% avg", $0 * 100) } ?? "–"
        let g75 = s.ge75 ?? 0
        let g80 = s.ge80 ?? 0
        return "\(avg) · \(g75) ≥75% · \(g80) ≥80%"
    }

    private static func coverageText(_ cov: Double, prev: Double?) -> String {
        let base = String(format: "%.1f%%", cov * 100)
        guard let prev else { return base }
        let d = (cov - prev) * 100
        return abs(d) >= 0.1 ? base + String(format: " (%+.1f)", d) : base
    }

    private static func roiSubline(_ t: ROITerm) -> String {
        var bits: [String] = []
        if let n = t.postings {
            let pct = t.share.map { " (\(Int(($0 * 100).rounded()))%)" } ?? ""
            bits.append("\(n) postings\(pct)")
        }
        if let d75 = t.delta_ge75, d75 > 0 { bits.append("+\(d75) ≥75% match") }
        if let d80 = t.delta_ge80, d80 > 0 { bits.append("+\(d80) ≥80%") }
        return bits.joined(separator: " · ")
    }

    private func load() async {
        loading = true
        defer { loading = false }
        do {
            let raw = try await API(creds: store.creds).rpc("app_market_fit")
            data = try JSONDecoder().decode(Payload.self, from: raw)
            error = nil
        } catch {
            self.error = APIError.describe(error)
        }
    }
}
