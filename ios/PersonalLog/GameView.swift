import SwiftUI
import UIKit
import QuartzCore
import AudioToolbox

/// The behavior games (Games tab and the EEG screen): two quick games with fixed rules and timing, measured like the
/// weekly tasks (they're kinds of eeg.behavior_task; analysis/eeg_tasks.py) and calibrated against them.
///   Gatekeeper  creatures arrive at the centre with flankers: swipe (or tap the side) the way the MIDDLE one faces;
///               bombs: don't touch. 180 items, ~4 min. Deadline staircase (~12 % wrong-way swipes)
///   Freeze      one creature: swipe its way fast; if it flashes red, don't. 180 items, ~4.5 min. SSD staircase
/// Only the look changes (themes unlock with rounds played); the rules, counts and timing never do, so every round is
/// comparable. Coins after every item (combo multiplier), haptics and a click, best scores and the daily streak
/// (app_game_stats). With the headband streaming the PC records the EEG too; without it the round is behaviour-only.
/// Timing as the weekly tasks: onsets at display-link frames, the swipe's touch-down time (TaskTiming.swift).

// MARK: - looks (cosmetic only)

struct GameTheme {
    let id: String
    let name: String
    let left: String          // SF Symbol facing left
    let right: String         // and right
    let color: UIColor
    let background: UIColor
    let unlockAt: Int         // rounds played

    static let all: [GameTheme] = [
        GameTheme(id: "classic", name: "Classic", left: "arrowshape.left.fill", right: "arrowshape.right.fill",
                  color: .white, background: .black, unlockAt: 0),
        GameTheme(id: "neon", name: "Neon", left: "chevron.left.2", right: "chevron.right.2",
                  color: UIColor(red: 0.3, green: 1.0, blue: 0.85, alpha: 1), background: UIColor(red: 0.04, green: 0.02, blue: 0.12, alpha: 1), unlockAt: 5),
        GameTheme(id: "ocean", name: "Ocean", left: "arrowtriangle.left.fill", right: "arrowtriangle.right.fill",
                  color: UIColor(red: 0.45, green: 0.8, blue: 1.0, alpha: 1), background: UIColor(red: 0.0, green: 0.08, blue: 0.2, alpha: 1), unlockAt: 15),
        GameTheme(id: "sunset", name: "Sunset", left: "hand.point.left.fill", right: "hand.point.right.fill",
                  color: UIColor(red: 1.0, green: 0.75, blue: 0.4, alpha: 1), background: UIColor(red: 0.16, green: 0.05, blue: 0.1, alpha: 1), unlockAt: 30),
        GameTheme(id: "gold", name: "Gold", left: "arrow.left.circle.fill", right: "arrow.right.circle.fill",
                  color: UIColor(red: 1.0, green: 0.84, blue: 0.2, alpha: 1), background: UIColor(red: 0.08, green: 0.07, blue: 0.02, alpha: 1), unlockAt: 60),
    ]

    static func find(_ id: String) -> GameTheme { all.first { $0.id == id } ?? all[0] }
}

// MARK: - design (fixed)

enum GameDesign {
    static let version = 1

    static func specs(kind: String, seed: Int) -> [TaskTrialSpec] {
        var rng = SeededRNG(seed: UInt64(truncatingIfNeeded: seed))
        var out: [TaskTrialSpec] = []
        if kind == "freeze" {
            let rare = TaskMath.sequence(rare: 45, common: 135, clear: 3, maxRun: 2, rng: &rng)
            for r in rare {
                out.append(TaskTrialSpec(block: "m", kind: r ? "stop" : "go", side: rng.coin() ? "L" : "R", fixMs: rng.uniform(200, 400)))
            }
            return out
        }
        let rare = TaskMath.sequence(rare: 36, common: 144, clear: 3, maxRun: 2, rng: &rng)
        var cong = [Bool](repeating: true, count: 72) + [Bool](repeating: false, count: 72)
        cong.shuffle(using: &rng)
        var j = 0
        for r in rare {
            var k = "nogo"
            if !r {
                k = cong[j] ? "con" : "inc"
                j += 1
            }
            out.append(TaskTrialSpec(block: "m", kind: k, side: rng.coin() ? "L" : "R", fixMs: rng.uniform(200, 500)))
        }
        return out
    }

