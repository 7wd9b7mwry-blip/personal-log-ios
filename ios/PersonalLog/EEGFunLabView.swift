import SwiftUI
import Charts
import UIKit
import AVFoundation
import QuartzCore

/// The EEG Fun lab (EEG screen > More from the headband > Fun lab; analysis/eeg_fun.py on the PC's receiver):
///   Mind reader    one P300 engine, three games: the card trick (lie detector: the Concealed Information Test,
///                  Rosenfeld's bootstrap, polygraph extras), Hot or cold (the coldest items drop out round by round,
///                  a Bayesian posterior per item) and Brain 20 Questions (YES / NO flashes per question, the answer's
///                  reliability fitted on my confirmed games, the next question by information gain). The phone
///                  flashes (frame-exact onsets on the database clock), the PC scores; confirmed answers build each
///                  game's running accuracy
///   Gestures       a double blink / double jaw clench runs a Home Assistant action picked here (off until one is
///                  picked), with a calibration and a test mode
///   Telekinesis    a ball rises with focus or a lantern glows with relaxation (the live scores, 1.5 s)
///   Song reactions the scores, heart rate and blood flow during each YouTube Music track heard with the band on
///   Live lie detector  EEGLieDetectorView.swift (answers out loud, a per-person model; analysis/eeg_lie.py)
///   Trailer test, Coffee vs decaf  EEGPlayViews.swift; Zen challenge, Scare meter  EEGPlayGames.swift (analysis/eeg_play.py)
/// RPCs: app_eeg_cit_submit / _status / _truth / app_eeg_cit_games, app_eeg_mind_categories / _start / _round /
/// _status, app_eeg_gestures / _set / _test, app_eeg_gesture_cal_start / _status, app_eeg_neuro_save / _games,
/// app_eeg_songs, app_eeg_live, app_eeg_clock.
struct EEGFunLabView: View {
    @EnvironmentObject var store: Store
    @State private var games: [String: Any] = [:]
    @State private var songs: [String: Any] = [:]
    @State private var error: String?

    var body: some View {
        ZStack {
            Theme.page.ignoresSafeArea()
            ScrollView {
                LazyVStack(spacing: 14) {
                    if let error { Text(error).font(.footnote).foregroundStyle(.red) }
                    EEGGuestBanner()   // guest mode on: these games are hers (EEGGuestViews.swift)
                    Card(title: "Live lie detector", intro: "Answer out loud; your heart, eyes, brain (before you speak) and voice give a truth / lie verdict per answer, from a model trained on your own lies.") {
                        FunLinkRow(title: "Calibrate, play solo or with a friend") { LieDetectorView() }
                    }
                    mindCard
                    Card(title: "Gestures", intro: "Double blink or double clench your jaw to run a Home Assistant action: a light, a scene, a script.") {
                        FunLinkRow(title: "Set up gestures") { GesturesView() }
                    }
                    Card(title: "Telekinesis", intro: "Lift a ball with focus or light a lantern by relaxing, from the live scores.") {
                        FunLinkRow(title: "Play") { TelekinesisView() }
                    }
                    Card(title: "Trailer test", intro: "Watch trailers from your movie recommendations; your brain, heart and blinks call which ones you'll want to watch before you say.") {
                        FunLinkRow(title: "Watch trailers") { TrailerTestView() }
                    }
                    Card(title: "Zen challenge", intro: "Two minutes to get calmer than your own resting line. High scores, and duels: pass the headband.") {
                        FunLinkRow(title: "Play") { ZenChallengeView() }
                    }
                    Card(title: "Scare meter", intro: "Wear it through a horror film or game: every startle counted, the jumpiest moment found, friends compared.") {
                        FunLinkRow(title: "Start") { ScareMeterView() }
                    }
                    Card(title: "Coffee vs decaf", intro: "A blinded two-week experiment: a helper hides which cups are decaf; your EEG says what caffeine really does.") {
                        FunLinkRow(title: "Open the experiment") { CoffeeExperimentView() }
                    }
                    songsCard
                }
                .reportPage(pdf: nil)
            }
            .refreshable { await load() }
        }
        .navigationTitle("Fun lab")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
    }

    private var mindCard: some View {
        let by = games["by_kind"] as? [String: Any] ?? [:]
        return Card(title: "Mind reader",
                    intro: "The brain answers what it recognises with a P300 wave 0.3–0.7 s later. The headband finds it.") {
            FunLinkRow(title: "Lie detector: the card trick") { CITSetupView(game: "cit") }
            Muted(text: MindKind.record(by["cit"] as? [String: Any]))
            FunLinkRow(title: "Hot or cold") { CITSetupView(game: "hotcold") }
            Muted(text: MindKind.record(by["hotcold"] as? [String: Any]))
            FunLinkRow(title: "Brain 20 Questions") { TwentySetupView() }
            Muted(text: MindKind.record(by["twenty"] as? [String: Any]))
            FunLinkRow(title: "Past games and accuracy") { CITHistoryView() }
        }
    }

    private var songsCard: some View {
        let eng = (songs["engage"] as? [[String: Any]] ?? []).prefix(3)
        let rel = (songs["relax"] as? [[String: Any]] ?? []).prefix(3)
        return Card(title: "Song reactions", intro: "Every YouTube Music track heard with the headband on: how it moved focus, relaxation and heart rate against the rest of that wear.") {
            if eng.isEmpty {
                Muted(text: "No track heard with the headband on yet.")
            } else {
                Text("Most engaging").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.sub)
                ForEach(Array(eng.enumerated()), id: \.offset) { _, r in Muted(text: SongReactionsView.short(r)) }
                Text("Most relaxing").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.sub).padding(.top, 6)
                ForEach(Array(rel.enumerated()), id: \.offset) { _, r in Muted(text: SongReactionsView.short(r)) }
            }
            FunLinkRow(title: "All songs and artists") { SongReactionsView() }
        }
    }

    private func load() async {
        do {
            let d = try await API(creds: store.creds).rpc("app_eeg_cit_games", json: ["p_limit": 5])
            games = (try JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
            let s = try await API(creds: store.creds).rpc("app_eeg_songs", json: ["p_limit": 3])
            songs = (try JSONSerialization.jsonObject(with: s) as? [String: Any]) ?? [:]
            error = nil
        } catch {
            self.error = APIError.describe(error)
        }
    }
}

enum MindKind {
    static func title(_ k: String?) -> String {
        switch k {
        case "hotcold": return "Hot or cold"
        case "twenty": return "20 Questions"
        default: return "Card trick"
        }
    }

    /// "My record: 4 of 7 right (57%, 25–84%) · chance 17%"
    static func record(_ a: [String: Any]?) -> String {
        guard let a, EEGView.int(a["n"]) > 0 else { return "No confirmed games yet." }
        var s = "My record: \(EEGView.int(a["correct"])) of \(EEGView.int(a["n"])) right"
        if let v = EEGView.num(a["acc"]) { s += String(format: " (%.0f%%", v * 100) }
        if let lo = EEGView.num(a["lo"]), let hi = EEGView.num(a["hi"]) {
            s += String(format: ", %.0f–%.0f%%)", lo * 100, hi * 100)
        } else {
            s += ")"
        }
        if let c = EEGView.num(a["chance"]) { s += String(format: " · chance %.0f%%", c * 100) }
        return s
    }
}

struct FunLinkRow<D: View>: View {
    let title: String
    @ViewBuilder let dest: () -> D

    var body: some View {
        NavigationLink {
            dest()
        } label: {
            HStack {
                Text(title).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.accent)
                Spacer()
                Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.muted.opacity(0.6))
            }
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// The phone's offset to the database clock: the fastest of n round trips to app_eeg_clock (as the brain check).
enum FunClock {
    static func measure(_ creds: Credentials, n: Int = 6) async -> (Double, Double)? {
        var best: (Double, Double)?
        for _ in 0..<n {
            let t0 = Date().timeIntervalSince1970
            guard let d = try? await API(creds: creds).rpc("app_eeg_clock"),
                  let srv = (try? JSONSerialization.jsonObject(with: d, options: .fragmentsAllowed)) as? NSNumber else { continue }
            let t1 = Date().timeIntervalSince1970
            let off = srv.doubleValue - (t0 + t1) / 2
            if best == nil || t1 - t0 < best!.1 { best = (off, t1 - t0) }
        }
        return best
    }

    static func streaming(_ creds: Credentials) async -> Bool {
        guard let d = try? await API(creds: creds).rpc("app_eeg_live"),
              let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { return false }
        return o["streaming"] as? Bool ?? false
    }

    static func json(_ d: Data) -> [String: Any] {
        ((try? JSONSerialization.jsonObject(with: d)) as? [String: Any]) ?? [:]
    }
}

// MARK: - setup (card trick and hot or cold)

struct CITSetupView: View {
    let game: String     // cit | hotcold
    @EnvironmentObject var store: Store
    @State private var deck = "cards"
    @State private var mode = "quick"
    @State private var count = "6"
    @State private var reps = "20"
    @State private var rounds = "8"
    @State private var custom = ""
    @State private var customTarget = "★"
    @State private var items: [String] = []
    @State private var target = ""
    @State private var playing = false
    @State private var error: String?
    @State private var checking = false

    var body: some View {
        ZStack {
            Theme.page.ignoresSafeArea()
            ScrollView {
                LazyVStack(spacing: 14) {
                    optionsCard
                    if deck == "custom" { customCard }
                    pickCard
                }
                .reportPage(pdf: nil)
            }
        }
        .navigationTitle(game == "hotcold" ? "Hot or cold" : "Card trick")
        .navigationBarTitleDisplayMode(.inline)
        .fullScreenCover(isPresented: $playing) { cover }
        .onChange(of: deck) { _, _ in items = [] }
        .onChange(of: count) { _, _ in items = [] }
    }

    @ViewBuilder
    private var cover: some View {
        OpticsGate(what: game == "hotcold" ? "hot or cold" : "card trick", cancel: { playing = false }) {
            if game == "hotcold" {
                HotColdPlayView(design: design) { playing = false }
            } else {
                CITPlayView(design: design) { playing = false }
            }
        }
    }

    private var optionsCard: some View {
        Card(title: "How it works", intro: CITSetupView.howText(game: game, mode: mode)) {
            PickerRow(label: "Items", selection: $deck, options: CITSetupView.decks)
            if game == "cit" {
                PickerRow(label: "Protocol", selection: $mode, options: [("quick", "Classic (quicker)"), ("ctp", "Complex trial (Rosenfeld)")])
            }
            if deck != "custom" {
                PickerRow(label: "How many", selection: $count, options: [("4", "4"), ("5", "5"), ("6", "6"), ("8", "8")])
            }
            if game == "cit" {
                PickerRow(label: "Rounds", selection: $reps, options: [("15", "15"), ("20", "20"), ("25", "25"), ("30", "30")])
                Muted(text: CITSetupView.lengthText(n: itemCount, reps: Int(reps) ?? 20, mode: mode)).padding(.top, 4)
            } else {
                PickerRow(label: "Max rounds", selection: $rounds, options: [("6", "6"), ("8", "8"), ("10", "10")])
                Muted(text: "About 40 s a round; it stops as soon as one item is 90% likely.").padding(.top, 4)
            }
        }
    }

    private var customCard: some View {
        Card(title: "A friend types the items", intro: "One per line, 3 to 8 (names, places, passwords...). Then the player picks one in secret.") {
            TextEditor(text: $custom)
                .frame(minHeight: 120)
                .font(.system(size: 16))
                .padding(4)
                .background(Theme.page, in: RoundedRectangle(cornerRadius: 8))
            if mode == "quick" || game == "hotcold" {
                HStack {
                    Text("Target (answer RIGHT)").font(.system(size: 14)).foregroundStyle(Theme.muted)
                    TextField("★", text: $customTarget).textFieldStyle(.roundedBorder)
                }
                .padding(.top, 6)
            }
        }
    }

