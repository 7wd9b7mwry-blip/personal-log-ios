import SwiftUI

/// What I watched on Stremio, to rate (public.app_watched / app_rate): movies seen most of the way and shows paused two
/// weeks come up to rate (0-100, Criticker's scale), shows still going can be rated early. A rating goes to Trakt
/// from the PC (scripts/trakt_worker.py; its first connection code shows here) and to Criticker by one tap (it has no
/// API). The tab is For you: the AI's overall picks, then a report per kind (shows, movies, games: their AI picks and
/// overall ranking); my ratings are under More (RatingsView), titles to rate a chore (MediaToRateView). Live lists (Couchmoney's lists on my Trakt account, Trakt's own
/// recommendations, Steam's More like this for games), with IMDb / Rotten Tomatoes / Steam review % and the effect on
/// me. Search (Stremio's catalog, Steam's store search) shows where any title sits in those lists, and rates it.
struct WatchedView: View {
    @EnvironmentObject var store: Store
    var embedded = false   // pushed in the Report tab's stack (Recommendations), not a tab of its own
    @State private var data: [String: Any] = [:]
    @State private var rating: Title?
    @State private var ai: [String: [String: Any]] = [:]   // the AI picks per For you list (app-insight "watched:<list>")
    @State private var query = ""
    @State private var results: [Title] = []
    @State private var looking: Title?
    @Environment(\.openURL) private var openURL
    @State private var error: String?
    @State private var reports: [[String: Any]] = []   // the other kinds' reports (public.app_recs_reports)
    @State private var loads = 0   // bumped by each load, so the across-kinds card reloads with the page
    @State private var coop = "all"   // the Games ranking's filter: all / couch co-op / online co-op
    @State private var mediaSort = "overall"   // a kind's ranking: overall / predicted (my score) / outcome (effect on me)
    @State private var mediaRank = "helpful"   // the effect sort: most helpful / most harmful / largest effect
    @State private var movieShow = "all"   // the Movies report: all / in theaters now (app_watched 'theaters')
    @State private var includeSeen = false   // in theaters: titles I rated or watched are hidden unless this is on
    @State private var effects: [String: EffectInfo] = [:]   // title id -> its effect badge (app_entity_badges film / game)
    @State private var effectOpen: EffectTarget?
    @State private var listQuery = ""   // a kind's report: its own search (every title of the kind, app_media_search)
    @State private var listHits: [Title] = []
    @State private var listHitsFor = ""   // "<list>|<query>" the hits are for

    struct Title: Identifiable {
        let id: String
        let name: String
        let kind: String
        let year: String?
        let state: String?
        let score: Int?
        let dismissed: Bool
        let trakt: Bool
        let traktError: String?
        let predicted: Int?
        let neighbours: Int?
        let genres: [String]
        let rank: Int?
        let why: String?
        let imdbRating: Double?
        let rtCritics: Int?
        let rtAudience: Int?
        let reviewPct: Double?
        let effect: Double?
        let combined: Int?
        let parts: [String: Int]
        let hours: Double?
        let hoursNote: String?   // games: what the hours hold ("co-op", "PlayStation + Steam"; request #160)
        let reviews: Int?        // games: Steam's review count (SteamSpy's, else the store's)
        let modelNote: String?   // games: "no Steam reviews yet" / predicted score pulled toward my average (#162)
        let progress: Double?
        let lastWatched: String?
        let modes: [String]   // games: how it's played, from Steam's tags (media.game_modes)
        let longShot: Bool    // Labs 'rec_lists' bounded: predicted under the calibrated cut-off, or no prediction (#171)
        let listNote: String? // on the first item: what share of the titles above Long shots may miss
        let tier: String?     // in theaters: likely / possible / best guess (chance I'd rate it 70+, calibrated)
        let likePct: Int?     // in theaters: that chance, 0-100
        let seen: Bool        // in theaters: rated or watched already
        let platforms: [String]   // games: where it plays ("PS5", "Switch", "PC"), when the catalog has it (optional)
        let searchGroup: String?  // a search hit: ranked (in the list) / below (past the top 200) / rated
        let batch: Bool           // a Labs 'media_active_rate' Rate-a-few slot: rated with p_source 'active_rate' (#2037)

        init(_ j: [String: Any]) {
            id = j["imdb"] as? String ?? UUID().uuidString
            name = j["name"] as? String ?? "?"
            kind = j["kind"] as? String ?? "movie"
            year = j["year"] as? String
            state = j["state"] as? String
            score = j["score"] as? Int
            dismissed = j["dismissed"] as? Bool ?? false
            trakt = j["trakt"] as? Bool ?? false
            traktError = j["trakt_error"] as? String
            predicted = j["predicted"] as? Int
            neighbours = j["neighbours"] as? Int
            genres = j["genres"] as? [String] ?? []
            rank = j["rank"] as? Int
            why = j["why"] as? String
            imdbRating = (j["imdb_rating"] as? NSNumber)?.doubleValue ?? Double(j["imdbRating"] as? String ?? "")
            rtCritics = j["rt_critics"] as? Int
            rtAudience = j["rt_audience"] as? Int
            reviewPct = (j["review_pct"] as? NSNumber)?.doubleValue
            effect = (j["effect"] as? NSNumber)?.doubleValue
            combined = (j["combined"] as? NSNumber)?.intValue
            parts = (j["parts"] as? [String: Any] ?? [:]).compactMapValues { ($0 as? NSNumber)?.intValue }
            hours = (j["hours"] as? NSNumber)?.doubleValue
            hoursNote = j["hours_note"] as? String
            batch = j["batch"] as? Bool ?? false
            reviews = (j["reviews"] as? NSNumber)?.intValue
            modelNote = j["model_note"] as? String
            progress = (j["progress"] as? NSNumber)?.doubleValue
            lastWatched = j["last_watched"] as? String
            modes = j["modes"] as? [String] ?? []
            longShot = j["group"] as? String == "long_shot"
            listNote = j["list_note"] as? String
            tier = j["tier"] as? String
            likePct = (j["like_pct"] as? NSNumber)?.intValue
            seen = j["seen"] as? Bool ?? false
            platforms = (j["platforms"] as? [Any] ?? []).compactMap { $0 as? String }
            searchGroup = j["search_group"] as? String
        }

        /// In theaters: "Likely · 73% like it" (the tier and the calibrated chance I'd rate it 70+).
        var tierText: String? {
            guard let tier else { return nil }
            let word: String = tier == "likely" ? "Likely" : tier == "possible" ? "Possible" : "Best guess"
            if let p = likePct { return word + " · \(p)% like it" }
            return word
        }

