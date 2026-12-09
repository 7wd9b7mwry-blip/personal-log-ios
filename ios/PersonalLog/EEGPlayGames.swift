import SwiftUI
import Charts
import UIKit

/// EEG play, part 2 (EEG > More from the headband > Fun lab; analysis/eeg_play.py; part 1 is EEGPlayViews.swift):
///   Zen challenge  a 1-3 minute calm challenge on the live relaxation score (1.5 s), levelled against each player's
///                  own clean rest (30 s, up to 60 s until 8 clean readings), so a friend in a duel is scored on their
///                  own head; a reading counts only while it's clean (no artifact, contact on 3+ sensors, head still).
///                  Zen points = the level above the rest line, summed; the rank is points per minute. Solo or a duel
///                  (pass the headband), per-player bests and duels kept.
///   Scare meter    wear it during a horror film / game: the PC's receiver finds startles (a flinch with jerk, an EMG
///                  burst, a blink burst, a heart jump: two of them needed) ~10 s behind live; live count and heart
///                  rate, then the timeline, the jumpiest moment and the film / game playing at the time; duels.
/// RPCs: app_eeg_live, app_eeg_zen_save / _board, app_eeg_scare_start / _status / _end / _overview.

// MARK: - zen challenge

struct ZenTick {
    var raw: Double?
    var pct: Double?
    var clean: Bool
    var why: String?
}

enum Zen {
    static let restS = 30.0
    static let restMaxS = 60.0
    static let minRest = 8
    static let tickS = 1.5

    static func rank(_ perMin: Double) -> String {
        if perMin >= 50 { return "Zen master" }
        if perMin >= 30 { return "Monk" }
        if perMin >= 15 { return "Lotus" }
        if perMin >= 5 { return "Leaf" }
        return "Pebble"
    }

    static func tick(_ o: [String: Any]) -> ZenTick {
        guard o["streaming"] as? Bool == true else { return ZenTick(raw: nil, pct: nil, clean: false, why: "No signal from the headband") }
        let sc = o["scores"] as? [String: Any] ?? [:]
        let raw = EEGView.num((sc["raw"] as? [String: Any])?["relaxation"])
        let pct = EEGView.num((sc["pct"] as? [String: Any])?["relaxation"])
        let contact = o["contact"] as? [String: Any] ?? [:]
        let off = contact.values.filter { ($0 as? String) == "none" }.count
        let gyro = EEGView.num((o["sensors"] as? [String: Any])?["gyro_rms"])
        var why: String?
        if (o["artifact"] as? Bool) == true { why = "Too much movement" }
        if off >= 2 { why = "Sensors lost contact" }
        if let g = gyro, g > 8 { why = "Head moving" }
        if raw == nil && why == nil { why = "No reading" }
        return ZenTick(raw: raw, pct: pct, clean: why == nil, why: why)
    }

    static func live(_ creds: Credentials) async -> ZenTick {
        guard let d = try? await API(creds: creds).rpc("app_eeg_live") else {
            return ZenTick(raw: nil, pct: nil, clean: false, why: "No connection")
        }
        return tick(FunClock.json(d))
    }
}

struct ZenChallengeView: View {
    @EnvironmentObject var store: Store
    @State private var mode = "solo"
    @State private var players: [String] = ["Me", "Player 2"]
    @State private var length = "120"
    @State private var playing = false
    @State private var board: [String: Any] = [:]

    var body: some View {
        ZStack {
            Theme.page.ignoresSafeArea()
            ScrollView {
                LazyVStack(spacing: 14) {
                    playCard
                    ZenBoardCard(board: board)
                }
                .reportPage(pdf: nil)
            }
            .refreshable { await load() }
        }
        .navigationTitle("Zen challenge")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .fullScreenCover(isPresented: $playing, onDismiss: { Task { await load() } }) {
            ZenPlayView(players: lineup, length: Double(length) ?? 120, duelId: mode == "duel" ? UUID().uuidString : nil) {
                playing = false
            }
        }
    }

    private var lineup: [String] {
        let named = players.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if mode == "solo" { return [named.first ?? "Me"] }
        return named.count >= 2 ? named : ["Me", "Player 2"]
    }

