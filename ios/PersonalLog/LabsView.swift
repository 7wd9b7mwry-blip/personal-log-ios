import SwiftUI

/// Labs (analysis.lab through public.app_labs / app_lab_set): experiments behind a switch until they prove themselves.
/// Since 2026-12-05 (migration 20261214163500) the labs come in categories (Sleep, Habits & watch, Home & chores, ...)
/// of cards: a card groups closely related labs, each still its own key and value, as menu rows. Graduated labs (on and
/// verified, nothing to switch) and retired ones (no code reads them) sit collapsed at the bottom. Tapping a lab's title
/// opens its description, options with the evidence the job wrote for each, and the note.
@MainActor
final class LabsModel: ObservableObject {
    @Published var labs: [[String: Any]] = []
    @Published var error: String?
    @Published var busy: String?

    func load(_ creds: Credentials) async {
        do {
            let d = try await API(creds: creds).rpc("app_labs")
            labs = (try JSONSerialization.jsonObject(with: d) as? [[String: Any]]) ?? []
            error = nil
        } catch {
            self.error = APIError.describe(error)
        }
    }

    func set(_ creds: Credentials, _ key: String, _ value: String) async {
        busy = key
        defer { busy = nil }
        do {
            _ = try await API(creds: creds).rpc("app_lab_set", json: ["p_key": key, "p_value": value])
            if key == HeadMotion.labKey { await HeadMotion.shared.resume(creds) }   // start / stop capture now
            await load(creds)
        } catch {
            self.error = APIError.describe(error)
        }
    }

    func lab(_ key: String) -> [String: Any]? { labs.first { $0["key"] as? String == key } }
}

/// One lab's fields, read the same way everywhere
struct LabInfo {
    let raw: [String: Any]
    var key: String { raw["key"] as? String ?? "" }
    var title: String { raw["title"] as? String ?? key }
    var value: String { raw["value"] as? String ?? "" }
    var status: String { raw["status"] as? String ?? "active" }
    var control: String? { raw["control"] as? String }
    var options: [(String, String)] {
        (raw["options"] as? [[String: Any]] ?? []).map { o in
            let v = o["value"] as? String ?? ""
            return (v, o["label"] as? String ?? v)
        }
    }
    var optionLabel: String { options.first { $0.0 == value }?.1 ?? value }
    var isOn: Bool { !["off", "standard", "old", ""].contains(value) }
    var categoryKey: String { raw["category"] as? String ?? (raw["area"] as? String ?? "other") }
    var categoryTitle: String { raw["category_title"] as? String ?? (raw["area"] as? String)?.capitalized ?? "Other" }
    var categorySort: Int { raw["category_sort"] as? Int ?? 100 }
    var cardKey: String { raw["card"] as? String ?? key }
    var cardTitle: String { raw["card_title"] as? String ?? title }
    var cardSort: Int { raw["card_sort"] as? Int ?? 100 }
    var controlText: String? {
        switch control {
        case "blind": return "System-controlled, blind"
        case "visible": return "System-controlled, you notice"
        case "you": return "Needs you to act"
        default: return nil
        }
    }
    /// a short status line for the row: a trial's verdict, else the lab's overall summary
    var statusLine: String? {
        let results = raw["results"] as? [String: Any] ?? [:]
        if let t = results["trial"] as? [String: Any], let v = t["verdict"] as? String, !v.isEmpty { return v }
        if let s = results["summary"] as? String, !s.isEmpty { return s }
        return nil
    }
    var portfolio: [String: Any]? { raw["portfolio"] as? [String: Any] }
    var nextExperimentRank: Int? { (portfolio?["next_rank"] as? NSNumber)?.intValue }
    var estDaysToVerdict: Int? { (portfolio?["est_days"] as? NSNumber)?.intValue }
    var portfolioCompatible: Bool { portfolio?["compatible"] as? Bool ?? false }
    var portfolioReason: String? { portfolio?["reason"] as? String }
    func matches(_ q: String) -> Bool {
        let q = q.lowercased()
        return [title, key, cardTitle, categoryTitle, raw["description"] as? String ?? ""]
            .contains { $0.lowercased().contains(q) }
    }
}

struct LabsView: View {
    @EnvironmentObject var store: Store
    @StateObject private var model = LabsModel()
    @ObservedObject private var head = HeadMotion.shared
    @State private var query = ""
    @State private var openKey: String?
    @State private var expanded: Set<String> = []
    @State private var showGraduated = false
    @State private var showRetired = false

    private var all: [LabInfo] { model.labs.map { LabInfo(raw: $0) } }