    private var pickCard: some View {
        Card(title: "Pick one in secret") {
            Button {
                deal()
            } label: {
                Text(items.isEmpty ? "Deal the items" : "Deal again")
                    .font(.system(size: 15, weight: .semibold))
                    .frame(maxWidth: .infinity).padding(.vertical, 10)
                    .background(Theme.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
            }
            .buttonStyle(.plain)
            if !items.isEmpty {
                CITItemGrid(items: items).padding(.vertical, 8)
                Muted(text: "Remember ONE of these. Don't tell, don't change your mind. Then just watch them flash.")
                Text(instruction).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text).padding(.top, 6)
                Button {
                    Task { await start() }
                } label: {
                    Text(checking ? "Checking the headband…" : "I've picked: start")
                        .font(.system(size: 16, weight: .semibold))
                        .frame(maxWidth: .infinity).padding(.vertical, 12)
                        .background(Theme.accent, in: RoundedRectangle(cornerRadius: 10))
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
                .padding(.top, 10)
            }
            if let error { Text(error).font(.footnote).foregroundStyle(.red).padding(.top, 6) }
        }
    }

    private var instruction: String {
        if game == "cit" && mode == "ctp" {
            return "Tap anywhere when an item shows (\"I saw it\"); then tap LEFT for 111111 and RIGHT for any other string."
        }
        return "Target: " + target + " — tap the RIGHT half for it, the LEFT half for everything else."
    }

    private var itemCount: Int {
        if deck == "custom" { return max(customLines.count, 3) }
        return Int(count) ?? 6
    }

    private var customLines: [String] {
        let raw = custom.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        var seen: [String] = []
        for r in raw where !r.isEmpty && !seen.contains(r) { seen.append(r) }
        return Array(seen.prefix(8))
    }

    private var design: [String: Any] {
        let quick = game == "hotcold" || mode == "quick"
        return ["mode": game == "hotcold" ? "quick" : mode, "deck": deck, "items": items,
                "target": quick ? (target as Any) : (NSNull() as Any), "reps": Int(reps) ?? 20,
                "max_rounds": Int(rounds) ?? 8, "version": 1]
    }

    static let decks: [(String, String)] = [("cards", "Playing cards"), ("numbers", "Numbers 1–20"), ("animals", "Animal emoji"),
                                            ("food", "Food emoji"), ("things", "Object emoji"), ("custom", "A friend's words")]

    static func howText(game: String, mode: String) -> String {
        if game == "hotcold" {
            return "Items flash in rounds; after each round the coldest drop out and stop being candidates. Watch it zero in. Tap RIGHT for the target, LEFT for the rest; don't blink while an item shows."
        }
        if mode == "ctp" {
            return "Rosenfeld's complex trial: each item, then a digit string to sort. Slower, harder to fool. Don't blink while an item shows; blink when you answer."
        }
        return "Items flash one by one with a target you answer differently. Don't blink while an item shows; blink when you answer. Sit still, phone in both hands."
    }

    static func lengthText(n: Int, reps: Int, mode: String) -> String {
        let per = mode == "ctp" ? 3.5 : 1.75
        let trials = mode == "ctp" ? n * reps : (n + 1) * reps
        let mins = Double(trials) * per / 60 + Double(trials / max(n * 3, 1)) * 4 / 60
        return "\(trials) flashes, about \(Int(mins.rounded())) min."
    }

    static let ranks = ["A", "2", "3", "4", "5", "6", "7", "8", "9", "10", "J", "Q", "K"]
    static let suits = ["♠", "♥", "♦", "♣"]
    static let emoji: [String: [String]] = [
        "animals": ["🐶", "🐱", "🐭", "🐰", "🦊", "🐻", "🐼", "🐨", "🐯", "🦁", "🐮", "🐷", "🐸", "🐵", "🐔", "🐧"],
        "food": ["🍎", "🍌", "🍇", "🍓", "🍒", "🍑", "🍍", "🥝", "🍕", "🍔", "🌮", "🍩", "🍪", "🍣", "🥑", "🌶️"],
        "things": ["⚽", "🎸", "🚗", "✈️", "🚀", "🎈", "📷", "⌚", "💎", "🔑", "🎁", "🕯️", "📚", "🎩", "☂️", "🧸"],
    ]

    static func pool(_ deck: String) -> [String] {
        if deck == "cards" {
            var out: [String] = []
            for s in suits { for r in ranks { out.append(r + s) } }
            return out
        }
        if deck == "numbers" { return (1...20).map { String($0) } }
        return emoji[deck] ?? []
    }

    private func deal() {
        error = nil
        if deck == "custom" {
            let lines = customLines
            if lines.count < 3 {
                error = "Type at least 3 items, one per line."
                return
            }
            items = lines
            target = customTarget.isEmpty ? "★" : customTarget
            return
        }
        let n = Int(count) ?? 6
        let p = CITSetupView.pool(deck).shuffled()
        items = Array(p.prefix(n))
        target = p.count > n ? p[n] : "★"
    }

    private func start() async {
        checking = true
        defer { checking = false }
        if await FunClock.streaming(store.creds) {
            error = nil
            playing = true
        } else {
            error = "The headband isn't streaming: put it on and wait for the live signal on the EEG screen."
        }
    }
}

struct CITItemGrid: View {
    let items: [String]
    var out: Set<Int> = []
    var post: [Double] = []

    var body: some View {
        let cols = [GridItem(.adaptive(minimum: 70), spacing: 8)]
        LazyVGrid(columns: cols, spacing: 8) {
            ForEach(Array(items.enumerated()), id: \.offset) { i, it in
                cell(i, it)
            }
        }
    }

    private func cell(_ i: Int, _ it: String) -> some View {
        let gone = out.contains(i)
        let p = i < post.count ? post[i] : nil
        return VStack(spacing: 2) {
            Text(it)
                .font(.system(size: 22, weight: .bold))
                .foregroundStyle(CITItemGrid.color(it))
                .lineLimit(1).minimumScaleFactor(0.4)
                .strikethrough(gone)
            if let p { Text(String(format: "%.0f%%", p * 100)).font(.system(size: 11)).monospacedDigit().foregroundStyle(Theme.muted) }
        }
        .frame(maxWidth: .infinity, minHeight: 56)
        .background(CITItemGrid.heat(p, gone), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.line, lineWidth: 1))
        .opacity(gone ? 0.35 : 1)
    }

    static func heat(_ p: Double?, _ gone: Bool) -> Color {
        guard let p, !gone else { return Color.white }
        return Color(red: 1, green: 1 - 0.6 * p, blue: 1 - 0.8 * p)
    }

    static func color(_ s: String) -> Color {
        (s.contains("♥") || s.contains("♦")) ? Color.red : Theme.text
    }
}

// MARK: - the flashing engine

/// One scheduled screen change: at (s from the start), text, kind (item | s2 | blank | fix | rest | done), the trial.
struct CITEvent {
    let at: Double
    let text: String
    let kind: String
    let trial: Int
}

/// A schedule built up front and applied in a CADisplayLink callback; each item's onset is the target time of the
/// frame that first shows it (the frame the label change is committed to), taps at UITouch.timestamp. Both on the
/// media clock, mapped to unix time and then to the database clock with the measured offset.
final class CITEngine: NSObject {
    var events: [CITEvent] = []
    var trials: [[String: Any]] = []
    var taps: [(Double, String)] = []
    var next = 0
    var t0: Double = 0
    var link: CADisplayLink?
    weak var label: UILabel?
    var lastTarget: Double = 0
    var missed = 0
    var frames = 0
    var onFinish: (() -> Void)?
    var mediaToUnix: Double = 0
    var aborted = false

    func load(_ plan: (events: [CITEvent], trials: [[String: Any]])) {
        events = plan.events
        trials = plan.trials
    }

    /// Spread repeats: no item twice in a row (swap with the next different one).
    static func spread(_ seq: [Int]) -> [Int] {
        var s = seq.shuffled()
        if s.count < 3 { return s }
        for k in 1..<s.count where s[k] == s[k - 1] {
            if let j = (k + 1..<s.count).first(where: { s[$0] != s[k - 1] }) { s.swapAt(k, j) }
        }
        return s
    }

    /// The card trick: every item (and the quick protocol's target, -1) once per block, rests every 3 blocks.
    static func citPlan(design: [String: Any]) -> (events: [CITEvent], trials: [[String: Any]]) {
        let items = design["items"] as? [String] ?? []
        let mode = design["mode"] as? String ?? "quick"
        let reps = design["reps"] as? Int ?? 20
        let target = design["target"] as? String
        let ids: [Int] = mode == "quick" ? Array(0..<items.count) + [-1] : Array(0..<items.count)
        var seq: [Int] = []
        for _ in 0..<reps {
            var blk = ids.shuffled()
            if let last = seq.last, blk.first == last, blk.count > 1 { blk.swapAt(0, 1) }
            seq += blk
        }
        var t = 3.0
        var ev: [CITEvent] = [CITEvent(at: 0, text: "Get ready", kind: "fix", trial: -1),
                              CITEvent(at: 1.5, text: "+", kind: "fix", trial: -1)]
        var tr: [[String: Any]] = []
        let blockLen = ids.count * 3
        for (k, it) in seq.enumerated() {
            if k > 0 && k % blockLen == 0 {
                ev.append(CITEvent(at: t, text: "Blink, rest", kind: "rest", trial: -1))
                t += 4
                ev.append(CITEvent(at: t, text: "+", kind: "fix", trial: -1))
                t += 1
            }
            let label = it == -1 ? (target ?? "★") : items[it]
            ev.append(CITEvent(at: t, text: label, kind: "item", trial: k))
            ev.append(CITEvent(at: t + 0.3, text: "+", kind: "blank", trial: k))
            var row: [String: Any] = ["i": k, "item": it]
            if mode == "ctp" {
                let gap = Double.random(in: 1.1...1.55)
                let isTarget = Double.random(in: 0..<1) < 0.2
                let other = ["222222", "333333", "444444", "555555"].randomElement() ?? "222222"
                ev.append(CITEvent(at: t + 0.3 + gap, text: isTarget ? "111111" : other, kind: "s2", trial: k))
                ev.append(CITEvent(at: t + 0.6 + gap, text: "+", kind: "blank", trial: k))
                row["s2"] = ["target": isTarget]
                t += 0.6 + gap + 1.2 + Double.random(in: 0.3...0.5)
            } else {
                t += Double.random(in: 1.6...1.9)
            }
            tr.append(row)
        }
        ev.append(CITEvent(at: t + 0.5, text: "Done", kind: "done", trial: -1))
        return (ev, tr)
    }

    /// One round of flashes: seq of item codes, label per code, SOA range; no rests.
    static func roundPlan(seq: [Int], labels: [Int: String], soa: ClosedRange<Double>) -> (events: [CITEvent], trials: [[String: Any]]) {
        var t = 1.5
        var ev: [CITEvent] = [CITEvent(at: 0, text: "+", kind: "fix", trial: -1)]
        var tr: [[String: Any]] = []
        for (k, it) in seq.enumerated() {
            ev.append(CITEvent(at: t, text: labels[it] ?? "?", kind: "item", trial: k))
            ev.append(CITEvent(at: t + 0.3, text: "+", kind: "blank", trial: k))
            tr.append(["i": k, "item": it])
            t += Double.random(in: soa)
        }
        ev.append(CITEvent(at: t + 0.4, text: "", kind: "done", trial: -1))
        return (ev, tr)
    }

    /// Hot or cold: every alive item 4 times, every dropped one once (a filler: keeps the picked one rare), the
    /// target 4 times.
    static func hotColdPlan(items: [String], alive: [Int], target: String) -> (events: [CITEvent], trials: [[String: Any]]) {
        var seq: [Int] = []
        for i in items.indices {
            let k = alive.contains(i) ? 4 : 1
            for _ in 0..<k { seq.append(i) }
        }
        for _ in 0..<4 { seq.append(-1) }
        var labels: [Int: String] = [-1: target]
        for (i, it) in items.enumerated() { labels[i] = it }
        return roundPlan(seq: spread(seq), labels: labels, soa: 1.1...1.3)
    }