        /// The game's co-op, for its badge: couch first (local / split screen), else online.
        var coopBadge: String? {
            modes.contains("couch co-op") ? "Couch co-op" : modes.contains("online co-op") ? "Online co-op" : nil
        }

        var isGame: Bool { kind == "game" }
        /// A YouTube video (Labs 'media_youtube_recs'): it opens in YouTube instead of the title sheet.
        var isVideo: Bool { id.hasPrefix("yt:") }
        var youtubeURL: URL? { isVideo ? URL(string: "https://www.youtube.com/watch?v=" + id.dropFirst(3)) : nil }

        var subtitle: String {
            [kind == "series" ? "Show" : isGame ? "Game" : isVideo ? "Video" : "Movie", year].compactMap { $0 }.joined(separator: " · ")
        }

        /// " · 1.2 h" / " · 3.0 h played (co-op)" for the To rate rows. Stremio's watch-time count can stay near 0 when
        /// playback jumped ahead (Primetime: 69 s counted at 54 %), so then it shows the position instead of "0.0 h".
        var timeNote: String {
            if !isGame, (hours ?? 0) < 0.1, let p = progress, p > 0 { return String(format: " · up to %.0f%%", p * 100) }
            guard let h = hours else { return "" }
            return String(format: isGame ? " · %.1f h played" : " · %.1f h", h) + (hoursNote.map { " (\($0))" } ?? "")
        }

        /// What people think, in one line: IMDb, Rotten Tomatoes (critics / audience), Steam review %, effect on me.
        var scores: String {
            var s: [String] = []
            if let r = imdbRating { s.append(String(format: "IMDb %.1f", r)) }
            if let c = rtCritics { s.append("RT \(c)%" + (rtAudience.map { " / \($0)%" } ?? "")) }
            if let p = reviewPct { s.append(String(format: "Steam %.0f%%", p)) }
            else if isGame, let n = reviews, n > 0 { s.append("Steam \(n.formatted(.number.notation(.compactName))) reviews") }
            if let e = effect { s.append(String(format: "on me %+.1f", e)) }
            if let m = modelNote { s.append(m) }
            return s.joined(separator: " · ")
        }

        /// Criticker has no API: its page for the title, found by a search (DuckDuckGo's first hit on criticker.com).
        var critickerURL: URL? {
            let q = "!ducky site:criticker.com \(name) \(year ?? "")"
            return URL(string: "https://duckduckgo.com/?q=" + (q.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""))
        }
    }

    private func list(_ key: String) -> [Title] { (data[key] as? [[String: Any]] ?? []).map(Title.init) }

    var body: some View {
        if embedded { page } else { OwnStack { page } }
    }

