import SwiftUI

/// Report > Recommendations > Supplements: three tabs (the screen's one segmented control).
/// All: New picks and Changes to current in one list on the same scale (effect x evidence; a change's impact x its
/// grade's evidence weight), with the New tab's outcome filter.
/// New: supplements I don't take that published research backs for my goal outcomes (food.discovery_item, written
/// monthly by the PC's research worker, scripts/supplement_discovery.py), ranked by expected effect x evidence, with
/// an outcome-group filter, sorts (best evidence / biggest effect / per $ / fills a gap) and the ones left out for an
/// interaction with a medication. Changes: the current stack reviewed against research and my own data (drop / dose /
/// timing / form). One AI summary over both (app-insight 'recs:supplements_discovery').
/// Data: public.app_recs_section('supplements_all' | 'supplements_discovery' | 'supplements_changes').
struct SupplementDiscoveryView: View {
    @EnvironmentObject var store: Store
    @State private var tab = "all"
    @State private var allSort = "overall"
    @State private var sort = "overall"
    @State private var scope = "overall"
    @State private var changeSort = "impact"
    @State private var action = "all"
    @State private var data: [String: Any] = [:]
    @State private var error: String?
    @State private var refreshes = 0
    @State private var open: DiscoveryItem?

    var body: some View {
        ZStack {
            Theme.page.ignoresSafeArea()
            ScrollView {
                LazyVStack(spacing: 14) {
                    RecsSummaryCard(section: "supplements_discovery", reload: refreshes)
                    Picker("List", selection: $tab) {
                        Text("All").tag("all")
                        Text("New").tag("new")
                        Text("Changes").tag("changes")
                    }
                    .pickerStyle(.segmented)
                    controls
                    if let n = data["note"] as? String { Muted(text: n) }
                    if data["refreshing"] as? Bool == true { Muted(text: "A newer list is being researched; this is the last finished one.") }
                    if let error { Muted(text: error) }
                    if tab == "all" { allList } else if tab == "new" { newList } else { changesList }
                }
                .padding(16)
            }
            .refreshable { refreshes += 1; await load() }
        }
        .navigationTitle("Supplements")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: "\(tab)|\(sort)|\(scope)|\(changeSort)|\(action)|\(allSort)") { await load() }
        .pushPage(item: $open) { .discovery(Carried(id: $0.id, value: $0)) }
    }

    @ViewBuilder private var controls: some View {
        if tab == "all" {
            PickerRow(label: "Rank by", selection: $allSort,
                      options: [("overall", "Effect x evidence"), ("effect", "Biggest effect"), ("evidence", "Best evidence")])
            PickerRow(label: "Outcome", selection: $scope, options: scopeOptions)
        } else if tab == "new" {
            PickerRow(label: "Rank by", selection: $sort,
                      options: [("overall", "Effect x evidence"), ("evidence", "Best evidence"), ("effect", "Biggest effect"),
                                ("value", "Per $"), ("gap", "Fills a gap")])
            PickerRow(label: "Outcome", selection: $scope,
                      options: scopeOptions)
            if let r = data["refreshed_at"] as? String { Muted(text: "Researched " + String(r.prefix(10)) + " (monthly, and when your stack changes).") }
        } else {
            PickerRow(label: "Rank by", selection: $changeSort,
                      options: [("impact", "Biggest impact"), ("savings", "Saves the most"), ("evidence", "Best evidence")])
            PickerRow(label: "Change", selection: $action,
                      options: [("all", "All"), ("drop", "Drop"), ("dose", "Dose"), ("timing", "Timing"), ("form", "Form")])
        }
    }

    private var groups: [String] { data["groups"] as? [String] ?? [] }
    private var scopeOptions: [(String, String)] {
        var out: [(String, String)] = [("overall", "All goal outcomes")]
        for g in groups { out.append((g, gaps.contains(g) ? g + " (gap)" : g)) }
        return out
    }
    private var gaps: Set<String> {
        Set((data["coverage"] as? [[String: Any]] ?? []).filter { $0["gap"] as? Bool == true }.compactMap { $0["scope"] as? String })
    }

    @ViewBuilder private var newList: some View {
        let items = data["items"] as? [[String: Any]] ?? []
        Card(title: "Not in your stack", intro: data["formula"] as? String) {
            if items.isEmpty { Muted(text: "Nothing to rank yet.") }
            ForEach(Array(items.enumerated()), id: \.offset) { i, x in
                Button { open = DiscoveryItem(raw: x, change: false) } label: { newRow(i + 1, x) }.buttonStyle(.plain)
            }
        }
        let cov = data["coverage"] as? [[String: Any]] ?? []
        if !cov.isEmpty {
            Card(title: "What your stack covers", intro: "Per outcome group, your supplement with the best-evidenced effect (strong or moderate). A gap = none.") {
                ForEach(Array(cov.enumerated()), id: \.offset) { _, c in
                    CardLine {
                        HStack {
                            Text(c["scope"] as? String ?? "").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text)
                            Spacer()
                            if c["gap"] as? Bool == true { Pill(text: "gap", kind: .warn) }
                            else {
                                Text((c["covered_by"] as? String ?? "") + ((c["effect"] as? NSNumber).map { String(format: " %+.2f", $0.doubleValue) } ?? ""))
                                    .font(.system(size: 13)).foregroundStyle(Theme.muted)
                            }
                        }
                    }
                }
            }
        }
        let excl = data["excluded"] as? [[String: Any]] ?? []
        if !excl.isEmpty {
            Card(title: "Left out: interacts with a medication") {
                ForEach(Array(excl.enumerated()), id: \.offset) { _, x in
                    Button { open = DiscoveryItem(raw: x, change: false) } label: {
                        CardLine(chevron: true) {
                            Text(x["name"] as? String ?? "?").font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text)
                            Muted(text: x["reason"] as? String ?? "")
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    @ViewBuilder private var allList: some View {
        let items = data["items"] as? [[String: Any]] ?? []
        Card(title: "New and changes, one scale", intro: data["formula"] as? String) {
            if items.isEmpty { Muted(text: "Nothing to rank yet.") }
            ForEach(Array(items.enumerated()), id: \.offset) { i, x in
                let change = (x["list"] as? String) == "change"
                Button { open = DiscoveryItem(raw: x, change: change) } label: { allRow(i + 1, x, change) }.buttonStyle(.plain)
            }
        }
    }

    private func allRow(_ n: Int, _ x: [String: Any], _ change: Bool) -> some View {
        CardLine {
            HStack(alignment: .top) {
                Text("\(n)").font(.system(size: 14, weight: .semibold).monospacedDigit()).foregroundStyle(Theme.muted)
                    .frame(width: 24, alignment: .trailing)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(x["name"] as? String ?? "?").font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text)
                        if change { Pill(text: Self.actionLabel(x["action"] as? String), kind: (x["action"] as? String) == "drop" ? .warn : .info) }
                        else { Pill(text: "new", kind: .good) }
                    }
                    if let line = Self.topLine(x) { Text(line).font(.system(size: 12)).foregroundStyle(Theme.muted) }
                    if change, let sug = x["suggestion"] as? String, !sug.isEmpty {
                        Text(sug).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text)
                    } else if !change {
                        Muted(text: [x["dose"] as? String, (x["usd_per_day"] as? NSNumber).map { String(format: "$%.2f a day", $0.doubleValue) }]
                            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                    }
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 0) {
                    let v = (x["value"] as? NSNumber)?.doubleValue ?? 0
                    Text(String(format: "%+.3f", v)).font(.system(size: 15, weight: .semibold).monospacedDigit())
                        .foregroundStyle(v > 0 ? Theme.good : v < 0 ? Color.red : Theme.muted)
                    Text(allSort == "effect" ? "effect" : "score").font(.caption2).foregroundStyle(Theme.muted)
                    if change, let m = (x["usd_per_month"] as? NSNumber)?.doubleValue, m != 0 {
                        Text(m < 0 ? String(format: "saves $%.0f/mo", -m) : String(format: "+$%.0f/mo", m))
                            .font(.caption2).foregroundStyle(Theme.muted)
                    }
                    Text(x["grade"] as? String ?? "").font(.caption2).foregroundStyle(Theme.muted)
                }
            }
        }
    }

    private func newRow(_ n: Int, _ x: [String: Any]) -> some View {
        CardLine {
            HStack(alignment: .top) {
                Text("\(n)").font(.system(size: 14, weight: .semibold).monospacedDigit()).foregroundStyle(Theme.muted)
                    .frame(width: 24, alignment: .trailing)
                VStack(alignment: .leading, spacing: 2) {
                    Text(x["name"] as? String ?? "?").font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text)
                    if let line = Self.topLine(x) {
                        Text(line).font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(((x["top_effect"] as? NSNumber)?.doubleValue ?? 0) >= 0 ? Theme.good : Color.red)
                    }
                    let fills = x["fills_gap"] as? [String] ?? []
                    let better = x["better_form_of_name"] as? String
                    // #2623: scores are all ~0.01, so the tier (>= half the top pick's score) says which are worth a look
                    let worth = x["tier"] as? String == "worth a look"
                    if worth || !fills.isEmpty || better != nil || hasInteraction(x) {
                        HStack(spacing: 4) {
                            if worth { Pill(text: "worth a look", kind: .good) }
                            if !fills.isEmpty { Pill(text: "fills a gap", kind: .good) }
                            if let better { Pill(text: "better form of " + better, kind: .info) }
                            if hasInteraction(x) { Pill(text: "interaction", kind: .warn) }
                        }
                    }
                    Muted(text: newDetail(x))
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 0) {
                    Text(newValue(x)).font(.system(size: 15, weight: .semibold).monospacedDigit())
                        .foregroundStyle(newColor(x))
                    Text(sort == "value" ? "per $" : sort == "effect" ? "overall effect" : "score").font(.caption2).foregroundStyle(Theme.muted)
                }
            }
        }
    }

    /// "+0.15 Sleep quality, moderate": the effect in the item's top outcome group (the filtered group when one is picked).
    static func topLine(_ x: [String: Any]) -> String? {
        guard let g = x["top_group"] as? String, let e = (x["top_effect"] as? NSNumber)?.doubleValue else { return nil }
        let grade = (x["top_grade"] as? String).map { ", " + $0 } ?? ""
        return String(format: "%+.2f ", e) + g + grade
    }

    private func newColor(_ x: [String: Any]) -> Color {
        if sort == "value" { return Theme.text }
        let v = (x["value"] as? NSNumber)?.doubleValue ?? 0
        return v >= 0 ? Theme.good : Color.red
    }

    private func hasInteraction(_ x: [String: Any]) -> Bool {
        (x["interactions"] as? [[String: Any]] ?? []).contains { ["major", "moderate"].contains($0["level"] as? String ?? "") }
    }

    private func newValue(_ x: [String: Any]) -> String {
        let v = (x["value"] as? NSNumber)?.doubleValue
        if sort == "value" { return v.map { String(format: "%+.3f/$", $0) } ?? "no price" }
        return v.map { String(format: "%+.3f", $0) } ?? "–"
    }

    private func newDetail(_ x: [String: Any]) -> String {
        var parts: [String] = []
        if let d = x["dose"] as? String, !d.isEmpty { parts.append(d) }
        if let e = (x["expected"] as? NSNumber)?.doubleValue, sort != "effect" { parts.append(String(format: "effect %+.3f", e)) }
        if let u = (x["usd_per_day"] as? NSNumber)?.doubleValue { parts.append(String(format: "$%.2f a day", u)) }
        if let t = x["time_to_effect"] as? String, !t.isEmpty { parts.append(t) }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder private var changesList: some View {
        let items = data["items"] as? [[String: Any]] ?? []
        Card(title: "Changes to what you take", intro: data["formula"] as? String) {
            if items.isEmpty { Muted(text: "No changes suggested yet.") }
            ForEach(Array(items.enumerated()), id: \.offset) { _, x in
                Button { open = DiscoveryItem(raw: x, change: true) } label: {
                    CardLine {
                        HStack(alignment: .top) {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(x["name"] as? String ?? "?").font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text)
                                    Pill(text: Self.actionLabel(x["action"] as? String), kind: (x["action"] as? String) == "drop" ? .warn : .info)
                                    if !(x["interactions"] as? [[String: Any]] ?? []).isEmpty { Pill(text: "interaction", kind: .warn) }
                                }
                                if let line = Self.topLine(x) { Text(line).font(.system(size: 12)).foregroundStyle(Theme.muted) }
                                Text(x["suggestion"] as? String ?? "").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text)
                                Muted(text: x["reason"] as? String ?? "")
                                if let why = x["stated_reasons"] as? String, !why.isEmpty {
                                    Text("You take it for: " + why + ((x["reason_note"] as? String).map { " — research: " + $0 } ?? ""))
                                        .font(.system(size: 12)).foregroundStyle(Theme.accent).fixedSize(horizontal: false, vertical: true)
                                }
                                // #2623: forms New no longer lists separately for this supplement
                                if let other = x["other_forms"] as? [String], !other.isEmpty {
                                    Muted(text: "Other form: " + other.joined(separator: ", "))
                                }
                            }
                            Spacer()
                            VStack(alignment: .trailing, spacing: 0) {
                                let imp = (x["impact"] as? NSNumber)?.doubleValue ?? 0
                                Text(String(format: "%+.3f", imp)).font(.system(size: 15, weight: .semibold).monospacedDigit())
                                    .foregroundStyle(imp > 0 ? Theme.good : imp < 0 ? Color.red : Theme.muted)
                                if let m = (x["usd_per_month"] as? NSNumber)?.doubleValue, m != 0 {
                                    Text(m < 0 ? String(format: "saves $%.0f/mo", -m) : String(format: "+$%.0f/mo", m))
                                        .font(.caption2).foregroundStyle(Theme.muted)
                                }
                                Text(x["grade"] as? String ?? "").font(.caption2).foregroundStyle(Theme.muted)
                            }
                        }
                    }
                }
                .buttonStyle(.plain)
            }
        }
        let flags = data["flags"] as? [[String: Any]] ?? []
        if !flags.isEmpty {
            Card(title: "On the interaction list", intro: "What you take that a known interaction with one of your medications applies to (a fixed list, whatever the research run said).") {
                ForEach(Array(Self.flagHits(flags).enumerated()), id: \.offset) { _, fh in flagRow(fh.name, fh.hit) }
            }
        }
    }

    /// Each (supplement, interaction-list hit) pair, flattened.
    static func flagHits(_ flags: [[String: Any]]) -> [(name: String, hit: [String: Any])] {
        var out: [(name: String, hit: [String: Any])] = []
        for f in flags {
            let name: String = f["name"] as? String ?? "?"
            let hits: [[String: Any]] = f["hits"] as? [[String: Any]] ?? []
            for h in hits { out.append((name: name, hit: h)) }
        }
        return out
    }

    private func flagRow(_ name: String, _ h: [String: Any]) -> some View {
        let with: String = h["with"] as? String ?? "?"
        let level: String = h["level"] as? String ?? ""
        let isTiming: Bool = (h["action"] as? String) == "timing"
        let note: String = h["note"] as? String ?? ""
        let title: String = name + " + " + with
        return CardLine {
            HStack {
                Text(title).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text)
                Spacer()
                Pill(text: isTiming ? "timing" : level, kind: level == "minor" ? Pill.Kind.info : Pill.Kind.warn)
            }
            Muted(text: note)
        }
    }

    static func actionLabel(_ a: String?) -> String {
        switch a {
        case "drop": return "drop"
        case "dose": return "dose"
        case "timing": return "timing"
        case "form": return "form"
        default: return a ?? "?"
        }
    }

    private func load() async {
        let body: [String: Any] = tab == "all"
            ? ["p_section": "supplements_all", "p_sort": allSort, "p_filter": scope]
            : tab == "new"
            ? ["p_section": "supplements_discovery", "p_sort": sort, "p_filter": scope]
            : ["p_section": "supplements_changes", "p_sort": changeSort, "p_filter": action]
        do {
            let d = try await API(creds: store.creds).rpc("app_recs_section", json: body)
            data = (try JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
            error = nil
        } catch {
            self.error = APIError.describe(error)
        }
    }
}