    private var playCard: some View {
        Card(title: "Play", intro: "30 s of quiet rest sets your own line; then relax deeper than it: soft eyes, slow breath, loose jaw. Only clean, still readings count.") {
            PickerRow(label: "Mode", selection: $mode, options: [("solo", "Solo"), ("duel", "Duel (pass the headband)")])
            PickerRow(label: "Length", selection: $length, options: [("60", "1 min"), ("120", "2 min"), ("180", "3 min")])
            if mode == "duel" { duelPlayers } else {
                TextField("Player", text: $players[0]).textFieldStyle(.roundedBorder).padding(.top, 6)
            }
            BigButton(title: "Start") { playing = true }.padding(.top, 10)
        }
    }

    private var duelPlayers: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(players.indices, id: \.self) { i in
                TextField("Player \(i + 1)", text: $players[i]).textFieldStyle(.roundedBorder)
            }
            HStack {
                if players.count < 6 {
                    Button("Add player") { players.append("Player \(players.count + 1)") }
                }
                Spacer()
                if players.count > 2 {
                    Button("Remove") { players.removeLast() }.foregroundStyle(.red)
                }
            }
            .font(.system(size: 13, weight: .semibold))
        }
        .padding(.top, 6)
    }

    private func load() async {
        board = await Play.call(store.creds, "app_eeg_zen_board")
    }
}

struct ZenBoardCard: View {
    let board: [String: Any]

    var body: some View {
        Card(title: "Scoreboard", intro: "Zen points: how far above your own rest line you held, summed over the clean readings.") {
            if let h = board["high"] as? [String: Any] {
                Text(ZenBoardCard.highLine(h))
                    .font(.system(size: 15, weight: .bold)).foregroundStyle(Theme.text)
            } else {
                Muted(text: "No games yet.")
            }
            ForEach(Array(players.enumerated()), id: \.offset) { _, p in
                Muted(text: ZenBoardCard.playerLine(p))
            }
            if !duels.isEmpty {
                Text("Duels").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.sub).padding(.top, 10)
                ForEach(Array(duels.prefix(5).enumerated()), id: \.offset) { _, d in
                    Muted(text: ZenBoardCard.duelLine(d))
                }
            }
        }
    }

    private var players: [[String: Any]] { board["players"] as? [[String: Any]] ?? [] }
    private var duels: [[String: Any]] { board["duels"] as? [[String: Any]] ?? [] }

    static func highLine(_ h: [String: Any]) -> String {
        let name: String = h["player"] as? String ?? ""
        return "High score: " + EEGView.fmt(h["score"], "%.0f") + " · " + name
    }

    static func playerLine(_ p: [String: Any]) -> String {
        let name: String = p["player"] as? String ?? "?"
        var s = name + ": best " + EEGView.fmt(p["best"], "%.0f") + " · \(EEGView.int(p["games"])) games"
        if EEGView.int(p["games"]) >= 10 {
            s += " · first 5 " + EEGView.fmt(p["first5"], "%.0f") + " → last 5 " + EEGView.fmt(p["last5"], "%.0f")
        }
        return s
    }

    static func duelLine(_ d: [String: Any]) -> String {
        let ps: [String] = (d["players"] as? [[String: Any]] ?? []).map { p -> String in
            let name: String = p["player"] as? String ?? "?"
            return name + " " + EEGView.fmt(p["score"], "%.0f")
        }
        let winner: String = d["winner"] as? String ?? "?"
        return EEGView.when(d["at"] as? String) + ": " + ps.joined(separator: " · ") + " (winner " + winner + ")"
    }
}

struct ZenResult {
    let player: String
    let score: Double
    let rank: String
    let cleanShare: Double
    let bestStreak: Double
    let scale: String
    var note: String?
}

struct ZenPlayView: View {
    let players: [String]
    let length: Double
    let duelId: String?
    let close: () -> Void
    @EnvironmentObject var store: Store
    @State private var phase = "handoff"     // handoff | rest | play | result | final
    @State private var pi = 0
    @State private var level = 50.0
    @State private var points = 0.0
    @State private var streak = 0.0
    @State private var clock = 0.0
    @State private var why: String?
    @State private var results: [ZenResult] = []

