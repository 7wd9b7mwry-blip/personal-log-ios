import SwiftUI

/// One point of an AI summary: a title with its strength tag (strong / moderate / weak, or an idea's type), the text,
/// optionally a mini chart beside it and a page the card opens, the trends / relationships to open for it, and its own
/// "Ask about this".
struct AIFinding {
    var title: String
    var tag: String? = nil
    var tagKind: Pill.Kind = .info
    var text: String? = nil
    var chart: Look? = nil         // a mini chart beside the text; the card opens its page
    var looks: [Look] = []         // rows under the text, each with its mini chart
    var route: Route? = nil
    var entity: EntityRoute? = nil
    var lab: String? = nil         // a lab test it cites: opens that test's page
    var from: FromFocus? = nil     // the overview's: the perspective report it comes from
    var ask: ISection? = nil       // "Ask about this" under it

    /// A strength tag's color: strong good, moderate info, weak (or unknown) warn.
    static func strengthKind(_ c: String?) -> Pill.Kind { c == "strong" ? .good : c == "moderate" ? .info : .warn }

    /// The section / ranking summaries' points (app-insight "insights": title, text, confidence).
    init(json x: [String: Any], entity: EntityRoute? = nil, lab: String? = nil) {
        title = x["title"] as? String ?? ""
        text = x["text"] as? String
        tag = x["confidence"] as? String
        tagKind = Self.strengthKind(tag)
        self.entity = entity
        self.lab = lab
    }

    init(title: String, tag: String? = nil, tagKind: Pill.Kind = .info, text: String? = nil, chart: Look? = nil,
         looks: [Look] = [], route: Route? = nil, from: FromFocus? = nil, ask: ISection? = nil) {
        self.title = title; self.tag = tag; self.tagKind = tagKind; self.text = text; self.chart = chart
        self.looks = looks; self.route = route; self.from = from; self.ask = ask
    }
}

/// The questions about the whole page, the card's last row ("Ask a question about all of it"), then the ones asked
/// in earlier reports.
struct AIAsk {
    let page: InsightPage
    var section: ISection
    var earlier: String   // the section key the earlier questions are stored under ("" = the page in general)

    init(page: InsightPage, starters: [String] = [], section: ISection? = nil, earlier: String = "") {
        self.page = page
        self.section = section ?? ISection(type: "page", title: "", followups: starters)
        self.earlier = earlier
    }
}

/// THE AI summary card, on every page (the user, 2026-12-06: "we are still using inconsistent AI pages"): a blue
/// bubble the page's full width, header "AI summary" (sparkles, regenerate), the headline, the finding cards (the
/// first 3, then "Show N more"), the caveats and the "Written by Claude" footer, then "Ask a question about all of it".
/// The loaders (InsightCard, RecsSummaryCard, RankSummaryCard, WatchedView's lists) only fetch and map into it.
struct AISummaryCard: View {
    enum Status {
        case ready
        case working(String)                       // queued / being written: a spinner with what's happening
        case failed(String, retry: (() -> Void)?)  // the error in words, and Try again
        case idle(start: (() -> Void)?)            // nothing stored: a button asks for one
    }

    var headline: String?
    var notes: [String] = []        // plain points under the headline (the report pages' "insights")
    var findings: [AIFinding] = []
    var caveats: [String] = []
    var status: Status = .ready
    var onRefresh: (() -> Void)? = nil
    var ask: AIAsk? = nil
    var unsynced: (text: String, detail: String?)? = nil   // the copy saved on the phone, not this time's answer
    @State private var showAll = false

