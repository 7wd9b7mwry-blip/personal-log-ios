import Charts
import SwiftUI

/// The Report tab: the daily overview across its three reports (written on the PC each morning, scripts/news_daily.py),
/// then the reports themselves: Analysis (patterns and relationships in my own data, with its focused reports),
/// Recommendations (something new to watch, play, read or hear), Rankings (the best thing for a criteria: habits,
/// food, every title of a kind) and Daily News (a page per topic and its own overview).
struct ReportView: View {
    @EnvironmentObject var store: Store
    @State private var path = NavigationPath()
    @State private var news: [String: Any] = [:]

    var body: some View {
        NavigationStack(path: $path) {
            ZStack {
                Theme.page.ignoresSafeArea()
                ScrollView {
                    LazyVStack(spacing: 14) {
                        DailyOverview(page: NewsData(news).page("daily"), reportDate: store.reportDate,
                                      newsHeadline: NewsData(news).page("news:all")?.headline)
                        PredictionsCard(compact: true)   // only when a forecast is at its alert level
                        CoverageReportCard()   // only when a wearable / sensor had a gap yesterday (CoverageView.swift)
                    }
                    .reportPage(pdf: "Report")
                }
                .refreshable { await load() }
            }
            .navigationTitle("Report")
            .navigationBarTitleDisplayMode(.inline)
            // Report > Medical's lab card opens these by value (LabResultsView.swift, UrineTrends.swift)
            .navigationDestination(for: LabResultsPage.self) { _ in LabResultsView().trackScreen("Report/labs") }
            .navigationDestination(for: UrinePage.self) { _ in UrineView().trackScreen("Report/urine") }
            .navigationDestination(for: LabTestPage.self) { p in LabTestDetailView(name: p.name) }
            .navigationDestination(for: UrinePadPage.self) { p in UrinePadDetailView(key: p.key) }
            .navigationDestination(for: EntityRoute.self) { $0.destination.trackScreen("Report/" + usageKey($0)) }   // a metric's own page (MetricView), by value
            .navigationDestination(for: Route.self) { route in
                Group {
                    switch route {
                    case .analysis: AnalysisView()
                    case .recommendations: WatchedView(embedded: true)
                    case .rankings: RankingsView()
                    case .weekChanges: WeekChangesView()
                    case .sleep: SleepView()
                    case .news: NewsView(data: NewsData(news), reload: load)
                    case let .newsTopic(p): NewsTopicView(data: NewsData(news), page: p, reload: load)
                    default:
                        ZStack {
                            Theme.page.ignoresSafeArea()
                            if let r = store.report {
                                switch route {
                                case let .metric(id): MetricView(r: r, id: id)
                                case let .pair(lever, target): PairView(r: r, lever: lever, target: target)
                                case let .suggestion(t): SuggestionView(r: r, t: t)
                                case .browse: BrowseView(r: r)
                                case let .entity(g): EntityView(r: r, g: g)
                                case let .focus(f): FocusReportView(r: r, focus: f)
                                case let .causal(f): CausalMapView(report: f)
                                default: EmptyView()
                                }
                            }
                        }
                    }
                }
                .trackScreen("Report/" + usageKey(route))   // which pushed pages are read (#590)
            }
            .task { await load(); if store.report == nil { await store.refreshReport() } }
        }
        .pushRoutes($path)   // detail pages pushed by value (pushPage, #252)
        // the AI's inline links (pdb://m/<id>, pdb://p/<lever>/<target>) open those pages
        .environment(\.openURL, OpenURLAction { url in
            if let route = Route(url: url) { path.append(route); return .handled }
            return .systemAction
        })
    }

    private func load() async {
        if let d = try? await API(creds: store.creds).rpc("app_news"),
           let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
            news = j
        }
    }
}

/// The analysis: the latest report to browse, styled like the email: the AI's picks, summary and key metrics first,
/// each opening into its chart, drivers and relationships, and each of those into the evidence and the two metrics
/// side by side.
struct AnalysisView: View {
    @EnvironmentObject var store: Store
    @State private var loading = false

    var body: some View {
        ZStack {
            Theme.page.ignoresSafeArea()
            if let r = store.report {
                VStack(spacing: 0) {
                    if let e = store.reportError {
                        UnsyncedNote(text: "Saved on this phone\(store.reportDate.map { " (report of \($0))" } ?? "") · not synced", detail: e)
                            .padding(.horizontal, 16).padding(.vertical, 6)
                    }
                    ReportHome(r: r)
                }
            } else {
                VStack(spacing: 12) {
                    if loading { ProgressView() }
                    Muted(text: store.reportError ?? (store.reportDate != nil
                          ? "The browsable version starts with the next report."
                          : "It downloads when connected."))
                }
                .padding(32)
            }
        }
        .navigationTitle(store.reportDate.map { "Analysis · \($0)" } ?? "Analysis")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { Task { loading = true; await store.refreshReport(); loading = false } } label: {
                    if loading { ProgressView() } else { Image(systemName: "arrow.clockwise") }
                }
            }
        }
        .task { loading = true; await store.refreshReport(); loading = false }
    }
}

