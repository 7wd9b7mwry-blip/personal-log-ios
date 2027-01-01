import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// One Claude work session in the "Work sessions" list: a phone request ("Have Claude do this now", analysis.dev_request:
/// a Claude Code session on the PC, scripts/dev_request_worker.py) or another session (analysis.claude_session: the
/// autonomous shift, the issue fixer, a dispatched subagent), both via public.app_dev_requests. Requests:
/// queued -> running -> done / needs you / failed (or waiting for budget, cancelled); they queue (up to 10 open) and
/// start in order (requests in parts of the system no running one touches run side by side; shifts after requests);
/// position is the place in line (the running one #1). Sessions: running (with a
/// heartbeat) -> done / needs you / failed.
struct DevRequest: Identifiable, Hashable {
    struct Commit: Hashable { let sha: String; let message: String }
    /// The user's answer to a needs-you item: go_ahead | skip | reply (+ text); followupID = the request it queued.
    struct Answer: Hashable { let answer: String; let text: String?; let at: Date?; let followupID: Int? }
    /// "Add details" (analysis.session_note): delivery pending | prompt | live | followup.
    struct Note: Hashable, Identifiable {
        let id: Int; let body: String; let imageCount: Int; let at: Date?
        let delivery: String; let deliveredAt: Date?; let followupID: Int?
    }

    let kind: String            // request | shift | fix_issues | subagent
    let rid: Int                // the dev_request / claude_session id
    let text: String
    let status: String
    let note: String?
    let summary: String?
    let commits: [Commit]
    let needsYou: [String]      // a request's needs_you / a session's questions
    let done: [String]
    let left: [String]
    let published: [String: String]?
    let cost: Double?
    let maxUSD: Double?
    let backend: String?
    let featureTitle: String?
    let issueTitle: String?
    let hasImage: Bool
    let imageCount: Int
    let fileCount: Int
    let created: Date?
    let started: Date?
    let finished: Date?
    let logTail: String?
    let position: Int?
    let answers: [Int: Answer]  // by needs-you index
    let notes: [Note]
    let parentRequestID: Int?   // a follow-up's parent: a phone request, or a session (analysis.claude_session)
    let parentSessionID: Int?
    let restartState: String?   // pending | launched | done: pc_services restarted by the PC worker, not asked of you
    let restartAfter: Date?
    let restartAt: Date?
    /// The parts of the system a request touches (dev_request.areas, the worker's classification; "all" = runs alone):
    /// requests sharing no area run side by side.
    let areas: [String]
    let review: CodeReview?     // the reviewer pass on its commits (analysis.code_review, phone request #109)
    var pcOffline = false

    /// A row of the request queue (analysis.dev_request): a phone request, or a scheduled shift waiting its turn
    /// (kind "shift"; once it starts, its session row is the shift).
    let isRequest: Bool
    var id: String { "\(isRequest ? "request" : kind)-\(rid)" }

    /// A queue row (`requests`) or, with `kind`, a session (`sessions`).
    init?(_ j: [String: Any], kind: String = "request") {
        guard let id = (j["id"] as? NSNumber)?.intValue else { return nil }
        isRequest = kind == "request"
        self.kind = j["kind"] as? String ?? kind
        rid = id
        text = (j["text"] as? String) ?? (j["title"] as? String) ?? ""
        status = j["status"] as? String ?? "queued"
        note = j["note"] as? String
        summary = j["summary"] as? String
        commits = (j["commits"] as? [[String: Any]] ?? []).compactMap { c in
            (c["sha"] as? String).map { Commit(sha: $0, message: c["message"] as? String ?? "") }
        }
        needsYou = (j["needs_you"] as? [String]) ?? (j["questions"] as? [String]) ?? []
        done = j["done"] as? [String] ?? []
        left = j["left"] as? [String] ?? []
        published = (j["published"] as? [String: Any]).map { p in p.mapValues { "\($0)" } }
        cost = Self.num(j["cost_usd"])
        maxUSD = Self.num(j["max_usd"]) ?? Self.num(j["budget_usd"])
        backend = j["backend"] as? String
        featureTitle = j["feature_title"] as? String
        issueTitle = j["issue_title"] as? String
        hasImage = j["has_image"] as? Bool ?? false
        imageCount = (j["image_count"] as? NSNumber)?.intValue ?? (hasImage ? 1 : 0)
        fileCount = (j["file_count"] as? NSNumber)?.intValue ?? 0
        created = Self.date(j["created_at"]) ?? Self.date(j["started_at"])
        started = Self.date(j["started_at"])
        finished = Self.date(j["finished_at"])
        logTail = j["log_tail"] as? String
        position = (j["position"] as? NSNumber)?.intValue
        var ans: [Int: Answer] = [:]
        for (k, v) in j["answers"] as? [String: [String: Any]] ?? [:] {
            guard let i = Int(k) else { continue }
            ans[i] = Answer(answer: v["answer"] as? String ?? "go_ahead", text: v["text"] as? String,
                            at: Self.date(v["at"]), followupID: (v["followup_id"] as? NSNumber)?.intValue)
        }
        answers = ans
        notes = (j["notes"] as? [[String: Any]] ?? []).compactMap { n in
            guard let id = (n["id"] as? NSNumber)?.intValue else { return nil }
            return Note(id: id, body: n["body"] as? String ?? "", imageCount: (n["image_count"] as? NSNumber)?.intValue ?? 0,
                        at: Self.date(n["at"]), delivery: n["delivery"] as? String ?? "pending",
                        deliveredAt: Self.date(n["delivered_at"]), followupID: (n["followup_id"] as? NSNumber)?.intValue)
        }
        parentRequestID = (j["parent_request_id"] as? NSNumber)?.intValue
        parentSessionID = (j["parent_session_id"] as? NSNumber)?.intValue
        restartState = j["restart_state"] as? String
        restartAfter = Self.date(j["restart_after"])
        restartAt = Self.date(j["restart_at"])
        areas = j["areas"] as? [String] ?? []
        review = CodeReview(j["review"])
    }

    /// The kind the answer / note / detail RPCs take: "request" or the session's kind.
    var apiKind: String { isRequest ? "request" : kind }
    var unanswered: [Int] { needsYou.indices.filter { answers[$0] == nil } }

    /// Parses a detail key ("request-497", "shift-392", "fix_issues-12") into (apiKind, rid).
    static func parseKey(_ key: String) -> (kind: String, id: Int)? {
        guard let dash = key.lastIndex(of: "-"),
              let id = Int(key[key.index(after: dash)...]) else { return nil }
        let k = String(key[..<dash])
        return k.isEmpty ? nil : (k, id)
    }

    var active: Bool { ["queued", "running", "waiting"].contains(status) }
    var cancellable: Bool { isRequest && (status == "queued" || status == "waiting") }
    var title: String {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? (featureTitle ?? issueTitle ?? "\(Self.kindTitle(kind)) #\(rid)") : t
    }
    /// For sorting: when it ended, else started, else was asked for.
    var when: Date { finished ?? started ?? created ?? .distantPast }

    static let kinds: [(String, String)] = [("all", "Everything"), ("request", "Phone requests"),
                                            ("shift", "Autonomous shifts"), ("fix_issues", "Issue fixer"),
                                            ("subagent", "Subagents")]
    static func kindTitle(_ k: String) -> String {
        switch k {
        case "request": return "Phone request"
        case "shift": return "Autonomous shift"
        case "fix_issues": return "Issue fixer"
        case "subagent": return "Subagent"
        default: return k
        }
    }
    static func kindIcon(_ k: String) -> String {
        switch k {
        case "request": return "iphone"
        case "shift": return "moon.stars"
        case "fix_issues": return "ladybug"
        default: return "person.2"
        }
    }

