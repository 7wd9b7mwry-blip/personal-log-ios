import SwiftUI

/// More > Resume > Job applications (phone request #31): DRY RUN ONLY, nothing is ever submitted (the database refuses
/// it). Postings added by link are read from their ATS on the PC (scripts/job_apply.py), every question is matched to
/// the application-question bank and drafted from the resume bank; questions it hasn't seen wait here for one answer,
/// reused on every later form. A complete draft waits for one tap: Approve (frozen answers + what a submission would send,
/// still not sent: phone request #59) or Not applying. Also shows top local / remote market matches from
/// public.app_job_digest with 1-tap dry-run prep (#1588: app_job_digest_prep when posting id is present, else
/// app_job_add) and the job-board assessment (captcha, account walls). RPCs: public.app_jobs, app_job_digest,
/// app_job_digest_prep, app_job_answer, app_job_add, app_job_decide.
@MainActor
final class JobsModel: ObservableObject {
    struct Question: Identifiable { let id: Int; let question: String; let category: String; let mode: String
                                    let options: [String]; let suggested: String?; let answer: String?; let seen: Int }
    struct Answer: Identifiable { let id: Int; let label: String; let answer: String?; let source: String; let required: Bool; let why: String? }
    struct Posting: Identifiable { let id: Int; let company: String; let title: String; let ats: String; let status: String
                                   let note: String?; let url: String; let answers: [Answer]; let captcha: [String]
                                   let preview: Preview? }
    /// #1588 / #430: Top local / US-Remote market posting from public.app_job_digest.
    struct DigestPosting: Identifiable {
        let marketId: Int?
        let company: String
        let title: String
        let location: String
        let url: String
        let track: String
        let fit: Double
        let terms: Int
        let gaps: [String]
        let isNew: Bool
        let payText: String?
        let commuteLabel: String?
        let workMode: String?
        let seniority: String?
        var id: String { marketId.map { "mp-\($0)" } ?? url }
    }
    /// #430: Aggregate digest stats from public.app_job_digest.summary.
    struct DigestSummary {
        let totalMatched: Int
        let withPay: Int
        let medianPayMid: Double?
        let remote: Int
        let localCount: Int

        var line: String {
            var parts = ["\(totalMatched) matched"]
            if withPay > 0 {
                let med = medianPayMid.map { " (median $\(Int(($0 / 1000).rounded()))k)" } ?? ""
                parts.append("\(withPay) with pay\(med)")
            }
            if remote > 0 { parts.append("\(remote) Remote") }
            if localCount > 0 { parts.append("\(localCount) local") }
            return parts.joined(separator: " · ")
        }
    }
    /// #1588 / #430: Instant dry-run prep output from public.app_job_digest_prep.
    struct PrepResult: Identifiable, Hashable {
        struct Q: Identifiable, Hashable { let id: Int; let category: String; let question: String; let termHits: Int }
        struct G: Identifiable, Hashable { let id: Int; let story: String; let prompt: String; let termHits: Int }
        let jobPostingId: Int
        let created: Bool
        let company: String
        let title: String
        let location: String
        let url: String
        let track: String
        let fit: Double?
        let payText: String?
        let commuteLabel: String?
        let workMode: String?
        let seniority: String?
        let matched: [String]
        let bank: [String]
        let gaps: [String]
        let questions: [Q]
        let openGaps: [G]
        var id: Int { jobPostingId }
    }
    /// what a submission of an approved posting would send (dry run: nothing is sent)
    struct Preview { let route: String; let fields: Int; let files: [String]; let blockers: [String] }
    struct Board: Identifiable { let key: String; let name: String; let difficulty: String; let account: Bool?
                                 let captcha: String; let notes: String; let probe: String?; var id: String { key } }

    @Published var questions: [Question] = []
    @Published var answered: [Question] = []
    @Published var postings: [Posting] = []
    @Published var digest: [DigestPosting] = []
    @Published var digestSummary: DigestSummary?
    @Published var boards: [Board] = []
    @Published var preppingId: String?
    @Published var error: String?

