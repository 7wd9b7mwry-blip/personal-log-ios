import SwiftUI

/// What a thing does for me, where it appears (analysis.entity_effect, analysis/entity_effects.py): a small badge on
/// chores, foods and media rows (the way its effect on my goal outcomes leans, with how sure: strong / moderate /
/// weak), a sheet with what it helps and hurts (public.app_entity_effect), and the Recommendations page's Habits and
/// Food sections (public.app_recs_section) with one AI summary each (app-insight page "recs:<section>").
struct EffectInfo: Hashable {
    let leans: String          // helps | hurts | neutral | none
    let confidence: String?    // strong | moderate | weak
    let score: Double?
    let timing: String?        // chores: earlier | later | neutral
    let timingConfidence: String?
    let action: String?        // chores: the best option (do it / skip it / more often / less often / earlier / later)
    let actionBenefit: Double?
    let actionConfidence: String?
    /// (#3130) whether a list row may draw the arrow: not a kind-wide total shared by every title and >= 0.5 sd
    /// (app_entity_badges); true when the server doesn't say. The thing's own sheet shows its lean either way.
    let badge: Bool

    init(_ j: [String: Any]) {
        leans = j["leans"] as? String ?? "none"
        confidence = j["confidence"] as? String
        score = (j["score"] as? NSNumber)?.doubleValue
        timing = j["timing"] as? String
        timingConfidence = j["timing_confidence"] as? String
        action = j["action"] as? String
        actionBenefit = (j["action_benefit"] as? NSNumber)?.doubleValue
        actionConfidence = j["action_confidence"] as? String
        badge = j["badge"] as? Bool ?? true
    }

    /// Badges of a kind (chore / food / film / game / lever), by key; empty when the call fails.
    static func load(_ store: Store, kind: String, keys: [String]? = nil) async -> [String: EffectInfo] {
        var body: [String: Any] = ["p_kind": kind]
        if let keys { body["p_keys"] = keys }
        guard let d = try? await API(creds: store.creds).rpc("app_entity_badges", json: body),
              let j = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { return [:] }
        return j.compactMapValues { ($0 as? [String: Any]).map(EffectInfo.init) }
    }
}

/// What a badge opens: the kind and key of the thing, and a title for the sheet.
struct EffectTarget: Identifiable, Hashable {
    let kind: String
    let key: String
    let title: String
    var id: String { kind + "|" + key }
}

/// An arrow that says which way a thing leans for my goal outcomes: green up (helps), red down (hurts), grey dash
/// (neutral); faint when weak, so a lean doesn't read like a finding. Nothing without estimates. A chore (showAction)
/// shows its ONE best option instead: the arrow and label of the action with the largest expected benefit (e.g.
/// green "earlier"), so its do-it lean and its timing lean can't read as a contradiction.
struct EffectBadge: View {
    let info: EffectInfo?
    var showAction = false

    var body: some View {
        if let info, showAction, let a = info.action, let b = info.actionBenefit {
            pill(b > 0 ? "helps" : "hurts", label: a, weak: info.actionConfidence == "weak")
                .accessibilityLabel("Best: \(a), \(info.actionConfidence ?? "") evidence")
        } else if let info, !showAction, info.leans != "none" {
            pill(info.leans, label: nil, weak: info.confidence == "weak")
                .accessibilityLabel("\(info.leans), \(info.confidence ?? "") evidence")
        }
    }

    private func pill(_ leans: String, label: String?, weak: Bool) -> some View {
        HStack(spacing: 2) {
            Image(systemName: leans == "helps" ? "arrow.up" : leans == "hurts" ? "arrow.down" : "minus")
            if let label { Text(label) }
        }
        .font(.system(size: 10, weight: .bold))
        .foregroundStyle(color(leans))
        .padding(.horizontal, 5).padding(.vertical, 2)
        .background(color(leans).opacity(0.12), in: Capsule())
        .opacity(weak ? 0.55 : 1)
    }

    private func color(_ leans: String) -> Color {
        leans == "helps" ? Theme.good : leans == "hurts" ? .red : Theme.muted
    }
}

/// The sheet behind a badge: the score and how sure, the timing (chores), what it helps and hurts (each with the
/// raw estimate, its q and how likely it is real), per outcome group, and how to read it. A food also shows its
/// research (#295): the largest research levers of a serving, research vs my days, and research per outcome group;
/// a habit with a research prior its published effect per group.
struct EntityEffectSheet: View {
    @EnvironmentObject var store: Store
    let target: EffectTarget
    @State private var data: [String: Any] = [:]
    @State private var error: String?
    @State private var ids: [String: Int] = [:]   // outcome metric key -> id: each outcome opens its report page

    var body: some View {
        ZStack {
            Theme.page.ignoresSafeArea()
            ScrollView {
                LazyVStack(spacing: 14) {
                    if let error { Muted(text: error) }
                    summary
                    if let h = FoodHealth(data["health"]) { foodHealthCard(h) }
                    if let o = data["research_overall"] as? [String: Any] { researchVsDataCard(o) }
                    researchGroupsCard
                    leverResearchCard
                    if let opts = (data["extra"] as? [String: Any])?["options"] as? [[String: Any]], !opts.isEmpty {
                        optionsCard(opts)
                    } else if let t = data["timing"] as? [String: Any] { timingCard(t) }
                    outcomes("Helps", data["helps"] as? [[String: Any]] ?? [], good: true)
                    outcomes("Hurts", data["hurts"] as? [[String: Any]] ?? [], good: false)
                    groupsCard
                    if let r = data["reading"] as? String {
                        Card(title: "How to read it") {
                            Text(r).font(.system(size: 13)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                            if let ev = data["evidence"] as? [String: Any], let pi0 = (ev["pi0"] as? NSNumber)?.doubleValue {
                                Muted(text: String(format: "From %d estimates; about %.0f%% of all effects look like noise right now.",
                                                   (ev["pairs"] as? NSNumber)?.intValue ?? 0, pi0 * 100)).padding(.top, 6)
                            }
                        }
                    }
                }
                .padding(16)
            }
        }
        .navigationTitle(target.title)
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
    }

    @ViewBuilder private var summary: some View {
        let info = EffectInfo(data)
        Card {
            HStack {
                EffectBadge(info: info)
                Text(info.leans == "helps" ? "Leans helpful" : info.leans == "hurts" ? "Leans harmful"
                     : info.leans == "neutral" ? "No lean" : "No estimates yet")
                    .font(.system(size: 16, weight: .semibold)).foregroundStyle(Theme.text)
                Spacer()
                if let tier = (data["extra"] as? [String: Any])?["tier"] as? String { TierPill(tier: tier) }
                else if let c = info.confidence { Pill(text: c, kind: c == "strong" ? .good : c == "moderate" ? .info : .warn) }
            }
            if let s = info.score {
                Muted(text: String(format: "%+.4f on your goal outcomes (in usual day-to-day swings), for a typical day's difference in it.", s)).padding(.top, 4)
            }
            if target.kind == "food" {
                let x = data["extra"] as? [String: Any] ?? [:]
                Muted(text: (["From your own days only (the food model, shrunk toward 0 until it predicts days it hasn't seen); what research says is below."]
                             + [num(x, "kcal").map { String(format: "%.0f kcal", $0) }, num(x, "cost").map { String(format: "$%.2f a serving", $0) },
                                (x["logs"] as? NSNumber).map { "eaten \($0.intValue)x" }].compactMap { $0 }).joined(separator: " · ")).padding(.top, 2)
            }
            if let levers = data["levers"] as? [String], !levers.isEmpty {
                Muted(text: "From: " + levers.map { $0.replacingOccurrences(of: "_", with: " ") }.joined(separator: ", ")).padding(.top, 2)
            }
        }
    }

    private func num(_ x: [String: Any], _ k: String) -> Double? { (x[k] as? NSNumber)?.doubleValue }

    /// A food (#295): its predicted health a serving (food.health_score, the food log's number) and the largest levers
    /// behind it, what it's made of and its supplements, each with its research effect, biggest first.
    private func foodHealthCard(_ h: FoodHealth) -> some View {
        let parts = (h.parts ?? []).sorted { abs($0.effect) > abs($1.effect) }
        let top = parts.map { abs($0.effect) }.max() ?? 0
        return Card(title: "Largest research levers", intro: "What one serving is made of, each part's effect on your goal outcomes from published research (in usual day-to-day swings, + = better), biggest first.") {
            HStack {
                Text("Health a serving").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text)
                Spacer()
                HealthBadge(health: h, label: false)
            }
            Muted(text: [h.phrase, h.basis.map { $0 + (h.low ? " · low confidence" : h.confidence.map { " · \($0)" } ?? "") },
                         h.sd.map { String(format: "± %.3f", $0) }].compactMap { $0 }.joined(separator: " · "))
            ForEach(Array(parts.enumerated()), id: \.offset) { _, p in
                CardLine {
                    HStack {
                        Text(p.text ?? p.attr).font(.system(size: 14)).foregroundStyle(Theme.text)
                        Spacer()
                        Text(String(format: "%+.4f", p.effect)).font(.system(size: 13).monospacedDigit())
                            .foregroundStyle(p.effect >= 0 ? Theme.good : Theme.warn)
                    }
                    if top > 0 {   // its size against the largest lever
                        GeometryReader { g in
                            Capsule().fill((p.effect >= 0 ? Theme.good : Theme.warn).opacity(0.5))
                                .frame(width: max(2, g.size.width * abs(p.effect) / top), height: 4)
                        }
                        .frame(height: 4)
                    }
                }
            }
            if let u = h.unscored, !u.isEmpty { Muted(text: "No research yet: " + u.joined(separator: ", ")) }
        }
    }