    /// #589: highest-ranked ready-to-start trial from analysis.trial_portfolio (compatible with running trials).
    private var nextExperiment: LabInfo? {
        all.filter { $0.status == "active" && !$0.isOn && $0.nextExperimentRank != nil }
           .sorted { ($0.nextExperimentRank ?? 999) < ($1.nextExperimentRank ?? 999) }
           .first
    }

    private func nextExperimentSubtitle(_ l: LabInfo) -> String {
        var parts: [String] = []
        if let d = l.estDaysToVerdict { parts.append("~\(d) d to verdict") }
        if l.portfolioCompatible { parts.append("compatible with running trials") }
        if let r = l.portfolioReason, !r.isEmpty { parts.append(r) }
        return parts.isEmpty ? "Ready to start in Labs" : parts.joined(separator: " · ")
    }

    var body: some View {
        List {
            if let error = model.error { Text(error).foregroundStyle(.red).font(.footnote) }
            if query.isEmpty {
                if head.enabled { HeadPostureCard() }   // Labs 'airpods_posture': today's forward-head minutes
                // every model's skill over time, the weekly self-test and planted-effect recovery (feature request #78)
                NavigationLink { ModelSkillView() } label: { Label("Model skill history", systemImage: "chart.xyaxis.line") }
                if let next = nextExperiment {
                    Section("Next experiment") {
                        Button { openKey = next.key } label: {
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: "flask.fill").foregroundStyle(.blue).padding(.top, 2)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(next.title).foregroundStyle(.primary)
                                    Text(nextExperimentSubtitle(next)).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary).padding(.top, 4)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                ForEach(categories, id: \.key) { c in
                    Section {
                        ForEach(cards(in: c.key), id: \.key) { card in cardView(card.key, card.title, card.labs) }
                    } header: {
                        Text(c.title)
                    }
                }
                let graduated = all.filter { $0.status == "graduated" }
                if !graduated.isEmpty {
                    Section {
                        DisclosureGroup(isExpanded: $showGraduated) {
                            ForEach(graduated, id: \.key) { row($0, caption: $0.categoryTitle + " · " + $0.cardTitle) }
                        } label: {
                            Label("Graduated (\(graduated.count))", systemImage: "checkmark.seal")
                        }
                    } footer: {
                        Text("On, verified for days and nothing to switch: still on, just out of the way.")
                    }
                }
                let retired = all.filter { $0.status == "retired" }
                if !retired.isEmpty {
                    Section {
                        DisclosureGroup(isExpanded: $showRetired) {
                            ForEach(retired, id: \.key) { row($0, caption: $0.categoryTitle) }
                        } label: {
                            Label("Retired (\(retired.count))", systemImage: "archivebox")
                        }
                    } footer: {
                        Text("Nothing reads these any more; kept for the record.")
                    }
                }
            } else {
                let hits = all.filter { $0.matches(query) }
                if hits.isEmpty { Text("No lab matches").foregroundStyle(.secondary) }
                ForEach(hits, id: \.key) { l in
                    row(l, caption: l.categoryTitle + " · " + l.cardTitle + (l.status == "active" ? "" : " · " + l.status))
                }
            }
        }
        .overlay { if model.labs.isEmpty && model.error == nil { ProgressView() } }
        .searchable(text: $query, prompt: "Search labs")
        .navigationTitle("Labs")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $openKey) { key in LabDetailView(key: key, model: model) }
        .refreshable { await model.load(store.creds) }
        .task { await model.load(store.creds) }
    }

    /// active labs' categories in their order
    private var categories: [(key: String, title: String)] {
        var seen = Set<String>()
        var out: [(key: String, title: String)] = []
        for l in all.filter({ $0.status == "active" }).sorted(by: { $0.categorySort < $1.categorySort }) {
            if seen.insert(l.categoryKey).inserted { out.append((key: l.categoryKey, title: l.categoryTitle)) }
        }
        return out
    }

    /// a category's cards (active labs only), each with its labs, in card order
    private func cards(in category: String) -> [(key: String, title: String, labs: [LabInfo])] {
        let labs = all.filter { $0.status == "active" && $0.categoryKey == category }
        var order: [String] = []
        var byCard: [String: [LabInfo]] = [:]
        for l in labs.sorted(by: { ($0.cardSort, $0.cardTitle) < ($1.cardSort, $1.cardTitle) }) {
            if byCard[l.cardKey] == nil { order.append(l.cardKey) }
            byCard[l.cardKey, default: []].append(l)
        }
        var out: [(key: String, title: String, labs: [LabInfo])] = []
        for k in order { if let ls = byCard[k], let first = ls.first { out.append((key: k, title: first.cardTitle, labs: ls)) } }
        return out
    }