    private var player: String { players[safe: pi] ?? "Me" }

    var body: some View {
        ZStack {
            Color(red: 0.03, green: 0.05, blue: 0.1).ignoresSafeArea()
            VStack(spacing: 18) {
                header
                if phase == "rest" || phase == "play" { ZenOrb(level: level).frame(height: 280) }
                footer
            }
            .padding(22)
        }
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
    }

    @ViewBuilder
    private var header: some View {
        switch phase {
        case "handoff":
            Text(players.count > 1 ? "Headband on \(player)" : "Ready, \(player)?").font(.system(size: 26, weight: .bold)).foregroundStyle(.white)
            Text("Sit comfortably, phone in your lap or on the table. Breathe slowly; keep your head and jaw still.")
                .font(.system(size: 15)).foregroundStyle(.white.opacity(0.7)).multilineTextAlignment(.center)
        case "rest":
            Text("Resting · \(Int(max(0, Zen.restS - clock))) s").font(.system(size: 22, weight: .semibold)).foregroundStyle(.white)
            Text("Just sit. This sets your line.").font(.system(size: 14)).foregroundStyle(.white.opacity(0.6))
        case "play":
            Text(String(format: "%.0f", points)).font(.system(size: 48, weight: .heavy, design: .rounded)).foregroundStyle(.white)
            Text(Zen.rank(points / max(clock, 1) * 60) + " · \(Int(max(0, length - clock))) s left").font(.system(size: 15)).foregroundStyle(.white.opacity(0.7))
        case "result":
            if let r = results.last { ZenResultBlock(r: r) }
        default:
            ZenFinalBlock(results: results)
        }
    }

    @ViewBuilder
    private var footer: some View {
        switch phase {
        case "handoff":
            ZenButton(title: "Ready") { Task { await runPlayer() } }
            Button("Quit") { close() }.foregroundStyle(.white.opacity(0.6))
        case "rest", "play":
            Text(why ?? (streak >= 3 ? String(format: "Calm streak %.0f s", streak) : " "))
                .font(.system(size: 15, weight: .semibold)).foregroundStyle(why == nil ? Color.cyan : Color.orange)
        case "result":
            if pi + 1 < players.count {
                ZenButton(title: "Next: \(players[pi + 1])") { pi += 1; phase = "handoff" }
            } else {
                ZenButton(title: players.count > 1 ? "Results" : "Done") {
                    if players.count > 1 { phase = "final" } else { close() }
                }
            }
        default:
            ZenButton(title: "Done") { close() }
        }
    }