/// AI text with its links ([label](m:123), [label](p:1:2)) as tappable words.
struct LinkedText: View {
    /// The text with any links reduced to their labels.
    static func plain(_ s: String) -> String {
        s.replacingOccurrences(of: #"\[([^\]]+)\]\((m|p):[\d:]+\)"#, with: "$1", options: .regularExpression)
    }

    let text: String
    var size: CGFloat = 14
    var weight: Font.Weight = .regular

    var body: some View {
        let md = text.replacingOccurrences(of: #"\]\(m:(\d+)\)"#, with: "](pdb://m/$1)", options: .regularExpression)
            .replacingOccurrences(of: #"\]\(p:(\d+):(\d+)\)"#, with: "](pdb://p/$1/$2)", options: .regularExpression)
        let attr = (try? AttributedString(markdown: md, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
        Text(attr).font(.system(size: size, weight: weight)).foregroundStyle(Theme.text).tint(Theme.accent)
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct ReportHome: View {
    @EnvironmentObject var store: Store
    let r: ReportData

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 14) {
                // AI first (the user: "Let's start with AI summaries at top")
                // with the questions about the whole analysis (its findings, AI look, key metrics; the PC looks up the rest)
                InsightCard(page: .home, auto: true,
                            starters: ["What's most worth acting on this week?", "What changed most lately, and why?"])
                WeekChangesCard()   // the week vs the 4 weeks before (WeekChanges.swift, public.app_week_changes)
                PredictionsCard()   // risk forecasts (Predictions.swift, public.app_predictions)
                FocusListCard()
                Card(title: "Your key metrics", intro: "Tap one for its chart, what drives it and everything related.") {
                    ForEach(r.keyMetrics) { k in CardRow(route: .metric(k.id)) { KeyRow(r: r, k: k) } }
                }
                if !r.tries.isEmpty {
                    Card(title: "Try this", intro: "From effect estimates that hold other factors equal. Ideas to test, not proof.") {
                        if let ceil = r.tryPRealCeiling {
                            Muted(text: "Every outcome here reads at most \(Int((ceil * 100).rounded()))% likely real: none beats chance yet. Leads ranked by size, not findings.")
                                .padding(.bottom, 6)
                        }
                        ForEach(r.tries.prefix(8)) { t in CardRow(route: .suggestion(t)) { TryRow(r: r, t: t) } }
                        if r.tries.count > 8 { Muted(text: "Strongest 8 of \(r.tries.count).").padding(.top, 6) }
                    }
                }
                // Sleep in one place (#118): the top 3 timing levers before bed stay here, all of them with tonight's
                // sleep and the predictions on the Sleep screen (SleepView.swift)
                SleepLinkCard(r: r)
                // the Muse moved to its own section (the user, 2026-12-06): a pointer to the Cognition report
                if let cog = store.focusReports.first(where: { $0.panel == "cognition" }) {
                    Card(title: "Brain") {
                        CardRow(route: .focus(cog)) {
                            Text("EEG, brain checks and attention are in the \(cog.title) report")
                                .font(.system(size: 14)).foregroundStyle(Theme.text)
                        }
                    }
                }
                Card(title: "Explore") {
                    CardRow(route: .causal(nil)) {
                        Text("Causal map: what moves what, interactive").font(.system(size: 14)).foregroundStyle(Theme.text)
                    }
                    CardRow(route: .browse) {
                        Text("All metrics by entity, and every relationship").font(.system(size: 14)).foregroundStyle(Theme.text)
                    }
                }
                if let rv = r.review, !rv.sections.isEmpty { ReviewCard(review: rv) }
            }
            .reportPage(pdf: "Analysis")
        }
        .refreshable { await store.refreshReport() }
        .task { store.prefetch(r.keyMetrics.map { Route.metric($0.id) } + r.timing.prefix(10).map { Route.metric($0.target) }) }
    }

    /// " · <note>" when the row has one (implausibly large, clock time, the amount; #143), else ""
    static func note(_ t: RTiming) -> String {
        guard let n = t.note, !n.isEmpty else { return "" }
        return " · " + n
    }

    static func span(_ t: RTiming) -> String {
        let lo = ((t.span_from ?? 0) * 2).rounded() / 2, hi = ((t.span_to ?? 0) * 2).rounded() / 2
        return "\(Fmt.amount(lo))–\(Fmt.amount(hi)) h before bed"
    }
}

/// The AI's look at a page (app-insight): on the overview it is made once per report; elsewhere a stored one shows,
/// or a button asks for one. It loads the answer and shows it in the shared AISummaryCard (AISummaryCard.swift): each
/// idea a finding card with its rows to open, "Worth opening" rows as finding cards with their mini chart, then the
/// questions about the whole page.
struct InsightCard: View {
    @EnvironmentObject var store: Store
    let page: InsightPage
    var auto = true   // asks for the answer when the page opens (usually prepared ahead already)
    var starters: [String] = []   // suggested first questions about the whole page
    @State private var insight: Insight?
    @State private var loading = false
    @State private var error: String?
    @State private var checked = false

    var body: some View {
        let i: Insight? = insight.flatMap { !loading || $0.unsynced == true ? $0 : nil }   // hidden while a fresh one is written
        let refresh: (() -> Void)? = insight != nil && !loading ? { Task { await load(cachedOnly: false, refresh: true) } } : nil
        var note: (text: String, detail: String?)? = nil
        if let i, i.unsynced == true {
            note = ("Saved on this phone\(i.cached_at.flatMap(ChoreTime.instant).map { ", written " + $0.formatted(date: .abbreviated, time: .shortened) } ?? "") · not synced",
                    i.syncError ?? error)
        }
        return AISummaryCard(headline: i?.headline, notes: i?.insights ?? [], findings: i.map { findingsOf($0) } ?? [],
                             caveats: i?.caveats ?? [], status: status(shown: i != nil), onRefresh: refresh,
                             ask: AIAsk(page: page, starters: starters), unsynced: note)
            .task(id: page) { await load(cachedOnly: !auto) }
    }

    private func status(shown: Bool) -> AISummaryCard.Status {
        if loading {
            return .working(page == .home && !store.focusReports.isEmpty
                ? "Writing the perspective reports first, then this overview from them… (a few minutes)"
                : "Looking through your data… (up to a minute)")
        }
        if shown { return .ready }
        if let error { return .failed(error, retry: { Task { await load(cachedOnly: false) } }) }
        return checked ? .idle(start: { Task { await load(cachedOnly: false) } }) : .ready
    }

    /// Each idea (its type as the tag, title, reasoning, the trends / relationships to open, its own questions); a
    /// page without ideas: its "worth opening" rows, each a finding with its mini chart.
    private func findingsOf(_ i: Insight) -> [AIFinding] {
        let secs = i.sections ?? []
        if secs.isEmpty {
            return (i.look_at ?? []).map { l in AIFinding(title: l.title ?? "", text: l.why, chart: l) }
        }
        return secs.map { sec in
            AIFinding(title: sec.title, tag: sec.label,
                      tagKind: sec.type == "test" ? .good : sec.type == "watch" || sec.type == "hypothesis" ? .warn : .info,
                      text: sec.reason, looks: sec.items, from: sec.from, ask: sec)
        }
    }

    /// Shows the answer and prepares the AI answers of the pages it points to.
    private func show(_ i: Insight) {
        insight = i
        store.prefetch(((i.sections ?? []).flatMap(\.items) + (i.look_at ?? [])).compactMap(\.route))
    }

    /// An AI look from before follow-up questions existed is being rewritten (the server queued it): the new one replaces
    /// it when stored, about half a minute later.
    private func swapInRewrite(of old: Insight) async {
        for _ in 0..<40 {
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard let n = try? await store.insight(page, cachedOnly: true), n.ready else { continue }
            if n.cached_at != old.cached_at { show(n); return }
        }
    }

    /// Shows a stored answer; otherwise (or when asked) queues one and waits for it: the PC's Claude Code worker
    /// takes about half a minute.
    private func load(cachedOnly: Bool, refresh: Bool = false) async {
        defer { loading = false; checked = true }
        // the copy saved on the phone at once (marked not synced), replaced when the server answers
        if insight == nil, let c = store.cachedInsight(page) { insight = c }
        do {
            error = nil
            var i = try await store.insight(page, cachedOnly: cachedOnly, refresh: refresh)
            if i.ready {
                show(i)
                if i.upgrading == true { await swapInRewrite(of: i) }
                return
            }
            if cachedOnly && i.pending != true {
                if let e = i.error { error = "The last attempt failed: \(e.prefix(160))" }
                return
            }
            loading = true
            for _ in 0..<60 {   // up to 4 minutes
                try await Task.sleep(nanoseconds: 4_000_000_000)
                i = try await store.insight(page, cachedOnly: true)
                if i.ready { show(i); return }
                if i.pending != true {
                    error = i.error.map { "It failed: \($0.prefix(160))" } ?? "No answer: is the PC (HA logger) running?"
                    return
                }
            }
            error = i.pending == true
                ? "Queued: the PC may be off. It makes this when it's back on (it stays queued for a day); check back later."
                : "Still not done: the PC (HA logger) may be off. Try again later."
        } catch is CancellationError {
        } catch {
            self.error = APIError.describe(error)
        }
    }
}

/// One AI item: the claim, one line on why, and a small chart of it; the whole row opens that page.
struct AILookRow: View {
    @EnvironmentObject var store: Store
    let look: Look
    @Environment(\.entityHere) private var here

    var body: some View {
        let stay = EntityPages.stayOff(look.route, here: here, store.report)
        CardRow(route: stay == nil ? look.route : nil, entity: stay) {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(LinkedText.plain(look.title ?? name)).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(LinkedText.plain(look.why)).font(.system(size: 13)).foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                MiniTrend(look: look)   // sizes itself; nothing at all when there is no series (a lab test)
            }
        }
    }

    private var name: String {
        guard let r = store.report else { return "" }
        if look.kind == "metric", let id = look.id { return r.name(id) }
        if let a = look.lever, let b = look.target { return "\(r.name(a)) → \(r.name(b))" }
        return ""
    }
}

/// Under an AI idea: "Ask about this" opens suggested follow-up questions and a box for your own. Each answer comes
/// with its own follow-ups, and the thread so far goes along as context.
struct SectionAsk: View {
    @EnvironmentObject var store: Store
    let page: InsightPage
    let section: ISection
    var item: String? = nil                     // a supplement's key: its sheet's questions
    var startExpanded = false
    var label = "Ask about this"                // the closed button's words
    var onRemember: (() async -> Void)? = nil   // after a reason from an answer is saved (the sheet reloads its reasons)
    @State private var expanded = false
    @State private var remembered: Set<String> = []
    @State private var rememberError: String?
    @State private var draft = ""
    @State private var thread: [QA] = []
    @FocusState private var focused: Bool

    struct QA: Identifiable {
        let id = UUID()
        let question: String
        var answer: AskAnswer?
        var error: String?
    }

    private var busy: Bool { thread.last.map { $0.answer == nil && $0.error == nil } ?? false }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { withAnimation(.easeInOut(duration: 0.2)) { expanded.toggle() } } label: {
                HStack(spacing: 6) {
                    Image(systemName: "bubble.left.and.bubble.right")
                    Text(expanded ? "Hide questions" : thread.isEmpty ? label : "Questions (\(thread.count))")
                    Spacer()
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                }
                .font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.accent).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.top, 6)
            .task { if startExpanded { expanded = true }; await loadSaved() }
            if expanded {
                ForEach(thread) { qa in qaView(qa) }
                if !busy {
                    let next = thread.last?.answer?.followups ?? (thread.isEmpty ? section.followups ?? [] : [])
                    ForEach(next, id: \.self) { q in
                        Button { ask(q) } label: {
                            HStack(alignment: .top, spacing: 6) {
                                Image(systemName: "arrow.turn.down.right").font(.system(size: 11))
                                Text(q).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                            }
                            .font(.system(size: 13)).foregroundStyle(Theme.accent)
                            .padding(.horizontal, 10).padding(.vertical, 7)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Theme.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                        }
                        .buttonStyle(.plain)
                    }
                }
                HStack(alignment: .bottom, spacing: 8) {
                    TextField("Ask a question about this…", text: $draft, axis: .vertical)
                        .font(.system(size: 14)).lineLimit(1...4)
                        .padding(.horizontal, 10).padding(.vertical, 8)
                        .background(Color.white, in: RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.line))
                        .focused($focused)
                    Button { ask(draft) } label: { Image(systemName: "arrow.up.circle.fill").font(.system(size: 28)) }
                        .buttonStyle(.borderless)   // in a List row too, only this button sends
                        .disabled(busy || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }

    private func qaView(_ qa: QA) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(qa.question).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text)
                .fixedSize(horizontal: false, vertical: true)
            if let a = qa.answer, let text = a.answer {
                if a.unsynced == true { UnsyncedNote(text: "Saved on this phone · not synced", detail: a.syncError) }
                LinkedText(text: text)
                ForEach(a.points ?? [], id: \.self) { p in
                    Text("• " + LinkedText.plain(p)).font(.system(size: 13)).foregroundStyle(Theme.sub)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(a.items ?? [], id: \.self) { l in AILookRow(look: l) }
                ForEach(a.citations ?? [], id: \.self) { c in
                    let t = (c.title ?? "") + (c.year.map { " (\($0))" } ?? "")
                    if let u = c.url { Link(t, destination: u).font(.system(size: 12)) }
                    else { Text(t).font(.system(size: 12)).foregroundStyle(Theme.muted) }
                }
                if let r = a.remember { rememberButton(r) }
            } else if let e = qa.error {
                Muted(text: e)
                if let i = thread.firstIndex(where: { $0.id == qa.id }) {
                    Button { retry(i) } label: {
                        Label("Try again", systemImage: "arrow.clockwise").font(.system(size: 13, weight: .semibold))
                    }
                    .buttonStyle(.borderless).disabled(busy)
                }
            } else {
                HStack(spacing: 8) { ProgressView(); Muted(text: "Thinking… (about half a minute)") }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.9), in: RoundedRectangle(cornerRadius: 8))
    }

    /// "Remember: magnesium, for sleep?" One tap saves the reason (source ai_suggested_confirmed); every later review
    /// and answer about the supplement uses it.
    @ViewBuilder private func rememberButton(_ r: AskAnswer.Remember) -> some View {
        let id = r.key + "|" + r.reason
        if remembered.contains(id) {
            Label("Saved: you take it for \(r.target ?? r.reason)", systemImage: "checkmark.circle.fill")
                .font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.good)
        } else {
            Button {
                Task {
                    var body: [String: Any] = ["p_key": r.key, "p_reason": r.reason, "p_source": "ai_suggested_confirmed"]
                    if let t = r.target { body["p_target"] = t }
                    if let m = r.metrics, !m.isEmpty { body["p_metrics"] = m }
                    do {
                        _ = try await API(creds: store.creds).rpc("app_supplement_reason_save", json: body)
                        remembered.insert(id)
                        rememberError = nil
                        await onRemember?()
                    } catch {
                        rememberError = APIError.describe(error)
                    }
                }
            } label: {
                let name = item != nil && r.key == item ? section.title
                    : r.key.replacingOccurrences(of: "supplement_", with: "").replacingOccurrences(of: "_", with: " ")
                Label("Remember: \(name), for \(r.target ?? r.reason)?", systemImage: "bookmark")
                    .font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.accent)
                    .padding(.horizontal, 10).padding(.vertical, 7)
                    .background(Theme.accent.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
            }
            .buttonStyle(.borderless)
            if let e = rememberError { Muted(text: e) }
        }
    }

