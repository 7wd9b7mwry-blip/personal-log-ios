import SwiftUI

/// Searches > Venture ideas > Roblox games (phone request #1502: "see progress per Roblox game in the app, including
/// latest screenshots etc"): each game of the playtest loop with its state, scores, newest screenshot and week of
/// work; a game page with the screenshots, the last playtest's verdict and scores, recent commits and players.
/// RPCs app_roblox_games / app_roblox_game (supabase/migrations/20261227280500_roblox_game_progress.sql), filled
/// every 30 min by scripts/roblox_progress.py; a screenshot full size via app_venture_media (VentureMediaView).
enum RobloxProgress {
    static let areas = ["CLARITY", "WORLD", "UI", "BOTS", "PLAY", "PHONE", "CONSOLE", "POLISH"]
    static let bar = 8   // a game is done when every score is 8+ and no bug above a nit (playtest_loop.md)

    static func scores(_ g: [String: Any]) -> [(String, Int?)] {
        let s = g["scores"] as? [String: Any] ?? [:]
        return areas.filter { s.keys.contains($0) }.map { ($0, Hunt.int(s[$0])) }
    }
    static func tested(_ g: [String: Any]) -> [(String, Int)] {
        var out: [(String, Int)] = []
        for s in scores(g) { if let v = s.1 { out.append((s.0, v)) } }
        return out
    }
    static func lowest(_ g: [String: Any]) -> (String, Int)? { tested(g).min { $0.1 < $1.1 } }
    static func color(_ v: Int?) -> Color {
        guard let v else { return .secondary }
        return v >= bar ? .green : v >= 6 ? .orange : .red
    }
    static func stateLabel(_ s: String?) -> String {
        switch s ?? "" {
        case "FIXING": return "Fixing"
        case "DONE": return "Done"
        case "TESTING", "PLAYTEST", "PLAYTESTING": return "Playtesting"
        case "": return "Not tested"
        default: return Hunt.cap((s ?? "").lowercased())
        }
    }
    static func stateColor(_ s: String?) -> Color {
        switch s ?? "" {
        case "DONE": return .green
        case "FIXING": return .orange
        default: return .blue
        }
    }
    static func thumb(_ m: [String: Any]?) -> UIImage? {
        guard let s = m?["thumb"] as? String, let d = Data(base64Encoded: s, options: .ignoreUnknownCharacters) else { return nil }
        return UIImage(data: d)
    }
}

struct RobloxScoreChip: View {
    let label: String
    let v: Int?
    var body: some View {
        Text(v.map { "\(label) \($0)" } ?? "\(label) –").font(.caption2.bold().monospacedDigit())
            .padding(.horizontal, 6).padding(.vertical, 1)
            .background(RobloxProgress.color(v).opacity(0.15), in: Capsule())
            .foregroundStyle(RobloxProgress.color(v))
    }
}

struct RobloxGamesView: View {
    @EnvironmentObject var store: Store
    @State private var games: [[String: Any]] = []
    @State private var loaded = false
    @State private var error: String?

    var body: some View {
        List {
            Section { summaryCard }.listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
            if let error { Text(error).font(.footnote).foregroundStyle(.red) }
            Section {
                if loaded && games.isEmpty { Text("No games yet: the progress job fills this every 30 minutes.").foregroundStyle(.secondary) }
                ForEach(Array(games.enumerated()), id: \.offset) { _, g in
                    NavigationLink { RobloxGameView(lineId: Hunt.int(g["line_id"]) ?? 0, name: g["name"] as? String ?? "") } label: {
                        row(g)
                    }
                }
            } footer: {
                Text("From the playtest loop (a game is done when every score is \(RobloxProgress.bar)+), each game's commits and its newest captures. Updated every 30 minutes.")
            }
        }
        .navigationTitle("Roblox games")
        .task { await load() }
        .refreshable { await load() }
        .trackScreen("Roblox games")
    }