    private func runPlayer() async {
        let creds = store.creds
        level = 50
        points = 0
        streak = 0
        why = nil
        phase = "rest"
        var rest: [Double] = []
        let t0 = Date()
        clock = 0
        while (clock < Zen.restS || (rest.count < Zen.minRest && clock < Zen.restMaxS)) && !Task.isCancelled {
            let k = await Zen.live(creds)
            if k.clean, let r = k.raw { rest.append(r) }
            why = k.clean ? nil : k.why
            try? await Task.sleep(for: .seconds(Zen.tickS))
            clock = Date().timeIntervalSince(t0)
        }
        var mean: Double? = rest.isEmpty ? nil : rest.reduce(0, +) / Double(rest.count)
        var sd = 0.1
        var scale = "default"
        if rest.count >= Zen.minRest, let m = mean {
            let ss = rest.map { ($0 - m) * ($0 - m) }.reduce(0, +)
            sd = max((ss / Double(rest.count - 1)).squareRoot(), 0.03)
            scale = "own_rest"
        }
        phase = "play"
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        let t1 = Date()
        clock = 0
        var series: [[Double]] = []
        var pcts: [Double] = []
        var clean = 0
        var total = 0
        var best = 0.0
        var peak = 0.0
        var levels: [Double] = []
        while clock < length && !Task.isCancelled {
            let k = await Zen.live(creds)
            total += 1
            if k.clean, let r = k.raw {
                if mean == nil { mean = r }
                let lv = 50 + 15 * (r - (mean ?? r)) / sd
                clean += 1
                points += max(0, lv - 50) / 10
                streak = lv >= 60 ? streak + Zen.tickS : 0
                best = max(best, streak)
                peak = max(peak, lv)
                levels.append(lv)
                withAnimation(.easeInOut(duration: 1.2)) { level = min(100, max(0, lv)) }
                if let p = k.pct { pcts.append(p) }
                series.append([(clock * 10).rounded() / 10, r, (lv * 10).rounded() / 10, 1])
                why = nil
            } else {
                streak = 0
                why = k.why
                withAnimation(.easeInOut(duration: 1.2)) { level = max(0, level - 10) }
                series.append([(clock * 10).rounded() / 10, k.raw ?? -99, -1, 0])
            }
            try? await Task.sleep(for: .seconds(Zen.tickS))
            clock = Date().timeIntervalSince(t1)
        }
        let share = total > 0 ? Double(clean) / Double(total) : 0
        let perMin = points / max(length / 60, 0.5)
        var r = ZenResult(player: player, score: points, rank: Zen.rank(perMin), cleanShare: share, bestStreak: best, scale: scale)
        if scale != "own_rest" { r.note = "Best guess: too few clean rest readings to set your own line." }
        var game: [String: Any] = ["player": player, "mode": duelId == nil ? "solo" : "duel", "duration_s": length,
                                   "scale": scale, "rest": rest, "series": series, "score": points, "rank": r.rank,
                                   "clean_share": share, "best_streak_s": best, "peak": peak]
        if let d = duelId { game["duel_id"] = d }
        if !levels.isEmpty { game["mean_level"] = levels.reduce(0, +) / Double(levels.count) }
        if player == "Me", !pcts.isEmpty { game["owner_pct"] = pcts.reduce(0, +) / Double(pcts.count) }
        let saved = await Play.call(creds, "app_eeg_zen_save", ["p_game": game])
        var cheer: String?
        if saved["is_high"] as? Bool == true { cheer = "New high score!" } else if saved["is_personal_best"] as? Bool == true { cheer = "New personal best!" }
        if let c = cheer { r.note = r.note.map { c + " " + $0 } ?? c }
        results.append(r)
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        phase = "result"
    }
}

struct ZenButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title).font(.system(size: 17, weight: .bold))
                .frame(maxWidth: .infinity).padding(.vertical, 14)
                .background(Color.cyan.opacity(0.85), in: RoundedRectangle(cornerRadius: 12))
                .foregroundStyle(.black)
        }
        .buttonStyle(.plain)
    }
}

/// The calm orb: grows, warms and glows with the level (0-100; 50 = the rest line).
struct ZenOrb: View {
    let level: Double

    private var k: Double { min(max(level, 0), 100) / 100 }
    private var core: Color { Color(hue: 0.55 - 0.42 * k, saturation: 0.7, brightness: 0.95) }
    private var glow: Color { Color(hue: 0.55 - 0.42 * k, saturation: 0.8, brightness: 1.0).opacity(0.25 + 0.5 * k) }

    var body: some View {
        ZStack {
            Circle().stroke(Color.white.opacity(0.12), lineWidth: 1).frame(width: 200, height: 200)
            Circle().fill(RadialGradient(colors: [glow, .clear], center: .center, startRadius: 10, endRadius: 80 + 90 * k))
                .frame(width: 280, height: 280)
            Circle().fill(RadialGradient(colors: [.white, core], center: .topLeading, startRadius: 2, endRadius: 70))
                .frame(width: 70 + 90 * k, height: 70 + 90 * k)
                .shadow(color: glow, radius: 10 + 30 * k)
            Text(String(format: "%.0f", level)).font(.system(size: 20, weight: .bold, design: .rounded)).foregroundStyle(.black.opacity(0.6))
        }
    }
}

struct ZenResultBlock: View {
    let r: ZenResult

