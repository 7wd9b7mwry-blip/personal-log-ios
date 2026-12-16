import SwiftUI

/// The Report tab's Rankings report: the best thing for a criteria, consumed or not (Recommendations is for
/// something new; Analysis for patterns). Habits (rank / outcome / type), Food and Supplements (RecsSectionView, from
/// analysis.entity_effect and the research job), then every title of a kind ranked by a criteria, rated / watched / played ones included
/// (public.app_rank_media), each with its AI summary (app-insight 'recs:habits' / 'recs:food' / 'recs:supplements' /
/// 'rank:<kind>'). On top, the AI summary across them all ('rank:overview').
struct RankingsView: View {
    @State private var refreshes = 0

    var body: some View {
        ZStack {
            Theme.page.ignoresSafeArea()
            ScrollView {
                LazyVStack(spacing: 14) {
                    RankSummaryCard(kind: "overview", reload: refreshes,
                                    starters: ["What across these is most worth acting on first?", "Which ranking is the least sure?"])
                    Card(title: "Rankings", intro: "The best thing for a criteria: what helps your goal outcomes, what's best value, how good a title is for you. Already done, watched or played included.") {
                        link("Habits", icon: "figure.walk", detail: "Chores and choices by their effect · by outcome and type",
                             .recs(section: "habits", title: "Habits"))
                        link("Food", icon: "fork.knife", detail: "By research + your data, research, your data, then cost and calories or protein per $",
                             .recs(section: "food", title: "Food"))
                        link("Supplements", icon: "pills", detail: "Research, your data, both combined, cost and effect per $",
                             .recs(section: "supplements", title: "Supplements"))
                        link("Shows", icon: "tv", detail: "Your rating, predicted, effect on you", .mediaRank("shows"))
                        link("Movies", icon: "film", detail: "Your rating, predicted, effect on you", .mediaRank("movies"))
                        link("Games", icon: "gamecontroller", detail: "Your rating, predicted, effect on you", .mediaRank("games"))
                    }
                }
                .padding(16)
                .reportPage(pdf: "Rankings")
            }
            .refreshable { refreshes += 1 }
        }
        .navigationTitle("Rankings")
        .navigationBarTitleDisplayMode(.inline)
    }

    /// by value (EntityRoute), like every push in the Report stack: view pushes misroute later value links
    private func link(_ label: String, icon: String, detail: String, _ route: EntityRoute) -> some View {
        NavigationLink(value: route) {
            CardLine(chevron: true) {
                Label(label, systemImage: icon).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text)
                Muted(text: detail)
            }
        }
        .buttonStyle(.plain)
    }
}

/// Every title of a kind by a criteria: overall (your rating, else predicted), your rating, predicted, or the effect
/// on your goal outcomes (most helpful / most harmful / largest). The AI summary on top is for the whole page.
/// My rating has an Order row: highest first, or Model vs me (largest gap between my rating and the model's held-out
/// score for that title, fitted without my rating).
struct MediaRankView: View {
    @EnvironmentObject var store: Store
    let kind: String   // shows | movies | games
    @State private var sort = "overall"
    @State private var rank = "helpful"
    @State private var order = "rating"   // My rating: "rating" (highest first) or "gap" (model vs me)
    @State private var data: [String: Any] = [:]
    @State private var error: String?
    @State private var refreshes = 0
    @State private var open: EffectTarget?
    @State private var query = ""
    @State private var all: [[String: Any]] = []   // searching: every title in this order (the list loads the top 100)
    @State private var allKey = ""                 // the order `all` was loaded for

    private var noun: String { kind == "games" ? "games" : kind == "movies" ? "movies" : "shows" }

