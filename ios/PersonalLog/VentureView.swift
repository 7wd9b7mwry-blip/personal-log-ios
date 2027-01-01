import SwiftUI

/// Searches > Venture ideas (feature request #1689): the venture search's idea lines ranked (current version only),
/// each line's doc, criteria scores with reasons, version history with diffs, fork tree, its mvp / gtm forums,
/// milestones and project; the overall ideas forum; and the outreach approvals, the only way an agent's outward step
/// gets the go-ahead (one at a time). RPCs: app_venture, app_venture_line, app_venture_diff, app_venture_forum,
/// app_venture_post, app_venture_steer, app_venture_accept, app_venture_approvals, app_venture_decide
/// (supabase/migrations/20261222780500_venture_search.sql). Agents write through scripts/venture.py.
enum Ven {
    static let stages = ["mvp", "shortlist", "idea", "paused", "dropped"]
    static let docOrder = ["field", "customer", "problem", "current_practice", "ai_edge", "why_now", "moat", "durability",
                           "commoditization_risk", "mvp", "gtm", "pricing", "risks", "evidence", "open_questions"]

    @MainActor static func call(_ name: String, _ p: [String: Any], _ creds: Credentials) async throws -> Any {
        try await Hunt.call(name, p, creds)
    }
    static func stageLabel(_ s: String) -> String {
        switch s {
        case "mvp": return "MVP"
        case "shortlist": return "Shortlist"
        case "idea": return "Idea"
        case "paused": return "Paused"
        case "dropped": return "Dropped"
        default: return Hunt.cap(s)
        }
    }
    static func stageColor(_ s: String) -> Color {
        switch s {
        case "mvp": return .purple
        case "shortlist": return .blue
        case "paused": return .orange
        case "dropped": return .red
        default: return .secondary
        }
    }
    static func fieldLabel(_ k: String) -> String {
        switch k {
        case "ai_edge": return "AI edge"
        case "current_practice": return "How they work today"
        case "why_now": return "Why now"
        case "commoditization_risk": return "Commoditization risk"
        case "mvp": return "MVP"
        case "gtm": return "Go-to-market"
        case "open_questions": return "Open questions"
        default: return Hunt.cap(k.replacingOccurrences(of: "_", with: " "))
        }
    }
    /// A doc value (text, list or object) as readable text.
    static func text(_ v: Any?) -> String {
        switch v {
        case let s as String: return s
        case let a as [Any]: return a.map { "• " + text($0) }.joined(separator: "\n")
        case let d as [String: Any]:
            return d.keys.sorted().map { "\(fieldLabel($0)): \(text(d[$0]))" }.joined(separator: "\n")
        case let n as NSNumber: return n.stringValue
        default: return ""
        }
    }
    static func urls(_ v: Any?) -> [String] {
        switch v {
        case let a as [Any]: return a.flatMap { urls($0) }
        case let d as [String: Any]: return urls(d["url"])
        case let s as String: return s.hasPrefix("http") ? [s] : []
        default: return []
        }
    }
}

struct VentureStageBadge: View {
    let stage: String
    var body: some View {
        Text(Ven.stageLabel(stage)).font(.caption2.bold())
            .padding(.horizontal, 6).padding(.vertical, 1)
            .background(Ven.stageColor(stage).opacity(0.15), in: Capsule())
            .foregroundStyle(Ven.stageColor(stage))
    }
}

/// The venture search: the AI summary, the approvals and forum entries, the lines ranked with a stage filter.
struct VentureView: View {
    @EnvironmentObject var store: Store
    @State private var data: [String: Any] = [:]
    @State private var stage = "all"
    @State private var error: String?
    @StateObject private var callout = VentureCalloutModel()
    @State private var opened: Int?        // a line opened from the card or a push (personallog://more/ventures/<id>)
    @State private var showNiche = false

    private var lines: [[String: Any]] { data["lines"] as? [[String: Any]] ?? [] }
    private var search: [String: Any] { data["search"] as? [String: Any] ?? [:] }
    private var stages: [String: Any] { data["stages"] as? [String: Any] ?? [:] }

