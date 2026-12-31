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
            ForEach(review.findings.filter { !$0.title.isEmpty }, id: \.self) { f in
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
    @State private var serviceDecision: [String: String] = [:]
    @State private var busyService: String?
    @State private var payoff: [String: Any] = [:]
    @State private var payoffError: String?

    private var shipped: [[String: Any]] { d["shipped"] as? [[String: Any]] ?? [] }
    private var sunset: [[String: Any]] { d["sunset"] as? [[String: Any]] ?? [] }
    private var ideas: [[String: Any]] { d["ideas"] as? [[String: Any]] ?? [] }
    private var spend: [[String: Any]] { d["spend"] as? [[String: Any]] ?? [] }
    private var quota: [AIQuota] { (d["quota"] as? [[String: Any]] ?? []).compactMap { AIQuota($0) } }
    private var paidSummary: [String: Any]? { d["paid_services"] as? [String: Any] }
    private var paidServices: [[String: Any]] { paidSummary?["services"] as? [[String: Any]] ?? [] }
    private var purchases: [[String: Any]] { payoff["purchases"] as? [[String: Any]] ?? [] }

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
            if !paidServices.isEmpty {
                paidServicesSection
            }
            if !purchases.isEmpty || payoffError != nil {
                purchasePayoffSection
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
        } catch { self.error = APIError.describe(error) }
        // #1819: a failed refresh says so in the section (older rows stay, marked) instead of hiding it
        do {
            let raw = try await API(creds: store.creds).rpc("app_purchase_payoff")
            payoff = (try JSONSerialization.jsonObject(with: raw) as? [String: Any]) ?? [:]
            payoffError = nil
        } catch { payoffError = APIError.describe(error) }
    }

    private func vote(_ id: Int, _ v: Int) async {
        steer[id] = v
        do { _ = try await API(creds: store.creds).rpc("app_idea_steer", json: ["p_id": id, "p_vote": v]) }
        catch { self.error = APIError.describe(error) }
    }

    private func decide(_ id: Int, _ decision: String) async {
        do {
            _ = try await API(creds: store.creds).rpc("app_sunset_decide", json: ["p_id": id, "p_decision": decision])
            await load()
        } catch { self.error = APIError.describe(error) }
    }

    @ViewBuilder private var paidServicesSection: some View {
        let total = DevRequest.num(paidSummary?["monthly_est_total"]) ?? 0
        let reviewN = num(paidSummary?["review_count"])
        let flagged = paidServices.filter { ($0["flag"] as? String ?? "") != "active_ok" }
        let okList = paidServices.filter { ($0["flag"] as? String ?? "") == "active_ok" }
        Section {
            LabeledContent("Tracked subscriptions") {
                Text(reviewN > 0
                     ? String(format: "$%.2f/mo · %d to review", total, reviewN)
                     : String(format: "$%.2f/mo · all active", total))
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(reviewN > 0 ? .orange : .secondary)
            }
            ForEach(flagged.indices, id: \.self) { i in paidServiceRow(flagged[i]) }
            if !okList.isEmpty {
                DisclosureGroup("Other tracked services (\(okList.count))") {
                    ForEach(okList.indices, id: \.self) { i in paidServiceRow(okList[i]) }
                }
            }
        } header: {
            Text("Paid services vs use")
        } footer: {
            Text("Charges over the last \(num(paidSummary?["window_days"]) == 0 ? 180 : num(paidSummary?["window_days"])) days matched to your own usage telemetry. Keep snoozes a service for 90 days; Cancel flags it for cancellation.")
        }
    }

    @ViewBuilder private func paidServiceRow(_ s: [String: Any]) -> some View {
        let key = s["key"] as? String ?? ""
        let label = s["label"] as? String ?? key
        let flag = s["flag"] as? String ?? "active_ok"
        let monthly = DevRequest.num(s["monthly_est"]) ?? 0
        let uses30 = num(s["uses_30d"])
        let uses90 = num(s["uses_90d"])
        let unit = s["unit"] as? String ?? "uses"
        let cpu = DevRequest.num(s["cost_per_use"])
        let reason = s["reason"] as? String
        let decision = serviceDecision[key] ?? (s["decision"] as? String)
        let keepUntil = s["keep_until"] as? String
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(label).font(.callout.weight(.medium))
                paidFlagPill(flag)
                Spacer(minLength: 4)
                Text(monthly > 0 ? String(format: "$%.2f/mo", monthly) : "no charge")
                    .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            }
            if let reason, !reason.isEmpty {
                Text(reason).font(.caption).foregroundStyle(.secondary)
            } else {
                Text(paidUsageSummary(uses30: uses30, uses90: uses90, unit: unit, cpu: cpu))
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack(spacing: 8) {
                if let decision, !decision.isEmpty {
                    let statusText: String = decision == "keep"
                        ? (keepUntil.map { "Kept until \($0)" } ?? "Kept (90d)")
                        : "Marked to cancel"
                    Text(statusText).font(.caption2)
                        .foregroundStyle(decision == "cancel" ? .red : .green)
                    Spacer()
                }
                if !key.isEmpty {
                    Button(decision == "keep" ? "Kept" : "Keep") {
                        Task { await decidePaidService(key, "keep") }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .tint(decision == "keep" ? .green : nil)
                    .disabled(busyService == key)
                    Button(decision == "cancel" ? "Cancel ✓" : "Cancel") {
                        Task { await decidePaidService(key, "cancel") }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .tint(.red)
                    .disabled(busyService == key)
                }
            }
        }
        .padding(.vertical, 2)
    }

    private func paidUsageSummary(uses30: Int, uses90: Int, unit: String, cpu: Double?) -> String {
        var bits = ["\(uses30) \(unit) (30d)", "\(uses90) (90d)"]
        if let cpu {
            let singular = unit.hasSuffix("s") ? String(unit.dropLast()) : unit
            bits.append(String(format: "$%.2f/%@", cpu, singular))
        }
        return bits.joined(separator: " · ")
    }

    @ViewBuilder private func paidFlagPill(_ flag: String) -> some View {
        switch flag {
        case "review_cancel": Pill(text: "review", kind: .warn)
        case "usage_without_charge": Pill(text: "check billing", kind: .warn)
        case "unmapped": Pill(text: "unmapped", kind: .info)
        default: Pill(text: "active", kind: .good)
        }
    }

    private func decidePaidService(_ key: String, _ decision: String) async {
        serviceDecision[key] = decision
        busyService = key
        defer { busyService = nil }
        do {
            _ = try await API(creds: store.creds).rpc("app_paid_service_decide",
                                                      json: ["p_key": key, "p_decision": decision])
            await load()
        } catch {
            serviceDecision.removeValue(forKey: key)
            self.error = APIError.describe(error)
        }
    }

    @ViewBuilder private var purchasePayoffSection: some View {
        Section {
            ForEach(purchases.indices, id: \.self) { i in purchasePayoffRow(purchases[i]) }
        } header: {
            Text("Major purchases vs outcomes")
        } footer: {
            if let payoffError {
                Text((purchases.isEmpty ? "Couldn't load: " : "Couldn't refresh, showing the last load: ") + payoffError)
                    .foregroundStyle(.orange)
            } else {
                Text("Common-slope interrupted time series with 7-day block permutation and Holm correction on independent sensor outcomes (sick and away days excluded).")
            }
        }
    }

    @ViewBuilder private func purchasePayoffRow(_ p: [String: Any]) -> some View {
        let label = p["label"] as? String ?? (p["key"] as? String ?? "")
        let start = p["start_day"] as? String ?? ""
        let note = p["confound_note"] as? String
        let res = p["result"] as? [String: Any] ?? [:]
        let overall = res["overall"] as? String ?? "unclear"
        let spend = DevRequest.num(res["net_spend"]) ?? 0
        let metrics = res["metrics"] as? [String: [String: Any]] ?? [:]
        let keys = metrics.keys.sorted()
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(label).font(.callout.weight(.medium))
                payoffPill(overall)
                Spacer(minLength: 4)
                Text(String(format: "$%.0f", spend)).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            }
            if !start.isEmpty {
                Text("Started \(start)").font(.caption2).foregroundStyle(.secondary)
            }
            ForEach(keys, id: \.self) { k in
                if let m = metrics[k] {
                    purchaseMetricLine(m)
                }
            }
            if let note, !note.isEmpty {
                Text(note).font(.caption2).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }

    private func purchaseMetricDetail(_ m: [String: Any]) -> String {
        let b = DevRequest.num(m["mean_before"]), a = DevRequest.num(m["mean_after"])
        let dVal = DevRequest.num(m["delta"]), sd = DevRequest.num(m["delta_sd"])
        let nAfter = num(m["n_after"])
        let status = m["status"] as? String ?? ""
        let its = DevRequest.num(m["its_level_shift"]), ph = DevRequest.num(m["p_holm"])
        let unit = (m["unit"] as? String).flatMap { $0 == "score" ? nil : $0 }
        let suffix = unit.map { " \($0)" } ?? ""
        var summary = ""
        if let b, let a, let dVal {
            summary = String(format: "%.1f → %.1f (%+.1f", b, a, dVal) + suffix + ")"
        }
        var extra: [String] = []
        if status == "evaluated", let its, let ph {
            extra.append(String(format: "ITS %+.1f, p_holm %.2f", its, ph))
        } else if let sd {
            extra.append(String(format: "%+.2f SD", sd))
        }
        if nAfter > 0 { extra.append("n=\(nAfter)") }
        return summary + (extra.isEmpty ? "" : " · " + extra.joined(separator: ", "))
    }

    @ViewBuilder private func purchaseMetricLine(_ m: [String: Any]) -> some View {
        let name = m["name"] as? String ?? ""
        HStack(alignment: .firstTextBaseline) {
            Text(name).font(.caption).foregroundStyle(.secondary)
            Spacer(minLength: 6)
            Text(purchaseMetricDetail(m))
                .font(.caption.monospacedDigit()).foregroundStyle(.primary)
                .multilineTextAlignment(.trailing)
        }
    }

    @ViewBuilder private func payoffPill(_ overall: String) -> some View {
        switch overall {
        case "helped": Pill(text: "helped", kind: .good)
        case "hurt": Pill(text: "hurt", kind: .warn)
        case "too_early": Pill(text: "too early", kind: .info)
        default: Pill(text: "unclear", kind: .info)
        }
    }
}