    var body: some View {
        ZStack {
            Theme.page.ignoresSafeArea()
            ScrollView {
                LazyVStack(spacing: 14) {
                    RankSummaryCard(kind: kind, reload: refreshes,
                                    starters: ["Where does my taste differ most from the model?", "What's the best one I haven't \(kind == "games" ? "played" : "seen")?"])
                    Picker("Sort", selection: $sort) {
                        Text("Overall").tag("overall")
                        Text("My rating").tag("rating")
                        Text("Predicted").tag("predicted")
                        Text("Effect on me").tag("outcome")
                    }
                    .pickerStyle(.segmented)
                    if sort == "rating" {
                        PickerRow(label: "Order", selection: $order,
                                  options: [("rating", "Highest first"), ("gap", "Model vs me")])
                    }
                    if sort == "outcome" {
                        PickerRow(label: "Rank", selection: $rank,
                                  options: [("helpful", "Most helpful"), ("harmful", "Most harmful"), ("largest", "Largest effect")])
                        if ((data["with_effect"] as? NSNumber)?.intValue ?? 0) == 0 {
                            Muted(text: "No title has an effect yet: neither its genres nor \(kind == "games" ? "playing games" : "watching") in general has enough logged days (5). They follow in overall order.")
                        }
                        if let sh = sharedEffect {
                            Muted(text: "Every title has the same effect for now (\(sh)): no genre has enough logged days yet, so each gets what \(kind == "games" ? "playing games" : "watching") in general does. They follow in overall order; what it helps and hurts is in the card below.")
                        }
                    }
                    if let error { Muted(text: error) }
                    if !query.isEmpty {
                        // every title of the kind in this order, not only the top 100 the list shows; its rank kept
                        Card(title: "Search") {
                            let hits = searchHits
                            if allKey != apiKey { HStack { ProgressView(); Muted(text: "Searching all \(noun)…") } }
                            else if hits.isEmpty { Muted(text: "No match for '\(query)' among \(all.count) \(noun).") }
                            ForEach(Array(hits.prefix(80)), id: \.offset) { i, x in row(i + 1, x) }
                        }
                    } else {
                    Card(title: "Ranking", intro: data["formula"] as? String) {
                        let items = data["items"] as? [[String: Any]] ?? []
                        if items.isEmpty { Muted(text: "Nothing to rank for this yet.") }
                        ForEach(Array(items.enumerated()), id: \.offset) { i, x in row(i + 1, x) }
                    }
                    }
                    if sort == "outcome", let gs = data["effect_groups"] as? [[String: Any]], !gs.isEmpty {
                        EffectGroupsCard(groups: gs)
                    }
                }
                .padding(16)
            }
            .refreshable { refreshes += 1; await load() }
        }
        .navigationTitle(kind.capitalized)
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: "Search \(noun): name, year, genre")
        .task(id: "\(sort)|\(rank)|\(order)") { await load() }
        .task(id: query.isEmpty ? "" : apiKey) { if !query.isEmpty && allKey != apiKey { await loadAll() } }
        .pushPage(item: $open) { .effect($0) }
    }

    private func num(_ x: [String: Any], _ k: String) -> Double? { (x[k] as? NSNumber)?.doubleValue }

    private func row(_ n: Int, _ x: [String: Any]) -> some View {
        let name = x["name"] as? String ?? "?"
        let effect = num(x, "effect")
        return Button {
            if effect != nil, let id = x["id"] as? String { open = EffectTarget(kind: kind == "games" ? "game" : "film", key: id, title: name) }
        } label: {
            CardLine {
                HStack(alignment: .top) {
                    Text("\(n)").font(.system(size: 14, weight: .semibold).monospacedDigit()).foregroundStyle(Theme.muted)
                        .frame(width: 28, alignment: .trailing)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(name).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text)
                            if x["consumed"] as? Bool == true {
                                Text(kind == "games" ? "played" : "seen").font(.caption2.weight(.semibold)).foregroundStyle(Theme.muted)
                                    .padding(.horizontal, 6).padding(.vertical, 1).background(Theme.line, in: Capsule())
                            }
                        }
                        if let p = x["platforms"] as? [String], !p.isEmpty { PlatformsLabel(platforms: p) }
                        Muted(text: [x["year"] as? String,
                                     num(x, "my_rating").map { String(format: "you %.0f", $0) },
                                     num(x, "predicted").map { String(format: "predicted %.0f", $0) },
                                     (sharedEffect == nil ? effect : nil).map { String(format: "effect %+.4f", $0) + ((x["effect_via"] as? String).map {
                                         " via " + $0.replacingOccurrences(of: " Duration", with: "") } ?? "") },
                                     (sharedEffect == nil ? x["effect_tier"] as? String : nil)].compactMap { $0 }.joined(separator: " · "))
                    }
                    Spacer()
                    Text(value(x)).font(.system(size: 15, weight: .semibold).monospacedDigit())
                        .foregroundStyle(sort == "outcome" && sharedEffect == nil ? ((effect ?? 0) >= 0 ? Theme.good : Color.red) : Theme.text)
                }
            }
        }
        .buttonStyle(.plain)
    }

    private func value(_ x: [String: Any]) -> String {
        if apiSort == "gap" { return num(x, "gap").map { String(format: "%+.0f", $0) } ?? "–" }
        switch sort {
        case "rating": return num(x, "my_rating").map { String(format: "%.0f", $0) } ?? "–"
        case "predicted": return num(x, "predicted").map { String(format: "%.0f", $0) } ?? "–"
        case "outcome" where sharedEffect == nil: return num(x, "effect").map { String(format: "%+.4f", $0) } ?? "–"
        default: return num(x, "overall").map { String(format: "%.0f", $0) } ?? "–"
        }
    }

    /// #128: every listed title carries the same effect through one shared lever (no genre has enough days, so all get
    /// watching / playing in general): one line above the list says so, and rows show the overall score instead of
    /// the same +0.0001 a hundred times. Its text: the effect, the lever, its days and tier.
    private var sharedEffect: String? {
        guard sort == "outcome" else { return nil }
        let items = (data["items"] as? [[String: Any]] ?? []).filter { num($0, "effect") != nil }
        guard items.count > 1, let f = items.first, let v = num(f, "effect") else { return nil }
        let via = f["effect_via"] as? String
        guard items.allSatisfy({ num($0, "effect") == v && ($0["effect_via"] as? String) == via }) else { return nil }
        return [String(format: "%+.4f", v) + (via.map { " via " + $0.replacingOccurrences(of: " Duration", with: "") } ?? ""),
                num(f, "effect_days").map { String(format: "%.0f days", $0) },
                f["effect_tier"] as? String].compactMap { $0 }.joined(separator: ", ")
    }

    /// "gap": my rated titles by |predicted - my rating| (the value shown is predicted minus mine)
    private var apiSort: String { sort == "rating" && order == "gap" ? "gap" : sort }

    private var apiKey: String { "\(apiSort)|\(rank)" }

    /// The titles matching the search, with their place in the whole order.
    private var searchHits: [(offset: Int, element: [String: Any])] {
        Array(all.enumerated()).filter { Self.matches(query, $0.element) }
    }

    static func matches(_ query: String, _ x: [String: Any]) -> Bool {
        var fields: [String?] = [x["name"] as? String, x["year"] as? String]
        for g in (x["genres"] as? [String]) ?? [] { fields.append(g) }
        return SearchMatch.matches(query, fields)
    }

    /// Every title of the kind in the current order (about 1,100 games, 0.5 s), for the search.
    private func loadAll() async {
        let key = apiKey
        guard let d = try? await API(creds: store.creds).rpc("app_rank_media", json: ["p_kind": kind, "p_sort": apiSort, "p_rank": rank, "p_limit": 5000]),
              let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else {
            all = data["items"] as? [[String: Any]] ?? []   // offline: the loaded top 100 at least
            allKey = key
            return
        }
        all = j["items"] as? [[String: Any]] ?? []
        allKey = key
    }

    private func load() async {
        do {
            let d = try await API(creds: store.creds).rpc("app_rank_media", json: ["p_kind": kind, "p_sort": apiSort, "p_rank": rank])
            data = (try JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
            error = nil
        } catch {
            self.error = APIError.describe(error)
        }
    }
}