    /// 20 questions: 10 blocks of YES, NO and two fillers.
    static func twentyPlan() -> (events: [CITEvent], trials: [[String: Any]]) {
        var seq: [Int] = []
        for _ in 0..<10 {
            var blk = [1, 0, -1, -2].shuffled()
            if let last = seq.last, blk.first == last { blk.swapAt(0, 1) }
            seq += blk
        }
        return roundPlan(seq: seq, labels: [1: "YES", 0: "NO", -1: "· · ·", -2: "####"], soa: 0.9...1.1)
    }

    func start(label: UILabel) {
        self.label = label
        mediaToUnix = Date().timeIntervalSince1970 - CACurrentMediaTime()
        t0 = CACurrentMediaTime() + 0.2
        let l = CADisplayLink(target: self, selector: #selector(tick(_:)))
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        l.add(to: .main, forMode: .common)
        link = l
    }

    @objc func tick(_ l: CADisplayLink) {
        frames += 1
        let frame = l.targetTimestamp - l.timestamp
        if lastTarget > 0 && l.timestamp - lastTarget > frame * 1.5 { missed += 1 }
        lastTarget = l.targetTimestamp
        while next < events.count && t0 + events[next].at <= l.targetTimestamp + frame / 2 {
            apply(events[next], shownAt: l.targetTimestamp)
            next += 1
        }
    }

    private func apply(_ e: CITEvent, shownAt: Double) {
        label?.text = e.text
        label?.textColor = CITEngine.uiColor(e)
        label?.font = .systemFont(ofSize: e.kind == "item" || e.kind == "s2" ? 64 : 34, weight: .bold)
        let unix = shownAt + mediaToUnix
        if e.kind == "item", e.trial >= 0 {
            trials[e.trial]["t"] = unix
        } else if e.kind == "s2", e.trial >= 0 {
            var s2 = trials[e.trial]["s2"] as? [String: Any] ?? [:]
            s2["t"] = unix
            trials[e.trial]["s2"] = s2
        } else if e.kind == "blank", e.trial >= 0, trials[e.trial]["ms"] == nil, let on = trials[e.trial]["t"] as? Double {
            trials[e.trial]["ms"] = ((unix - on) * 1000).rounded()
        } else if e.kind == "done" {
            link?.invalidate()
            link = nil
            finish()
        }
    }

    static func uiColor(_ e: CITEvent) -> UIColor {
        if e.kind == "item" && (e.text.contains("♥") || e.text.contains("♦")) { return .systemRed }
        if e.kind == "rest" { return .lightGray }
        return .white
    }

    func tap(media: Double, side: String) {
        taps.append((media + mediaToUnix, side))
    }

    /// Stops the flashing (the player closed it): the waiting game ends with aborted set.
    func stop() {
        link?.invalidate()
        link = nil
        aborted = true
        finish()
    }

    private func finish() {
        let f = onFinish
        onFinish = nil
        f?()
    }

    /// The trials with their taps (unix s) matched and scored, shifted to the database clock. mode: quick (RIGHT for
    /// the target, item -1), ctp (LEFT for 111111), count (no taps).
    func result(offset: Double, mode: String) -> [[String: Any]] {
        var out: [[String: Any]] = []
        for (k, tr) in trials.enumerated() {
            guard let on = tr["t"] as? Double else { continue }
            let nextOn = k + 1 < trials.count ? ((trials[k + 1]["t"] as? Double) ?? on + 4) : on + 4
            var r = tr
            r["t"] = on + offset
            if mode == "ctp" {
                r = scoreCTP(r, tr, on, nextOn, offset)
            } else if mode == "quick" {
                let tp = taps.first { $0.0 > on + 0.15 && $0.0 < nextOn }
                let isTarget = (tr["item"] as? Int ?? 0) == -1
                if let tp {
                    r["tap"] = ["side": tp.1, "t": tp.0 + offset]
                    r["ok"] = (tp.1 == "R") == isTarget
                } else {
                    r["ok"] = false
                }
            }
            out.append(r)
        }
        return out
    }

    private func scoreCTP(_ row: [String: Any], _ tr: [String: Any], _ on: Double, _ nextOn: Double, _ offset: Double) -> [String: Any] {
        var r = row
        guard var s2 = tr["s2"] as? [String: Any], let s2t = s2["t"] as? Double else { return r }
        if let t1 = taps.first(where: { $0.0 > on + 0.1 && $0.0 < s2t }) { r["tap1"] = t1.0 + offset }
        if let t2 = taps.first(where: { $0.0 > s2t + 0.1 && $0.0 < nextOn }) {
            r["tap2"] = ["side": t2.1, "t": t2.0 + offset]
            r["ok"] = (t2.1 == "L") == (s2["target"] as? Bool ?? false)
        } else {
            r["ok"] = false
        }
        s2["t"] = s2t + offset
        r["s2"] = s2
        return r
    }
}

final class CITStageView: UIView {
    let label = UILabel()
    var engine: CITEngine?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        label.textAlignment = .center
        label.textColor = .white
        label.font = .systemFont(ofSize: 34, weight: .bold)
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.3
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: centerXAnchor),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 16),
            label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -16),
        ])
        isMultipleTouchEnabled = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let t = touches.first else { return }
        let side = t.location(in: self).x < bounds.width / 2 ? "L" : "R"
        engine?.tap(media: t.timestamp, side: side)
    }
}

struct CITStage: UIViewRepresentable {
    let engine: CITEngine

    func makeUIView(context: Context) -> CITStageView {
        let v = CITStageView()
        v.engine = engine
        engine.start(label: v.label)
        let x = UIButton(type: .close)
        x.translatesAutoresizingMaskIntoConstraints = false
        x.overrideUserInterfaceStyle = .dark
        x.addAction(UIAction { [weak engine] _ in engine?.stop() }, for: .touchUpInside)
        v.addSubview(x)
        NSLayoutConstraint.activate([
            x.topAnchor.constraint(equalTo: v.safeAreaLayoutGuide.topAnchor, constant: 8),
            x.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -16),
        ])
        return v
    }

    func updateUIView(_ uiView: CITStageView, context: Context) {}
}

/// Runs one engine to its end (the stage must be on screen: the caller shows it while this waits).
enum EngineRun {
    @MainActor
    static func wait(_ engine: CITEngine) async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            engine.onFinish = { cont.resume() }
        }
    }
}

// MARK: - card trick run

/// Full screen: clock, flashing, sending, waiting for the PC, the reveal.
struct CITPlayView: View {
    let design: [String: Any]
    let close: () -> Void
    @EnvironmentObject var store: Store
    @State private var phase = "clock"     // clock | play | sending | scoring | reveal | failed
    @State private var engine = CITEngine()
    @State private var offset: (Double, Double)?
    @State private var gameId: Int?
    @State private var status: [String: Any] = [:]
    @State private var error: String?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if phase == "play" {
                CITStage(engine: engine).ignoresSafeArea()
            } else if phase == "reveal" {
                CITRevealView(game: status, design: design, close: close)
            } else {
                FunWaitView(text: CITPlayView.waitText(phase), error: error, failed: phase == "failed") {
                    engine.stop()
                    close()
                }
            }
        }
        .task { await run() }
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear {
            engine.stop()
            UIApplication.shared.isIdleTimerDisabled = false
        }
        .statusBarHidden(phase == "play")
    }

    static func waitText(_ p: String) -> String {
        switch p {
        case "clock": return "Syncing the clock with the PC…"
        case "sending": return "Sending the flashes…"
        case "scoring": return "Reading your P300…"
        case "failed": return "The trick didn't work this time"
        default: return ""
        }
    }

    private func run() async {
        offset = await FunClock.measure(store.creds)
        guard offset != nil else {
            error = "Couldn't reach the database to sync the clock."
            phase = "failed"
            return
        }
        engine.load(CITEngine.citPlan(design: design))
        phase = "play"
        await EngineRun.wait(engine)
        if engine.aborted {
            close()
            return
        }
        phase = "sending"
        let end = await FunClock.measure(store.creds, n: 4)
        await submit(end)
        await poll()
    }

    private func submit(_ end: (Double, Double)?) async {
        let off = offset?.0 ?? 0
        let trials = engine.result(offset: off, mode: design["mode"] as? String ?? "quick")
        var clock: [String: Any] = ["offset_s": off, "rtt_ms": (offset?.1 ?? 0) * 1000, "frames": engine.frames,
                                    "missed_frames": engine.missed, "fps": UIScreen.main.maximumFramesPerSecond]
        if let end { clock["offset_end_s"] = end.0; clock["rtt_end_ms"] = end.1 * 1000 }
        var d = design
        d["n_taps"] = engine.taps.count
        do {
            let r = try await API(creds: store.creds).rpc("app_eeg_cit_submit", json: ["p_design": d, "p_trials": trials, "p_clock": clock])
            let o = FunClock.json(r)
            gameId = (o["id"] as? NSNumber)?.intValue
            if (o["status"] as? String) == "no_eeg" {
                error = "The headband stopped streaming: the game was saved but can't be scored."
                phase = "failed"
                return
            }
            phase = "scoring"
        } catch {
            self.error = APIError.describe(error)
            phase = "failed"
        }
    }

    private func poll() async {
        guard let id = gameId, phase == "scoring" else { return }
        for _ in 0..<90 {
            if let d = try? await API(creds: store.creds).rpc("app_eeg_cit_status", json: ["p_id": id]) {
                let o = FunClock.json(d)
                let st = o["status"] as? String ?? ""
                if st == "done" {
                    status = o
                    try? await Task.sleep(for: .seconds(1.5))
                    withAnimation(.spring(duration: 0.8)) { phase = "reveal" }
                    return
                }
                if st == "failed" {
                    error = ((o["results"] as? [String: Any])?["error"] as? String) ?? "The PC couldn't score it."
                    phase = "failed"
                    return
                }
            }
            try? await Task.sleep(for: .seconds(1))
        }
        error = "The PC's receiver didn't score the game within 90 s (is it running?)."
        phase = "failed"
    }
}

struct FunWaitView: View {
    let text: String
    let error: String?
    let failed: Bool
    let stop: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            if !failed { ProgressView().tint(.white) }
            Text(text).font(.system(size: 18, weight: .semibold)).foregroundStyle(.white)
                .multilineTextAlignment(.center).padding(.horizontal, 30)
            if let error { Text(error).font(.footnote).foregroundStyle(.red).padding(.horizontal, 30) }
            Button(failed ? "Close" : "Stop") { stop() }
                .foregroundStyle(.white.opacity(0.8))
                .padding(.top, 20)
        }
    }
}

// MARK: - reveal

struct CITBar: Identifiable {
    let id: Int
    let label: String
    let value: Double
    let pick: Bool
}

struct CITWavePoint: Identifiable {
    let id: Int
    let ms: Double
    let uv: Double
    let series: String
}

/// The big flip-in reveal of a pick (shared by the card trick, hot or cold and 20 questions).
struct RevealCard: View {
    let text: String
    let shown: Bool

    var body: some View {
        Text(text)
            .font(.system(size: 72, weight: .heavy))
            .foregroundStyle(CITItemGrid.color(text))
            .lineLimit(1).minimumScaleFactor(0.3)
            .padding(.horizontal, 12)
            .frame(width: 200, height: 260)
            .background(Color.white, in: RoundedRectangle(cornerRadius: 18))
            .shadow(color: .white.opacity(0.4), radius: shown ? 30 : 0)
            .rotation3DEffect(.degrees(shown ? 0 : 180), axis: (x: 0, y: 1, z: 0))
            .scaleEffect(shown ? 1 : 0.4)
            .opacity(shown ? 1 : 0)
    }
}