    /// Research and my own days side by side (food.research_score overall, per serving), and how much my data counts.
    private func researchVsDataCard(_ o: [String: Any]) -> some View {
        Card(title: "Research vs your days", intro: "Per serving, on your goal outcomes. The combined score weighs your days only as far as the food model predicts days it hasn't seen.") {
            ForEach(Array([("Research", "research", "research_sd"), ("Your days (raw)", "data", "data_sd"),
                           ("Combined", "combined", "combined_sd")].enumerated()), id: \.offset) { _, row in
                let (label, k, sdk) = row
                CardLine {
                    HStack {
                        Text(label).font(.system(size: 14)).foregroundStyle(Theme.text)
                        Spacer()
                        Text(num(o, k).map { String(format: "%+.4f", $0) + (num(o, sdk).map { String(format: " ± %.3f", $0) } ?? "") } ?? "no data")
                            .font(.system(size: 13).monospacedDigit()).foregroundStyle(Theme.muted)
                    }
                }
            }
            if let w = num(o, "data_weight") {
                Muted(text: w <= 0 ? "Your days count 0% for now: the food model doesn't predict held-out days yet, so the combined score is research only."
                                   : String(format: "Your days count at %.0f%% of their precision.", w * 100)).padding(.top, 4)
            }
        }
    }

    /// Per outcome group: a serving's research effect and its largest levers, with my days' raw estimate.
    @ViewBuilder private var researchGroupsCard: some View {
        let all = data["research_groups"] as? [[String: Any]] ?? []
        let rows = all.filter { abs(num($0, "research") ?? 0) >= 0.0005 }
        if !rows.isEmpty {
            Card(title: "Research by outcome group", intro: "A serving's research effect on each group, biggest first, and what moves it most.") {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, r in
                    researchGroupLine(r)
                }
                if all.count > rows.count { Muted(text: "\(all.count - rows.count) other groups: no research effect from what it's made of.").padding(.top, 4) }
            }
        }
    }

    private func researchGroupLine(_ r: [String: Any]) -> some View {
        let v = num(r, "research") ?? 0
        let levers = (r["top"] as? [[String: Any]] ?? []).compactMap { t -> String? in
            guard let name = t["text"] as? String ?? t["attr"] as? String else { return nil }
            return name + String(format: " %+.3f", num(t, "effect") ?? 0)
        }.joined(separator: ", ")
        let mine = num(r, "data").map { d in String(format: "your days %+.2f", d) + (num(r, "data_sd").map { String(format: " ± %.2f", $0) } ?? "") }
        return CardLine {
            HStack {
                Text(r["group"] as? String ?? "?").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text)
                Spacer()
                Text(String(format: "%+.3f", v) + (num(r, "research_sd").map { String(format: " ± %.3f", $0) } ?? ""))
                    .font(.system(size: 13).monospacedDigit()).foregroundStyle(v >= 0 ? Theme.good : Theme.warn)
            }
            Muted(text: [levers.isEmpty ? nil : levers, mine].compactMap { $0 }.joined(separator: " · "))
        }
    }

    /// A habit with a research prior (Labs 'evidence_gates' on_prior): the published effect per outcome group.
    @ViewBuilder private var leverResearchCard: some View {
        let r = (data["extra"] as? [String: Any])?["research"] as? [String: Any]
        let g: [(String, Double, String?)] = ((r?["groups"] as? [String: Any]) ?? [:]).compactMap { k, v in
            guard let d = v as? [String: Any], let x = num(d, "research"), abs(x) >= 0.0005 else { return nil }
            return (k, x, d["grade"] as? String)
        }.sorted { abs($0.1) > abs($1.1) }
        if !g.isEmpty {
            Card(title: "Research", intro: "Published effect of " + ((r?["family"] as? String).map { $0.lowercased() } ?? "this habit") + " on each outcome group, biggest first, with its evidence grade.") {
                ForEach(Array(g.enumerated()), id: \.offset) { _, row in
                    let (k, v, grade) = row
                    CardLine {
                        HStack {
                            Text(k).font(.system(size: 14)).foregroundStyle(Theme.text)
                            if let grade { Pill(text: grade, kind: grade == "strong" ? .good : grade == "moderate" ? .info : .warn) }
                            Spacer()
                            Text(String(format: "%+.4f", v)).font(.system(size: 13).monospacedDigit()).foregroundStyle(v >= 0 ? Theme.good : Theme.warn)
                        }
                    }
                }
            }
        }
    }

    /// Every option of a chore on one scale (the change in the average goal outcome of a typical day's difference),
    /// best first, each with what it helps and hurts.
    private func optionsCard(_ opts: [[String: Any]]) -> some View {
        let sorted = opts.sorted { (($0["benefit"] as? NSNumber)?.doubleValue ?? 0) > (($1["benefit"] as? NSNumber)?.doubleValue ?? 0) }
        return Card(title: "Options", intro: "Each option's expected effect on your goal outcomes, for a typical day's difference; the badge shows the best.") {
            ForEach(Array(sorted.enumerated()), id: \.offset) { i, o in
                let b = (o["benefit"] as? NSNumber)?.doubleValue ?? 0
                CardLine {
                    HStack {
                        Text(o["action"] as? String ?? "?").font(.system(size: 14, weight: i == 0 ? .semibold : .regular)).foregroundStyle(Theme.text)
                        if let c = o["confidence"] as? String { Pill(text: c, kind: c == "strong" ? .good : c == "moderate" ? .info : .warn) }
                        Spacer()
                        Text(String(format: "%+.4f", b)).font(.system(size: 13).monospacedDigit()).foregroundStyle(b >= 0 ? Theme.good : Theme.warn)
                    }
                    let helps = (o["helps"] as? [[String: Any]] ?? []).compactMap { $0["outcome"] as? String }
                    let hurts = (o["hurts"] as? [[String: Any]] ?? []).compactMap { $0["outcome"] as? String }
                    if !helps.isEmpty { Muted(text: "Helps: " + helps.joined(separator: ", ")) }
                    if !hurts.isEmpty { Muted(text: "Hurts: " + hurts.joined(separator: ", ")) }
                }
            }
        }
    }

    private func timingCard(_ t: [String: Any]) -> some View {
        let leans = t["leans"] as? String ?? "neutral"
        return Card(title: "Timing", intro: leans == "earlier" ? "Earlier before bed leans better." : leans == "later" ? "Later leans better." : "No lean on timing.") {
            if let c = t["confidence"] as? String { Pill(text: c, kind: c == "strong" ? .good : c == "moderate" ? .info : .warn) }
            ForEach(Array((t["helps"] as? [[String: Any]] ?? []).prefix(3).enumerated()), id: \.offset) { _, o in outcomeRow(o, good: true) }
            ForEach(Array((t["hurts"] as? [[String: Any]] ?? []).prefix(3).enumerated()), id: \.offset) { _, o in outcomeRow(o, good: false) }
        }
    }

    @ViewBuilder private func outcomes(_ title: String, _ rows: [[String: Any]], good: Bool) -> some View {
        if !rows.isEmpty {
            Card(title: title, intro: good ? "Outcomes it moves the good way (earlier = better for timing)." : "Outcomes it moves the bad way.") {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, o in outcomeRow(o, good: good) }
            }
        }
    }

    @ViewBuilder private func outcomeRow(_ o: [String: Any], good: Bool) -> some View {
        if let k = o["key"] as? String, let id = ids[k] {
            NavigationLink(value: Route.metric(id)) {
                HStack {
                    outcomeLine(o, good: good)
                    Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.muted.opacity(0.6))
                }
            }
            .buttonStyle(.plain)
        } else {
            outcomeLine(o, good: good)
        }
    }

    private func outcomeLine(_ o: [String: Any], good: Bool) -> some View {
        CardLine {
            HStack {
                Text(o["outcome"] as? String ?? "?").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text)
                Spacer()
                if let e = (o["effect_sd"] as? NSNumber)?.doubleValue {
                    Text(String(format: "%+.2f swings", e)).font(.system(size: 13).monospacedDigit()).foregroundStyle(good ? Theme.good : Theme.warn)
                }
            }
            // P(real) when there is one; the q value isn't a chance of a fluke (q = 1 read "100% chance a fluke")
            Muted(text: [o["lever"] as? String,
                         o["p_real"] == nil ? (o["q"] as? NSNumber).map { String(format: "q %.2f (after testing many pairs)", $0.doubleValue) } : nil,
                         (o["p_real"] as? NSNumber).map { String(format: "%.0f%% likely real", $0.doubleValue * 100) },
                         (o["n"] as? NSNumber).map { "\($0.intValue) days" },
                         // #164: its negative control (the habit the day after the outcome) is as large
                         (o["shared_cause"] as? Bool) == true ? "may be a shared cause" : nil].compactMap { $0 }.joined(separator: " · "))
        }
    }

    @ViewBuilder private var groupsCard: some View {
        let g = ((data["groups"] as? [String: Any]) ?? [:]).compactMapValues { ($0 as? NSNumber)?.doubleValue }
        if !g.isEmpty {
            Card(title: "By outcome group") {
                ForEach(g.sorted { abs($0.value) > abs($1.value) }, id: \.key) { k, v in
                    CardLine {
                        HStack {
                            Text(k).font(.system(size: 14)).foregroundStyle(Theme.text)
                            Spacer()
                            Text(String(format: "%+.3f", v)).font(.system(size: 13).monospacedDigit()).foregroundStyle(v >= 0 ? Theme.good : Theme.warn)
                        }
                    }
                }
            }
        }
    }

    private func load() async {
        do {
            let d = try await API(creds: store.creds).rpc("app_entity_effect", json: ["p_kind": target.kind, "p_key": target.key])
            data = (try JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
            error = nil
            await store.loadCatalog()
            var m: [String: Int] = [:]
            for (k, v) in store.report?.metrics ?? [:] { if let i = Int(k) { m[v.key] = i } }
            for g in store.catalog { for x in g.metrics where m[x.key] == nil { m[x.key] = x.id } }
            ids = m
        } catch {
            self.error = APIError.describe(error)
        }
    }
}