    private static let folded = 3
    private var hasContent: Bool { !(headline ?? "").isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("AI summary", systemImage: "sparkles").font(.system(size: 16, weight: .semibold)).foregroundStyle(Theme.accent)
                Spacer()
                if let onRefresh {
                    Button(action: onRefresh) { Image(systemName: "arrow.clockwise") }.font(.system(size: 13)).foregroundStyle(Theme.muted)
                }
            }
            if let u = unsynced { UnsyncedNote(text: u.text, detail: u.detail) }
            if let h = headline, !h.isEmpty { LinkedText(text: h, size: 15, weight: .semibold).padding(.bottom, 2) }
            ForEach(notes, id: \.self) { t in LinkedText(text: t) }
            let shown = showAll ? findings : Array(findings.prefix(Self.folded))
            ForEach(Array(shown.enumerated()), id: \.offset) { _, f in AIFindingCard(finding: f, page: ask?.page) }
            if findings.count > Self.folded {
                Button { withAnimation(.easeInOut(duration: 0.2)) { showAll.toggle() } } label: {
                    Label(showAll ? "Show fewer" : "Show \(findings.count - Self.folded) more",
                          systemImage: showAll ? "chevron.up" : "chevron.down")
                        .font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.accent)
                }
                .buttonStyle(.plain)
            }
            switch status {
            case .ready: EmptyView()
            case let .working(what): HStack(spacing: 8) { ProgressView(); Muted(text: what) }
            case let .failed(e, retry):
                Muted(text: e)
                if let retry { Button("Try again", action: retry).font(.system(size: 14)) }
            case let .idle(start):
                if let start {
                    Button(action: start) {
                        Label("Investigate this page with AI", systemImage: "sparkle.magnifyingglass").font(.system(size: 14, weight: .medium))
                    }
                }
            }
            if hasContent {
                ForEach(caveats.filter { !$0.isEmpty }, id: \.self) { c in Muted(text: "⚠︎ " + LinkedText.plain(c)) }
                Muted(text: "Written by Claude from these numbers; may contain mistakes.").font(.system(size: 11))
            }
            if let ask {
                SectionAsk(page: ask.page, section: ask.section, label: "Ask a question about all of it")
                EarlierAsks(page: ask.page, section: ask.earlier)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.aiBg, in: RoundedRectangle(cornerRadius: 12))
    }
}

/// One finding card inside the AI summary: title + strength tag, the perspective report it's from, the text with an
/// optional mini chart, the whole card opening its page (one chevron), a cited lab test's link, the rows to open, and
/// its "Ask about this".
struct AIFindingCard: View {
    @EnvironmentObject var store: Store
    let finding: AIFinding
    var page: InsightPage?

    @Environment(\.entityHere) private var here

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let e = EntityPages.stayOff(finding.route ?? finding.chart?.route, here: here, store.report) {
                NavigationLink(value: e) { main(chevron: true) }.buttonStyle(.plain)
            } else if let r = finding.route ?? finding.chart?.route {
                NavigationLink(value: r) { main(chevron: true) }.buttonStyle(.plain)
            } else if let e = finding.entity {
                NavigationLink(value: e) { main(chevron: true) }.buttonStyle(.plain)
            } else {
                main(chevron: false)
            }
            if let f = finding.from {
                if let fo = store.focusReports.first(where: { $0.id == f.id }) {
                    NavigationLink(value: Route.focus(fo)) {
                        Label("From \(f.title)", systemImage: "person.crop.rectangle").font(.system(size: 12, weight: .medium))
                    }.buttonStyle(.plain).foregroundStyle(Theme.accent)
                } else {
                    Label("From \(f.title)", systemImage: "person.crop.rectangle").font(.system(size: 12)).foregroundStyle(Theme.muted)
                }
            }
            if let lab = finding.lab {
                NavigationLink(value: EntityRoute.lab(name: lab, metricId: 0)) {
                    Label(lab + " in Lab results", systemImage: "cross.vial").font(.system(size: 12, weight: .medium))
                }
                .buttonStyle(.plain).foregroundStyle(Theme.accent)
            }
            ForEach(finding.looks, id: \.self) { l in AILookRow(look: l) }
            if let ask = finding.ask, let page { SectionAsk(page: page, section: ask) }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.75), in: RoundedRectangle(cornerRadius: 10))
    }

    /// The title a chart-only point gets from its metric / relationship when the AI gave none.
    private var title: String {
        if !finding.title.isEmpty { return LinkedText.plain(finding.title) }
        guard let l = finding.chart, let r = store.report else { return "" }
        if l.kind == "metric", let id = l.id { return r.name(id) }
        if let a = l.lever, let b = l.target { return "\(r.name(a)) → \(r.name(b))" }
        return ""
    }

    private func main(chevron: Bool) -> some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline) {
                    Text(title).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    if let t = finding.tag, !t.isEmpty { Pill(text: t, kind: finding.tagKind) }
                }
                if let t = finding.text, !t.isEmpty {
                    Text(LinkedText.plain(t)).font(.system(size: 13)).foregroundStyle(Theme.sub).fixedSize(horizontal: false, vertical: true)
                }
            }
            if let l = finding.chart { MiniTrend(look: l) }
            if chevron {
                Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.muted.opacity(0.6))
            }
        }
        .contentShape(Rectangle())
    }
}
