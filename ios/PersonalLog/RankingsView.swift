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
                    RankSummaryCard(kind: "overview", reload: refreshes)
                    Card(title: "Rankings", intro: "The best thing for a criteria: what helps your goal outcomes, what's best value, how good a title is for you. Already done, watched or played included.") {
                        link("Habits", icon: "figure.walk", detail: "Chores and choices by their effect · by outcome and type") {
                            RecsSectionView(section: "habits", title: "Habits")
                        }
                        link("Food", icon: "fork.knife", detail: "By research + your data, research, your data, then cost and calories or protein per $") {
                            RecsSectionView(section: "food", title: "Food")
                        }
                        link("Supplements", icon: "pills", detail: "Research, your data, both combined, cost and effect per $") {
                            RecsSectionView(section: "supplements", title: "Supplements")
                        }
                        link("Shows", icon: "tv", detail: "Your rating, predicted, effect on you") { MediaRankView(kind: "shows") }
                        link("Movies", icon: "film", detail: "Your rating, predicted, effect on you") { MediaRankView(kind: "movies") }
                        link("Games", icon: "gamecontroller", detail: "Your rating, predicted, effect on you") { MediaRankView(kind: "games") }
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

    private func link<D: View>(_ label: String, icon: String, detail: String, @ViewBuilder _ dest: @escaping () -> D) -> some View {
        NavigationLink { dest() } label: {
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

    var body: some View {
        ZStack {
            Theme.page.ignoresSafeArea()
            ScrollView {
                LazyVStack(spacing: 14) {
                    RankSummaryCard(kind: kind, reload: refreshes)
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
                    }
                    if let error { Muted(text: error) }
                    Card(title: "Ranking", intro: data["formula"] as? String) {
                        let items = data["items"] as? [[String: Any]] ?? []
                        if items.isEmpty { Muted(text: "Nothing to rank for this yet.") }
                        ForEach(Array(items.enumerated()), id: \.offset) { i, x in row(i + 1, x) }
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
        .task(id: "\(sort)|\(rank)|\(order)") { await load() }
        .sheet(item: $open) { t in EntityEffectSheet(target: t) }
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
                        Muted(text: [x["year"] as? String,
                                     num(x, "my_rating").map { String(format: "you %.0f", $0) },
                                     num(x, "predicted").map { String(format: "predicted %.0f", $0) },
                                     effect.map { String(format: "effect %+.4f", $0) + ((x["effect_via"] as? String).map {
                                         " via " + $0.replacingOccurrences(of: " Duration", with: "") } ?? "") },
                                     (x["effect_tier"] as? String).map { $0 == "best guess" ? "best guess" : $0 }].compactMap { $0 }.joined(separator: " · "))
                    }
                    Spacer()
                    Text(value(x)).font(.system(size: 15, weight: .semibold).monospacedDigit())
                        .foregroundStyle(sort == "outcome" ? ((effect ?? 0) >= 0 ? Theme.good : Color.red) : Theme.text)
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
        case "outcome": return num(x, "effect").map { String(format: "%+.4f", $0) } ?? "–"
        default: return num(x, "overall").map { String(format: "%.0f", $0) } ?? "–"
        }
    }

    /// "gap": my rated titles by |predicted - my rating| (the value shown is predicted minus mine)
    private var apiSort: String { sort == "rating" && order == "gap" ? "gap" : sort }

    private func load() async {
        do {
            let d = try await API(creds: store.creds).rpc("app_rank_media", json: ["p_kind": kind, "p_sort": apiSort, "p_rank": rank])
            data = (try JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// A Rankings media page's AI summary (app-insight 'rank:<kind>'), or the Rankings overview's ('rank:overview'), the
/// same card as the sections' summaries.
struct RankSummaryCard: View {
    @EnvironmentObject var store: Store
    let kind: String   // shows | movies | games | overview
    var reload = 0
    @State private var ai: [String: Any] = [:]

    var body: some View {
        Group {
            if let h = ai["headline"] as? String, !h.isEmpty {
                Card(title: "AI summary") {
                    Text(h).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text).fixedSize(horizontal: false, vertical: true)
                    ForEach(Array((ai["insights"] as? [[String: Any]] ?? []).enumerated()), id: \.offset) { _, x in
                        CardLine {
                            HStack(alignment: .firstTextBaseline) {
                                Text(x["title"] as? String ?? "").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text)
                                Spacer()
                                if let c = x["confidence"] as? String { Pill(text: c, kind: c == "strong" ? .good : c == "moderate" ? .info : .warn) }
                            }
                            Text(x["text"] as? String ?? "").font(.system(size: 13)).foregroundStyle(Theme.sub).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    if let c = ai["caveat"] as? String, !c.isEmpty { Muted(text: c).padding(.top, 6) }
                }
            } else if ai["queued"] as? Bool == true || ai["pending"] as? Bool == true {
                Card(title: "AI summary") { HStack { ProgressView(); Muted(text: "The AI is reading the rankings…") } }
            } else {
                // a Group with no child view never runs its .task, so the summary was never fetched: keep a view here
                Color.clear.frame(height: 0)
            }
        }
        .task(id: reload) { await AISummaryPoll.run(store.creds, ["page": "rank", "list": kind]) { ai = $0 } }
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
        }
    }
}