struct CITRevealView: View {
    let game: [String: Any]
    let design: [String: Any]
    let close: () -> Void
    @EnvironmentObject var store: Store
    @State private var shown = false
    @State private var truth: Int?
    @State private var saved: Bool?
    @State private var waveSel: Double?   // a finger on the brainwave chart (ms)

    private var res: [String: Any] { game["results"] as? [String: Any] ?? [:] }
    private var items: [String] { design["items"] as? [String] ?? [] }
    private var guess: Int? { (game["guess"] as? NSNumber)?.intValue }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                HStack {
                    Spacer()
                    Button("Close") { close() }.foregroundStyle(.white.opacity(0.85))
                }
                .padding(.horizontal, 20)
                Text("Your pick is…").font(.system(size: 20, weight: .semibold)).foregroundStyle(.white.opacity(0.8))
                RevealCard(text: guess.map { $0 < items.count ? items[$0] : "?" } ?? "?", shown: shown)
                Text(confidenceText).font(.system(size: 15)).foregroundStyle(.white.opacity(0.85))
                    .multilineTextAlignment(.center).padding(.horizontal, 24)
                TruthCard(items: items, truth: truth, saved: saved) { i in
                    Task { await confirm(i) }
                }
                barsCard
                waveCard
                polygraphCard
                checksCard
            }
            .padding(.vertical, 20)
        }
        .onAppear {
            withAnimation(.spring(duration: 0.9, bounce: 0.45).delay(0.3)) { shown = true }
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        }
    }

    private var confidenceText: String {
        var parts: [String] = []
        if let p = EEGView.num(res["p_max"]) { parts.append(String(format: "Bootstrap confidence %.0f%%", p * 100)) }
        if let p = EEGView.num(res["p_correct"]) { parts.append(String(format: "right %.0f%% of the time at this confidence", p * 100)) }
        if let c = EEGView.num(res["chance"]) { parts.append(String(format: "chance %.0f%%", c * 100)) }
        var s = parts.joined(separator: " · ")
        if res["detected"] as? Bool == true {
            s += "\nRosenfeld's test: knowledge detected (the pick beat the rest in ≥ 90% of resamples)."
        } else if let v = EEGView.num(res["p_vs_rest"]) {
            s += String(format: "\nRosenfeld's test: not conclusive (beat the rest in %.0f%% of resamples; 90%% needed).", v * 100)
        }
        return s
    }

    private func confirm(_ i: Int) async {
        truth = i
        guard let id = (game["id"] as? NSNumber)?.intValue else { return }
        _ = try? await API(creds: store.creds).rpc("app_eeg_cit_truth", json: ["p_id": id, "p_truth": i])
        saved = guess == i
    }

    private var bars: [CITBar] {
        let rows = res["items"] as? [[String: Any]] ?? []
        return rows.compactMap { r in
            let i = EEGView.int(r["i"])
            guard i < items.count else { return nil }
            return CITBar(id: i, label: items[i], value: (EEGView.num(r["p_max"]) ?? 0) * 100, pick: i == guess)
        }
    }

    private var barsCard: some View {
        Card(title: "Each item's P300", intro: "Share of 1,000 resamples where the item had the biggest P300 (300–700 ms, ears).") {
            Chart(bars) { b in
                BarMark(x: .value("Item", b.label), y: .value("%", b.value))
                    .foregroundStyle(b.pick ? Theme.accent : Theme.muted.opacity(0.5))
            }
            .frame(height: 150)
            Muted(text: CITRevealView.trialText(res)).padding(.top, 4)
        }
        .padding(.horizontal, 16)
    }

    static func trialText(_ r: [String: Any]) -> String {
        "\(EEGView.int(r["n_clean"])) of \(EEGView.int(r["n_trials"])) flashes clean (the rest had a blink or movement)."
    }

    private var wavePoints: [CITWavePoint] {
        let rows = res["items"] as? [[String: Any]] ?? []
        guard let g = guess, g < rows.count else { return [] }
        let pick = (rows[g]["wave"] as? [Any] ?? []).compactMap { EEGView.num($0) }
        let rest = (res["wave_rest"] as? [Any] ?? []).compactMap { EEGView.num($0) }
        return CITRevealView.points(pick, rest, t0: EEGView.num(res["wave_t0_ms"]) ?? -100)
    }

    static func points(_ a: [Double], _ b: [Double], t0: Double) -> [CITWavePoint] {
        var out: [CITWavePoint] = []
        for i in a.indices {
            out.append(CITWavePoint(id: 2 * i, ms: t0 + Double(i) * 1000 / 64, uv: a[i], series: "The pick"))
        }
        for i in b.indices {
            out.append(CITWavePoint(id: 2 * i + 1, ms: t0 + Double(i) * 1000 / 64, uv: b[i], series: "The others"))
        }
        return out
    }

    @ViewBuilder
    private var waveCard: some View {
        let pts = wavePoints
        let hitMs = Scrub.nearestX(pts, at: waveSel, by: { $0.ms })?.ms
        if !pts.isEmpty {
            Card(title: "The brainwave", intro: "Average after the pick vs after the others, µV. The P300 is the pick's hump around 300–700 ms.") {
                Chart {
                    ForEach(pts) { p in
                        LineMark(x: .value("ms", p.ms), y: .value("µV", p.uv), series: .value("Which", p.series))
                            .foregroundStyle(by: .value("Which", p.series))
                    }
                    if let ms = hitMs {
                        ScrubRule(x: ms, title: String(format: "%.0f ms", ms), lines: Self.waveLines(pts, ms))
                    }
                }
                .chartForegroundStyleScale(domain: ["The pick", "The others"], range: [Theme.accent, Color.gray])
                .chartLegend(position: .bottom)
                .chartXSelection(value: $waveSel)
                .sensoryFeedback(.selection, trigger: hitMs)
                .frame(height: 160)
            }
            .padding(.horizontal, 16)
        }
    }

    /// Both averages at one moment after the flash.
    private static func waveLines(_ pts: [CITWavePoint], _ ms: Double) -> [ScrubLine] {
        var out: [ScrubLine] = []
        for (name, color) in [("The pick", Theme.accent), ("The others", Color.gray)] {
            if let p = Scrub.nearestX(pts.filter { $0.series == name }, at: ms, by: { $0.ms }) {
                out.append(ScrubLine(name: name, value: String(format: "%.1f µV", p.uv), color: color))
            }
        }
        return out
    }

    private var polygraphCard: some View {
        let pg = res["polygraph"] as? [String: Any] ?? [:]
        let hr = pg["hr"] as? [Any] ?? []
        let bl = pg["blinks"] as? [Any] ?? []
        let fl = pg["flow"] as? [Any] ?? []
        let comb = pg["z_combined"] as? [Any] ?? []
        let top = (pg["top"] as? NSNumber)?.intValue
        return Card(title: "Polygraph extras", intro: "Per item: heart rate change 1–5 s after it (recognition usually slows the heart), blinks in the 2 s after it (held back on a recognised item), forehead blood flow. Combined: the item with the strongest orienting.") {
            ForEach(Array(items.enumerated()), id: \.offset) { i, name in
                CITPolyRow(name: name, hr: CITRevealView.at(hr, i), blinks: CITRevealView.at(bl, i),
                           flow: CITRevealView.at(fl, i), z: CITRevealView.at(comb, i), top: top == i)
            }
            if let top, top < items.count {
                Muted(text: "The body's vote: " + items[top] + (top == guess ? " (agrees with the brain)" : " (the brain said otherwise)"))
                    .padding(.top, 4)
            }
        }
        .padding(.horizontal, 16)
    }

    static func at(_ a: [Any], _ i: Int) -> Double? {
        i < a.count ? EEGView.num(a[i]) : nil
    }

    private var checksCard: some View {
        let tc = res["target_check"] as? [String: Any]
        let sc = res["second_check"] as? [String: Any]
        let ans = res["answers"] as? [String: Any] ?? [:]
        var lines: [String] = []
        if let tc, let d = EEGView.num(tc["diff"]) {
            lines.append(String(format: "Target's P300 over the items: %+.1f µV (%.1f to %.1f)", d, EEGView.num(tc["diff_lo"]) ?? 0, EEGView.num(tc["diff_hi"]) ?? 0))
        }
        if let sc, let d = EEGView.num(sc["diff"]) {
            lines.append(String(format: "111111's P300 over the other strings: %+.1f µV (%.1f to %.1f)", d, EEGView.num(sc["diff_lo"]) ?? 0, EEGView.num(sc["diff_hi"]) ?? 0))
        }
        lines.append("Answers right: \(EEGView.int(ans["correct"])) of \(EEGView.int(ans["n"]))")
        return Card(title: "Did the EEG see a P300 at all?", intro: "The task's own target should give a clear P300; if it doesn't, the signal was too noisy for the trick.") {
            ForEach(lines, id: \.self) { Muted(text: $0) }
        }
        .padding(.horizontal, 16)
    }
}

/// "Which one was it really?" with the items; tap = confirm the truth.
struct TruthCard: View {
    let items: [String]
    let truth: Int?
    let saved: Bool?
    let pick: (Int) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(saved == nil ? "Which one was it really?" : (saved == true ? "Got it! Saved." : "Missed it. Saved."))
                .font(.system(size: 15, weight: .semibold))
            CITTruthGrid(items: items, selected: truth, pick: pick)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 12))
        .padding(.horizontal, 16)
    }
}

struct CITPolyRow: View {
    let name: String
    let hr: Double?
    let blinks: Double?
    let flow: Double?
    let z: Double?
    let top: Bool

    var body: some View {
        HStack(spacing: 8) {
            Text(name).font(.system(size: 14, weight: top ? .bold : .regular)).frame(width: 70, alignment: .leading).lineLimit(1)
            Text(hr.map { String(format: "%+.1f bpm", $0) } ?? "–").font(.system(size: 12)).monospacedDigit().frame(maxWidth: .infinity)
            Text(blinks.map { String(format: "%.2f blinks", $0) } ?? "–").font(.system(size: 12)).monospacedDigit().frame(maxWidth: .infinity)
            Text(z.map { String(format: "z %+.1f", $0) } ?? "–").font(.system(size: 12, weight: .semibold)).monospacedDigit()
                .foregroundStyle(top ? Theme.accent : Theme.muted)
        }
        .padding(.vertical, 2)
    }
}

struct CITTruthGrid: View {
    let items: [String]
    let selected: Int?
    let pick: (Int) -> Void

    var body: some View {
        let cols = [GridItem(.adaptive(minimum: 64), spacing: 8)]
        LazyVGrid(columns: cols, spacing: 8) {
            ForEach(Array(items.enumerated()), id: \.offset) { i, it in
                Button {
                    pick(i)
                } label: {
                    Text(it).font(.system(size: 17, weight: .bold)).foregroundStyle(CITItemGrid.color(it))
                        .lineLimit(1).minimumScaleFactor(0.4)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(selected == i ? Theme.accent.opacity(0.18) : Theme.page, in: RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(.plain)
            }
        }
    }
}

// MARK: - hot or cold

/// Rounds until one item is 90% likely: the board (heat per item, the dropped ones struck through), the round's
/// flashes, the PC's update. The reveal and the truth.
struct HotColdPlayView: View {
    let design: [String: Any]
    let close: () -> Void
    @EnvironmentObject var store: Store
    @State private var phase = "clock"     // clock | board | play | scoring | reveal | failed
    @State private var engine = CITEngine()
    @State private var rnd = 0
    @State private var offset: Double = 0
    @State private var gameId: Int?
    @State private var post: [Double] = []
    @State private var alive: [Int] = []
    @State private var guess: Int?
    @State private var pMax: Double?
    @State private var error: String?
    @State private var shown = false
    @State private var truth: Int?
    @State private var saved: Bool?

    private var items: [String] { design["items"] as? [String] ?? [] }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if phase == "play" {
                CITStage(engine: engine).id(rnd).ignoresSafeArea()
            } else if phase == "board" || phase == "reveal" {
                board
            } else {
                FunWaitView(text: HotColdPlayView.waitText(phase), error: error, failed: phase == "failed") {
                    engine.stop()
                    close()
                }
            }
        }
        .task { await run() }
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear {
            engine.stop()
            UIApplication.shared.isIdleTimerDisabled = false
        }
        .statusBarHidden(phase == "play")
    }