    var statusLabel: String {
        guard ["queued", "running", "waiting"].contains(status), !areas.isEmpty else { return baseStatusLabel }
        return baseStatusLabel + " · " + (areas == ["all"] ? "whole system" : areas.joined(separator: ", "))
    }

    private var baseStatusLabel: String {
        switch status {
        case "queued":
            if let p = position { return "Queued · #\(p) in line" + (pcOffline ? " · PC off" : "") }
            return pcOffline ? "Queued: waiting for the PC" : "Queued"
        case "running": return "Running"
        case "waiting": return position.map { "Waiting · #\($0) in line" } ?? "Waiting"
        case "done": return "Done"
        case "needs_you": return "Needs you"
        case "failed": return "Failed"
        case "skipped": return "Skipped: no plan free"
        case "cancelled": return "Cancelled"
        default: return status
        }
    }

    var statusColor: Color {
        switch status {
        case "done": return .green
        case "needs_you": return .orange
        case "failed": return .red
        case "cancelled", "skipped": return .secondary
        default: return .accentColor
        }
    }

    var statusIcon: String {
        switch status {
        case "done": return "checkmark.circle.fill"
        case "needs_you": return "person.crop.circle.badge.exclamationmark"
        case "failed": return "exclamationmark.triangle.fill"
        case "cancelled": return "xmark.circle"
        case "skipped": return "forward.end"
        case "waiting": return "hourglass"
        default: return "clock"
        }
    }

    /// "Claude API · $0.42 of $5.00 · 6 min"
    var costLine: String {
        var parts: [String] = []
        switch backend {
        case nil: break
        case let b? where b.hasPrefix("claude_api"): parts.append(b.contains("github") ? "Claude API (GitHub)" : "Claude API")
        case "claude_cli"?: parts.append("Claude subscription")
        case "claude_cli_2"?: parts.append("Claude subscription #2")
        case "codex"?: parts.append("ChatGPT")
        case let b?: parts.append(b)
        }
        if let cost {
            parts.append(maxUSD.map { String(format: "$%.2f of $%.2f", cost, $0) } ?? String(format: "$%.2f", cost))
        } else if let maxUSD, status != "done" || isRequest {
            parts.append(String(format: "budget $%.2f", maxUSD))
        }
        if let s = started {
            let mins = Int(((finished ?? Date()).timeIntervalSince(s) / 60).rounded())
            parts.append(mins >= 90 ? String(format: "%.1f h", Double(mins) / 60) : "\(mins) min")
        }
        return parts.joined(separator: " · ")
    }

    static func num(_ x: Any?) -> Double? { (x as? NSNumber)?.doubleValue ?? (x as? String).flatMap(Double.init) }
    static func date(_ x: Any?) -> Date? {
        guard let s = x as? String else { return nil }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: s) ?? ISO8601DateFormatter().date(from: s)
    }

    /// The report's markdown (bold, code, links) with its line breaks.
    static func markdown(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
    }
}

/// The work list (phone requests + the other sessions) + the API budget left (public.app_dev_requests), shared by the
/// screens below.
@MainActor final class DevRequests: ObservableObject {
    @Published var requests: [DevRequest] = []   // slim list rows (phone requests and sessions)
    @Published var details: [String: DevRequest] = [:]   // full rows fetched lazily on open (public.app_dev_request_detail)
    @Published var loadingDetail: Set<String> = []
    @Published var detailErrors: [String: String] = [:]
    /// Finished sessions' pc_services restart not done yet: the PC does one restart for all of them in a gap between
    /// sessions (within ~30 min, or as soon as the queue is empty); the queue never waits for it.
    var restartNote: String? {
        if requests.contains(where: { $0.restartState == "launched" }) { return "pc_services restarting now" }
        return requests.contains(where: { $0.restartState == "pending" }) ? "pc_services restart pending · next gap" : nil
    }
    @Published var monthLeft: Double?
    @Published var dayLeft: Double?
    @Published var monthCap: Double?
    @Published var dayCap: Double?
    @Published var quotas: [AIQuota] = []  // the subscriptions' usage windows (analysis.llm_quota, the PC every 10 min)
    @Published var quality: [String: String] = [:]  // per plan: its 30 days of work (analysis.backend_quality, #292)
    @Published var timeline: QuotaTimeline?  // every plan simulated together to the last reset (analysis/quota_timeline.py)
    @Published var open = 0              // open phone requests
    @Published var pcOffline = false
    @Published var nextShift: Date?
    @Published var nextShiftRoles: [String] = []   // the roles the next shift's lanes take (build lane, finder lanes)
    @Published var shiftSkips: String?   // #2628: shift slots no plan could run in 24 h, one grey line
    @Published var ideasOpen: Int?
    @Published var issuesOpen: Int?
    @Published var health: WorkHealth?   // ready backlog, fix-of-a-fix, unanswered Needs-you (analysis.work_health)
    @Published var error: String?

    var running: [DevRequest] { requests.filter { $0.status == "running" }.sorted { $0.when > $1.when } }
    var queue: [DevRequest] {
        requests.filter(\.cancellable).sorted { ($0.position ?? .max, $0.rid) < ($1.position ?? .max, $1.rid) }
    }
    var earlier: [DevRequest] { requests.filter { !$0.active }.sorted { $0.when > $1.when } }

    func request(_ rid: Int) -> DevRequest? { requests.first { $0.isRequest && $0.rid == rid } }
    func session(_ rid: Int) -> DevRequest? { requests.first { !$0.isRequest && $0.rid == rid } }

