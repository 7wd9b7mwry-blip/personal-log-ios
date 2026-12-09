import SwiftUI

/// A session's code review (analysis.code_review, scripts/work_quality.py; phone request #109): a second Claude model
/// reads the session's commits after it ends. High findings queue a follow-up request; medium / low become ideas.
struct CodeReview: Hashable {
    struct Finding: Hashable {
        let severity: String; let kind: String; let title: String; let file: String?
        let evidence: String?; let fix: String?; let commit: String?
    }
    let status: String          // pending | running | done | failed | skipped
    let verdict: String?        // clean | issues
    let summary: String?
    let findings: [Finding]
    let model: String?
    let backend: String?
    let followupID: Int?
    let ideaIDs: [Int]
    let error: String?

    init?(_ x: Any?) {
        guard let j = x as? [String: Any], let s = j["status"] as? String else { return nil }
        status = s
        verdict = j["verdict"] as? String
        summary = j["summary"] as? String
        findings = (j["findings"] as? [[String: Any]] ?? []).map { f in
            Finding(severity: f["severity"] as? String ?? "medium", kind: f["kind"] as? String ?? "",
                    title: f["title"] as? String ?? "", file: f["file"] as? String, evidence: f["evidence"] as? String,
                    fix: f["fix"] as? String, commit: f["commit"] as? String)
        }
        model = j["model"] as? String
        backend = j["backend"] as? String
        followupID = (j["followup_id"] as? NSNumber)?.intValue
        ideaIDs = (j["idea_ids"] as? [NSNumber] ?? []).map(\.intValue)
        error = j["error"] as? String
    }

    var headline: String {
        switch status {
        case "pending", "running": return "Review queued"
        case "skipped": return "Not reviewed: \(summary ?? "nothing to review")"
        case "failed": return "Review failed"
        default:
            if findings.isEmpty { return "Clean" }
            let n = Dictionary(grouping: findings, by: \.severity).mapValues(\.count)
            return ["high", "medium", "low"].compactMap { s in n[s].map { "\($0) \(s)" } }.joined(separator: " · ")
        }
    }
    var icon: String { status == "done" ? (findings.isEmpty ? "checkmark.shield" : "exclamationmark.shield") : "shield" }
    var color: Color {
        if status != "done" { return .secondary }
        return findings.contains { $0.severity == "high" } ? .red : findings.isEmpty ? .green : .orange
    }
}

/// The detail page's "Code review" section.
struct CodeReviewSection: View {
    let review: CodeReview
    var body: some View {
        Section {
            Label(review.headline, systemImage: review.icon).foregroundStyle(review.color)
            if let s = review.summary, !s.isEmpty, review.status == "done" { Text(s).font(.callout) }
            ForEach(review.findings, id: \.self) { f in
                DisclosureGroup {
                    if let e = f.evidence, !e.isEmpty { Text(e).font(.caption).textSelection(.enabled) }
                    if let x = f.fix, !x.isEmpty { Text("Fix: " + x).font(.caption).foregroundStyle(.secondary) }
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(f.title).font(.callout)
                        Text([f.severity, f.kind, f.commit, f.file].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(.caption2).foregroundStyle(f.severity == "high" ? .red : .secondary)
                    }
                }
            }
            if let fid = review.followupID { Label("Follow-up fix request #\(fid) queued", systemImage: "arrow.uturn.right").font(.caption) }
            if !review.ideaIDs.isEmpty {
                Label("Filed in Ideas & issues: " + review.ideaIDs.map { "#\($0)" }.joined(separator: ", "), systemImage: "lightbulb").font(.caption)
            }
            if let e = review.error, review.status != "done" { Text(e).font(.caption2).foregroundStyle(.secondary) }
        } header: { Text("Code review") } footer: {
            Text("A second Claude model (\(review.model ?? "Sonnet / Opus")) read this session's commits after it ended.")
        }
    }
}

/// The three health numbers (analysis.work_health): on Work sessions and in the digest.
struct WorkHealth {
    let ready: Int?
    let readyWeekAgo: Int?
    let polish: Int?
    let fixRate: Double?
    let fixCommits: Int?
    let agentCommits: Int?
    let brake: Bool
    let threshold: Double
    let needsYou: Int?

