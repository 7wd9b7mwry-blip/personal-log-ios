import SwiftUI

/// Brain engagement per item (the user, 2026-12-04: "This should be used on YouTube videos and everything else
/// anyways"): the Muse EEG while I watched / played / listened to / used each thing, from the clean awake epochs only,
/// against the rest of the same day (public.app_brain_items over eeg.item_engagement, analysis/eeg_exposure.py).
/// Engagement = the engagement index (beta / (alpha + theta)) in SDs of all my clean awake epochs; faded halfway =
/// the second half's engagement 0.4 SD+ under the first half's; zoned out = clean minutes 1 SD+ under my usual
/// engagement or over my usual drowsiness.

/// One load shared by every badge on screen (Media sheets, Ratings, Games, the EEG page); refreshed after 5 min.
@MainActor
final class BrainItems: ObservableObject {
    static let shared = BrainItems()
    @Published private(set) var byKey: [String: [String: Any]] = [:]
    @Published private(set) var loaded = false
    private var loadedAt: Date?

    func load(_ creds: Credentials, force: Bool = false) async {
        if !force, let t = loadedAt, Date().timeIntervalSince(t) < 300 { return }
        guard let d = try? await API(creds: creds).rpc("app_brain_items", json: ["p_days": 7]),
              let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else {
            loaded = true
            return
        }
        var m: [String: [String: Any]] = [:]
        for it in o["items"] as? [[String: Any]] ?? [] {
            for k in it["keys"] as? [String] ?? [] { m[k] = it }
        }
        byKey = m
        loaded = true
        loadedAt = Date()
    }

    func item(_ keys: [String]) -> [String: Any]? {
        for k in keys { if let it = byKey[k] { return it } }
        return nil
    }

    nonisolated static func num(_ v: Any?) -> Double? { (v as? NSNumber)?.doubleValue }

    nonisolated static func sd(_ v: Double) -> String { String(format: "%+.1f SD", v) }

    /// "Engaged +0.6 SD vs the rest of the day · 12 clean min · faded halfway"
    nonisolated static func summary(_ it: [String: Any]) -> String {
        let clean = num(it["clean_min"]) ?? 0
        guard it["enough"] as? Bool == true, let e = num(it["engagement"]) else {
            return String(format: "%.1f clean min of EEG so far; 3 make a reading", clean)
        }
        var p = ["Engagement " + sd(e) + " vs the rest of the day", String(format: "%.0f clean min", clean)]
        if let d = num(it["drowsy"]), abs(d) >= 0.3 { p.append("drowsiness " + sd(d)) }
        if let z = num(it["zoneout_min"]), z >= 1 { p.append(String(format: "zoned out %.0f min", z)) }
        if it["losing"] as? Bool == true { p.append("faded halfway") }
        return p.joined(separator: " · ")
    }

    nonisolated static func tint(_ e: Double?) -> Color {
        guard let e else { return Theme.muted }
        return e >= 0.3 ? Theme.good : e <= -0.3 ? Theme.warn : Theme.sub
    }
}

/// A one-line "Brain" reading for a title sheet; with no EEG yet, the hint (or nothing, hint: false). The screen
/// showing it loads BrainItems.shared (an empty view gets no .task of its own).
struct BrainLine: View {
    @ObservedObject private var brain = BrainItems.shared
    let keys: [String]
    var hint = true

    var body: some View {
        if let it = brain.item(keys) {
            Label(BrainItems.summary(it), systemImage: "brain.head.profile")
                .font(.footnote)
                .foregroundStyle(BrainItems.tint(BrainItems.num(it["engagement"])))
        } else if hint && brain.loaded {
            Label("No EEG for this yet: wear the headband while watching to fill this", systemImage: "brain.head.profile")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }
}

/// A small "Brain +0.4" capsule for list rows; nothing when the item has no reading. The list loads BrainItems.shared.
struct BrainBadge: View {
    @ObservedObject private var brain = BrainItems.shared
    let keys: [String]

    var body: some View {
        if let it = brain.item(keys), it["enough"] as? Bool == true, let e = BrainItems.num(it["engagement"]) {
            let faded = it["losing"] as? Bool == true
            Text("Brain " + String(format: "%+.1f", e) + (faded ? " · faded" : ""))
                .font(.caption2.weight(.semibold))
                .foregroundStyle(BrainItems.tint(e))
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(Theme.infoBg, in: Capsule())
        }
    }
}

/// EEG > More > What held your attention: the week's (or all time's) items by engagement, the ones that lost me,
/// the ones that faded halfway, apps and screens, and channels / artists / genres.
struct BrainEngagementView: View {
    @EnvironmentObject var store: Store
    @State private var data: [String: Any] = [:]
    @State private var songs: [String: Any] = [:]     // public.app_eeg_songs (moved here from the Fun lab 2026-12-05)
    @State private var days = 7
    @State private var loaded = false
    @State private var error: String?

    static let empty = "Wear the headband while watching, playing or scrolling to fill this."