    var body: some View {
        List {
            Section { summaryCard }.listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
            if let error { Text(error).font(.footnote).foregroundStyle(.red) }
            VentureCalloutSection(model: callout, opened: $opened)
            Section {
                NavigationLink { RobloxGamesView() } label: {
                    Label("Roblox games: progress and screenshots", systemImage: "gamecontroller")
                }
                NavigationLink { VentureApprovalsView() } label: {
                    HStack {
                        Label("Outreach approvals", systemImage: "hand.raised")
                        Spacer()
                        // counts for mvp / shortlist lines; drafts on paused / idea lines apart (#1689, 12-19)
                        let n = Hunt.int(data["pending_approvals"]) ?? 0
                        let parked = Hunt.int(data["pending_approvals_parked"]) ?? 0
                        if parked > 0 {
                            Text("+\(parked) parked").font(.caption).foregroundStyle(.secondary)
                        }
                        if n > 0 {
                            Text("\(n) waiting").font(.caption.bold()).foregroundStyle(.white)
                                .padding(.horizontal, 7).padding(.vertical, 2).background(.orange, in: Capsule())
                        }
                    }
                }
                NavigationLink { VentureBlockersView() } label: {
                    HStack {
                        Label("MVP blockers", systemImage: "exclamationmark.octagon")
                        Spacer()
                        let n = Hunt.int(data["blockers_user"]) ?? 0, all = Hunt.int(data["blockers_open"]) ?? 0
                        let parked = Hunt.int(data["blockers_user_parked"]) ?? 0
                        if parked > 0 {   // #2243: parked ones show with none active too, as the approvals row
                            Text("+\(parked) parked").font(.caption).foregroundStyle(.secondary)
                        }
                        if n > 0 {
                            Text("\(n) need you").font(.caption.bold()).foregroundStyle(.white)
                                .padding(.horizontal, 7).padding(.vertical, 2).background(.orange, in: Capsule())
                        } else {
                            Text(all > 0 ? "\(all) open" : "none").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                NavigationLink { VentureForumView(lineId: nil, scope: "ideas", title: "Ideas forum") } label: {
                    HStack {
                        Label("Ideas forum", systemImage: "bubble.left.and.bubble.right")
                        Spacer()
                        Text("\(Hunt.int(data["forum_open"]) ?? 0) open").font(.caption).foregroundStyle(.secondary)
                    }
                }
                if let sid = Hunt.int(search["id"]) {
                    NavigationLink { HuntView(id: sid) } label: {
                        HStack {
                            Label("Criteria and runs", systemImage: "list.bullet.rectangle")
                            Spacer()
                            let p = Hunt.int(data["proposed_criteria"]) ?? 0
                            if p > 0 { Text("\(p) to approve").font(.caption.bold()).foregroundStyle(.orange) }
                        }
                    }
                }
            } footer: {
                Text("Agents never post, email or sign up anywhere: every outward step waits here for your Approve, one at a time.")
            }
            ideasSections
        }
        .navigationTitle(search["name"] as? String ?? "Venture ideas")
        .navigationDestination(item: $opened) { VentureLineView(id: $0) }
        .task { await load() }
        .refreshable { await load() }
        .onChange(of: stage) { Task { await load() } }
        .onAppear { takeLink() }
        .onChange(of: store.openVentureLine) { _, _ in takeLink() }
        .trackScreen("Venture ideas")
    }

    /// The lines: gem / promising first, then the rest by stage and score, niche and parked ones folded away (#2774).
    @ViewBuilder private var ideasSections: some View {
        // #2774: gem / promising lines (the strict gem review) first, niche and parked ones folded away
        let worth = lines.filter { ["gem", "promising"].contains(gemVerdict($0)) }
        if stage == "all", !worth.isEmpty {
            Section {
                ForEach(Array(worth.enumerated()), id: \.offset) { _, l in
                    NavigationLink { VentureLineView(id: Hunt.int(l["id"]) ?? 0) } label: { VentureLineRow(l: l, gem: gem(l)) }
                }
            } header: { Text("Worth a look") } footer: {
                Text("Lines whose working prototype passed the gem review (Opus with web search): real payers and cited demand.")
            }
        }
        Section {
            Picker("Stage", selection: $stage) {
                Text("All stages").tag("all")
                ForEach(Ven.stages, id: \.self) { s in
                    Text("\(Ven.stageLabel(s)) (\(Hunt.int(stages[s]) ?? 0))").tag(s)
                }
            }
            .pickerStyle(.menu)
            if lines.isEmpty {
                Text(stage == "all" ? "No ideas yet: the venture scout shifts file them (13:00 and 01:00)." : "None at this stage.")
                    .foregroundStyle(.secondary)
            }
            let main = stage == "all" ? lines.filter { !isNiche($0) && !["gem", "promising"].contains(gemVerdict($0)) } : lines
            ForEach(Array(main.enumerated()), id: \.offset) { _, l in
                NavigationLink { VentureLineView(id: Hunt.int(l["id"]) ?? 0) } label: { VentureLineRow(l: l, gem: gem(l)) }
            }
            let niche = stage == "all" ? lines.filter { isNiche($0) && !["gem", "promising"].contains(gemVerdict($0)) } : []
            if !niche.isEmpty {
                DisclosureGroup("Niche / parked (\(niche.count))", isExpanded: $showNiche) {
                    ForEach(Array(niche.enumerated()), id: \.offset) { _, l in
                        NavigationLink { VentureLineView(id: Hunt.int(l["id"]) ?? 0) } label: { VentureLineRow(l: l, gem: gem(l)) }
                    }
                }
            }
        } header: { Text("Ideas") } footer: {
            Text("Ranked by the current version's score on the criteria (Opus with web search, sources cited). An adapted version replaces it only when it scores higher or you make it current.")
        }
    }

    private func gem(_ l: [String: Any]) -> [String: Any]? { callout.verdict(Hunt.int(l["id"])) }
    private func gemVerdict(_ l: [String: Any]) -> String? {
        guard let g = gem(l), (g["choice"] as? String) != "pass" else { return nil }
        return g["verdict"] as? String
    }
    /// Folded under "Niche / parked": the gem review said niche, or the line is paused / dropped.
    private func isNiche(_ l: [String: Any]) -> Bool {
        gemVerdict(l) == "niche" || ["paused", "dropped"].contains(l["stage"] as? String ?? "")
    }

    private func takeLink() {
        guard let id = store.openVentureLine else { return }
        store.openVentureLine = nil
        opened = id
    }

    private var summaryCard: some View {
        let scored = lines.filter { Hunt.num($0["total"]) != nil && ($0["excluded"] as? Bool) != true }
        let top = scored.first
        var notes: [String] = []
        for l in scored.prefix(3) {
            if let v = l["verdict"] as? String { notes.append("\(l["title"] as? String ?? ""): \(v)") }
        }
        let n = lines.count
        let ideas = "\(n) idea" + (n == 1 ? "" : "s")
        let pending = Hunt.int(data["pending_approvals"]) ?? 0
        var headline: String? = n > 0 ? ideas + ", none fully scored yet" : nil
        if let t = top {
            let total = Int((Hunt.num(t["total"]) ?? 0).rounded())
            var h = "Top idea: " + (t["title"] as? String ?? "") + " (\(total)) · " + ideas
            if pending > 0 { h += " · \(pending) outreach drafts wait for you" }
            let blk = Hunt.int(data["blockers_user"]) ?? 0
            if blk > 0 { h += " · \(blk) MVP blocker\(blk == 1 ? "" : "s") need you" }
            headline = h
        }
        return AISummaryCard(headline: headline, notes: notes,
                             status: n == 0 ? .working("Waiting for the first venture scout shift") : .ready)
    }

    private func load() async {
        await callout.load(store.creds)
        do {
            data = try await Ven.call("app_venture", stage == "all" ? [:] : ["stage": stage], store.creds) as? [String: Any] ?? [:]
            error = nil
        } catch { self.error = APIError.describe(error) }
    }
}

struct VentureLineRow: View {
    let l: [String: Any]
    var gem: [String: Any]? = nil   // the gem review's verdict (app_venture_callout.verdicts, #2774)
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                HuntChip(v: Hunt.num(l["total"]))
                Text(l["title"] as? String ?? "").font(.headline).lineLimit(2)
            }
            HStack(spacing: 6) {
                VentureStageBadge(stage: l["stage"] as? String ?? "idea")
                if let v = gem?["verdict"] as? String {
                    Text(Ven.verdictLabel(v).0).font(.caption2.bold()).foregroundStyle(Ven.verdictLabel(v).1)
                }
                if (l["excluded"] as? Bool) == true { Text("fails a must-have").font(.caption2.bold()).foregroundStyle(.red) }
                if let st = Hunt.int(l["steer"]), st != 0 {
                    Image(systemName: st > 0 ? "hand.thumbsup.fill" : "hand.thumbsdown.fill").font(.caption2)
                }
                Text("v\(Hunt.int(l["version"]) ?? 1)" + ((Hunt.int(l["parent_line_id"]) != nil) ? " · fork" : ""))
                    .font(.caption).foregroundStyle(.secondary)
                if let f = l["field"] as? String { Text(f).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            }
            if let why = l["priority_reason"] as? String, Hunt.num(l["priority"]) != nil {
                Text("Priority \(Int((Hunt.num(l["priority"]) ?? 0).rounded())): \(why)").font(.caption2).foregroundStyle(.secondary)
            }
            let done = Hunt.int(l["milestones_done"]) ?? 0, all = Hunt.int(l["milestones"]) ?? 0
            let posts = Hunt.int(l["open_posts"]) ?? 0, pend = Hunt.int(l["pending"]) ?? 0
            let blk = Hunt.int(l["blockers"]) ?? 0, blkYou = Hunt.int(l["blockers_user"]) ?? 0
            let parts: [String?] = [all > 0 ? "\(done)/\(all) milestones" : nil, posts > 0 ? "\(posts) open posts" : nil,
                                    pend > 0 ? "\(pend) approvals waiting" : nil,
                                    blkYou > 0 ? "\(blkYou) blocker\(blkYou == 1 ? "" : "s") need you" : blk > 0 ? "\(blk) blocked" : nil]
            if all > 0 || posts > 0 || pend > 0 || blk > 0 {
                Text(parts.compactMap { $0 }.joined(separator: " · "))
                    .font(.caption2).foregroundStyle(pend > 0 || blkYou > 0 ? .orange : .secondary)
            }
        }
    }
}

/// One idea line: the scorer's verdict first, then the doc, scores with reasons, versions, forks, forums, milestones,
/// project, approvals; steer and stage from the toolbar menu.
struct VentureLineView: View {
    @EnvironmentObject var store: Store
    let id: Int
    @State private var d: [String: Any] = [:]
    @State private var error: String?
    @State private var confirmPromote = false

