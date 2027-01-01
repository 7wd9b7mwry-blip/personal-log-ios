import SwiftUI
import Charts

/// More > Searches (phone request #111): searches that find new candidates on a schedule (apartments first, products
/// next) and rank them by criteria you set, each candidate scored once per criterion (scripts/hunt_worker.py). The
/// criteria are a living list like the resume: the AI proposes additions / edits from your shortlist / dismiss notes,
/// you approve or reject them. RPCs: public.app_hunts, app_hunt, app_hunt_save, app_hunt_criterion, app_hunt_candidate.
enum Hunt {
    static func num(_ v: Any?) -> Double? { (v as? NSNumber)?.doubleValue ?? (v as? String).flatMap(Double.init) }
    static func int(_ v: Any?) -> Int? { num(v).map { Int($0) } }
    static func date(_ v: Any?) -> Date? {
        // "2026-12-10 08:58:05+00:00" (a Python str()) reads as ISO too
        guard let raw = v as? String else { return nil }
        let s = raw.replacingOccurrences(of: " ", with: "T")
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)
    }
    static func color(_ v: Double) -> Color { v >= 75 ? .green : v >= 55 ? .orange : .red }
    static func money(_ v: Any?) -> String? { num(v).map { "$" + Int($0.rounded()).formatted() } }
    /// attrs._deal labels (scripts/hunt_timing.py deals): how the price compares with typical rents there for its size.
    static func dealColor(_ l: String) -> Color {
        switch l {
        case "great price", "great value": return .green
        case "good price", "good value": return .teal
        case "suspiciously cheap": return .orange
        case "pricey", "poor value": return .red
        default: return .secondary
        }
    }

    @MainActor static func call(_ name: String, _ p: [String: Any], _ creds: Credentials) async throws -> Any {
        let d = try await API(creds: creds).rpc(name, json: ["p": p])
        return try JSONSerialization.jsonObject(with: d, options: [.fragmentsAllowed])
    }

    /// "12 minutes ago" for a timestamp string.
    static func ago(_ v: Any?) -> String? { date(v).map { $0.formatted(.relative(presentation: .named)) } }
    static func checked(_ v: Any?) -> String { ago(v).map { "Checked " + $0 } ?? "Not checked yet" }
    static func checkedAt(_ d: Date?) -> String { d.map { "Checked " + $0.formatted(.relative(presentation: .named)) } ?? "Not checked yet" }
    static func cap(_ s: String) -> String { s.prefix(1).uppercased() + String(s.dropFirst()) }
    static func short(_ s: String, _ n: Int = 40) -> String { s.count > n ? String(s.prefix(n - 1)) + "…" : s }
    static func host(_ s: String) -> String {
        guard let h = URL(string: s)?.host else { return s }
        return h.hasPrefix("www.") ? String(h.dropFirst(4)) : h
    }
    /// attrs._price.deal.badge: "Great deal" / "Good deal".
    static func badgeColor(_ b: String) -> Color {
        switch b.lowercased() {
        case "great deal": return .green
        case "good deal": return .teal
        default: return .secondary
        }
    }
    static func icon(_ kind: String) -> String {
        switch kind {
        case "apartment": return "building.2"
        case "product": return "shippingbox"
        case "decision": return "arrow.triangle.branch"
        case "venture": return "lightbulb"
        default: return "scope"
        }
    }
    /// A run note without raw exception text: "zillow failed: RuntimeError('...')" -> "zillow failed".
    static func cleanNote(_ s: String) -> String {
        s.components(separatedBy: "; ").map { p -> String in
            guard p.contains("Error(") || p.contains("Exception(") else { return p }
            if let r = p.range(of: ": ") { return String(p[..<r.lowerBound]) }
            return "a step failed"
        }.joined(separator: "; ")
    }
    /// A deadline criterion's score ("Arrives by Christmas" on the gift searches, #2194), nil when the search has none.
    static func arrival(_ c: [String: Any]) -> Double? {
        let s = (c["scores"] as? [[String: Any]] ?? []).first {
            let l = ($0["label"] as? String ?? "").lowercased()
            return l.contains("arrives by") || l.contains("arrive by") || l.contains("delivered by")
        }
        return s.flatMap { num($0["score"]) }
    }
    /// The criterion's rubric gives 30 for 'shipping unclear'; 60+ needs a stated date, stock + US shipping or pickup.
    static let inTimeScore = 60.0   // #2449: one cutoff for the label, the filter and the counts
    static func inTime(_ c: [String: Any]) -> Bool { (arrival(c) ?? 0) >= inTimeScore }
    static func arrivalLabel(_ v: Double) -> (String, Color) {
        v >= 80 ? ("arrives in time", .green) : v >= inTimeScore ? ("likely in time", .teal)
            : v >= 30 ? ("delivery unclear", .orange) : ("likely too late", .red)
    }
}

/// A deal badge (Great deal green, Good deal teal).
struct HuntBadge: View {
    let text: String
    var body: some View {
        Text(text).font(.caption2.bold())
            .padding(.horizontal, 5).padding(.vertical, 1)
            .background(Hunt.badgeColor(text).opacity(0.15), in: Capsule())
            .foregroundStyle(Hunt.badgeColor(text))
    }
}

/// A product to open (push data.url personallog://hunt/<search_id>/<candidate_id>, Store.openHunt); candidate nil =
/// the search itself. Pushed onto the More stack (MoreView registers it).
struct HuntLink: Hashable {
    let search: Int
    let candidate: Int?
}

struct HuntLinkPage: View {
    let link: HuntLink
    var body: some View {
        if link.candidate != nil {
            HuntCandidateLoader(link: link)
        } else {
            HuntView(id: link.search)
        }
    }
}

/// Loads a search's candidate by id (from a group plan item or a push) and shows its page.
struct HuntCandidateLoader: View {
    @EnvironmentObject var store: Store
    let link: HuntLink
    @State private var candidate: [String: Any]?
    @State private var product = false
    @State private var done = false
    @State private var error: String?

    var body: some View {
        Group {
            if let c = candidate {
                HuntCandidatePage(candidate: c, product: product) { await load() }
            } else if done {
                List {
                    Text(error ?? "This product isn't in the search's list any more.").foregroundStyle(.secondary)
                    NavigationLink { HuntView(id: link.search) } label: { Label("Open the search", systemImage: "scope") }
                }
            } else {
                ProgressView()
            }
        }
        .task { if candidate == nil { await load() } }
    }

    private func load() async {
        for show in ["open", "dismissed"] {
            do {
                let d = try await Hunt.call("app_hunt", ["id": link.search, "show": show], store.creds) as? [String: Any]
                product = (d?["search"] as? [String: Any])?["kind"] as? String == "product"
                let list = (d?["candidates"] as? [[String: Any]] ?? []) + (d?["unchecked"] as? [[String: Any]] ?? [])
                if let c = list.first(where: { Hunt.int($0["id"]) == link.candidate }) {
                    candidate = c
                    done = true
                    return
                }
            } catch {
                self.error = APIError.describe(error)
                break
            }
        }
        done = true
    }
}

struct HuntChip: View {
    let v: Double?
    var body: some View {
        if let v {
            Text("\(Int(v.rounded()))").font(.caption.monospacedDigit().bold())
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(Hunt.color(v).opacity(0.18), in: Capsule())
                .foregroundStyle(Hunt.color(v))
        } else {
            Text("–").font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// Searches home: the categories first (Apartments, Products, from hunt.category via app_hunt_home; a new kind is a
/// row here and the same list view), then Decisions; each category opens its searches (Products: the groups on top).
struct SearchesView: View {
    @EnvironmentObject var store: Store
    @State private var items: [[String: Any]] = []
    @State private var categories: [[String: Any]] = []
    @State private var error: String?
    @State private var adding = false
    @State private var askAI = false

    private var shownCategories: [[String: Any]] { categories.filter { $0["kind"] as? String != "decision" } }
    private var kinds: [String] { shownCategories.compactMap { $0["kind"] as? String } }
    // the venture search (#1689) has its own row and page (VentureView.swift)
    private var others: [[String: Any]] { items.filter { !(kinds + ["venture"]).contains($0["kind"] as? String ?? "") } }
    private var venture: [String: Any]? { items.first { $0["kind"] as? String == "venture" } }

    var body: some View {
        List {
            if let error { Text(error).font(.footnote).foregroundStyle(.red) }
            Section { Text(summary).font(.callout) }
            Section {
                ForEach(Array(shownCategories.enumerated()), id: \.offset) { _, c in
                    NavigationLink {
                        HuntCategoryView(kind: c["kind"] as? String, label: c["label"] as? String ?? "Searches")
                    } label: { categoryRow(c) }
                }
                if !others.isEmpty {
                    NavigationLink {
                        HuntCategoryView(kind: nil, label: shownCategories.isEmpty ? "Searches" : "Other searches", exclude: kinds + ["venture"])
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Label(shownCategories.isEmpty ? "Searches" : "Other searches", systemImage: Hunt.icon("other")).font(.headline)
                            Text("\(others.count) search\(others.count == 1 ? "" : "es")").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                if let v = venture {
                    NavigationLink { VentureView() } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Label(v["name"] as? String ?? "Venture ideas", systemImage: Hunt.icon("venture")).font(.headline)
                            Text("Business ideas where AI agents give an edge, scored; MVP and go-to-market shifts")
                                .font(.caption).foregroundStyle(.secondary)
                            if let t = (v["top"] as? [String: Any])?["title"] as? String {
                                HStack(spacing: 6) {
                                    HuntChip(v: Hunt.num((v["top"] as? [String: Any])?["total"]))
                                    Text(t).font(.caption).lineLimit(1)
                                }
                            }
                        }
                    }
                }
                // Decisions (DecisionsView.swift): options, criteria, expected value
                NavigationLink { DecisionsView() } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Label("Decisions", systemImage: Hunt.icon("decision")).font(.headline)
                        Text("Options, criteria and an expected value for each").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Section { Button { adding = true } label: { Label("New search", systemImage: "plus.circle") } }
        }
        .navigationTitle("Searches")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { askAI = true } label: { Image(systemName: "sparkles") }
            }
        }
        .task { await load() }
        .refreshable { await load() }
        .sheet(isPresented: $adding) { HuntSettingsSheet(search: nil) { await load() } }
        .sheet(isPresented: $askAI) { AskAIView(kind: "search") { await load() } }
    }

    private var summary: String {
        let active = items.filter { ($0["active"] as? Bool) != false }.count
        var t = "\(active) active search\(active == 1 ? "" : "es")"
        let newest = items.compactMap { Hunt.date($0["last_run_at"]) }.max()
        if let newest { t += " · checked " + newest.formatted(.relative(presentation: .named)) }
        let alerts = items.reduce(0) { $0 + (Hunt.int($1["alerts"]) ?? 0) }
        if alerts > 0 { t += " · \(alerts) at a target / new low" }
        return t
    }

    private func categoryRow(_ c: [String: Any]) -> some View {
        let best = c["best"] as? [String: Any]
        let n = Hunt.int(c["searches"]) ?? 0
        let line = "\(n) search\(n == 1 ? "" : "es") · " + Hunt.checked(c["last_run_at"]).lowercased()
        return VStack(alignment: .leading, spacing: 3) {
            Label(c["label"] as? String ?? "", systemImage: Hunt.icon(c["kind"] as? String ?? "")).font(.headline)
            Text(line).font(.caption).foregroundStyle(.secondary)
            if let b = best, let t = b["title"] as? String {
                HStack(spacing: 6) {
                    if let bd = b["badge"] as? String { HuntBadge(text: bd) }
                    Text(t).lineLimit(1)
                    Spacer(minLength: 4)
                    if let p = Hunt.money(b["price"]) { Text(p).monospacedDigit() }
                }
                .font(.caption)
            }
        }
    }

    private func load() async {
        do {
            let d = try await API(creds: store.creds).rpc("app_hunts")
            items = (try JSONSerialization.jsonObject(with: d) as? [[String: Any]]) ?? []
            error = nil
        } catch { self.error = APIError.describe(error) }
        if let d = try? await API(creds: store.creds).rpc("app_hunt_home"),
           let h = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] {
            categories = h["categories"] as? [[String: Any]] ?? []
        }
    }
}

/// One search in a list: its top candidate (deal badge next to the price), alerts, counts, when it was last checked.
struct HuntSearchRow: View {
    let s: [String: Any]

    var body: some View {
        let top = s["top"] as? [String: Any]
        let product = s["kind"] as? String == "product"
        let stores = Hunt.int(s["stores_read"]) ?? 0
        let storesText = stores > 0 ? " · prices from \(stores) store\(stores == 1 ? "" : "s")" : " · no stores read"
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(s["name"] as? String ?? "Search").font(.headline)
                if s["completed_at"] is String {
                    Text("completed").font(.caption).foregroundStyle(.green)
                } else if (s["active"] as? Bool) == false {
                    Text("paused").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if let p = Hunt.int(s["proposed"]), p > 0 {
                    Text("\(p) to approve").font(.caption.bold()).foregroundStyle(.orange)
                }
            }
            if let t = top?["title"] as? String {
                // quality (every criterion but price) and its tier; the price on its own line
                HStack(spacing: 6) {
                    HuntChip(v: Hunt.num(top?["total"]))
                    if let tier = top?["tier"] as? String { Text(tier).font(.caption.bold()).foregroundStyle(.secondary) }
                    Text(t).font(.caption).lineLimit(1)
                }
                if let p = Hunt.money(top?["price"]) {
                    HStack(spacing: 6) {
                        Text(p + ((top?["store"] as? String).map { " at \($0)" } ?? ""))
                        if let b = top?["badge"] as? String { HuntBadge(text: b) }
                    }
                    .font(.caption).foregroundStyle(.secondary)
                }
            }
            if let a = Hunt.int(s["alerts"]), a > 0 {
                Label("\(a) at a target / new low", systemImage: "bell.fill").font(.caption.bold()).foregroundStyle(.green)
            }
            // #1064: what changed since the page was last opened (app_hunt_seen stamps hunt.search.seen_at)
            let newN = Hunt.int(s["new_since"]) ?? 0, newP = Hunt.int(s["new_proposed"]) ?? 0
            if newN > 0 || newP > 0 {
                Text("Since you looked: " + [newN > 0 ? "\(newN) new" : nil,
                                             newP > 0 ? "\(newP) proposal\(newP == 1 ? "" : "s")" : nil]
                    .compactMap { $0 }.joined(separator: " · "))
                    .font(.caption.bold()).foregroundStyle(.blue)
            }
            Text("\(Hunt.int(s["candidates"]) ?? 0) candidates · \(Hunt.int(s["shortlist"]) ?? 0) shortlisted")
                .font(.caption).foregroundStyle(.secondary)
            Text(Hunt.checked(s["last_run_at"]) + (product ? storesText : ""))
                .font(.caption2).foregroundStyle(.secondary)
        }
    }
}