    var body: some View {
        ZStack {
            Theme.page.ignoresSafeArea()
            ScrollView {
                LazyVStack(spacing: 14) {
                    if let error { Muted(text: error) }
                    Picker("Range", selection: $days) {
                        Text("This week").tag(7)
                        Text("All time").tag(3650)
                    }
                    .pickerStyle(.segmented)
                    list("Held your attention", "top", intro: "Engagement while it played vs the rest of that day, clean EEG only.")
                    list("Lost you", "bottom", intro: nil)
                    list("Faded halfway", "losing", intro: "The second half's engagement 0.4 SD or more under the first half's.")
                    list("Apps and screens", "apps", intro: "Phone and PC apps (and app groups) and the TV's inputs.")
                    groupsCard
                    songsCard
                    statusCard
                }
                .reportPage(pdf: nil)
            }
            .refreshable { await load() }
        }
        .navigationTitle("What held your attention")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: days) { await load() }
    }

    private var week: [String: Any] { data["week"] as? [String: Any] ?? [:] }

    private func list(_ title: String, _ key: String, intro: String?) -> some View {
        let rows = week[key] as? [[String: Any]] ?? []
        return Card(title: title, intro: intro) {
            if rows.isEmpty {
                Muted(text: loaded ? emptyText(key) : "Loading…")
            }
            ForEach(rows.indices, id: \.self) { k in
                BrainItemRow(item: rows[k])
            }
        }
    }

    /// Never an empty card: with readings in range, what's missing; else how much EEG there is and the hint.
    private func emptyText(_ key: String) -> String {
        let withEEG = (week["with_eeg"] as? NSNumber)?.intValue ?? 0
        guard withEEG > 0 else { return emptyLine }
        switch key {
        case "losing": return "Nothing faded halfway in this range."
        case "bottom": return "Every item with a reading is in the list above."
        case "apps": return "No app or TV reading in this range. " + Self.empty
        default: return "Only apps have readings in this range. " + Self.empty
        }
    }

    private var emptyLine: String {
        let w = week["waiting"] as? [String: Any] ?? [:]
        let n = (w["items"] as? NSNumber)?.intValue ?? 0
        guard n > 0 else { return Self.empty }
        let m = BrainItems.num(w["clean_min"]) ?? 0
        return "\(n) items have \(String(format: "%.0f", m)) clean min of EEG, under 3 each so far. " + Self.empty
    }

    private var groupsCard: some View {
        let rows = data["groups"] as? [[String: Any]] ?? []
        return Card(title: "Channels, artists, genres", intro: rows.isEmpty ? nil : "All time, pooled over their items.") {
            if rows.isEmpty { Muted(text: loaded ? Self.empty : "Loading…") }
            ForEach(rows.indices, id: \.self) { k in
                BrainGroupRow(group: rows[k])
            }
        }
    }

    /// Songs heard with the band on (YouTube Music, passive): focus, relaxation and heart rate vs the rest of that wear.
    private var songsCard: some View {
        let eng = (songs["engage"] as? [[String: Any]] ?? []).prefix(3)
        let rel = (songs["relax"] as? [[String: Any]] ?? []).prefix(3)
        return Card(title: "Songs: focus, relaxation, heart rate", intro: "Every YouTube Music track heard with the headband on, all time.") {
            if eng.isEmpty {
                Muted(text: loaded ? "No track heard with the headband on yet." : "Loading…")
            } else {
                Text("Most engaging").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.sub)
                ForEach(Array(eng.enumerated()), id: \.offset) { _, r in Muted(text: SongReactionsView.short(r)) }
                Text("Most relaxing").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.sub).padding(.top, 6)
                ForEach(Array(rel.enumerated()), id: \.offset) { _, r in Muted(text: SongReactionsView.short(r)) }
            }
            FunLinkRow(title: "All songs and artists") { SongReactionsView() }
        }
    }

    private var statusCard: some View {
        Card(title: "In the recommenders") {
            Muted(text: recLine)
        }
    }

    private var recLine: String {
        let r = data["recommenders"] as? [String: Any] ?? [:]
        let names = ["youtube": "YouTube", "film": "Movies and shows", "game": "Games"]
        let parts: [String] = ["youtube", "film", "game"].compactMap { k in
            guard let x = r[k] as? [String: Any] else { return nil }
            let n = (x["items_with_eeg"] as? NSNumber)?.intValue ?? 0
            let need = (x["needed"] as? NSNumber)?.intValue ?? 20
            let name: String = names[k] ?? k
            guard x["status"] as? String == "ok" else { return name + ": \(n) of \(need) rated items with EEG" }
            let helps: Bool = x["improves"] as? Bool ?? false
            return name + (helps ? ": helps on held-out items (Labs 'eeg_brain_recs')" : ": no held-out gain yet")
        }
        return parts.isEmpty ? "Checked after each nightly run." : parts.joined(separator: "\n")
    }

    private func load() async {
        do {
            let d = try await API(creds: store.creds).rpc("app_brain_items", json: ["p_days": days])
            data = (try JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
            if let s = try? await API(creds: store.creds).rpc("app_eeg_songs", json: ["p_limit": 3]) {
                songs = (try? JSONSerialization.jsonObject(with: s) as? [String: Any]) ?? [:]
            }
            error = nil
        } catch {
            if (error as? URLError)?.code == .cancelled { return }
            self.error = APIError.describe(error)
        }
        loaded = true
    }
}