    private var page: some View {
        ZStack {
            Theme.page.ignoresSafeArea()
            ScrollView {
                LazyVStack(spacing: 14) {
                    trakt
                    if let error { Muted(text: error) }
                    if !query.isEmpty && !results.isEmpty {
                        Card(title: "Search") {
                            ForEach(results) { t in
                                Button { looking = t } label: {
                                    CardLine {
                                        Text(t.name).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text)
                                        Muted(text: [t.subtitle, t.scores].filter { !$0.isEmpty }.joined(separator: " · "))
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    listSummary("all")
                    aiPicks("all", title: "For you", live: lists.flatMap { $0["items"] as? [[String: Any]] ?? [] })
                    skipCard("all")
                    AcrossKindsCard(version: loads) { t in looking = t }
                    // every kind is a report (2026-12-01, the user: "These should just be reports. And where are
                    // books, podcasts, etc?"): the media lists, then podcasts, books, pick back up, YouTube and music
                    // (a row says when its Labs toggle is off). Habits and Food are in the Rankings report: this page
                    // is for something new; Rankings for the best thing by a criteria
                    Card(title: "Reports") {
                        ForEach(lists.indices, id: \.self) { k in
                            NavigationLink(value: k) {
                                CardLine(chevron: true) {
                                    Label(lists[k]["label"] as? String ?? "?", systemImage: Self.icon(lists[k]["list"] as? String))
                                        .font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text)
                                    Muted(text: "\((lists[k]["items"] as? [Any])?.count ?? 0) ranked · AI picks and questions")
                                }
                            }
                            .buttonStyle(.plain)
                        }
                        ForEach(reports.indices, id: \.self) { k in
                            let r = reports[k]
                            let n = (r["count"] as? NSNumber)?.intValue ?? 0
                            sectionRow(r["section"] as? String ?? "", label: r["label"] as? String ?? "?",
                                       icon: r["icon"] as? String ?? "sparkles",
                                       detail: "\(n) ranked · AI summary" + ((r["lab_on"] as? Bool) == false ? " · off in Labs" : ""))
                        }
                    }
                }
                .reportPage(pdf: embedded ? "Recommendations" : "Media")
            }
            .refreshable { await load() }
        }
        .navigationDestination(for: Int.self) { k in report(k) }
        .searchable(text: $query, prompt: "Any movie, show or game")
        .onSubmit(of: .search) { Task { await search() } }
        .pushPage(item: $looking) { t in .lookup(Carried(id: t.id, value: LookupTarget(title: t) { await load() })) }
        .navigationTitle(embedded ? "Recommendations" : "Media")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .task { await BrainItems.shared.load(store.creds) }
        .sheet(item: $rating, onDismiss: { Task { await load() } }) { t in RateSheet(title: t) }
        .pushPage(item: $effectOpen) { .effect($0) }
    }

    private var lists: [[String: Any]] { data["lists"] as? [[String: Any]] ?? [] }

    private func sectionRow(_ section: String, label: String, icon: String, detail: String) -> some View {
        NavigationLink {
            if section == "supplements_discovery" { SupplementDiscoveryView() }   // New / Changes to current
            else { RecsSectionView(section: section, title: label) }
        } label: {
            CardLine(chevron: true) {
                Label(label, systemImage: icon).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text)
                Muted(text: detail)
            }
        }
        .buttonStyle(.plain)
    }

    static func icon(_ list: String?) -> String {
        switch list {
        case "shows": return "tv"
        case "movies": return "film"
        case "games": return "gamecontroller"
        case "videos": return "play.rectangle"
        default: return "sparkles"
        }
    }

    /// One kind's report: its AI picks (a card each, with its questions), then its overall ranking.
    private func report(_ k: Int) -> some View {
        let l = k < lists.count ? lists[k] : [:]
        let isGames = l["list"] as? String == "games"
        let isMovies = l["list"] as? String == "movies"
        // In theaters (Movies): every movie in theaters now, ranked by the film model's predicted score, each with its
        // Likely / Possible / Best guess label; seen ones hidden unless Include seen is on
        let theaters = isMovies && movieShow == "theaters"
        let theaterData = data["theaters"] as? [String: Any] ?? [:]
        let theaterAll = (theaterData["items"] as? [[String: Any]] ?? []).map(Title.init)
        let items = theaters ? ordered(theaterAll.filter { includeSeen || !$0.seen })
            : ordered((l["items"] as? [[String: Any]] ?? []).map(Title.init)
                .filter { !isGames || coop == "all" || $0.modes.contains(coop) })
        return ZStack {
            Theme.page.ignoresSafeArea()
            ScrollView {
                LazyVStack(spacing: 14) {
                    kindAsk(l)   // the AI summary first, in the same bubble as the questions
                    aiPicks(l["list"] as? String ?? "films", title: "AI picks", live: l["items"] as? [[String: Any]] ?? [])
                    skipCard(l["list"] as? String ?? "films")
                    crossCard(l["list"] as? String ?? "")
                    // co-op for two, its own list (request #233): the Play filter below stays the raw store tags
                    if isGames { PlayTogetherCard { t in looking = t } }
                    if l["list"] as? String != "videos" {
                        // one segmented control; the other choices are menu rows (the user, 2026-12-02: "prefer not
                        // stacking these")
                        Picker("Sort", selection: $mediaSort) {
                            Text("Best pick").tag("overall")
                            Text("My predicted").tag("predicted")
                            Text("Effect on me").tag("outcome")
                        }
                        .pickerStyle(.segmented)
                        if mediaSort == "outcome" {
                            PickerRow(label: "Rank", selection: $mediaRank,
                                      options: [("helpful", "Most helpful"), ("harmful", "Most harmful"), ("largest", "Largest effect")])
                        }
                    }
                    if isGames {
                        PickerRow(label: "Play", selection: $coop,
                                  options: [("all", "All"), ("couch co-op", "Couch co-op"), ("online co-op", "Online co-op")])
                    }
                    if isMovies {
                        PickerRow(label: "Show", selection: $movieShow,
                                  options: [("all", "All"), ("theaters", "In theaters")])
                        if theaters { Toggle("Include seen", isOn: $includeSeen).font(.system(size: 14)) }
                    }
                    if l["list"] as? String != "videos" {
                        if mediaSort == "outcome" && !items.contains(where: { $0.effect != nil }) {
                            Muted(text: "No title has an effect estimate yet: the genre sessions need about 4 weeks of history before the analysis estimates them.")
                        }
                    }
                    if !listQuery.isEmpty {
                        listSearch(l["list"] as? String ?? "", local: theaters ? theaterAll : nil,
                                   videos: (l["items"] as? [[String: Any]] ?? []).map(Title.init))
                    } else {
                    Card(title: theaters ? "In theaters" : "Ranking", intro: theaters
                         ? (theaterData["note"] as? String ?? "Movies in theaters now, by my predicted score.")
                         : l["list"] as? String == "videos"
                         ? "0-100: how much of that channel's videos you finish, and how close it is to the videos you finished. Tap one to open it in YouTube."
                         : "Pick score 0-100: where similar-taste lists put it (45%), my predicted score (45%), its effect on my key markers (10%), over the parts each title has. Tap one for the breakdown; hold one you've seen to rate it.") {
                        ForEach(mediaSort == "overall" ? items.filter { !$0.longShot } : items) { t in rankRow(t) }
                        if theaters && items.isEmpty {
                            Muted(text: theaterAll.isEmpty ? "The list of movies in theaters hasn't been fetched yet (the PC's media pass, daily)."
                                  : "All \(theaterAll.count) movies in theaters are ones you've seen: turn on Include seen.")
                        }
                        if mediaSort == "overall", let note = items.first?.listNote { Muted(text: note).padding(.top, 4) }
                    }
                    // Labs 'rec_lists' bounded misses (#171): titles under the cut-off, or with no predicted score
                    if mediaSort == "overall", items.contains(where: { $0.longShot }) {
                        Card(title: "Long shots", intro: "Predicted under the line where misses stay rare, or no predicted score yet. Same order as above.") {
                            ForEach(items.filter { $0.longShot }) { t in rankRow(t) }
                        }
                    }
                    }
                }
                .reportPage(pdf: l["label"] as? String ?? "Recommendations")
            }
            .refreshable { await load() }
        }
        .navigationTitle(l["label"] as? String ?? "")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $listQuery, prompt: "Search all \((l["label"] as? String ?? "titles").lowercased())")
        .task(id: (l["list"] as? String ?? "") + "|" + listQuery) { await searchList(l["list"] as? String ?? "", theaters: theaters) }
        .onDisappear { listQuery = "" }
    }

    /// A kind's report: questions about the whole kind (its list with scores and reasons, the AI picks, my ratings),
    /// YouTube's on its Recommendations section.
    @ViewBuilder private func kindAsk(_ l: [String: Any]) -> some View {
        let list = l["list"] as? String ?? "films"
        if list == "videos" {
            RecsSummaryCard(section: "youtube", reload: loads)   // YouTube's summary is its Recommendations section's
        } else {
            listSummary(list)
        }
    }

    /// A For you list's AI summary (app-insight "watched:<list>": headline, findings, caveat; the picks are their own
    /// card below) in the shared AI card, with the questions about the whole list.
    private func listSummary(_ list: String) -> some View {
        let a = ai[list] ?? [:]
        return AISummaryCard(headline: a["headline"] as? String,
                             findings: (a["insights"] as? [[String: Any]] ?? []).map { AIFinding(json: $0) },
                             caveats: [a["caveat"] as? String ?? ""],
                             status: Self.writing(a) && ((a["headline"] as? String) ?? "").isEmpty
                                 ? .working("The AI is writing the summary…") : AISummaryCard.Status(listSummary: a),
                             ask: AIAsk(page: .watched(list), starters: a["questions"] as? [String] ?? []))
    }

    /// The list's AI answer is queued or being written (app-insight), so its summary shows a spinner, not a button.
    static func writing(_ j: [String: Any]?) -> Bool {
        j?["queued"] as? Bool == true || j?["pending"] as? Bool == true
    }

    /// A kind's search results: every title of the kind (the ranked ones with their rank, then the ones below the top
    /// 200 and the ones I rated: app_media_search), in theaters or YouTube the loaded list. Never empty: a row says
    /// there's no match.
    @ViewBuilder private func listSearch(_ list: String, local: [Title]?, videos: [Title]) -> some View {
        let server = local == nil && list != "videos"
        let hits: [Title] = server ? listHits : (local ?? videos).filter { Self.matches(listQuery, $0) }
        let waiting = server && listHitsFor != list + "|" + listQuery
        let noun = list == "games" ? "game" : list == "shows" ? "show" : "movie"
        Card(title: "Search", intro: server ? "Every \(noun) the lists hold, and the ones you rated." : nil) {
            if waiting {
                HStack { ProgressView(); Muted(text: "Searching…") }
            } else if hits.isEmpty {
                Muted(text: "No match for '\(listQuery)'.")
            }
            if !waiting { ForEach(hits) { t in rankRow(t) } }
        }
    }

    static func matches(_ q: String, _ t: Title) -> Bool {
        var fields: [String?] = [t.name, t.year]
        for g in t.genres { fields.append(g) }
        for p in t.platforms { fields.append(p) }
        return SearchMatch.matches(q, fields)
    }

    /// The kind's search on the server (after a pause in typing): every title, not only the 200 the list loads.
    private func searchList(_ list: String, theaters: Bool) async {
        let q = listQuery.trimmingCharacters(in: .whitespaces)
        let key = list + "|" + listQuery
        guard !q.isEmpty, !theaters, ["shows", "movies", "games"].contains(list) else { return }
        try? await Task.sleep(nanoseconds: 300_000_000)
        if Task.isCancelled { return }
        var hits: [Title]
        if let d = try? await API(creds: store.creds).rpc("app_media_search", json: ["p_list": list, "p_q": q]),
           let rows = try? JSONSerialization.jsonObject(with: d) as? [[String: Any]] {
            hits = rows.map(Title.init)
        } else {   // offline: the loaded list at least
            let l = lists.first { $0["list"] as? String == list } ?? [:]
            hits = (l["items"] as? [[String: Any]] ?? []).map(Title.init).filter { Self.matches(q, $0) }
        }
        if Task.isCancelled { return }
        listHits = hits
        listHitsFor = key
    }

    /// A kind's ranking in the chosen order: overall (as ranked), my predicted score, or the effect on me (titles
    /// without one after, in their overall order).
    private func ordered(_ items: [Title]) -> [Title] {
        switch mediaSort {
        case "predicted": return items.sorted { ($0.predicted ?? -1, -($0.rank ?? 0)) > ($1.predicted ?? -1, -($1.rank ?? 0)) }
        case "outcome":   // titles without an effect after the rest, in their overall order
            let key: (Title) -> Double = { t in
                guard let e = t.effect else { return -.infinity }
                return self.mediaRank == "harmful" ? -e : self.mediaRank == "largest" ? abs(e) : e
            }
            return items.sorted { (key($0), -($0.rank ?? 0)) > (key($1), -($1.rank ?? 0)) }
        default: return items
        }
    }

    @ViewBuilder private var trakt: some View {
        let t = data["trakt"] as? [String: Any] ?? [:]
        if let code = t["user_code"] as? String, (t["connected"] as? Bool) != true {
            Card(title: "Connect Trakt", intro: "Ratings go to Trakt once it's connected. The code changes every 10 minutes; pull to refresh.") {
                Link(destination: URL(string: t["url"] as? String ?? "https://trakt.tv/activate")!) {
                    Label("Enter \(code) at trakt.tv/activate", systemImage: "link")
                }
            }
        }
    }

    /// The AI's picks from the ranked lists, made on the PC like the report's pages (once per daily report): the
    /// a card per pick, ranked, with its own questions (skipCard: what to skip, right after them).
    /// The picks keep the AI's words but take their scores from the live ranking (`live`): the AI wrote them at the
    /// daily report, and a refit since (new ratings, the game model) moves the overall; ordered by that live overall.
    @ViewBuilder private func aiPicks(_ list: String, title: String, live: [[String: Any]] = []) -> some View {
        let ai = self.ai[list] ?? [:]
        let picks = Self.livePicks(ai["picks"] as? [[String: Any]] ?? [], live)
        if !picks.isEmpty {
            ForEach(Array(picks.enumerated()), id: \.offset) { i, p in pickCard(list, i + 1, p) }
        } else if ai["queued"] as? Bool == true || ai["pending"] as? Bool == true {
            Card(title: title) { HStack { ProgressView(); Muted(text: "The AI is picking from your lists…") } }
        }
    }

    static func livePicks(_ picks: [[String: Any]], _ live: [[String: Any]]) -> [[String: Any]] {
        var now: [String: [String: Any]] = [:]
        for j in live { if let id = j["imdb"] as? String, now[id] == nil { now[id] = j } }
        let merged: [[String: Any]] = picks.map { p in
            guard let id = p["imdb"] as? String, var j = now[id] else { return p }
            j["why"] = p["why"]
            j["questions"] = p["questions"]
            return j
        }
        return merged.sorted { (($0["combined"] as? Int) ?? -1) > (($1["combined"] as? Int) ?? -1) }
    }

    /// Labs: titles like what I rated high in the other kind (app_watched 'cross', when the lab is on).
    @ViewBuilder private func crossCard(_ list: String) -> some View {
        let cross = data["cross"] as? [String: Any] ?? [:]
        let (key, kind, title, intro): (String, String?, String, String) = switch list {
        case "games": ("games_like_films", nil, "Like your movies and shows", "Games closest to the movies and shows you rated high, on the traits both share.")
        case "movies": ("films_like_games", "movie", "Like your games", "Movies closest to the games you rated high, on the traits both share.")
        case "shows": ("films_like_games", "series", "Like your games", "Shows closest to the games you rated high, on the traits both share.")
        default: ("", nil, "", "")
        }
        let items = (cross[key] as? [[String: Any]] ?? []).filter { kind == nil || $0["kind"] as? String == kind }.prefix(8)
        if !items.isEmpty {
            Card(title: title, intro: intro + " Labs.") {
                ForEach(Array(items.enumerated()), id: \.offset) { _, j in
                    let t = Title(j)
                    Button { looking = t } label: {
                        CardLine {
                            Text(t.name).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text)
                            Muted(text: [j["why"] as? String, t.predicted.map { "predicted \($0)" }]
                                    .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    /// What the AI says to skip of the list's high ranks: after the AI picks, before the ranked list.
    @ViewBuilder private func skipCard(_ list: String) -> some View {
        let avoid = (self.ai[list] ?? [:])["avoid"] as? [[String: Any]] ?? []
        if !avoid.isEmpty {
            Card(title: "Skip", intro: "Ranked high, but likely not for me.") {
                ForEach(Array(avoid.enumerated()), id: \.offset) { _, p in
                    CardLine {
                        Text(p["name"] as? String ?? "?").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text)
                        Muted(text: p["why"] as? String ?? "")
                    }
                }
            }
        }
    }

    private func pickCard(_ list: String, _ n: Int, _ p: [String: Any]) -> some View {
        let t = Title(p)
        return Card {
            Button { looking = t } label: {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("\(n). \(t.name)").font(.system(size: 16, weight: .semibold)).foregroundStyle(Theme.text)
                        Muted(text: t.subtitle)
                    }
                    Spacer()
                    if let c = t.combined {
                        VStack(alignment: .trailing, spacing: 0) {
                            Text("\(c)").font(.title3.monospacedDigit().weight(.semibold)).foregroundStyle(Theme.text)
                            Text("pick").font(.caption2).foregroundStyle(Theme.muted)   // the pick score (lists + predicted + effect); Rankings' "overall" is rating-or-predicted
                        }
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Text(p["why"] as? String ?? "").font(.system(size: 14)).foregroundStyle(Theme.text)
                .fixedSize(horizontal: false, vertical: true).padding(.top, 4)
            HStack(spacing: 14) {
                Button("Details") { looking = t }
                Button("Seen it: rate") { rating = t }
            }
            .font(.system(size: 13, weight: .medium)).tint(Theme.accent).buttonStyle(.borderless).padding(.top, 6)
            SectionAsk(page: .watched(list), section: ISection(type: "pick", title: t.name, followups: p["questions"] as? [String] ?? []))
        }
    }

    private func rankRow(_ t: Title) -> some View {
        Button { if let u = t.youtubeURL { openURL(u) } else { looking = t } } label: {
            CardLine {
                HStack(alignment: .top) {
                    Text(t.rank.map { "\($0)" } ?? "–").font(.system(size: 14, weight: .semibold).monospacedDigit()).foregroundStyle(Theme.muted)
                        .frame(width: 28, alignment: .trailing)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(t.name).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text)
                            if let e = effects[t.id], e.badge, e.leans == "helps" || e.leans == "hurts" { EffectBadge(info: e) }
                            if t.seen {
                                Text("seen").font(.caption2.weight(.semibold)).foregroundStyle(Theme.muted)
                                    .padding(.horizontal, 6).padding(.vertical, 1).background(Theme.line, in: Capsule())
                            }
                            if let b = t.coopBadge {
                                Text(b).font(.caption2.weight(.semibold)).foregroundStyle(Theme.accent)
                                    .padding(.horizontal, 6).padding(.vertical, 1)
                                    .background(Theme.accent.opacity(0.15), in: Capsule())
                            }
                        }
                        Muted(text: ([t.year].compactMap { $0 } + t.genres.prefix(3)).joined(separator: " · "))
                        if !t.platforms.isEmpty { PlatformsLabel(platforms: t.platforms) }
                        BrainBadge(keys: [t.id])   // the EEG while I watched / played it, when I have
                        if let tier = t.tier {   // in theaters: the calibrated chance I'd rate it 70+
                            Pill(text: t.tierText ?? tier, kind: tier == "likely" ? .good : tier == "possible" ? .info : .warn)
                        }
                        if !t.scores.isEmpty { Text(t.scores).font(.caption2).foregroundStyle(Theme.muted) }
                        if let w = t.why { Text(w).font(.caption2).foregroundStyle(Theme.muted.opacity(0.8)).lineLimit(2) }
                    }
                    Spacer()
                    if let c = t.combined {
                        VStack(alignment: .trailing, spacing: 0) {
                            Text("\(c)").font(.title3.monospacedDigit().weight(.semibold)).foregroundStyle(Theme.text)
                            Text("pick").font(.caption2).foregroundStyle(Theme.muted)   // the pick score (lists + predicted + effect); Rankings' "overall" is rating-or-predicted
                        }
                    } else if t.tier != nil, let p = t.predicted {   // in theaters: the film model's predicted score
                        VStack(alignment: .trailing, spacing: 0) {
                            Text("\(p)").font(.title3.monospacedDigit().weight(.semibold)).foregroundStyle(Theme.text)
                            Text("predicted").font(.caption2).foregroundStyle(Theme.muted)
                        }
                    }
                }
            }
        }
        .buttonStyle(.plain)
        .contextMenu {
            if !t.isVideo { Button("Seen it: rate", systemImage: "star") { rating = t } }
            if effects[t.id] != nil {
                Button("What it does for me", systemImage: "heart.text.square") {
                    effectOpen = EffectTarget(kind: t.isGame ? "game" : "film", key: t.id, title: t.name)
                }
            }
        }
    }

    /// Stremio's catalog (movies, shows) and Steam's store search (games), no keys.
    private func search() async {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty, let enc = q.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else { return }
        var out: [Title] = []
        for kind in ["movie", "series"] {
            if let u = URL(string: "https://v3-cinemeta.strem.io/catalog/\(kind)/top/search=\(enc).json"),
               let resp = try? await URLSession.shared.data(from: u),
               let j = try? JSONSerialization.jsonObject(with: resp.0) as? [String: Any] {
                for m in (j["metas"] as? [[String: Any]] ?? []).prefix(6) {
                    var x = m
                    x["imdb"] = m["imdb_id"] ?? m["id"]
                    x["kind"] = kind
                    x["year"] = (m["releaseInfo"] as? String).map { String($0.prefix(4)) }
                    out.append(Title(x))
                }
            }
        }
        if let qq = q.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
           let u = URL(string: "https://store.steampowered.com/api/storesearch/?term=\(qq)&cc=us&l=en"),
           let resp = try? await URLSession.shared.data(from: u),
           let j = try? JSONSerialization.jsonObject(with: resp.0) as? [String: Any] {
            for g in (j["items"] as? [[String: Any]] ?? []).prefix(5) {
                out.append(Title(["imdb": "steam:\(g["id"] ?? "")", "name": g["name"] ?? "?", "kind": "game"]))
            }
        }
        results = out
    }

    private func load() async {
        do {
            let d = try await API(creds: store.creds).rpc("app_watched")
            data = (try JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
            error = nil
        } catch {
            self.error = APIError.describe(error)
        }
        if let d = try? await API(creds: store.creds).rpc("app_recs_reports"),
           let j = try? JSONSerialization.jsonObject(with: d) as? [[String: Any]] {
            reports = j
        }
        loads += 1
        effects = (await EffectInfo.load(store, kind: "film")).merging(await EffectInfo.load(store, kind: "game")) { a, _ in a }
        // the AI picks for each list: made on the PC after each daily report (asked for here if they're missing)
        for list in ["all", "shows", "movies", "games"] {
            if let d = try? await API(creds: store.creds).function("app-insight", json: ["page": "watched", "list": list], timeout: 30),
               let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
                ai[list] = j
            }
        }
    }
}

struct RateSheet: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    let title: WatchedView.Title
    @State private var score: Double = 70
    @State private var error: String?
    @State private var saving = false

    var body: some View {
        OwnStack {
            Form {
                Section {
                    Text("\(Int(score))").font(.system(size: 56, weight: .bold).monospacedDigit()).frame(maxWidth: .infinity)
                    Slider(value: $score, in: 0...100, step: 1)
                    HStack {
                        ForEach([20, 40, 60, 75, 90], id: \.self) { v in
                            Button("\(v)") { score = Double(v) }.buttonStyle(.bordered)
                        }
                    }
                } footer: { Text(title.isGame ? "0-100. Game ratings steer the game list." : "0-100, Criticker's scale. Trakt gets it as 1-10.") }
                Section {
                    Button {
                        Task { await save(dismissing: false) }
                    } label: { Label("Save", systemImage: "checkmark") }
                    if !title.isGame {
                        Button {
                            Task {
                                if await save(dismissing: false), let u = title.critickerURL { openURL(u) }
                            }
                        } label: { Label("Save and rate on Criticker", systemImage: "arrow.up.right.square") }
                    }
                    Button("Not rating this one") { Task { await save(dismissing: true) } }
                        .foregroundStyle(.secondary)
                    if title.score != nil || title.dismissed {
                        Button("Take the rating back", role: .destructive) { Task { await remove() } }
                    }
                }
                if let error { Text(error).font(.footnote).foregroundStyle(.red) }
            }
            .navigationTitle(title.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .onAppear { if let s = title.score ?? title.predicted { score = Double(s) } }
        }
        .presentationDetents([.medium, .large])
    }

    @discardableResult
    private func save(dismissing skip: Bool) async -> Bool {
        saving = true
        defer { saving = false }
        var args: [String: Any] = ["p_imdb": title.id, "p_name": title.name, "p_kind": title.kind]
        if let y = title.year { args["p_year"] = y }
        if skip { args["p_dismiss"] = true } else { args["p_score"] = Int(score) }
        if title.batch { args["p_source"] = "active_rate" }   // only the batch slot's rating is a blind re-rate (#2037)
        do {
            _ = try await API(creds: store.creds).rpc("app_rate", json: args)
            dismiss()
            return true
        } catch {
            self.error = APIError.describe(error)
            return false
        }
    }

    private func remove() async {
        do {
            _ = try await API(creds: store.creds).rpc("app_rate", json: ["p_imdb": title.id, "p_delete": true])
            dismiss()
        } catch {
            self.error = APIError.describe(error)
        }
    }
}

/// One title from a list or the search: where it sits in every list, my rating, what people think, rate it.
/// What a title's page needs: the title and its list's reload once it's rated there.
struct LookupTarget {
    let title: WatchedView.Title
    let rated: () async -> Void
}

struct LookupSheet: View {
    @EnvironmentObject var store: Store
    let title: WatchedView.Title
    let rated: () async -> Void   // the list it came from reloads after a rating
    @State private var rating: WatchedView.Title?
    @State private var info: [String: Any] = [:]
    @State private var meta: [String: Any] = [:]
    @State private var error: String?

    private var predictedHow: String {
        title.isGame ? "from Steam's voted tags, players' reviews and Wikipedia, fitted to my game ratings and play time."
                     : "from what Rotten Tomatoes audience and critic reviews, Trakt comments, Wikipedia and the description say it's like, its genres and IMDb rating, fitted to my ratings."
    }

    var body: some View {
        List {
            Section {
                Text(title.subtitle).foregroundStyle(.secondary)
                if !title.scores.isEmpty { Text(title.scores) }
                if title.imdbRating == nil, let r = meta["imdbRating"] as? String, !r.isEmpty { Text("IMDb \(r)") }
                if let g = meta["genres"] as? [String], !g.isEmpty { Text(g.joined(separator: " · ")).font(.caption) }
                if let d = meta["description"] as? String { Text(d).font(.caption).foregroundStyle(.secondary) }
                if let f = info["film"] as? [String: Any], let rt = f["rt_critics"] as? Int {
                    Text("Rotten Tomatoes \(rt)%" + ((f["rt_audience"] as? Int).map { ", audience \($0)%" } ?? ""))
                }
                if let g = info["game"] as? [String: Any],
                   let h = (g["total_h"] as? NSNumber ?? g["playtime_h"] as? NSNumber)?.doubleValue {
                    // the hours the game was on, all players and platforms, as Watched > To rate and Games (#160)
                    Text(String(format: "Played %.1f h", h) + ((g["hours_note"] as? String).map { " (\($0))" } ?? ""))
                }
                if let g = info["game"] as? [String: Any], let m = g["model_note"] as? String {
                    Text(m.prefix(1).uppercased() + m.dropFirst()).font(.caption).foregroundStyle(.secondary)
                }
            }
            Section("Brain") {
                // the Muse EEG while I watched / played it (public.app_brain_items; video ids are "yt:<id>")
                BrainLine(keys: [title.id])
            }
            // trophies / achievements / episodes / film scenes with the EEG per stretch (public.app_title_moments)
            MomentsSection(keys: [title.id])
            TitleAttributesSection(ref: title.id)   // media.title_attr in the shared vocabulary
            if (info["scoring"] as? Bool) == true && overall == nil {
                Section {
                    HStack { ProgressView(); Text("Scoring this title on the PC: a minute or two.").foregroundStyle(.secondary) }
                }
            }
            if let c = overall {
                Section {
                    Text("Pick score for you: \(c)").font(.headline)
                    let names = ["discovery": "Where similar-taste lists put it", "model": "My predicted score",
                                 "effect": "Effect on my key markers"]
                    ForEach(["discovery", "model", "effect"], id: \.self) { k in
                        HStack {
                            Text(names[k] ?? k)
                            Spacer()
                            Text(parts[k].map { "\($0)" } ?? "–").monospacedDigit().foregroundStyle(.secondary)
                        }
                    }
                    if let c = predictedContext { Text(c).font(.caption).foregroundStyle(.secondary) }
                } footer: { Text("My predicted score: " + predictedHow) }
            }
            if overall == nil, let p = predicted {   // the predicted score alone, when there's no overall
                Section {
                    Text("Predicted for you: \(p)").font(.headline)
                    if let c = predictedContext { Text(c).font(.caption).foregroundStyle(.secondary) }
                } footer: { Text("Made " + predictedHow) }
            }
            Section("In your lists") {
                let ranks = info["ranks"] as? [[String: Any]] ?? []
                if ranks.isEmpty {
                    Text("Not on any list: Couchmoney, Trakt and Steam don't rank it for you.").foregroundStyle(.secondary)
                }
                ForEach(ranks.indices, id: \.self) { k in
                    VStack(alignment: .leading, spacing: 2) {
                        Text("#\(ranks[k]["rank"] as? Int ?? 0) of \(ranks[k]["of"] as? Int ?? 0) in \(label(ranks[k]))")
                        // what of mine put it there (related / Steam lists: "Like Review, Silicon Valley, ...")
                        if let w = ranks[k]["why"] as? String, !w.isEmpty {
                            Text(w).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            Section {
                if let r = info["rating"] as? [String: Any], let s = r["score"] as? Int {
                    Text("You rated it \(s)")
                }
                Button { rating = title } label: { Label("Rate it", systemImage: "star") }
            }
            if let error { Text(error).font(.footnote).foregroundStyle(.red) }
        }
        .navigationTitle(title.name)
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .task { await BrainItems.shared.load(store.creds) }
        .sheet(item: $rating, onDismiss: { Task { await load(); await rated() } }) { t in RateSheet(title: t) }
    }

    private var overall: Int? { (info["combined"] as? NSNumber)?.intValue ?? title.combined }

    private var parts: [String: Int] {
        let p = (info["parts"] as? [String: Any] ?? [:]).compactMapValues { ($0 as? NSNumber)?.intValue }
        return p.isEmpty ? title.parts : p
    }

    /// Where the prediction lands among the unrated titles of its kind, and the range my ratings fall in around a
    /// prediction like it (8 in 10 of my rated titles, held-out): predictions are squeezed toward my average, so a
    /// favourite reads "82" but "top 1 %" (media.predicted_context).
    private var predictedContext: String? {
        guard let c = info["predicted_context"] as? [String: Any], let top = (c["top_pct"] as? NSNumber)?.intValue,
              let of = (c["of"] as? NSNumber)?.intValue, of > 0 else { return nil }
        let noun = ["movie": "movies", "series": "shows", "game": "games"][c["kind"] as? String ?? ""] ?? "titles"
        var s = top <= 50 ? "Top \(top)% of \(of) \(noun) I haven't rated" : "Bottom \(101 - top)% of \(of) \(noun) I haven't rated"
        if let lo = (c["lo"] as? NSNumber)?.intValue, let hi = (c["hi"] as? NSNumber)?.intValue {
            s += " · I'd likely rate it \(lo)-\(hi) (8 in 10 of my ratings land in a range like this)"
        }
        return s
    }

    private var predicted: Int? {
        (info["film"] as? [String: Any])?["predicted"] as? Int ?? (info["game"] as? [String: Any])?["predicted"] as? Int
            ?? title.predicted
    }

    private func label(_ r: [String: Any]) -> String {
        let source = r["source"] as? String ?? "", list = r["list"] as? String ?? ""
        switch source {
        case "couchmoney": return list
        case "trakt": return "Trakt \(list)"
        case "related": return "related to my favourite \(list)"
        case "steam": return list == "upcoming" ? "upcoming games" : "Steam games"
        default: return list
        }
    }

    private func lookup() async {
        do {
            let d = try await API(creds: store.creds).rpc("app_title_lookup", json: ["p_imdb": title.id])
            info = (try JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
        } catch {
            self.error = APIError.describe(error)
        }
    }

    private func load() async {
        await lookup()
        // not scored yet (a search result the PC hasn't seen): ask the PC, then look again while the sheet is open
        if !title.isGame && (info["film"] as? [String: Any]) == nil && error == nil {
            _ = try? await API(creds: store.creds).rpc("app_title_score", json: ["p_imdb": title.id, "p_kind": title.kind,
                                                                                 "p_name": title.name])
            for _ in 0..<15 {
                try? await Task.sleep(nanoseconds: 20_000_000_000)
                if Task.isCancelled { return }
                await lookup()
                if overall != nil && (info["scoring"] as? Bool) != true { break }
            }
        }
        // what it is (Stremio's catalog, no key), for titles the PC hasn't looked up
        if !title.isGame, let u = URL(string: "https://v3-cinemeta.strem.io/meta/\(title.kind)/\(title.id).json"),
           let resp = try? await URLSession.shared.data(from: u),
           let j = try? JSONSerialization.jsonObject(with: resp.0) as? [String: Any] {
            meta = j["meta"] as? [String: Any] ?? [:]
        }
    }
}

/// My ratings (More tab): everything rated, newest first; tap one to change or take it back. Whether it reached Trakt.
struct RatingsView: View {
    var embedded = false   // pushed from More: the More stack's bar, not a second one
    @EnvironmentObject var store: Store
    @State private var titles: [WatchedView.Title] = []
    @State private var rating: WatchedView.Title?
    @State private var error: String?
    @State private var query = ""

    var body: some View {
        RootStack(embedded: embedded) {
            List {
                if let error { Text(error).font(.footnote).foregroundStyle(.red) }
                if titles.isEmpty { Muted(text: "No ratings yet.") }
                else if !query.isEmpty && !titles.contains(where: { WatchedView.matches(query, $0) }) {
                    Muted(text: "No match for '\(query)'.")
                }
                // by kind, best first; skipped ones at the end of each
                ForEach(["series", "movie", "game"], id: \.self) { kind in
                    let label = ["series": "Shows", "movie": "Movies", "game": "Games"][kind] ?? kind
                    let ts = titles.filter { $0.kind == kind && WatchedView.matches(query, $0) }
                        .sorted { ($0.dismissed ? -1 : $0.score ?? 0) > ($1.dismissed ? -1 : $1.score ?? 0) }
                    if !ts.isEmpty {
                        Section("\(label) (\(ts.filter { !$0.dismissed }.count))") {
                            ForEach(ts) { t in
                        Button { rating = t } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(t.name).font(.subheadline.weight(.semibold))
                                    Text(t.subtitle).font(.caption).foregroundStyle(.secondary)
                                    BrainBadge(keys: [t.id])
                                }
                                Spacer()
                                if t.dismissed {
                                    Text("Skipped").font(.caption).foregroundStyle(.secondary)
                                } else {
                                    if t.traktError != nil {
                                        Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange).font(.caption)
                                    } else if t.trakt {
                                        Image(systemName: "checkmark.circle").foregroundStyle(.green).font(.caption)
                                    }
                                    Text("\(t.score ?? 0)").font(.title3.monospacedDigit().weight(.semibold))
                                }
                            }
                        }
                        .buttonStyle(.plain)
                            }
                        }
                    }
                }
                Text("Personal Log uses Trakt but is not endorsed or certified by Trakt.")
                    .font(.caption2).foregroundStyle(.secondary).listRowBackground(Color.clear)
            }
            .navigationTitle("Ratings")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, prompt: "Search your ratings")
            .refreshable { await load() }
            .task { await load() }
            .task { await BrainItems.shared.load(store.creds) }
            .sheet(item: $rating, onDismiss: { Task { await load() } }) { t in RateSheet(title: t) }
        }
    }

    private func load() async {
        do {
            let d = try await API(creds: store.creds).rpc("app_ratings")   // #2323: the rated rows only (app_watched ~420 KB)
            let j = (try JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
            titles = (j["rated"] as? [[String: Any]] ?? []).map(WatchedView.Title.init)
            error = nil
        } catch {
            self.error = APIError.describe(error)
        }
    }
}

/// Media to rate (from the Chores tab): what I've watched (Stremio) or played (Steam, 2 h+) and not rated, a batch at
/// a time; rating or skipping one brings the next in.
struct MediaToRateView: View {
    @EnvironmentObject var store: Store
    @State private var titles: [WatchedView.Title] = []
    @State private var rating: WatchedView.Title?
    static let batch = 10

    var body: some View {
        List {
            if titles.isEmpty { Muted(text: "Nothing to rate.") }
            Section {
                ForEach(titles.prefix(Self.batch)) { t in
                    Button { rating = t } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(t.name).font(.subheadline.weight(.semibold))
                                Text(t.subtitle + t.timeNote
                                     + (t.state == "done" ? "" : " · still going"))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text("Rate").font(.caption.weight(.semibold)).foregroundStyle(.tint)
                        }
                    }
                    .buttonStyle(.plain)
                }
            } footer: {
                if titles.count > Self.batch { Text("\(titles.count - Self.batch) more after these.") }
            }
        }
        .navigationTitle("Media to rate")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await load() }
        .task { await load() }
        .sheet(item: $rating, onDismiss: { Task { await load() } }) { t in RateSheet(title: t) }
    }

    /// the to-rate titles only (app_media_to_rate, #2323: app_watched was ~422 KB for the Tasks badge)
    static func titles(_ store: Store) async -> [WatchedView.Title] {
        guard let d = try? await API(creds: store.creds).rpc("app_media_to_rate"),
              let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return [] }
        return (j["titles"] as? [[String: Any]] ?? []).map(WatchedView.Title.init)
    }

    private func load() async { titles = await Self.titles(store) }
}

/// A row in a card: a hairline above it, like CardRow, for rows that are their own button or link.
struct CardLine<Content: View>: View {
    var chevron = false
    @ViewBuilder var content: Content

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 3) { content }.frame(maxWidth: .infinity, alignment: .leading)
            if chevron { Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.muted.opacity(0.6)) }
        }
        .padding(.vertical, 9)
        .overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: 1) }
        .contentShape(Rectangle())
    }
}