struct DiscoveryItem: Identifiable {
    let raw: [String: Any]
    let change: Bool
    var id: String { (raw["key"] as? String ?? "") + (raw["action"] as? String ?? "") }
}

/// One discovery pick (research per outcome group, dose / form / cost / time to effect, interactions with the stack and
/// medications, papers) or one suggested change (reason, impact per group, $ a month, what my data says, papers);
/// laid out like the Rankings' Supplements sheet.
struct DiscoverySheet: View {
    let item: DiscoveryItem
    @State private var reasonsVersion = 0

    private func num(_ k: String) -> Double? { (item.raw[k] as? NSNumber)?.doubleValue }
    private func str(_ k: String) -> String? { (item.raw[k] as? String).flatMap { $0.isEmpty ? nil : $0 } }

    var body: some View {
        Form {
            if let k = str("key") { SupplementReasonsSection(key: k, taken: item.change, version: reasonsVersion) }
            if item.change { changeSections } else { pickSections }
            if let k = str("key") {
                SupplementAskSection(page: "supplements_discovery", key: k, name: str("name") ?? k, taken: item.change) { reasonsVersion += 1 }
            }
            let cites = item.raw["citations"] as? [[String: Any]] ?? []
            if !cites.isEmpty {
                Section("Papers") {
                    ForEach(Array(cites.enumerated()), id: \.offset) { _, c in
                        let title = (c["title"] as? String ?? "") + ((c["year"] as? NSNumber).map { " (\($0.intValue))" } ?? "")
                        if let u = Self.link(c) { Link(title, destination: u).font(.system(size: 13)) }
                        else { Text(title).font(.system(size: 13)) }
                    }
                }
            }
        }
        .navigationTitle(str("name") ?? "Supplement")
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder private var pickSections: some View {
        Section {
            if let s = str("summary") { Text(s).font(.system(size: 14)) }
            if let r = str("reason") { Text(r).font(.system(size: 14)).foregroundStyle(.red) }
            if let e = num("expected") {
                LabeledContent("Expected effect", value: String(format: "%+.3f", e) + " · " + (str("grade") ?? "none"))
            }
            groupRows(withGrade: true)
        } header: {
            Text("Research")
        } footer: {
            Text("Effects are in usual day-to-day swings of the outcome at the dose below; + = better. Expected effect: all your goal outcomes, each group weighted by its share.")
        }
        Section("Taking it") {
            if let f = str("form") { LabeledContent("Form", value: f) }
            if let d = str("dose") { LabeledContent("Dose", value: d) }
            if let u = num("usd_per_day") { LabeledContent("Cost", value: String(format: "$%.2f a day · $%.0f a month", u, u * 30)) }
            if let p = str("product") { Text(p).font(.system(size: 12)).foregroundStyle(Theme.muted) }
            if let t = str("time_to_effect") { LabeledContent("Time to effect", value: t) }
            if let b = str("better_form_of_name") { LabeledContent("Better form of", value: b) }
            if let o = str("overlaps") { Text("Overlap: " + o).font(.system(size: 13)) }
        }
        let inter = item.raw["interactions"] as? [[String: Any]] ?? []
        Section("Interactions with what you take") {
            if inter.isEmpty { Text("None known.").foregroundStyle(Theme.muted) }
            ForEach(Array(inter.enumerated()), id: \.offset) { _, i in
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(i["with"] as? String ?? "").font(.system(size: 14, weight: .semibold))
                        Spacer()
                        let l = i["level"] as? String ?? ""
                        Pill(text: l, kind: l == "minor" ? .info : .warn)
                    }
                    if let n = i["note"] as? String, !n.isEmpty { Text(n).font(.system(size: 12)).foregroundStyle(Theme.muted) }
                }
            }
        }
    }

    @ViewBuilder private var changeSections: some View {
        Section {
            if let s = str("suggestion") { Text(s).font(.system(size: 15, weight: .semibold)) }
            if let r = str("reason") { Text(r).font(.system(size: 14)) }
            if let w = str("stated_reasons") {
                Text("You take it for: " + w + (str("reason_note").map { " — research: " + $0 } ?? ""))
                    .font(.system(size: 13)).foregroundStyle(Theme.accent)
            }
            if let i = num("impact") { LabeledContent("Expected impact", value: String(format: "%+.3f", i) + " · " + (str("grade") ?? "none")) }
            if let m = num("usd_per_month") {
                LabeledContent("Cost", value: m < 0 ? String(format: "saves $%.2f a month", -m) : String(format: "+$%.2f a month", m))
            }
            groupRows(withGrade: false)
        } header: {
            Text(SupplementDiscoveryView.actionLabel(str("action")).capitalized)
        } footer: {
            Text("Impact = the expected change in your goal outcomes from making the change (SD of day-to-day swings, + = better).")
        }
        let inter = item.raw["interactions"] as? [[String: Any]] ?? []
        if !inter.isEmpty {
            Section("Interactions") {
                ForEach(Array(inter.enumerated()), id: \.offset) { _, i in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(i["with"] as? String ?? "").font(.system(size: 14, weight: .semibold))
                            Spacer()
                            Pill(text: i["level"] as? String ?? "", kind: (i["level"] as? String) == "minor" ? .info : .warn)
                        }
                        Text(i["note"] as? String ?? "").font(.system(size: 12)).foregroundStyle(Theme.muted)
                    }
                }
            }
        }
        Section("My data") {
            if let o = num("own"), let se = num("own_se") {
                LabeledContent(str("pack").map { "\($0), day on vs off" } ?? "Day on vs off", value: String(format: "%+.3f ± %.3f", o, se))
            }
            if let n = str("own_note") { Text(n).font(.system(size: 13)) }
            if str("pack") != nil {
                Text("Taken in a pack on the same days: your data measures the pack as one, so this rests on research.")
                    .font(.system(size: 12)).foregroundStyle(Theme.muted)
            }
        }
    }

    @ViewBuilder private func groupRows(withGrade: Bool) -> some View {
        ForEach(Array((item.raw["research_groups"] as? [[String: Any]] ?? []).enumerated()), id: \.offset) { _, g in
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(g["scope"] as? String ?? "").font(.system(size: 14, weight: .semibold))
                    if g["gap"] as? Bool == true { Pill(text: "gap", kind: .good) }
                    Spacer()
                    let e = (g["effect"] as? NSNumber)?.doubleValue ?? 0
                    Text(String(format: "%+.2f", e)).font(.system(size: 14).monospacedDigit())
                        .foregroundStyle(e > 0 ? Theme.good : e < 0 ? Color.red : Theme.muted)
                    if withGrade, let gr = g["grade"] as? String { Pill(text: gr, kind: gr == "strong" ? .good : gr == "moderate" ? .info : .warn) }
                }
                if let w = g["rationale"] as? String, !w.isEmpty { Text(w).font(.system(size: 12)).foregroundStyle(Theme.muted) }
            }
        }
    }

    static func link(_ c: [String: Any]) -> URL? {
        if let d = c["doi"] as? String, !d.isEmpty { return URL(string: "https://doi.org/" + d) }
        if let p = c["pmid"] as? String, !p.isEmpty { return URL(string: "https://pubmed.ncbi.nlm.nih.gov/\(p)/") }
        if let p = c["pmid"] as? NSNumber { return URL(string: "https://pubmed.ncbi.nlm.nih.gov/\(p.intValue)/") }
        if let t = c["title"] as? String, !t.isEmpty,
           let q = t.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) {
            return URL(string: "https://pubmed.ncbi.nlm.nih.gov/?term=\(q)")
        }
        return nil
    }
}