    static func design(_ kind: String, theme: String, score: Int) -> [String: Any] {
        var d: [String: Any] = ["version": version, "kind": kind, "theme": theme, "score": score, "window_ms": 1000,
                                "fb_delay_ms": 250, "fb_ms": 350]
        if kind == "freeze" {
            d["n_go"] = 135
            d["n_stop"] = 45
            d["gap_ms"] = [200, 400]
            d["ssd0"] = 250
            d["ssd_step"] = 50
            d["speed_pct"] = 70
        } else {
            d["n_con"] = 72
            d["n_inc"] = 72
            d["n_nogo"] = 36
            d["gap_ms"] = [200, 500]
            d["deadline0"] = 550
            d["deadline_step"] = 15
            d["err_band"] = [0.10, 0.15]
        }
        return d
    }

    static func rules(_ kind: String) -> String {
        if kind == "freeze" {
            return "Swipe the way the creature faces, fast. If it flashes red, don't. Fast swipes and caught stops win coins."
        }
        return "Swipe the way the MIDDLE creature faces (or tap that side). Bombs: don't touch. Quick and right wins coins; streaks multiply them."
    }
}

// MARK: - the canvas

final class GameCanvasView: UIView {
    let theme: GameTheme
    let kind: String
    var creatures: [UIImageView] = []
    let bomb = UILabel()
    let ring = UIView()
    let scoreLabel = UILabel()
    let comboLabel = UILabel()
    let banner = UILabel()
    let progress = UIView()
    weak var engine: GameEngine?
    private var downAt: CFTimeInterval?
    private var downX: CGFloat = 0
    private var committed = false

    init(theme: GameTheme, kind: String) {
        self.theme = theme
        self.kind = kind
        super.init(frame: .zero)
        backgroundColor = theme.background
        isMultipleTouchEnabled = false
        let n = kind == "freeze" ? 1 : 5
        for _ in 0..<n {
            let v = UIImageView()
            v.contentMode = .scaleAspectFit
            v.tintColor = theme.color
            v.isHidden = true
            creatures.append(v)
            addSubview(v)
        }
        ring.layer.borderColor = UIColor.systemRed.cgColor
        ring.layer.borderWidth = 8
        ring.isHidden = true
        addSubview(ring)
        bomb.text = "\u{1F4A3}"
        bomb.font = UIFont.systemFont(ofSize: 64)
        bomb.textAlignment = .center
        bomb.isHidden = true
        addSubview(bomb)
        for l in [scoreLabel, comboLabel, banner] {
            l.textAlignment = .center
            l.textColor = .white
            addSubview(l)
        }
        scoreLabel.font = UIFont.monospacedDigitSystemFont(ofSize: 26, weight: .bold)
        comboLabel.font = UIFont.systemFont(ofSize: 15, weight: .semibold)
        comboLabel.textColor = UIColor.white.withAlphaComponent(0.6)
        banner.font = UIFont.systemFont(ofSize: 22, weight: .heavy)
        banner.alpha = 0
        progress.backgroundColor = theme.color.withAlphaComponent(0.5)
        addSubview(progress)
        scoreLabel.text = "0"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = bounds.width
        let h = bounds.height
        let size: CGFloat = kind == "freeze" ? 110 : 58
        let gap: CGFloat = kind == "freeze" ? 0 : min(68, (w - 24) / 5)
        let mid = CGPoint(x: w / 2, y: h / 2)
        for (i, v) in creatures.enumerated() {
            let off = CGFloat(i - creatures.count / 2) * gap
            v.frame = CGRect(x: mid.x + off - size / 2, y: mid.y - size / 2, width: size, height: size)
        }
        let r: CGFloat = kind == "freeze" ? 170 : 90
        ring.frame = CGRect(x: mid.x - r / 2, y: mid.y - r / 2, width: r, height: r)
        ring.layer.cornerRadius = r / 2
        bomb.frame = CGRect(x: mid.x - 50, y: mid.y - 50, width: 100, height: 100)
        scoreLabel.frame = CGRect(x: 0, y: safeAreaInsets.top + 44, width: w, height: 32)
        comboLabel.frame = CGRect(x: 0, y: safeAreaInsets.top + 76, width: w, height: 20)
        banner.frame = CGRect(x: 0, y: mid.y - 150, width: w, height: 30)
    }