    /// The questions already asked on this idea for the current report (leaving the page or closing the app keeps
    /// them): shown again, and one still being answered is waited on again.
    private func loadSaved() async {
        guard thread.isEmpty else { return }
        let saved = await store.asks(page).filter { $0.section == section.title && !($0.question ?? "").isEmpty }
        guard thread.isEmpty, !saved.isEmpty else { return }
        thread = saved.map { s in
            var qa = QA(question: s.question ?? "")
            if let a = s.answer, a.ready { qa.answer = a }
            else if s.pending != true { qa.error = s.error.map { "It failed: \($0.prefix(160))" } ?? "No answer was stored." }
            return qa
        }
        expanded = true
        if let i = thread.indices.last, thread[i].answer == nil, thread[i].error == nil {
            let earlier = thread.dropLast().compactMap { qa in qa.answer?.answer.map { (qa.question, LinkedText.plain($0)) } }
            wait(thread[i].question, earlier: Array(earlier), idx: i, first: nil)
        }
    }

    private func ask(_ q: String) {
        let question = q.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, !busy else { return }
        let earlier = thread.compactMap { qa in qa.answer?.answer.map { (qa.question, LinkedText.plain($0)) } }
        thread.append(QA(question: question))
        draft = ""
        focused = false
        wait(question, earlier: earlier, idx: thread.count - 1, first: false)
    }