    var body: some View {
        VStack(spacing: 8) {
            Text(r.player).font(.system(size: 18, weight: .semibold)).foregroundStyle(.white.opacity(0.7))
            Text(String(format: "%.0f", r.score)).font(.system(size: 60, weight: .heavy, design: .rounded)).foregroundStyle(.white)
            Text(r.rank).font(.system(size: 24, weight: .bold)).foregroundStyle(.cyan)
            Text(String(format: "Clean %.0f%% of the time · longest calm streak %.0f s", r.cleanShare * 100, r.bestStreak))
                .font(.system(size: 14)).foregroundStyle(.white.opacity(0.7))
            if let n = r.note { Text(n).font(.system(size: 15, weight: .semibold)).foregroundStyle(.yellow) }
        }
        .multilineTextAlignment(.center)
    }
}

struct ZenFinalBlock: View {
    let results: [ZenResult]

    private var ranked: [ZenResult] { results.sorted { $0.score > $1.score } }

    var body: some View {
        VStack(spacing: 10) {
            Text("Calmest: \(ranked.first?.player ?? "-")").font(.system(size: 26, weight: .bold)).foregroundStyle(.white)
            ForEach(Array(ranked.enumerated()), id: \.offset) { i, r in
                HStack {
                    Text("\(i + 1). \(r.player)").font(.system(size: 17, weight: .semibold)).foregroundStyle(.white)
                    Spacer()
                    Text(String(format: "%.0f · %@", r.score, r.rank)).font(.system(size: 16)).foregroundStyle(.cyan)
                }
            }
            Muted(text: "Each player is levelled against their own rest, so heads compare fairly.")
        }
    }
}

// MARK: - scare meter

struct ScareMeterView: View {
    @EnvironmentObject var store: Store
    @AppStorage("scare_duel_id") private var duelId = ""
    @State private var player = "Me"
    @State private var label = ""
    @State private var duel = "solo"
    @State private var playing = false
    @State private var data: [String: Any] = [:]
    @State private var runDuel: String?

    var body: some View {
        ZStack {
            Theme.page.ignoresSafeArea()
            ScrollView {
                LazyVStack(spacing: 14) {
                    playCard
                    ScarePlayersCard(players: data["players"] as? [[String: Any]] ?? [], duels: data["duels"] as? [[String: Any]] ?? [])
                    sessionsCard
                }
                .reportPage(pdf: nil)
            }
            .refreshable { await load() }
        }
        .navigationTitle("Scare meter")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .fullScreenCover(isPresented: $playing, onDismiss: { Task { await load() } }) {
            OpticsGate(what: "scare meter", cancel: { playing = false }) {
                ScarePlayView(player: player, label: label, duel: runDuel) { playing = false }
            }
        }
    }

    private var playCard: some View {
        Card(title: "Start", intro: "Wear the headband through a horror film or game. A startle needs two signs at once: a flinch, a muscle burst, a blink burst, a heart jump. The count runs ~10 s behind live.") {
            TextField("Who's wearing it", text: $player).textFieldStyle(.roundedBorder)
            TextField("What are you watching / playing", text: $label).textFieldStyle(.roundedBorder).padding(.top, 6)
            PickerRow(label: "Duel", selection: $duel, options: duelOptions)
            BigButton(title: "Start the scare meter", color: Color(red: 0.6, green: 0.05, blue: 0.1)) {
                if duel == "new" { duelId = UUID().uuidString }
                runDuel = duel == "solo" ? nil : duelId
                playing = true
            }
            .padding(.top, 8)
            if data["streaming"] as? Bool == false {
                Muted(text: "The headband isn't streaming right now.").padding(.top, 4)
            }
        }
    }

    private var duelOptions: [(String, String)] {
        var o: [(String, String)] = [("solo", "No duel"), ("new", "Start a new duel")]
        if !duelId.isEmpty { o.append(("same", "Same duel as last time")) }
        return o
    }