    func setProgress(_ f: Double) {
        progress.frame = CGRect(x: 0, y: bounds.height - safeAreaInsets.bottom - 4, width: bounds.width * CGFloat(f), height: 4)
    }

    func showCreatures(_ spec: TaskTrialSpec) {
        let cfg = UIImage.SymbolConfiguration(pointSize: kind == "freeze" ? 96 : 50, weight: .bold)
        let mid = spec.side == "L" ? theme.left : theme.right
        let other = spec.side == "L" ? theme.right : theme.left
        let flank = spec.kind == "inc" ? other : mid
        let center = creatures.count / 2
        for (i, v) in creatures.enumerated() {
            let name = i == center ? mid : flank
            v.image = UIImage(systemName: name, withConfiguration: cfg)
            v.tintColor = theme.color
            v.isHidden = spec.kind == "nogo" && i == center
        }
        bomb.isHidden = spec.kind != "nogo"
    }

    func clearItem() {
        for v in creatures { v.isHidden = true }
        bomb.isHidden = true
        ring.isHidden = true
    }

    func flashStop() {
        ring.isHidden = false
        for v in creatures { v.tintColor = .systemRed }
    }

    func popCoins(_ coins: Int, combo: Int) {
        let l = UILabel()
        l.text = coins > 0 ? "+\(coins)" : (coins == 0 ? "slow" : "\(coins)")
        l.font = UIFont.systemFont(ofSize: 30, weight: .heavy)
        l.textColor = coins > 0 ? UIColor.systemYellow : (coins == 0 ? UIColor.lightGray : UIColor.systemRed)
        l.textAlignment = .center
        l.frame = CGRect(x: 0, y: bounds.height / 2 + 70, width: bounds.width, height: 40)
        addSubview(l)
        UIView.animate(withDuration: 0.6, animations: {
            l.frame.origin.y -= 50
            l.alpha = 0
        }, completion: { _ in l.removeFromSuperview() })
        comboLabel.text = combo >= 3 ? "combo \(combo) · x\(GameEngine.multiplier(combo))" : ""
    }

    func showBanner(_ text: String) {
        banner.text = text
        banner.alpha = 1
        UIView.animate(withDuration: 1.2, delay: 0.6, options: [], animations: { self.banner.alpha = 0 }, completion: nil)
    }

    // touches: the touch-down time is the response; the side from the swipe (or the half tapped)
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard downAt == nil, let t = touches.first else { return }
        downAt = t.timestamp
        downX = t.location(in: self).x
        committed = false
        engine?.touchDown(at: t.timestamp)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let d = downAt, !committed, let t = touches.first else { return }
        let dx = t.location(in: self).x - downX
        if abs(dx) > 22 {
            committed = true
            engine?.respond(side: dx < 0 ? "L" : "R", at: d)
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        if let d = downAt, !committed {
            engine?.respond(side: downX < bounds.midX ? "L" : "R", at: d)
        }
        downAt = nil
        committed = false
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        touchesEnded(touches, with: event)
    }
}

// MARK: - the engine

final class GameEngine: NSObject {
    enum Step { case gap, stim, delay, feedback, done }