    /// "Try again" on a failed question: asks again; the server returns the stored answer when it already has one
    /// (2026-12-10: the phone lost its connection mid-wait while the PC had answered in 45 s).
    private func retry(_ idx: Int) {
        guard thread.indices.contains(idx), !busy else { return }
        let earlier = thread[..<idx].compactMap { qa in qa.answer?.answer.map { (qa.question, LinkedText.plain($0)) } }
        thread[idx].error = nil
        wait(thread[idx].question, earlier: Array(earlier), idx: idx, first: false)
    }

    /// One call, retried through short network drops (lost connection, timeout, offline) for about half a minute.
    private func askRetrying(_ question: String, earlier: [(String, String)], cachedOnly: Bool) async throws -> AskAnswer {
        var tries = 0
        while true {
            do {
                return try await store.ask(page, section: section.title, question: question, thread: earlier,
                                           cachedOnly: cachedOnly, item: item)
            } catch is CancellationError {
                throw CancellationError()
            } catch is URLError where tries < 6 {
                tries += 1
                try await Task.sleep(nanoseconds: 5_000_000_000)
            }
        }
    }

    /// Asks (first: false) or only checks for the stored answer (first: nil, a question asked before), then waits.
    private func wait(_ question: String, earlier: [(String, String)], idx: Int, first: Bool?) {
        Task {
            do {
                var a = try await askRetrying(question, earlier: earlier, cachedOnly: first == nil)
                if first == nil, !a.ready { a.pending = true }
                for _ in 0..<80 where !a.ready {   // up to about 4 minutes
                    if a.queued != true && a.pending != true && a.none != true { break }
                    try await Task.sleep(nanoseconds: 3_000_000_000)
                    a = try await askRetrying(question, earlier: earlier, cachedOnly: true)
                    if !a.ready && a.pending != true && a.error != nil { break }
                }
                if a.ready {
                    thread[idx].answer = a
                    store.prefetch((a.items ?? []).compactMap(\.route))
                } else if a.pending == true || a.queued == true {   // the PC may be off: it stays queued for a day
                    thread[idx].error = "Queued: the PC may be off. It answers when it's back on; the answer shows here then."
                } else {
                    thread[idx].error = a.error.map { "It failed: \($0.prefix(160))" } ?? "No answer: is the PC (HA logger) running?"
                }
            } catch {
                thread[idx].error = APIError.describe(error)
            }
        }
    }
}