/// The section's AI summary (app-insight "recs:<section>", written on the PC after each daily report): the headline,
/// a few insights with how sure each is, and how far the evidence goes. Overall for the section: the sorts below only
/// change the list.
struct RecsSummaryCard: View {
    @EnvironmentObject var store: Store
    let section: String
    var reload = 0
    @State private var ai: [String: Any] = [:]

    var body: some View {
        // the shared AI card (AISummaryCard.swift)
        AISummaryCard(headline: ai["headline"] as? String,
                      findings: (ai["insights"] as? [[String: Any]] ?? []).map { AIFinding(json: $0) },
                      caveats: [ai["caveat"] as? String ?? ""], status: AISummaryCard.Status(listSummary: ai),
                      ask: AIAsk(page: .recs(section), section: ISection(type: "summary", title: "AI summary", followups: questions),
                                 earlier: "AI summary"))   // the questions asked in earlier reports
            .task(id: reload) { await AISummaryPoll.run(store.creds, ["page": "recs", "list": section]) { ai = $0 } }
    }

    /// Questions about the whole section (app-insight 'recs' ask): its rankings and this summary as context; on the
    /// Supplements sections also my stated reasons, web search and the papers.
    private var questions: [String] {
        (ai["questions"] as? [String]).flatMap { $0.isEmpty ? nil : $0 } ?? Self.starters(section)
    }

    static func starters(_ section: String) -> [String] {
        switch section {
        case "supplements": return ["Which of my supplements are worth their cost?", "Where does my own data disagree with research?",
                                    "Which ones can't my data tell apart?"]
        case "supplements_discovery": return ["Which new supplement fills my biggest gap?", "Which suggested change matters most?",
                                              "Do the changes fit why I take each one?"]
        default: return ["What's most worth acting on here?", "Why is the top one ranked first?"]
        }
    }
}

/// A section / ranking AI summary (app-insight): the stored one, then, while it's queued or being rewritten (its list
/// changed after it was written), the stored answer again every 5 s for up to 3 min, so the new one swaps in without a
/// pull (a pull used to force a fresh rewrite and left the card spinning).
extension AISummaryCard.Status {
    /// A section / ranking / list summary's state (app-insight JSON): being rewritten (the list changed since), queued
    /// or being written, or failed.
    init(listSummary ai: [String: Any]) {
        let has = !((ai["headline"] as? String) ?? "").isEmpty
        if ai["upgrading"] as? Bool == true && has { self = .working("The list changed since: the AI is rewriting this.") }
        else if !has && (ai["queued"] as? Bool == true || ai["pending"] as? Bool == true) { self = .working("The AI is reading the list…") }
        else if !has, let e = ai["error"] as? String, !e.isEmpty { self = .failed("The last attempt failed: \(e.prefix(160))", retry: nil) }
        else { self = .ready }
    }
}

@MainActor
enum AISummaryPoll {
    static func run(_ creds: Credentials, _ page: [String: Any], update: ([String: Any]) -> Void) async {
        var j = await fetch(creds, page)
        if let j { update(j) }
        var tries = 0
        while let cur = j, busy(cur), tries < 36, !Task.isCancelled {
            tries += 1
            try? await Task.sleep(for: .seconds(5))
            if Task.isCancelled { return }
            var b = page
            b["cached_only"] = true
            guard let next = await fetch(creds, b) else { continue }
            if next["headline"] != nil { update(next); j = next }
            else if next["pending"] as? Bool != true {   // failed or dropped: keep a summary already shown, else no spinner
                if j?["headline"] == nil { update(next) }
                return
            }
        }
    }

    private static func busy(_ j: [String: Any]) -> Bool {
        j["queued"] as? Bool == true || j["pending"] as? Bool == true || j["upgrading"] as? Bool == true
    }

    private static func fetch(_ creds: Credentials, _ body: [String: Any]) async -> [String: Any]? {
        guard let d = try? await API(creds: creds).function("app-insight", json: body, timeout: 30) else { return nil }
        return try? JSONSerialization.jsonObject(with: d) as? [String: Any]
    }
}

/// A Recommendations section: Habits (chores and choosable levers by their net effect on my goal outcomes, or one
/// outcome group's) or Food (recipes by benefit per 100 kcal over $ per 100 kcal, or by outcome, calories or protein
/// per $; optionally only what fits today's calories). The overall's formula is shown; tap a row for the sheet.
/// Also the other kinds (public.app_recs_reports): podcasts, books, pick back up, YouTube, music: ranked by their
/// predicted score or by Effect on me (the effect on the goal outcomes each inherits from its group: podcasts in
/// general, its YouTube category, its music genre; feature request 2026-12-03), with the groups' own effects in a
/// card; a row opens the item in its app. Food opens on Research + my data (the user, 2026-12-03: outcomes over price).
struct RecsSectionView: View {
    @EnvironmentObject var store: Store
    @Environment(\.openURL) private var openURL
    let section: String   // habits | food | food_attributes | supplements | podcasts | audiobooks | youtube | music
    var title: String? = nil
    @State private var sort: String

