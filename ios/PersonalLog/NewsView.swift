import SwiftUI

/// The Report tab's daily overview and Daily News (app_news: written on the PC each morning by scripts/news_daily.py
/// with web search): a page per topic, each story labelled (Breaking, Action Needed, Worth Considering, Discussion,
/// Hypothesis) with its bottom line past the headline, and the news overview across topics.
struct NewsData {
    struct Item: Identifiable {
        let id: Int
        let label, title, bottomLine, whyYou, hype, confidence: String
        let topicTitle, whyTop: String
        let topic: String          // the topic's key, on the overview's items
        let questions: [String]    // suggested questions to ask about it
        let sources: [(name: String, url: URL)]

        init(_ i: Int, _ j: [String: Any]) {
            id = i
            let s = { (k: String) in j[k] as? String ?? "" }
            label = s("label"); title = s("title"); bottomLine = s("bottom_line"); whyYou = s("why_you"); hype = s("hype")
            confidence = s("confidence"); topicTitle = s("topic_title"); whyTop = s("why_top"); topic = s("topic")
            questions = j["questions"] as? [String] ?? []
            sources = (j["sources"] as? [[String: Any]] ?? []).compactMap { x in
                (x["url"] as? String).flatMap(URL.init(string:)).map { (name: x["name"] as? String ?? $0.host() ?? "", url: $0) }
            }
        }
    }

    struct Page {
        let title: String
        let result: [String: Any]
        let error: String?
        let pending: Bool
        var headline: String? { (result["headline"] as? String).flatMap { $0.isEmpty ? nil : $0 } }
        var items: [Item] { (result["items"] as? [[String: Any]] ?? []).enumerated().map { Item($0.offset, $0.element) } }
        func text(_ k: String) -> String? { (result[k] as? String).flatMap { $0.isEmpty ? nil : $0 } }
        var questions: [String] { result["questions"] as? [String] ?? [] }
    }

    let day: String?
    let topics: [(key: String, title: String)]
    private let pages: [String: [String: Any]]

    init(_ j: [String: Any]) {
        day = j["day"] as? String
        topics = (j["topics"] as? [[String: Any]] ?? []).compactMap { t in
            (t["key"] as? String).map { (key: $0, title: t["title"] as? String ?? $0) }
        }
        pages = j["pages"] as? [String: [String: Any]] ?? [:]
    }

    func page(_ key: String) -> Page? {
        guard let p = pages[key] else { return nil }
        return Page(title: p["title"] as? String ?? key, result: p["result"] as? [String: Any] ?? [:],
                    error: p["error"] as? String, pending: p["pending"] as? Bool ?? false)
    }
}

/// The Report tab: the day's line, then the highlights the AI picked across Analysis, Recommendations and Daily News,
/// a card each in order of importance (each opens its report and has its own questions, asked of that report: the
/// analysis, the lists, the news with web search), then the reports themselves.
struct DailyOverview: View {
    let page: NewsData.Page?
    let reportDate: String?
    let newsHeadline: String?

    var body: some View {
        let p = page?.headline != nil ? page : nil
        Card(title: "Today") {
            if let p {
                Text(p.headline ?? "").font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text)
                    .fixedSize(horizontal: false, vertical: true)
                if p.result["with_analysis"] as? Bool == false {
                    Muted(text: "From the last analysis; this updates once today's is in.").padding(.top, 6)
                }
                SectionAsk(page: .news("daily"), section: ISection(type: "news", title: "", followups: p.questions))
            } else {
                Muted(text: "Written each morning after the news.")
            }
        }
        ForEach(Array((p?.result["items"] as? [[String: Any]] ?? []).enumerated()), id: \.offset) { _, x in highlight(x) }
        Card(title: "Reports") {
            CardRow(route: .analysis) {
                Text("Analysis").font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text)
                Muted(text: reportDate.map { "Your data, report of \($0), and its focused reports" } ?? "Your data and its focused reports")
            }
            CardRow(route: .recommendations) {
                Text("Recommendations").font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text)
                Muted(text: "Something new to watch, play, read or hear")
            }
            CardRow(route: .rankings) {
                Text("Rankings").font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text)
                Muted(text: "The best for a criteria: habits, food, shows, movies, games")
            }
            CardRow(route: .news) {
                Text("Daily News").font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text)
                Muted(text: newsHeadline ?? "The news worth knowing, by topic")
            }
        }
    }

    private func highlight(_ x: [String: Any]) -> some View {
        let from = x["from"] as? String ?? "news"
        let topic = (x["topic"] as? String).map { "news:" + $0 }
        let route: Route = from == "analysis" ? .analysis : from == "recommendations" ? .recommendations
            : topic.map { .newsTopic($0) } ?? .news
        let ask: InsightPage = from == "analysis" ? .home : from == "recommendations" ? .watched("all") : .news(topic ?? "news:all")
        let section = x["section"] as? String ?? x["title"] as? String ?? ""
        return Card {
            CardRow(route: route) {
                HStack(spacing: 6) {
                    // the reports it draws on (a card can connect several), the main one first
                    let name = ["analysis": "Analysis", "recommendations": "Recommendations", "news": "News"]
                    let on = [from] + (x["draws_on"] as? [String] ?? []).filter { $0 != from }
                    Text(on.compactMap { name[$0] }.joined(separator: " + "))
                        .font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.muted)
                    if let l = x["label"] as? String, !l.isEmpty { Pill(text: l, kind: NewsItemRow.kind(l)) }
                }
                Text(x["title"] as? String ?? "").font(.system(size: 16, weight: .semibold)).foregroundStyle(Theme.text)
                    .fixedSize(horizontal: false, vertical: true)
                Text(x["text"] as? String ?? "").font(.system(size: 14)).foregroundStyle(Theme.text)
                    .fixedSize(horizontal: false, vertical: true)
            }
            SectionAsk(page: ask, section: ISection(type: from, title: section, followups: x["questions"] as? [String] ?? []))
        }
    }
}