/// One category's searches (kind nil = searches of kinds without a category); Products also shows its groups.
struct HuntCategoryView: View {
    @EnvironmentObject var store: Store
    let kind: String?
    let label: String
    var exclude: [String] = []
    @State private var items: [[String: Any]] = []
    @State private var groups: [[String: Any]] = []
    @State private var error: String?
    @State private var adding = false
    @State private var askAI = false
    @State private var showCompleted = false
    @State private var showEmpty = false

    private var shown: [[String: Any]] {
        items.filter { s in
            let k = s["kind"] as? String ?? ""
            if let kind { return k == kind }
            return !exclude.contains(k)
        }
    }
    private var openAll: [[String: Any]] { shown.filter { !($0["completed_at"] is String) } }
    /// #2194: searches that have run and still hold no candidate (the 30+ supplement searches) fold away.
    /// #2448: app_hunts always sends both counts; a missing one means not empty rather than folding the search away.
    private static func isEmpty(_ s: [String: Any]) -> Bool {
        Hunt.int(s["candidates"]) == 0 && Hunt.int(s["proposed"]) == 0 && s["last_run_at"] is String
    }
    private var openSearches: [[String: Any]] { openAll.filter { !Self.isEmpty($0) } }
    private var emptySearches: [[String: Any]] { openAll.filter { Self.isEmpty($0) } }
    private var completedSearches: [[String: Any]] { shown.filter { $0["completed_at"] is String } }
    private var openGroups: [[String: Any]] { groups.filter { !($0["completed_at"] is String) } }
    private var completedGroups: [[String: Any]] { groups.filter { $0["completed_at"] is String } }

    var body: some View {
        List {
            if let error { Text(error).font(.footnote).foregroundStyle(.red) }
            Section { Text(summary).font(.callout) }
            if !openGroups.isEmpty {
                Section {
                    ForEach(Array(openGroups.enumerated()), id: \.offset) { _, g in
                        NavigationLink { HuntGroupPage(id: Hunt.int(g["id"]) ?? 0) } label: { HuntGroupCard(g: g) }
                    }
                } header: { Text("Buying together") }
            }
            Section {
                if openSearches.isEmpty { Text(shown.isEmpty ? "No searches here yet." : "No open searches with candidates.").foregroundStyle(.secondary) }
                ForEach(Array(openSearches.enumerated()), id: \.offset) { _, s in
                    NavigationLink { HuntView(id: Hunt.int(s["id"]) ?? 0) } label: { HuntSearchRow(s: s) }
                }
                if !emptySearches.isEmpty {
                    DisclosureGroup("Nothing found yet (\(emptySearches.count))", isExpanded: $showEmpty) {
                        ForEach(Array(emptySearches.enumerated()), id: \.offset) { _, s in
                            NavigationLink { HuntView(id: Hunt.int(s["id"]) ?? 0) } label: { HuntSearchRow(s: s) }
                        }
                    }
                }
            } footer: {
                Text("Each search looks for new candidates on its schedule and ranks them by your criteria; a candidate is scored once per criterion.")
            }
            if !completedSearches.isEmpty || !completedGroups.isEmpty {
                Section {
                    DisclosureGroup("Completed (\(completedSearches.count + completedGroups.count))", isExpanded: $showCompleted) {
                        ForEach(Array(completedGroups.enumerated()), id: \.offset) { _, g in
                            NavigationLink { HuntGroupPage(id: Hunt.int(g["id"]) ?? 0) } label: { HuntGroupCard(g: g) }
                        }
                        ForEach(Array(completedSearches.enumerated()), id: \.offset) { _, s in
                            NavigationLink { HuntView(id: Hunt.int(s["id"]) ?? 0) } label: { HuntSearchRow(s: s) }
                        }
                    }
                }
            }
            Section { Button { adding = true } label: { Label("New search", systemImage: "plus.circle") } }
        }
        .navigationTitle(label)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { askAI = true } label: { Image(systemName: "sparkles") }
            }
        }
        .task { await load() }
        .refreshable { await load() }
        .sheet(isPresented: $adding) { HuntSettingsSheet(search: nil, newKind: kind ?? "other") { await load() } }
        .sheet(isPresented: $askAI) { AskAIView(kind: "search") { await load() } }
        .trackScreen("Searches: " + label)
    }

    private var summary: String {
        var t = "\(openAll.count) search\(openAll.count == 1 ? "" : "es")"
        if !emptySearches.isEmpty { t += " (\(emptySearches.count) with nothing yet)" }
        if !completedSearches.isEmpty { t += " · \(completedSearches.count) completed" }
        if let newest = shown.compactMap({ Hunt.date($0["last_run_at"]) }).max() {
            t += " · checked " + newest.formatted(.relative(presentation: .named))
        }
        let alerts = shown.reduce(0) { $0 + (Hunt.int($1["alerts"]) ?? 0) }
        if alerts > 0 { t += " · \(alerts) at a target / new low" }
        return t
    }

    private func load() async {
        do {
            let d = try await API(creds: store.creds).rpc("app_hunts")
            items = (try JSONSerialization.jsonObject(with: d) as? [[String: Any]]) ?? []
            error = nil
        } catch { self.error = APIError.describe(error) }
        if kind == "product", let d = try? await API(creds: store.creds).rpc("app_hunt_home"),
           let h = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] {
            groups = h["groups"] as? [[String: Any]] ?? []
        }
    }
}

/// A group of product searches bought together under one budget: what's used, the picked items, when checked.
struct HuntGroupCard: View {
    let g: [String: Any]

    var body: some View {
        let plan = g["plan"] as? [String: Any]
        let picked = plan?["picked"] as? [[String: Any]] ?? []
        let used = (Hunt.num(plan?["total"]) ?? 0) + (Hunt.num(plan?["spent"]) ?? 0)
        let budget = Hunt.money(g["budget_usd"]) ?? "–"
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(g["name"] as? String ?? "Group").font(.headline)
                if g["completed_at"] is String { Text("completed").font(.caption).foregroundStyle(.green) }
                Spacer()
                if plan != nil {
                    Text((Hunt.money(used) ?? "$0") + " used / " + budget).font(.subheadline.monospacedDigit())
                } else {
                    Text("budget " + budget).font(.subheadline).foregroundStyle(.secondary)
                }
            }
            if plan == nil { Text("The plan is worked out after the next run.").font(.caption).foregroundStyle(.secondary) }
            if let s = plan?["short"] as? String { Text("Fewer items: " + s).font(.caption).foregroundStyle(.orange) }
            ForEach(Array(picked.enumerated()), id: \.offset) { _, p in
                HuntGroupCardItem(p: p)
            }
            Text(Hunt.checked(g["last_run_at"])).font(.caption2).foregroundStyle(.secondary)
        }
    }
}

struct HuntGroupCardItem: View {
    let p: [String: Any]

    var body: some View {
        // the plan's total is with tax, so each item is too
        let price = (Hunt.money(p["cost"] ?? p["price"]) ?? "–") + (p["tax"] != nil ? " w/ tax" : "")
            + ((p["store"] as? String).map { " · \($0)" } ?? "")
        let deal = p["deal"] as? String
        HStack(spacing: 6) {
            Text(Hunt.short(p["title"] as? String ?? "", 34)).lineLimit(1)
            if let deal, deal.lowercased() == "great deal" || deal.lowercased() == "good deal" { HuntBadge(text: Hunt.cap(deal)) }
            Spacer(minLength: 4)
            Text(price).foregroundStyle(.secondary).lineLimit(1)
        }
        .font(.caption)
    }
}

/// A group's plan: the summary first, the picked items (Bought / Skip), the other searches with why, the budget and
/// minimum items, the plan history. The PC recomputes the plan within ~1 minute of an edit (plan_at moves).
struct HuntGroupPage: View {
    @EnvironmentObject var store: Store
    let id: Int
    @State private var g: [String: Any] = [:]
    @State private var error: String?
    @State private var budget = ""
    @State private var minItems = 1
    @State private var filled = false
    @State private var waiting = false
    @State private var buying: [String: Any]?
    @State private var paid = ""
    @State private var open: HuntLink?
    @State private var showHistory = false
    // the settings Save's own state, shown on the button (the page's error / updating lines are scrolled off by then)
    @State private var saving = false
    @State private var savedFlash = false
    @State private var savedCount = 0
    @State private var settingsPending = false
    @State private var saveError: String?
    @FocusState private var budgetFocused: Bool

    private var plan: [String: Any]? { g["plan"] as? [String: Any] }
    private var picked: [[String: Any]] { plan?["picked"] as? [[String: Any]] ?? [] }
    private var others: [[String: Any]] { plan?["others"] as? [[String: Any]] ?? [] }
    private var history: [[String: Any]] { g["history"] as? [[String: Any]] ?? [] }
    private var planAt: String { g["plan_at"] as? String ?? "" }