    init?(_ x: Any?) {
        guard let j = x as? [String: Any] else { return nil }
        func int(_ k: String) -> Int? { (j[k] as? NSNumber)?.intValue }
        ready = int("ready_backlog"); readyWeekAgo = int("ready_backlog_7d_ago"); polish = int("polish_backlog")
        fixRate = (j["fix_rate"] as? NSNumber)?.doubleValue
        fixCommits = int("fix_commits"); agentCommits = int("agent_commits")
        brake = j["brake"] as? Bool ?? false
        threshold = (j["brake_threshold"] as? NSNumber)?.doubleValue ?? 0.2
        needsYou = int("needs_you_unanswered")
    }

    var readyText: String {
        guard let r = ready else { return "–" }
        guard let w = readyWeekAgo else { return "\(r)" }
        return "\(r) (\(r - w >= 0 ? "+" : "")\(r - w) in 7 d)"
    }
    var fixText: String {
        guard let f = fixRate else { return "–" }
        return String(format: "%.0f %%", f * 100) + (fixCommits.map { n in agentCommits.map { " (\(n) of \($0))" } ?? "" } ?? "")
    }
}

struct WorkHealthRows: View {
    let h: WorkHealth
    var body: some View {
        LabeledContent("Ready backlog", value: h.readyText)
        LabeledContent("Fix-of-a-fix, 7 days") {
            Text(h.fixText).foregroundStyle(h.brake ? .red : .secondary)
        }
        LabeledContent("Needs you, unanswered", value: h.needsYou.map(String.init) ?? "–")
        if h.brake {
            Label("Stability brake on: build shifts do reliability only until fixes of fixes drop under \(Int(h.threshold * 100)) %",
                  systemImage: "exclamationmark.octagon").font(.caption).foregroundStyle(.red)
        }
    }
}

/// More > Work sessions > Weekly digest (a push Sunday evening): what shipped by role, retirements, new ideas worth a
/// look (thumbs steer the builder), the health numbers and the week's spend per backend.
struct WorkDigestView: View {
    @EnvironmentObject var store: Store
    @State private var d: [String: Any] = [:]
    @State private var error: String?
    @State private var steer: [Int: Int] = [:]

    private var shipped: [[String: Any]] { d["shipped"] as? [[String: Any]] ?? [] }
    private var sunset: [[String: Any]] { d["sunset"] as? [[String: Any]] ?? [] }
    private var ideas: [[String: Any]] { d["ideas"] as? [[String: Any]] ?? [] }
    private var spend: [[String: Any]] { d["spend"] as? [[String: Any]] ?? [] }
    private var quota: [AIQuota] { (d["quota"] as? [[String: Any]] ?? []).compactMap { AIQuota($0) } }