    private var line: [String: Any] { d["line"] as? [String: Any] ?? [:] }
    private var doc: [String: Any] { d["doc"] as? [String: Any] ?? [:] }
    private var score: [String: Any] { d["score"] as? [String: Any] ?? [:] }
    private var scores: [[String: Any]] { d["scores"] as? [[String: Any]] ?? [] }
    private var versions: [[String: Any]] { d["versions"] as? [[String: Any]] ?? [] }
    private var currentId: Int? { Hunt.int(line["current_candidate_id"]) }

    var body: some View {
        List {
            Section { summaryCard }.listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
            if let error { Text(error).font(.footnote).foregroundStyle(.red) }
            Section {
                HStack(spacing: 8) {
                    HuntChip(v: Hunt.num(score["total"]))
                    VentureStageBadge(stage: line["stage"] as? String ?? "idea")
                    if (score["excluded"] as? Bool) == true { Text("fails a must-have").font(.caption.bold()).foregroundStyle(.red) }
                    Spacer()
                    steerButton(1, "hand.thumbsup")
                    steerButton(-1, "hand.thumbsdown")
                }
                if let why = line["stage_why"] as? String { Text(why).font(.caption).foregroundStyle(.secondary) }
                if let why = line["priority_reason"] as? String {
                    Text("Shift priority: " + why).font(.caption).foregroundStyle(.secondary)
                }
                if let p = d["parent"] as? [String: Any], let pid = Hunt.int(p["id"]) {
                    NavigationLink { VentureLineView(id: pid) } label: {
                        Label("Forked from \(p["title"] as? String ?? "")", systemImage: "arrow.triangle.branch").font(.callout)
                    }
                    if let r = line["fork_reason"] as? String { Text(r).font(.caption).foregroundStyle(.secondary) }
                }
            }
            if let g = d["gem"] as? [String: Any] { gemSection(g) }
            VentureMediaSection(items: d["media"] as? [[String: Any]] ?? [], stage: line["stage"] as? String ?? "idea")
            VentureBlockersSection(items: d["blockers"] as? [[String: Any]] ?? []) { await load() }
            Section("The idea") {
                ForEach(Ven.docOrder.filter { doc[$0] != nil }, id: \.self) { k in
                    DisclosureGroup {
                        if k == "evidence" {
                            ForEach(Ven.urls(doc[k]), id: \.self) { u in
                                if let url = URL(string: u) { Link(Hunt.host(u), destination: url).font(.callout) }
                            }
                            let rest = Ven.text(doc[k])
                            if !rest.isEmpty { Text(rest).font(.caption).foregroundStyle(.secondary).textSelection(.enabled) }
                        } else {
                            Text(Ven.text(doc[k])).font(.callout).textSelection(.enabled)
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(Ven.fieldLabel(k)).font(.subheadline.bold())
                            Text(Ven.text(doc[k])).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        }
                    }
                }
            }
            Section("Scores") {
                if scores.isEmpty { Text("Not scored yet").foregroundStyle(.secondary) }
                ForEach(Array(scores.enumerated()), id: \.offset) { _, s in scoreRow(s) }
            }
            Section("Versions") {
                ForEach(Array(versions.enumerated()), id: \.offset) { _, v in versionRow(v) }
            }
            let forks = d["forks"] as? [[String: Any]] ?? []
            if !forks.isEmpty {
                Section("Forks") {
                    ForEach(Array(forks.enumerated()), id: \.offset) { _, f in
                        NavigationLink { VentureLineView(id: Hunt.int(f["id"]) ?? 0) } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack { HuntChip(v: Hunt.num(f["total"])); Text(f["title"] as? String ?? "") }
                                if let r = f["fork_reason"] as? String { Text(r).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
                            }
                        }
                    }
                }
            }
            Section("Forums") {
                forumLink("mvp", "MVP: ideas and bugs", "hammer")
                forumLink("gtm", "Go-to-market", "megaphone")
                forumLink("ideas", "About this idea", "bubble.left")
            }
            milestonesSection
            if let p = d["project"] as? [String: Any] {
                Section("Prototype") {
                    LabeledContent("Status", value: Hunt.cap(p["status"] as? String ?? ""))
                    if let s = p["stack"] as? String { LabeledContent("Stack", value: s) }
                    if let c = p["last_commit"] as? String { LabeledContent("Last commit", value: c) }
                    if let h = p["how_to_run"] as? String { Text(h).font(.caption).textSelection(.enabled) }
                    if let path = p["path"] as? String { Text(path).font(.caption2.monospaced()).foregroundStyle(.secondary) }
                }
            }
            let approvals = d["approvals"] as? [[String: Any]] ?? []
            if !approvals.isEmpty {
                Section("Outreach approvals") {
                    ForEach(Array(approvals.enumerated()), id: \.offset) { _, a in
                        VentureApprovalRow(a: a) { await load() }
                    }
                }
            }
        }
        .navigationTitle(line["title"] as? String ?? "Idea")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    if (line["stage"] as? String) != "mvp" {
                        Button { confirmPromote = true } label: { Label("Promote to MVP", systemImage: "hammer") }
                    }
                    ForEach(["shortlist", "idea", "paused", "dropped"].filter { $0 != line["stage"] as? String }, id: \.self) { s in
                        Button(Ven.stageLabel(s)) { Task { await steer(["stage": s]) } }
                    }
                } label: { Image(systemName: "ellipsis.circle") }
            }
        }
        .confirmationDialog("Promote to MVP?", isPresented: $confirmPromote, titleVisibility: .visible) {
            Button("Promote") { Task { await steer(["stage": "mvp"]) } }
        } message: {
            Text("MVP shifts then build a prototype for it in its own local repo. Nothing gets published or sent: outward steps still wait for your approval.")
        }
        .task { await load() }
        .refreshable { await load() }
        .trackScreen("Venture idea:\(id)")   // which lines get read (#2519); sunset_scan folds ":<id>" back into "Venture idea"
    }

    private var summaryCard: some View {
        let weak = scores.filter { Hunt.num($0["score"]) != nil }.sorted { (Hunt.num($0["score"]) ?? 0) < (Hunt.num($1["score"]) ?? 0) }
        var notes: [String] = []
        if let w = weak.first {
            notes.append("Weakest: \(w["label"] as? String ?? "") at \(Int((Hunt.num(w["score"]) ?? 0).rounded())). \(w["reason"] as? String ?? "")")
        }
        if let s = weak.last, weak.count > 1 {
            notes.append("Strongest: \(s["label"] as? String ?? "") at \(Int((Hunt.num(s["score"]) ?? 0).rounded())).")
        }
        let headline = (d["verdict"] as? String) ?? (scores.isEmpty ? nil : "Scored \(Int((Hunt.num(score["total"]) ?? 0).rounded())) on the criteria")
        return AISummaryCard(headline: headline, notes: notes,
                             status: headline == nil ? .working("Being scored (Opus with web search)") : .ready)
    }

    /// The strict gem review of a working prototype (#2774): verdict, reason, then the answers with their sources.
    private func gemSection(_ g: [String: Any]) -> some View {
        let (label, color) = Ven.verdictLabel(g["verdict"] as? String ?? "niche")
        let parts = [("payers", "First 90 days: who pays, how they're reached"), ("demand", "Evidence of demand"),
                     ("audience", "Audience size"), ("user_todo", "Your part")]
        let src = Ven.urls(g["sources"])
        return Section {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(label).font(.subheadline.bold()).foregroundStyle(color)
                Text(g["reason"] as? String ?? "").font(.callout)
            }
            ForEach(parts.indices, id: \.self) { i in
                let part = parts[i]
                if let v = g[part.0] as? String {
                    DisclosureGroup {
                        Text(v).font(.callout).textSelection(.enabled)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(part.1).font(.subheadline.bold())
                            Text(v).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        }
                    }
                }
            }
            if !src.isEmpty {
                DisclosureGroup("Sources (\(src.count))") {
                    ForEach(src, id: \.self) { u in
                        if let url = URL(string: u) { Link(Hunt.host(u), destination: url).font(.caption) }
                    }
                }
            }
            if (g["choice"] as? String) == "pass" {
                Text("You passed on it: no more alerts.").font(.caption).foregroundStyle(.secondary)
            }
        } header: { Text("Gem review") } footer: {
            Text("Opus with web search, once the prototype works; again when it changes, at most weekly. Most lines land niche.")
        }
    }

    private func steerButton(_ v: Int, _ icon: String) -> some View {
        let on = Hunt.int(line["steer"]) == v
        return Button {
            Task { await steer(["steer": on ? 0 : v]) }
        } label: { Image(systemName: icon + (on ? ".fill" : "")) }
        .buttonStyle(.borderless)
    }

    private func scoreRow(_ s: [String: Any]) -> some View {
        DisclosureGroup {
            if let r = s["reason"] as? String { Text(r).font(.callout).textSelection(.enabled) }
            ForEach(Ven.urls(s["sources"]), id: \.self) { u in
                if let url = URL(string: u) { Link(Hunt.host(u), destination: url).font(.caption) }
            }
            if let runs = s["run_scores"] as? [Any], runs.count > 1 {
                Text("\(runs.count) reviews: " + runs.compactMap { Hunt.num($0).map { "\(Int($0.rounded()))" } }.joined(separator: ", "))
                    .font(.caption2).foregroundStyle(.secondary)
            }
            if (s["unsourced"] as? Bool) == true { Text("No source cited: counts half").font(.caption2).foregroundStyle(.orange) }
        } label: {
            HStack {
                HuntChip(v: Hunt.num(s["score"]))
                VStack(alignment: .leading, spacing: 1) {
                    Text(s["label"] as? String ?? "").font(.subheadline)
                    Text("weight \(Hunt.num(s["weight"]).map { String(format: "%g", $0) } ?? "1")"
                         + ((s["hard"] as? Bool) == true ? " · must-have (\(Int(Hunt.num(s["hard_max"]) ?? 0)) or under excludes)" : ""))
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func versionRow(_ v: [String: Any]) -> some View {
        let cid = Hunt.int(v["candidate_id"]) ?? 0
        let current = (v["current"] as? Bool) == true
        let accepted = v["accepted"] as? Bool
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text("v\(Hunt.int(v["version"]) ?? 0)").font(.subheadline.bold())
                Text(v["relation"] as? String ?? "").font(.caption).foregroundStyle(.secondary)
                HuntChip(v: Hunt.num(v["total"]))
                Spacer()
                if current { Text("current").font(.caption.bold()).foregroundStyle(.green) }
                else if accepted == nil { Text("being scored").font(.caption).foregroundStyle(.secondary) }
                else if accepted == false { Text("kept out").font(.caption).foregroundStyle(.orange) }
            }
            if let n = v["change_note"] as? String, !n.isEmpty { Text(n).font(.caption) }
            if let r = v["dropped_reason"] as? String { Text(r).font(.caption2).foregroundStyle(.secondary) }
            if !current, let cur = currentId {
                HStack {
                    NavigationLink { VentureDiffView(a: cur, b: cid, title: "Current vs v\(Hunt.int(v["version"]) ?? 0)") } label: {
                        Text("Compare with current").font(.caption)
                    }
                }
                Button("Make this version current") { Task { await accept(cid) } }.font(.caption).buttonStyle(.borderless)
            }
        }
    }

    private func forumLink(_ scope: String, _ label: String, _ icon: String) -> some View {
        let posts = d[scope == "ideas" ? "idea_posts" : "\(scope)_posts"] as? [[String: Any]] ?? []
        let open = posts.filter { ["open", "doing"].contains($0["status"] as? String ?? "") }.count
        return NavigationLink { VentureForumView(lineId: id, scope: scope, title: label) } label: {
            HStack {
                Label(label, systemImage: icon)
                Spacer()
                Text(posts.isEmpty ? "empty" : "\(open) open of \(posts.count)").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private var milestonesSection: some View {
        let ms = ((line["progress"] as? [String: Any])?["milestones"] as? [String: Any]) ?? [:]
        if !ms.isEmpty {
            Section("Milestones") {
                ForEach(ms.keys.sorted(), id: \.self) { k in
                    let m = ms[k] as? [String: Any] ?? [:]
                    VStack(alignment: .leading, spacing: 2) {
                        Label(Hunt.cap(k.replacingOccurrences(of: "_", with: " ")),
                              systemImage: (m["done"] as? Bool) == true ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle((m["done"] as? Bool) == true ? .green : .primary)
                        if let e = m["evidence"] as? String, !e.isEmpty { Text(e).font(.caption).foregroundStyle(.secondary) }
                        if let at = Hunt.ago(m["at"]) { Text(at).font(.caption2).foregroundStyle(.secondary) }
                    }
                }
            }
        }
    }

    private func load() async {
        do {
            d = try await Ven.call("app_venture_line", ["id": id], store.creds) as? [String: Any] ?? [:]
            error = nil
        } catch { self.error = APIError.describe(error) }
    }

    private func steer(_ p: [String: Any]) async {
        do {
            _ = try await Ven.call("app_venture_steer", p.merging(["id": id]) { a, _ in a }, store.creds)
            await load()
        } catch { self.error = APIError.describe(error) }
    }

    private func accept(_ cid: Int) async {
        do {
            _ = try await Ven.call("app_venture_accept", ["candidate_id": cid], store.creds)
            await load()
        } catch { self.error = APIError.describe(error) }
    }
}

/// Two versions' docs side by side, the changed fields first.
struct VentureDiffView: View {
    @EnvironmentObject var store: Store
    let a: Int
    let b: Int
    let title: String
    @State private var rows: [[String: Any]] = []
    @State private var error: String?
    @State private var showSame = false

    var body: some View {
        List {
            if let error { Text(error).font(.footnote).foregroundStyle(.red) }
            let changed = rows.filter { ($0["changed"] as? Bool) == true }
            Section("Changed (\(changed.count))") {
                if changed.isEmpty { Text("No field differs").foregroundStyle(.secondary) }
                ForEach(Array(changed.enumerated()), id: \.offset) { _, r in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(Ven.fieldLabel(r["field"] as? String ?? "")).font(.subheadline.bold())
                        Text(Ven.text(r["a"])).font(.caption).foregroundStyle(.red).textSelection(.enabled)
                        Text(Ven.text(r["b"])).font(.caption).foregroundStyle(.green).textSelection(.enabled)
                    }
                }
            }
            let same = rows.filter { ($0["changed"] as? Bool) != true }
            if !same.isEmpty {
                Section {
                    DisclosureGroup("Unchanged (\(same.count))", isExpanded: $showSame) {
                        ForEach(Array(same.enumerated()), id: \.offset) { _, r in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(Ven.fieldLabel(r["field"] as? String ?? "")).font(.subheadline.bold())
                                Text(Ven.text(r["a"])).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            do {
                rows = try await Ven.call("app_venture_diff", ["a": a, "b": b], store.creds) as? [[String: Any]] ?? []
            } catch { self.error = APIError.describe(error) }
        }
    }
}

/// A forum: the overall ideas forum (lineId nil) or one line's mvp / gtm / ideas forum.
struct VentureForumView: View {
    @EnvironmentObject var store: Store
    let lineId: Int?
    let scope: String
    let title: String
    @State private var posts: [[String: Any]] = []
    @State private var error: String?
    @State private var writing = false

    var body: some View {
        List {
            if let error { Text(error).font(.footnote).foregroundStyle(.red) }
            if posts.isEmpty { Text("No posts yet.").foregroundStyle(.secondary) }
            // closed posts stay, discussion and all (the user, 12-19: picked ideas "should remain / just be marked
            // closed. There could be helpful discussion or other ideas within the posts"): their own section
            let isOpen: ([String: Any]) -> Bool = { ["open", "doing"].contains($0["status"] as? String ?? "") }
            let open = posts.filter(isOpen), closed = posts.filter { !isOpen($0) }
            if !open.isEmpty {
                Section("Open (\(open.count))") {
                    ForEach(Array(open.enumerated()), id: \.offset) { _, p in
                        NavigationLink { VenturePostView(post: p) { await load() } } label: { postRow(p) }
                    }
                }
            }
            if !closed.isEmpty {
                Section("Closed (\(closed.count)): picked, done or declined") {
                    ForEach(Array(closed.enumerated()), id: \.offset) { _, p in
                        NavigationLink { VenturePostView(post: p) { await load() } } label: { postRow(p) }
                    }
                }
            }
        }
        .navigationTitle(title)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { writing = true } label: { Image(systemName: "plus") }
            }
        }
        .sheet(isPresented: $writing) {
            VenturePostSheet(lineId: lineId, scope: scope) { await load() }
        }
        .task { await load() }
        .refreshable { await load() }
    }

    private func postRow(_ p: [String: Any]) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(Hunt.cap(p["kind"] as? String ?? "")).font(.caption2.bold()).foregroundStyle(.secondary)
                let st = p["status"] as? String ?? ""
                Text(st == "done" && (p["kind"] as? String) == "idea" ? "picked" : st).font(.caption2)
                    .foregroundStyle(["open", "doing"].contains(p["status"] as? String ?? "") ? .blue : .secondary)
                Spacer()
                Text((p["author"] as? String) == "user" ? "you" : (p["shift_label"] as? String ?? "agent"))
                    .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
            Text(p["title"] as? String ?? "").font(.subheadline.bold())
            Text(p["body"] as? String ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(2)
            let n = (p["replies"] as? [Any])?.count ?? 0
            if n > 0 { Text("\(n) repl\(n == 1 ? "y" : "ies")").font(.caption2).foregroundStyle(.secondary) }
        }
    }

    private func load() async {
        var p: [String: Any] = ["scope": scope]
        if let lineId { p["line_id"] = lineId }
        do {
            posts = try await Ven.call("app_venture_forum", p, store.creds) as? [[String: Any]] ?? []
            error = nil
        } catch { self.error = APIError.describe(error) }
    }
}

/// One post with its replies; reply and set its status.
struct VenturePostView: View {
    @EnvironmentObject var store: Store
    @State var post: [String: Any]
    let changed: () async -> Void
    @State private var reply = ""
    @State private var error: String?
    @State private var sending = false

    var body: some View {
        List {
            Section {
                Text(post["title"] as? String ?? "").font(.headline)
                Text(post["body"] as? String ?? "").font(.callout).textSelection(.enabled)
                Picker("Status", selection: Binding(get: { post["status"] as? String ?? "open" },
                                                    set: { s in Task { await setStatus(s) } })) {
                    ForEach(["open", "doing", "done", "declined"], id: \.self) { Text(Hunt.cap($0)).tag($0) }
                }
                .pickerStyle(.menu)
            }
            Section("Replies") {
                ForEach(Array((post["replies"] as? [[String: Any]] ?? []).enumerated()), id: \.offset) { _, r in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text((r["author"] as? String) == "user" ? "you" : (r["shift_label"] as? String ?? "agent"))
                                .font(.caption2.bold()).foregroundStyle(.secondary)
                            if let s = r["stance"] as? String { Text(s).font(.caption2).foregroundStyle(.secondary) }
                        }
                        Text(r["body"] as? String ?? "").font(.callout).textSelection(.enabled)
                    }
                }
                TextField("Reply", text: $reply, axis: .vertical).lineLimit(2...6)
                Button(sending ? "Sending…" : "Send") { Task { await send() } }
                    .disabled(reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || sending)
            }
            if let error { Text(error).font(.footnote).foregroundStyle(.red) }
        }
        .navigationTitle(Hunt.cap(post["kind"] as? String ?? "Post"))
        .navigationBarTitleDisplayMode(.inline)
    }

    private func setStatus(_ s: String) async {
        post["status"] = s
        do {
            _ = try await Ven.call("app_venture_post", ["id": Hunt.int(post["id"]) ?? 0, "status": s], store.creds)
            await changed()
        } catch { self.error = APIError.describe(error) }
    }

    private func send() async {
        sending = true
        defer { sending = false }
        let body = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            _ = try await Ven.call("app_venture_post", ["parent_id": Hunt.int(post["id"]) ?? 0, "body": body], store.creds)
            var rs = post["replies"] as? [[String: Any]] ?? []
            rs.append(["author": "user", "body": body])
            post["replies"] = rs
            reply = ""
            await changed()
        } catch { self.error = APIError.describe(error) }
    }
}

/// A new post (a form: a sheet is right for writing).
struct VenturePostSheet: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    let lineId: Int?
    let scope: String
    let done: () async -> Void
    @State private var kind = "idea"
    @State private var title = ""
    @State private var body_ = ""
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Picker("Kind", selection: $kind) {
                    ForEach(["idea", "bug", "question", "discussion", "decision", "note"], id: \.self) { Text(Hunt.cap($0)).tag($0) }
                }
                TextField("Title", text: $title)
                TextField("What you think", text: $body_, axis: .vertical).lineLimit(4...12)
                if let error { Text(error).font(.footnote).foregroundStyle(.red) }
            }
            .navigationTitle("New post")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Post") { Task { await post() } }
                        .disabled(title.trimmingCharacters(in: .whitespaces).isEmpty || body_.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }

    private func post() async {
        var p: [String: Any] = ["scope": scope, "kind": kind, "title": title, "body": body_]
        if let lineId { p["line_id"] = lineId }
        do {
            _ = try await Ven.call("app_venture_post", p, store.creds)
            await done()
            dismiss()
        } catch { self.error = APIError.describe(error) }
    }
}