    var body: some View {
        List {
            if let error { Text(error).font(.footnote).foregroundStyle(.red) }
            Section { summary }
            if !picked.isEmpty {
                Section(plan?["short"] is String ? "Best with fewer items" : "The plan") {
                    ForEach(Array(picked.enumerated()), id: \.offset) { _, p in pickedRow(p) }
                }
            }
            if !others.isEmpty {
                Section("Other searches") {
                    ForEach(Array(others.enumerated()), id: \.offset) { _, o in otherRow(o) }
                }
            }
            Section {
                HStack {
                    Text("Budget")
                    Spacer()
                    TextField("750", text: $budget).keyboardType(.decimalPad).focused($budgetFocused)
                        .multilineTextAlignment(.trailing).frame(maxWidth: 120)
                }
                Stepper("At least \(minItems) item\(minItems == 1 ? "" : "s")", value: $minItems, in: 1...20)
                Button { Task { await saveSettings() } } label: { saveLabel }
                    .disabled(saving)
                    .sensoryFeedback(.success, trigger: savedCount)
                if let saveError { Text(saveError).font(.footnote).foregroundStyle(.red) }
            } footer: {
                if let m = plan?["method"] as? String { Text(m) }
            }
            Section {
                if let done = Hunt.date(g["completed_at"]) {
                    Button { Task { await complete(false) } } label: { Label("Reopen", systemImage: "arrow.uturn.backward.circle") }
                    Text("Completed " + done.formatted(date: .abbreviated, time: .omitted) + ": the plan and its searches no longer run.")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Button { Task { await complete(true) } } label: { Label("Mark completed", systemImage: "checkmark.circle") }
                }
            } footer: {
                if !(g["completed_at"] is String) { Text("Done buying: the plan stops and its searches are completed too (except ones another open group uses). Reopen brings them back.") }
            }
            if !history.isEmpty {
                Section {
                    DisclosureGroup("Plan history (\(history.count))", isExpanded: $showHistory) {
                        ForEach(Array(history.enumerated()), id: \.offset) { _, h in historyRow(h) }
                    }
                }
            }
        }
        .navigationTitle(g["name"] as? String ?? "Group")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .refreshable { await load() }
        .navigationDestination(item: $open) { l in HuntCandidateLoader(link: l) }
        .alert("Bought", isPresented: Binding(get: { buying != nil }, set: { if !$0 { buying = nil } })) {
            TextField("Price paid", text: $paid).keyboardType(.decimalPad)
            Button("Save") {
                if let b = buying {
                    let price = Double(paid.replacingOccurrences(of: "$", with: "").trimmingCharacters(in: .whitespaces))
                    Task { await mark(b["search_id"], "bought", price: price, candidate: b["candidate_id"]) }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The price you paid for " + Hunt.short(buying?["title"] as? String ?? "it", 60))
        }
        .trackScreen("Search group")
    }

    @ViewBuilder private var summary: some View {
        if let plan {
            let total = Hunt.num(plan["total"]) ?? 0
            let spent = Hunt.num(plan["spent"]) ?? 0
            let of = Hunt.money(plan["budget"] ?? g["budget_usd"]) ?? "–"
            HStack(alignment: .firstTextBaseline) {
                Text(Hunt.money(total + spent) ?? "$0").font(.title2.bold().monospacedDigit())
                Text((plan["with_tax"] as? Bool == true ? "with tax, of " : "of ") + of).foregroundStyle(.secondary)
                Spacer()
                if let l = Hunt.money(plan["left"]) { Text(l + " left").font(.subheadline) }
            }
            Text(countLine(plan)).font(.caption).foregroundStyle(.secondary)
            if let s = plan["short"] as? String {
                Label(Hunt.cap(s) + ": these are the best picks with fewer items.", systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange)
            }
        } else {
            Text("No plan yet: the PC works it out after the next run.").foregroundStyle(.secondary)
        }
        if waiting {
            HStack(spacing: 8) { ProgressView(); Text("Updating the plan…") }.font(.caption)
        }
        Text(Hunt.checkedAt((g["searches"] as? [[String: Any]] ?? []).compactMap { Hunt.date($0["last_run_at"]) }.max()))
            .font(.caption2).foregroundStyle(.secondary)
    }

    private func countLine(_ plan: [String: Any]) -> String {
        let n = picked.count
        var t = "\(n) item\(n == 1 ? "" : "s") picked"
        if let s = Hunt.num(plan["spent"]), s > 0 { t += " · " + (Hunt.money(s) ?? "") + " already bought" }
        t += " · at least \(Hunt.int(plan["min_items"]) ?? Hunt.int(g["min_items"]) ?? 1)"
        return t
    }

    private func pickedRow(_ p: [String: Any]) -> some View {
        var meta: [String] = []
        if let n = p["name"] as? String { meta.append(n) }
        if let tn = p["tier_name"] as? String, let q = Hunt.num(p["quality"]) { meta.append("\(tn) · quality \(Int(q.rounded()))") }
        // the badge only for a real deal; otherwise the deal text once (no "not enough history" twice)
        let badge = (p["deal"] as? String).flatMap { ["great deal", "good deal"].contains($0.lowercased()) ? $0 : nil }
        let price = Hunt.num(p["price"])
        // "$184 + $11 tax = $195 at Walmart": the store's price as on the product page, the tax apart
        var priceLine = Hunt.money(p["price"]) ?? "–"
        if let tax = Hunt.num(p["tax"]), tax > 0 { priceLine += " + " + (Hunt.money(tax) ?? "") + " tax" }
        if let sh = Hunt.num(p["shipping"]), sh > 0 { priceLine += " + " + (Hunt.money(sh) ?? "") + " shipping" }
        if p["tax"] != nil { priceLine += " = " + (Hunt.money(p["cost"]) ?? "–") }
        if let st = p["store"] as? String { priceLine += " at " + st }
        return VStack(alignment: .leading, spacing: 4) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline) {
                    Text(p["title"] as? String ?? "").font(.subheadline).lineLimit(2)
                    Spacer()
                    Text(Hunt.money(p["cost"] ?? p["price"]) ?? "–").font(.subheadline.monospacedDigit().bold())
                }
                Text(priceLine).font(.caption.monospacedDigit())
                Text(meta.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    // value vs the watch's price-for-quality curve (#125); the deal badge is its own-history sale
                    if let v = p["value"] as? [String: Any], let l = v["label"] as? String, let t = v["title"] as? String {
                        Text(t).bold().foregroundStyle(Hunt.dealColor(l))
                    }
                    if let badge { HuntBadge(text: Hunt.cap(badge)) }
                    if (p["confirmed"] as? Bool) == true {
                        Label("price checked", systemImage: "checkmark.seal").foregroundStyle(.green)
                    }
                }
                .font(.caption)
                if let w = p["why"] as? String {
                    Text(w).font(.caption2).foregroundStyle(.secondary)
                } else if let t = p["deal_text"] as? String {
                    Text(Hunt.cap(t)).font(.caption2).foregroundStyle(.secondary)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { openItem(p["search_id"], p["candidate_id"]) }
            HStack(spacing: 16) {
                Button("Bought") {
                    paid = price.map { String(format: "%.2f", $0) } ?? ""
                    buying = p
                }
                Button("Skip") { Task { await mark(p["search_id"], "skip") } }
            }
            .buttonStyle(.borderless).font(.caption.bold())
        }
    }

    private func otherRow(_ o: [String: Any]) -> some View {
        let why = o["why"] as? String ?? ""
        let done = why == "bought" || why == "skipped"
        let ch = o["cheapest"] as? [String: Any]
        var whyText = Hunt.cap(why)
        if why == "bought" {
            whyText = "Bought"
            if let paid = Hunt.money(o["price"]) { whyText += " for " + paid }
        }
        var cheap: String?
        if let ch {
            let cost = (Hunt.money(ch["cost"] ?? ch["price"]) ?? "–") + (ch["tax"] != nil ? " with tax" : "")
            let at = (ch["store"] as? String).map { " at \($0)" } ?? ""
            cheap = "Cheapest: " + Hunt.short(ch["title"] as? String ?? "", 40) + " · " + cost + at
        }
        return VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(o["name"] as? String ?? "").font(.subheadline.bold())
                Spacer()
                if done {
                    Button("Undo") { Task { await mark(o["search_id"], nil) } }.buttonStyle(.borderless).font(.caption.bold())
                }
            }
            Text(whyText).font(.caption).foregroundStyle(why == "bought" ? .green : .secondary)
            if let cheap {
                Text(cheap).font(.caption).foregroundStyle(.secondary)
                    .contentShape(Rectangle())
                    .onTapGesture { openItem(o["search_id"], ch?["candidate_id"]) }
            }
        }
    }

    private func historyRow(_ h: [String: Any]) -> some View {
        let items = (h["items"] as? [[String: Any]] ?? []).map { Hunt.short($0["title"] as? String ?? $0["name"] as? String ?? "", 30) }
        return VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(Hunt.date(h["at"])?.formatted(.dateTime.month().day().hour().minute()) ?? "")
                Spacer()
                Text(Hunt.money(h["total"]) ?? "–").monospacedDigit()
            }
            .font(.subheadline)
            Text(items.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
        }
    }

    private func openItem(_ search: Any?, _ candidate: Any?) {
        guard let s = Hunt.int(search), let c = Hunt.int(candidate) else { return }
        open = HuntLink(search: s, candidate: c)
    }

    private func load() async {
        do {
            g = (try await Hunt.call("app_hunt_group", ["id": id], store.creds) as? [String: Any]) ?? [:]
            error = nil
            if !filled {
                filled = true
                budget = Hunt.num(g["budget_usd"]).map { String(format: "%g", $0) } ?? ""
                minItems = max(1, Hunt.int(g["min_items"]) ?? 1)
            }
        } catch { self.error = APIError.describe(error) }
    }

    /// Save -> Saving… (spinner) -> ✓ Saved (green, haptic) -> Saved · updating the plan… -> Save.
    @ViewBuilder private var saveLabel: some View {
        if saving {
            HStack(spacing: 8) { ProgressView(); Text("Saving…") }.foregroundStyle(.secondary)
        } else if savedFlash {
            Label("Saved", systemImage: "checkmark.circle.fill").foregroundStyle(.green).fontWeight(.semibold)
        } else if settingsPending && waiting {
            HStack(spacing: 8) { ProgressView(); Text("Saved · updating the plan…") }.foregroundStyle(.secondary)
        } else {
            Text("Save")
        }
    }

    private func saveSettings() async {
        budgetFocused = false
        var p: [String: Any] = ["id": id, "min_items": minItems]
        if let b = Double(budget.replacingOccurrences(of: "$", with: "").trimmingCharacters(in: .whitespaces)) { p["budget_usd"] = b }
        saving = true
        saveError = nil
        settingsPending = true
        await edit(p) { ok in
            withAnimation { saving = false; savedFlash = ok }
            if ok {
                savedCount += 1
                Task {
                    try? await Task.sleep(for: .seconds(1.5))
                    withAnimation { savedFlash = false }
                }
            } else {
                saveError = error
            }
        }
        saving = false
        settingsPending = false
    }

    /// Completed stops the plan and completes its searches; reopening brings back the ones it completed.
    private func complete(_ on: Bool) async {
        do {
            if let r = try await Hunt.call("app_hunt_group", ["id": id, "completed": on], store.creds) as? [String: Any] { g = r }
            error = nil
        } catch { self.error = APIError.describe(error) }
    }

    /// Bought / skip / undo (state nil clears) for one search of the group.
    private func mark(_ search: Any?, _ state: String?, price: Double? = nil, candidate: Any? = nil) async {
        guard let s = Hunt.int(search) else { return }
        var p: [String: Any] = ["id": id, "search_id": s, "state": state.map { $0 as Any } ?? NSNull()]
        if let price { p["price"] = price }
        if let c = Hunt.int(candidate) { p["candidate_id"] = c }
        await edit(p)
    }

    /// Saves, then reloads every 10 s until the PC has recomputed the plan (plan_at moves), up to 2 minutes.
    /// `saved` runs once the save itself is done (true) or failed (false), before the wait for the new plan.
    private func edit(_ p: [String: Any], saved: ((Bool) -> Void)? = nil) async {
        let before = planAt
        do {
            if let r = try await Hunt.call("app_hunt_group", p, store.creds) as? [String: Any] { g = r }
            error = nil
        } catch {
            self.error = APIError.describe(error)
            saved?(false)
            return
        }
        saved?(true)
        waiting = true
        for _ in 0..<12 {
            try? await Task.sleep(for: .seconds(10))
            if Task.isCancelled { break }
            await load()
            if planAt != before { break }
        }
        waiting = false
    }
}

/// One search: the ranked candidates (open / shortlist / dismissed), criteria, settings, runs.
struct HuntView: View {
    @EnvironmentObject var store: Store
    let id: Int
    @State private var data: [String: Any] = [:]
    @State private var show = "open"
    @State private var error: String?
    @State private var sheet: String?   // "link" | "settings"
    @State private var msg: String?
    @State private var showUnchecked = false
    /// When this page was opened before this visit (app_hunt_seen): candidates first seen after it get a "new" badge.
    @State private var seenBefore: Date?
    @State private var stamped = false
    /// Gift searches (#2194): list only candidates whose deadline criterion reads 'likely in time' or better.
    @State private var inTimeOnly = false