    init(section: String, title: String? = nil) {
        self.section = section
        self.title = title
        _sort = State(initialValue: section == "food" ? "combined" : "overall")   // set before the first load
    }
    @State private var scope = "overall"   // food: the outcome picker (all goal outcomes or one outcome group)
    @State private var fits = false
    @State private var rank = "helpful"   // habits: most helpful / most harmful / largest effect (of more of it)
    @State private var type: String? = nil   // habits: one habit type (Apps, Routine, Music...), nil = all
    @State private var data: [String: Any] = [:]
    @State private var error: String?
    @State private var open: EffectTarget?
    @State private var refreshes = 0
    @State private var openFamilies: Set<String> = []   // habits: the families shown unfolded
    @State private var openSupplement: SupplementItem?   // supplements: the research / data / price sheet
    @State private var query = ""
    @State private var all: [[String: Any]] = []   // searching: every item in this order (the list loads the top 60)
    @State private var allKey = ""                 // the order `all` was loaded for

    var body: some View {
        ZStack {
            Theme.page.ignoresSafeArea()
            ScrollView {
                LazyVStack(spacing: 14) {
                    RecsSummaryCard(section: section == "food_attributes" ? "food" : section, reload: refreshes)
                    controls
                    if let n = data["note"] as? String { Muted(text: n) }
                    if let r = data["report"] as? [String: Any], (r["lab_on"] as? Bool) == false {
                        Muted(text: "Not refreshed: its Labs toggle (\(r["lab"] as? String ?? "?")) is off. This is the last list it made.")
                    }
                    if let error { Muted(text: error) }
                    if !query.isEmpty {
                        // every item of the section in this order, not only the top 60 the list shows; its rank kept
                        Card(title: "Search") {
                            let hits = searchHits
                            if allKey != loadKey { HStack { ProgressView(); Muted(text: "Searching all of them…") } }
                            else if hits.isEmpty { Muted(text: "No match for '\(query)' among \(all.count).") }
                            ForEach(Array(hits.prefix(80)), id: \.offset) { i, x in row(i + 1, x) }
                        }
                    } else {
                    Card(title: "Ranking", intro: data["formula"] as? String) {
                        let items = data["items"] as? [[String: Any]] ?? []
                        if items.isEmpty { Muted(text: "Nothing to rank yet.") }
                        if ranksLikeHabits, let ct = commonTier {
                            let n = items.filter { $0["tier"] as? String == ct }.count
                            Text(Tier.header(ct, count: n, of: items.count)).font(.system(size: 12))
                                .foregroundStyle(ct == "likely" ? Theme.accent : Theme.muted)
                                .fixedSize(horizontal: false, vertical: true).padding(.bottom, 4)
                        }
                        if section == "habits" {
                            // one measure over many entities (each app's "Last Time to Bedtime") folds into one row
                            // headed by its best-placed member (feature request #61; families from the server)
                            ForEach(Array(Self.folded(items).enumerated()), id: \.offset) { _, f in
                                row(f.rank, f.head)
                                if !f.rest.isEmpty {
                                    let fam = f.head["family"] as? String ?? ""
                                    Button {
                                        if openFamilies.contains(fam) { openFamilies.remove(fam) } else { openFamilies.insert(fam) }
                                    } label: {
                                        Label("\(f.rest.count) more: \(fam)", systemImage: openFamilies.contains(fam) ? "chevron.down" : "chevron.right")
                                            .font(.system(size: 13)).foregroundStyle(Theme.muted)
                                    }
                                    .buttonStyle(.plain).padding(.leading, 28)
                                    if openFamilies.contains(fam) {
                                        ForEach(Array(f.rest.enumerated()), id: \.offset) { _, m in row(m.rank, m.item).padding(.leading, 16) }
                                    }
                                }
                            }
                        } else {
                            ForEach(Array(items.enumerated()), id: \.offset) { i, x in row(i + 1, x) }
                        }
                    }
                    }
                    if hasEffectSort, let gs = data["effect_groups"] as? [[String: Any]], !gs.isEmpty {
                        EffectGroupsCard(groups: gs)
                    }
                    if section == "audiobooks" { LibraryProgressCard() }
                    if section == "habits" { HabitContextsCard(reload: refreshes) }
                }
                .padding(16)
            }
            .refreshable { refreshes += 1; await load() }
        }
        .navigationTitle(title ?? (section == "food" ? "Food" : section == "food_attributes" ? "Food attributes" : "Habits"))
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: "Search \(title ?? "this list")")
        .task(id: loadKey) { await load() }
        .task(id: query.isEmpty ? "" : loadKey) { if !query.isEmpty && allKey != loadKey { await loadAll() } }
        .pushPage(item: $open) { .effect($0) }
        .pushPage(item: $openSupplement) { .supplement(Carried(id: $0.id, value: $0)) }
    }

    @ViewBuilder private var controls: some View {
        if section == "supplements" {
            PickerRow(label: "Rank by", selection: $sort,
                      options: [("overall", "Research + my data"), ("research", "Research"), ("data", "My data"),
                                ("value", "Effect per $"), ("cost", "Cheapest")])
            outcomePicker($scope)
            if let r = data["refreshed_at"] as? String { Muted(text: "Research refreshed " + String(r.prefix(10)) + " (weekly).") }
            // a category outside the goal outcomes (Habits, Liver, Kidney, Long-term health): whether my data moved it
            if let t = ((data["category"] as? [String: Any])?["heldout"] as? [String: Any])?["text"] as? String {
                Muted(text: "My data: " + t + ".")
            }
        } else if section == "food" {
            HStack {
                Text("Rank by").font(.system(size: 14)).foregroundStyle(Theme.muted)
                Spacer()
                Picker("Rank by", selection: $sort) {
                    Text("Research + my data").tag("combined")
                    Text("Research").tag("research")
                    Text("My data").tag("outcome")
                    Text("Outcome per $").tag("overall")
                    Text("Cheapest").tag("cost")
                    Text("Calories per $").tag("value")
                    Text("Protein per $").tag("protein")
                }
                .pickerStyle(.menu)
            }
            outcomePicker($scope)
            Toggle("Fits what's left today", isOn: $fits).font(.system(size: 14))
            NavigationLink { RecsSectionView(section: "food_attributes", title: "Food attributes") } label: {
                Label("Attributes: what in food moves each outcome", systemImage: "list.bullet.rectangle")
                    .font(.system(size: 14))
            }
        } else if !isMedia || section == "music" {
            // two choices: how to rank (the effect of MORE of it on the outcome), and which outcome
            Picker("Rank", selection: $rank) {
                Text("Most helpful").tag("helpful")
                Text("Most harmful").tag("harmful")
                Text("Largest effect").tag("largest")
                if section == "food_attributes" { Text("Research").tag("research") }
            }
            .pickerStyle(.segmented)
            outcomePicker($sort)
            if section == "habits" || section == "music" { typePicker }
        } else if hasEffectSort {
            // podcasts / YouTube / audiobooks: the predicted score, or the effect each inherits from its group
            PickerRow(label: "Rank by", selection: $sort, options: [("overall", "Predicted"), ("outcome", "Effect on me")])
            if sort == "outcome" {
                PickerRow(label: "Order", selection: $rank,
                          options: [("helpful", "Most helpful"), ("harmful", "Most harmful"), ("largest", "Largest effect")])
                outcomePicker($scope)
                if section == "audiobooks" {
                    Muted(text: "No listening is logged day by day yet, so audiobooks have no effect estimate; the order stays predicted.")
                }
            }
        }
    }

    /// All goal outcomes, or one outcome group (the section's "groups"; supplements: + the categories outside the goal
    /// outcomes, the research-only ones said so).
    private func outcomePicker(_ value: Binding<String>) -> some View {
        let groups = data["groups"] as? [String] ?? []
        let researchOnly = Set(data["research_only"] as? [String] ?? [])
        return HStack {
            Text("Outcome").font(.system(size: 14)).foregroundStyle(Theme.muted)
            Spacer()
            Picker("Outcome", selection: value) {
                Text("All goal outcomes").tag("overall")
                ForEach(groups, id: \.self) { g in Text(researchOnly.contains(g) ? g + " (research only)" : g).tag(g) }
            }
            .pickerStyle(.menu)
        }
    }

    @ViewBuilder private var typePicker: some View {
            let types = ((data["types"] as? [String: Any]) ?? [:]).compactMapValues { ($0 as? NSNumber)?.intValue }
            HStack {
                Text("Type").font(.system(size: 14)).foregroundStyle(Theme.muted)
                Spacer()
                Picker("Type", selection: $type) {
                    Text("All (\(types.values.reduce(0, +)))").tag(String?.none)
                    ForEach(types.sorted { $0.value > $1.value }, id: \.key) { k, n in Text("\(k) (\(n))").tag(String?.some(k)) }
                }
                .pickerStyle(.menu)
            }
    }

    /// The tier most rows share (Tier.common), said once over the list.
    private var commonTier: String? { Tier.common((data["items"] as? [[String: Any]] ?? []).map { $0["tier"] as? String }) }

    private var isMedia: Bool { !["habits", "food", "food_attributes", "supplements"].contains(section) }
    /// The media sections with an Effect on me sort besides the predicted score (music always ranks by effect).
    private var hasEffectSort: Bool { ["podcasts", "youtube", "audiobooks"].contains(section) || section == "music" }
    private var effectSorted: Bool { ["podcasts", "youtube", "audiobooks"].contains(section) && sort == "outcome" }
    private var ranksLikeHabits: Bool { section == "habits" || section == "food_attributes" || section == "music" || section == "supplements" }
    /// The row's number is a signed effect (green helps / red hurts); not for a price.
    private var signedValue: Bool { (ranksLikeHabits && !(section == "supplements" && sort == "cost")) || effectSorted }

    /// The ranked list with each family of 3+ levers (same type + measure, family_n from the server) folded under its
    /// first (best-placed) member; ranks stay the list's own.
    static func folded(_ items: [[String: Any]]) -> [(rank: Int, head: [String: Any], rest: [(rank: Int, item: [String: Any])])] {
        var out: [(rank: Int, head: [String: Any], rest: [(rank: Int, item: [String: Any])])] = []
        var at: [String: Int] = [:]
        for (i, x) in items.enumerated() {
            if let fam = x["family"] as? String, ((x["family_n"] as? NSNumber)?.intValue ?? 0) >= 3 {
                if let k = at[fam] { out[k].rest.append((i + 1, x)); continue }
                at[fam] = out.count
            }
            out.append((i + 1, x, []))
        }
        return out
    }

    private func row(_ n: Int, _ x: [String: Any]) -> some View {
        let info = EffectInfo(x)
        let kind = x["kind"] as? String ?? section
        let name = x["name"] as? String ?? x["key"] as? String ?? "?"
        return Button {
            if section == "food_attributes" { return }
            if section == "supplements" { openSupplement = SupplementItem(raw: x) { await load() }; return }
            if isMedia {   // opens in its app (YouTube, Podcasts, Books / Audible, YouTube Music, Open Library)
                if let u = (x["url"] as? String).flatMap(URL.init(string:)) { openURL(u) }
            } else {
                open = EffectTarget(kind: kind, key: x["key"] as? String ?? name, title: name)
            }
        } label: {
            CardLine {
                HStack(alignment: .top) {
                    Text("\(n)").font(.system(size: 14, weight: .semibold).monospacedDigit()).foregroundStyle(Theme.muted)
                        .frame(width: 24, alignment: .trailing)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(name).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text)
                            if !ranksLikeHabits { EffectBadge(info: info, showAction: x["kind"] as? String == "chore") }
                        }
                        if ranksLikeHabits, let l = x["label"] as? String {
                            Text(l).font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(labelColor(l, x))
                                .opacity(info.confidence == "weak" ? 0.7 : 1)
                        }
                        if ranksLikeHabits, let tier = x["tier"] as? String, tier != commonTier {   // the shared one is said once above
                            Text(Tier.words(tier)).font(.system(size: 11)).foregroundStyle(tier == "likely" ? Theme.accent : Theme.muted)
                        }
                        Muted(text: detail(x))
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 0) {
                        Text(value(x)).font(.system(size: 15, weight: .semibold).monospacedDigit())
                            .foregroundStyle(valueColor(x))
                        // a row with a tier says its confidence that way; the score's own confidence would be a second scale
                        if !(ranksLikeHabits && x["tier"] != nil) {
                            Text(info.confidence ?? "").font(.caption2).foregroundStyle(Theme.muted)
                        }
                    }
                }
            }
        }
        .buttonStyle(.plain)
    }

    private func num(_ x: [String: Any], _ k: String) -> Double? { (x[k] as? NSNumber)?.doubleValue }

    private func labelColor(_ label: String, _ x: [String: Any]) -> Color {
        if label == "no clear effect" { return Theme.muted }
        return (num(x, "value") ?? 0) >= 0 ? Theme.good : Color.red
    }

    /// Green helps / red hurts; grey for "no clear effect" (rounds to 0) and for prices.
    private func valueColor(_ x: [String: Any]) -> Color {
        if !signedValue { return Theme.text }
        if (x["label"] as? String) == "no clear effect" { return Theme.muted }
        return (num(x, "value") ?? 0) >= 0 ? Theme.good : Color.red
    }

    private func value(_ x: [String: Any]) -> String {
        if isMedia {
            switch section {
            case "music": return num(x, "value").map { String(format: "%+.4f", $0) } ?? "no effect"
            default:
                if effectSorted { return num(x, "value").map { String(format: "%+.4f", $0) } ?? "–" }
                return num(x, "overall").map { String(format: "%.0f", $0) } ?? "–"
            }
        }
        if section == "food" {
            switch sort {
            case "outcome": return num(x, "outcome_per_100kcal").map { String(format: "%+.4f", $0) } ?? "–"
            case "research": return num(x, "research_per_100kcal").map { String(format: "%+.4f", $0) } ?? "no research"
            case "combined": return num(x, "combined_per_100kcal").map { String(format: "%+.4f", $0) } ?? "no research"
            case "value": return num(x, "kcal_per_usd").map { String(format: "%.0f", $0) } ?? "–"
            case "protein": return num(x, "protein_per_usd").map { String(format: "%.1f g", $0) } ?? "–"
            case "cost": return num(x, "per_100kcal").map { String(format: "$%.2f", $0) } ?? "no price"
            default: return num(x, "overall").map { String(format: "%.2f", $0) } ?? "no price"
            }
        }
        if section == "supplements" {
            switch sort {
            case "cost": return num(x, "usd_per_day").map { String(format: "$%.2f", $0) } ?? "no price"
            case "value": return num(x, "per_usd").map { String(format: "%+.3f/$", $0) }
                ?? (num(x, "usd_per_day") == nil ? "no price" : "–")
            case "data": return num(x, "own").map { String(format: "%+.3f", $0) } ?? "no data"
            default: return num(x, "value").map { String(format: "%+.3f", $0) } ?? "–"
            }
        }
        return num(x, "value").map { String(format: "%+.4f", $0) } ?? "–"
    }

    private func detail(_ x: [String: Any]) -> String {
        if isMedia {
            var parts: [String] = []
            if let c = x["channel"] as? String, !c.isEmpty { parts.append(c) }
            if let m = num(x, "minutes"), m > 0 { parts.append(String(format: "%.0f min", m)) }
            if let st = num(x, "stay") { parts.append(String(format: "likely %.0f%% in", st * 100)) }
            if let w = x["why"] as? String, !w.isEmpty { parts.append(w) }
            if section == "music", let f = num(x, "focus_calm") { parts.append(String(format: "focus / calm score %+.3f", f)) }
            // the effect it inherits from its group (its genre / YouTube category / the kind in general)
            if let via = x["via"] as? String {
                var e = "effect"
                if !effectSorted, section != "music", let v = num(x, "effect") { e += String(format: " %+.4f", v) }
                e += " via " + via.replacingOccurrences(of: " Duration", with: "")
                if let l = x["label"] as? String { e += " (" + l + ")" }
                if let t = x["tier"] as? String { e += " · " + (t == "best guess" ? "best guess" : t) }
                parts.append(e)
            } else if section != "audiobooks" {
                parts.append("no effect yet: its group has too few days")
            }
            return parts.joined(separator: " · ")
        }
        if section == "food_attributes" {
            return [num(x, "sd").map { String(format: "± %.3f", $0) },
                    num(x, "used").map { String(format: "used %+.3f", $0) },
                    num(x, "same_sign").map { String(format: "same sign %.0f%%", $0 * 100) },
                    num(x, "usual").map { String(format: "usual %.0f ", $0) + (x["unit"] as? String ?? "") },
                    rank == "research" ? nil : num(x, "research").map { String(format: "research %+.3f", $0) + " (\(x["research_grade"] as? String ?? "none"))" },
                    rank == "research" ? (x["research_why"] as? String) : nil]
                .compactMap { $0 }.joined(separator: " · ")
        }
        if section == "supplements" {
            var parts: [String] = []
            if let d = num(x, "dose") { parts.append(String(format: "%g ", d) + (x["unit"] as? String ?? "") + " a day") }
            if let r = num(x, "research") { parts.append(String(format: "research %+.3f", r) + " (\(x["grade"] as? String ?? "none"))") }
            else { parts.append("no research yet") }
            if let t = x["tags"] as? String, !t.isEmpty { parts.append(t) }   // a category's organs / conditions
            if let pack = x["pack"] as? String, !pack.isEmpty {
                parts.append("part of \(pack)")
                if let o = num(x, "own"), let se = num(x, "own_se") { parts.append(String(format: "pack %+.2f ± %.2f", o, se)) }
            } else {
                if let o = num(x, "own"), let se = num(x, "own_se") { parts.append(String(format: "mine %+.2f ± %.2f", o, se)) }
                else { parts.append("no own estimate") }
                if let n = (x["same_days"] as? NSNumber)?.intValue, n > 0 { parts.append("same days as \(n) others") }
            }
            if let u = num(x, "usd_per_day") { parts.append(String(format: "$%.2f a day", u) + ((x["price_source"] as? String) == "user" ? "" : " (est.)")) }
            return parts.joined(separator: " · ")
        }
        if section == "food" {
            return [FoodHealth(x["health_score"]).map { "health a serving " + $0.short + ($0.low ? " (research only)" : "") },
                    (x["why"] as? String).flatMap { $0.isEmpty ? nil : $0 },
                    num(x, "research_per_100kcal").map { String(format: "research %+.4f", $0) },
                    (x["research_top"] as? [[String: Any]])?.first.flatMap { $0["attr"] as? String }.map { "mostly " + $0 },
                    num(x, "per_100kcal").map { String(format: "$%.2f / 100 kcal", $0) },
                    num(x, "benefit_per_100kcal").map { String(format: "benefit %.2f", $0) },
                    num(x, "cost").map { String(format: "$%.2f a serving", $0) },
                    num(x, "kcal").map { String(format: "%.0f kcal", $0) },
                    (x["logs"] as? NSNumber).map { "eaten \($0.intValue)x" }].compactMap { $0 }.joined(separator: " · ")
        }
        var parts: [String] = []
        if x["kind"] as? String == "chore" { parts.append(sort == "overall" ? "chore · best option" : "chore") }
        if let h = x["top_help"] as? String { parts.append("+ " + h) }
        if let h = x["top_hurt"] as? String { parts.append("− " + h) }
        return parts.joined(separator: " · ")
    }

    private var loadKey: String { "\(sort)|\(scope)|\(fits)|\(rank)|\(type ?? "")" }

    /// The items matching the search (name, key, why, tags, channel), with their place in the whole order.
    private var searchHits: [(offset: Int, element: [String: Any])] {
        Array(all.enumerated()).filter { e in Self.matches(query, e.element) }
    }

    static func matches(_ query: String, _ x: [String: Any]) -> Bool {
        let fields: [String?] = [x["name"] as? String, x["key"] as? String, x["why"] as? String, x["tags"] as? String,
                                 x["channel"] as? String, x["label"] as? String]
        return SearchMatch.matches(query, fields)
    }

    /// Every item in the current order (habits: about 320, 1 s), for the search. Exposure logging keeps only the
    /// top 20 (analysis.rec_log), so the long fetch logs nothing new.
    private func loadAll() async {
        let key = loadKey
        var body = requestBody()
        body["p_limit"] = 2000
        if let d = try? await API(creds: store.creds).rpc("app_recs_section", json: body),
           let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
            all = j["items"] as? [[String: Any]] ?? []
        } else {
            all = data["items"] as? [[String: Any]] ?? []   // offline: the loaded ones at least
        }
        allKey = key
    }

    private func load() async {
        let body = requestBody()
        do {
            let d = try await API(creds: store.creds).rpc("app_recs_section", json: body)
            data = (try JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
            error = nil
        } catch {
            self.error = APIError.describe(error)
        }
    }

    private func requestBody() -> [String: Any] {
        var body: [String: Any] = ["p_section": section, "p_sort": sort]
        if section == "food" {   // filter tokens: fits what's left, the outcome group
            body["p_filter"] = ((fits ? ["fits"] : []) + (scope == "overall" ? [] : ["g:" + scope])).joined(separator: ",")
        }
        if section == "food_attributes" { body["p_filter"] = rank }
        if section == "supplements" { body["p_filter"] = scope }
        if section == "habits" || section == "music" { body["p_filter"] = rank; if let type { body["p_type"] = type } }
        if ["podcasts", "youtube", "audiobooks"].contains(section) {
            body["p_sort"] = sort == "outcome" ? (scope == "overall" ? "outcome" : scope) : "overall"
            body["p_filter"] = rank
        }
        return body
    }
}