    static func waitText(_ p: String) -> String {
        switch p {
        case "clock": return "Syncing the clock with the PC…"
        case "scoring": return "Feeling the temperature…"
        case "failed": return "The game stopped"
        default: return ""
        }
    }

    private var gone: Set<Int> {
        Set(items.indices.filter { !alive.contains($0) })
    }

    private var board: some View {
        ScrollView {
            VStack(spacing: 16) {
                HStack {
                    Spacer()
                    Button("Close") {
                        engine.stop()
                        close()
                    }
                    .foregroundStyle(.white.opacity(0.85))
                }
                .padding(.horizontal, 20)
                Text(boardTitle).font(.system(size: 22, weight: .bold)).foregroundStyle(.white)
                if phase == "reveal" {
                    RevealCard(text: guess.map { $0 < items.count ? items[$0] : "?" } ?? "?", shown: shown)
                    Text(pMax.map { String(format: "%.0f%% sure after %ld rounds", $0 * 100, rnd) } ?? "")
                        .font(.system(size: 15)).foregroundStyle(.white.opacity(0.85))
                    TruthCard(items: items, truth: truth, saved: saved) { i in
                        Task { await confirm(i) }
                    }
                }
                CITItemGrid(items: items, out: gone, post: post)
                    .padding(12)
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 12))
                    .padding(.horizontal, 16)
            }
            .padding(.vertical, 20)
        }
    }

    private var boardTitle: String {
        if phase == "reveal" { return "Your pick is…" }
        if rnd == 0 { return "Round 1: watch them flash" }
        let best = post.max() ?? 0
        let word = best > 0.6 ? "Hot!" : (best > 0.35 ? "Getting warmer…" : "Still cold…")
        return word + " Round \(rnd + 1) next"
    }

    private func run() async {
        guard let off = await FunClock.measure(store.creds) else {
            error = "Couldn't reach the database to sync the clock."
            phase = "failed"
            return
        }
        offset = off.0
        alive = Array(items.indices)
        do {
            let d = try await API(creds: store.creds).rpc("app_eeg_mind_start", json: ["p_kind": "hotcold", "p_design": design, "p_clock": ["offset_s": off.0, "rtt_ms": off.1 * 1000]])
            let o = FunClock.json(d)
            if let e = o["error"] as? String { error = e; phase = "failed"; return }
            gameId = (o["id"] as? NSNumber)?.intValue
        } catch {
            self.error = APIError.describe(error)
            phase = "failed"
            return
        }
        while phase != "failed" && phase != "reveal" && !Task.isCancelled {
            phase = "board"
            try? await Task.sleep(for: .seconds(2.5))
            await playRound()
        }
    }

    private func playRound() async {
        guard let id = gameId else { return }
        let e = CITEngine()
        e.load(CITEngine.hotColdPlan(items: items, alive: alive, target: design["target"] as? String ?? "★"))
        engine = e
        phase = "play"
        await EngineRun.wait(e)
        if e.aborted {
            phase = "failed"
            close()
            return
        }
        rnd += 1
        phase = "scoring"
        let trials = e.result(offset: offset, mode: "quick")
        _ = try? await API(creds: store.creds).rpc("app_eeg_mind_round", json: ["p_id": id, "p_round": rnd, "p_trials": trials])
        await waitScored(id)
    }

    private func waitScored(_ id: Int) async {
        for _ in 0..<40 {
            try? await Task.sleep(for: .seconds(1))
            guard let d = try? await API(creds: store.creds).rpc("app_eeg_mind_status", json: ["p_id": id]) else { continue }
            let o = FunClock.json(d)
            let st = o["status"] as? String ?? ""
            if st == "failed" {
                error = (o["error"] as? String) ?? "The PC couldn't score the round."
                phase = "failed"
                return
            }
            if EEGView.int(o["scored"]) >= rnd && (st == "ready" || st == "done") {
                withAnimation(.easeInOut(duration: 0.6)) {
                    post = (o["post"] as? [Any] ?? []).compactMap { EEGView.num($0) }
                    alive = (o["alive"] as? [Any] ?? []).compactMap { ($0 as? NSNumber)?.intValue }
                }
                guess = (o["guess"] as? NSNumber)?.intValue
                pMax = EEGView.num(o["p_max"])
                if st == "done" {
                    phase = "reveal"
                    withAnimation(.spring(duration: 0.9, bounce: 0.45).delay(0.3)) { shown = true }
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                }
                return
            }
        }
        error = "The PC's receiver didn't score the round within 40 s (is it running?)."
        phase = "failed"
    }

    private func confirm(_ i: Int) async {
        truth = i
        guard let id = gameId else { return }
        _ = try? await API(creds: store.creds).rpc("app_eeg_cit_truth", json: ["p_id": id, "p_truth": i])
        saved = guess == i
    }
}

// MARK: - brain 20 questions

struct TwentySetupView: View {
    @EnvironmentObject var store: Store
    @State private var cats: [[String: Any]] = []
    @State private var category = "animals"
    @State private var maxQ = "12"
    @State private var playing = false
    @State private var checking = false
    @State private var error: String?

    private var items: [[String: Any]] {
        (cats.first { ($0["key"] as? String) == category }?["items"] as? [[String: Any]]) ?? []
    }

    var body: some View {
        ZStack {
            Theme.page.ignoresSafeArea()
            ScrollView {
                LazyVStack(spacing: 14) {
                    Card(title: "How it works", intro: "Think of one of these. Each question shows YES and NO flashing among fillers: silently count your answer each time it flashes. The PC reads which word your brain reacts to, updates its guesses and picks the most useful next question.") {
                        PickerRow(label: "Category", selection: $category, options: [("animals", "Animals"), ("foods", "Foods"), ("objects", "Objects")])
                        PickerRow(label: "Questions", selection: $maxQ, options: [("8", "Up to 8"), ("12", "Up to 12"), ("16", "Up to 16")])
                        Muted(text: "About 45 s a question; it guesses as soon as it's 80% sure.").padding(.top, 4)
                    }
                    Card(title: "Think of one") {
                        TwentyItemGrid(items: items, selected: nil, pick: nil)
                        Button {
                            Task { await start() }
                        } label: {
                            Text(checking ? "Checking the headband…" : "I've got one: start")
                                .font(.system(size: 16, weight: .semibold))
                                .frame(maxWidth: .infinity).padding(.vertical, 12)
                                .background(Theme.accent, in: RoundedRectangle(cornerRadius: 10))
                                .foregroundStyle(.white)
                        }
                        .buttonStyle(.plain)
                        .padding(.top, 10)
                        if let error { Text(error).font(.footnote).foregroundStyle(.red).padding(.top, 6) }
                    }
                }
                .reportPage(pdf: nil)
            }
        }
        .navigationTitle("Brain 20 Questions")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .fullScreenCover(isPresented: $playing) {
            OpticsGate(what: "twenty questions", cancel: { playing = false }) {
                TwentyPlayView(category: category, maxQ: Int(maxQ) ?? 12, items: items) { playing = false }
            }
        }
    }

    private func load() async {
        if let d = try? await API(creds: store.creds).rpc("app_eeg_mind_categories"),
           let a = (try? JSONSerialization.jsonObject(with: d)) as? [[String: Any]] {
            cats = a
        }
    }

    private func start() async {
        checking = true
        defer { checking = false }
        if await FunClock.streaming(store.creds) {
            error = nil
            playing = true
        } else {
            error = "The headband isn't streaming: put it on and wait for the live signal on the EEG screen."
        }
    }
}

struct TwentyItemGrid: View {
    let items: [[String: Any]]
    let selected: Int?
    let pick: ((Int) -> Void)?

    var body: some View {
        let cols = [GridItem(.adaptive(minimum: 74), spacing: 6)]
        LazyVGrid(columns: cols, spacing: 6) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, it in
                cell(it)
            }
        }
    }

    private func cell(_ it: [String: Any]) -> some View {
        let id = EEGView.int(it["id"])
        let face = VStack(spacing: 1) {
            Text((it["emoji"] as? String) ?? "").font(.system(size: 24))
            Text((it["name"] as? String) ?? "").font(.system(size: 11)).foregroundStyle(Theme.text).lineLimit(1).minimumScaleFactor(0.6)
        }
        .frame(maxWidth: .infinity, minHeight: 50)
        .background(selected == id ? Theme.accent.opacity(0.18) : Theme.page, in: RoundedRectangle(cornerRadius: 8))
        return Button {
            pick?(id)
        } label: {
            face
        }
        .buttonStyle(.plain)
        .disabled(pick == nil)
    }
}

