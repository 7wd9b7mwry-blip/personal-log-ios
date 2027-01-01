import SwiftUI

/// Who played each game (public.app_games / app_game_player_set): me, someone else or both, most recently played first.
/// Someone else's game is left out of my play sessions; both / unmarked count as mine.
struct GamesView: View {
    @EnvironmentObject var store: Store
    @State private var games: [Game] = []
    @State private var error: String?
    @State private var onlyUnmarked = false
    @State private var coop: [[String: Any]] = []   // co-op sessions (an event card: hidden when none)
    @State private var whoSkill: String?            // #842: loso:overall agreement footnote

    struct Game: Identifiable {
        let family, itemId, name: String
        let hours: Double
        let allH: Double?   // the game on every platform, when it's on more than one (as Watched > To rate; #160)
        let last: Date?
        let accounts: [String]
        var player: String?
        var id: String { family + ":" + itemId }
    }

    var body: some View {
        List {
            if let error { Text(error).font(.footnote).foregroundStyle(.red) }
            HubInsightCard(report: "Hobbies & free time", starters: ["Which games do I play most, and when?",
                                                                     "How does gaming time go with my sleep and mood?"])
                .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
            if !coop.isEmpty {
                Section("Co-op nights") {
                    ForEach(Array(coop.prefix(3).enumerated()), id: \.offset) { _, n in CoopNightCard(night: n) {
                        coop = await CoopNights.fetch(store.creds)
                    } }
                }
            }
            Toggle("Only unmarked", isOn: $onlyUnmarked)
            Section {
                ForEach($games) { $g in
                    if !onlyUnmarked || g.player == nil {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(g.name).font(.headline)
                            Text(detail(g)).font(.caption).foregroundStyle(.secondary)
                            BrainBadge(keys: [g.id])
                            Picker("Who", selection: Binding(get: { g.player ?? "" }, set: { v in
                                g.player = v.isEmpty ? nil : v
                                let game = g
                                Task { await set(game, v) }
                            })) {
                                Text("Me").tag("me")
                                Text("Other").tag("other")
                                Text("Both").tag("both")
                                Text("?").tag("")
                            }
                            .pickerStyle(.segmented)
                        }
                        .padding(.vertical, 2)
                    }
                }
            } footer: {
                if let whoSkill { Text(whoSkill) }
            }
        }
        .navigationTitle("Who played")
        .refreshable { await load() }
        .task { await load() }
        .task { await BrainItems.shared.load(store.creds) }
    }

    private func detail(_ g: Game) -> String {
        var p = [g.family == "psn" ? "PlayStation" : "Steam", "\(g.hours.formatted(.number.precision(.fractionLength(0...1)))) h"]
        if let a = g.allH { p.append("\(a.formatted(.number.precision(.fractionLength(0...1)))) h on both platforms") }
        if let l = g.last { p.append("last " + l.formatted(date: .abbreviated, time: .omitted)) }
        let extra = g.accounts.filter { $0.hasPrefix("psn_") }.map { String($0.dropFirst(4)) }
        if !extra.isEmpty { p.append("accounts: " + ((g.accounts.contains("psn") ? ["first"] : []) + extra).joined(separator: ", ")) }
        return p.joined(separator: " · ")
    }

    private func load() async {
        coop = await CoopNights.fetch(store.creds)
        whoSkill = await MT.whoSkillLine(store.creds)
        do {
            let d = try await API(creds: store.creds).rpc("app_games")
            let iso = ISO8601DateFormatter()
            iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            let iso2 = ISO8601DateFormatter()
            let rows = (try JSONSerialization.jsonObject(with: d)) as? [[String: Any]] ?? []
            games = rows.compactMap { x in
                guard let f = x["family"] as? String, let i = x["item_id"] as? String else { return nil }
                let last = (x["last"] as? String).flatMap { iso.date(from: $0) ?? iso2.date(from: $0) }
                return Game(family: f, itemId: i, name: x["name"] as? String ?? i,
                            hours: (x["hours"] as? NSNumber)?.doubleValue ?? 0, allH: (x["all_h"] as? NSNumber)?.doubleValue, last: last,
                            accounts: x["accounts"] as? [String] ?? [], player: x["player"] as? String)
            }
            error = nil
        } catch {
            self.error = "Couldn't load: \(APIError.describe(error))"
        }
    }

    private func set(_ g: Game, _ v: String) async {
        do {
            _ = try await API(creds: store.creds).rpc("app_game_player_set",
                                                      json: ["p_family": g.family, "p_item_id": g.itemId, "p_player": v])
        } catch {
            self.error = "Couldn't save: \(APIError.describe(error))"
        }
    }
}