    var body: some View {
        List {
            if let e = error { Text(e).font(.footnote).foregroundStyle(.red) }
            if let h = WorkHealth(d["health"]) { Section("Health") { WorkHealthRows(h: h) } }
            Section("Shipped this week") {
                if shipped.isEmpty { Text("Nothing shipped").foregroundStyle(.secondary) }
                ForEach(shipped.indices, id: \.self) { i in
                    let s = shipped[i]
                    DisclosureGroup {
                        ForEach((s["items"] as? [[String: Any]] ?? []).indices, id: \.self) { k in
                            let it = (s["items"] as? [[String: Any]] ?? [])[k]
                            HStack(alignment: .firstTextBaseline) {
                                Text(it["title"] as? String ?? "").font(.caption).lineLimit(2)
                                Spacer()
                                Text(reviewMark(it["review"] as? String)).font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                    } label: {
                        LabeledContent((s["role"] as? String ?? "").capitalized,
                                       value: "\(num(s["commits"])) commits · \(num(s["sessions"])) sessions")
                    }
                }
                if let r = d["reviews"] as? [String: Any] {
                    Text("Code reviews: \(num(r["done"])) done, \(num(r["clean"])) clean, \(num(r["high"])) high findings, \(num(r["followups"])) follow-ups")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if !sunset.isEmpty {
                Section {
                    ForEach(sunset.indices, id: \.self) { i in sunsetRow(sunset[i]) }
                } header: { Text("Retired / proposed for retirement") } footer: {
                    Text("Unused for 60+ days. Retiring hides it behind a Labs switch (nothing is deleted); an unanswered one retires 14 days after it was proposed.")
                }
            }
            Section {
                if ideas.isEmpty { Text("No new ideas this week").foregroundStyle(.secondary) }
                ForEach(ideas.indices, id: \.self) { i in ideaRow(ideas[i]) }
            } header: { Text("New ideas worth a look") } footer: {
                Text("👍 puts an idea ahead in the build shifts; 👎 keeps them off it.")
            }
            Section("Spend this week") {
                ForEach(spend.indices, id: \.self) { i in
                    let s = spend[i]
                    LabeledContent(backendName(s["backend"] as? String),
                                   value: String(format: "$%.2f · %d calls", DevRequest.num(s["usd"]) ?? 0, (s["calls"] as? NSNumber)?.intValue ?? 0))
                }
                ForEach(quota) { q in QuotaRow(name: q.title, detail: q.detail, sub: q.asOf, warn: q.full) }
            }
        }
        .navigationTitle("Weekly digest")
        .navigationBarTitleDisplayMode(.inline)
        .trackScreen("Weekly digest")
        .refreshable { await load() }
        .task { await load() }
    }

    private func num(_ x: Any?) -> Int { (x as? NSNumber)?.intValue ?? 0 }
    private func reviewMark(_ v: String?) -> String { v == "clean" ? "reviewed ✓" : v == "issues" ? "review: issues" : "" }
    private func backendName(_ b: String?) -> String {
        ["claude_api": "Claude API", "claude_cli": "Claude Max", "claude_cli_2": "Claude Max #2", "codex": "ChatGPT (Codex)"][b ?? ""] ?? (b ?? "?")
    }

    @ViewBuilder private func sunsetRow(_ s: [String: Any]) -> some View {
        let id = num(s["id"]), status = s["status"] as? String ?? ""
        VStack(alignment: .leading, spacing: 4) {
            Text(s["item"] as? String ?? "").font(.callout)
            if let e = s["evidence"] as? String { Text(e).font(.caption).foregroundStyle(.secondary) }
            if status == "proposed" {
                HStack {
                    Button("Retire") { Task { await decide(id, "retire") } }.buttonStyle(.bordered)
                    Button("Keep") { Task { await decide(id, "keep") } }.buttonStyle(.bordered)
                    Spacer()
                    if let t = DevRequest.date(s["retire_after"]) {
                        Text("auto \(t.formatted(date: .abbreviated, time: .omitted))").font(.caption2).foregroundStyle(.secondary)
                    }
                }
            } else {
                Text(status.capitalized + ((s["note"] as? String).map { ": \($0)" } ?? "")).font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private func ideaRow(_ f: [String: Any]) -> some View {
        let id = num(f["id"])
        let mine = steer[id] ?? (f["steer"] as? NSNumber)?.intValue ?? 0
        VStack(alignment: .leading, spacing: 4) {
            Text(f["title"] as? String ?? "").font(.callout)
            if let dcs = f["decision"] as? String { Text("Helps: " + dcs).font(.caption).foregroundStyle(.secondary) }
            if let p = f["payoff"] as? String { Text("Measured by: " + p).font(.caption).foregroundStyle(.secondary) }
            HStack {
                Text([f["value"] as? String, (f["effort"] as? String).map { "effort \($0)" }, f["source"] as? String]
                    .compactMap { $0 }.joined(separator: " · ")).font(.caption2).foregroundStyle(.secondary)
                Spacer()
                Button { Task { await vote(id, mine == 1 ? 0 : 1) } } label: {
                    Image(systemName: mine == 1 ? "hand.thumbsup.fill" : "hand.thumbsup")
                }.buttonStyle(.borderless)
                Button { Task { await vote(id, mine == -1 ? 0 : -1) } } label: {
                    Image(systemName: mine == -1 ? "hand.thumbsdown.fill" : "hand.thumbsdown")
                }.buttonStyle(.borderless)
            }
        }
    }

    private func load() async {
        do {
            let data = try await API(creds: store.creds).rpc("app_work_digest")
            d = (try JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
            error = nil
        } catch { self.error = error.localizedDescription }
    }

    private func vote(_ id: Int, _ v: Int) async {
        steer[id] = v
        do { _ = try await API(creds: store.creds).rpc("app_idea_steer", json: ["p_id": id, "p_vote": v]) }
        catch { self.error = error.localizedDescription }
    }

    private func decide(_ id: Int, _ decision: String) async {
        do {
            _ = try await API(creds: store.creds).rpc("app_sunset_decide", json: ["p_id": id, "p_decision": decision])
            await load()
        } catch { self.error = error.localizedDescription }
    }
}