    private func row(_ g: [String: Any]) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Group {
                if let img = RobloxProgress.thumb((g["shots"] as? [[String: Any]])?.first) {
                    Image(uiImage: img).resizable().scaledToFill()
                } else {
                    Color.secondary.opacity(0.15).overlay(Image(systemName: "gamecontroller").foregroundStyle(.secondary))
                }
            }
            .frame(width: 96, height: 60).clipShape(RoundedRectangle(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 3) {
                Text(g["name"] as? String ?? "").font(.headline)
                HStack(spacing: 6) {
                    let st = g["state"] as? String
                    Text(RobloxProgress.stateLabel(st)).font(.caption2.bold())
                        .padding(.horizontal, 6).padding(.vertical, 1)
                        .background(RobloxProgress.stateColor(st).opacity(0.15), in: Capsule())
                        .foregroundStyle(RobloxProgress.stateColor(st))
                    if let r = Hunt.int(g["round"]) { Text("round \(r)").font(.caption).foregroundStyle(.secondary) }
                    if let lo = RobloxProgress.lowest(g) { RobloxScoreChip(label: "low " + lo.0.lowercased(), v: lo.1) }
                }
                let n = Hunt.int(g["commits_7d"]) ?? 0
                Text([n > 0 ? "\(n) commits this week" : "no commits this week",
                      Hunt.ago(g["last_commit_at"]).map { "last " + $0 }].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }

    private var summaryCard: some View {
        let done = games.filter { ($0["state"] as? String) == "DONE" }.count
        var notes: [String] = []
        let lows = games.compactMap { g in RobloxProgress.lowest(g).map { (g["name"] as? String ?? "", $0.0, $0.1) } }
            .sorted { $0.2 < $1.2 }
        if let w = lows.first { notes.append("Furthest from done: \(w.0), \(w.1.lowercased()) at \(w.2).") }
        let close = lows.filter { $0.2 >= RobloxProgress.bar - 1 }.map { $0.0 }
        if !close.isEmpty { notes.append("Closest: " + close.joined(separator: ", ") + " (every score \(RobloxProgress.bar - 1)+).") }
        let week = games.reduce(0) { $0 + (Hunt.int($1["commits_7d"]) ?? 0) }
        if week > 0 { notes.append("\(week) commits across the games this week.") }
        let headline: String? = games.isEmpty ? nil : "\(done) of \(games.count) games done · \(games.count - done) in the playtest-fix loop"
        return AISummaryCard(headline: headline, notes: notes,
                             status: loaded || error != nil ? .ready : .working("Loading the games"))
    }

    private func load() async {
        do {
            let d = try await Ven.call("app_roblox_games", [:], store.creds) as? [String: Any] ?? [:]
            games = d["games"] as? [[String: Any]] ?? []
            error = nil
        } catch { self.error = APIError.describe(error) }
        loaded = true
    }
}

/// One game: what it looks like now, the last playtest's verdict and scores, the work since, players.
struct RobloxGameView: View {
    @EnvironmentObject var store: Store
    let lineId: Int
    let name: String
    @State private var g: [String: Any] = [:]
    @State private var error: String?

    private var shots: [[String: Any]] { g["shots"] as? [[String: Any]] ?? [] }
    private var commits: [[String: Any]] { g["commits"] as? [[String: Any]] ?? [] }

    var body: some View {
        List {
            Section { summaryCard }.listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
            if let error { Text(error).font(.footnote).foregroundStyle(.red) }
            Section {
                if shots.isEmpty { Text("No captures yet").foregroundStyle(.secondary) }
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 10) {
                    ForEach(Array(shots.enumerated()), id: \.offset) { _, m in tile(m) }
                }
                .padding(.vertical, 4)
            } header: { Text("Latest screenshots") } footer: {
                if let at = Hunt.ago(shots.first?["created_at"]) { Text("Newest captured " + at + " (Studio playtests and fix sessions)") }
            }
            Section("Playtest") {
                HStack {
                    let st = g["state"] as? String
                    Text(RobloxProgress.stateLabel(st)).font(.subheadline.bold()).foregroundStyle(RobloxProgress.stateColor(st))
                    if let r = Hunt.int(g["round"]) { Text("round \(r)").foregroundStyle(.secondary) }
                    Spacer()
                    if let at = Hunt.ago(g["report_at"]) { Text(at).font(.caption).foregroundStyle(.secondary) }
                }
                let sc = RobloxProgress.scores(g)
                if !sc.isEmpty {
                    ForEach(sc.indices, id: \.self) { i in
                        let k = sc[i].0, v = sc[i].1
                        HStack {
                            Text(Hunt.cap(k.lowercased())).font(.callout)
                            Spacer()
                            ProgressView(value: Double(v ?? 0), total: 10).tint(RobloxProgress.color(v)).frame(width: 110)
                            Text(v.map { String($0) } ?? "not tested").font(.callout.monospacedDigit())
                                .foregroundStyle(RobloxProgress.color(v)).frame(width: 74, alignment: .trailing)
                        }
                    }
                }
                if let n = g["state_note"] as? String, !n.isEmpty {
                    Text(n).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                }
                if let v = g["verdict"] as? String {
                    DisclosureGroup("Verdict") { Text(v).font(.callout).textSelection(.enabled) }
                }
            }
            Section {
                if commits.isEmpty { Text("No commits found").foregroundStyle(.secondary) }
                ForEach(Array(commits.enumerated()), id: \.offset) { _, c in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(c["subject"] as? String ?? "").font(.callout).lineLimit(3)
                        Text([c["sha"] as? String, Hunt.ago(c["at"])].compactMap { $0 }.joined(separator: " · "))
                            .font(.caption2.monospaced()).foregroundStyle(.secondary)
                    }
                }
            } header: { Text("Recent work") } footer: {
                if let n = Hunt.int(g["commits_7d"]) { Text("\(n) commits in the last 7 days") }
            }
            if let t = g["telemetry"] as? [String: Any], (Hunt.int(t["matches"]) ?? 0) > 0 {
                Section("Last 7 days in the game") {
                    LabeledContent("Matches", value: "\(Hunt.int(t["finished"]) ?? 0) finished of \(Hunt.int(t["matches"]) ?? 0)")
                    LabeledContent("Real players", value: "\(Hunt.int(t["humans"]) ?? 0)")
                    LabeledContent("Bot players", value: "\(Hunt.int(t["bots"]) ?? 0)")
                }
            }
            Section {
                NavigationLink { VentureLineView(id: lineId) } label: {
                    Label("Idea page: milestones, forums, blockers", systemImage: "doc.text")
                }
                if let b = Hunt.int(g["blockers_open"]), b > 0 {
                    Text("\(b) open blocker\(b == 1 ? "" : "s")").font(.caption).foregroundStyle(.orange)
                }
            } footer: {
                if let at = Hunt.ago(g["updated_at"]) { Text("Updated " + at) }
            }
        }
        .navigationTitle(g["name"] as? String ?? name)
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .refreshable { await load() }
        .trackScreen("Roblox game:\(lineId)")
    }