    private var search: [String: Any] { data["search"] as? [String: Any] ?? [:] }
    private var criteria: [[String: Any]] { data["criteria"] as? [[String: Any]] ?? [] }
    private var allCandidates: [[String: Any]] { data["candidates"] as? [[String: Any]] ?? [] }
    private var hasArrival: Bool { allCandidates.contains { Hunt.arrival($0) != nil } }
    /// Apartment searches (#2624): hide listings whose attrs.available date falls outside params.lease_start
    /// ('September-October 2027'); listings without a parseable date stay.
    @State private var leaseOnly = false
    private var leaseWindow: (Date, Date)? {
        guard let s = (search["params"] as? [String: Any])?["lease_start"] as? String else { return nil }
        let names = ["january", "february", "march", "april", "may", "june", "july", "august", "september", "october",
                     "november", "december"]
        // #2738: whole month names or their short forms only ('decide' / 'market' are no months), each with the year
        // after it ('December 2027 - January 2028'); a month earlier than the one before it is in the next year
        var months: [(m: Int, y: Int?)] = []
        var lastYear: Int?
        for w in s.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init) {
            if let y = Int(w), (2000...2099).contains(y) {
                for i in months.indices where months[i].y == nil { months[i].y = y }
                lastYear = y
            } else if let i = names.firstIndex(where: { $0 == w || ($0.hasPrefix(w) && (w.count == 3 || w == "sept")) }) {
                months.append((i, nil))
            }
        }
        guard let fallback = lastYear, !months.isEmpty else { return nil }
        var keys: [Int] = []   // months since year 0
        for (m, y) in months {
            var k = (y ?? fallback) * 12 + m
            if let p = keys.last, k < p { k += 12 }
            keys.append(k)
        }
        let cal = Calendar.current
        guard let lo = keys.min(), let hi = keys.max(),
              let a = cal.date(from: DateComponents(year: lo / 12, month: lo % 12 + 1, day: 1)),
              let b = cal.date(from: DateComponents(year: (hi + 1) / 12, month: (hi + 1) % 12 + 1, day: 1)) else { return nil }
        return (a, b)
    }
    private func fitsLease(_ c: [String: Any]) -> Bool {
        guard let w = leaseWindow, let v = (c["attrs"] as? [String: Any])?["available"] as? String else { return true }
        if v.lowercased() == "now" { return false }
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.locale = Locale(identifier: "en_US_POSIX")
        guard let d = f.date(from: String(v.prefix(10))) else { return true }
        return d >= w.0 && d < w.1
    }
    private var candidates: [[String: Any]] {
        var cs = inTimeOnly ? allCandidates.filter(Hunt.inTime) : allCandidates
        if leaseOnly { cs = cs.filter(fitsLease) }
        return cs
    }
    /// A must-have not scored yet (hunt.ranked.unchecked): kept out of the ranking, likeliest to pass first.
    private var unchecked: [[String: Any]] { data["unchecked"] as? [[String: Any]] ?? [] }
    private var runs: [[String: Any]] { data["runs"] as? [[String: Any]] ?? [] }
    private var overallBar: Int {
        Hunt.int(((search["params"] as? [String: Any])?["good_enough"] as? [String: Any])?["overall"]) ?? 65
    }

    /// "Checked 11:52 PM · 7 of 10 stores · 39 new products" (the last run's note, no raw exception text).
    private var statusLine: some View {
        let note = (runs.first?["note"] as? String) ?? (search["last_note"] as? String)
        var t = "Not run yet"
        if let at = Hunt.date(search["last_run_at"]) {
            t = "Checked " + (Calendar.current.isDateInToday(at)
                              ? at.formatted(date: .omitted, time: .shortened)
                              : at.formatted(.dateTime.month().day().hour().minute()))
        }
        if let n = note.map(Hunt.cleanNote), !n.isEmpty { t += " · " + n }
        return Text(t).font(.caption)
    }

    /// The venture search (#1689) lists its ideas on its own page (VentureView); here only its criteria and runs, none
    /// of the listing / price / tier / completed parts (the user 12-17: "Seems to think this is product").
    private var isVenture: Bool { search["kind"] as? String == "venture" }

    /// hunt.search.tiers (scripts/hunt_tiers.py): quality tiers and what the price buys between them.
    private var tiers: [String: Any]? { search["tiers"] as? [String: Any] }

    var body: some View {
        List {
            if let error { Text(error).font(.footnote).foregroundStyle(.red) }
            if !data.isEmpty && !isVenture {
                Section {
                    AISummaryCard(headline: tiers?["headline"] as? String, notes: tiers?["lines"] as? [String] ?? [],
                                  status: (tiers?["headline"] as? String) == nil
                                      ? .working("Tiers appear once candidates pass every must-have and are fully scored.") : .ready)
                        .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
                }
            }
            let proposed = criteria.filter { $0["status"] as? String == "proposed" }
            if !proposed.isEmpty {
                // #1064 step 2: the AI's criteria proposals answered here, not two taps down under Criteria
                Section {
                    ForEach(Array(proposed.prefix(3).enumerated()), id: \.offset) { _, c in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(c["label"] as? String ?? "").font(.subheadline.bold())
                            if let w = c["why"] as? String, !w.isEmpty { Text(w).font(.caption).foregroundStyle(.secondary).lineLimit(3) }
                            HStack {
                                Button("Approve") { Task { await criterion(c, "approve") } }.buttonStyle(.borderedProminent)
                                Button("Reject") { Task { await criterion(c, "reject") } }.buttonStyle(.bordered)
                            }
                        }
                    }
                    if proposed.count > 3 {
                        NavigationLink("All \(proposed.count) proposals") { HuntCriteriaPage(searchID: id) }
                    }
                } header: { Text("To approve (\(proposed.count))") }
            }
            Section {
                NavigationLink { HuntCriteriaPage(searchID: id) } label: {
                    HStack {
                        Label("Criteria", systemImage: "list.bullet.rectangle")
                        Spacer()
                        let active = criteria.filter { $0["status"] as? String == "active" }.count
                        let proposed = criteria.filter { $0["status"] as? String == "proposed" }.count
                        Text(proposed > 0 ? "\(active) · \(proposed) to approve" : "\(active)")
                            .font(.callout).foregroundStyle(proposed > 0 ? .orange : .secondary)
                    }
                }
                if let r = runs.first, r["details"] is [String: Any] {
                    NavigationLink { HuntRunPage(run: r) } label: { statusLine }
                } else {
                    statusLine
                }
                HStack {
                    if let msg { Text(msg).font(.caption2).foregroundStyle(.secondary) }
                    Spacer()
                    Button("Run now") { Task { await run() } }.buttonStyle(.bordered)
                }
            }
            if let t = search["timing"] as? [String: Any], let lines = t["lines"] as? [String] {
                Section("Best time to sign") {
                    NavigationLink { HuntTimingPage(timing: t) } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(Array(lines.dropLast().enumerated()), id: \.offset) { _, l in Text(l).font(.callout) }
                        }
                    }
                }
            }
            if !isVenture {
            Section {
                PickerRow(label: "Show", selection: $show,
                          options: [("open", "By tier"), ("quality", "Quality"), ("price", "Price"),
                                    ("cheap", "Cheapest good enough"), ("shortlist", "Shortlist"),
                                    ("dismissed", "Dismissed (\(Hunt.int(data["dismissed"]) ?? 0))")])
                if hasArrival {
                    Toggle("Only what arrives in time (\(allCandidates.filter(Hunt.inTime).count))", isOn: $inTimeOnly)
                }
                if leaseWindow != nil, let ls = (search["params"] as? [String: Any])?["lease_start"] as? String {
                    Toggle("Hide listings free outside \(ls) (\(allCandidates.filter { !fitsLease($0) }.count))", isOn: $leaseOnly)
                }
                if candidates.isEmpty { Text("Nothing here yet.").foregroundStyle(.secondary) }
                if show == "open" {
                    // one row per tier (#263): the tier, its cheapest product; tap in for the tier's products
                    ForEach(tierGroups, id: \.tier) { g in
                        NavigationLink {
                            HuntTierPage(name: g.name, members: g.members) { i, c in
                                AnyView(candidateLink(i, c))
                            }
                        } label: { tierRow(g) }
                    }
                } else {
                    ForEach(Array(candidates.enumerated()), id: \.offset) { i, c in
                        candidateLink(i + 1, c)
                    }
                }
            } footer: {
                if let m = tiers?["method"] as? String { Text(m) }
            }
            if show == "open" {
                // not fully scored (#288): own section, so a high partial score doesn't read as the tiers' runner-up
                // Worth checking (#294): a number the listing doesn't give and the AI couldn't estimate, the rest at
                // the top tier's level (attrs._check, scripts/hunt_tiers.py)
                let checking = candidates.filter { $0["tier"] as? [String: Any] == nil && Self.check($0) != nil }
                if !checking.isEmpty {
                    Section {
                        ForEach(Array(checking.enumerated()), id: \.offset) { i, c in
                            NavigationLink { HuntCandidatePage(candidate: c, product: search["kind"] as? String == "product", mine: mine(c)) { await load() } } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    row(i + 1, c)
                                    if let l = Self.check(c)?["line"] as? String { Text(l).font(.caption2).foregroundStyle(.orange) }
                                }
                            }
                            .modifier(TriageSwipes(c: c) { await triage(c, $0) })
                        }
                    } header: {
                        Text("Worth checking (\(checking.count))")
                    } footer: {
                        Text("Promising, but a number the tiers need isn't on the listing and the AI couldn't estimate it. Check it yourself; the range is its quality with that number at worst and best.")
                    }
                }
                let untiered = candidates.filter { $0["tier"] as? [String: Any] == nil && Self.check($0) == nil }
                if !untiered.isEmpty {
                    Section {
                        ForEach(Array(untiered.enumerated()), id: \.offset) { i, c in
                            candidateLink(i + 1, c)
                        }
                    } header: {
                        Text("Not in a tier yet (\(untiered.count))")
                    } footer: {
                        Text("A criterion isn't scored yet (often square footage or bathrooms the listing doesn't give, waiting for an AI estimate), so the quality here is over fewer criteria and can run higher than it would fully scored. They join a tier once every criterion has a score.")
                    }
                }
            }
            if let n = Hunt.int(data["unchecked_n"]), n > 0 {
                Section {
                    DisclosureGroup("Not checked yet (\(n))", isExpanded: $showUnchecked) {
                        ForEach(Array(unchecked.enumerated()), id: \.offset) { i, c in
                            candidateLink(i + 1, c)
                        }
                    }
                } footer: {
                    Text("A must-have isn't scored yet, so these don't rank, count as good enough or join a group plan. Checked a few a run, likeliest first.")
                }
            }
            }
            if search["kind"] as? String == "product", let sites = data["sites"] as? [[String: Any]], !sites.isEmpty {
                Section {
                    NavigationLink { HuntStoresPage(sites: sites) } label: {
                        let blocked = sites.filter { Hunt.date($0["blocked_until"]).map { $0 > Date() } ?? false }.count
                        LabeledContent("Stores read directly", value: blocked > 0 ? "\(sites.count - blocked) ok · \(blocked) blocked" : "\(sites.count) ok")
                    }
                }
            }
            if isVenture {
                Section {
                    Button { sheet = "settings" } label: { Label("Search settings", systemImage: "slider.horizontal.3") }
                } footer: {
                    Text("The ideas, their versions, forums and outreach approvals are on the Venture ideas page.")
                }
            } else {
            Section {
                Button { sheet = "bar" } label: {
                    HStack {
                        Label("Good enough bar", systemImage: "checkmark.seal")
                        Spacer()
                        Text("quality \(overallBar)").foregroundStyle(.secondary)
                    }
                }
                Button { sheet = "link" } label: { Label("Add a link", systemImage: "link.badge.plus") }
                Button { sheet = "settings" } label: { Label("Search settings", systemImage: "slider.horizontal.3") }
            }
            Section {
                if let done = Hunt.date(search["completed_at"]) {
                    Button { Task { await complete(false) } } label: { Label("Reopen", systemImage: "arrow.uturn.backward.circle") }
                    Text("Completed " + done.formatted(date: .abbreviated, time: .omitted) + ": it no longer runs.")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Button { Task { await complete(true) } } label: { Label("Mark completed", systemImage: "checkmark.circle") }
                }
            } footer: {
                if !(search["completed_at"] is String) { Text("Done with it (bought, found or no longer needed): it stops running and moves under Completed.") }
            }
            }
        }
        .navigationTitle(isVenture ? "Criteria and runs" : (search["name"] as? String ?? "Search"))
        .task(id: show) { await load() }
        .refreshable { await load() }
        .sheet(item: Binding(get: { sheet.map { ResumeSheet.Mode(kind: $0) } }, set: { sheet = $0?.kind })) { m in
            if m.kind == "link" {
                ResumeSheet(title: "Add a link", prompt: "A listing / product link (a note after it on a new line is fine)") { text in
                    let parts = text.split(separator: "\n", maxSplits: 1).map { String($0).trimmingCharacters(in: .whitespaces) }
                    do {
                        _ = try await Hunt.call("app_hunt_candidate", ["search_id": id, "url": parts.first ?? "",
                                                                       "note": parts.count > 1 ? parts[1] : ""], store.creds)
                        await load(); return true
                    } catch { self.error = APIError.describe(error); return false }
                }
            } else if m.kind == "bar" {
                HuntBarSheet(title: "Good enough bar", initial: String(overallBar), placeholder: "65",
                             footer: "Cheapest good enough lists products whose quality (every criterion but price) reaches this, and every criterion its own bar, first, cheapest first. Empty = 65.") { v in
                    do {
                        let bar: Any = v.map { $0 as Any } ?? NSNull()
                        _ = try await Hunt.call("app_hunt_save", ["id": id, "good_enough": ["overall": bar]], store.creds)
                        await load(); return true
                    } catch { self.error = APIError.describe(error); return false }
                }
            } else {
                HuntSettingsSheet(search: search) { await load() }
            }
        }
    }

    /// A supplement watch (#248): whether c is the product I take (params.mine); nil for other watches.
    private func mine(_ c: [String: Any]) -> Bool? {
        guard let p = search["params"] as? [String: Any], p["supplement"] != nil else { return nil }
        return Hunt.int(p["mine"]) != nil && Hunt.int(p["mine"]) == Hunt.int(c["id"])
    }

    /// A candidate row: tap opens it; swipe right shortlists (or un-stars), swipe left dismisses (or restores) (#1064).
    private func candidateLink(_ rank: Int, _ c: [String: Any]) -> some View {
        NavigationLink { HuntCandidatePage(candidate: c, product: search["kind"] as? String == "product", mine: mine(c)) { await load() } } label: { row(rank, c) }
            .modifier(TriageSwipes(c: c) { await triage(c, $0) })
    }

    private func triage(_ c: [String: Any], _ status: String) async {
        do {
            _ = try await Hunt.call("app_hunt_candidate", ["id": Hunt.int(c["id"]) ?? 0, "status": status], store.creds)
            await load()
        } catch { self.error = APIError.describe(error) }
    }

    private func criterion(_ c: [String: Any], _ action: String) async {
        do {
            _ = try await Hunt.call("app_hunt_criterion", ["id": Hunt.int(c["id"]) ?? 0, "action": action], store.creds)
            await load()
        } catch { self.error = APIError.describe(error) }
    }

    private func row(_ rank: Int, _ c: [String: Any]) -> some View {
        let excluded = c["excluded"] as? Bool ?? false
        let scored = Hunt.int(c["scored"]) ?? 0, total = Hunt.int(c["criteria"]) ?? 0
        let attrs = c["attrs"] as? [String: Any] ?? [:]
        let pr = attrs["_price"] as? [String: Any]
        let product = search["kind"] as? String == "product"
        let badge = (pr?["deal"] as? [String: Any])?["badge"] as? String
        let good = c["good"] as? [String: Any]
        let cheap = show == "cheap"
        let failing = cheap && (good?["ok"] as? Bool) == false
        let unverified = (good?["unverified"] as? Bool) == true
        let claimed = (c["claimed"] as? Bool) == true   // a must-have passed on the listing's own word only
        let isUnchecked = (c["unchecked"] as? Bool) == true
        let tier = c["tier"] as? [String: Any]   // attrs._tier: quality tier, best value, the value line
        return HStack(alignment: .top, spacing: 8) {
            Text("\(rank)").font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(width: 22, alignment: .trailing)
            VStack(alignment: .leading, spacing: 2) {
                if cheap {   // the verified price first
                    HStack(spacing: 6) {
                        Text(Hunt.money(pr?["now"] ?? c["price"]) ?? "—").font(.subheadline.bold().monospacedDigit())
                        if let badge { HuntBadge(text: badge) }
                        if unverified { Text("unverified").font(.caption2.bold()).foregroundStyle(.orange) }
                    }
                }
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if let seenBefore, let f = Hunt.date(c["first_seen"]), f > seenBefore {
                        Text("new").font(.caption2.bold()).foregroundStyle(.blue)
                    }
                    Text(c["title"] as? String ?? "").font(.subheadline).lineLimit(2).strikethrough(excluded)
                }
                if mine(c) == true { Text("You take this one").font(.caption2.bold()).foregroundStyle(Theme.good) }
                HStack(spacing: 6) {
                    if !cheap, let p = Hunt.money(c["price"]) { Text(p) }
                    if let pr {
                        // the product watch: best offer's store, how many stores, the deal badge vs its own history
                        if let st = pr["store"] as? String { Text(st).lineLimit(1) }
                        if let n = Hunt.int(pr["stores"]), n > 1 { Text("\(n) stores") }
                        if !cheap, let badge { HuntBadge(text: badge) }
                    }
                    if attrs["_alert"] != nil { Image(systemName: "bell.fill").foregroundStyle(.green) }
                    if let v = attrs["_value"] as? [String: Any], let l = v["label"] as? String,
                       v["partial"] as? Bool != true, l != "typical value" {
                        // products: price vs the watch's price-for-quality curve (scripts/hunt_value.py, #125)
                        Text(product ? (v["title"] as? String ?? l) : l).foregroundStyle(Hunt.dealColor(l))
                    }
                    if let d = attrs["_deal"] as? [String: Any], let l = d["label"] as? String,
                       l != "typical", l != "pricey" {
                        Text(l).foregroundStyle(Hunt.dealColor(l))
                    }
                    if c["status"] as? String == "shortlist" { Image(systemName: "star.fill").foregroundStyle(.yellow) }
                    // not re-seen by the scraper for 3+ days (likely gone; app_hunt sorts these last, #2624)
                    if let d = Hunt.int(c["seen_days"]), d >= 3 { Text("seen \(d) d ago").foregroundStyle(.orange) }
                    if let a = Hunt.arrival(c) {
                        let al = Hunt.arrivalLabel(a), l = al.0, col = al.1
                        Text(l).foregroundStyle(col).lineLimit(1)
                    }
                    if claimed { Text("Claimed").bold().foregroundStyle(.orange) }
                    if isUnchecked, let t = (attrs["_triage"] as? [String: Any])?["verdict"] as? String, t == "likely" {
                        Text("title fits")
                    }
                    if !failing, scored < total { Text("\(scored)/\(total) scored") }
                }
                .font(.caption).foregroundStyle(.secondary)
                if let sc = pr?["scam"] as? [String: Any], let t = sc["text"] as? String {
                    Text(t).font(.caption2).foregroundStyle(.red).lineLimit(2)
                }
                if failing {
                    Text(failText(good)).font(.caption2).foregroundStyle(.secondary)
                } else if let line = tier?["line"] as? String {
                    Text(line).font(.caption2).foregroundStyle((tier?["best"] as? Bool) == true ? .green : .secondary)
                }
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                HuntChip(v: Hunt.num(c["total"]))   // quality: every criterion but price
                if let tn = tier?["name"] as? String {
                    Text(tn).font(.caption2.bold()).foregroundStyle(Hunt.int(tier?["tier"]) == 1 ? .green : .secondary)
                }
            }
        }
        .opacity(failing ? 0.55 : 1)
    }

    /// attrs._check: Worth checking (#294).
    static func check(_ c: [String: Any]) -> [String: Any]? { (c["attrs"] as? [String: Any])?["_check"] as? [String: Any] }

    struct TierGroup { let tier: Int; let name: String; let members: [[String: Any]] }

    /// By tier: the tiered candidates grouped by attrs._tier.tier, in the RPC's order (best value first within a tier).
    private var tierGroups: [TierGroup] {
        var order: [Int] = [], by: [Int: [[String: Any]]] = [:], names: [Int: String] = [:]
        for c in candidates {
            guard let t = c["tier"] as? [String: Any], let n = Hunt.int(t["tier"]) else { continue }
            if by[n] == nil { order.append(n) }
            by[n, default: []].append(c)
            names[n] = t["name"] as? String ?? "Tier \(n)"
        }
        return order.sorted().map { TierGroup(tier: $0, name: names[$0] ?? "Tier \($0)", members: by[$0] ?? []) }
    }

    /// A tier's row: its name, quality range and the cheapest product in it (a likely scam only when nothing else has a price).
    private func tierRow(_ g: TierGroup) -> some View {
        let priced = g.members.filter { Hunt.num($0["price"]) != nil }
            .sorted { Hunt.num($0["price"])! < Hunt.num($1["price"])! }
        let scam: ([String: Any]) -> Bool = { (($0["attrs"] as? [String: Any])?["_price"] as? [String: Any])?["scam"] != nil }
        let cheapest = priced.first { !scam($0) } ?? priced.first
        let qs = g.members.compactMap { Hunt.num($0["total"]) }
        return VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(g.name).font(.headline).foregroundStyle(g.tier == 1 ? .green : .primary)
                Spacer()
                if let lo = qs.min(), let hi = qs.max() {
                    Text(Int(lo.rounded()) == Int(hi.rounded()) ? "quality \(Int(lo.rounded()))" : "quality \(Int(lo.rounded()))-\(Int(hi.rounded()))")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if let c = cheapest {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(Hunt.money(c["price"]) ?? "").font(.subheadline.bold().monospacedDigit())
                    Text(c["title"] as? String ?? "").font(.subheadline).lineLimit(1)
                }
                if let st = ((c["attrs"] as? [String: Any])?["_price"] as? [String: Any])?["store"] as? String {
                    Text("Cheapest in the tier · \(st)").font(.caption2).foregroundStyle(.secondary)
                }
                if scam(c) { Text("Likely scam listing").font(.caption2).foregroundStyle(.red) }
            } else {
                Text("No current price").font(.caption).foregroundStyle(.secondary)
            }
            let inTime = g.members.filter(Hunt.inTime).count
            Text("\(g.members.count) product\(g.members.count == 1 ? "" : "s")"
                 + (hasArrival && !inTimeOnly ? " · \(inTime) likely in time" : ""))
                .font(.caption2).foregroundStyle(.secondary)
        }
    }

    /// Why a candidate isn't good enough: what failed, or how many criteria are scored so far.
    private func failText(_ good: [String: Any]?) -> String {
        if let f = good?["failed"] as? String, !f.isEmpty { return Hunt.cap(f) }
        return "\(Hunt.int(good?["scored"]) ?? 0)/\(Hunt.int(good?["of"]) ?? 0) scored"
    }

    private func load() async {
        if !stamped, let r = try? await Hunt.call("app_hunt_seen", ["id": id], store.creds) as? [String: Any] {
            stamped = true
            seenBefore = Hunt.date(r["previous"])
        }
        do {
            data = (try await Hunt.call("app_hunt", ["id": id, "show": show], store.creds) as? [String: Any]) ?? [:]
            error = nil
        } catch { self.error = APIError.describe(error) }
    }

    /// Completed stops the search (active = false) and lists it under Completed; reopening makes it active again.
    private func complete(_ on: Bool) async {
        do {
            _ = try await Hunt.call("app_hunt_save", ["id": id, "completed": on], store.creds)
            await load()
        } catch { self.error = APIError.describe(error) }
    }

    private func run() async {
        do {
            _ = try await Hunt.call("app_hunt_save", ["id": id, "run": true], store.creds)
            msg = "Queued: the PC runs it within ~10 minutes."
        } catch { self.error = APIError.describe(error) }
    }
}