    let kind: String
    let specs: [TaskTrialSpec]
    weak var view: GameCanvasView?
    var onFinish: (([TaskTrialLog], Int) -> Void)?
    private(set) var score = 0
    private(set) var combo = 0
    private var link: CADisplayLink?
    private var step: Step = .gap
    private var due: CFTimeInterval = 0
    private var windowEnd: CFTimeInterval = 0
    private var stopDue: CFTimeInterval = 0
    private var index = -1
    private var cur: TaskTrialLog?
    private var pendingOnset = false
    private var pendingDown: CFTimeInterval?
    private var frame: CFTimeInterval = 1.0 / 60
    private var logs: [TaskTrialLog] = []
    private var finished = false
    private var deadline = 550.0
    private var ssd = 250.0
    private var speedTarget = 600.0
    private var recentErr: [Int] = []
    private var recentRT: [Double] = []
    private let tick = UIImpactFeedbackGenerator(style: .light)
    private let thud = UINotificationFeedbackGenerator()

    init(kind: String, specs: [TaskTrialSpec]) {
        self.kind = kind
        self.specs = specs
        super.init()
    }

    static func multiplier(_ combo: Int) -> Int { min(5, 1 + combo / 5) }

    func start(view v: GameCanvasView) {
        view = v
        v.engine = self
        v.clearItem()
        tick.prepare()
        thud.prepare()
        let l = CADisplayLink(target: self, selector: #selector(onFrame(_:)))
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        l.add(to: .main, forMode: .common)
        link = l
        step = .gap
        due = CACurrentMediaTime() + 0.6
        index = -1
        advance()
    }

    func stop() {
        link?.invalidate()
        link = nil
        step = .done
        if finished { return }
        finished = true
        onFinish?(logs, score)
    }

    private func reached(_ t: CFTimeInterval, _ target: CFTimeInterval) -> Bool { target + frame * 0.5 >= t }

    /// to the next item's gap (the spec's fixMs), or the end
    private func advance() {
        if let c = cur { logs.append(c) }
        cur = nil
        index += 1
        view?.setProgress(Double(index) / Double(max(specs.count, 1)))
        if index >= specs.count {
            view?.clearItem()
            stop()
            return
        }
        if index > 0 && index % 45 == 0 { view?.showBanner("Wave \(index / 45 + 1)") }
        cur = TaskTrialLog(i: index, spec: specs[index])
        step = .gap
        due = max(due, CACurrentMediaTime()) + specs[index].fixMs / 1000
    }

    @objc private func onFrame(_ l: CADisplayLink) {
        frame = max(l.targetTimestamp - l.timestamp, 1.0 / 240)
        let target = l.targetTimestamp
        if pendingOnset {
            pendingOnset = false
            if let c = cur, l.timestamp > c.onset + frame * 0.5 {
                cur?.onset = l.timestamp
                cur?.onsetLate = true
            }
        }
        switch step {
        case .gap:
            if reached(due, target) { show(target) }
        case .stim:
            stimFrame(target)
        case .delay:
            if reached(due, target) { feedback(target) }
        case .feedback:
            if reached(due, target) {
                due = target
                advance()
            }
        case .done:
            return
        }
    }

    private func show(_ target: CFTimeInterval) {
        guard let s = cur?.spec, let v = view else { return }
        v.showCreatures(s)
        cur?.onset = target
        pendingOnset = true
        pendingDown = nil
        windowEnd = target + 1.0
        if kind == "freeze" {
            if s.kind == "stop" {
                cur?.ssd = ssd
                stopDue = target + ssd / 1000
            }
        } else {
            cur?.deadline = deadline
        }
        step = .stim
    }

    private func stimFrame(_ target: CFTimeInterval) {
        guard let c = cur else { return }
        if kind == "freeze", c.spec.kind == "stop", c.stopAt == nil, pendingDown == nil, reached(stopDue, target) {
            view?.flashStop()
            cur?.stopAt = target
        }
        // the window closes unless a touch that began inside it is still deciding its direction (<= 0.3 s more)
        let holding = pendingDown != nil && target < windowEnd + 0.3
        if reached(windowEnd, target) && !holding {
            endItem(respAt: nil, side: nil)
        }
    }

    func touchDown(at t: CFTimeInterval) {
        guard step == .stim, let c = cur, t >= c.onset, t <= windowEnd else { return }
        pendingDown = t
    }

    func respond(side: String, at t: CFTimeInterval) {
        guard step == .stim, let c = cur, c.resp == nil, t >= c.onset, t <= windowEnd + 0.001 else { return }
        endItem(respAt: t, side: side)
    }

    private func endItem(respAt: CFTimeInterval?, side: String?) {
        guard var c = cur else { return }
        c.resp = side
        c.respAt = respAt
        let s = c.spec
        if s.kind == "nogo" || s.kind == "stop" {
            c.ok = side == nil
        } else {
            c.ok = side == s.side
        }
        if let rt = c.rtMs, let dl = c.deadline { c.late = rt > dl }
        cur = c
        view?.clearItem()
        adapt(c)
        pendingDown = nil
        step = .delay
        due = (respAt ?? windowEnd) + 0.25
    }

    private func adapt(_ c: TaskTrialLog) {
        let s = c.spec
        if kind == "gatekeeper" {
            guard s.kind != "nogo" else { return }
            recentErr.append(c.resp != nil && !c.ok ? 1 : 0)
            if recentErr.count > 20 { recentErr.removeFirst() }
            if recentErr.count >= 10 {
                let e = Double(recentErr.reduce(0, +)) / Double(recentErr.count)
                if e < 0.10 { deadline = max(300, deadline - 15) }
                if e > 0.15 { deadline = min(900, deadline + 15) }
            }
        } else if s.kind == "stop" {
            ssd = c.ok ? min(900, ssd + 50) : max(50, ssd - 50)
        }
    }

    /// coins for the item: a win is anything that earns coins
    private func coins(_ c: TaskTrialLog) -> Int {
        let s = c.spec
        if s.kind == "nogo" { return c.ok ? 5 : -15 }
        if s.kind == "stop" { return c.ok ? 15 : -10 }
        if !c.ok { return -5 }
        if kind == "gatekeeper" { return c.late ? 0 : 10 * GameEngine.multiplier(combo) }
        guard let rt = c.rtMs else { return -5 }
        return rt <= speedTarget ? 10 * GameEngine.multiplier(combo) : 0
    }

    private func feedback(_ target: CFTimeInterval) {
        guard var c = cur else { return }
        if kind == "freeze", c.spec.kind == "go", c.ok, let rt = c.rtMs {
            recentRT.append(rt)
            if recentRT.count > 20 { recentRT.removeFirst() }
        }
        let k = coins(c)
        if kind == "freeze", recentRT.count >= 5, let p = TaskMath.percentile(recentRT, 0.7) { speedTarget = p }
        combo = k > 0 ? combo + 1 : 0
        score += k
        c.coins = k
        c.win = k > 0
        c.fbAt = target
        cur = c
        view?.popCoins(k, combo: combo)
        view?.scoreLabel.text = "\(score)"
        if k > 0 {
            tick.impactOccurred()
            AudioServicesPlaySystemSound(1104)
        } else if k < 0 {
            thud.notificationOccurred(.error)
        }
        step = .feedback
        due = target + 0.35
    }
}

struct GameCanvas: UIViewRepresentable {
    let engine: GameEngine
    let theme: GameTheme