/// Question -> flashes -> the brain's answer and the top guesses -> ... -> the guess and the truth.
struct TwentyPlayView: View {
    let category: String
    let maxQ: Int
    let items: [[String: Any]]
    let close: () -> Void
    @EnvironmentObject var store: Store
    @State private var phase = "clock"     // clock | waiting | question | play | scoring | answer | reveal | failed
    @State private var engine = CITEngine()
    @State private var offset: Double = 0
    @State private var gameId: Int?
    @State private var status: [String: Any] = [:]
    @State private var rnd = 0
    @State private var error: String?
    @State private var synth = AVSpeechSynthesizer()
    @State private var shown = false
    @State private var truth: Int?
    @State private var saved: Bool?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if phase == "play" {
                CITStage(engine: engine).id(rnd).ignoresSafeArea()
            } else if phase == "question" || phase == "answer" || phase == "reveal" {
                panel
            } else {
                FunWaitView(text: TwentyPlayView.waitText(phase), error: error, failed: phase == "failed") {
                    engine.stop()
                    close()
                }
            }
        }
        .task { await run() }
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear {
            engine.stop()
            UIApplication.shared.isIdleTimerDisabled = false
        }
        .statusBarHidden(phase == "play")
    }

    static func waitText(_ p: String) -> String {
        switch p {
        case "clock": return "Syncing the clock with the PC…"
        case "waiting": return "Choosing the first question…"
        case "scoring": return "Reading your answer…"
        case "failed": return "The game stopped"
        default: return ""
        }
    }

    private var question: String {
        ((status["next"] as? [String: Any])?["text"] as? String) ?? ""
    }

    private var panel: some View {
        ScrollView {
            VStack(spacing: 16) {
                HStack {
                    Spacer()
                    Button("Close") {
                        engine.stop()
                        close()
                    }
                    .foregroundStyle(.white.opacity(0.85))
                }
                .padding(.horizontal, 20)
                if phase == "question" {
                    Text("Question \(rnd + 1)").font(.system(size: 16)).foregroundStyle(.white.opacity(0.7))
                    Text(question).font(.system(size: 30, weight: .bold)).foregroundStyle(.white)
                        .multilineTextAlignment(.center).padding(.horizontal, 24)
                    Text("Count your answer in silence each time it flashes.").font(.system(size: 15)).foregroundStyle(.white.opacity(0.75))
                } else if phase == "answer" {
                    Text(answerText).font(.system(size: 22, weight: .bold)).foregroundStyle(.white)
                        .multilineTextAlignment(.center).padding(.horizontal, 24)
                    topList
                } else {
                    revealBlock
                }
            }
            .padding(.vertical, 30)
        }
    }

    private var answerText: String {
        let last = (status["asked"] as? [[String: Any]] ?? []).last
        guard let p = EEGView.num(last?["p_yes"]) else { return "…" }
        let yes = p >= 0.5
        return "Your brain said " + (yes ? "YES" : "NO") + String(format: " (%.0f%% sure)", (yes ? p : 1 - p) * 100)
    }

    private var topList: some View {
        let top = (status["top"] as? [[String: Any]] ?? []).prefix(4)
        return VStack(alignment: .leading, spacing: 6) {
            Text("Thinking of…").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.sub)
            ForEach(Array(top.enumerated()), id: \.offset) { _, t in
                TwentyTopRow(t: t)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 12))
        .padding(.horizontal, 16)
    }

    @ViewBuilder
    private var revealBlock: some View {
        let g = status["guess_item"] as? [String: Any] ?? [:]
        Text("You're thinking of…").font(.system(size: 20, weight: .semibold)).foregroundStyle(.white.opacity(0.8))
        RevealCard(text: (g["emoji"] as? String) ?? "?", shown: shown)
        Text(((g["name"] as? String) ?? "") + (EEGView.num(status["p_max"]).map { String(format: " · %.0f%% sure", $0 * 100) } ?? ""))
            .font(.system(size: 18, weight: .semibold)).foregroundStyle(.white)
        VStack(alignment: .leading, spacing: 8) {
            Text(saved == nil ? "What was it really?" : (saved == true ? "Got it! Saved." : "Missed it. Saved."))
                .font(.system(size: 15, weight: .semibold))
            TwentyItemGrid(items: items, selected: truth) { id in
                Task { await confirm(id) }
            }
        }
        .padding(14)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 12))
        .padding(.horizontal, 16)
        askedList
    }

    private var askedList: some View {
        let asked = status["asked"] as? [[String: Any]] ?? []
        return VStack(alignment: .leading, spacing: 4) {
            Text("The questions").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.sub)
            ForEach(Array(asked.enumerated()), id: \.offset) { _, a in
                Muted(text: TwentyPlayView.askedLine(a))
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 12))
        .padding(.horizontal, 16)
    }

    static func askedLine(_ a: [String: Any]) -> String {
        let p = EEGView.num(a["p_yes"]) ?? 0.5
        return ((a["text"] as? String) ?? "") + " → " + (p >= 0.5 ? "yes" : "no") + String(format: " (%.0f%%)", max(p, 1 - p) * 100)
    }

    private func say(_ s: String) {
        let u = AVSpeechUtterance(string: s)
        u.rate = 0.5
        synth.speak(u)
    }

    private func run() async {
        guard let off = await FunClock.measure(store.creds) else {
            error = "Couldn't reach the database to sync the clock."
            phase = "failed"
            return
        }
        offset = off.0
        let design: [String: Any] = ["category": category, "max_q": maxQ, "version": 1]
        do {
            let d = try await API(creds: store.creds).rpc("app_eeg_mind_start", json: ["p_kind": "twenty", "p_design": design, "p_clock": ["offset_s": off.0, "rtt_ms": off.1 * 1000]])
            let o = FunClock.json(d)
            if let e = o["error"] as? String { error = e; phase = "failed"; return }
            gameId = (o["id"] as? NSNumber)?.intValue
        } catch {
            self.error = APIError.describe(error)
            phase = "failed"
            return
        }
        phase = "waiting"
        guard await waitReady() else { return }
        while phase != "failed" && phase != "reveal" && !Task.isCancelled {
            await ask()
        }
    }

    /// Polls until the PC has scored round `rnd` (status ready / done); false when it failed or timed out.
    private func waitReady() async -> Bool {
        guard let id = gameId else { return false }
        for _ in 0..<40 {
            try? await Task.sleep(for: .seconds(1))
            guard let d = try? await API(creds: store.creds).rpc("app_eeg_mind_status", json: ["p_id": id]) else { continue }
            let o = FunClock.json(d)
            let st = o["status"] as? String ?? ""
            if st == "failed" {
                error = (o["error"] as? String) ?? "The PC couldn't score it."
                phase = "failed"
                return false
            }
            if EEGView.int(o["scored"]) >= rnd && (st == "ready" || st == "done") {
                status = o
                return true
            }
        }
        error = "The PC's receiver didn't answer within 40 s (is it running?)."
        phase = "failed"
        return false
    }

    private func ask() async {
        guard let id = gameId else { return }
        if (status["status"] as? String) == "done" {
            phase = "reveal"
            say("You're thinking of " + (((status["guess_item"] as? [String: Any])?["name"] as? String) ?? "something"))
            withAnimation(.spring(duration: 0.9, bounce: 0.45).delay(0.3)) { shown = true }
            return
        }
        phase = "question"
        say(question)
        try? await Task.sleep(for: .seconds(4))
        let e = CITEngine()
        e.load(CITEngine.twentyPlan())
        engine = e
        phase = "play"
        await EngineRun.wait(e)
        if e.aborted {
            phase = "failed"
            close()
            return
        }
        rnd += 1
        phase = "scoring"
        let trials = e.result(offset: offset, mode: "count")
        _ = try? await API(creds: store.creds).rpc("app_eeg_mind_round", json: ["p_id": id, "p_round": rnd, "p_trials": trials])
        guard await waitReady() else { return }
        if (status["status"] as? String) != "done" {
            phase = "answer"
            try? await Task.sleep(for: .seconds(3))
        }
    }

    private func confirm(_ itemId: Int) async {
        truth = itemId
        guard let id = gameId else { return }
        _ = try? await API(creds: store.creds).rpc("app_eeg_cit_truth", json: ["p_id": id, "p_truth": itemId])
        saved = (status["guess"] as? NSNumber)?.intValue == itemId
    }
}

struct TwentyTopRow: View {
    let t: [String: Any]

    var body: some View {
        let p = EEGView.num(t["p"]) ?? 0
        HStack {
            Text(((t["emoji"] as? String) ?? "") + " " + ((t["name"] as? String) ?? "")).font(.system(size: 15))
            Spacer()
            Text(String(format: "%.0f%%", p * 100)).font(.system(size: 14, weight: .semibold)).monospacedDigit()
        }
        .foregroundStyle(Theme.text)
    }
}

// MARK: - history

struct CITHistoryView: View {
    @EnvironmentObject var store: Store
    @State private var data: [String: Any] = [:]
    @State private var error: String?

    var body: some View {
        let games = data["games"] as? [[String: Any]] ?? []
        let by = data["by_kind"] as? [String: Any] ?? [:]
        let sim = data["simulation"] as? [String: Any]
        ZStack {
            Theme.page.ignoresSafeArea()
            ScrollView {
                LazyVStack(spacing: 14) {
                    if let error { Text(error).font(.footnote).foregroundStyle(.red) }
                    Card(title: "My accuracy", intro: "Games where I confirmed the real answer after the reveal.") {
                        ForEach(["cit", "hotcold", "twenty"], id: \.self) { k in
                            Text(MindKind.title(k)).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text).padding(.top, 4)
                            Muted(text: MindKind.record(by[k] as? [String: Any]))
                        }
                        Muted(text: CITHistoryView.answersText(data["answers"] as? [String: Any])).padding(.top, 4)
                    }
                    if let sim { simCard(sim) }
                    Card(title: "Games") {
                        if games.isEmpty { Muted(text: "No games yet.") }
                        ForEach(Array(games.enumerated()), id: \.offset) { _, g in
                            CITGameRow(g: g)
                        }
                    }
                }
                .reportPage(pdf: nil)
            }
            .refreshable { await load() }
        }
        .navigationTitle("Mind reader history")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
    }

    static func answersText(_ a: [String: Any]?) -> String {
        let n = EEGView.int(a?["n"])
        if n == 0 { return "20 Questions: no confirmed answers yet." }
        let r = EEGView.int(a?["right"])
        return "20 Questions: the brain answered \(r) of \(n) questions right (\(Int((Double(r) / Double(n) * 100).rounded()))%)."
    }

    private func simCard(_ sim: [String: Any]) -> some View {
        let runs = (sim["runs"] as? [[String: Any]] ?? []).filter { EEGView.num($0["amp_uv"]) == 3 }
        let mind = sim["mind"] as? [String: Any] ?? [:]
        return Card(title: "Expected accuracy", intro: "Planted P300s in my own recorded EEG (3 µV at the ears for a recognised item, 4.5 µV for a counted answer). Ranges are 95% intervals.") {
            ForEach(Array(runs.enumerated()), id: \.offset) { _, r in
                Muted(text: CITHistoryView.simLine(r))
            }
            Muted(text: CITHistoryView.mindLine("Hot or cold, 6 items", mind["hotcold"] as? [String: Any])).padding(.top, 4)
            ForEach(["animals", "foods", "objects"], id: \.self) { c in
                Muted(text: CITHistoryView.mindLine("20 Questions, " + c, (mind["twenty_by_category"] as? [String: Any])?[c] as? [String: Any]))
            }
        }
    }

    static func mindLine(_ title: String, _ r: [String: Any]?) -> String {
        guard let r, let acc = EEGView.num(r["acc"]) else { return title + ": not simulated yet" }
        return title + String(format: ": %.0f%% (%.0f–%.0f), chance %.0f%%", acc * 100, (EEGView.num(r["acc_lo"]) ?? 0) * 100,
                              (EEGView.num(r["acc_hi"]) ?? 0) * 100, (EEGView.num(r["chance"]) ?? 0) * 100)
    }

    static func simLine(_ r: [String: Any]) -> String {
        let mode = (r["mode"] as? String) == "ctp" ? "Card trick, complex trial" : "Card trick, classic"
        let acc = (EEGView.num(r["acc"]) ?? 0) * 100
        let lo = (EEGView.num(r["acc_lo"]) ?? 0) * 100
        let hi = (EEGView.num(r["acc_hi"]) ?? 0) * 100
        let ch = (EEGView.num(r["chance"]) ?? 0) * 100
        return mode + ", \(EEGView.int(r["items"])) items × \(EEGView.int(r["reps"])): "
            + String(format: "%.0f%% (%.0f–%.0f), chance %.0f%%, ~%.0f min", acc, lo, hi, ch, EEGView.num(r["minutes"]) ?? 0)
    }

    private func load() async {
        do {
            let d = try await API(creds: store.creds).rpc("app_eeg_cit_games", json: ["p_limit": 100])
            data = FunClock.json(d)
            error = nil
        } catch {
            self.error = APIError.describe(error)
        }
    }
}

struct CITGameRow: View {
    let g: [String: Any]

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(MindKind.title(g["kind"] as? String) + " · " + EEGView.when(g["at"] as? String))
                    .font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text)
                Muted(text: CITGameRow.detail(g))
            }
            Spacer()
            if let c = g["correct"] as? Bool {
                Pill(text: c ? "right" : "missed", kind: c ? .good : .warn)
            } else if (g["status"] as? String) != "done" {
                Pill(text: (g["status"] as? String) ?? "-", kind: .info)
            }
        }
        .padding(.vertical, 4)
    }

    static func detail(_ g: [String: Any]) -> String {
        if (g["kind"] as? String) == "twenty" {
            var s = ((g["deck"] as? String) ?? "") + " · \(EEGView.int(g["rounds"])) questions"
            if let n = g["guess_name"] as? String { s += " · said " + n }
            if let n = g["truth_name"] as? String { s += " · was " + n }
            return s
        }
        let items = g["items"] as? [String] ?? []
        let guess = (g["guess"] as? NSNumber)?.intValue
        let truth = (g["truth"] as? NSNumber)?.intValue
        var s = "\(items.count) items"
        if (g["kind"] as? String) == "hotcold" { s += ", \(EEGView.int(g["rounds"])) rounds" }
        if let guess, guess < items.count { s += " · said " + items[guess] }
        if let p = EEGView.num(g["p_max"]) { s += String(format: " (%.0f%%)", p * 100) }
        if let truth, truth < items.count { s += " · was " + items[truth] }
        if let e = g["error"] as? String { s += " · " + e }
        return s
    }
}

// MARK: - gestures