/// One item: name, what it is, its engagement, and the rest of the reading under it.
struct BrainItemRow: View {
    let item: [String: Any]

    private static let kinds = ["video": "Video", "short": "Short", "movie": "Movie", "series": "Show", "game": "Game",
                                "track": "Song", "podcast": "Podcast", "clip": "TikTok", "app": "App",
                                "app category": "App group", "device": "TV input"]

    var body: some View {
        CardLine {
            HStack(alignment: .firstTextBaseline) {
                Text(item["name"] as? String ?? "?").font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text)
                    .lineLimit(2)
                Spacer()
                Text(value).font(.system(size: 14, weight: .semibold).monospacedDigit()).foregroundStyle(tint)
            }
            Muted(text: subtitle)
            if !extra.isEmpty { Muted(text: extra) }
        }
    }

    private var engagement: Double? { BrainItems.num(item["engagement"]) }
    private var tint: Color { BrainItems.tint(engagement) }
    private var value: String { engagement.map(BrainItems.sd) ?? "–" }

    private var subtitle: String {
        var p = [Self.kinds[item["kind"] as? String ?? ""] ?? "Item"]
        if let g = item["grp"] as? String, !g.isEmpty, g != item["name"] as? String { p.append(g) }
        p.append(String(format: "%.0f clean min", BrainItems.num(item["clean_min"]) ?? 0))
        return p.joined(separator: " · ")
    }

    private var extra: String {
        var p: [String] = []
        if let d = BrainItems.num(item["drowsy"]) { p.append("drowsiness " + BrainItems.sd(d)) }
        if let h = BrainItems.num(item["hr_vs_rest"]) { p.append(String(format: "HR %+.0f", h)) }
        if let z = BrainItems.num(item["zoneout_min"]), z >= 1 { p.append(String(format: "zoned out %.0f min", z)) }
        if let h = BrainItems.num(item["half_delta"]) { p.append("2nd half " + BrainItems.sd(h)) }
        return p.joined(separator: " · ")
    }
}

/// A channel / artist / genre / author, pooled over its items.
struct BrainGroupRow: View {
    let group: [String: Any]

    var body: some View {
        CardLine {
            HStack(alignment: .firstTextBaseline) {
                Text(group["grp"] as? String ?? "?").font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text)
                Spacer()
                Text(value).font(.system(size: 14, weight: .semibold).monospacedDigit())
                    .foregroundStyle(BrainItems.tint(BrainItems.num(group["engagement"])))
            }
            Muted(text: subtitle)
        }
    }

    private var value: String { BrainItems.num(group["engagement"]).map(BrainItems.sd) ?? "–" }

    private var subtitle: String {
        let kind = (group["grp_kind"] as? String ?? "group").capitalized
        let n = (group["items"] as? NSNumber)?.intValue ?? 0
        let m = BrainItems.num(group["clean_min"]) ?? 0
        return kind + " · \(n) item" + (n == 1 ? "" : "s") + String(format: " · %.0f clean min", m)
    }
}

/// The Report tab's Brain card (public.app_brain_report -> eeg.brain_report, the same lines as the report's Brain
/// section): last night's EEG sleep next to Oura's, yesterday's waking EEG, what held attention, EEG around events,
/// the EEG experiments. Every section always has a line; tap through to the EEG page.
struct BrainReportCard: View {
    @EnvironmentObject var store: Store
    var title = "Brain"
    @State private var sections: [[String: Any]] = []
    @State private var error: String?

    var body: some View {
        Card(title: title, intro: "The Muse: sleep stages from the EEG, waking scores as percentiles of your own clean data.") {
            if let error { Muted(text: error) }
            ForEach(Array(sections.enumerated()), id: \.offset) { _, s in
                VStack(alignment: .leading, spacing: 3) {
                    Text(s["title"] as? String ?? "").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.muted)
                    ForEach(Array((s["lines"] as? [[String: Any]] ?? []).enumerated()), id: \.offset) { _, l in
                        Text(l["text"] as? String ?? "")
                            .font(.system(size: l["muted"] as? Bool == true ? 13 : 14))
                            .foregroundStyle(l["muted"] as? Bool == true ? Theme.muted : Theme.text)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.vertical, 5)
            }
            NavigationLink(value: EntityRoute.eeg) {
                Text("EEG page").font(.system(size: 14, weight: .semibold))
            }
            .padding(.top, 4)
        }
        .task { await load() }
    }

    private func load() async {
        do {
            let d = try await API(creds: store.creds).rpc("app_brain_report")
            let j = (try JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
            sections = j["sections"] as? [[String: Any]] ?? []
            error = nil
        } catch {
            if (error as? URLError)?.code == .cancelled { return }
            self.error = APIError.describe(error)
        }
    }
}