/// Labs 'recs_unified' (public.app_recommendations): the top picks of every kind in one card, each with why: movies,
/// shows, games (the combined rankings), YouTube (Labs 'media_youtube_recs'), podcasts (Labs 'media_podcast_recs',
/// scripts/podcast_recs.py) and the books / audiobooks I started and left (Apple Books, Audible). Hidden while the lab
/// is off. A movie, show or game opens its title sheet; a video or podcast opens in its app.
struct AcrossKindsCard: View {
    @EnvironmentObject var store: Store
    @Environment(\.openURL) private var openURL
    var version = 0
    var open: (WatchedView.Title) -> Void
    @State private var sections: [[String: Any]] = []

    var body: some View {
        Group {
            if sections.contains(where: { !(($0["items"] as? [Any]) ?? []).isEmpty }) {
                Card(title: "Across kinds", intro: "The top picks of each kind, and what you started and left") {
                    ForEach(sections.indices, id: \.self) { k in
                        let items = sections[k]["items"] as? [[String: Any]] ?? []
                        if !items.isEmpty {
                            Label(sections[k]["label"] as? String ?? "?", systemImage: Self.icon(sections[k]["kind"] as? String))
                                .font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.muted)
                                .padding(.top, k == 0 ? 0 : 8).padding(.bottom, 2)
                            ForEach(items.indices, id: \.self) { i in row(items[i]) }
                        }
                    }
                }
            }
        }
        .task(id: version) { await load() }
    }

    static func icon(_ kind: String?) -> String {
        switch kind {
        case "series": return "tv"
        case "movie": return "film"
        case "game": return "gamecontroller"
        case "video": return "play.rectangle"
        case "podcast": return "mic"
        case "book": return "book"
        default: return "sparkles"
        }
    }

    private func row(_ j: [String: Any]) -> some View {
        let t = WatchedView.Title(j)
        let url = (j["url"] as? String).flatMap(URL.init(string:))
        let sub = [j["channel"] as? String, t.year, (t.combined).map { "\($0)" }].compactMap { $0 }.joined(separator: " · ")
        return Button {
            if let url { openURL(url) } else if ["movie", "series", "game"].contains(t.kind) { open(t) }
        } label: {
            CardLine {
                Text(t.name).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(2)
                if !sub.isEmpty { Muted(text: sub) }
                if let why = t.why, !why.isEmpty { Muted(text: why).lineLimit(2) }
            }
        }
        .buttonStyle(.plain)
    }

    private func load() async {
        guard let d = try? await API(creds: store.creds).rpc("app_recommendations"),
              let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return }
        sections = (j["enabled"] as? Bool ?? false) ? (j["sections"] as? [[String: Any]] ?? []) : []
    }
}