    private var sessionsCard: some View {
        let ss = data["sessions"] as? [[String: Any]] ?? []
        return Card(title: "Sessions") {
            if ss.isEmpty { Muted(text: "No sessions yet.") }
            ForEach(Array(ss.enumerated()), id: \.offset) { _, s in
                NavigationLink {
                    ScareSessionView(id: EEGView.int(s["id"]))
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(ScareStats.title(s))
                            .font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.accent)
                        Muted(text: EEGView.when(s["at"] as? String) + " · " + ScareStats.line(s["stats"] as? [String: Any] ?? [:]))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 4)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func load() async {
        data = await Play.call(store.creds, "app_eeg_scare_overview")
    }
}

enum ScareStats {
    static func title(_ s: [String: Any]) -> String {
        let label: String = s["label"] as? String ?? "Session"
        let who: String = s["player"] as? String ?? ""
        return label + " · " + who
    }

    static func line(_ s: [String: Any]) -> String {
        var t = "\(EEGView.int(s["startles"])) startles in " + EEGView.fmt(s["minutes"], "%.0f") + " min"
        if let r = EEGView.num(s["per_10min"]) { t += String(format: " (%.1f / 10 min)", r) }
        if let m = EEGView.num(s["max_score"]) { t += String(format: " · biggest %.0f", m) }
        return t
    }

    static func mmss(_ s: Double?) -> String {
        guard let s else { return "-" }
        let k = Int(s.rounded())
        return String(format: "%d:%02d", k / 60, k % 60)
    }
}

struct ScarePlayersCard: View {
    let players: [[String: Any]]
    let duels: [[String: Any]]

    var body: some View {
        Card(title: "Jumpiest players", intro: "Startles per 10 minutes over every session; the biggest single jump (0-100).") {
            if players.isEmpty { Muted(text: "No sessions yet.") }
            ForEach(Array(players.enumerated()), id: \.offset) { i, p in
                Muted(text: ScarePlayersCard.playerLine(i, p))
            }
            if !duels.isEmpty {
                Text("Duels").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.sub).padding(.top, 10)
                ForEach(Array(duels.prefix(5).enumerated()), id: \.offset) { _, d in
                    Muted(text: ScarePlayersCard.duelLine(d))
                }
            }
        }
    }

    static func playerLine(_ i: Int, _ p: [String: Any]) -> String {
        let name: String = p["player"] as? String ?? "?"
        var s = "\(i + 1). " + name
        s += " · " + EEGView.fmt(p["per_10min"], "%.1f") + " / 10 min"
        s += " · biggest " + EEGView.fmt(p["max_score"], "%.0f")
        s += " · \(EEGView.int(p["minutes"])) min"
        return s
    }

    static func duelLine(_ d: [String: Any]) -> String {
        let ps = (d["players"] as? [[String: Any]] ?? []).map { p -> String in
            let st = p["stats"] as? [String: Any] ?? [:]
            let name: String = p["player"] as? String ?? "?"
            return name + " " + EEGView.fmt(st["per_10min"], "%.1f") + "/10 min"
        }
        let label: String = d["label"] as? String ?? "Duel"
        return label + ": " + ps.joined(separator: " vs ")
    }
}

struct ScarePlayView: View {
    let player: String
    let label: String
    let duel: String?
    let close: () -> Void
    @EnvironmentObject var store: Store
    @State private var phase = "starting"     // starting | live | ending | summary | error
    @State private var sid = 0
    @State private var status: [String: Any] = [:]
    @State private var seen = 0
    @State private var flash = false
    @State private var note: String?

    private var events: [[String: Any]] { status["events"] as? [[String: Any]] ?? [] }

    var body: some View {
        ZStack {
            (phase == "summary" ? Theme.page : Color.black).ignoresSafeArea()
            if flash { Color.red.opacity(0.45).ignoresSafeArea() }
            if phase == "summary" {
                ScrollView {
                    VStack(spacing: 14) {
                        ScareSummary(status: status)
                        BigButton(title: "Done") { close() }
                    }
                    .padding(16)
                }
            } else {
                liveView
            }
        }
        .task { await run() }
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
    }