/// One quality tier of a search (#263): its products by value for the tier (the RPC's order: furthest under the
/// price-for-quality curve first), by quality, or cheapest first.
/// Swipe triage on a candidate row (#1064): leading Shortlist / Unstar, trailing Dismiss / Restore.
struct TriageSwipes: ViewModifier {
    let c: [String: Any]
    let set: (String) async -> Void

    func body(content: Content) -> some View {
        let status = c["status"] as? String ?? "new"
        content
            .swipeActions(edge: .leading) {
                if status == "shortlist" {
                    Button { Task { await set("new") } } label: { Label("Unstar", systemImage: "star.slash") }.tint(.gray)
                } else if status != "dismissed" {
                    Button { Task { await set("shortlist") } } label: { Label("Shortlist", systemImage: "star.fill") }.tint(.yellow)
                }
            }
            .swipeActions(edge: .trailing) {
                if status == "dismissed" {
                    Button { Task { await set("new") } } label: { Label("Restore", systemImage: "arrow.uturn.backward") }.tint(.blue)
                } else {
                    Button { Task { await set("dismissed") } } label: { Label("Dismiss", systemImage: "xmark") }.tint(.red)
                }
            }
    }
}

struct HuntTierPage: View {
    let name: String
    let members: [[String: Any]]
    let row: (Int, [String: Any]) -> AnyView
    @State private var sort = "value"

    private var sorted: [[String: Any]] {
        switch sort {
        case "quality": return members.sorted { (Hunt.num($0["total"]) ?? -1) > (Hunt.num($1["total"]) ?? -1) }
        case "price": return members.sorted { (Hunt.num($0["price"]) ?? .infinity) < (Hunt.num($1["price"]) ?? .infinity) }
        default: return members
        }
    }

    var body: some View {
        List {
            Section {
                PickerRow(label: "Sort", selection: $sort,
                          options: [("value", "Best value"), ("quality", "Best quality"), ("price", "Cheapest")])
                ForEach(Array(sorted.enumerated()), id: \.offset) { i, c in row(i + 1, c) }
            }
        }
        .navigationTitle(name)
    }
}

/// Best time to sign for each move-in month (scripts/hunt_timing.py, hunt.search.timing): per sign month the asking
/// rent vs its trend, renter demand vs its yearly mean and the typical rent expected then; the pick is highlighted.
struct HuntTimingPage: View {
    let timing: [String: Any]
    private static let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]

    var body: some View {
        List {
            Section {
                ForEach(Array((timing["lines"] as? [String] ?? []).enumerated()), id: \.offset) { _, l in Text(l).font(.callout) }
            }
            ForEach(Array((timing["moves"] as? [[String: Any]] ?? []).enumerated()), id: \.offset) { _, m in
                Section("\(Self.months[(Hunt.int(m["month"]) ?? 1) - 1]) \(Hunt.int(m["year"]) ?? 0) move-in: sign in") {
                    ForEach(Array((m["options"] as? [[String: Any]] ?? []).enumerated()), id: \.offset) { _, o in
                        let best = o["best"] as? Bool ?? false
                        HStack {
                            Text(Self.months[(Hunt.int(o["month"]) ?? 1) - 1]).fontWeight(best ? .semibold : .regular)
                            if best { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
                            Spacer()
                            if let r = Hunt.num(o["rent_pct"]) { Text(String(format: "rent %+.1f%%", r)) }
                            if let d = Hunt.num(o["demand_pct"]) { Text(String(format: "demand %+.0f%%", d)) }
                            if let e = Hunt.money(o["expected_rent"]) { Text(e).frame(minWidth: 56, alignment: .trailing) }
                        }
                        .font(.subheadline.monospacedDigit())
                    }
                }
            }
            Section {
                if let n = Hunt.num(timing["level_now"]), let m = timing["level_month"] as? String {
                    Text("Typical asking rent now \(Hunt.money(n) ?? ""), \(m); trend \(String(format: "%+.1f", Hunt.num(timing["trend_pct"]) ?? 0))% a year.")
                }
                Text(timing["source"] as? String ?? "").foregroundStyle(.secondary)
            }
            .font(.caption)
        }
        .navigationTitle("Best time to sign")
    }
}

/// A candidate: what the source said, each criterion's score with its evidence, shortlist / dismiss with a note (the
/// AI reads the notes when it proposes criteria changes).
struct HuntCandidatePage: View {
    @EnvironmentObject var store: Store
    let candidate: [String: Any]
    var product = false
    /// a supplement watch's product (#248): whether it's the one I take; nil elsewhere
    var mine: Bool? = nil
    let changed: () async -> Void
    @State private var mineNow: Bool?
    @State private var status = ""
    @State private var note = ""
    @State private var error: String?
    @State private var saved = false

    var body: some View {
        let c = candidate
        List {
            if let m = mineNow ?? mine {
                Section {
                    Button(m ? "You take this one · undo" : "I take this one") { Task { await setMine(!m) } }
                } footer: {
                    Text("Marks your product in this supplement's watch: a clearly better or much cheaper one then shows as a switch, and its cost a day feeds your supplement costs.")
                }
            }
            if let a = Hunt.arrival(c) {
                // gift searches (#2194): decide in one tap; the feedback is what the AI learns from
                let al = Hunt.arrivalLabel(a), l = al.0, col = al.1
                Section {
                    HStack {
                        Button("Buy this one") { Task { await quick("shortlist", "Buying this one") } }.buttonStyle(.borderedProminent)
                        Button("Skip") { Task { await quick("dismissed", "Skip") } }.buttonStyle(.bordered)
                        Spacer()
                        Text(saved ? "Saved" : Hunt.cap(l)).font(.caption).foregroundStyle(saved ? .secondary : col)
                    }
                } footer: {
                    Text("Buy stars it on the Shortlist, Skip dismisses it; both save a note the search learns from. Delivery is read from the product page (score under Scores).")
                }
            }
            if product { HuntProductSections(candidate: c) }
            Section {
                HStack(alignment: .firstTextBaseline) {
                    Text(c["title"] as? String ?? "").font(.headline)
                    Spacer()
                    HuntChip(v: Hunt.num(c["total"]))
                }
                if let t = (c["attrs"] as? [String: Any])?["_tier"] as? [String: Any] {
                    // quality (every criterion but price) and its tier, apart from the price
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text((t["name"] as? String ?? "Tier") + ((t["best"] as? Bool) == true ? " · best value" : ""))
                                .font(.subheadline.bold()).foregroundStyle(Hunt.int(t["tier"]) == 1 ? .green : .primary)
                            Spacer()
                            if let q = Hunt.num(t["quality"]) {
                                Text("quality \(Int(q.rounded()))" + (Hunt.num(t["sd"]).map { " ± \(Int($0.rounded()))" } ?? ""))
                                    .font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                            }
                        }
                        if let l = t["line"] as? String { Text(l).font(.caption) }
                        if let st = t["step"] as? String { Text(st).font(.caption).foregroundStyle(.secondary) }
                    }
                } else if let l = HuntView.check(c)?["line"] as? String {
                    Text("Worth checking: " + l).font(.caption).foregroundStyle(.orange)
                } else if Hunt.num(c["total"]) != nil {
                    Text("Not in a tier yet: tiers take candidates past every must-have with every criterion scored.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let p = Hunt.money(c["price"]) { LabeledContent("Price", value: p) }
                if let v = (c["attrs"] as? [String: Any])?["_value"] as? [String: Any], let l = v["label"] as? String {
                    // attrs._value (scripts/hunt_value.py): price vs what candidates scoring like it on your criteria cost
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text((product ? v["title"] as? String ?? valueTitle(l) : valueTitle(l)) + (v["partial"] as? Bool == true ? " (so far)" : ""))
                                .font(.subheadline.bold()).foregroundStyle(Hunt.dealColor(l))
                            Spacer()
                            if let f = Hunt.money(v["fair"]) {
                                Text("typical \(f) " + (product ? "for its quality" : "at its score")).font(.subheadline).foregroundStyle(.secondary)
                            }
                        }
                        if let w = v["why"] as? String { Text(w).font(.caption).foregroundStyle(.secondary) }
                    }
                }
                if let d = (c["attrs"] as? [String: Any])?["_deal"] as? [String: Any], let l = d["label"] as? String {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(l.prefix(1).uppercased() + l.dropFirst() + " for its size + zip").font(.subheadline.bold()).foregroundStyle(Hunt.dealColor(l))
                            Spacer()
                            if let f = Hunt.money(d["fair"]) { Text("typical \(f)").font(.subheadline).foregroundStyle(.secondary) }
                        }
                        if let w = d["why"] as? String { Text(w).font(.caption).foregroundStyle(.secondary) }
                    }
                }
                if let a = c["address"] as? String { LabeledContent("Address", value: a) }
                if let s = c["summary"] as? String { Text(s).font(.callout) }
                if let u = (c["url"] as? String).flatMap(URL.init(string:)) {
                    Link(destination: u) { Label("Open the listing", systemImage: "safari") }
                }
            }
            Section("Scores") {
                let scores = c["scores"] as? [[String: Any]] ?? []
                if scores.isEmpty { Text("Not scored yet: the next run scores it.").foregroundStyle(.secondary) }
                ForEach(Array(scores.enumerated()), id: \.offset) { _, s in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(s["label"] as? String ?? "").font(.subheadline.bold())
                            if (s["unsourced"] as? Bool) == true { Text("unverified").font(.caption2.bold()).foregroundStyle(.orange) }
                            else if s["evidence"] as? String == "listing" { Text("listing only").font(.caption2.bold()).foregroundStyle(.orange) }
                            if (s["price_axis"] as? Bool) == true { Text("price, not in quality").font(.caption2).foregroundStyle(.secondary) }
                            else if (s["offer"] as? Bool) == true { Text("the offer, not in quality").font(.caption2).foregroundStyle(.secondary) }
                            Spacer()
                            HuntChip(v: Hunt.num(s["score"]))
                        }
                        if let r = s["reason"] as? String, !r.isEmpty { Text(r).font(.caption).foregroundStyle(.secondary) }
                        let links = sources(s)
                        if !links.isEmpty {
                            HStack(spacing: 10) {
                                ForEach(Array(links.enumerated()), id: \.offset) { _, x in
                                    Link(x.0, destination: x.1).font(.caption2).lineLimit(1)
                                }
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                }
            }
            let attrs = (c["attrs"] as? [String: Any] ?? [:]).filter { !$0.key.hasPrefix("_") && !($0.value is [Any]) && !($0.value is NSNull) }
            if !attrs.isEmpty {
                Section("Details") {
                    ForEach(attrs.keys.sorted(), id: \.self) { k in
                        LabeledContent(k.replacingOccurrences(of: "_", with: " ").capitalized, value: "\(attrs[k] ?? "")")
                    }
                }
            }
            Section {
                PickerRow(label: "Status", selection: $status,
                          options: [("new", "Open"), ("shortlist", "Shortlist"), ("dismissed", "Dismissed")])
                TextField("Why (the AI learns your criteria from these)", text: $note, axis: .vertical)
                Button(saved ? "Saved" : "Save") { Task { await save() } }
                if let error { Text(error).font(.footnote).foregroundStyle(.red) }
            }
        }
        .navigationTitle(product ? "Product" : "Candidate")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if status.isEmpty { status = c["status"] as? String ?? "new"; note = c["feedback"] as? String ?? "" }
        }
    }

    /// attrs._value for a product: "Good price for its scores" (the deal badge is the price-history one).
    private func valueTitle(_ l: String) -> String {
        guard product else { return Hunt.cap(l) + " for your criteria" }
        switch l {
        case "great value": return "Great price for its scores"
        case "good value": return "Good price for its scores"
        case "poor value": return "Pricey for its scores"
        default: return Hunt.cap(l.replacingOccurrences(of: " value", with: " price")) + " for its scores"
        }
    }

    /// A score's sources as (host, url), at most 4.
    private func sources(_ s: [String: Any]) -> [(String, URL)] {
        let urls = s["sources"] as? [String] ?? []
        return Array(urls.compactMap { u -> (String, URL)? in URL(string: u).map { (Hunt.host(u), $0) } }.prefix(4))
    }

    private func save() async {
        do {
            _ = try await Hunt.call("app_hunt_candidate", ["id": Hunt.int(candidate["id"]) ?? 0, "status": status, "feedback": note], store.creds)
            saved = true
            await changed()
        } catch { self.error = APIError.describe(error) }
    }

    /// Buy / Skip (#2194): the status plus a note, keeping a note already written.
    private func quick(_ s: String, _ n: String) async {
        status = s
        // #2447: a quick button's own note is replaced by the other's; only a note I wrote stays
        let t = note.trimmingCharacters(in: .whitespaces)
        if t.isEmpty || t == "Buying this one" || t == "Skip" { note = n }
        await save()
    }

    private func setMine(_ on: Bool) async {
        do {
            _ = try await Hunt.call("app_hunt_candidate", ["id": Hunt.int(candidate["id"]) ?? 0, "mine": on], store.creds)
            mineNow = on
            await changed()
        } catch { self.error = APIError.describe(error) }
    }
}

