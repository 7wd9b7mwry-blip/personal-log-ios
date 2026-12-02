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

    init(_ j: [String: Any]) {
        leans = j["leans"] as? String ?? "none"
        confidence = j["confidence"] as? String
        score = (j["score"] as? NSNumber)?.doubleValue
        timing = j["timing"] as? String
        timingConfidence = j["timing_confidence"] as? String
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
/// (neutral); faint when weak, so a lean doesn't read like a finding. Nothing without estimates.
struct EffectBadge: View {
    let info: EffectInfo?
    var showTiming = false

    var body: some View {
        if let info, info.leans != "none" {
            HStack(spacing: 2) {
                Image(systemName: info.leans == "helps" ? "arrow.up" : info.leans == "hurts" ? "arrow.down" : "minus")
                if showTiming, let t = info.timing, t == "earlier" || t == "later" {
                    Image(systemName: "clock")
                    Text(t)
                }
            }
            .font(.system(size: 10, weight: .bold))
            .foregroundStyle(color(info.leans))
            .padding(.horizontal, 5).padding(.vertical, 2)
            .background(color(info.leans).opacity(0.12), in: Capsule())
            .opacity(info.confidence == "weak" ? 0.55 : 1)
            .accessibilityLabel("\(info.leans), \(info.confidence ?? "") evidence")
        }
    }

    private func color(_ leans: String) -> Color {
        leans == "helps" ? Theme.good : leans == "hurts" ? .red : Theme.muted
    }
}

/// The sheet behind a badge: the score and how sure, the timing (chores), what it helps and hurts (each with the
/// raw estimate, its q and how likely it is real), per outcome group, and how to read it.
struct EntityEffectSheet: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    let target: EffectTarget
    @State private var data: [String: Any] = [:]
    @State private var error: String?

    var body: some View {
        NavigationStack {
            ZStack {
                Theme.page.ignoresSafeArea()
                ScrollView {
                    LazyVStack(spacing: 14) {
                        if let error { Muted(text: error) }
                        summary
                        if let t = data["timing"] as? [String: Any] { timingCard(t) }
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
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .task { await load() }
        }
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
                if let c = info.confidence { Pill(text: c, kind: c == "strong" ? .good : c == "moderate" ? .info : .warn) }
            }
            if let s = info.score {
                Muted(text: String(format: "%+.4f SD on the average of your goal outcomes, for a typical day's difference.", s)).padding(.top, 4)
            }
            if let levers = data["levers"] as? [String], !levers.isEmpty {
                Muted(text: "From: " + levers.map { $0.replacingOccurrences(of: "_", with: " ") }.joined(separator: ", ")).padding(.top, 2)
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

    private func outcomeRow(_ o: [String: Any], good: Bool) -> some View {
        CardLine {
            HStack {
                Text(o["outcome"] as? String ?? "?").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text)
                Spacer()
                if let e = (o["effect_sd"] as? NSNumber)?.doubleValue {
                    Text(String(format: "%+.2f SD", e)).font(.system(size: 13).monospacedDigit()).foregroundStyle(good ? Theme.good : Theme.warn)
                }
            }
            Muted(text: [o["lever"] as? String,
                         (o["q"] as? NSNumber).map { String(format: "q %.2f", $0.doubleValue) },
                         (o["p_real"] as? NSNumber).map { String(format: "%.0f%% likely real", $0.doubleValue * 100) },
                         (o["n"] as? NSNumber).map { "\($0.intValue) days" }].compactMap { $0 }.joined(separator: " · "))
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
        } catch {
            self.error = error.localizedDescription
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
            }
        }
        .task(id: reload) { await load(refresh: reload > 0) }
    }

    private func load(refresh: Bool) async {
        var body: [String: Any] = ["page": "recs", "list": section]
        if refresh { body["refresh"] = true }
        if let d = try? await API(creds: store.creds).function("app-insight", json: body, timeout: 30),
           let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
            ai = j
        }
    }
}

/// A Recommendations section: Habits (chores and choosable levers by their net effect on my goal outcomes, or one
/// outcome group's) or Food (recipes by benefit per 100 kcal over $ per 100 kcal, or by outcome, calories or protein
/// per $; optionally only what fits today's calories). The overall's formula is shown; tap a row for the sheet.
struct RecsSectionView: View {
    @EnvironmentObject var store: Store
    let section: String   // habits | food
    @State private var sort = "overall"
    @State private var fits = false
    @State private var data: [String: Any] = [:]
    @State private var error: String?
    @State private var open: EffectTarget?
    @State private var refreshes = 0

    var body: some View {
        ZStack {
            Theme.page.ignoresSafeArea()
            ScrollView {
                LazyVStack(spacing: 14) {
                    RecsSummaryCard(section: section, reload: refreshes)
                    controls
                    if let error { Muted(text: error) }
                    Card(title: "Ranking", intro: data["formula"] as? String) {
                        let items = data["items"] as? [[String: Any]] ?? []
                        if items.isEmpty { Muted(text: "Nothing to rank yet.") }
                        ForEach(Array(items.enumerated()), id: \.offset) { i, x in row(i + 1, x) }
                    }
                }
                .padding(16)
            }
            .refreshable { refreshes += 1; await load() }
        }
        .navigationTitle(section == "food" ? "Food" : "Habits")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: "\(sort)|\(fits)") { await load() }
        .sheet(item: $open) { t in EntityEffectSheet(target: t) }
    }

    @ViewBuilder private var controls: some View {
        if section == "food" {
            Picker("Sort", selection: $sort) {
                Text("Overall").tag("overall")
                Text("Outcome").tag("outcome")
                Text("kcal/$").tag("value")
                Text("Protein/$").tag("protein")
            }
            .pickerStyle(.segmented)
            Toggle("Fits what's left today", isOn: $fits).font(.system(size: 14))
        } else {
            let groups = data["groups"] as? [String] ?? []
            Picker("Rank by", selection: $sort) {
                Text("Overall").tag("overall")
                ForEach(groups, id: \.self) { Text($0).tag($0) }
            }
            .pickerStyle(.menu)
        }
    }

    private func row(_ n: Int, _ x: [String: Any]) -> some View {
        let info = EffectInfo(x)
        let kind = x["kind"] as? String ?? section
        let name = x["name"] as? String ?? x["key"] as? String ?? "?"
        return Button { open = EffectTarget(kind: kind, key: x["key"] as? String ?? name, title: name) } label: {
            CardLine {
                HStack(alignment: .top) {
                    Text("\(n)").font(.system(size: 14, weight: .semibold).monospacedDigit()).foregroundStyle(Theme.muted)
                        .frame(width: 24, alignment: .trailing)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(name).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text)
                            EffectBadge(info: info, showTiming: true)
                        }
                        Muted(text: detail(x))
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 0) {
                        Text(value(x)).font(.system(size: 15, weight: .semibold).monospacedDigit()).foregroundStyle(Theme.text)
                        Text(info.confidence ?? "").font(.caption2).foregroundStyle(Theme.muted)
                    }
                }
            }
        }
        .buttonStyle(.plain)
    }

    private func num(_ x: [String: Any], _ k: String) -> Double? { (x[k] as? NSNumber)?.doubleValue }

    private func value(_ x: [String: Any]) -> String {
        if section == "food" {
            switch sort {
            case "outcome": return num(x, "per_1000kcal").map { String(format: "%+.3f", $0) } ?? "–"
            case "value": return num(x, "kcal_per_usd").map { String(format: "%.0f", $0) } ?? "–"
            case "protein": return num(x, "protein_per_usd").map { String(format: "%.1f g", $0) } ?? "–"
            default: return num(x, "overall").map { String(format: "%.2f", $0) } ?? "no price"
            }
        }
        let v = sort == "overall" ? num(x, "overall") : num(x, "group_score")
        return v.map { String(format: "%+.4f", $0) } ?? "–"
    }

    private func detail(_ x: [String: Any]) -> String {
        if section == "food" {
            return [num(x, "per_100kcal").map { String(format: "$%.2f / 100 kcal", $0) },
                    num(x, "benefit_per_100kcal").map { String(format: "benefit %.2f", $0) },
                    num(x, "cost").map { String(format: "$%.2f a serving", $0) },
                    num(x, "kcal").map { String(format: "%.0f kcal", $0) },
                    (x["logs"] as? NSNumber).map { "eaten \($0.intValue)x" }].compactMap { $0 }.joined(separator: " · ")
        }
        var parts: [String] = []
        if x["kind"] as? String == "chore" { parts.append("chore") }
        if let h = x["top_help"] as? String { parts.append("+ " + h) }
        if let h = x["top_hurt"] as? String { parts.append("− " + h) }
        return parts.joined(separator: " · ")
    }

    private func load() async {
        var body: [String: Any] = ["p_section": section, "p_sort": sort]
        if section == "food", fits { body["p_filter"] = "fits" }
        do {
            let d = try await API(creds: store.creds).rpc("app_recs_section", json: body)
            data = (try JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}