/// The questions asked on a page (one section of it; "" = the page in general) in earlier reports, newest first,
/// folded: the current report's thread is in SectionAsk above it (public.app_ask_earlier).
struct EarlierAsks: View {
    @EnvironmentObject var store: Store
    let page: InsightPage
    let section: String
    @State private var asks: [EarlierAsk] = []
    @State private var open = false

    var body: some View {
        Group {
            if !asks.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Button { withAnimation(.easeInOut(duration: 0.2)) { open.toggle() } } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "clock.arrow.circlepath")
                            Text("Earlier questions (\(asks.count))")
                            Spacer()
                            Image(systemName: open ? "chevron.up" : "chevron.down")
                        }
                        .font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.muted).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    if open {
                        ForEach(asks) { a in row(a) }
                    }
                }
                .padding(.top, 8)
            } else {
                Color.clear.frame(height: 0)
            }
        }
        .task(id: page.key + "|" + section) { await load() }
    }

    private func row(_ a: EarlierAsk) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(a.question ?? "").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text)
                .fixedSize(horizontal: false, vertical: true)
            if let d = a.asked_at.flatMap(ChoreTime.instant) {
                Text(d.formatted(date: .abbreviated, time: .shortened)).font(.system(size: 11)).foregroundStyle(Theme.muted)
            }
            if let text = a.answer?.answer { LinkedText(text: text, size: 13) }
            ForEach(a.answer?.points ?? [], id: \.self) { p in
                Text("• " + LinkedText.plain(p)).font(.system(size: 12)).foregroundStyle(Theme.sub)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.9), in: RoundedRectangle(cornerRadius: 8))
    }

    private func load() async {
        guard let d = try? await API(creds: store.creds).rpc("app_ask_earlier", json: ["p_page": page.key, "p_section": section]),
              let rows = try? JSONDecoder().decode([EarlierAsk].self, from: d) else { return }
        asks = rows.filter { !($0.question ?? "").isEmpty && $0.answer?.answer != nil }
    }
}

/// Case- and accent-insensitive search over a row's words ("pokemon" finds "Pokémon", "spiderman" "Spider-Man").
enum SearchMatch {
    static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).lowercased()
            .filter { $0.isLetter || $0.isNumber }
    }

    /// Whether the query (folded) is in any of the fields; an empty query matches everything.
    static func matches(_ query: String, _ fields: [String?]) -> Bool {
        let q = fold(query)
        if q.isEmpty { return true }
        return fields.contains { f in f.map { fold($0).contains(q) } ?? false }
    }
}

/// A small chart beside an AI item: a metric's last 90 days, or a relationship as the outcome's average by fifths of
/// the lever (low to high) over the raw days.
struct MiniTrend: View {
    @EnvironmentObject var store: Store
    let look: Look
    @State private var line: [DayValue] = []
    @State private var bars: [(Int, Double)] = []
    @State private var loaded = false

    var body: some View {
        Group {
            if !bars.isEmpty {
                Chart(bars, id: \.0) { b in BarMark(x: .value("Fifth", b.0), y: .value("Mean", b.1)).foregroundStyle(Theme.accent.opacity(0.7)) }
                    .chartXAxis(.hidden).chartYAxis(.hidden).chartYScale(domain: .automatic(includesZero: false))
                    .frame(width: 76, height: 40)
            } else if !line.isEmpty {
                Sparkline(days: line).frame(width: 76, height: 40)
            } else if !loaded {
                RoundedRectangle(cornerRadius: 4).fill(Theme.line).frame(width: 76, height: 40)
            } else {
                // no series (a lab test has draws, not days): no empty grey box
                Color.clear.frame(width: 0, height: 0)
            }
        }
        .task(id: look) {
            defer { loaded = true }
            if look.kind == "metric", let id = look.id {
                line = Array(((try? await store.metricSeries(id)) ?? []).suffix(90))
            } else if let a = look.lever, let t = look.target, let rows = try? await store.pairDays(lever: a, target: t) {
                let same = rows.compactMap { r in r.1.map { ($0, r.2) } }, prev = rows.compactMap { r in r.3.map { ($0, r.2) } }
                let pts = (same.count >= prev.count ? same : prev).sorted { $0.0 < $1.0 }
                guard pts.count >= 10 else { return }
                bars = (0..<5).map { i in
                    let s = pts[(i * pts.count / 5)..<((i + 1) * pts.count / 5)]
                    return (i, s.map(\.1).reduce(0, +) / Double(max(s.count, 1)))
                }
            }
        }
    }
}

/// The daily review at the bottom of the report: what stands out, what's broken or thin, ideas and next steps.
struct ReviewCard: View {
    let review: RReview