    func makeUIView(context: Context) -> GameCanvasView {
        let v = GameCanvasView(theme: theme, kind: engine.kind)
        engine.start(view: v)
        return v
    }

    func updateUIView(_ uiView: GameCanvasView, context: Context) {}

    static func dismantleUIView(_ uiView: GameCanvasView, coordinator: ()) {
        uiView.engine?.stop()
    }
}

// MARK: - the Games screen

struct BrainGamesView: View {
    @EnvironmentObject var store: Store
    @AppStorage("game_theme") private var themeId = "classic"
    @State private var stats: [String: Any] = [:]
    @State private var playing: String?
    @State private var error: String?

    var body: some View {
        ZStack {
            Theme.page.ignoresSafeArea()
            ScrollView {
                LazyVStack(spacing: 14) {
                    if let error { Text(error).font(.footnote).foregroundStyle(.red) }
                    headerCard
                    gameCard("gatekeeper", icon: "shield.lefthalf.filled")
                    gameCard("freeze", icon: "hand.raised.fill")
                    themeCard
                    NavigationLink {
                        BehaviorTrendsView(family: "games")
                    } label: {
                        Card(title: "Results and trends", intro: "Every round's measures, pooled, net of practice, against amphetamine level, sleep, caffeine and BFRB days, and how well each tracks the weekly tasks.") {
                            EmptyView()
                        }
                    }
                    .buttonStyle(.plain)
                }
                .reportPage(pdf: nil)
            }
            .refreshable { await load() }
        }
        .navigationTitle("Games")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .fullScreenCover(item: Binding(get: { playing.map { GameKindID(id: $0) } }, set: { playing = $0?.id }),
                         onDismiss: { Task { await load() } }) { g in
            OpticsGate(what: "game: " + g.id, cancel: { playing = nil }) {
                GameRunView(kind: g.id, theme: GameTheme.find(themeId)) { playing = nil }
            }
        }
    }