/// A Rankings media page's AI summary (app-insight 'rank:<kind>'), or the Rankings overview's ('rank:overview'), the
/// same card as the sections' summaries.
struct RankSummaryCard: View {
    @EnvironmentObject var store: Store
    let kind: String   // shows | movies | games | overview
    var reload = 0
    var starters: [String] = []   // the first questions about the whole page
    @State private var ai: [String: Any] = [:]
    @State private var labNames: [String] = []   // the overview's points that cite a lab link to it (fallback by name)

    var body: some View {
        // the shared AI card (AISummaryCard.swift); on the overview each point opens the ranking it is about
        AISummaryCard(headline: ai["headline"] as? String,
                      findings: (ai["insights"] as? [[String: Any]] ?? []).map { AIFinding(json: $0, entity: route($0), lab: lab($0)) },
                      caveats: [ai["caveat"] as? String ?? ""], status: AISummaryCard.Status(listSummary: ai),
                      ask: AIAsk(page: .rank(kind), starters: starters))
            .task(id: reload) { await AISummaryPoll.run(store.creds, ["page": "rank", "list": kind]) { ai = $0 } }
            .task { if kind == "overview", let l = try? await LabAPI.load(store) { labNames = l.tests.map(\.name) } }
    }

    private static let sections: [(String, String)] = [("supplements", "Supplements"), ("food", "Food"), ("habits", "Habits"),
                                                       ("shows", "Shows"), ("movies", "Movies"), ("games", "Games")]