    @ViewBuilder
    private func cardView(_ key: String, _ title: String, _ labs: [LabInfo]) -> some View {
        if labs.count == 1, let l = labs.first {
            row(l, caption: nil)
        } else {
            DisclosureGroup(isExpanded: Binding(get: { expanded.contains(key) },
                                                set: { if $0 { expanded.insert(key) } else { expanded.remove(key) } })) {
                ForEach(labs, id: \.key) { row($0, caption: nil) }
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                    Text("\(labs.count) labs · \(labs.filter(\.isOn).count) on")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    /// a lab as a menu row: the title (tap for its results and options) and the option in use as a menu
    private func row(_ l: LabInfo, caption: String?) -> some View {
        HStack(alignment: .center) {
            Button { openKey = l.key } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(l.title).foregroundStyle(.primary).multilineTextAlignment(.leading)
                    if let c = caption { Text(c).font(.caption2).foregroundStyle(.secondary) }
                    if let t = l.controlText { Text(t).font(.caption2).foregroundStyle(Color.accentColor) }
                    if l.control != nil, let s = l.statusLine {
                        Text(s).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
            }
            .buttonStyle(.borderless)
            Spacer()
            if model.busy == l.key {
                ProgressView()
            } else {
                Picker(l.title, selection: Binding(get: { l.value },
                                                   set: { v in Task { await model.set(store.creds, l.key, v) } })) {
                    ForEach(l.options, id: \.0) { o in Text(o.1).tag(o.0) }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .disabled(model.busy != nil)
            }
        }
    }
}

/// One lab: what it does, its overall verdict, its options with the evidence for each (tap one to switch), the note
struct LabDetailView: View {
    @EnvironmentObject var store: Store
    let key: String
    @ObservedObject var model: LabsModel

    var body: some View {
        List {
            if let error = model.error { Text(error).foregroundStyle(.red).font(.footnote) }
            if let raw = model.lab(key) { content(LabInfo(raw: raw)) }
        }
        .navigationTitle(LabInfo(raw: model.lab(key) ?? ["key": key]).title)
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await model.load(store.creds) }
    }

    @ViewBuilder
    private func content(_ l: LabInfo) -> some View {
        let results = l.raw["results"] as? [String: Any] ?? [:]
        Section {
            Text(l.raw["description"] as? String ?? "").font(.footnote).foregroundStyle(.secondary)
            // a lab's overall verdict (e.g. "Kept Old. Leave-one-out ... old 0.46 vs new -0.01"), when the job writes
            // one for the whole lab rather than per option
            if let s = results["summary"] as? String, !s.isEmpty {
                Label { Text(s).font(.footnote) } icon: { Image(systemName: "checkmark.seal") }
            } else if let t = results["trial"] as? [String: Any], let v = t["verdict"] as? String, !v.isEmpty {
                // a randomized trial's state (daylight / caffeine nudges)
                Label { Text("Trial: " + v).font(.footnote) } icon: { Image(systemName: "dice") }
            }
            if let t = l.controlText {
                Label { Text(t).font(.footnote) } icon: { Image(systemName: l.control == "you" ? "hand.raised" : "gearshape") }
            }
            if l.status != "active", let n = l.raw["status_note"] as? String {
                Label { Text(l.status.capitalized + ": " + n).font(.footnote) }
                    icon: { Image(systemName: l.status == "retired" ? "archivebox" : "checkmark.seal") }
            }
        } header: {
            Text(l.categoryTitle + " · " + l.cardTitle)
        }
        if l.key == "lucid_cue" {
            // the training the cue is learned with, played on the phone (the last push here: no value links after it)
            NavigationLink { LucidTrainingView() } label: {
                Label("Lucid dream training", systemImage: "moon.zzz")
            }
        }
        Section {
            ForEach(l.options, id: \.0) { o in
                let v = o.0
                Button {
                    Task { await model.set(store.creds, l.key, v) }
                } label: {
                    HStack(alignment: .top) {
                        Image(systemName: v == l.value ? "largecircle.fill.circle" : "circle")
                            .foregroundStyle(v == l.value ? Color.accentColor : .secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(o.1).foregroundStyle(.primary)
                            if let r = results[v] as? [String: Any] {
                                if let top = r["top"] as? [String], !top.isEmpty {
                                    Text((r["summary"] as? String)?.components(separatedBy: " Strongest:").first ?? "")
                                        .font(.caption).foregroundStyle(.secondary)
                                    ForEach(top.prefix(5), id: \.self) { t in
                                        Text("• " + t).font(.caption2).foregroundStyle(.secondary)
                                    }
                                } else if let s = r["summary"] as? String {
                                    Text(s).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                        Spacer()
                        if model.busy == l.key { ProgressView() }
                    }
                }
                .disabled(model.busy != nil)
            }
        } header: {
            Text("Options")
        } footer: {
            if let n = l.raw["results_note"] as? String { Text(n) }
        }
    }
}