/// Daily News: the overview's top stories across topics, then a page per topic.
/// A News page opened (app_news_open action 'view', #716): which topic pages I read, apart from source taps.
/// Once per page per day (#889): popping back from a topic page re-appears News, which isn't another read.
@MainActor private var newsViewLogged = [String: Date]()
@MainActor func logNewsView(_ store: Store, _ page: String) async {
    let day = Calendar.current.startOfDay(for: Date())
    guard newsViewLogged[page] != day else { return }
    newsViewLogged[page] = day   // set before the call so a second appearance meanwhile doesn't log twice
    do {
        _ = try await API(creds: store.creds).rpc("app_news_open", json: ["p_page": page, "p_title": "", "p_action": "view"])
    } catch {
        newsViewLogged[page] = nil   // #4682: a failed log retries on the next appearance
    }
}

struct NewsView: View {
    @EnvironmentObject var store: Store
    let data: NewsData
    let reload: () async -> Void

    var body: some View {
        ZStack {
            Theme.page.ignoresSafeArea()
            ScrollView {
                LazyVStack(spacing: 14) {
                    let all = data.page("news:all")
                    Card(title: "Top stories", intro: all?.headline) {
                        if let all, !all.items.isEmpty {
                            ForEach(all.items) { x in NewsItemRow(x: x, showTopic: true, page: "news:" + x.topic) }
                        } else {
                            Muted(text: all == nil ? "Written each morning from 6 am, after the topics." : "Nothing worth flagging today.")
                        }
                        SectionAsk(page: .news("news:all"), section: ISection(type: "news", title: "", followups: all?.questions ?? []))
                    }
                    Card(title: "Topics") {
                        ForEach(data.topics, id: \.key) { t in
                            let p = data.page("news:" + t.key)
                            CardRow(route: .newsTopic("news:" + t.key)) {
                                Text(t.title).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text)
                                Muted(text: p?.headline ?? (p?.error != nil ? "Failed; tried again later" : "Not written yet"))
                                if let n = p?.items.count, n > 0 { Pills(items: p?.items ?? []) }
                            }
                        }
                    }
                    if let d = data.day { Muted(text: "News of \(d). Checked against the sources, past the headlines.") }
                }
                .reportPage(pdf: "Daily News")
            }
            .refreshable { await reload() }
        }
        .navigationTitle("Daily News")
        .navigationBarTitleDisplayMode(.inline)
        .task { await logNewsView(store, "news:all") }
    }
}

/// How many stories of each label a topic has today.
private struct Pills: View {
    let items: [NewsData.Item]
    var body: some View {
        HStack(spacing: 4) {
            ForEach(NewsItemRow.order.filter { l in items.contains { $0.label == l } }, id: \.self) { l in
                Pill(text: "\(items.filter { $0.label == l }.count) \(l)", kind: NewsItemRow.kind(l))
            }
        }
    }
}

/// One topic's page: its bottom line, then each story.
struct NewsTopicView: View {
    @EnvironmentObject var store: Store
    let data: NewsData
    let page: String
    let reload: () async -> Void
    @State private var asked = false

    var body: some View {
        let p = data.page(page)
        ZStack {
            Theme.page.ignoresSafeArea()
            ScrollView {
                LazyVStack(spacing: 14) {
                    Card(title: p?.headline ?? "Not written yet") {
                        if let p, p.items.isEmpty, p.headline != nil { Muted(text: "Nothing worth flagging today.") }
                        ForEach(p?.items ?? []) { x in NewsItemRow(x: x, showTopic: false, page: page) }
                        if let e = p?.error, p?.headline == nil { Muted(text: "Failed: \(e)").padding(.top, 6) }
                        if p?.headline != nil { SectionAsk(page: .news(page), section: ISection(type: "news", title: "", followups: p?.questions ?? [])) }
                    }
                    if asked || p?.pending == true {
                        Muted(text: "The PC is writing a fresh one (a few minutes); pull to refresh.")
                    }
                }
                .reportPage(pdf: p?.title ?? "News")
            }
            .refreshable { await reload() }
        }
        .navigationTitle(p?.title ?? data.topics.first(where: { "news:" + $0.key == page })?.title ?? "News")
        .navigationBarTitleDisplayMode(.inline)
        .task { await logNewsView(store, page) }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task {
                        _ = try? await API(creds: store.creds).rpc("app_news_request", json: ["p_page": page])
                        asked = true
                    }
                } label: { Image(systemName: "arrow.clockwise") }
            }
        }
    }
}