/// A media kind's groups and their effect on the goal outcomes (media.effect_groups): the kind in general first, then
/// its categories / genres, each with its tier and days; a title in the list inherits its group's. A group with too few
/// days says how many it has.
struct EffectGroupsCard: View {
    let groups: [[String: Any]]

    var body: some View {
        Card(title: "Effect by group", intro: "One title is on too few days for its own effect, so each takes its group's. Score: the change in your average goal outcome for a typical day's difference, shrunk toward 0.") {
            ForEach(Array(groups.enumerated()), id: \.offset) { _, g in
                let eff = (g["effect"] as? NSNumber)?.doubleValue
                CardLine {
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text((g["name"] as? String ?? "?") + ((g["level"] as? String) == "total" ? " (all)" : ""))
                                .font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text)
                            Muted(text: [eff == nil ? "too few days for an estimate" : (g["label"] as? String),
                                         (g["tier"] as? String).map { Tier.words($0) },
                                         (g["days"] as? NSNumber).map { "\($0.intValue) days" },
                                         (g["top_help"] as? String).map { "+ " + $0 },
                                         (g["top_hurt"] as? String).map { "− " + $0 }].compactMap { $0 }.joined(separator: " · "))
                        }
                        Spacer()
                        Text(eff.map { String(format: "%+.4f", $0) } ?? "–").font(.system(size: 14, weight: .semibold).monospacedDigit())
                            .foregroundStyle(eff == nil || (g["label"] as? String) == "no clear effect" ? Theme.muted
                                             : (eff ?? 0) >= 0 ? Theme.good : Color.red)
                    }
                }
            }
        }
    }
}