/// The outreach gate: agents' drafts for anything outward (a post, an email, a sign-up, a domain, a deploy), each
/// approved or rejected here, one at a time.
struct VentureApprovalsView: View {
    @EnvironmentObject var store: Store
    @State private var status = "pending"
    @State private var items: [[String: Any]] = []
    @State private var showParked = false
    @State private var error: String?

    private func isLive(_ a: [String: Any]) -> Bool {
        guard let st = a["line_stage"] as? String else { return true }
        return st == "mvp" || st == "shortlist"
    }

    var body: some View {
        List {
            Picker("Show", selection: $status) {
                Text("Waiting").tag("pending")
                Text("All").tag("all")
            }
            .pickerStyle(.segmented)
            if let error { Text(error).font(.footnote).foregroundStyle(.red) }
            if status == "pending" {
                let live = items.filter(isLive)
                let parked = items.filter { !isLive($0) }
                if live.isEmpty {
                    Text(parked.isEmpty ? "Nothing waiting for you." : "Nothing waiting for live ideas.")
                        .foregroundStyle(.secondary)
                }
                ForEach(Array(live.enumerated()), id: \.offset) { _, a in
                    Section { VentureApprovalRow(a: a, showLine: true) { await load() } }
                }
                if !parked.isEmpty {
                    Section {
                        DisclosureGroup("Paused / parked ideas (\(parked.count))", isExpanded: $showParked) {
                            ForEach(Array(parked.enumerated()), id: \.offset) { _, a in
                                VentureApprovalRow(a: a, showLine: true) { await load() }
                                    .padding(.vertical, 4)
                            }
                        }
                    }
                }
            } else {
                if items.isEmpty { Text("No outreach drafts yet.").foregroundStyle(.secondary) }
                ForEach(Array(items.enumerated()), id: \.offset) { _, a in
                    Section { VentureApprovalRow(a: a, showLine: true) { await load() } }
                }
            }
        }
        .navigationTitle("Outreach approvals")
        .task { await load() }
        .refreshable { await load() }
        .onChange(of: status) { Task { await load() } }
        .trackScreen("Venture approvals")
    }