    private static func num(_ v: Any?) -> Int? { (v as? NSNumber)?.intValue ?? (v as? String).flatMap { Int($0) } }
    private static func dbl(_ v: Any?) -> Double? { (v as? NSNumber)?.doubleValue ?? (v as? String).flatMap { Double($0) } }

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
            await loadDigest(creds)
        } catch {
            self.error = APIError.describe(error)
        }
    }

    func loadDigest(_ creds: Credentials) async {
        do {
            let d = try await API(creds: creds).rpc("app_job_digest", json: ["p_limit": 15])
            let o = (try JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
            if let s = o["summary"] as? [String: Any], let tot = Self.num(s["total_matched"]), tot > 0 {
                digestSummary = DigestSummary(
                    totalMatched: tot,
                    withPay: Self.num(s["with_pay"]) ?? 0,
                    medianPayMid: Self.dbl(s["median_pay_mid"]),
                    remote: Self.num(s["remote"]) ?? 0,
                    localCount: Self.num(s.first { $0.key.hasSuffix("_local") }?.value) ?? 0
                )
            } else {
                digestSummary = nil
            }
            digest = (o["postings"] as? [[String: Any]] ?? []).compactMap { p in
                guard let title = p["title"] as? String, let url = p["url"] as? String else { return nil }
                let pay = (p["pay_text"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                let comm = (p["commute_label"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                let mode = (p["work_mode"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                let sen = (p["seniority"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                return DigestPosting(
                    marketId: Self.num(p["id"]),
                    company: p["company"] as? String ?? "",
                    title: title,
                    location: p["location"] as? String ?? "",
                    url: url,
                    track: p["track"] as? String ?? "general",
                    fit: Self.dbl(p["fit"]) ?? 0,
                    terms: Self.num(p["terms"]) ?? 0,
                    gaps: p["gaps"] as? [String] ?? [],
                    isNew: p["new"] as? Bool ?? false,
                    payText: pay,
                    commuteLabel: comm,
                    workMode: mode,
                    seniority: sen
                )
            }
        } catch {
            // Keep existing jobs screen usable even if digest fails to load
        }
    }

    enum PrepOutcome { case prepped(PrepResult), queued, failed }

    /// 1-tap dry-run prep (#1588): calls app_job_digest_prep when market_posting_id is present (returning instant
    /// matched/bank/gap terms + interview prep), else queues via app_job_add(url).
    func prep(_ p: DigestPosting, _ creds: Credentials) async -> PrepOutcome {
        preppingId = p.id
        defer { preppingId = nil }
        if let mid = p.marketId {
            do {
                let d = try await API(creds: creds).rpc("app_job_digest_prep", json: ["p_market_posting_id": mid])
                let o = (try JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
                let qs = (o["questions"] as? [[String: Any]] ?? []).compactMap { q -> PrepResult.Q? in
                    guard let qid = Self.num(q["id"]), let qt = q["question"] as? String else { return nil }
                    return PrepResult.Q(id: qid, category: q["category"] as? String ?? "", question: qt,
                                        termHits: Self.num(q["term_hits"]) ?? 0)
                }
                let gs = (o["open_gaps"] as? [[String: Any]] ?? []).compactMap { g -> PrepResult.G? in
                    guard let gid = Self.num(g["id"]), let pr = g["prompt"] as? String else { return nil }
                    return PrepResult.G(id: gid, story: g["story"] as? String ?? "Story", prompt: pr,
                                        termHits: Self.num(g["term_hits"]) ?? 0)
                }
                let res = PrepResult(
                    jobPostingId: Self.num(o["job_posting_id"]) ?? mid,
                    created: o["created"] as? Bool ?? false,
                    company: o["company"] as? String ?? p.company,
                    title: o["title"] as? String ?? p.title,
                    location: o["location"] as? String ?? p.location,
                    url: o["url"] as? String ?? p.url,
                    track: o["track"] as? String ?? p.track,
                    fit: Self.dbl(o["fit"]),
                    payText: (o["pay_text"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? p.payText,
                    commuteLabel: (o["commute_label"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? p.commuteLabel,
                    workMode: (o["work_mode"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? p.workMode,
                    seniority: (o["seniority"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? p.seniority,
                    matched: o["matched"] as? [String] ?? [],
                    bank: o["bank"] as? [String] ?? [],
                    gaps: o["gaps"] as? [String] ?? [],
                    questions: qs,
                    openGaps: gs
                )
                await load(creds)
                return .prepped(res)
            } catch {
                self.error = APIError.describe(error)
                return .failed
            }
        }
        return await call("app_job_add", ["url": p.url], creds) ? .queued : .failed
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

struct JobsView: View {
    @EnvironmentObject var store: Store
    @StateObject private var model = JobsModel()
    @State private var answering: JobsModel.Question?
    @State private var addingLink = false
    @State private var prepResult: JobsModel.PrepResult?
    @State private var queuedUrls: Set<String> = []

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
            if !model.digest.isEmpty {
                Section {
                    ForEach(model.digest) { p in
                        let inQueue = queuedUrls.contains(p.url) || model.postings.contains { $0.url == p.url }
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(alignment: .firstTextBaseline) {
                                Text(p.title).font(.subheadline.bold()).lineLimit(2)
                                Spacer()
                                Text("\(Int((p.fit * 100).rounded()))%")
                                    .font(.caption.bold().monospacedDigit())
                                    .foregroundStyle(p.fit >= 0.7 ? .green : p.fit >= 0.5 ? .orange : .secondary)
                            }
                            HStack(spacing: 6) {
                                Text("\(p.company.capitalized) · \(p.track)").font(.caption).foregroundStyle(.secondary)
                                if p.isNew {
                                    Text("New").font(.caption2.bold())
                                        .padding(.horizontal, 5).padding(.vertical, 1)
                                        .background(Color.blue.opacity(0.15)).foregroundStyle(.blue).clipShape(Capsule())
                                }
                            }
                            if p.payText != nil || p.commuteLabel != nil || p.seniority != nil {
                                JobMetaPills(payText: p.payText, commuteLabel: p.commuteLabel,
                                             workMode: p.workMode, seniority: p.seniority)
                            }
                            if !p.location.isEmpty {
                                Text(p.location).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                            }
                            if !p.gaps.isEmpty {
                                Text("Gaps: " + p.gaps.prefix(4).joined(separator: ", "))
                                    .font(.caption2).foregroundStyle(.orange).lineLimit(2)
                            }
                            HStack(spacing: 12) {
                                Button {
                                    queuedUrls.insert(p.url)
                                    Task {
                                        switch await model.prep(p, store.creds) {
                                        case .prepped(let res): prepResult = res
                                        case .queued: break
                                        case .failed: queuedUrls.remove(p.url)
                                        }
                                    }
                                } label: {
                                    if model.preppingId == p.id {
                                        ProgressView().controlSize(.small)
                                    } else {
                                        Label(inQueue ? (p.marketId != nil ? "View prep" : "Queued") : "Prep dry run",
                                              systemImage: inQueue ? "checkmark.circle" : "doc.text.magnifyingglass")
                                    }
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                                .disabled(model.preppingId != nil || (inQueue && p.marketId == nil))
                                if let u = URL(string: p.url) {
                                    Link("Open", destination: u).font(.caption)
                                }
                            }
                        }
                        .padding(.vertical, 2)
                    }
                } header: {
                    Text("Top matching postings (\(model.digest.count))")
                } footer: {
                    Text((model.digestSummary.map { $0.line + ". " } ?? "Local & US-Remote roles scored against your resume tracks. ")
                         + "Prep creates a dry-run draft and never submits.")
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
        .trackScreen("Job applications")
        .navigationDestination(item: $prepResult) { res in JobDigestPrepPage(result: res) }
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

/// #1588: Dry-run tailoring & interview prep breakdown returned by public.app_job_digest_prep.
struct JobDigestPrepPage: View {
    let result: JobsModel.PrepResult

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Text(result.title).font(.headline)
                    Text("\(result.company.capitalized) · \(result.track) track"
                         + (result.fit.map { " · \(Int(($0 * 100).rounded()))% fit" } ?? ""))
                        .font(.caption).foregroundStyle(.secondary)
                    if result.payText != nil || result.commuteLabel != nil || result.seniority != nil {
                        JobMetaPills(payText: result.payText, commuteLabel: result.commuteLabel,
                                     workMode: result.workMode, seniority: result.seniority)
                    }
                    if !result.location.isEmpty {
                        Text(result.location).font(.caption2).foregroundStyle(.secondary)
                    }
                    Label(result.created ? "Dry-run draft created (nothing submitted)" : "Existing dry-run draft updated (nothing submitted)",
                          systemImage: "lock.shield")
                        .font(.caption).foregroundStyle(.orange)
                        .padding(.top, 2)
                }
                if let u = URL(string: result.url) { Link("Open posting", destination: u).font(.caption) }
            }
            if !result.matched.isEmpty || !result.bank.isEmpty || !result.gaps.isEmpty {
                Section("Skill match") {
                    if !result.matched.isEmpty {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("On resume (\(result.matched.count))").font(.caption.bold()).foregroundStyle(.green)
                            Text(result.matched.joined(separator: ", ")).font(.caption)
                        }
                    }
                    if !result.bank.isEmpty {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("In your bank — surface first (\(result.bank.count))").font(.caption.bold()).foregroundStyle(.blue)
                            Text(result.bank.joined(separator: ", ")).font(.caption)
                        }
                    }
                    if !result.gaps.isEmpty {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Missing gaps (\(result.gaps.count))").font(.caption.bold()).foregroundStyle(.orange)
                            Text(result.gaps.joined(separator: ", ")).font(.caption)
                        }
                    }
                }
            }
            if !result.questions.isEmpty {
                Section("Relevant interview questions (\(result.questions.count))") {
                    ForEach(result.questions) { q in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(q.question).font(.subheadline)
                            Text("\(q.category.capitalized)" + (q.termHits > 0 ? " · \(q.termHits) matched term\(q.termHits == 1 ? "" : "s")" : ""))
                                .font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            if !result.openGaps.isEmpty {
                Section("Open interview gaps to fill (\(result.openGaps.count))") {
                    ForEach(result.openGaps) { g in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(g.story).font(.caption.bold()).foregroundStyle(.blue)
                            Text(g.prompt).font(.caption)
                        }
                    }
                }
            }
        }
        .navigationTitle("Dry-run prep")
        .navigationBarTitleDisplayMode(.inline)
        .trackScreen("Job digest prep")
    }
}

/// #430: Compact pay range, transit commute / Remote, and seniority pills on Job Digest & Prep cards.
private struct JobMetaPills: View {
    let payText: String?
    let commuteLabel: String?
    let workMode: String?
    let seniority: String?

    var body: some View {
        HStack(spacing: 6) {
            if let pay = payText {
                pill(pay, color: .green)
            }
            if let commute = commuteLabel {
                pill(commute, color: workMode == "remote" || commute.hasPrefix("Remote") ? .teal : .indigo)
            }
            if let sen = seniority {
                pill(sen.capitalized, color: .purple)
            }
        }
    }

    private func pill(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .lineLimit(1)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.14), in: Capsule())
            .foregroundStyle(color)
    }
}