/// The library's progress (Audiobooks report; ebooks and PDFs too on a switch): how far in each title is, and where
/// that number comes from: set by you, listened (what Audible's log says was actually played, scrubs and jumps left
/// out), finished in the app, or the player's furthest point (which jumps to the end when you skip ahead). Tap a
/// title to set it: 0-100 %, finished, abandoned, or back to automatic (public.app_book_progress_set). The audiobook
/// picks use it as how far you get (scripts/book_recs.py, media.book_progress).
struct LibraryProgressCard: View {
    @EnvironmentObject var store: Store
    @State private var books: [[String: Any]] = []
    @State private var all = false
    @State private var editing: LibraryBook?

    struct LibraryBook: Identifiable {
        let raw: [String: Any]
        var id: String { (raw["source"] as? String ?? "") + ":" + (raw["book_id"] as? String ?? "") }
        var title: String { raw["title"] as? String ?? "?" }
        var progress: Double { (raw["progress"] as? NSNumber)?.doubleValue ?? 0 }
    }

    var body: some View {
        Card(title: "Your library", intro: "How far in you are, and where the number comes from. Tap one to correct it.") {
            Toggle("Ebooks and PDFs too", isOn: $all).font(.system(size: 14))
            if books.isEmpty { Muted(text: "No titles from the iPhone backup yet.") }
            ForEach(books.indices, id: \.self) { i in
                let b = books[i]
                Button { editing = LibraryBook(raw: b) } label: {
                    CardLine {
                        HStack(alignment: .top) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(b["title"] as? String ?? "?").font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text)
                                Muted(text: [b["author"] as? String, b["kind"] as? String, source(b)].compactMap { $0 }.joined(separator: " · "))
                            }
                            Spacer()
                            Text(state(b)).font(.system(size: 15, weight: .semibold).monospacedDigit()).foregroundStyle(Theme.text)
                        }
                    }
                }
                .buttonStyle(.plain)
            }
        }
        .task(id: all) { await load() }
        .sheet(item: $editing) { b in BookProgressSheet(book: b) { await load() } }
    }

    private func state(_ b: [String: Any]) -> String {
        if (b["state"] as? String) == "finished" { return "finished" }
        let p = (b["progress"] as? NSNumber)?.intValue ?? 0
        return (b["state"] as? String) == "abandoned" ? "\(p)% · stopped" : "\(p)%"
    }

    private func source(_ b: [String: Any]) -> String? {
        guard let s = b["progress_source"] as? String else { return nil }
        if s == "listened", let m = (b["listened_min"] as? NSNumber)?.intValue, let t = (b["minutes"] as? NSNumber)?.intValue {
            return "listened \(m) of \(t) min"
        }
        return s == "you" ? "set by you" : s
    }

    func load() async {
        if let d = try? await API(creds: store.creds).rpc("app_library_books", json: ["p_all": all]),
           let j = try? JSONSerialization.jsonObject(with: d) as? [[String: Any]] {
            books = j
        }
    }
}