    /// The ranking a point is about: the AI's 'section' (app-insight, 2026-12-06), else the section it names first
    /// ("Supplements: ..."); a media ranking's own points stay on their page.
    private func route(_ x: [String: Any]) -> EntityRoute? {
        guard kind == "overview" else { return nil }
        var key = x["section"] as? String
        if key == nil {
            let t = ((x["text"] as? String ?? "") + " " + (x["title"] as? String ?? "")).lowercased()
            var best: (String, String.Index)?
            for s in Self.sections.map(\.0) {
                if let r = t.range(of: s), best == nil || r.lowerBound < best!.1 { best = (s, r.lowerBound) }
            }
            key = best?.0
        }
        guard let k = key, let title = Self.sections.first(where: { $0.0 == k })?.1 else { return nil }
        return ["shows", "movies", "games"].contains(k) ? .mediaRank(k) : .recs(section: k, title: title)
    }

    /// A lab test the point cites: the AI's 'lab', else the first lab test named in it (Vitamin D, LDL Cholesterol...).
    private func lab(_ x: [String: Any]) -> String? {
        if let l = x["lab"] as? String, !l.isEmpty { return l }
        guard kind == "overview" else { return nil }
        let t = (x["text"] as? String ?? "") + " " + (x["title"] as? String ?? "")
        return labNames.first { n in
            let s = n.replacingOccurrences(of: " Cholesterol", with: "")
            guard s.count >= 3 else { return false }
            return t.range(of: "\\b" + NSRegularExpression.escapedPattern(for: s) + "\\b", options: .regularExpression) != nil
        }
    }
}

/// A game's platforms, small ("PS5 · Switch · PC"), when its row has them (media.game platforms; optional).
struct PlatformsLabel: View {
    let platforms: [String]

    var body: some View {
        Text(platforms.prefix(4).joined(separator: " · ")).font(.caption2.weight(.medium)).foregroundStyle(Theme.muted)
            .lineLimit(1)
            .padding(.horizontal, 6).padding(.vertical, 1)
            .overlay(Capsule().stroke(Theme.line))
    }
}

/// A labeled menu picker row (label left, choice right), for a page's second and later choices so segmented controls
/// don't stack (the user, 2026-12-02).
struct PickerRow: View {
    let label: String
    @Binding var selection: String
    let options: [(String, String)]   // (tag, title)

    var body: some View {
        HStack {
            Text(label).font(.system(size: 14)).foregroundStyle(Theme.muted)
            Spacer()
            Picker(label, selection: $selection) {
                ForEach(options, id: \.0) { o in Text(o.1).tag(o.0) }
            }
            .pickerStyle(.menu)
            .labelsHidden()   // in a List a menu Picker also shows its title: "Show  Show  Everything"
        }
    }
}