/// The criteria: active ones (tap to edit: a new rubric / target is scored again, a weight change only reranks),
/// the AI's proposals to approve or reject, the ones turned off.
struct HuntCriteriaPage: View {
    @EnvironmentObject var store: Store
    let searchID: Int
    @State private var criteria: [[String: Any]] = []
    @State private var error: String?
    @State private var editing: HuntCriterionEdit?

    var body: some View {
        List {
            if let error { Text(error).font(.footnote).foregroundStyle(.red) }
            let proposed = criteria.filter { $0["status"] as? String == "proposed" }
            if !proposed.isEmpty {
                Section {
                    ForEach(Array(proposed.enumerated()), id: \.offset) { _, c in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(c["label"] as? String ?? "").font(.subheadline.bold())
                            if let r = c["rubric"] as? String, !r.isEmpty { Text(r).font(.caption) }
                            if let w = c["why"] as? String, !w.isEmpty { Text(w).font(.caption).foregroundStyle(.secondary) }
                            let pp = c["params"] as? [String: Any]
                            if pp?["hard"] as? Bool == true, let ev = pp?["evidence"] as? String {
                                Text("Must-have · evidence: " + HuntCriterionSheet.evidenceName(ev)
                                     + ((pp?["evidence_why"] as? String).map { " · " + $0 } ?? ""))
                                    .font(.caption2).foregroundStyle(.secondary)
                            }
                            if let pr = pp?["_proposal"] as? [String: Any] {
                                let kind = pr["kind"] as? String ?? ""
                                if Hunt.int(c["replaces"]) != nil {
                                    Text((kind == "weight" ? "Changes the weight of: " : kind == "evidence" ? "Changes the evidence for: " : "Replaces: ")
                                         + label(Hunt.int(c["replaces"]))).font(.caption2).foregroundStyle(.orange)
                                }
                                Text([pr["source"] as? String, (pr["model"] as? String).map { "by " + $0 }].compactMap { $0 }.joined(separator: " · "))
                                    .font(.caption2).foregroundStyle(.tertiary)
                            } else if Hunt.int(c["replaces"]) != nil { Text("Replaces: \(label(Hunt.int(c["replaces"])))").font(.caption2).foregroundStyle(.orange) }
                            HStack {
                                Button("Approve") { Task { await act(c, "approve") } }.buttonStyle(.borderedProminent)
                                Button("Reject") { Task { await act(c, "reject") } }.buttonStyle(.bordered)
                            }
                        }
                    }
                } header: { Text("Proposed by the AI") }
            }
            Section {
                ForEach(Array(criteria.filter { $0["status"] as? String == "active" }.enumerated()), id: \.offset) { _, c in
                    Button { editing = HuntCriterionEdit(searchID: searchID, c: c) } label: { row(c) }.buttonStyle(.plain)
                }
                Button { editing = HuntCriterionEdit(searchID: searchID, c: nil) } label: { Label("Add a criterion", systemImage: "plus.circle") }
            } header: { Text("Active") } footer: {
                Text("A candidate's total is the weighted mean of its scores. Changing a rubric or target scores that criterion again; a weight change only reranks.")
            }
            let off = criteria.filter { $0["status"] as? String == "off" }
            if !off.isEmpty {
                Section("Off") {
                    ForEach(Array(off.enumerated()), id: \.offset) { _, c in
                        HStack { Text(c["label"] as? String ?? ""); Spacer(); Button("Turn on") { Task { await act(c, "on") } } }
                    }
                }
            }
        }
        .navigationTitle("Criteria")
        .task { await load() }
        .refreshable { await load() }
        .sheet(item: $editing) { e in HuntCriterionSheet(edit: e) { await load() } }
    }

    private func label(_ id: Int?) -> String {
        criteria.first { Hunt.int($0["id"]) == id }?["label"] as? String ?? "#\(id ?? 0)"
    }

    private func row(_ c: [String: Any]) -> some View {
        let m = c["method"] as? String ?? "llm"
        let how = m == "llm" ? "AI-scored" : m == "transit" ? "T + walking time" : "Number"
        var line = how + " · " + String(Hunt.int(c["scored"]) ?? 0) + " scored"
        let cp = c["params"] as? [String: Any]
        if let b = Hunt.num(cp?["bar"]) { line += " · bar " + String(Int(b)) }
        if cp?["hard"] as? Bool == true {
            line += " · must-have (out at ≤ " + String(Int(Hunt.num(cp?["hard_max"]) ?? 0)) + ")"
            if m == "llm" { line += " · evidence: " + HuntCriterionSheet.evidenceName(cp?["evidence"] as? String ?? "listing") }
        }
        if c["price_axis"] as? Bool == true { line += " · price: not in quality" }
        if m == "offer" { line = "Seller trust per offer · a gate, not in quality" }
        if m == "brand" { line = "The maker's reputation (AI with web search, 3 runs, monthly) · " + String(Hunt.int(c["scored"]) ?? 0) + " scored" }
        return VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(c["label"] as? String ?? "").font(.subheadline.bold())
                Spacer()
                Text("weight \(Hunt.num(c["weight"]).map { String(format: "%g", $0) } ?? "1")").font(.caption).foregroundStyle(.secondary)
            }
            Text(line).font(.caption).foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
    }

    private func act(_ c: [String: Any], _ action: String) async {
        do {
            _ = try await Hunt.call("app_hunt_criterion", ["id": Hunt.int(c["id"]) ?? 0, "action": action], store.creds)
            await load()
        } catch { self.error = APIError.describe(error) }
    }

    private func load() async {
        do {
            let d = try await Hunt.call("app_hunt", ["id": searchID], store.creds) as? [String: Any]
            criteria = d?["criteria"] as? [[String: Any]] ?? []
            error = nil
        } catch { self.error = APIError.describe(error) }
    }
}

struct HuntCriterionEdit: Identifiable {
    let searchID: Int
    let c: [String: Any]?
    var id: Int { Hunt.int(c?["id"]) ?? -1 }
}

/// Add / edit one criterion. AI-scored: a rubric (what 100 / 50 / 0 mean). Number: a field scaled from good (100) to
/// bad (0), optionally a hard limit. T + walking time: a destination and the minutes that score 100 / 0.
struct HuntCriterionSheet: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    let edit: HuntCriterionEdit
    let done: () async -> Void
    @State private var label = ""
    @State private var method = "llm"
    @State private var rubric = ""
    @State private var weight = 1.0
    @State private var field = "price"
    @State private var to = ""
    @State private var good = ""
    @State private var bad = ""
    @State private var hard = false
    @State private var hardMax = ""
    @State private var evidence = "listing"
    @State private var bar = ""
    @State private var error: String?
    @State private var loaded = false

    /// A must-have's evidence level in words (hunt.evidence_ok; the category's norm, #136).
    static func evidenceName(_ e: String) -> String {
        switch e {
        case "maker": return "maker's spec sheet"
        case "independent": return "independent tests / reviews"
        default: return "the listing (seller's claim)"
        }
    }

    /// The search's default bar for this criterion (hunt.good_enough): 50 for subjective AI-scored ones, else 60.
    private var defaultBar: String {
        let subjective = label.range(of: "review|reliab|noise|quiet|clean|support|warrant|brand|look|design",
                                     options: [.regularExpression, .caseInsensitive]) != nil
        return method == "llm" && subjective ? "50" : "60"
    }

    var body: some View {
        OwnStack {
            Form {
                Section {
                    TextField("Name", text: $label)
                    if edit.c == nil {
                        PickerRow(label: "Scored by", selection: $method,
                                  options: [("llm", "AI"), ("number", "Number"), ("transit", "T + walking time")])
                    }
                    Stepper("Weight \(String(format: "%g", weight))", value: $weight, in: 0...10, step: 0.5)
                    HStack {
                        Text("Bar")
                        Spacer()
                        TextField(defaultBar, text: $bar).keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing).frame(maxWidth: 80)
                    }
                } footer: {
                    Text("Good enough needs at least the bar on this criterion; empty uses the search's default. Changing it doesn't score again.")
                }
                Section {
                    switch method {
                    case "number":
                        TextField("Field (price, or a detail like sqft)", text: $field).textInputAutocapitalization(.never)
                        TextField("Scores 100 at", text: $good).keyboardType(.decimalPad)
                        TextField("Scores 0 at", text: $bad).keyboardType(.decimalPad)
                    case "transit":
                        TextField("To (a street address)", text: $to)
                        TextField("Minutes that score 100", text: $good).keyboardType(.numberPad)
                        TextField("Minutes that score 0", text: $bad).keyboardType(.numberPad)
                    default:
                        TextEditor(text: $rubric).frame(minHeight: 160)
                    }
                } header: { Text(method == "llm" ? "Rubric: what 100 / 50 / 0 mean" : "How it scores").textCase(nil) }
                if method == "llm" || method == "number" {
                    Section {
                        Toggle("Must-have", isOn: $hard)
                        if hard {
                            HStack {
                                Text("Excluded at or under")
                                Spacer()
                                TextField("20", text: $hardMax).keyboardType(.numberPad)
                                    .multilineTextAlignment(.trailing).frame(maxWidth: 80)
                            }
                            if method == "llm" {
                                PickerRow(label: "Evidence needed", selection: $evidence,
                                          options: [("listing", "Listing"), ("maker", "Maker's spec"), ("independent", "Independent")])
                                if let why = (edit.c?["params"] as? [String: Any])?["evidence_why"] as? String, !why.isEmpty {
                                    Text(why).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    } footer: {
                        Text("A must-have scoring at or under the cutoff rules the candidate out; until it's scored the candidate is \"not checked yet\" and stays out of the ranking. Evidence: what a pass needs, by the category's norm: the listing (a seller's claim is taken as true), the maker's spec sheet, or independent tests (e.g. an air purifier's CADR). Changing these doesn't score again.")
                    }
                }
                if edit.c != nil {
                    Section { Button("Turn off", role: .destructive) { Task { await off() } } }
                }
                if let error { Text(error).font(.footnote).foregroundStyle(.red) }
            }
            .navigationTitle(edit.c == nil ? "New criterion" : "Criterion")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save") { Task { await save() } } }
            }
            .onAppear(perform: fill)
        }
    }

    private func fill() {
        guard !loaded, let c = edit.c else { return }
        loaded = true
        label = c["label"] as? String ?? ""
        method = c["method"] as? String ?? "llm"
        rubric = c["rubric"] as? String ?? ""
        weight = Hunt.num(c["weight"]) ?? 1
        let p = c["params"] as? [String: Any] ?? [:]
        field = p["field"] as? String ?? "price"
        to = p["to"] as? String ?? ""
        good = Hunt.num(p["good"]).map { String(format: "%g", $0) } ?? ""
        bad = Hunt.num(p["bad"]).map { String(format: "%g", $0) } ?? ""
        hard = p["hard"] as? Bool ?? false
        hardMax = Hunt.num(p["hard_max"]).map { String(format: "%g", $0) } ?? ""
        evidence = p["evidence"] as? String ?? "listing"
        bar = Hunt.num(p["bar"]).map { String(format: "%g", $0) } ?? ""
    }

    private func save() async {
        var p: [String: Any] = ["label": label, "weight": weight]
        if let c = edit.c { p["id"] = Hunt.int(c["id"]) ?? 0 } else { p["search_id"] = edit.searchID; p["method"] = method }
        var params = edit.c?["params"] as? [String: Any] ?? [:]
        switch method {
        case "number":
            params["field"] = field; params["good"] = Double(good).map { $0 as Any } ?? NSNull()
            params["bad"] = Double(bad).map { $0 as Any } ?? NSNull()
            p["params"] = params
        case "transit":
            if params["to"] as? String != to { params["to_lat"] = nil; params["to_lon"] = nil; params["to_for"] = nil }
            params["to"] = to; params["good"] = Double(good) ?? 20; params["bad"] = Double(bad) ?? 50
            p["params"] = params
        default:
            p["rubric"] = rubric
        }
        do {
            let r = try await Hunt.call("app_hunt_criterion", p, store.creds) as? [String: Any]
            // the bar is its own edit (no re-scoring), after the save so the saved params don't overwrite it
            let old = Hunt.num((edit.c?["params"] as? [String: Any])?["bar"])
            let new = Double(bar.trimmingCharacters(in: .whitespaces))
            if let cid = Hunt.int(edit.c?["id"]) ?? Hunt.int(r?["id"]), new != old {
                let v: Any = new.map { $0 as Any } ?? NSNull()
                _ = try await Hunt.call("app_hunt_criterion", ["id": cid, "bar": v], store.creds)
            }
            // the must-have and its cutoff: their own edit too (no re-scoring)
            let op = edit.c?["params"] as? [String: Any]
            let oldHard = op?["hard"] as? Bool ?? false, oldMax = Hunt.num(op?["hard_max"])
            let newMax = Double(hardMax.trimmingCharacters(in: .whitespaces))
            if let cid = Hunt.int(edit.c?["id"]) ?? Hunt.int(r?["id"]), method == "llm" || method == "number",
               hard != oldHard || (hard && newMax != nil && newMax != oldMax) {
                var hp: [String: Any] = ["id": cid, "hard": hard]
                if let newMax { hp["hard_max"] = newMax }
                _ = try await Hunt.call("app_hunt_criterion", hp, store.creds)
            }
            // the evidence level: its own edit too (no re-scoring)
            if let cid = Hunt.int(edit.c?["id"]) ?? Hunt.int(r?["id"]), method == "llm", hard,
               evidence != (op?["evidence"] as? String ?? "listing") {
                _ = try await Hunt.call("app_hunt_criterion", ["id": cid, "evidence": evidence], store.creds)
            }
            await done(); dismiss()
        } catch { self.error = APIError.describe(error) }
    }

    private func off() async {
        do {
            _ = try await Hunt.call("app_hunt_criterion", ["id": Hunt.int(edit.c?["id"]) ?? 0, "action": "off"], store.creds)
            await done(); dismiss()
        } catch { self.error = APIError.describe(error) }
    }
}