    var body: some View {
        Card(title: "Daily review", intro: "Claude's review of this report and the system behind it. May contain mistakes.") {
            if !review.headline.isEmpty {
                Text(review.headline).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text).padding(.bottom, 4)
            }
            ForEach(review.sections, id: \.self) { sec in
                HStack(spacing: 6) {
                    Pill(text: sec.label, kind: sec.type == "data" ? .warn : sec.type == "next" ? .good : .info)
                    Text(sec.title).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.sub)
                }
                .padding(.top, 10)
                ForEach(sec.items, id: \.self) { i in
                    CardRow {
                        HStack(alignment: .firstTextBaseline) {
                            Text(i.title).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text)
                            Spacer(minLength: 4)
                            if i.status != "new" { Pill(text: i.status, kind: i.status == "fixed" ? .good : .warn) }
                        }
                        Text(i.note).font(.system(size: 13)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            if let issues = review.issues, !issues.isEmpty {
                HStack(spacing: 6) {
                    Pill(text: "Issue log", kind: .warn)
                    Text("\(issues.filter { !$0.fixed }.count) open").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.sub)
                }
                .padding(.top, 10)
                Muted(text: "The issue log is under More → Work sessions → Ideas & issues.")
            }
        }
    }
}

/// An issue in the log: title, kind, how old it is and today's example.
struct IssueRow: View {
    let issue: RIssue

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline) {
                    Text("#\(issue.id) \(issue.title)").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text)
                    Spacer(minLength: 4)
                    Pill(text: issue.kindLabel, kind: issue.fixed ? .good : .warn)
                }
                Text(issue.state + ((issue.change ?? "").isEmpty ? "" : " · \(issue.change!)"))
                    .font(.system(size: 12)).foregroundStyle(issue.fixed ? Theme.good : Theme.muted)
                if issue.seenToday == true, let ex = issue.examples?.last, !ex.note.isEmpty {
                    Text(ex.note).font(.system(size: 13)).foregroundStyle(Theme.muted).lineLimit(3)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.muted.opacity(0.6))
        }
        .padding(.vertical, 9)
        .overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: 1) }
        .contentShape(Rectangle())
    }
}

/// One issue: when it was first and last seen, an example from every day it showed up, and its comments with what
/// changed in between.
struct IssueView: View {
    @EnvironmentObject var store: Store
    let issue: RIssue
    @State private var claude = false
    @State private var breaks: [MetricBreakRow] = []   // a proposed measurement break (device step watch, idea #323)
    @State private var answering = false
    @State private var answerError: String?
    @State private var threadID = 0                   // reloads the thread after an answer adds its note

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                Card(title: "#\(issue.id) \(issue.title)") {
                    HStack(spacing: 6) {
                        Pill(text: issue.kindLabel, kind: issue.fixed ? .good : .warn)
                        Text(issue.state).font(.system(size: 13)).foregroundStyle(Theme.muted)
                    }
                    .padding(.bottom, 6)
                    CardRow { Muted(text: "First seen \(RIssue.short(issue.firstSeen)) · last seen \(RIssue.short(issue.lastSeen)) · on \(issue.daysSeen ?? 1) days") }
                    if let c = issue.change, !c.isEmpty { CardRow { Text("Today: \(c)").font(.system(size: 13)).foregroundStyle(Theme.text) } }
                    if !issue.fixed {
                        CardRow {
                            Button { claude = true } label: { Label("Have Claude fix this now", systemImage: "hammer") }
                                .font(.system(size: 14, weight: .semibold))
                        }
                    }
                }
                if let ex = issue.examples, !ex.isEmpty {
                    Card(title: "Examples", intro: "From each day's report, newest first.") {
                        ForEach(ex.reversed(), id: \.self) { x in
                            CardRow {
                                Text(RIssue.short(x.date)).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.sub)
                                Text(x.note).font(.system(size: 13)).foregroundStyle(Theme.text).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
                if !breaks.isEmpty { breakCard }
                // comments with the history in between, like an idea's (CommentsView.swift)
                CommentThread(kind: "issue", itemID: issue.id, events: (issue.history ?? []).map(Self.event)).id(threadID)
            }
            .padding(16)
        }
        .background(Theme.page.ignoresSafeArea())
        .navigationTitle("Issue")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $claude) {   // DevRequestView.swift
            ClaudeDoView(featureID: nil, issueID: issue.id, context: "#\(issue.id) \(issue.title)")
        }
        .task { breaks = await store.metricBreaks(issue.id) }
    }

    /// The metrics that stepped together, and Confirm / Not a device change (public.app_metric_break_answer). A
    /// confirmed break splits those metrics' effects before / after the day; an answer can be changed later.
    private var breakCard: some View {
        let status = breaks.first?.status ?? "proposed"
        return Card(title: "Measurement change?", intro: "These metrics stepped on the same day. If the device changed (firmware, a new scoring model, a new sensor), the analysis treats the days before and after separately.") {
            ForEach(breaks) { b in
                CardRow {
                    HStack(alignment: .firstTextBaseline) {
                        Text(store.report?.metrics.values.first { $0.key == b.metric_key }?.name ?? b.metric_key)
                            .font(.system(size: 14)).foregroundStyle(Theme.text)
                        Spacer(minLength: 4)
                        Text("\(RIssue.short(b.day)) · \(String(format: "%+.1f", b.z ?? 0)) SD").font(.system(size: 12).monospacedDigit())
                            .foregroundStyle(Theme.muted)
                    }
                }
            }
            if status != "proposed" {
                Muted(text: status == "confirmed" ? "Confirmed: marked as a measurement change." : "Rejected: not a device change.")
                    .padding(.top, 4)
            }
            HStack(spacing: 10) {
                if status != "confirmed" { Button("Confirm") { answer(true) }.buttonStyle(.borderedProminent) }
                if status != "rejected" { Button("Not a device change") { answer(false) }.buttonStyle(.bordered) }
            }
            .disabled(answering)
            .padding(.top, 6)
            if let e = answerError { Text(e).font(.system(size: 12)).foregroundStyle(Theme.warn) }
        }
    }

    private func answer(_ yes: Bool) {
        answering = true
        Task {
            answerError = await store.answerMetricBreak(issue.id, confirm: yes)
            breaks = await store.metricBreaks(issue.id)
            threadID += 1
            answering = false
        }
    }
}