    private func load() async {
        do {
            items = try await Ven.call("app_venture_approvals", ["status": status], store.creds) as? [[String: Any]] ?? []
            error = nil
        } catch { self.error = APIError.describe(error) }
    }
}

/// One approval: what would happen, where, why and the cost; Approve (confirmed) / Reject with a note while pending.
struct VentureApprovalRow: View {
    @EnvironmentObject var store: Store
    let a: [String: Any]
    var showLine = false
    let changed: () async -> Void
    @State private var confirm = false
    @State private var rejecting = false
    @State private var note = ""
    @State private var error: String?
    @State private var busy = false

    var body: some View {
        let status = a["status"] as? String ?? "pending"
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(Hunt.cap(a["action"] as? String ?? "")).font(.subheadline.bold())
                Text("→ " + (a["target"] as? String ?? "")).font(.subheadline).lineLimit(2)
                Spacer()
                Text(status).font(.caption.bold())
                    .foregroundStyle(status == "pending" ? .orange : status == "approved" ? .green : status == "done" ? .blue : status == "withdrawn" ? Color.secondary : .red)
            }
            if showLine, let t = a["line_title"] as? String {
                HStack(spacing: 6) {
                    if let st = a["line_stage"] as? String {
                        Text(Ven.stageLabel(st)).font(.caption2.bold()).foregroundStyle(Ven.stageColor(st))
                    }
                    if let id = Hunt.int(a["line_id"]) {
                        NavigationLink { VentureLineView(id: id) } label: {
                            Text(t).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    } else {
                        Text(t).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }
            Text(a["draft"] as? String ?? "").font(.callout).textSelection(.enabled)
                .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            if status == "pending", a["step_kind"] as? String == "setup" {
                Text("Setup step: the line's outreach waits on this").font(.caption.bold()).foregroundStyle(.orange)
            }
            if let w = a["why"] as? String { Text("Why: " + w).font(.caption).foregroundStyle(.secondary) }
            if let c = Hunt.num(a["cost_usd"]), c > 0 { Text("Cost: " + (Hunt.money(c) ?? "")).font(.caption.bold()) }
            if let n = a["decided_note"] as? String { Text("Your note: " + n).font(.caption) }
            if let n = a["done_note"] as? String { Text("Done: " + n).font(.caption).foregroundStyle(.blue) }
            if let error { Text(error).font(.footnote).foregroundStyle(.red) }
            if status == "pending" {
                HStack {
                    Button { confirm = true } label: { Label("Approve", systemImage: "checkmark") }
                        .buttonStyle(.borderedProminent).tint(.green).disabled(busy)
                    Button { rejecting = true } label: { Label("Reject", systemImage: "xmark") }
                        .buttonStyle(.bordered).tint(.red).disabled(busy)
                }
            }
        }
        .confirmationDialog("Approve this one item?", isPresented: $confirm, titleVisibility: .visible) {
            Button("Approve") { Task { await decide("approved") } }
        } message: {
            Text("An agent may then do exactly what the draft says, once, and record what happened. Nothing else is approved.")
        }
        .alert("Reject", isPresented: $rejecting) {
            TextField("Why (optional)", text: $note)
            Button("Reject", role: .destructive) { Task { await decide("rejected") } }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func decide(_ s: String) async {
        busy = true
        defer { busy = false }
        do {
            _ = try await Ven.call("app_venture_decide", ["id": Hunt.int(a["id"]) ?? 0, "status": s, "note": note,
                                                         "seen": (a["seen"] as? String) ?? ""], store.creds)
            await changed()
        } catch { self.error = APIError.describe(error) }
    }
}