    private var liveView: some View {
        VStack(spacing: 16) {
            Text(label.isEmpty ? "Scare meter" : label).font(.system(size: 17, weight: .semibold)).foregroundStyle(.white.opacity(0.7))
            Image(systemName: "bolt.heart.fill").font(.system(size: 40)).foregroundStyle(.red)
            Text("\(events.count)").font(.system(size: 96, weight: .heavy, design: .rounded)).foregroundStyle(.white)
            Text(events.count == 1 ? "startle" : "startles").font(.system(size: 18)).foregroundStyle(.white.opacity(0.7))
            Text(liveLine).font(.system(size: 15)).foregroundStyle(.white.opacity(0.75))
            if let last = events.last {
                Text("Last jump: " + EEGView.fmt(last["score"], "%.0f") + " at " + ScareStats.mmss(EEGView.num(last["into_s"])))
                    .font(.system(size: 15, weight: .semibold)).foregroundStyle(.orange)
            }
            if let note { Text(note).font(.system(size: 13)).foregroundStyle(.white.opacity(0.6)).multilineTextAlignment(.center) }
            Spacer().frame(height: 10)
            if phase == "live" {
                Button { Task { await end() } } label: {
                    Text("End").font(.system(size: 17, weight: .bold)).frame(maxWidth: .infinity).padding(.vertical, 14)
                        .background(Color.white.opacity(0.15), in: RoundedRectangle(cornerRadius: 12)).foregroundStyle(.white)
                }
                .buttonStyle(.plain)
            } else if phase == "error" {
                Button("Close") { close() }.foregroundStyle(.white)
            } else {
                ProgressView().tint(.white)
            }
        }
        .padding(24)
    }

    private var liveLine: String {
        let live = status["live"] as? [String: Any] ?? [:]
        var s = "Heart " + EEGView.fmt(live["hr"], "%.0f") + " bpm"
        if let lag = EEGView.num(status["lag_s"]) { s += String(format: " · scanned to %.0f s ago", lag) }
        return s
    }

    private func run() async {
        let st = await Play.call(store.creds, "app_eeg_scare_start", ["p_player": player, "p_label": label, "p_duel": duel ?? ""])
        if let e = st["error"] as? String { note = e; phase = "error"; return }
        sid = EEGView.int(st["id"])
        status = st
        phase = "live"
        while phase == "live" && !Task.isCancelled {
            try? await Task.sleep(for: .seconds(3))
            if phase != "live" { break }
            await refresh()
        }
    }

    private func refresh() async {
        let st = await Play.call(store.creds, "app_eeg_scare_status", ["p_id": sid])
        guard st["error"] == nil else { return }
        status = st
        note = (st["streaming"] as? Bool) == false ? "The headband stopped streaming." : nil
        if events.count > seen {
            seen = events.count
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
            withAnimation(.easeOut(duration: 0.15)) { flash = true }
            try? await Task.sleep(for: .milliseconds(450))
            withAnimation(.easeIn(duration: 0.4)) { flash = false }
        }
    }

    private func end() async {
        phase = "ending"
        note = "Scanning the last seconds…"
        _ = await Play.call(store.creds, "app_eeg_scare_end", ["p_id": sid])
        var tries = 0
        while tries < 15 && !Task.isCancelled {
            try? await Task.sleep(for: .seconds(2))
            await refresh()
            if (status["status"] as? String) == "ended" { break }
            tries += 1
        }
        note = nil
        phase = "summary"
    }
}

struct ScareSessionView: View {
    let id: Int
    @EnvironmentObject var store: Store
    @State private var status: [String: Any] = [:]

    var body: some View {
        ZStack {
            Theme.page.ignoresSafeArea()
            ScrollView {
                LazyVStack(spacing: 14) { ScareSummary(status: status) }.reportPage(pdf: nil)
            }
            .refreshable { await load() }
        }
        .navigationTitle(status["label"] as? String ?? "Scare session")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
    }

    private func load() async {
        status = await Play.call(store.creds, "app_eeg_scare_status", ["p_id": id])
    }
}

struct ScareSummary: View {
    let status: [String: Any]

    private var stats: [String: Any] { status["stats"] as? [String: Any] ?? [:] }
    private var media: [[String: Any]] { status["media"] as? [[String: Any]] ?? [] }