    /// Answers a needs-you item (index nil: every unanswered one, "Go ahead on all"): go_ahead | skip | reply.
    /// Returns the follow-up request it queued, if any.
    @discardableResult
    func answer(_ r: DevRequest, index: Int?, answer: String, text: String = "", _ creds: Credentials) async -> Int? {
        var p: [String: Any] = ["kind": r.apiKind, "id": r.rid, "answer": answer, "text": text]
        if let index { p["index"] = index }
        do {
            let d = try await API(creds: creds).rpc("app_session_answer", json: ["p": p])
            let o = (try JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
            await load(creds)
            if details[r.id] != nil { await loadDetail(key: r.id, creds) }
            return (o["followup_id"] as? NSNumber)?.intValue
        } catch {
            self.error = APIError.describe(error)
            return nil
        }
    }

    /// "Add details": the delivery (prompt | live | followup) and the follow-up's id; nil on an error.
    func addNote(_ r: DevRequest, body: String, images: [UIImage], _ creds: Credentials) async -> (String, Int?)? {
        var p: [String: Any] = ["kind": r.apiKind, "id": r.rid, "body": body]
        let shots = images.compactMap { $0.resized(width: 1400).jpegData(compressionQuality: 0.75)?.base64EncodedString() }
        if !shots.isEmpty { p["images"] = shots }
        do {
            let d = try await API(creds: creds).rpc("app_session_note", json: ["p": p])
            let o = (try JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
            error = nil
            await load(creds)
            if details[r.id] != nil { await loadDetail(key: r.id, creds) }
            return (o["delivery"] as? String ?? "prompt", (o["followup_id"] as? NSNumber)?.intValue)
        } catch {
            self.error = APIError.describe(error)
            return nil
        }
    }

    static func skipsLine(_ o: [String: Any]?) -> String? {
        guard let o, let n = (o["count"] as? NSNumber)?.intValue, n > 0 else { return nil }
        let roles = (o["lanes"] as? [String] ?? []).filter { !$0.isEmpty }
        var s = "\(n) slot\(n == 1 ? "" : "s") skipped in 24 h (no plan free)"
        if !roles.isEmpty { s += ": " + roles.joined(separator: ", ") }
        if let next = o["next_room"] as? String, !next.isEmpty { s += " · next room: " + next }
        return s
    }

    func load(_ creds: Credentials) async {
        do {
            let d = try await API(creds: creds).rpc("app_dev_requests")
            let o = (try JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
            pcOffline = o["pc_offline"] as? Bool ?? false
            nextShift = DevRequest.date(o["next_shift"])
            nextShiftRoles = o["next_shift_roles"] as? [String] ?? []
            shiftSkips = Self.skipsLine(o["shift_skips"] as? [String: Any])
            ideasOpen = (o["ideas_open"] as? NSNumber)?.intValue
            issuesOpen = (o["issues_open"] as? NSNumber)?.intValue
            health = WorkHealth(o["health"])
            var all = (o["requests"] as? [[String: Any]] ?? []).compactMap { DevRequest($0) }
            all += (o["sessions"] as? [[String: Any]] ?? []).compactMap { DevRequest($0, kind: "subagent") }
            for i in all.indices { all[i].pcOffline = pcOffline }
            requests = all
            let b = o["budget"] as? [String: Any] ?? [:]
            monthLeft = DevRequest.num(b["month_remaining_usd"])
            dayLeft = DevRequest.num(b["day_remaining_usd"])
            monthCap = DevRequest.num(b["month_cap_usd"])
            dayCap = DevRequest.num(b["day_cap_usd"])
            quotas = (o["quota"] as? [[String: Any]] ?? []).compactMap { AIQuota($0) }
            let delivered = (o["plan_delivered"] as? [String: Any] ?? [:]).compactMapValues { AIQuota.delivered($0) }
            quality = (o["backend_quality"] as? [String: Any] ?? [:]).compactMapValues { AIQuota.quality($0) }
                .merging(delivered) { q, d in d + "\n" + q }
            timeline = QuotaTimeline(o["timeline"])
            open = (o["open"] as? NSNumber)?.intValue ?? requests.filter { $0.isRequest && $0.active }.count
            error = nil
        } catch {
            self.error = APIError.describe(error)
        }
    }

    /// Lazily loads one session's or request's full record (full summary, done/left, commit messages, code review
    /// findings, notes, log_tail) from public.app_dev_request_detail so list polls stay small (#2004).
    func loadDetail(key: String, _ creds: Credentials) async {
        guard let parsed = DevRequest.parseKey(key) else { return }
        loadingDetail.insert(key)
        defer { loadingDetail.remove(key) }
        do {
            let d = try await API(creds: creds).rpc(
                "app_dev_request_detail",
                json: ["p_kind": parsed.kind, "p_id": parsed.id],
                screen: "Work sessions"
            )
            if let o = try JSONSerialization.jsonObject(with: d) as? [String: Any],
               var item = DevRequest(o, kind: parsed.kind == "request" ? "request" : "subagent") {
                item.pcOffline = (o["pc_offline"] as? Bool) ?? pcOffline
                if details.count >= 20, details[key] == nil, let drop = details.keys.first { details.removeValue(forKey: drop) }
                details[key] = item
                detailErrors.removeValue(forKey: key)
            } else {
                detailErrors[key] = "Session not found."
            }
        } catch {
            guard !Task.isCancelled, (error as? URLError)?.code != .cancelled else { return }
            detailErrors[key] = APIError.describe(error)
        }
    }

    func cancel(_ id: Int, _ creds: Credentials) async {
        do {
            _ = try await API(creds: creds).rpc("app_dev_request_cancel", json: ["p_id": id])
            await load(creds)
            let k = "request-\(id)"
            if details[k] != nil { await loadDetail(key: k, creds) }
        } catch {
            self.error = APIError.describe(error)
        }
    }

    /// Moves a queued request to the front of the line.
    func runNext(_ id: Int, _ creds: Credentials) async {
        do {
            _ = try await API(creds: creds).rpc("app_dev_request_run_next", json: ["p_id": id])
            await load(creds)
            let k = "request-\(id)"
            if details[k] != nil { await loadDetail(key: k, creds) }
        } catch {
            self.error = APIError.describe(error)
        }
    }

    /// Every 4 s while a phone request is in flight, 15 s while only other sessions run, else every 30 s, while the
    /// screen is open.
    func poll(_ creds: Credentials) async {
        while !Task.isCancelled {
            await load(creds)
            let s: UInt64 = requests.contains(where: { $0.isRequest && $0.active }) ? 4 : requests.contains(where: \.active) ? 15 : 30
            try? await Task.sleep(nanoseconds: s * 1_000_000_000)
        }
    }
}

/// More > "Work sessions": every Claude session on the repo, phone requests and the autonomous shifts, the issue fixer
/// and dispatched subagents. Running, the queue in order (cancel / Run next on each request) + the next scheduled
/// shift, then the earlier ones newest first; a kind filter; + queues a new phone request. Ideas & issues (the Issues
/// screen with its Ideas) is the secondary screen, one row at the top, pushed by value onto More's stack.
struct DevRequestsView: View {
    @EnvironmentObject var store: Store
    @StateObject private var model = DevRequests()
    @State private var adding = false
    @State private var kind = "all"
    @State private var linked: String?   // a request opened from its push (personallog://work/<id>, Store.openWorkKey)
    @State private var pendingApprovals: Set<Int>?   // venture approval ids still pending (#2727 step 3; nil = not loaded yet)
    @State private var knownApprovals: Set<Int> = []   // every venture approval id, any status (#4348)

    private func shown(_ rows: [DevRequest]) -> [DevRequest] { kind == "all" ? rows : rows.filter { $0.kind == kind } }

    var body: some View {
        List {
            if let e = model.error { Text(e).font(.footnote).foregroundStyle(.red) }
            Section {
                NavigationLink(value: MorePage.issues) {
                    HStack {
                        Label("Ideas & issues", systemImage: "lightbulb")
                        Spacer()
                        Text(openCounts).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Section {
                if let h = model.health { WorkHealthRows(h: h) }
                NavigationLink { OpenQuestionsView(model: model) } label: {
                    Label("Needs you · one list", systemImage: "person.fill.questionmark")
                }
                NavigationLink { DoneListView() } label: { Label("Done list · day, week, month", systemImage: "checklist") }
                NavigationLink { WorkDigestView() } label: { Label("Weekly digest", systemImage: "newspaper") }
                NavigationLink { MuseInboxView() } label: { Label("Muse inbox", systemImage: "tray") }
                NavigationLink { ShiftScheduleView() } label: { Label("Schedule · next 7 days", systemImage: "calendar.badge.clock") }
            } header: { Text("Health") } footer: {
                Text("Ready backlog: ideas the build shifts may take (yours, or value ≥ medium with the decision and payoff stated). Fix-of-a-fix: agent commits repairing what an agent changed in the week before; over 20 % pauses new features. Every session's commits get a code review by a second Claude model.")
            }
            let topDecisions = decisions
            if !topDecisions.isEmpty {
                Section {
                    ForEach(topDecisions) { row($0) }
                } header: { Text("Decisions for you") } footer: {
                    Text("The five Needs-you sessions that block the most (an approval first, then money or an account). A question about an approval that is no longer pending drops off this list on its own.")
                }
            }
            Section("AI quota") {
                if let tl = model.timeline { QuotaTimelineChart(tl: tl) }
                NavigationLink { LLMBudgetView() } label: {
                    QuotaRow(name: "Claude API", detail: apiLeft, sub: nil, warn: (model.dayLeft ?? 1) < 1 || (model.monthLeft ?? 1) < 1,
                             quality: model.quality["claude_api"])
                }
                ForEach(model.quotas) { q in
                    NavigationLink { LLMBudgetView() } label: { QuotaRow(name: q.title, detail: q.detail, sub: q.asOf, warn: q.full, quality: model.quality[q.id]) }
                }
            }
            Section {
                Button { adding = true } label: { Label("New fix request", systemImage: "plus.circle") }
                PickerRow(label: "Show", selection: $kind, options: DevRequest.kinds)
            } footer: {
                Text("Every Claude session on the repo: your requests from the phone, the scheduled autonomous shifts, the daily issue fixer and subagents the desktop session hands work to. Requests run on the PC one at a time, in order, each from the latest code: the extra plans first (Claude via agy on Ultra, then Pro), then the Claude API (within its monthly cap), the second Max account, your main subscription last. Under each plan: its last 30 days of agent work (sessions, code-review findings per reviewed session, follow-up fixes), to judge which plan can go.")
            }
            if let restart = model.restartNote {   // a note, never a blocker: the queue keeps running
                Section { Label(restart, systemImage: "arrow.clockwise").font(.caption).foregroundStyle(.secondary) }
            }
            let running = shown(model.running)
            if !running.isEmpty {
                Section("Running") { ForEach(running) { row($0) } }
            }
            let queue = shown(model.queue)
            let upcoming = model.nextShift != nil && (kind == "all" || kind == "shift")
            if !queue.isEmpty || upcoming {
                Section("Queue") {
                    ForEach(queue) { row($0) }
                    if upcoming, let next = model.nextShift { NextShiftRow(at: next, roles: model.nextShiftRoles, skips: model.shiftSkips) }
                }
            }
            let earlier = shown(model.earlier)
            if !earlier.isEmpty {
                Section("Earlier") { ForEach(earlier) { row($0) } }
            }
        }
        .navigationTitle("Work sessions")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { adding = true } label: { Image(systemName: "plus") }
            }
        }
        .sheet(isPresented: $adding, onDismiss: { Task { await model.load(store.creds) } }) {
            ClaudeDoView(featureID: nil, issueID: nil, context: nil)
        }
        .refreshable { await model.load(store.creds); await loadApprovals(force: true) }
        .task { await model.poll(store.creds) }
        .task { await loadApprovals() }
        .navigationDestination(item: $linked) { DevRequestDetail(key: $0, model: model) }
        .onAppear { takeLink() }
        .onChange(of: store.openWorkKey) { _, _ in takeLink() }
    }

    private func takeLink() {
        guard let k = store.openWorkKey else { return }
        store.openWorkKey = nil
        linked = k
    }
}

extension DevRequestsView {
    /// "$56 of $100 left today · $109 of $190 left this month"; under $1 left the router refuses every call, so the
    /// cap reads as reached (it was read as $0.02 spent, phone request #327)
    private var apiLeft: String {
        func usd(_ v: Double) -> String { "$" + String(format: v < 10 ? "%.2f" : "%.0f", v) }
        if let l = model.monthLeft, let c = model.monthCap, l < 1 {
            return "Monthly cap reached: \(usd(c - l)) of \(usd(c)) spent, back on the 1st"
        }
        var parts: [String] = []
        if let l = model.dayLeft, let c = model.dayCap { parts.append("\(usd(l)) of \(usd(c)) left today") }
        if let l = model.monthLeft, let c = model.monthCap { parts.append("\(usd(l)) of \(usd(c)) left this month") }
        return parts.isEmpty ? "…" : parts.joined(separator: " · ")
    }

    /// "12 ideas · 3 issues open"
    private var openCounts: String {
        guard let i = model.ideasOpen, let b = model.issuesOpen else { return "" }
        return "\(i) idea\(i == 1 ? "" : "s") · \(b) issue\(b == 1 ? "" : "s") open"
    }

    /// Venture approval ids (app_venture_approvals, all statuses), for the Decisions auto-close below (#2727 step 3);
    /// pull to refresh reloads them (#4348). A failure keeps the last load (nil at first: every question still shows).
    private func loadApprovals(force: Bool = false) async {
        guard force || pendingApprovals == nil else { return }
        do {
            let items = try await Ven.call("app_venture_approvals", ["status": "all"], store.creds) as? [[String: Any]] ?? []
            knownApprovals = Set(items.compactMap { Hunt.int($0["id"]) })
            pendingApprovals = Set(items.filter { ($0["status"] as? String) == "pending" }.compactMap { Hunt.int($0["id"]) })
        } catch { }
    }

    /// Needs-you sessions ranked by what they block (#2727 step 3): an approval first, then money / an account,
    /// newest first within a weight. A question about approvals whose #ids are all known venture approvals, none
    /// still pending, drops out (the Approvals screen owns it); a question citing any other #number (a work /
    /// issue id) always stays (#4348); with approvals not loaded yet, nothing drops.
    private var decisions: [DevRequest] {
        func approvalIDs(_ q: String) -> [Int] {
            guard let rx = try? NSRegularExpression(pattern: "#(\\d+)") else { return [] }
            let ns = q as NSString
            return rx.matches(in: q, range: NSRange(location: 0, length: ns.length)).compactMap {
                Int(ns.substring(with: $0.range(at: 1)))
            }
        }
        func weight(_ q: String) -> Int {
            let s = q.lowercased()
            if s.contains("approv") { return 3 }
            if s.contains("$") || s.contains("spend") || s.contains("price") || s.contains("subscription")
                || s.contains("buy") || s.contains("pay") { return 2 }
            if s.contains("sign in") || s.contains("login") || s.contains("account") || s.contains("password") { return 2 }
            return 1
        }
        return shown(model.earlier).compactMap { r -> (Int, DevRequest)? in
            let live = r.unanswered.map { r.needsYou[$0] }.filter { q in
                guard let pending = pendingApprovals, q.lowercased().contains("approv") else { return true }
                let ids = approvalIDs(q)
                return ids.isEmpty || ids.contains { pending.contains($0) || !knownApprovals.contains($0) }
            }
            guard !live.isEmpty else { return nil }
            return (live.map(weight).max() ?? 1, r)
        }.sorted { ($0.0, $0.1.when) > ($1.0, $1.1.when) }.prefix(5).map { $0.1 }
    }

    private func row(_ r: DevRequest) -> some View {
        NavigationLink { DevRequestDetail(key: r.id, model: model) } label: { DevRequestRow(r: r) }
            .swipeActions {
                if r.cancellable {
                    Button("Cancel", role: .destructive) { Task { await model.cancel(r.rid, store.creds) } }
                    if r.id != model.queue.first?.id {
                        Button("Run next") { Task { await model.runNext(r.rid, store.creds) } }.tint(.blue)
                    }
                }
            }
    }
}

/// "Phone request" / "Autonomous shift" / "Issue fixer" / "Subagent".
struct WorkKindBadge: View {
    let kind: String

    var body: some View {
        Label(DevRequest.kindTitle(kind), systemImage: DevRequest.kindIcon(kind))
            .font(.caption2.weight(.medium)).foregroundStyle(.secondary).labelStyle(.titleAndIcon)
            .padding(.horizontal, 6).padding(.vertical, 1)
            .overlay(Capsule().stroke(Color.secondary.opacity(0.4)))
    }
}

/// The next scheduled autonomous shift (analysis.setting autonomous_shift.times, the scheduled task's times); when its
/// time comes it joins the queue above.
struct NextShiftRow: View {
    let at: Date
    var roles: [String] = []
    var skips: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            WorkKindBadge(kind: "shift")
            HStack(spacing: 6) {
                Image(systemName: "calendar.badge.clock").foregroundStyle(.secondary).font(.caption)
                Text("Autonomous shift · next at \(label)").font(.subheadline)
            }
            if !roles.isEmpty {
                Text(roles.count == 1 ? "Role: \(roles[0])" : "Roles: \(roles.joined(separator: ", ")) (side by side)")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let skips {
                Text(skips).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var label: String {
        let t = at.formatted(date: .omitted, time: .shortened)
        let cal = Calendar.current
        return cal.isDateInToday(at) ? t : cal.isDateInTomorrow(at) ? "\(t) tomorrow" : at.formatted(.dateTime.weekday().hour().minute())
    }
}

struct DevRequestRow: View {
    let r: DevRequest

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            WorkKindBadge(kind: r.kind)
            Text(r.title).font(.subheadline).lineLimit(2)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if r.status == "running" { ProgressView().controlSize(.mini) } else {
                    Image(systemName: r.statusIcon).foregroundStyle(r.statusColor).font(.caption)
                }
                Text(r.statusLabel).font(.caption.weight(.semibold)).foregroundStyle(r.statusColor)
                Text(r.costLine).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            if let s = r.summary ?? r.note, !s.isEmpty {
                Text(DevRequest.markdown(s)).font(.caption).foregroundStyle(.secondary).lineLimit(3)
            }
            if !r.commits.isEmpty {
                Text((r.commits.count == 1 ? "1 commit · \(r.commits[0].sha)" : "\(r.commits.count) commits")
                     + (r.review.map { " · review: \($0.headline.lowercased())" } ?? ""))
                    .font(.caption2.monospaced()).foregroundStyle(r.review?.color == .red ? .red : .secondary)
            }
        }
    }
}

/// One session: status, summary, done / left / what needs you, commits, the app build, cost, the session's output;
/// a phone request can be cancelled or moved up while it hasn't started.
struct DevRequestDetail: View {
    @EnvironmentObject var store: Store
    let key: String
    @ObservedObject var model: DevRequests
    @State private var showLog = false

    var body: some View {
        let detail = model.details[key]
        let found = detail ?? model.requests.first(where: { $0.id == key })
        let detailErr = model.detailErrors[key]
        List {
            if let r = found {
                if let detailErr {
                    Section { Text(detailErr).font(.footnote).foregroundStyle(.red) }
                } else if detail == nil && model.loadingDetail.contains(key) {
                    Section {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("Loading full details…").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                Section {
                    WorkKindBadge(kind: r.kind)
                    Text(r.title).font(.body)
                    if let f = r.featureTitle { Label("Idea: \(f)", systemImage: "lightbulb").font(.caption) }
                    if let i = r.issueTitle { Label("Issue: \(i)", systemImage: "ladybug").font(.caption) }
                    if r.hasImage {
                        Label(r.imageCount > 1 ? "\(r.imageCount) screenshots attached" : "Screenshot attached", systemImage: "photo")
                            .font(.caption)
                    }
                    if r.fileCount > 0 {
                        Label(r.fileCount > 1 ? "\(r.fileCount) files attached" : "File attached", systemImage: "doc").font(.caption)
                    }
                    if let s = r.started {
                        Text("Started \(s.formatted(date: .abbreviated, time: .shortened))"
                             + (r.finished.map { ", ended \($0.formatted(date: .omitted, time: .shortened))" } ?? ""))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Section("Status") {
                    HStack {
                        if r.active && r.status != "waiting" { ProgressView().controlSize(.small) } else {
                            Image(systemName: r.statusIcon).foregroundStyle(r.statusColor)
                        }
                        Text(r.statusLabel).foregroundStyle(r.statusColor)
                    }
                    if let n = r.note, !n.isEmpty { Text(n).font(.caption).foregroundStyle(.secondary) }
                    Text(r.costLine).font(.caption).foregroundStyle(.secondary)
                    if r.cancellable {
                        if r.id != model.queue.first?.id {
                            Button("Run next") { Task { await model.runNext(r.rid, store.creds) } }
                        }
                        Button("Cancel request", role: .destructive) { Task { await model.cancel(r.rid, store.creds) } }
                    }
                }
                if let s = r.summary, !s.isEmpty {
                    Section("What Claude did") { Text(DevRequest.markdown(s)).font(.callout).textSelection(.enabled) }
                }
                if !r.done.isEmpty {
                    Section("Done") { ForEach(r.done, id: \.self) { Label($0, systemImage: "checkmark").font(.callout) } }
                }
                if !r.left.isEmpty {
                    Section("Left") { ForEach(r.left, id: \.self) { Label($0, systemImage: "ellipsis.circle").font(.callout) } }
                }
                if !r.needsYou.isEmpty {
                    Section {
                        ForEach(Array(r.needsYou.enumerated()), id: \.offset) { i, q in
                            NeedsYouItem(r: r, index: i, question: q, model: model)
                        }
                        if r.unanswered.count > 1 {
                            Button { Task { await model.answer(r, index: nil, answer: "go_ahead", store.creds) } } label: {
                                Label("Go ahead on all", systemImage: "checkmark.circle")
                            }
                        }
                    } header: { Text(r.isRequest ? "Needs you" : "Questions") } footer: {
                        Text("Go ahead or a reply queues a follow-up request with the question and your answer; Skip only records it.")
                    }
                }
                if let rv = r.review { CodeReviewSection(review: rv) }
                if let state = r.restartState {
                    Section("PC services") { RestartRow(state: state, after: r.restartAfter, at: r.restartAt) }
                }
                if r.parentRequestID != nil || r.parentSessionID != nil {
                    Section("Follow-up to") {
                        if let pid = r.parentRequestID, let p = model.request(pid) {
                            NavigationLink { DevRequestDetail(key: p.id, model: model) } label: { DevRequestRow(r: p) }
                        } else if let sid = r.parentSessionID, let p = model.session(sid) {
                            NavigationLink { DevRequestDetail(key: p.id, model: model) } label: { DevRequestRow(r: p) }
                        } else {
                            Text(r.parentRequestID.map { "Request #\($0)" } ?? "Session #\(r.parentSessionID ?? 0)")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                    }
                }
                let follows = model.requests.filter { f in
                    f.isRequest && (r.isRequest ? f.parentRequestID == r.rid : f.parentSessionID == r.rid)
                }
                if !follows.isEmpty {
                    Section("Follow-ups") {
                        ForEach(follows) { f in
                            NavigationLink { DevRequestDetail(key: f.id, model: model) } label: { DevRequestRow(r: f) }
                        }
                    }
                }
                if !r.commits.isEmpty {
                    Section("Commits") {
                        ForEach(r.commits, id: \.sha) { c in
                            HStack(alignment: .firstTextBaseline) {
                                Text(c.sha).font(.caption.monospaced()).foregroundStyle(.secondary)
                                Text(c.message).font(.caption).lineLimit(3)
                            }
                        }
                    }
                }
                if let p = r.published {
                    Section("App build") {
                        let c = p["conclusion"] ?? "pending"
                        Label("Published to TestFlight: \(c)",
                              systemImage: c == "success" ? "checkmark.seal" : c == "failure" ? "xmark.seal" : "clock")
                            .foregroundStyle(c == "success" ? .green : c == "failure" ? .red : .secondary)
                        if let run = p["run"], let url = URL(string: run), run.hasPrefix("http") {
                            Link("Open the build run", destination: url).font(.caption)
                        }
                    }
                }
                SessionNotesSection(r: r, model: model)
                if let tail = r.logTail, !tail.isEmpty {
                    Section {
                        DisclosureGroup("Session output", isExpanded: $showLog) {
                            Text(tail).font(.caption2.monospaced()).textSelection(.enabled)
                        }
                    }
                }
            } else if let detailErr {
                Text(detailErr).font(.footnote).foregroundStyle(.red)
                Button("Retry") { Task { await model.loadDetail(key: key, store.creds) } }
            } else {
                ProgressView()
            }
        }
        .navigationTitle(found.map { $0.isRequest && $0.kind == "request" ? "Request #\($0.rid)" : DevRequest.kindTitle($0.kind) } ?? "Work session")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable {
            await model.load(store.creds)
            await model.loadDetail(key: key, store.creds)
        }
        .task(id: key) {
            while !Task.isCancelled {
                await model.loadDetail(key: key, store.creds)
                guard (model.details[key] ?? model.requests.first(where: { $0.id == key }))?.active == true else { break }
                let s: UInt64 = key.hasPrefix("request-") ? 4 : 15
                try? await Task.sleep(nanoseconds: s * 1_000_000_000)
            }
        }
    }
}

/// "Have Claude do this now": on an idea or an issue (featureID / issueID, with its title as context) or a new fix
/// request. A short instruction, optional screenshots (up to 6), confirm (the server caps it at $8 of API money); then the
/// request's live status right here.
struct ClaudeDoView: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    let featureID: Int?
    let issueID: Int?
    let context: String?
    @StateObject private var model = DevRequests()
    @State private var text = ""
    @State private var images: [UIImage] = []           // in the order picked
    @State private var files: [PickedFile] = []
    @State private var confirming = false
    @State private var sending = false
    @State private var sentID: Int?
    @State private var error: String?

    var body: some View {
        OwnStack {
            List {
                if let sentID, let r = model.request(sentID) {
                    Section("Your request") { DevRequestRow(r: r) }
                    Section {
                        NavigationLink("Details") { DevRequestDetail(key: "request-\(sentID)", model: model) }
                        if r.cancellable {
                            Button("Cancel request", role: .destructive) { Task { await model.cancel(r.rid, store.creds) } }
                        }
                    } footer: { Text("You get a notification when it finishes. You can close this.") }
                } else {
                    if let context {
                        Section(featureID != nil ? "Idea" : "Issue") { Text(context).font(.callout) }
                    }
                    Section {
                        TextField(context == nil ? "What should Claude fix or build?" : "Anything to add or clarify (optional)",
                                  text: $text, axis: .vertical)
                            .lineLimit(3...8)
                        ScreenshotPicker(images: $images)
                        FileAttachPicker(files: $files)
                    }
                    if model.open > 0 {
                        Section {
                            Text(model.open == 1 ? "One request is ahead: this one queues and starts when it finishes, from its changes."
                                                 : "\(model.open) requests are ahead: this one queues and runs after them, in order.")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    if let e = error ?? model.error { Text(e).font(.footnote).foregroundStyle(.red) }
                    Section {
                        Button {
                            confirming = true
                        } label: {
                            Label(sending ? "Sending…" : model.open > 0 ? "Add to the queue" : "Have Claude do this now",
                                  systemImage: "hammer")
                        }
                        .disabled(sending || (context == nil && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
                    }
                }
            }
            .navigationTitle("Have Claude do this")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(sentID == nil ? "Cancel" : "Done") { dismiss() } } }
            .confirmationDialog(model.open > 0 ? "Queue a Claude session on the repo?" : "Start a Claude session on the repo?",
                                isPresented: $confirming, titleVisibility: .visible) {
                Button(model.open > 0 ? "Queue" : "Start") { Task { await send() } }
            } message: {
                Text("It commits and pushes its changes, and publishes the app if it changes it.")
            }
            .task(id: sentID) {
                guard let id = sentID else {
                    await model.load(store.creds)
                    return
                }
                if model.request(id) != nil { try? await Task.sleep(nanoseconds: 4_000_000_000) }
                await model.poll(store.creds)
            }
        }
    }

    private func send() async {
        sending = true
        defer { sending = false }
        var p: [String: Any] = ["text": text]
        if let featureID { p["feature_request_id"] = featureID }
        if let issueID { p["issue_id"] = issueID }
        let shots = images.compactMap { $0.resized(width: 1400).jpegData(compressionQuality: 0.75)?.base64EncodedString() }
        if !shots.isEmpty { p["images"] = shots }
        if !files.isEmpty { p["files"] = files.map(\.payload) }
        do {
            let d = try await API(creds: store.creds).rpc("app_dev_request_create", json: ["p": p])
            let o = (try JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
            let createdID = (o["id"] as? NSNumber)?.intValue
            error = nil
            await model.load(store.creds)
            sentID = createdID
        } catch {
            self.error = APIError.describe(error)
        }
    }
}

/// A file picked from Files (any type: an Overleaf .zip, .tex, PDF, ...), sent as base64 with its name and type.
struct PickedFile: Identifiable {
    let id = UUID()
    let name: String
    let mime: String?
    let data: Data
    var payload: [String: Any] { ["name": name, "mime": mime ?? "", "data": data.base64EncodedString()] }

    static func load(_ url: URL) -> PickedFile? {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url) else { return nil }
        return PickedFile(name: url.lastPathComponent, mime: UTType(filenameExtension: url.pathExtension)?.preferredMIMEType, data: data)
    }
}

/// Up to 6 files of any type from Files, listed with an x each (next to the screenshots on "Have Claude do this").
struct FileAttachPicker: View {
    @Binding var files: [PickedFile]
    var title = "Files"
    var types: [UTType] = [.item]
    var maxFiles = 6
    var maxBytes = 10_000_000
    @State private var picking = false
    @State private var error: String?

    var body: some View {
        Button { picking = true } label: {
            Label(files.isEmpty ? title : "\(title) (\(files.count) of \(maxFiles))", systemImage: "paperclip")
        }
        .buttonStyle(.borderless)
        .disabled(files.count >= maxFiles)
        .fileImporter(isPresented: $picking, allowedContentTypes: types, allowsMultipleSelection: maxFiles > 1) { result in
            guard case .success(let urls) = result else { return }
            error = nil
            for u in urls where files.count < maxFiles {
                guard let f = PickedFile.load(u) else { error = "Couldn't read \(u.lastPathComponent)"; continue }
                if f.data.count > maxBytes { error = "\(f.name) is too big (at most \(maxBytes / 1_000_000) MB)"; continue }
                files.append(f)
            }
        }
        if let error { Text(error).font(.caption).foregroundStyle(.red) }
        ForEach(files) { f in
            HStack {
                Image(systemName: "doc").foregroundStyle(.secondary)
                Text(f.name).font(.callout).lineLimit(1)
                Spacer()
                Text(ByteCountFormatter.string(fromByteCount: Int64(f.data.count), countStyle: .file)).font(.caption).foregroundStyle(.secondary)
                Button { files.removeAll { $0.id == f.id } } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                    .buttonStyle(.borderless)
            }
        }
    }
}

/// Up to 6 screenshots in the order picked, with thumbnails and an x on each (new requests and "Add details").
struct ScreenshotPicker: View {
    @Binding var images: [UIImage]
    @State private var picks: [PhotosPickerItem] = []
    static let maxShots = 6

    var body: some View {
        PhotosPicker(selection: $picks, maxSelectionCount: Self.maxShots, selectionBehavior: .ordered, matching: .images) {
            Label(images.isEmpty ? "Screenshots" : "Screenshots (\(images.count) of \(Self.maxShots))",
                  systemImage: "photo.on.rectangle")
        }
        .buttonStyle(.borderless)
        .onChange(of: picks) { _, items in
            Task {
                var out: [UIImage] = []
                for item in items {
                    if let data = try? await item.loadTransferable(type: Data.self), let img = UIImage(data: data) { out.append(img) }
                }
                images = out
            }
        }
        .onChange(of: images.isEmpty) { _, empty in if empty { picks = [] } }   // cleared after sending
        if !images.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(Array(images.enumerated()), id: \.offset) { i, img in
                        Image(uiImage: img).resizable().scaledToFill()
                            .frame(width: 64, height: 64).clipShape(RoundedRectangle(cornerRadius: 8))
                            .overlay(alignment: .topTrailing) {
                                Button { remove(i) } label: {
                                    Image(systemName: "xmark.circle.fill").font(.system(size: 20))
                                        .symbolRenderingMode(.palette).foregroundStyle(.white, .black.opacity(0.6))
                                }
                                .buttonStyle(.borderless).offset(x: 6, y: -6)
                            }
                    }
                }
                .padding(.vertical, 6).padding(.trailing, 6)
            }
        }
    }

    /// Drops one screenshot (its picker item too, so the picker's selection matches the thumbnails).
    private func remove(_ i: Int) {
        guard images.indices.contains(i) else { return }
        images.remove(at: i)
        if picks.indices.contains(i) { picks.remove(at: i) }
    }
}

/// One "Needs you" item: Go ahead as you think / Not now / a reply. Go ahead and a reply queue a follow-up request
/// (public.app_session_answer); once answered: "You: go ahead · 11:50 PM", with its follow-up.
struct NeedsYouItem: View {
    @EnvironmentObject var store: Store
    let r: DevRequest
    let index: Int
    let question: String
    @ObservedObject var model: DevRequests
    @State private var replying = false
    @State private var reply = ""
    @State private var sending = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(question, systemImage: "person.fill.questionmark").font(.callout)
            if let a = r.answers[index] {
                Text(answered(a)).font(.caption).foregroundStyle(.secondary)
                if let f = a.followupID, let fr = model.request(f) {
                    NavigationLink { DevRequestDetail(key: fr.id, model: model) } label: {
                        Text("Follow-up #\(f) · \(fr.statusLabel)").font(.caption)
                    }
                }
            } else if replying {
                TextField("Your answer", text: $reply, axis: .vertical).lineLimit(2...6).textFieldStyle(.roundedBorder)
                HStack {
                    Button("Cancel") { replying = false }
                    Spacer()
                    Button(sending ? "Sending…" : "Send") { send("reply") }
                        .disabled(sending || reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .buttonStyle(.borderless)
            } else {
                HStack(spacing: 8) {
                    Button("Go ahead as you think") { send("go_ahead") }.buttonStyle(.borderedProminent)
                    Button("Not now") { send("skip") }.buttonStyle(.bordered)
                    Button("Reply") { replying = true }.buttonStyle(.bordered)
                }
                .controlSize(.small).lineLimit(1).disabled(sending)
            }
        }
        .padding(.vertical, 2)
    }

    private func answered(_ a: DevRequest.Answer) -> String {
        let what: String
        switch a.answer {
        case "go_ahead": what = "go ahead"
        case "skip": what = "not now"
        default: what = "\u{201C}\(a.text ?? "")\u{201D}"
        }
        return (["You: \(what)", a.at.map { $0.formatted(date: .omitted, time: .shortened) }].compactMap { $0 }).joined(separator: " · ")
    }

    private func send(_ answer: String) {
        sending = true
        Task {
            await model.answer(r, index: index, answer: answer, text: answer == "reply" ? reply : "", store.creds)
            sending = false
            replying = false
        }
    }
}

/// A finished session's change needs pc_services restarted: the PC worker does it (scripts/restart_pc_services.py),
/// not you: one batched restart in a gap between sessions; the queue never waits for it.
struct RestartRow: View {
    let state: String
    let after: Date?
    let at: Date?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            switch state {
            case "done":
                Label("Restarted" + (at.map { " " + $0.formatted(date: .omitted, time: .shortened) } ?? ""),
                      systemImage: "checkmark.circle").foregroundStyle(.green)
            case "launched":
                Label("Restarting now", systemImage: "arrow.clockwise").foregroundStyle(Color.accentColor)
            default:
                Label(pendingText, systemImage: "clock")
            }
            Text("Its change needs pc_services restarted. The PC does one restart for all pending ones in a gap between sessions (within about 30 minutes, sooner when the queue is empty); requests never wait for it.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .font(.callout)
    }

    private var pendingText: String {
        if let after, after > Date() { return "Restarts by itself at " + after.formatted(date: .omitted, time: .shortened) }
        return "Restarts by itself in the next gap"
    }
}

/// "Add details" on a session: text + screenshots (public.app_session_note). Queued: into its prompt when it starts.
/// Running: the session reads new notes between steps (scripts/session_notes.py); unread ones become a follow-up when
/// it ends. Finished: a follow-up request right away ("also do X", "that's not quite right, Y").
struct SessionNotesSection: View {
    @EnvironmentObject var store: Store
    let r: DevRequest
    @ObservedObject var model: DevRequests
    @State private var text = ""
    @State private var images: [UIImage] = []
    @State private var sending = false
    @State private var result: String?

    var body: some View {
        Section {
            ForEach(r.notes) { n in
                VStack(alignment: .leading, spacing: 3) {
                    Text(n.body).font(.callout).textSelection(.enabled)
                    if n.imageCount > 0 {
                        Label(n.imageCount == 1 ? "1 screenshot" : "\(n.imageCount) screenshots", systemImage: "photo").font(.caption)
                    }
                    Text(fate(n)).font(.caption).foregroundStyle(.secondary)
                    if let f = n.followupID, let fr = model.request(f) {
                        NavigationLink { DevRequestDetail(key: fr.id, model: model) } label: {
                            Text("Follow-up #\(f) · \(fr.statusLabel)").font(.caption)
                        }
                    }
                }
            }
            TextField(r.active ? "More details or a correction" : "Also do X, or: not quite right, Y",
                      text: $text, axis: .vertical)
                .lineLimit(2...6)
            ScreenshotPicker(images: $images)
            Button {
                Task { await send() }
            } label: {
                Label(sending ? "Sending…" : "Send", systemImage: "paperplane")
            }
            .disabled(sending || (text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && images.isEmpty))
            if let result { Text(result).font(.caption).foregroundStyle(.secondary) }
        } header: {
            Text("Add details")
        } footer: {
            Text(footer)
        }
    }

    private var footer: String {
        switch r.status {
        case "queued", "waiting": return "Goes into its prompt when it starts."
        case "running": return "The session checks for new details after each step. If it ends before reading them, they become a follow-up request."
        default: return "Queues a follow-up request that continues from this session's commits."
        }
    }

    private func fate(_ n: DevRequest.Note) -> String {
        let when = n.at.map { $0.formatted(date: .omitted, time: .shortened) + " · " } ?? ""
        switch n.delivery {
        case "prompt": return when + "In its prompt"
        case "live": return when + "Read by the session" + (n.deliveredAt.map { " at " + $0.formatted(date: .omitted, time: .shortened) } ?? "")
        case "followup": return when + "Follow-up request #\(n.followupID ?? 0)"
        default: return when + (r.status == "running" ? "Waiting for the session to read it" : "Goes into its prompt when it starts")
        }
    }

    private func send() async {
        sending = true
        defer { sending = false }
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let sent = await model.addNote(r, body: body, images: images, store.creds) else {
            result = model.error
            return
        }
        let (delivery, follow) = sent
        text = ""
        images = []
        switch delivery {
        case "live": result = "Sent to the running session: it reads it after its current step (if it ends first, it becomes a follow-up)."
        case "followup": result = "Queued as follow-up request #\(follow ?? 0)."
        default: result = "Added: it goes into the prompt when it starts."
        }
    }
}

/// A subscription's usage windows (analysis.llm_quota via app_dev_requests' quota): Claude Code's /usage numbers
/// (claude_cli), the second Max account's rate-limit headers (claude_cli_2) and the Codex CLI's rate limits (codex).
struct AIQuota: Identifiable {
    struct Window { let name: String; let used: Double; let resets: Date?; let projected: Double? }
    let id: String
    let windows: [Window]
    let plan: String?
    let error: String?
    let checked: Date?
    let asOfDate: Date?

    init?(_ o: [String: Any]) {
        guard let b = o["backend"] as? String else { return nil }
        id = b
        plan = o["plan"] as? String
        error = o["error"] as? String
        checked = DevRequest.date(o["checked_at"])
        asOfDate = DevRequest.date(o["as_of"])
        windows = (o["windows"] as? [[String: Any]] ?? []).map {
            Window(name: $0["name"] as? String ?? "", used: DevRequest.num($0["used_pct"]) ?? 0, resets: DevRequest.date($0["resets_at"]),
                   projected: DevRequest.num($0["projected_pct"]))
        }
    }

    var title: String {
        let name = id == "claude_cli" ? "Claude CLI" : id == "claude_cli_2" ? "Claude CLI #2" : id == "codex" ? "Codex CLI" : id
        guard let plan, !plan.isEmpty else { return name }
        return "\(name) (\(id == "codex" ? "ChatGPT " : "")\(plan.capitalized))"
    }

    /// A window that has reset since the PC looked counts as empty.
    private func used(_ w: Window) -> Double { (w.resets.map { $0 < Date() } ?? false) ? 0 : w.used }
    var full: Bool { windows.contains { used($0) >= 100 } }

    /// "100% used of the 5 h window, resets 3:22 PM · weekly 29%, resets Sun 8:06 PM (on pace for 54%)"
    var detail: String {
        if windows.isEmpty { return error ?? "usage % not available" }
        return windows.enumerated().map { i, w in
            let pct = "\(Int(used(w).rounded()))%"
            var t = i == 0 ? "\(pct) used of the \(w.name) window" : "\(w.name) \(pct)"
            if let r = w.resets, r > Date() {
                t += ", resets " + AIQuota.when(r)
                // the pool timeline's % at the reset (analysis/quota_timeline.py: every plan together in the router's
                // order); the PC's own-rate projection while the timeline is missing (scripts/usage_autopilot.py, #333)
                if let p = w.projected { t += " (on pace for \(Int(min(p, 999).rounded()))%)" }
            }
            return t
        }.joined(separator: " · ")
    }

    var asOf: String? {
        guard let d = asOfDate ?? checked else { return error }
        return "as of " + AIQuota.when(d) + (error.map { " · " + $0 } ?? "")
    }

    /// "30 d: 41 sessions · 2 failed · 0.04 high · 1.0 medium findings / review · 9 follow-ups" from one plan's
    /// app_dev_requests backend_quality entry {"7": {...}, "30": {...}} (analysis.backend_quality)
    static func quality(_ v: Any) -> String? {
        guard let w = (v as? [String: Any])?["30"] as? [String: Any],
              let n = DevRequest.num(w["sessions"]), n > 0 else { return nil }
        var t = "30 d: \(Int(n)) session\(n == 1 ? "" : "s")"
        if let f = DevRequest.num(w["failed"]), f > 0 { t += " · \(Int(f)) failed" }
        if let h = DevRequest.num(w["high_per_review"]), let m = DevRequest.num(w["medium_per_review"]) {
            t += " · " + String(format: "%.2g high · %.2g medium findings / review", h, m)
        } else {
            t += " · not reviewed"
        }
        if let fu = DevRequest.num(w["followups"]), fu > 0 { t += " · \(Int(fu)) follow-up\(fu == 1 ? "" : "s")" }
        return t
    }

    /// #2208: "7 d: 14 finished · 2.0 h · 0% failed calls · $3.29 / finished" from one plan's app_dev_requests
    /// plan_delivered entry (analysis.plan_delivered: what the plan delivered this week, for the which-plan-goes call)
    static func delivered(_ v: Any) -> String? {
        guard let w = v as? [String: Any] else { return nil }
        let fin = DevRequest.num(w["sessions_finished"]) ?? 0, calls = DevRequest.num(w["calls"]) ?? 0
        guard fin > 0 || calls > 0 else { return nil }
        var t = "7 d: \(Int(fin)) finished"
        if let s = DevRequest.num(w["sessions_shared"]), s > 0 { t += " + \(Int(s)) shared" }
        if let h = DevRequest.num(w["session_hours"]) { t += String(format: " · %.1f h", h) }
        if let f = DevRequest.num(w["failed_call_pct"]) { t += String(format: " · %.0f%% failed calls", f) }
        if let u = DevRequest.num(w["usd_per_finished_session"]), fin > 0 { t += String(format: " · $%.2f / finished", u) }
        return t
    }

    static func when(_ d: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = Calendar.current.isDateInToday(d) ? "h:mm a" : "EEE h:mm a"
        return f.string(from: d)
    }
}

struct QuotaRow: View {
    let name: String
    let detail: String
    let sub: String?
    let warn: Bool
    var quality: String? = nil   // the plan's 30 days of work (analysis.backend_quality)

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(name).font(.subheadline.weight(.medium))
            Text(detail).font(.caption).foregroundStyle(warn ? .orange : .secondary)
            if let quality { Text(quality).font(.caption2).foregroundStyle(.secondary) }
            if let sub { Text(sub).font(.caption2).foregroundStyle(.tertiary) }
        }
    }
}