/// Where, when and doing what the wrist detector's habit bouts happen
/// (public.app_habit_contexts, #83, refreshed daily): each context's bouts per worn awake hour against the rest of its
/// factor, ranked, with its tier and 90 % interval; the footer is the summary line and the held-out check.
struct HabitContextsCard: View {
    @EnvironmentObject var store: Store
    var reload = 0
    @State private var items: [[String: Any]] = []
    @State private var summary: [String: Any] = [:]
    @State private var all = false

    var body: some View {
        Card(title: "Contexts", intro: intro) {
            if items.isEmpty { Muted(text: "No contexts ranked yet.") }
            ForEach(Array((all ? items : Array(items.prefix(8))).enumerated()), id: \.offset) { i, x in
                CardLine {
                    HStack(alignment: .top) {
                        Text("\((x["rank"] as? NSNumber)?.intValue ?? i + 1)")
                            .font(.system(size: 14, weight: .semibold).monospacedDigit()).foregroundStyle(Theme.muted)
                            .frame(width: 24, alignment: .trailing)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(x["text"] as? String ?? x["label"] as? String ?? "?")
                                .font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text)
                            if let t = x["tier"] as? String {
                                Text(tierWord(t)).font(.system(size: 11)).foregroundStyle(t == "likely" ? Theme.accent : Theme.muted)
                            }
                            Muted(text: detail(x))
                        }
                    }
                }
            }
            if items.count > 8 {
                Button(all ? "Show fewer" : "Show all \(items.count)") { all.toggle() }.font(.system(size: 14)).padding(.top, 8)
            }
            if let f = footer { Muted(text: f).fixedSize(horizontal: false, vertical: true).padding(.top, 8) }
        }
        .task(id: reload) { await load() }
    }

    private func num(_ x: [String: Any], _ k: String) -> Double? { (x[k] as? NSNumber)?.doubleValue }

    private func tierWord(_ t: String) -> String {
        switch t {
        case "likely": return "Likely"
        case "possible": return "Possible"
        default: return "Best guess"
        }
    }

    /// "1075 bouts in 131 worn awake hours over 15 days (8.2 an hour): each context against the rest of its kind."
    private var intro: String? {
        guard let b = num(summary, "bouts_in_exposure") ?? num(summary, "bouts"), let h = num(summary, "worn_awake_hours") else { return nil }
        var s = String(format: "%.0f habit bouts in %.0f worn awake hours", b, h)
        if let d = num(summary, "days") { s += String(format: " over %.0f days", d) }
        if let r = num(summary, "per_hour") { s += String(format: " (%.1f an hour)", r) }
        return s + ": each context's rate against the rest of its kind."
    }

    /// "90 % 1.19-1.88x · 11.2 an hour · 6.9 h · adjusted 1.48x"
    private func detail(_ x: [String: Any]) -> String {
        var parts: [String] = []
        if let lo = num(x, "lo"), let hi = num(x, "hi") { parts.append(String(format: "90%% %.2f-%.2fx", lo, hi)) }
        if let r = num(x, "per_hour") { parts.append(String(format: "%.1f an hour", r)) }
        if let h = num(x, "hours") { parts.append(String(format: "%.1f h", h)) }
        if let a = num(x, "adj_rr") { parts.append(String(format: "adjusted %.2fx", a)) }
        return parts.joined(separator: " · ")
    }

    /// The summary line, then the held-out check (fit before the cut, scored on the days after).
    private var footer: String? {
        var parts: [String] = []
        if let l = summary["line"] as? String, !l.isEmpty { parts.append(l) }
        if let ho = summary["heldout"] as? [String: Any], let c = ho["contexts"] as? [String: Any], let sk = num(c, "skill") {
            var s = "Held out"
            if let n = num(ho, "test_days") { s += String(format: " %.0f days", n) }
            s += String(format: ": skill %+.3f over the overall rate", sk)
            if let lo = num(c, "lo"), let hi = num(c, "hi") { s += String(format: " (%+.3f to %+.3f)", lo, hi) }
            parts.append(s)
        }
        return parts.isEmpty ? nil : parts.joined(separator: ". ") + "."
    }

    func load() async {
        if let d = try? await API(creds: store.creds).rpc("app_habit_contexts"),
           let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
            items = j["items"] as? [[String: Any]] ?? []
            summary = j["summary"] as? [String: Any] ?? [:]
        }
    }
}

/// Set one library title's progress: a percentage, finished, abandoned at a percentage, or back to automatic.
struct BookProgressSheet: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    let book: LibraryProgressCard.LibraryBook
    var done: () async -> Void
    @State private var pct: Double = 0
    @State private var error: String?

    var body: some View {
        OwnStack {
            Form {
                Section {
                    LabeledContent("Now", value: "\(Int(book.progress))%")
                    if let f = (book.raw["furthest"] as? NSNumber)?.intValue { LabeledContent("Player's furthest point", value: "\(f)%") }
                    if let l = (book.raw["listened"] as? NSNumber)?.intValue { LabeledContent("Actually listened", value: "\(l)%") }
                } footer: {
                    Text((book.raw["progress_source"] as? String) == "you" ? "Set by you." : "Automatic: " + (book.raw["progress_source"] as? String ?? "?"))
                }
                Section("Set it") {
                    Slider(value: $pct, in: 0...100, step: 1)
                    Button("Save \(Int(pct))%") { save(progress: pct, state: nil) }
                    Button("Finished") { save(progress: nil, state: "finished") }
                    Button("Abandoned at \(Int(pct))%") { save(progress: pct, state: "abandoned") }
                }
                if (book.raw["overridden"] as? Bool) == true {
                    Section { Button("Back to automatic", role: .destructive) { save(progress: nil, state: nil) } }
                }
                if let error { Section { Text(error).foregroundStyle(.red) } }
            }
            .navigationTitle(book.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .onAppear { pct = book.progress }
        }
    }

    private func save(progress: Double?, state: String?) {
        Task {
            var body: [String: Any] = ["p_source": book.raw["source"] as? String ?? "", "p_book_id": book.raw["book_id"] as? String ?? ""]
            if let progress { body["p_progress"] = progress }
            if let state { body["p_state"] = state }
            do {
                _ = try await API(creds: store.creds).rpc("app_book_progress_set", json: body)
                await done()
                dismiss()
            } catch {
                self.error = APIError.describe(error)
            }
        }
    }
}