    var body: some View {
        VStack(spacing: 14) {
            Card(title: header) {
                Text(jumpiest).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text)
                if !media.isEmpty {
                    Muted(text: "Playing: " + media.compactMap { $0["name"] as? String }.joined(separator: ", ")).padding(.top, 4)
                } else if (status["status"] as? String) == "ended" {
                    Muted(text: "The film / game playing attaches here after the nightly EEG exposure run.").padding(.top, 4)
                }
            }
            Card(title: "Timeline", intro: "Each startle's jump score (bars) and heart rate per 10 s.") {
                ScareTimeline(status: status)
            }
        }
    }

    private var header: String {
        let who: String = status["player"] as? String ?? ""
        return who + ": " + ScareStats.line(stats)
    }

    private var jumpiest: String {
        guard let j = stats["jumpiest"] as? [String: Any] else { return "No startles: nerves of steel." }
        var s = "Jumpiest moment: " + ScareStats.mmss(EEGView.num(j["into_s"])) + " in, jump " + EEGView.fmt(j["score"], "%.0f")
        if let h = EEGView.num(j["hr_jump"]) { s += String(format: ", heart %+.0f bpm", h) }
        return s
    }
}

struct ScarePoint: Identifiable {
    let id: Int
    let m: Double
    let v: Double
}

struct ScareTimeline: View {
    let status: [String: Any]
    @State private var sel: Double?   // a finger on either chart (minutes in)

    private static func minutes(_ m: Double) -> String {
        let s = Int((m * 60).rounded())
        return String(format: "%d:%02d in", s / 60, s % 60)
    }

    private var start: Double { ModelSkillView.date(status["started_at"] as? String)?.timeIntervalSince1970 ?? 0 }

    private var hr: [ScarePoint] {
        let tl = status["timeline"] as? [[Any]] ?? []
        var out: [ScarePoint] = []
        for (i, row) in tl.enumerated() {
            guard row.count > 1, let t = EEGView.num(row[0]), let h = EEGView.num(row[1]) else { continue }
            out.append(ScarePoint(id: i, m: (t - start) / 60, v: h))
        }
        return out
    }

    private var jumps: [ScarePoint] {
        let ev = status["events"] as? [[String: Any]] ?? []
        return ev.enumerated().map { i, e in ScarePoint(id: i, m: (EEGView.num(e["into_s"]) ?? 0) / 60, v: EEGView.num(e["score"]) ?? 0) }
    }

    var body: some View {
        let jumpPts = jumps
        let hrPts = hr
        let jumpHit = Scrub.nearestX(jumpPts, at: sel, by: { $0.m })
        let hrHit = Scrub.nearestX(hrPts, at: sel, by: { $0.m })
        VStack(alignment: .leading, spacing: 8) {
            if jumpPts.isEmpty && hrPts.isEmpty { Muted(text: "Nothing scanned yet.") }
            if !jumpPts.isEmpty {
                Chart {
                    ForEach(jumpPts) { p in
                        BarMark(x: .value("Minute", p.m), y: .value("Jump", p.v), width: .fixed(4)).foregroundStyle(Color.red)
                    }
                    if let h = jumpHit {
                        ScrubRule(x: h.m, title: Self.minutes(h.m),
                                  lines: [ScrubLine(name: "Jump", value: String(format: "%.0f", h.v), color: Color.red)])
                    }
                }
                .chartYScale(domain: 0...100)
                .chartXAxisLabel("minutes in")
                .chartXSelection(value: $sel)
                .frame(height: 140)
            }
            if !hrPts.isEmpty {
                Chart {
                    ForEach(hrPts) { p in
                        LineMark(x: .value("Minute", p.m), y: .value("bpm", p.v)).foregroundStyle(Theme.accent)
                    }
                    if let h = hrHit {
                        ScrubRule(x: h.m, title: Self.minutes(h.m),
                                  lines: [ScrubLine(name: "Heart rate", value: String(format: "%.0f bpm", h.v), color: Theme.accent)])
                    }
                }
                .chartYScale(domain: .automatic(includesZero: false))
                .chartXSelection(value: $sel)
                .frame(height: 110)
            }
        }
        .sensoryFeedback(.selection, trigger: hrHit?.id ?? jumpHit?.id)
    }
}