/// One metric of a proposed measurement break (analysis.metric_break_proposal).
struct MetricBreakRow: Decodable, Identifiable, Hashable {
    let metric_key: String
    let day: String
    var z: Double?
    var status: String?
    var id: String { metric_key + day }
}

extension Store {
    func metricBreaks(_ issue: Int) async -> [MetricBreakRow] {
        guard let d = try? await API(creds: creds).rpc("app_metric_break", json: ["p_issue": issue]) else { return [] }
        return (try? Lenient.array(MetricBreakRow.self, from: d)) ?? []
    }

    /// nil when saved, else the error in words.
    func answerMetricBreak(_ issue: Int, confirm: Bool) async -> String? {
        do {
            _ = try await API(creds: creds).rpc("app_metric_break_answer", json: ["p_issue": issue, "p_confirm": confirm])
            return nil
        } catch {
            return APIError.describe(error)
        }
    }
}

extension IssueView {
    /// "Fix attempted: moved the unit into the label"
    static func event(_ x: RIssue.Event) -> ThreadEvent {
        var t = x.status.prefix(1).capitalized + String(x.status.dropFirst())
        if let n = x.note, !n.isEmpty { t += ": " + n }
        return ThreadEvent(at: ThreadEvent.date(x.date), text: t)
    }
}

/// A key metric on the home card: its sparkline, latest value and strongest driver.
struct KeyRow: View {
    @EnvironmentObject var store: Store
    let r: ReportData
    let k: RKey
    @State private var days: [DayValue] = []

    var body: some View {
        let m = r.metric(k.id)
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Text(m?.name ?? "").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text)
                    if let g = k.goal { Muted(text: g == "min" ? "· lower is better" : "· higher is better").font(.system(size: 11)) }
                }
                if let d = k.drivers.first {
                    // the strongest driver, worded like the rankings: "Amazon Last Time to Bedtime: earlier helps"
                    Text("\(r.name(d.lever)): \(r.effectLabel(d.lever, good: d.good))\(d.lag > 0 ? " (day before)" : "")")
                        .font(.system(size: 12)).foregroundStyle(d.good == true ? Theme.good : Theme.warn).lineLimit(2)
                } else {
                    Muted(text: "Nothing beyond chance yet").font(.system(size: 12))
                }
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text(Units.format(days.last?.value, m?.unit, weightUnit: r.weightUnit)).font(.system(size: 14, weight: .medium).monospacedDigit())
                    .foregroundStyle(Theme.text)
                Sparkline(days: Array(days.suffix(30))).frame(width: 70, height: 22)
            }
        }
        .task { days = (try? await store.metricSeries(k.id)) ?? [] }
    }
}

struct Sparkline: View {
    let days: [DayValue]

    var body: some View {
        Chart(days) { LineMark(x: .value("Day", $0.day), y: .value("Value", $0.value)).interpolationMethod(.monotone).foregroundStyle(Theme.accent) }
            .chartXAxis(.hidden).chartYAxis(.hidden)
            .chartYScale(domain: .automatic(includesZero: false))
    }
}

struct TryRow: View {
    let r: ReportData
    let t: RTry

    var body: some View {
        let u = t.unit ?? r.metric(t.lever)?.unit
        let period = Self.per(t.horizon, u)
        let per = period.isEmpty ? "" : " " + period
        HStack(spacing: 6) {
            Text("\(Self.verb(t.more, u)) \(r.name(t.lever))").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text)
            if t.robust || t.tier == nil { Badge(robust: t.robust, strongLabel: "stronger evidence") }
            else { TierPill(tier: t.tier ?? "likely") }
        }
        Muted(text: "Aim \(Units.span(t.aim.first ?? nil, t.aim.last ?? nil, u, weightUnit: r.weightUnit))"
              + "\(per) · your usual \(Units.format(t.usual, u, weightUnit: r.weightUnit))")
        Muted(text: t.targets.prefix(3).map { r.name($0.target) }.joined(separator: ", ")
              + (t.costs.isEmpty ? "" : " · \(t.costs.count) trade-off\(t.costs.count == 1 ? "" : "s")")).lineLimit(2)
    }

    /// More / Less, or Later / Earlier for a clock time (unit "h": hours after midnight), as the report
    static func verb(_ more: Bool, _ unit: String?) -> String {
        unit == "h" ? (more ? "Later" : "Earlier") : (more ? "More" : "Less")
    }

    static func per(_ h: String, _ unit: String? = nil) -> String {
        if unit == "h" { return ["week": "on average over the week", "month": "on average over 30 days", "quarter": "on average over 90 days"][h] ?? "" }
        return ["day": "per day", "week": "per week", "month": "over 30 days", "quarter": "over 90 days"][h] ?? ""
    }
}