/// A search's settings (or a new search): name, kind, what you're after, area / max price / sites, how often.
struct HuntSettingsSheet: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    let search: [String: Any]?
    var newKind = "apartment"   // a new search's kind (the category it was added from)
    let done: () async -> Void
    @State private var name = ""
    @State private var kind = "apartment"
    @State private var brief = ""
    @State private var area = ""
    @State private var maxPrice = ""
    @State private var target = ""
    @State private var sites = ""
    @State private var everyH = 12
    @State private var active = true
    @State private var error: String?
    @State private var loaded = false

    var body: some View {
        OwnStack {
            Form {
                Section {
                    TextField("Name", text: $name)
                    PickerRow(label: "Kind", selection: $kind, options: [("apartment", "Apartment"), ("product", "Product"), ("other", "Other")])
                }
                Section {
                    TextEditor(text: $brief).frame(minHeight: 110)
                } header: { Text("What you're after (the AI finds and scores by it)").textCase(nil) } footer: {
                    if search == nil { Text("A new search gets AI-proposed criteria on its first run, for you to approve.") }
                }
                Section {
                    TextField(kind == "apartment" ? "Area" : "Where / which kind", text: $area)
                    TextField("Max price", text: $maxPrice).keyboardType(.numberPad)
                    if kind == "product" {
                        TextField("Target price (a push when a product past the must-haves reaches it)", text: $target, axis: .vertical)
                            .keyboardType(.decimalPad)
                    }
                    TextField("Sites to look on first (comma-separated, e.g. amazon.com)", text: $sites).textInputAutocapitalization(.never)
                    Stepper("Runs every \(everyH) h", value: $everyH, in: 1...168)
                    Toggle("Active", isOn: $active)
                }
                if let error { Text(error).font(.footnote).foregroundStyle(.red) }
            }
            .navigationTitle(search == nil ? "New search" : "Search settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save") { Task { await save() } } }
            }
            .onAppear(perform: fill)
        }
    }

    private func fill() {
        guard !loaded else { return }
        loaded = true
        guard let s = search else {
            if ["apartment", "product", "other"].contains(newKind) { kind = newKind }
            return
        }
        name = s["name"] as? String ?? ""
        kind = s["kind"] as? String ?? "other"
        brief = s["brief"] as? String ?? ""
        let p = s["params"] as? [String: Any] ?? [:]
        area = p["area"] as? String ?? ""
        maxPrice = Hunt.num(p["max_price"]).map { String(Int($0)) } ?? ""
        target = Hunt.num(p["target_price"]).map { String(format: "%g", $0) } ?? ""
        sites = (p["sites"] as? [String] ?? []).joined(separator: ", ")
        everyH = Hunt.int(s["every_h"]) ?? 12
        active = s["active"] as? Bool ?? true
    }

    private func save() async {
        var params = search?["params"] as? [String: Any] ?? [:]
        params["area"] = nil; params["max_price"] = nil; params["sites"] = nil; params["target_price"] = nil
        if let t = Double(target), kind == "product" { params["target_price"] = t }
        if !area.isEmpty { params["area"] = area }
        if let m = Double(maxPrice) { params["max_price"] = m }
        let list = sites.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if !list.isEmpty { params["sites"] = list }
        var p: [String: Any] = ["name": name, "kind": kind, "brief": brief, "params": params, "every_h": everyH, "active": active]
        if let id = Hunt.int(search?["id"]) { p["id"] = id }
        do {
            _ = try await Hunt.call("app_hunt_save", p, store.creds)
            await done(); dismiss()
        } catch { self.error = APIError.describe(error) }
    }
}

/// A product of a product search (the product watch, 2026-12-09; idea #437): the AI's verdict first, then its best
/// offer against its price history (now / lowest seen / typical, the lowest price across stores per day), the price
/// you're waiting for (a push when an in-stock offer reaches it), and every store's offer. RPC app_hunt_offers.
struct HuntProductSections: View {
    @EnvironmentObject var store: Store
    let candidate: [String: Any]
    @State private var offers: [[String: Any]] = []
    @State private var history: [(Date, Double)] = []
    /// back-filled history from public sources (hunt.price_backfill): dated points + range summaries, by source
    @State private var backPoints: [(Date, Double, String)] = []
    @State private var backSummaries: [[String: Any]] = []
    @State private var alerts: [[String: Any]] = []
    @State private var target = ""
    @State private var saved = false
    @State private var loaded = false
    @State private var error: String?
    @State private var sel: Date?

    private var attrs: [String: Any] { candidate["attrs"] as? [String: Any] ?? [:] }
    private var price: [String: Any] { attrs["_price"] as? [String: Any] ?? [:] }
    private var deal: [String: Any]? { price["deal"] as? [String: Any] }

    /// "Brand: NutriChef, reputation 58 (rebadged generic, 1-year warranty)" + what it rests on (attrs._brand).
    @ViewBuilder private var brandLine: some View {
        if let b = attrs["_brand"] as? [String: Any], let t = b["text"] as? String {
            let sc = Hunt.num(b["score"])
            Text(t).font(.caption).foregroundStyle(sc.map { $0 < 40 } ?? false ? .orange : .secondary)
            if let why = b["why"] as? String, !why.isEmpty {
                Text(why).font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    var body: some View {
        Section {
            AISummaryCard(headline: attrs["_verdict"] as? String, notes: dealNotes,
                          status: attrs["_verdict"] == nil ? .working("The AI writes this when it first scores the product (a few products a run).") : .ready)
                .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
        }
        .task { await load() }
        Section("Price") {
            Text(Hunt.checked(price["checked_at"] ?? candidate["last_seen"])).font(.caption).foregroundStyle(.secondary)
            if let now = Hunt.num(price["now"]) {
                HStack(alignment: .firstTextBaseline) {
                    Text(Hunt.money(now) ?? "").font(.title2.bold().monospacedDigit())
                    VStack(alignment: .leading, spacing: 1) {
                        Text("at \(price["store"] as? String ?? "")").font(.subheadline)
                        if let cnd = price["condition"] as? String, cnd != "new" { Text(cnd).font(.caption).foregroundStyle(.orange) }
                        if (price["confirmed"] as? Bool) == true {
                            Label("price checked on the page", systemImage: "checkmark.seal").font(.caption2).foregroundStyle(.green)
                        }
                    }
                    Spacer()
                    if let b = deal?["badge"] as? String { HuntBadge(text: b) }
                }
                // brand vs seller (the user 12-10): the maker's reputation (scripts/hunt_brand.py) and who sells it
                brandLine
                if let sl = (price["seller_line"] as? String) ?? (price["seller"] as? String), !sl.isEmpty {
                    Text(sl).font(.caption).foregroundStyle((Hunt.num(price["trust"]) ?? 100) < 60 ? .orange : .secondary)
                }
                if let w = price["weak"] as? [String: Any], let wt = w["text"] as? String {
                    Text("Cheaper from a weaker seller: " + wt).font(.caption2).foregroundStyle(.orange)
                }
                HStack {
                    stat("Lowest seen", price["low"], sub: Hunt.date(price["low_at"])?.formatted(.dateTime.month().day()))
                    stat(deal?["basis"] as? String == "backfill" ? "Typical" : "Typical (30 d)",
                         Hunt.num(deal?["typical"]) ?? Hunt.num(price["typical"]),
                         sub: deal?["basis"] as? String == "backfill" ? "back-filled" : nil)
                    if let n = price["next"] as? [String: Any] { stat("Next store", n["price"], sub: n["store"] as? String) }
                }
                dealBlock
            } else {
                Text("No current offer in stock.").foregroundStyle(.secondary)
                brandLine
            }
            if let sc = price["scam"] as? [String: Any], let t = sc["text"] as? String {
                // scam flag per offer (scripts/hunt_scam.py): labelled, never the price or a pick
                Text("\(t) (\(sc["store"] as? String ?? "")\(Hunt.money(sc["price"]).map { " at " + $0 } ?? ""))")
                    .font(.caption).foregroundStyle(.red)
            }
            if let u = price["used"] as? [String: Any], let up = Hunt.money(u["price"]) {
                let line = usedLine(u, up)
                if let url = (u["url"] as? String).flatMap(URL.init(string:)) {
                    Link(destination: url) { Text(line).font(.subheadline) }
                } else {
                    Text(line).font(.subheadline)
                }
            }
            if history.count + backPoints.count >= 2 {
                chart
                if !backPoints.isEmpty {
                    Text("Dashed grey points: back-filled from " + Set(backPoints.map { Self.sourceName($0.2) }).sorted().joined(separator: " and ")
                         + ", not our own checks.").font(.caption2).foregroundStyle(.secondary)
                }
            } else {
                Text("The price history builds up from here: one point a run per store.").font(.caption).foregroundStyle(.secondary)
            }
            ForEach(Array(backSummaries.enumerated()), id: \.offset) { _, b in backSummaryRow(b) }
            HStack {
                TextField("Target price", text: $target).keyboardType(.decimalPad)
                Button(saved ? "Saved" : "Watch") { Task { await saveTarget() } }.buttonStyle(.bordered)
            }
            Text("A push when an in-stock offer reaches it (once per drop); a new low 10% under typical also pushes for shortlisted, watched and top-3 products.")
                .font(.caption2).foregroundStyle(.secondary)
            if let e = error { Text(e).font(.footnote).foregroundStyle(.red) }
        }
        Section("Offers (\(offers.count))") {
            if offers.isEmpty { Text(loaded ? "No offers." : "Loading…").foregroundStyle(.secondary) }
            ForEach(Array(offers.enumerated()), id: \.offset) { _, o in offerRow(o) }
        }
        if !alerts.isEmpty {
            Section("Alerts") {
                ForEach(Array(alerts.enumerated()), id: \.offset) { _, a in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(a["message"] as? String ?? "").font(.caption)
                        Text((Hunt.date(a["at"])?.formatted(.dateTime.month().day().hour().minute()) ?? "")
                             + ((a["sent"] as? Bool) == true ? " · sent" : " · waiting (quiet hours)"))
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    /// The price-history deal: its text, how many days of prices, the price per unit vs the category.
    @ViewBuilder private var dealBlock: some View {
        if let d = deal {
            VStack(alignment: .leading, spacing: 3) {
                let t = d["text"] as? String ?? ""
                if !t.isEmpty { Text(Hunt.cap(t)).font(.subheadline) }
                // the day count once: the text already says it while history is short
                if !t.contains("day"), let n = Hunt.int(price["days"]) ?? Hunt.int(d["days"]), n > 0 {
                    Text("\(n) day\(n == 1 ? "" : "s") of prices").font(.caption).foregroundStyle(.secondary)
                }
                if let cat = d["cat"] as? [String: Any], let ct = cat["text"] as? String, !ct.isEmpty {
                    // "category, per GB: $5.75 vs the category's 30-day typical $8.55 (-33 %)": the whole category's history
                    Text(Hunt.cap(ct) + (ct.hasPrefix("category, per") ? "" : unitPrice(cat))).font(.caption).foregroundStyle(.secondary)
                }
            }
        } else if let l = price["label"] as? String, l.hasPrefix("not enough") || l.hasPrefix("checking") {
            Text(Hunt.cap(l) + ".").font(.caption).foregroundStyle(.secondary)
        }
    }

    private func unitPrice(_ cat: [String: Any]) -> String {
        guard let v = Hunt.num(cat["now"]), let u = cat["unit"] as? String else { return "" }
        return " · $" + String(format: v < 1 ? "%.3f" : "%.2f", v) + " per " + u
    }

    /// The cheapest used / renewed offer, shown apart from the new price.
    private func usedLine(_ u: [String: Any], _ price: String) -> String {
        var t = "Used / renewed: " + price
        if let st = u["store"] as? String { t += " at " + st }
        if let c = u["condition"] as? String, !c.isEmpty { t += " (" + c + ")" }
        return t
    }

    /// Plain numbers under the verdict: where the price stands against its history and the other stores.
    private var dealNotes: [String] {
        var n: [String] = []
        if let now = Hunt.num(price["now"]), let st = price["store"] as? String {
            var t = "Best offer \(Hunt.money(now) ?? "") at \(st)"
            if let pct = Hunt.num(price["pct"]) ?? Hunt.num(deal?["pct"]),
               let ty = Hunt.money(price["typical"]) ?? Hunt.money(deal?["typical"]) {
                t += String(format: ", %+.0f%% vs its typical ", pct) + ty
            }
            if let x = price["next"] as? [String: Any], let np = Hunt.num(x["price"]), np > now {
                t += "; \(Hunt.money(np - now) ?? "") under \(x["store"] as? String ?? "the next store")"
            }
            n.append(t + ".")
        }
        if let a = attrs["_alert"] as? [String: Any], let p = Hunt.money(a["price"]) {
            n.append((a["why"] as? String == "target" ? "At your target: " : "New low: ") + p + ".")
        }
        return n
    }

    static func sourceName(_ s: String) -> String {
        switch s {
        case "wayback": return "the Wayback Machine"
        case "slickdeals": return "Slickdeals posts"
        case "camelcamelcamel": return "camelcamelcamel"
        default: return s
        }
    }

    /// camelcamelcamel's range for a period: "camelcamelcamel, 3 months: low $239, typical $240, high $240".
    private func backSummaryRow(_ b: [String: Any]) -> some View {
        let days = Hunt.int(b["period_days"]) ?? 0
        let period = days == 90 ? "3 months" : days >= 365 ? "since \(Calendar.current.component(.year, from: Date()) - days / 365)" : "\(days) days"
        var t = Self.sourceName(b["source"] as? String ?? "") + ", " + period + ": low " + (Hunt.money(b["low"]) ?? "–")
        t += (days == 90 ? ", typical " : ", average ") + (Hunt.money(b["typical"]) ?? "–") + ", high " + (Hunt.money(b["high"]) ?? "–")
        let row = VStack(alignment: .leading, spacing: 1) {
            Text(t).font(.caption.monospacedDigit()).foregroundStyle(b["unusable"] is String ? .secondary : .primary)
            if let u = b["unusable"] as? String { Text("Not used: " + u).font(.caption2).foregroundStyle(.orange).lineLimit(2) }
            if let n = b["note"] as? String { Text(n).font(.caption2).foregroundStyle(.secondary).lineLimit(2) }
        }
        return Group {
            if let u = (b["url"] as? String).flatMap(URL.init(string:)) { Link(destination: u) { row }.foregroundStyle(.primary) } else { row }
        }
    }

    private func stat(_ label: String, _ v: Any?, sub: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label).font(.caption2).foregroundStyle(.secondary)
            Text(Hunt.money(v) ?? "–").font(.subheadline.monospacedDigit())
            if let sub { Text(sub).font(.caption2).foregroundStyle(.secondary).lineLimit(1) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Lowest price across stores per day (one series, the target as a dashed rule); scrub for a day's price.
    private var chart: some View {
        let t = Double(target)
        let all = history + backPoints.map { ($0.0, $0.1) }
        let picked = sel.flatMap { d in all.min { abs($0.0.timeIntervalSince(d)) < abs($1.0.timeIntervalSince(d)) } }
        return Chart {
            ForEach(Array(history.enumerated()), id: \.offset) { _, h in
                LineMark(x: .value("Day", h.0, unit: .day), y: .value("Lowest", h.1), series: .value("Series", "ours"))
                    .lineStyle(StrokeStyle(lineWidth: 2)).interpolationMethod(.stepEnd).foregroundStyle(Theme.accent)
            }
            ForEach(Array(backPoints.enumerated()), id: \.offset) { _, b in   // back-filled: dashed, grey, never joined to ours
                LineMark(x: .value("Day", b.0, unit: .day), y: .value("Lowest", b.1), series: .value("Series", "back"))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3])).foregroundStyle(.gray)
                PointMark(x: .value("Day", b.0, unit: .day), y: .value("Lowest", b.1)).symbolSize(18).foregroundStyle(.gray)
            }
            if let t {
                RuleMark(y: .value("Target", t)).lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3])).foregroundStyle(.secondary)
                    .annotation(position: .top, alignment: .leading) { Text("target").font(.caption2).foregroundStyle(.secondary) }
            }
            if let p = picked {
                PointMark(x: .value("Day", p.0, unit: .day), y: .value("Lowest", p.1)).symbolSize(60).foregroundStyle(Theme.accent)
                    .annotation(position: .top) {
                        Text("\(p.0.formatted(.dateTime.month().day())): \(Hunt.money(p.1) ?? "")").font(.caption2.monospacedDigit())
                    }
            }
        }
        .chartYScale(domain: .automatic(includesZero: false))
        .chartXSelection(value: $sel)
        .frame(height: 150)
    }

    private func offerRow(_ o: [String: Any]) -> some View {
        let open = o["status"] as? String == "open"
        let out = (o["in_stock"] as? Bool) == false
        // verified on the store's own page, live, within 2 days
        let live = (o["verify"] as? [String: Any])?["state"] as? String == "live"
        let recent = Hunt.date(o["verified_at"]).map { Date().timeIntervalSince($0) < 48 * 3600 } ?? false
        let checked = live && recent
        let row = VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(o["store"] as? String ?? "").font(.subheadline.bold())
                if let cnd = o["condition"] as? String, cnd != "new" { Text(cnd).font(.caption).foregroundStyle(.orange) }
                if checked { Image(systemName: "checkmark.seal").font(.caption).foregroundStyle(.green) }
                Spacer()
                Text(Hunt.money(o["price"]) ?? "—").font(.subheadline.monospacedDigit()).strikethrough(out)
            }
            Text(o["title"] as? String ?? "").font(.caption).lineLimit(2)
            if let sc = o["scam"] as? [String: Any], let t = sc["text"] as? String {
                Text(t).font(.caption2).foregroundStyle(.red)
            } else if let h = o["held"] as? String, !h.isEmpty {
                Text("Doesn't count: " + h).font(.caption2).foregroundStyle(.orange)
            }
            if let g = o["gone_why"] as? String, !g.isEmpty { Text("Gone: " + g).font(.caption2).foregroundStyle(.secondary) }
            HStack(spacing: 6) {
                if checked { Text("price checked on the page") }
                if let lr = Hunt.ago(o["last_read"]) { Text("last read " + lr) }
                if (o["stale"] as? Bool) == true { Text("not read for 6+ h").foregroundStyle(.orange) }
            }
            .font(.caption2).foregroundStyle(.secondary)
            HStack(spacing: 6) {
                if out { Text("out of stock") }
                if let posted = Hunt.date(o["posted"]) { Text("deal posted \(posted.formatted(.dateTime.month().day().year()))") }
                if let v = Hunt.int(o["votes"]) { Text("\(v) votes") }
                if let r = Hunt.num(o["rating"]), r > 0 { Text(String(format: "%.1f★", r) + (Hunt.int(o["rating_count"]).map { " (\($0))" } ?? "")) }
                if let lo = Hunt.num(o["low"]), let p = Hunt.num(o["price"]), lo < p { Text("low \(Hunt.money(lo) ?? "")") }
                if !open { Text("set aside") }
            }
            .font(.caption2).foregroundStyle(.secondary)
            if let tr = Hunt.num(o["trust"]), let why = o["trust_reason"] as? String {
                Text(((o["seller_line"] as? String) ?? why) + " · trust \(Int(tr))")
                    .font(.caption2).foregroundStyle(tr < 60 ? .orange : .secondary)
            }
        }
        return Group {
            if let u = (o["url"] as? String).flatMap(URL.init(string:)) {
                Link(destination: u) { row }.foregroundStyle(.primary)
            } else {
                row
            }
        }
        .opacity(open ? 1 : 0.5)
    }