    private var total: Int { EEGView.int(stats["total_rounds"]) }

    private var headerCard: some View {
        Card(title: "Streak: \(EEGView.int(stats["streak_days"])) day\(EEGView.int(stats["streak_days"]) == 1 ? "" : "s")",
             intro: "Rounds today: \(EEGView.int(stats["today_rounds"])) · all time: \(total). Play any time, as often as you like; with the headband on, the EEG is recorded too.") {
            EmptyView()
        }
    }

    private func gameCard(_ kind: String, icon: String) -> some View {
        let g = (stats["games"] as? [String: Any])?[kind] as? [String: Any] ?? [:]
        let best = EEGView.int(g["best"])
        let today = EEGView.num(g["best_today"]).map { " · today \(Int($0))" } ?? ""
        return Card(title: TaskDesign.title(kind), intro: GameDesign.rules(kind)) {
            Muted(text: "Best \(best)" + today + " · \(EEGView.int(g["rounds"])) rounds")
            Button {
                playing = kind
            } label: {
                HStack {
                    Image(systemName: icon)
                    Text("Play").font(.system(size: 16, weight: .bold))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(Theme.accent, in: RoundedRectangle(cornerRadius: 12))
                .foregroundStyle(.white)
            }
            .buttonStyle(.plain)
            .padding(.top, 8)
        }
    }

    private var themeCard: some View {
        Card(title: "Look", intro: "Only the look changes; the rules and timing are the same every round.") {
            ForEach(GameTheme.all, id: \.id) { t in
                themeRow(t)
            }
        }
    }

    private func themeRow(_ t: GameTheme) -> some View {
        let open = total >= t.unlockAt
        return Button {
            if open { themeId = t.id }
        } label: {
            HStack {
                Image(systemName: t.right).foregroundStyle(Color(uiColor: t.color))
                    .padding(6)
                    .background(Color(uiColor: t.background), in: RoundedRectangle(cornerRadius: 6))
                Text(t.name).foregroundStyle(open ? Theme.text : Theme.muted)
                Spacer()
                if !open {
                    Text("after \(t.unlockAt) rounds").font(.caption).foregroundStyle(Theme.muted)
                } else if themeId == t.id {
                    Image(systemName: "checkmark").foregroundStyle(Theme.accent)
                }
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func load() async {
        do {
            let d = try await API(creds: store.creds).rpc("app_game_stats")
            stats = (try JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
            error = nil
        } catch {
            self.error = APIError.describe(error)
        }
    }
}

struct GameKindID: Identifiable {
    let id: String
}

/// A small entry card for the EEG screen
struct BrainGamesLinkCard: View {
    var body: some View {
        NavigationLink {
            BrainGamesView()
        } label: {
            Card(title: "Games", intro: "Gatekeeper and Freeze: quick rounds any time; with the headband on they record the error and reward signals too.") {
                EmptyView()
            }
        }
        .buttonStyle(.plain)
    }
}

// MARK: - one round

struct GameRunView: View {
    let kind: String
    let theme: GameTheme
    let close: () -> Void
    @EnvironmentObject var store: Store
    @State private var phase = "starting"      // starting | countdown | playing | sending | results | failed
    @State private var engine: GameEngine?
    @State private var start: [String: Any] = [:]
    @State private var clock: DBClock?
    @State private var count = 3
    @State private var status: [String: Any] = [:]
    @State private var score = 0
    @State private var best = 0
    @State private var round = 0
    @State private var error: String?

    var body: some View {
        ZStack {
            Color(uiColor: theme.background).ignoresSafeArea()
            if phase == "playing", let engine {
                GameCanvas(engine: engine, theme: theme).ignoresSafeArea().id(ObjectIdentifier(engine))
            } else {
                messageView
            }
            VStack {
                HStack {
                    Button(phase == "results" || phase == "failed" ? "Close" : "Quit") { Task { await quit() } }
                        .font(.system(size: 16, weight: .semibold)).foregroundStyle(Color.white.opacity(0.7))
                    Spacer()
                }
                .padding(.horizontal, 20)
                .padding(.top, 8)
                Spacer()
            }
        }
        .task(id: round) { await run() }
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear {
            engine?.stop()
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }

    private var messageView: some View {
        ScrollView {
            VStack(spacing: 16) {
                Spacer(minLength: 70)
                Text(title).font(.system(size: 30, weight: .heavy)).foregroundStyle(Color.white).multilineTextAlignment(.center)
                if phase == "countdown" || phase == "starting" {
                    Text(GameDesign.rules(kind)).font(.system(size: 17)).foregroundStyle(Color.white.opacity(0.8))
                        .multilineTextAlignment(.center).padding(.horizontal, 28)
                }
                if phase == "results" { resultsCard }
                if let error { Text(error).font(.footnote).foregroundStyle(.red).padding(.horizontal, 20) }
                Spacer(minLength: 40)
            }
        }
    }

    private var title: String {
        switch phase {
        case "starting": return TaskDesign.title(kind)
        case "countdown": return "\(count)"
        case "sending": return "Score \(score)"
        case "results": return "Score \(score)" + (score >= best && score > 0 ? " · best!" : "")
        case "failed": return "Round stopped"
        default: return ""
        }
    }

    private var resultsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            TaskResultRows(measures: GameRunView.shown(kind), row: status)
            if status["valid"] as? Bool == false {
                Muted(text: "Not enough usable items to count this round's measures.")
            }
            Muted(text: BehaviorTaskRunView.eegLine(status, start["with_eeg"] as? Bool ?? false))
            Button {
                round += 1
            } label: {
                Text("Play again").font(.system(size: 16, weight: .bold)).frame(maxWidth: .infinity).padding(.vertical, 12)
                    .background(Theme.accent, in: RoundedRectangle(cornerRadius: 12)).foregroundStyle(.white)
            }
            .buttonStyle(.plain)
        }
        .padding(16)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 12))
        .padding(.horizontal, 16)
    }

    /// the round's headline measures (behaviour; the EEG ones when scored)
    static func shown(_ kind: String) -> [TaskMeasure] {
        let keys: [String] = kind == "freeze" ? ["ssrt", "go_rt", "rt_sd", "p_respond", "ern", "rewp"]
            : ["rt_median", "rt_sd", "error_rate", "commission_rate", "pes", "ern", "rewp"]
        return TaskMeasure.list(kind).filter { keys.contains($0.key) }
    }

    private func quit() async {
        let open = phase != "results" && phase != "failed"
        if open { phase = "failed" }
        engine?.stop()
        if open, let id = start["id"] {
            let body: [String: Any] = ["p_id": id]
            _ = try? await API(creds: store.creds).rpc("app_eeg_task_cancel", json: body)
        }
        close()
    }

    private func run() async {
        phase = "starting"
        error = nil
        status = [:]
        score = 0
        let api = API(creds: store.creds)
        await loadBest(api)
        do {
            let body: [String: Any] = ["p_kind": kind, "p_no_eeg": false]
            let d = try await api.rpc("app_eeg_task_start", json: body)
            start = (try JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
        } catch {
            self.error = APIError.describe(error)
            phase = "failed"
            return
        }
        if let e = start["error"] as? String {
            error = e
            phase = "failed"
            return
        }
        clock = await DBClock.measure(api, n: 6)
        if start["with_eeg"] as? Bool == true { await waitForPC(api) }
        phase = "countdown"
        for i in stride(from: 3, through: 1, by: -1) {
            count = i
            try? await Task.sleep(for: .seconds(1))
            if phase == "failed" { return }
        }
        let specs = GameDesign.specs(kind: kind, seed: EEGView.int(start["seed"]))
        let e = GameEngine(kind: kind, specs: specs)
        let logs: [TaskTrialLog] = await withCheckedContinuation { cont in
            e.onFinish = { l, _ in cont.resume(returning: l) }
            engine = e
            phase = "playing"
        }
        score = e.score
        engine = nil
        if phase == "failed" { return }
        await submit(api, logs)
    }

    private func loadBest(_ api: API) async {
        if let d = try? await api.rpc("app_game_stats"),
           let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
           let g = (o["games"] as? [String: Any])?[kind] as? [String: Any] {
            best = EEGView.int(g["best"])
        }
    }

    private func waitForPC(_ api: API) async {
        let id = EEGView.int(start["id"])
        for _ in 0..<8 {
            if let d = try? await api.rpc("app_eeg_task_status", json: ["p_id": id]),
               let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
               (o["eeg_status"] as? String) == "recording" { return }
            try? await Task.sleep(for: .milliseconds(600))
        }
    }

    private func submit(_ api: API, _ logs: [TaskTrialLog]) async {
        phase = "sending"
        var c = clock ?? DBClock()
        var info: [String: Any] = ["offset_s": c.offset, "rtt_ms": c.rtt * 1000, "media_to_wall_s": c.mediaToWall]
        if let end = await DBClock.measure(api, n: 4) {
            info["offset_end_s"] = end.offset
            info["rtt_end_ms"] = end.rtt * 1000
            if end.rtt < c.rtt { c = end }
        }
        info["used_rtt_ms"] = c.rtt * 1000
        info["frame_misses"] = logs.filter { $0.onsetLate }.count
        let trials: [[String: Any]] = logs.map { $0.json(c) }
        let body: [String: Any] = ["p_id": EEGView.int(start["id"]), "p_trials": trials, "p_clock": info,
                                   "p_design": GameDesign.design(kind, theme: theme.id, score: score)]
        do {
            let d = try await api.rpc("app_eeg_task_submit", json: body)
            status = (try JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
            phase = "results"
            await pollEEG(api)
        } catch {
            self.error = APIError.describe(error)
            phase = "failed"
        }
    }

    private func pollEEG(_ api: API) async {
        guard start["with_eeg"] as? Bool == true else { return }
        let id = EEGView.int(start["id"])
        for _ in 0..<40 {
            let s = status["eeg_status"] as? String ?? ""
            if s == "done" || s == "failed" || s == "none" { return }
            try? await Task.sleep(for: .seconds(2))
            if let d = try? await api.rpc("app_eeg_task_status", json: ["p_id": id]),
               let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
                status = o
            }
        }
    }
}