/// A suggestion: what it would change (each opening the lever -> outcome evidence) and its trade-offs.
struct SuggestionView: View {
    @EnvironmentObject var store: Store
    let r: ReportData
    let t: RTry

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 14) {
                InsightCard(page: .suggestion(lever: t.lever, more: t.more, horizon: t.horizon))   // AI first
                Card { TryRow(r: r, t: t) }
                Card(title: "Expected to improve") { ForEach(t.targets, id: \.self) { row($0) } }
                if !t.costs.isEmpty { Card(title: "Trade-offs") { ForEach(t.costs, id: \.self) { row($0) } } }
                Card { CardRow(route: .metric(t.lever)) { Text("About \(r.name(t.lever))").font(.system(size: 14)).foregroundStyle(Theme.text) } }
            }
            .reportPage(pdf: r.name(t.lever))
        }
        .navigationTitle(r.name(t.lever))
        .navigationBarTitleDisplayMode(.inline)
        .task { store.prefetch((t.targets + t.costs).map { Route.pair(lever: t.lever, target: $0.target) } + [Route.metric(t.lever)]) }
    }

    private func row(_ x: RTarget) -> some View {
        let unit = x.percent == true ? "percent" : r.metric(x.target)?.unit
        // calibrated P(real) where the report has it (review issue #65), else p
        let evidence: String
        if let pr = x.p_real {
            evidence = String(format: "%.0f%% likely real", pr * 100)
        } else {
            evidence = ReportData.chance(x.p ?? 1)
        }
        return CardRow(route: .pair(lever: t.lever, target: x.target)) {
            Text(r.name(x.target)).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text)
            Muted(text: "\(Units.signed(x.expected ?? 0, unit, weightUnit: r.weightUnit)) expected"
                  + Self.likely(x.expected_ci, unit, r.weightUnit) + " · "
                  + evidence
                  + (x.trend.map { " · \($0)" } ?? "")
                  + (x.shared_cause == true ? " · may be a shared cause" : ""))
        }
    }
}

extension SuggestionView {
    /// " (likely +1.0 to +5.0 bpm)": the expected change's 95 % range, in the outcome's own units
    static func likely(_ ci: [Double?]?, _ unit: String?, _ weightUnit: String) -> String {
        guard let ci, ci.count == 2, let lo = ci[0], let hi = ci[1] else { return "" }
        return " (likely \(Units.signed(lo, unit, weightUnit: weightUnit)) to \(Units.signed(hi, unit, weightUnit: weightUnit)))"
    }
}

/// Every metric with data, by domain then entity (app_catalog); and every relationship the report found. Searchable.
struct BrowseView: View {
    @EnvironmentObject var store: Store
    let r: ReportData
    @State private var search = ""
    @State private var mode = 0

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 14) {
                Picker("", selection: $mode) { Text("By entity").tag(0); Text("Relationships").tag(1) }.pickerStyle(.segmented)
                if mode == 0 {
                    if store.catalog.isEmpty { ProgressView().padding() }
                    let domains = Dictionary(grouping: store.catalog, by: \.domain).sorted { $0.key < $1.key }
                    ForEach(domains, id: \.key) { dom, groups in
                        let shown = groups.filter { g in search.isEmpty || g.title.localizedCaseInsensitiveContains(search)
                                                    || g.metrics.contains { $0.name.localizedCaseInsensitiveContains(search) } }
                        if !shown.isEmpty {
                            Card(title: dom.replacingOccurrences(of: "_", with: " ").capitalized) {
                                ForEach(shown) { g in
                                    CardRow(route: .entity(g)) {
                                        HStack {
                                            Text(g.title).font(.system(size: 14)).foregroundStyle(Theme.text)
                                            Spacer()
                                            Muted(text: "\(g.metrics.count)")
                                        }
                                    }
                                }
                            }
                        }
                    }
                } else {
                    let shown = r.pairs.filter { search.isEmpty || r.name($0.a).localizedCaseInsensitiveContains(search)
                                                 || r.name($0.b).localizedCaseInsensitiveContains(search) }
                    Card(title: "Relationships", intro: "\(shown.count), strongest first") {
                        ForEach(shown.prefix(300)) { p in CardRow(route: .pair(lever: p.a, target: p.b)) { PairRow(r: r, p: p, focus: nil) } }
                    }
                }
            }
            .reportPage(pdf: "Explore")
        }
        .searchable(text: $search)
        .navigationTitle("Explore")
        .navigationBarTitleDisplayMode(.inline)
        .task { await store.loadCatalog() }
    }
}

/// One entity's metrics.
struct EntityView: View {
    let r: ReportData
    let g: CatalogGroup

    var body: some View {
        ScrollView {
            Card(title: g.title, intro: "\(g.metrics.count) metrics with data in the last year") {
                ForEach(g.metrics) { m in
                    CardRow(route: .metric(m.id)) {
                        Text(m.name).font(.system(size: 14)).foregroundStyle(Theme.text)
                        Muted(text: "\(m.n) days" + (r.pairs(with: m.id).isEmpty ? "" : " · \(r.pairs(with: m.id).count) relationships")
                              + (r.key(m.id) != nil ? " · key metric" : "")).font(.system(size: 12))
                    }
                }
            }
            .reportPage(pdf: g.title)
        }
        .navigationTitle(g.title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct PairRow: View {
    let r: ReportData
    let p: RPair
    let focus: Int?

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            if let f = focus {
                Text(r.name(p.other(than: f))).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text)
                Muted(text: p.sign > 0 ? "rises with it" : p.sign < 0 ? "moves opposite" : "linked").font(.system(size: 12))
            } else {
                Text("\(r.name(p.a)) · \(r.name(p.b))").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(2)
            }
            Spacer()
            Badge(robust: p.robust)
        }
        Muted(text: p.methods.joined(separator: ", ") + (p.methods.count > 1 ? " agree" : "")
              + ((p.disagree ?? []).isEmpty ? ""
                 // not conflicting (a direction shown): only the unadjusted correlation points the other way (review #28)
                 : p.sign != 0 ? " · raw correlation the other way (not adjusted)"
                 : " · \((p.disagree ?? []).joined(separator: ", ")) disagree")).font(.system(size: 12))
    }
}

/// Says what's shown is the copy saved on the phone, not synced with the server (offline, or the server is slow).
struct UnsyncedNote: View {
    let text: String
    var detail: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Label(text, systemImage: "icloud.slash").font(.system(size: 12, weight: .medium)).foregroundStyle(.orange)
            if let d = detail, !d.isEmpty { Text(d.prefix(120)).font(.system(size: 11)).foregroundStyle(Theme.muted).lineLimit(2) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