    private func load() async {
        if target.isEmpty { target = Hunt.num(candidate["target_price"]).map { String(format: "%g", $0) } ?? "" }
        do {
            let d = try await Hunt.call("app_hunt_offers", ["id": Hunt.int(candidate["id"]) ?? 0], store.creds) as? [String: Any]
            offers = d?["offers"] as? [[String: Any]] ?? []
            alerts = d?["alerts"] as? [[String: Any]] ?? []
            let f = DateFormatter()
            f.dateFormat = "yyyy-MM-dd"
            history = (d?["history"] as? [[String: Any]] ?? []).compactMap { h in
                guard let day = (h["day"] as? String).flatMap(f.date(from:)), let v = Hunt.num(h["low"]) else { return nil }
                return (day, v)
            }
            let back = d?["backfill"] as? [[String: Any]] ?? []
            backPoints = back.compactMap { b in
                // rows that can't back a deal call (hunt.price_backfill.unusable) aren't drawn
                guard b["kind"] as? String == "point", b["unusable"] == nil || b["unusable"] is NSNull,
                      let day = (b["day"] as? String).flatMap(f.date(from:)),
                      let v = Hunt.num(b["price"]) else { return nil }
                return (day, v, b["source"] as? String ?? "")
            }.sorted { $0.0 < $1.0 }
            backSummaries = back.filter { $0["kind"] as? String == "summary" }
            loaded = true
        } catch { self.error = APIError.describe(error) }
    }

    private func saveTarget() async {
        do {
            let v: Any = Double(target) ?? NSNull()
            _ = try await Hunt.call("app_hunt_candidate", ["id": Hunt.int(candidate["id"]) ?? 0, "target_price": v], store.creds)
            saved = true
        } catch { self.error = APIError.describe(error) }
    }
}

/// Which stores the PC reads directly, when each last worked, and the blocked ones (skipped for a day; web search
/// covers them).
struct HuntStoresPage: View {
    let sites: [[String: Any]]

    var body: some View {
        List {
            ForEach(Array(sites.enumerated()), id: \.offset) { _, s in
                let blocked = Hunt.date(s["blocked_until"]).map { $0 > Date() } ?? false
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(s["site"] as? String ?? "").font(.subheadline.bold())
                        Spacer()
                        Text(blocked ? "blocked" : "ok").font(.caption.bold()).foregroundStyle(blocked ? .orange : .green)
                    }
                    if let ok = Hunt.date(s["ok_at"]) {
                        Text("Last read \(ok.formatted(.dateTime.month().day().hour().minute())) · \(Hunt.int(s["last_count"]) ?? 0) listings").font(.caption)
                    }
                    if let lr = Hunt.ago(s["last_read"]) {
                        Text("Read for this search " + lr).font(.caption2).foregroundStyle(.secondary)
                    }
                    if blocked, let e = s["last_error"] as? String { Text(e).font(.caption2).foregroundStyle(.secondary) }
                }
            }
        }
        .navigationTitle("Stores")
    }
}

/// The last run in detail: each store read (state in words, how many, how long), offers / products / page checks,
/// AI calls and spend, problems (no raw exception text).
struct HuntRunPage: View {
    let run: [String: Any]
    private var details: [String: Any] { run["details"] as? [String: Any] ?? [:] }

    var body: some View {
        let stores = details["stores"] as? [String: Any] ?? [:]
        let problems = (details["problems"] as? [String] ?? []).map(Hunt.cleanNote)
        List {
            Section {
                Text(header).font(.subheadline.bold())
                ForEach(Array(lines.enumerated()), id: \.offset) { _, l in Text(l).font(.callout) }
            }
            if !stores.isEmpty {
                Section("Stores") {
                    ForEach(stores.keys.sorted(), id: \.self) { k in
                        storeRow(k, stores[k] as? [String: Any] ?? [:])
                    }
                }
            }
            if !problems.isEmpty {
                Section("Problems") {
                    ForEach(Array(problems.enumerated()), id: \.offset) { _, p in Text(p).font(.caption) }
                }
            }
        }
        .navigationTitle("Last run")
        .navigationBarTitleDisplayMode(.inline)
        .trackScreen("Search run")
    }

    private var header: String {
        guard let at = Hunt.date(run["at"]) else { return "Last run" }
        return "Checked " + at.formatted(.dateTime.month().day().hour().minute())
    }

    private var lines: [String] {
        let d = details
        var l: [String] = []
        var a: [String] = []
        if let n = Hunt.int(d["found"]) { a.append("\(n) found") }
        if let n = Hunt.int(d["new_offers"]), n > 0 { a.append("\(n) new offers") }
        if let n = Hunt.int(d["changed_offers"]), n > 0 { a.append("\(n) changed") }
        if let n = Hunt.int(d["cached_offers"]), n > 0 { a.append("\(n) unchanged") }
        if let n = Hunt.int(d["new_products"]), n > 0 { a.append("\(n) new product\(n == 1 ? "" : "s")") }
        if let s = Hunt.num(d["secs"]) { a.append(String(format: "took %.0f s", s)) }
        if !a.isEmpty { l.append(a.joined(separator: " · ")) }
        if let p = d["checked_pages"] as? [String: Any], let n = Hunt.int(p["checked"]), n > 0 {
            var b = ["Prices checked on \(n) store page\(n == 1 ? "" : "s")"]
            for k in ["live", "changed", "gone", "unreadable", "blocked"] {
                if let v = Hunt.int(p[k]), v > 0 { b.append("\(v) \(k)") }
            }
            l.append(b.joined(separator: " · "))
        }
        if let n = Hunt.int(d["alerts"]), n > 0 { l.append("\(n) price alert\(n == 1 ? "" : "s")") }
        if let ai = d["ai"] as? [String: Any] {
            var t = "\(Hunt.int(ai["calls"]) ?? 0) AI calls · " + String(format: "$%.2f", Hunt.num(ai["cost"]) ?? 0)
            if let by = ai["by"] as? [String: Any], !by.isEmpty {
                let parts = by.keys.sorted().map { k -> String in
                    let v = by[k] as? [String: Any]
                    return k + " " + String(Hunt.int(v?["calls"]) ?? 0)
                }
                t += " (" + parts.joined(separator: ", ") + ")"
            }
            l.append(t)
        }
        return l
    }

    private static func word(_ state: String) -> String {
        switch state {
        case "ok": return "read"
        case "none": return "nothing found"
        case "waiting": return "not due yet"
        case "blocked", "backed off": return "not readable"
        case "failed": return "failed"
        default: return state
        }
    }

    private static func color(_ state: String) -> Color {
        switch state {
        case "ok": return .green
        case "blocked", "backed off": return .orange
        case "failed": return .red
        default: return .secondary
        }
    }

    private func storeRow(_ site: String, _ s: [String: Any]) -> some View {
        let state = s["state"] as? String ?? ""
        var parts: [String] = []
        if let n = Hunt.int(s["n"]), state == "ok" || n > 0 { parts.append("\(n) found") }
        if let c = Hunt.int(s["changed"]), c > 0 { parts.append("\(c) changed") }
        if let secs = Hunt.num(s["secs"]) { parts.append(String(format: "%.0f s", secs)) }
        if state == "waiting", let h = Hunt.num(s["every_h"]) { parts.append(String(format: "read every %g h", h)) }
        let err = state == "failed" ? (s["error"] as? String).map(Hunt.cleanNote) : nil
        return VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(site.replacingOccurrences(of: "_", with: " ")).font(.subheadline.bold())
                Spacer()
                Text(Self.word(state)).font(.caption.bold()).foregroundStyle(Self.color(state))
            }
            if !parts.isEmpty { Text(parts.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary) }
            if let err, !err.isEmpty { Text(err).font(.caption2).foregroundStyle(.secondary) }
        }
    }
}

/// A small sheet for one number (a good-enough bar); empty saves nil (the default).
struct HuntBarSheet: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let initial: String
    let placeholder: String
    let footer: String
    let save: (Double?) async -> Bool
    @State private var text = ""
    @State private var loaded = false

    var body: some View {
        OwnStack {
            Form {
                Section {
                    TextField(placeholder, text: $text).keyboardType(.numberPad)
                } footer: { Text(footer) }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        Task {
                            if await save(Double(text.trimmingCharacters(in: .whitespaces))) { dismiss() }
                        }
                    }
                }
            }
            .onAppear { if !loaded { loaded = true; text = initial } }
        }
        .presentationDetents([.medium])
    }
}