/// A story: its label, a plain headline, the bottom line, why it matters to me, where the headlines mislead, sources.
struct NewsItemRow: View {
    static let order = ["Action Needed", "Breaking", "Worth Considering", "Discussion", "Hypothesis"]
    static func kind(_ l: String) -> Pill.Kind {
        switch l {
        case "Action Needed", "Breaking": return .warn
        case "Worth Considering": return .good
        default: return .info
        }
    }

    @EnvironmentObject var store: Store
    @Environment(\.openURL) private var openURL
    let x: NewsData.Item
    let showTopic: Bool
    let page: String
    @State private var said: String?
    @State private var dwell: Task<Void, Never>?
    /// Stories already logged as read this launch (one item_view per story, whichever page shows it).
    @MainActor private static var viewed = Set<String>()

    /// #2759: a story at least 60 % on screen for 4 s is logged as read (app_news_open action 'item_view'):
    /// the news list's uptake signal, since source taps never fire. Scrolling past cancels the timer.
    private func visible(_ on: Bool) {
        dwell?.cancel()
        let key = x.sources.first?.url.absoluteString ?? x.title
        guard on, !Self.viewed.contains(key) else { return }
        dwell = Task { @MainActor in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled, !Self.viewed.contains(key) else { return }
            Self.viewed.insert(key)
            do {
                _ = try await API(creds: store.creds).rpc("app_news_open", json: [
                    "p_page": page, "p_title": x.title, "p_label": x.label, "p_key": key, "p_action": "item_view"])
            } catch {
                Self.viewed.remove(key)   // #4682: a failed log retries the next time the story dwells on screen
            }
        }
    }

    /// A source tap is logged (app_news_open) before the link opens: the news page's uptake measure (rec_taken news).
    private func open(_ url: URL) {
        let key = x.sources.first?.url.absoluteString ?? x.title
        Task {
            _ = try? await API(creds: store.creds).rpc("app_news_open", json: [
                "p_page": page, "p_title": x.title, "p_label": x.label, "p_key": key, "p_url": url.absoluteString])
        }
        openURL(url)
    }

    /// Not interested / More like this (app_news_feedback): the next days' picks follow it.
    private func tell(_ verdict: String) {
        said = verdict
        Task {
            _ = try? await API(creds: store.creds).rpc("app_news_feedback", json: [
                "p_page": page, "p_title": x.title, "p_label": x.label, "p_verdict": verdict])
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Pill(text: x.label, kind: Self.kind(x.label))
                if showTopic, !x.topicTitle.isEmpty { Text(x.topicTitle).font(.system(size: 12)).foregroundStyle(Theme.muted) }
                if !x.confidence.isEmpty && x.confidence != "confirmed" {
                    Text(x.confidence).font(.system(size: 12)).foregroundStyle(Theme.muted)
                }
                Spacer()
                if let said {
                    Text(said == "less" ? "Less of these" : "More of these").font(.system(size: 12)).foregroundStyle(Theme.muted)
                }
                Menu {
                    Button("Not interested", systemImage: "hand.thumbsdown") { tell("less") }
                    Button("More like this", systemImage: "hand.thumbsup") { tell("more") }
                } label: {
                    Image(systemName: "ellipsis").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.muted)
                        .frame(width: 32, height: 24).contentShape(Rectangle())
                }
            }
            Text(x.title).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text)
                .fixedSize(horizontal: false, vertical: true)
            Text(x.bottomLine).font(.system(size: 14)).foregroundStyle(Theme.text).fixedSize(horizontal: false, vertical: true)
            if !x.whyYou.isEmpty {
                Text("For you: " + x.whyYou).font(.system(size: 13)).foregroundStyle(Theme.sub)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !x.hype.isEmpty {
                Text("Past the headline: " + x.hype).font(.system(size: 13).italic()).foregroundStyle(Theme.warn)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if showTopic, !x.whyTop.isEmpty {
                Text(x.whyTop).font(.system(size: 12)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            }
            if !x.sources.isEmpty {
                HStack(spacing: 10) {
                    ForEach(Array(x.sources.enumerated()), id: \.offset) { _, s in
                        Button(s.name.isEmpty ? (s.url.host() ?? "source") : s.name) { open(s.url) }
                            .buttonStyle(.borderless).font(.system(size: 12)).tint(Theme.accent)
                    }
                }
            }
            SectionAsk(page: .news(page), section: ISection(type: "news", title: x.title, followups: x.questions))
        }
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: 1) }
        .onScrollVisibilityChange(threshold: 0.6) { visible($0) }
        .onDisappear { dwell?.cancel() }
    }
}