struct GesturesView: View {
    @EnvironmentObject var store: Store
    @Environment(\.scenePhase) private var scene
    @State private var data: [String: Any] = [:]
    @State private var blinkEntity = ""
    @State private var clenchEntity = ""
    @State private var saving = false
    @State private var savedNote: String?
    @State private var calGesture: String?
    @State private var error: String?
    @State private var visible = false

    static let names = ["double_blink": "Double blink", "double_clench": "Double jaw clench"]

    var body: some View {
        ZStack {
            Theme.page.ignoresSafeArea()
            ScrollView {
                LazyVStack(spacing: 14) {
                    if let error { Text(error).font(.footnote).foregroundStyle(.red) }
                    Card(title: "Actions", intro: "Pick what each gesture does. Nothing runs until one is picked; pick \"Nothing\" to turn it off.") {
                        PickerRow(label: "Double blink", selection: $blinkEntity, options: entityOptions)
                        PickerRow(label: "Double clench", selection: $clenchEntity, options: entityOptions)
                        Button {
                            Task { await save() }
                        } label: {
                            Text(saving ? "Saving…" : "Save")
                                .font(.system(size: 15, weight: .semibold))
                                .frame(maxWidth: .infinity).padding(.vertical, 10)
                                .background(Theme.accent, in: RoundedRectangle(cornerRadius: 10))
                                .foregroundStyle(.white)
                        }
                        .buttonStyle(.plain)
                        .padding(.top, 6)
                        if let savedNote { Muted(text: savedNote).padding(.top, 4) }
                    }
                    Card(title: "Calibrate", intro: "25 s: do the gesture 5 times when the screen says NOW. It sets how hard and how fast yours are, above your natural blinks and chewing.") {
                        HStack(spacing: 10) {
                            Button("Double blink") { calGesture = "double_blink" }.buttonStyle(.bordered)
                            Button("Double clench") { calGesture = "double_clench" }.buttonStyle(.bordered)
                        }
                        ForEach(Array((data["calibrations"] as? [[String: Any]] ?? []).prefix(2).enumerated()), id: \.offset) { _, c in
                            Muted(text: GesturesView.calText(c)).padding(.top, 4)
                        }
                    }
                    Card(title: "Test", intro: "Logs each gesture the receiver sees for 10 minutes without running anything.") {
                        Button(data["testing"] as? Bool == true ? "Testing… (tap to stop)" : "Test for 10 minutes") {
                            Task { await test(data["testing"] as? Bool == true ? 0 : 10) }
                        }
                        .buttonStyle(.bordered)
                        eventsList
                    }
                    Card(title: "How it tells deliberate from natural") {
                        Muted(text: "Two blinks or two clenches 0.2–0.8 s apart, each stronger than your natural ones (calibrated), with nothing else 1 s before or 0.8 s after (a burst of three or chewing doesn't count), then 3 s before it can fire again. The receiver checks 4 times a second; an action runs ~1 s after the second one.")
                    }
                }
                .reportPage(pdf: nil)
            }
            .refreshable { await load() }
        }
        .navigationTitle("Gestures")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { visible = true }
        .onDisappear { visible = false }
        .task(id: visible && scene == .active) {
            guard visible && scene == .active else { return }
            await load(fill: true)
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3))
                await load()
            }
        }
        .sheet(item: Binding(get: { calGesture.map { GestureCalItem(id: $0) } }, set: { calGesture = $0?.id })) { item in
            GestureCalView(gesture: item.id)
        }
    }

    private var entityOptions: [(String, String)] {
        let ents = data["entities"] as? [[String: Any]] ?? []
        var out: [(String, String)] = [("", "Nothing")]
        for e in ents {
            guard let id = e["entity"] as? String else { continue }
            let name = (e["name"] as? String) ?? id
            out.append((id, GesturesView.verb(id) + " " + name))
        }
        return out
    }

    static func verb(_ entity: String) -> String {
        if entity.hasPrefix("script.") { return "Run" }
        if entity.hasPrefix("scene.") { return "Set" }
        if entity.hasPrefix("media_player.") { return "Play / pause" }
        return "Toggle"
    }

    static func service(_ entity: String) -> String {
        let domain = entity.split(separator: ".").first.map(String.init) ?? "homeassistant"
        if domain == "script" || domain == "scene" { return domain + ".turn_on" }
        if domain == "media_player" { return "media_player.media_play_pause" }
        return domain + ".toggle"
    }

    @ViewBuilder
    private var eventsList: some View {
        let evs = data["events"] as? [[String: Any]] ?? []
        if evs.isEmpty {
            Muted(text: "No gesture seen yet.").padding(.top, 6)
        } else {
            ForEach(Array(evs.prefix(12).enumerated()), id: \.offset) { _, e in
                Muted(text: GesturesView.eventText(e)).padding(.top, 2)
            }
        }
    }

    static func eventText(_ e: [String: Any]) -> String {
        let name = names[(e["gesture"] as? String) ?? ""] ?? "?"
        var s = EEGView.ago(e["at"] as? String) + " · " + name
        if e["test"] as? Bool == true {
            s += " (test)"
        } else if let ok = e["ok"] as? Bool {
            s += ok ? " → done" : " → HA call failed"
        }
        if let d = e["detail"] as? [String: Any], let g = EEGView.num(d["gap_s"]) { s += String(format: " · %.2f s apart", g) }
        return s
    }

    static func calText(_ c: [String: Any]) -> String {
        let name = names[(c["gesture"] as? String) ?? ""] ?? "?"
        let r = c["result"] as? [String: Any] ?? [:]
        var s = name + " " + EEGView.ago(c["at"] as? String) + ": " + ((c["status"] as? String) ?? "")
        if let e = r["error"] as? String { return s + " · " + e }
        if let k = r["caught"] { s += " · caught \(EEGView.int(k)) of 5" }
        if let f = EEGView.num(r["false_per_hour"]) { s += String(format: " · %.1f false / hour in the minutes before", f) }
        return s
    }

    private func load(fill: Bool = false) async {
        do {
            let d = try await API(creds: store.creds).rpc("app_eeg_gestures")
            data = (try JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
            if fill {
                let gs = data["gestures"] as? [[String: Any]] ?? []
                blinkEntity = (gs.first { ($0["gesture"] as? String) == "double_blink" }?["entity"] as? String) ?? ""
                clenchEntity = (gs.first { ($0["gesture"] as? String) == "double_clench" }?["entity"] as? String) ?? ""
            }
            error = nil
        } catch is CancellationError {
        } catch {
            if (error as? URLError)?.code == .cancelled { return }
            self.error = APIError.describe(error)
        }
    }

    private func save() async {
        saving = true
        defer { saving = false }
        var gs: [[String: Any]] = []
        if !blinkEntity.isEmpty { gs.append(["gesture": "double_blink", "service": GesturesView.service(blinkEntity), "entity": blinkEntity]) }
        if !clenchEntity.isEmpty { gs.append(["gesture": "double_clench", "service": GesturesView.service(clenchEntity), "entity": clenchEntity]) }
        do {
            let d = try await API(creds: store.creds).rpc("app_eeg_gestures_set", json: ["p_gestures": gs])
            data = (try JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? data
            savedNote = gs.isEmpty ? "Gestures are off." : "Saved: the receiver picks it up within 20 s."
        } catch {
            self.error = APIError.describe(error)
        }
    }

    private func test(_ minutes: Int) async {
        if let d = try? await API(creds: store.creds).rpc("app_eeg_gesture_test", json: ["p_minutes": minutes]),
           let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
            data = o
        }
    }
}

struct GestureCalItem: Identifiable {
    let id: String
}

/// The calibration: request -> the receiver sets the first prompt 3 s out -> NOW at each prompt (spoken + haptic) ->
/// the result.
struct GestureCalView: View {
    let gesture: String
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    @State private var calId: Int?
    @State private var status: [String: Any] = [:]
    @State private var offset: Double = 0
    @State private var prompt = "Starting…"
    @State private var now = false
    @State private var synth = AVSpeechSynthesizer()
    @State private var error: String?

    var body: some View {
        VStack(spacing: 20) {
            HStack {
                Spacer()
                Button("Close") { dismiss() }
            }
            Spacer()
            Text(GesturesView.names[gesture] ?? gesture).font(.system(size: 18, weight: .semibold)).foregroundStyle(Theme.muted)
            Text(prompt)
                .font(.system(size: now ? 64 : 26, weight: .heavy))
                .foregroundStyle(now ? Theme.accent : Theme.text)
                .multilineTextAlignment(.center)
                .animation(.easeOut(duration: 0.15), value: now)
            resultView
            if let error { Text(error).font(.footnote).foregroundStyle(.red) }
            Spacer()
        }
        .padding(24)
        .task { await run() }
    }

    @ViewBuilder
    private var resultView: some View {
        let r = status["result"] as? [String: Any]
        if let r, (status["status"] as? String) == "done" {
            VStack(alignment: .leading, spacing: 6) {
                Text("Caught \(EEGView.int(r["caught"])) of 5").font(.system(size: 16, weight: .semibold))
                if let f = EEGView.num(r["false_per_hour"]) {
                    Muted(text: String(format: "On the %.0f minutes before: %.1f false fires an hour.", EEGView.num(r["tested_min"]) ?? 0, f))
                }
                if let w = r["warning"] as? String { Muted(text: w) }
            }
        }
    }

    private func run() async {
        offset = (await FunClock.measure(store.creds, n: 4))?.0 ?? 0
        do {
            let d = try await API(creds: store.creds).rpc("app_eeg_gesture_cal_start", json: ["p_gesture": gesture])
            let o = (try JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
            if let e = o["error"] as? String { error = e; prompt = "Can't start"; return }
            calId = (o["id"] as? NSNumber)?.intValue
        } catch {
            self.error = APIError.describe(error)
            return
        }
        guard let id = calId else { return }
        var started: Double?
        var prompts: [Double] = []
        for _ in 0..<40 {
            await poll(id)
            if let s = EEGView.num(status["started_epoch"]) {
                started = s
                prompts = (status["prompts"] as? [Any] ?? []).compactMap { EEGView.num($0) }
                break
            }
            try? await Task.sleep(for: .seconds(0.7))
        }
        guard let started else { prompt = "The receiver didn't pick it up."; return }
        prompt = "Get ready…"
        for p in prompts {
            let localAt = started + p - offset
            let wait = localAt - Date().timeIntervalSince1970
            if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            now = true
            prompt = "NOW"
            UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
            synth.speak(AVSpeechUtterance(string: "now"))
            try? await Task.sleep(for: .seconds(1.2))
            now = false
            prompt = "…"
        }
        prompt = "Working it out…"
        for _ in 0..<30 {
            try? await Task.sleep(for: .seconds(1))
            await poll(id)
            let st = status["status"] as? String
            if st == "done" { prompt = "Calibrated"; return }
            if st == "failed" {
                prompt = "Didn't work"
                error = (status["result"] as? [String: Any])?["error"] as? String
                return
            }
        }
    }

    private func poll(_ id: Int) async {
        if let d = try? await API(creds: store.creds).rpc("app_eeg_gesture_cal_status", json: ["p_id": id]),
           let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
            status = o
        }
    }
}

// MARK: - telekinesis

struct NeuroSample {
    let t: Double
    let value: Double
    let level: Double
}

struct TelekinesisView: View {
    @EnvironmentObject var store: Store
    @State private var kind = "rise"
    @State private var length = "60"
    @State private var phase = "idle"      // idle | rest | play | done
    @State private var level: Double = 50
    @State private var restVals: [Double] = []
    @State private var samples: [NeuroSample] = []
    @State private var scale = "pct"
    @State private var started = Date()
    @State private var result: String?
    @State private var history: [String: Any] = [:]
    @State private var note: String?

    static let restS = 15.0