/// One row of the Rankings' Supplements section (public.app_recs_section 'supplements'), for its sheet.
struct SupplementItem: Identifiable {
    let raw: [String: Any]
    var saved: () async -> Void = {}   // the list's reload after a price change
    var id: String { raw["key"] as? String ?? "" }
}

/// A supplement's research (per outcome group: the expected effect at my dose, its grade, why; the summary and the
/// papers), my own data next to it, the two combined, and its price ($ a day: the estimate, or mine once set:
/// public.app_supplement_price_set).
struct SupplementSheet: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    let item: SupplementItem
    var saved: () async -> Void
    @State private var price = ""
    @State private var error: String?
    @State private var reasonsVersion = 0
    @State private var metric: CatalogMetric?   // its own metric (the key), when it has days in the analysis

    private func num(_ k: String) -> Double? { (item.raw[k] as? NSNumber)?.doubleValue }

    var body: some View { sheetBody.undoToast() }   // a reason deleted in here: its Undo over this page

    @ViewBuilder private var sheetBody: some View {
        Form {
            SupplementReasonsSection(key: item.id, version: reasonsVersion)
            // the same supplement's other pages: the dose (change / stop / taken by day) and its report view
            Section {
                NavigationLink(value: EntityRoute.doses) { Label("Dose: change, stop, taken or skipped by day", systemImage: "pills") }
                if let m = metric {
                    NavigationLink(value: EntityRoute.analysis(m.id)) { Label("In the analysis: what it moves (\(m.n) days)", systemImage: "chart.xyaxis.line") }
                }
            }
            .task { metric = await store.catalogMetric(key: item.id) }
            SupplementProductSection(key: item.id)   // the products it comes from (#268)
            Section {
                if let s = item.raw["summary"] as? String, !s.isEmpty { Text(s).font(.system(size: 14)) }
                if let d = item.raw["dose_note"] as? String, !d.isEmpty { Text(d).font(.system(size: 13)).foregroundStyle(Theme.muted) }
                if let r = num("research") {
                    LabeledContent("Expected effect", value: String(format: "%+.3f", r) + " · " + (item.raw["grade"] as? String ?? "none"))
                } else {
                    Text("No research yet: the PC's research job adds it within the week.").foregroundStyle(Theme.muted)
                }
                ForEach(Array((item.raw["research_groups"] as? [[String: Any]] ?? []).enumerated()), id: \.offset) { _, g in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(g["scope"] as? String ?? "").font(.system(size: 14, weight: .semibold))
                            Spacer()
                            let e = (g["effect"] as? NSNumber)?.doubleValue ?? 0
                            Text(String(format: "%+.2f", e)).font(.system(size: 14).monospacedDigit())
                                .foregroundStyle(e > 0 ? Theme.good : e < 0 ? Color.red : Theme.muted)
                            if let gr = g["grade"] as? String { Pill(text: gr, kind: gr == "strong" ? .good : gr == "moderate" ? .info : .warn) }
                        }
                        if let t = g["tags"] as? String, !t.isEmpty { Text(t).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.muted) }
                        if let w = g["rationale"] as? String, !w.isEmpty { Text(w).font(.system(size: 12)).foregroundStyle(Theme.muted) }
                    }
                }
            } header: {
                Text("Research")
            } footer: {
                Text("Effects are in usual day-to-day swings of the outcome at your dose; + = better. Expected effect: all your goal outcomes, each group weighted by its share; the rows below it: one outcome group or category each (Habits, Liver, Kidney and Long-term health are outside the goal outcomes, so not in the expected effect).")
            }
            Section {
                if let o = num("own"), let se = num("own_se") {
                    LabeledContent((item.raw["pack"] as? String).map { "\($0), day on vs off" } ?? "Day on vs off",
                                   value: String(format: "%+.3f ± %.3f", o, se))
                } else {
                    Text("No own estimate (too few days on or off).").foregroundStyle(Theme.muted)
                }
                if let on = (item.raw["days_on"] as? NSNumber)?.intValue, let off = (item.raw["days_off"] as? NSNumber)?.intValue {
                    LabeledContent("Days on / off", value: "\(on) / \(off)")
                }
                if let pack = item.raw["pack"] as? String, !pack.isEmpty {
                    let n = (item.raw["pack_size"] as? NSNumber)?.intValue ?? 0
                    Text("Part of \(pack)" + (n > 0 ? " (\(n) supplements taken on exactly the same days)" : "")
                         + ": your data measures the pack as one, so the number above is the whole pack's. This supplement's combined value is its research value plus its share of the pack's difference from research, in proportion to how uncertain its research is.")
                        .font(.system(size: 13)).foregroundStyle(Theme.muted)
                } else if let n = (item.raw["same_days"] as? NSNumber)?.intValue, n > 0 {
                    Text("Taken on exactly the same days as \(n) other supplements: your data can't tell them apart.")
                        .font(.system(size: 13)).foregroundStyle(Theme.muted)
                }
            } header: {
                Text("My data")
            } footer: {
                Text("The next day's average goal outcome after a day on vs a day off, with the day before and the weekend held equal; ± = how uncertain.")
            }
            Section {
                if let c = num("combined"), let sd = num("combined_sd") {
                    LabeledContent("Research + my data", value: String(format: "%+.3f ± %.3f", c, sd))
                }
                if let p = num("per_usd") { LabeledContent("Per $ a day", value: String(format: "%+.3f", p)) }
            } header: {
                Text("Combined")
            } footer: {
                Text("The research as the starting point, moved by your own data as far as its precision allows.")
            }
            let cites = item.raw["citations"] as? [[String: Any]] ?? []
            if !cites.isEmpty {
                Section("Papers") {
                    ForEach(Array(cites.enumerated()), id: \.offset) { _, c in
                        let title = (c["title"] as? String ?? "") + ((c["year"] as? NSNumber).map { " (\($0.intValue))" } ?? "")
                        if let u = link(c) {
                            Link(title, destination: u).font(.system(size: 13))
                        } else {
                            Text(title).font(.system(size: 13))
                        }
                    }
                }
            }
            SupplementAskSection(page: "supplements", key: item.id, name: item.raw["name"] as? String ?? item.id) { reasonsVersion += 1 }
            Section {
                TextField("$ a day", text: $price).keyboardType(.decimalPad)
                Button("Save price") { save(Double(price.replacingOccurrences(of: "$", with: ""))) }
                    .disabled(Double(price.replacingOccurrences(of: "$", with: "")) == nil)
                if (item.raw["price_source"] as? String) == "user" {
                    Button("Back to the estimate", role: .destructive) { save(nil) }
                }
            } header: {
                Text("Price")
            } footer: {
                Text(((item.raw["price_source"] as? String) == "user" ? "Set by you." : "Estimate")
                     + ((item.raw["product"] as? String).map { ": " + $0 } ?? "."))
            }
            if let error { Section { Text(error).foregroundStyle(.red) } }
        }
        .navigationTitle(item.raw["name"] as? String ?? "Supplement")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { if let u = num("usd_per_day") { price = String(format: "%.2f", u) } }
    }

    private func link(_ c: [String: Any]) -> URL? {
        if let d = c["doi"] as? String, !d.isEmpty { return URL(string: "https://doi.org/" + d) }
        if let p = c["pmid"] as? String, !p.isEmpty { return URL(string: "https://pubmed.ncbi.nlm.nih.gov/\(p)/") }
        if let p = c["pmid"] as? NSNumber { return URL(string: "https://pubmed.ncbi.nlm.nih.gov/\(p.intValue)/") }
        return nil
    }

    private func save(_ usd: Double?) {
        Task {
            var body: [String: Any] = ["p_key": item.id]
            if let usd { body["p_usd_per_day"] = usd }
            do {
                _ = try await API(creds: store.creds).rpc("app_supplement_price_set", json: body)
                await saved()
                dismiss()
            } catch {
                self.error = APIError.describe(error)
            }
        }
    }
}
