import SwiftUI

/// The issue log on its own (More > Work sessions > Ideas & issues; Ideas from the toolbar): what the daily review keeps finding wrong in the report and the data
/// behind it, open ones by kind (bugs first), then the ones fixed lately. Claude works through the actionable ones
/// every day after the report (scripts/fix_issues.py); a fix shows up here as "fixed". Pushed from More (no stack of
/// its own: one back button). The toolbar menu switches to By priority: every open issue and idea in one order
/// (analysis.work_backlog: the filing agent's priority, re-ranked across both by an AI every day; phone request #115).
struct IssuesView: View {
    @EnvironmentObject var store: Store
    @State private var byPriority = false
    @State private var backlog: [BacklogItem] = []
    @State private var features: [Feature] = []

    private static let order = ["bug", "data", "method", "display"]

    private func reload() async {
        async let b = store.fetchBacklog()
        async let f = store.fetchFeatures()
        (backlog, features) = await (b, f.rows)
    }

    var body: some View {
        ZStack {
            Theme.page.ignoresSafeArea()
            let issues = store.report?.review?.issues ?? []
            if byPriority {
                ScrollView {
                    LazyVStack(spacing: 14) {
                        if backlog.isEmpty {
                            Muted(text: "Loading the backlog...").padding(32)
                        } else {
                            Card(title: "Do next first · \(backlog.count) open",
                                 intro: "Bugs and ideas in one order: the agent that files one sets its priority, an AI re-ranks them all together every day.") {
                                ForEach(backlog, id: \.key) { b in
                                    if b.item_kind == "idea", let f = features.first(where: { $0.id == b.id }) {
                                        NavigationLink { IdeaView(feature: f) } label: { BacklogRow(item: b) }.buttonStyle(.plain)
                                    } else if b.item_kind == "issue", let i = issues.first(where: { $0.id == b.id }) {
                                        NavigationLink { IssueView(issue: i) } label: { BacklogRow(item: b) }.buttonStyle(.plain)
                                    } else {
                                        BacklogRow(item: b, link: false)
                                    }
                                }
                            }
                        }
                    }
                    .padding(16)
                }
                .refreshable { await reload() }
                .task { await reload() }
            } else if issues.isEmpty {
                Muted(text: store.report == nil ? "The issue log comes with the report." : "No open issues.").padding(32)
            } else {
                ScrollView {
                    LazyVStack(spacing: 14) {
                        let open = issues.filter { !$0.fixed }
                        ForEach(Self.order + Set(open.compactMap(\.kind)).subtracting(Self.order).sorted(), id: \.self) { kind in
                            let rows = open.filter { ($0.kind ?? "") == kind }
                            if !rows.isEmpty {
                                Card(title: "\(rows[0].kindLabel) · \(rows.count) open") {
                                    ForEach(rows) { i in
                                        NavigationLink { IssueView(issue: i) } label: { IssueRow(issue: i) }.buttonStyle(.plain)
                                    }
                                }
                            }
                        }
                        let fixed = issues.filter(\.fixed)
                        if !fixed.isEmpty {
                            Card(title: "Fixed today") {
                                ForEach(fixed) { i in
                                    NavigationLink { IssueView(issue: i) } label: { IssueRow(issue: i) }.buttonStyle(.plain)
                                }
                            }
                        }
                    }
                    .padding(16)
                }
            }
        }
        .navigationTitle("Ideas & issues")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Picker("Order", selection: $byPriority) {
                        Text("Issues by kind").tag(false)
                        Text("By priority (issues + ideas)").tag(true)
                    }
                } label: { Image(systemName: "arrow.up.arrow.down") }
            }
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink { IdeasView() } label: { Label("Ideas", systemImage: "lightbulb") }
            }
        }
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// One open idea or issue in the shared backlog (public.app_backlog).
struct BacklogItem: Codable, Hashable {
    let item_kind: String    // idea | issue
    let id: Int
    var rank: Int?
    let title: String
    var details: String?
    var status: String?
    var area: String?
    var issue_kind: String?
    var value: String?
    var effort: String?
    var lane: String?
    var source: String?
    var priority: Int?
    var priority_reason: String?
    var priority_by: String?
    var comment_count: Int?

    /// ideas and issues have their own id sequences: "idea-12" / "issue-12"
    var key: String { "\(item_kind)-\(id)" }

    var kindLabel: String {
        item_kind == "idea" ? "Idea"
            : (["bug": "Bug", "data": "Data", "method": "Method", "display": "Display"][issue_kind ?? ""] ?? "Issue")
    }
}

/// "#3 Title [Bug]" over "priority 88 · high value · small" and the AI re-rank's reason.
struct BacklogRow: View {
    let item: BacklogItem
    var link = true

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline) {
                    Text((item.rank.map { "#\($0) " } ?? "") + item.title).font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Theme.text).lineLimit(2)
                    Spacer(minLength: 4)
                    Pill(text: item.kindLabel, kind: item.item_kind == "idea" ? .info : .warn)
                }
                Text([item.priority.map { "priority \($0)" }, item.value.map { "\($0) value" },
                      item.effort.map { Feature.effortLabel($0).lowercased() },
                      item.status == "in progress" ? "in progress" : nil, item.source == "me" ? "yours" : nil]
                        .compactMap { $0 }.joined(separator: " · "))
                    .font(.system(size: 12)).foregroundStyle(Theme.muted)
                if let why = item.priority_reason, !why.isEmpty {
                    Text(why).font(.system(size: 13)).foregroundStyle(Theme.muted).lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if link {
                Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.muted.opacity(0.6))
            }
        }
        .padding(.vertical, 9)
        .overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: 1) }
        .contentShape(Rectangle())
    }
}