    private func tile(_ m: [String: Any]) -> some View {
        NavigationLink {
            VentureMediaView(id: Hunt.int(m["id"]) ?? 0, kind: "image", caption: m["caption"] as? String)
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                Color.secondary.opacity(0.15)
                    .aspectRatio(16 / 9, contentMode: .fit)
                    .overlay {
                        if let img = RobloxProgress.thumb(m) { Image(uiImage: img).resizable().scaledToFill() }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                Text(m["caption"] as? String ?? "").font(.caption2).lineLimit(1).foregroundStyle(.primary)
            }
        }
        .buttonStyle(.plain)
    }

    private var summaryCard: some View {
        var headline: String?
        if let v = g["verdict"] as? String {
            let first = v.components(separatedBy: ". ").first ?? v
            headline = first.count > 160 ? String(first.prefix(159)) + "…" : first
        }
        var notes: [String] = []
        let sc = RobloxProgress.tested(g)
        let below = sc.filter { $0.1 < RobloxProgress.bar }.sorted { $0.1 < $1.1 }
        if !below.isEmpty {
            notes.append("Below \(RobloxProgress.bar): " + below.map { "\($0.0.lowercased()) \($0.1)" }.joined(separator: ", ") + ".")
        } else if !sc.isEmpty {
            notes.append("Every tested score is \(RobloxProgress.bar)+.")
        }
        let untested = RobloxProgress.scores(g).filter { $0.1 == nil }.map { $0.0.lowercased() }
        if !untested.isEmpty { notes.append("Not tested yet: " + untested.joined(separator: ", ") + ".") }
        if let n = Hunt.int(g["commits_7d"]), n > 0 { notes.append("\(n) commits this week.") }
        return AISummaryCard(headline: headline, notes: notes,
                             status: g.isEmpty && error == nil ? .working("Loading") : .ready)
    }

    private func load() async {
        do {
            g = try await Ven.call("app_roblox_game", ["line_id": lineId], store.creds) as? [String: Any] ?? [:]
            error = nil
        } catch { self.error = APIError.describe(error) }
    }
}