    var body: some View {
        ZStack {
            Theme.page.ignoresSafeArea()
            ScrollView {
                LazyVStack(spacing: 14) {
                    Card(title: kind == "rise" ? "Lift the ball" : "Light the lantern",
                         intro: kind == "rise" ? "15 s of rest sets your level; then lift the ball by concentrating: count backwards by 7, focus on one point." : "15 s of rest sets your level; then make the lantern glow by relaxing: slow breaths, soft gaze, loose jaw.") {
                        if phase == "idle" || phase == "done" {
                            PickerRow(label: "Game", selection: $kind, options: [("rise", "Ball (focus)"), ("lantern", "Lantern (relaxation)")])
                            PickerRow(label: "Length", selection: $length, options: [("60", "1 min"), ("120", "2 min"), ("180", "3 min")])
                        }
                        arena
                        Text(statusText).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text).padding(.top, 6)
                        if let note { Muted(text: note) }
                        if phase == "idle" || phase == "done" {
                            Button {
                                Task { await play() }
                            } label: {
                                Text(phase == "done" ? "Play again" : "Start")
                                    .font(.system(size: 16, weight: .semibold))
                                    .frame(maxWidth: .infinity).padding(.vertical, 12)
                                    .background(Theme.accent, in: RoundedRectangle(cornerRadius: 10))
                                    .foregroundStyle(.white)
                            }
                            .buttonStyle(.plain)
                            .padding(.top, 8)
                        }
                    }
                    historyCard
                }
                .reportPage(pdf: nil)
            }
        }
        .navigationTitle("Telekinesis")
        .navigationBarTitleDisplayMode(.inline)
        .task { await loadHistory() }
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
    }

    @ViewBuilder
    private var arena: some View {
        if kind == "rise" {
            BallArena(level: level)
        } else {
            LanternArena(level: level)
        }
    }

    private var statusText: String {
        switch phase {
        case "rest": return "Resting… \(Int(max(0, TelekinesisView.restS - Date().timeIntervalSince(started)))) s"
        case "play": return String(format: "Level %.0f", level)
        case "done": return result ?? "Done"
        default: return "Headband on, sit still, then Start."
        }
    }

    private var historyCard: some View {
        let games = (history["games"] as? [[String: Any]] ?? []).filter { ($0["kind"] as? String) == kind }
        return Card(title: "History", intro: "Score = average level while playing minus your rest level (50); above 0 means you moved it.") {
            if let b = EEGView.num(history["best"]) { Muted(text: String(format: "Best %+.1f", b)) }
            if let f = EEGView.num(history["first5"]), let l = EEGView.num(history["last5"]), EEGView.int(history["n"]) >= 10 {
                Muted(text: String(format: "First 5 games %+.1f → last 5 %+.1f", f, l))
            }
            if games.isEmpty { Muted(text: "No games yet.") }
            ForEach(Array(games.prefix(15).enumerated()), id: \.offset) { _, g in
                Muted(text: EEGView.when(g["at"] as? String) + String(format: " · %+.1f · best streak %.0f s", EEGView.num(g["score"]) ?? 0, EEGView.num(g["best_streak_s"]) ?? 0))
            }
        }
    }

    private var metric: String { kind == "rise" ? "focus" : "relaxation" }

    /// The live value: the percentile when the baseline exists, else the raw score.
    private func liveValue() async -> (Double, String)? {
        guard let d = try? await API(creds: store.creds).rpc("app_eeg_live"),
              let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any],
              o["streaming"] as? Bool == true else { return nil }
        let sc = o["scores"] as? [String: Any] ?? [:]
        if let p = EEGView.num((sc["pct"] as? [String: Any])?[metric]) { return (p, "pct") }
        if let r = EEGView.num((sc["raw"] as? [String: Any])?[metric]) { return (r, "raw") }
        return nil
    }

    private func levelFor(_ v: Double) -> Double {
        let m = restVals.isEmpty ? v : restVals.reduce(0, +) / Double(restVals.count)
        if scale == "pct" { return min(100, max(0, 50 + (v - m))) }
        var sd = 0.0
        if restVals.count > 1 {
            let ss = restVals.map { ($0 - m) * ($0 - m) }.reduce(0, +)
            sd = (ss / Double(restVals.count - 1)).squareRoot()
        }
        let unit = max(sd, abs(m) * 0.1, 0.05)
        return min(100, max(0, 50 + 15 * (v - m) / unit))
    }

    private func play() async {
        note = nil
        restVals = []
        samples = []
        level = 50
        started = Date()
        phase = "rest"
        guard await FunClock.streaming(store.creds) else {
            note = "The headband isn't streaming."
            phase = "idle"
            return
        }
        let total = Double(length) ?? 60
        while Date().timeIntervalSince(started) < TelekinesisView.restS + total && !Task.isCancelled {
            let el = Date().timeIntervalSince(started)
            if let got = await liveValue() {
                let v = got.0
                scale = got.1
                if el < TelekinesisView.restS {
                    restVals.append(v)
                } else {
                    if phase != "play" { phase = "play"; UIImpactFeedbackGenerator(style: .medium).impactOccurred() }
                    let lv = levelFor(v)
                    withAnimation(.easeInOut(duration: 1.2)) { level = lv }
                    samples.append(NeuroSample(t: el - TelekinesisView.restS, value: v, level: lv))
                }
            }
            try? await Task.sleep(for: .seconds(1.5))
        }
        await finish(total)
    }

    private func finish(_ total: Double) async {
        phase = "done"
        guard !samples.isEmpty else { result = "No live scores came in."; return }
        let mean = samples.map(\.level).reduce(0, +) / Double(samples.count)
        let score = mean - 50
        var best = 0.0
        var run = 0.0
        var prev: Double?
        for s in samples {
            if s.level > 60 { run += prev.map { s.t - $0 } ?? 1.5 } else { run = 0 }
            best = max(best, run)
            prev = s.t
        }
        let restMean = restVals.isEmpty ? nil : restVals.reduce(0, +) / Double(restVals.count)
        let playMean = samples.map(\.value).reduce(0, +) / Double(samples.count)
        result = String(format: "Score %+.1f · best streak above 60: %.0f s", score, best)
        let series: [[Double]] = samples.map { [($0.t * 10).rounded() / 10, $0.value, ($0.level * 10).rounded() / 10] }
        let body: [String: Any] = ["p_kind": kind, "p_metric": metric, "p_scale": scale, "p_duration_s": total,
                                   "p_rest": restVals, "p_series": series, "p_score": score,
                                   "p_rest_mean": restMean.map { $0 as Any } ?? (NSNull() as Any), "p_play_mean": playMean,
                                   "p_best_streak_s": best, "p_peak": samples.map(\.level).max() ?? 0]
        if let d = try? await API(creds: store.creds).rpc("app_eeg_neuro_save", json: body),
           let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
            history = o
        }
        if scale == "raw" { note = "Your baseline is still building (30 clean awake minutes): levels use the raw score against the rest phase." }
    }

    private func loadHistory() async {
        if let d = try? await API(creds: store.creds).rpc("app_eeg_neuro_games"),
           let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
            history = o
        }
    }
}

struct BallArena: View {
    let level: Double

    var body: some View {
        GeometryReader { geo in
            let h = geo.size.height
            let y = h - 30 - (h - 60) * level / 100
            ZStack {
                RoundedRectangle(cornerRadius: 12).fill(Color.black.opacity(0.9))
                Rectangle().fill(Color.white.opacity(0.15)).frame(height: 1).position(x: geo.size.width / 2, y: h - 30 - (h - 60) * 0.6)
                Circle()
                    .fill(RadialGradient(colors: [Color.white, Theme.accent], center: .topLeading, startRadius: 2, endRadius: 40))
                    .frame(width: 44, height: 44)
                    .shadow(color: Theme.accent.opacity(0.8), radius: level / 5)
                    .position(x: geo.size.width / 2, y: y)
            }
        }
        .frame(height: 280)
    }
}

struct LanternArena: View {
    let level: Double

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12).fill(Color.black.opacity(0.92))
            Circle()
                .fill(RadialGradient(colors: [Color.yellow.opacity(level / 100), Color.orange.opacity(level / 200), Color.clear],
                                     center: .center, startRadius: 4, endRadius: 40 + level * 1.2))
                .frame(width: 280, height: 280)
            Image(systemName: "lamp.table.fill")
                .font(.system(size: 64))
                .foregroundStyle(Color.yellow.opacity(0.25 + level / 140))
        }
        .frame(height: 280)
    }
}

// MARK: - song reactions

struct SongReactionsView: View {
    @EnvironmentObject var store: Store
    @State private var data: [String: Any] = [:]
    @State private var list = "engage"
    @State private var error: String?

    var body: some View {
        ZStack {
            Theme.page.ignoresSafeArea()
            ScrollView {
                LazyVStack(spacing: 14) {
                    if let error { Text(error).font(.footnote).foregroundStyle(.red) }
                    Card(title: "Songs with the headband on", intro: "Each track's clean waking EEG against the rest of the same day (the numbers 'What held your attention' shows): focus and relaxation in SD units, heart rate in bpm. Intervals show from the 2nd listen; \"likely\" means the 90% interval clears zero.") {
                        Muted(text: "\(EEGView.int(data["listens"])) listens of \(EEGView.int(data["tracks"])) tracks, \(EEGView.int(data["minutes"])) min")
                        PickerRow(label: "Show", selection: $list, options: [("engage", "Most engaging"), ("relax", "Most relaxing"), ("artists_engage", "Artists: engaging"), ("artists_relax", "Artists: relaxing"), ("recent", "Recent listens")])
                    }
                    Card {
                        let rows = data[list] as? [[String: Any]] ?? []
                        if rows.isEmpty { Muted(text: "Nothing here yet.") }
                        ForEach(Array(rows.enumerated()), id: \.offset) { _, r in
                            SongRow(r: r, recent: list == "recent")
                        }
                    }
                }
                .reportPage(pdf: nil)
            }
            .refreshable { await load() }
        }
        .navigationTitle("Song reactions")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
    }

    static func short(_ r: [String: Any]) -> String {
        let name = (r["title"] as? String).map { $0 + " · " } ?? ""
        return name + ((r["artist"] as? String) ?? "") + String(format: " (%+.1f, ", EEGView.num(r["mean"]) ?? 0)
            + "\(EEGView.int(r["n"])) listen\(EEGView.int(r["n"]) == 1 ? "" : "s"))"
    }

    private func load() async {
        do {
            let d = try await API(creds: store.creds).rpc("app_eeg_songs", json: ["p_limit": 25])
            data = (try JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
            error = nil
        } catch {
            self.error = APIError.describe(error)
        }
    }
}

struct SongRow: View {
    let r: [String: Any]
    let recent: Bool

    var body: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                Text((r["title"] as? String) ?? (r["artist"] as? String) ?? "?")
                    .font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(1)
                Muted(text: SongRow.detail(r, recent))
            }
            Spacer()
            if let l = r["label"] as? String {
                Pill(text: l, kind: l == "likely" ? .good : (l == "possible" ? .info : .warn))
            }
        }
        .padding(.vertical, 3)
    }

    static func detail(_ r: [String: Any], _ recent: Bool) -> String {
        if recent {
            return ((r["artist"] as? String) ?? "") + " · " + EEGView.when(r["at"] as? String)
                + String(format: " · focus %+.1f · relax %+.1f", EEGView.num(r["focus"]) ?? 0, EEGView.num(r["relax"]) ?? 0)
                + (EEGView.num(r["hr"]).map { String(format: " · HR %+.0f", $0) } ?? "")
        }
        var s = (r["title"] != nil ? ((r["artist"] as? String) ?? "") + " · " : "") + String(format: "%+.2f SD", EEGView.num(r["mean"]) ?? 0)
        if let lo = EEGView.num(r["lo"]), let hi = EEGView.num(r["hi"]) { s += String(format: " (%+.2f to %+.2f)", lo, hi) }
        s += " · \(EEGView.int(r["n"])) listen\(EEGView.int(r["n"]) == 1 ? "" : "s")"
        if let hr = EEGView.num(r["hr"]) { s += String(format: " · HR %+.0f", hr) }
        return s
    }
}
