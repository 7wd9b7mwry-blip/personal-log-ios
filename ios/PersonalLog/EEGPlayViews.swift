import SwiftUI
import WebKit
import UIKit
import QuartzCore

/// EEG play, part 1 (EEG > More from the headband > Fun lab; analysis/eeg_play.py; migration 20261213050500_eeg_play):
///   Trailer test    ~5 trailers from my movie recommendations, 20 s of rest before each; the PC's receiver scores each
///                   trailer against its rest (engagement, zoning out, blinks, heart rate, fidgeting) plus the
///                   recommender's own score, the app shows which I'll want to watch, then I rate them (the labels a
///                   per-person model learns from). Held-out accuracy vs the recommender alone on the setup screen.
///   Coffee vs decaf a blinded, balanced N-of-1: the database draws the order, a helper prepares cup #N from a hidden
///                   list, I log each cup + a guess (+ an optional 60-s reaction test); unblinded: the effect on my EEG
///                   30-180 min later with 95 % CIs, and whether I could tell.
/// Part 2 (EEGPlayGames.swift): the Zen challenge and the Scare meter.
/// RPCs: app_eeg_trailer_start / _status / _mark / _rate / _end / _overview, app_eeg_coffee_start / _helper / _cup /
/// _check / _status / _unblind / _abandon, app_eeg_clock.
enum Play {
    static func call(_ creds: Credentials, _ name: String, _ args: [String: Any] = [:]) async -> [String: Any] {
        do {
            let d = try await API(creds: creds).rpc(name, json: args)
            return FunClock.json(d)
        } catch {
            return ["error": APIError.describe(error)]
        }
    }

    static func pct(_ v: Double?) -> String {
        guard let v else { return "-" }
        return String(format: "%.0f%%", v * 100)
    }

    /// "9 of 12 right (75%, 47–91%)"
    static func record(_ k: Int, _ n: Int, lo: Double?, hi: Double?) -> String {
        guard n > 0 else { return "none yet" }
        var s = "\(k) of \(n) right (" + pct(Double(k) / Double(n))
        if let lo, let hi { s += String(format: ", %.0f–%.0f%%", lo * 100, hi * 100) }
        return s + ")"
    }

    static func signed(_ v: Double?, _ f: String = "%+.1f") -> String {
        guard let v else { return "-" }
        return String(format: f, v)
    }
}

struct BigButton: View {
    let title: String
    var color: Color = Theme.accent
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity).padding(.vertical, 12)
                .background(color, in: RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - trailer test

struct TrailerTestView: View {
    @EnvironmentObject var store: Store
    @State private var data: [String: Any] = [:]
    @State private var count = "5"
    @State private var playing = false
    @State private var error: String?

    var body: some View {
        ZStack {
            Theme.page.ignoresSafeArea()
            ScrollView {
                LazyVStack(spacing: 14) {
                    if let error { Text(error).font(.footnote).foregroundStyle(.red) }
                    playCard
                    TrailerModelCard(model: data["model"] as? [String: Any] ?? [:], live: data["live"] as? [String: Any] ?? [:],
                                     labels: EEGView.int(data["labels"]), lab: data["lab"] as? String ?? "off")
                    TrailerHistoryCard(sessions: data["sessions"] as? [[String: Any]] ?? [])
                }
                .reportPage(pdf: nil)
            }
            .refreshable { await load() }
        }
        .navigationTitle("Trailer test")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .fullScreenCover(isPresented: $playing, onDismiss: { Task { await load() } }) {
            OpticsGate(what: "trailer test", cancel: { playing = false }) {
                TrailerPlayView(count: Int(count) ?? 5) { playing = false }
            }
        }
    }

    private var playCard: some View {
        Card(title: "Play", intro: "Trailers from your movie recommendations, each after 20 s of rest. Your brain, heart, blinks and stillness are read while they play; the app then calls which ones you'll want to watch before you say.") {
            PickerRow(label: "Trailers", selection: $count, options: [("3", "3"), ("5", "5"), ("7", "7")])
            BigButton(title: "Start") { playing = true }.padding(.top, 8)
            Muted(text: "Sound on, phone propped up, sit still. \(EEGView.int(data["cached"])) trailers are ready to go.").padding(.top, 6)
            if data["streaming"] as? Bool == false {
                Muted(text: "The headband isn't streaming right now: put it on and wait for the live signal.").padding(.top, 4)
            }
        }
    }

    private func load() async {
        let d = await Play.call(store.creds, "app_eeg_trailer_overview")
        error = d["error"] as? String
        if error == nil { data = d }
    }
}

struct TrailerModelCard: View {
    let model: [String: Any]
    let live: [String: Any]
    let labels: Int
    let lab: String

    private var cv: [String: Any] { model["cv"] as? [String: Any] ?? [:] }

    var body: some View {
        Card(title: "How good is it?", intro: "Each rated trailer judged by a model trained without it (and without its test), next to the recommender's own score alone.") {
            Text(cvLine).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text)
            if let b = baseLine { Muted(text: b).padding(.top, 2) }
            Text(liveLine).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text).padding(.top, 8)
            Muted(text: "Live calls are made before you rate: a real test.")
            tells
            Muted(text: labLine).padding(.top, 8)
        }
    }

    private var cvLine: String {
        guard EEGView.num(cv["acc"]) != nil else {
            return labels == 0 ? "No rated trailers yet: calls are a best guess (the recommender's score plus the research's direction for each signal)."
                : "\(labels) rated trailers: it tests itself from 6 with 2 liked and 2 not; calls stay a best guess until 12 with 4 of each."
        }
        var s = "Held out: " + Play.record(EEGView.int(cv["correct"]), EEGView.int(cv["n_cv"]), lo: EEGView.num(cv["lo"]), hi: EEGView.num(cv["hi"]))
        if let a = EEGView.num(cv["auc"]) { s += String(format: " · AUC %.2f", a) }
        return s
    }

    private var baseLine: String? {
        guard let mo = cv["model_only"] as? [String: Any], let a = EEGView.num(mo["acc"]) else { return nil }
        var s = "The recommender's score alone: " + Play.pct(a)
        if let u = EEGView.num(mo["auc"]) { s += String(format: ", AUC %.2f", u) }
        if let m = EEGView.num(cv["majority"]) { s += " · always the commoner answer: " + Play.pct(m) }
        if let f = cv["folds"] as? String { s += " · " + f }
        return s
    }

    private var liveLine: String {
        let n = EEGView.int(live["n"])
        guard n > 0 else { return "Live record: none yet." }
        var s = "Live: " + Play.record(EEGView.int(live["right"]), n, lo: EEGView.num(live["lo"]), hi: EEGView.num(live["hi"]))
        let rn = EEGView.int(live["rec_n"])
        if rn > 0 { s += " · recommender alone \(EEGView.int(live["rec_right"])) of \(rn)" }
        return s
    }

    static func tellLine(_ e: [String: Any]) -> String {
        let text: String = e["text"] as? String ?? ""
        let d: Double = EEGView.num(e["d"]) ?? 0
        return text + String(format: " (d = %+.1f)", d)
    }

    private var labLine: String {
        let helps = model["helps"] as? Bool ?? false
        if lab != "on" { return "Feeding the movie recommender: off (Labs: Trailer reactions in the movie recommender)." }
        return helps ? "Feeding the movie recommender: on, and the EEG beats the recommender alone."
            : "Feeding the movie recommender: on in Labs, held back until the EEG beats the recommender alone."
    }

    @ViewBuilder
    private var tells: some View {
        let t = model["tells"] as? [[String: Any]] ?? []
        if !t.isEmpty {
            Text("What gives your interest away").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.sub).padding(.top, 10)
            ForEach(Array(t.enumerated()), id: \.offset) { _, e in
                Muted(text: TrailerModelCard.tellLine(e))
            }
        }
    }
}

struct TrailerHistoryCard: View {
    let sessions: [[String: Any]]

    var body: some View {
        Card(title: "Past tests") {
            if sessions.isEmpty { Muted(text: "No tests yet.") }
            ForEach(Array(sessions.prefix(10).enumerated()), id: \.offset) { _, s in
                VStack(alignment: .leading, spacing: 2) {
                    Text(EEGView.when(s["at"] as? String)).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.sub)
                    ForEach(Array((s["items"] as? [[String: Any]] ?? []).enumerated()), id: \.offset) { _, i in
                        Muted(text: TrailerHistoryCard.line(i))
                    }
                }
                .padding(.vertical, 6)
            }
        }
    }

    static func line(_ i: [String: Any]) -> String {
        var s: String = i["name"] as? String ?? "?"
        if let p = EEGView.num(i["p_like"]) { s += " · called " + Play.pct(p) }
        if let r = i["rating"] as? NSNumber { s += " · rated \(r.intValue)/5" }
        if (i["status"] as? String) == "skipped" { s += " · skipped" }
        return s
    }
}

/// The YouTube IFrame player in a web view; state changes (1 playing, 0 ended, 2 paused, 3 buffering) and errors come
/// back through `onEvent`.
struct YouTubePlayer: UIViewRepresentable {
    let videoId: String
    let onEvent: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onEvent) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.userContentController.add(context.coordinator, name: "yt")
        let web = WKWebView(frame: .zero, configuration: config)
        web.isOpaque = false
        web.backgroundColor = .black
        web.scrollView.isScrollEnabled = false
        web.loadHTMLString(YouTubePlayer.html(videoId), baseURL: URL(string: "https://personallog.app"))
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {}

    static func dismantleUIView(_ web: WKWebView, coordinator: Coordinator) {
        web.configuration.userContentController.removeScriptMessageHandler(forName: "yt")
        web.loadHTMLString("", baseURL: nil)
    }

    private static let validVideoIdChars = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_-"
    )

    static func isValidVideoId(_ id: String) -> Bool {
        id.count == 11 && id.unicodeScalars.allSatisfy { validVideoIdChars.contains($0) }
    }

    static func html(_ id: String) -> String {
        guard isValidVideoId(id) else {
            return "<!doctype html><html><body style=\"margin:0;background:#000\"></body></html>"
        }
        return """
        <!doctype html><html><head><meta name="viewport" content="width=device-width,initial-scale=1">
        <style>html,body{margin:0;background:#000;height:100%;overflow:hidden}#p{width:100%;height:100%}</style></head>
        <body><div id="p"></div><script src="https://www.youtube.com/iframe_api"></script><script>
        function send(m){try{window.webkit.messageHandlers.yt.postMessage(String(m));}catch(e){}}
        function onYouTubeIframeAPIReady(){new YT.Player('p',{width:'100%',height:'100%',videoId:'\(id)',
        playerVars:{autoplay:1,playsinline:1,controls:0,rel:0,modestbranding:1,fs:0,origin:'https://personallog.app'},
        events:{onReady:function(e){e.target.playVideo();send('ready');},onStateChange:function(e){send(e.data);},
        onError:function(e){send('error:'+e.data);}}});}
        </script></body></html>
        """
    }

    final class Coordinator: NSObject, WKScriptMessageHandler {
        let onEvent: (String) -> Void
        init(_ f: @escaping (String) -> Void) { onEvent = f }

        func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
            let s = "\(message.body)"
            DispatchQueue.main.async { self.onEvent(s) }
        }
    }
}

struct TrailerPlayView: View {
    let count: Int
    let close: () -> Void
    @EnvironmentObject var store: Store
    @State private var phase = "loading"          // loading | rest | play | scoring | results | error
    @State private var note: String?
    @State private var sid = 0
    @State private var items: [[String: Any]] = []
    @State private var queue: [[String: Any]] = []
    @State private var idx = 0
    @State private var clock: DBClock?
    @State private var restLeft = 20
    @State private var playStart: Double?
    @State private var ended = false
    @State private var failed = false
    @State private var ratings: [Int: Int] = [:]
    @State private var model: [String: Any] = [:]

    static let restS = 20
    static let capS = 150.0

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            content
        }
        .task { await run() }
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
    }

    @ViewBuilder
    private var content: some View {
        switch phase {
        case "rest": restView
        case "play": playView
        case "results": TrailerResultsView(items: items, model: model, ratings: ratings, rate: rate, done: finish)
        default: statusView
        }
    }

    private var statusView: some View {
        VStack(spacing: 16) {
            if phase != "error" { ProgressView().tint(.white) }
            Text(statusText).font(.system(size: 17, weight: .semibold)).foregroundStyle(.white).multilineTextAlignment(.center)
            if let note { Text(note).font(.system(size: 14)).foregroundStyle(.white.opacity(0.7)).multilineTextAlignment(.center) }
            Button("Close") { finish() }.foregroundStyle(.white.opacity(0.8)).padding(.top, 12)
        }
        .padding(24)
    }

    private var statusText: String {
        switch phase {
        case "loading": return "Picking trailers from your recommendations…"
        case "scoring": return "Reading your reactions…"
        default: return "Something went wrong"
        }
    }

    private var restView: some View {
        VStack(spacing: 24) {
            Text("Trailer \(idx + 1) of \(queue.count)").font(.system(size: 15, weight: .semibold)).foregroundStyle(.white.opacity(0.6))
            Circle().fill(Color.white.opacity(0.85)).frame(width: 12, height: 12)
            Text("Relax and look at the dot · \(restLeft) s").font(.system(size: 15)).foregroundStyle(.white.opacity(0.7))
        }
    }

    private var playView: some View {
        VStack(spacing: 10) {
            if let v = queue[safe: idx]?["video_id"] as? String {
                YouTubePlayer(videoId: v) { ev in onPlayer(ev) }
                    .aspectRatio(16 / 9, contentMode: .fit)
            }
            HStack {
                Text(playStart == nil ? "Loading the trailer…" : "Watching · sit still").font(.system(size: 13)).foregroundStyle(.white.opacity(0.6))
                Spacer()
                Button("Next") { ended = true }.foregroundStyle(.white)
            }
            .padding(.horizontal, 16)
        }
    }

    private func dbNow() -> Double {
        guard let clock else { return Date().timeIntervalSince1970 }
        return clock.epoch(CACurrentMediaTime())
    }

    private func onPlayer(_ ev: String) {
        if ev == "1" && playStart == nil { playStart = dbNow() }
        if ev == "0" { ended = true }
        if ev.hasPrefix("error") { failed = true; ended = true }
    }

    private func run() async {
        let started = await Play.call(store.creds, "app_eeg_trailer_start", ["p_n": count])
        if let e = started["error"] as? String { note = e; phase = "error"; return }
        sid = EEGView.int(started["id"])
        var st = started
        var waited = 0
        while (st["status"] as? String) == "resolving" && waited < 60 && !Task.isCancelled {
            try? await Task.sleep(for: .seconds(2))
            waited += 2
            st = await Play.call(store.creds, "app_eeg_trailer_status", ["p_id": sid])
        }
        let status = st["status"] as? String ?? ""
        if status == "failed" || status == "resolving" {
            note = (st["note"] as? String) ?? "The PC didn't find the trailers (is the receiver running?)."
            phase = "error"
            return
        }
        items = st["items"] as? [[String: Any]] ?? []
        queue = items.filter { ($0["video_id"] as? String) != nil }
        clock = await DBClock.measure(API(creds: store.creds))
        for i in queue.indices {
            if Task.isCancelled { return }
            idx = i
            await playOne(queue[i])
        }
        phase = "scoring"
        await waitForScores()
        phase = "results"
    }

    private func playOne(_ item: [String: Any]) async {
        playStart = nil
        ended = false
        failed = false
        phase = "rest"
        let restStart = dbNow()
        restLeft = TrailerPlayView.restS
        while restLeft > 0 && !Task.isCancelled {
            try? await Task.sleep(for: .seconds(1))
            restLeft -= 1
        }
        phase = "play"
        let shown = Date()
        while !ended && !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(250))
            if playStart == nil && Date().timeIntervalSince(shown) > 25 { failed = true; break }
            if let p = playStart, dbNow() - p > TrailerPlayView.capS { break }
        }
        guard let p = playStart, !failed || dbNow() - p > 20 else { return }   // never played: left unmarked (skipped)
        let payload: [String: Any] = ["p_item": EEGView.int(item["id"]), "p_rest_start": restStart, "p_play_start": p,
                                   "p_play_end": dbNow(), "p_watch": ["ended": ended && !failed, "error": failed]]
        _ = await Play.call(store.creds, "app_eeg_trailer_mark", payload)
    }

    private func waitForScores() async {
        var tries = 0
        while tries < 45 && !Task.isCancelled {
            let st = await Play.call(store.creds, "app_eeg_trailer_status", ["p_id": sid])
            items = st["items"] as? [[String: Any]] ?? items
            model = st["model"] as? [String: Any] ?? model
            let pending = items.filter { ($0["status"] as? String) == "submitted" }
            if pending.isEmpty { return }
            tries += 1
            try? await Task.sleep(for: .seconds(2))
        }
    }

    private func rate(_ id: Int, _ r: Int) {
        ratings[id] = r
        Task {
            let st = await Play.call(store.creds, "app_eeg_trailer_rate", ["p_item": id, "p_rating": r])
            if let it = st["items"] as? [[String: Any]] { items = it }
        }
    }

    private func finish() {
        let id = sid
        let creds = store.creds
        Task { if id > 0 { _ = await Play.call(creds, "app_eeg_trailer_end", ["p_id": id]) } }
        close()
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}

struct TrailerResultsView: View {
    let items: [[String: Any]]
    let model: [String: Any]
    let ratings: [Int: Int]
    let rate: (Int, Int) -> Void
    let done: () -> Void

    private var shown: [[String: Any]] { items.filter { $0["p_like"] != nil || ($0["status"] as? String) == "failed" || ($0["status"] as? String) == "no_eeg" } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("My calls").font(.system(size: 24, weight: .bold)).foregroundStyle(.white)
                Text("Now say how much you want to watch each one. Every rating teaches the model your tells.")
                    .font(.system(size: 14)).foregroundStyle(.white.opacity(0.7))
                if shown.isEmpty {
                    Text("No trailer got scored (the receiver didn't answer in time). Rate them anyway: the reactions score later.")
                        .font(.system(size: 14)).foregroundStyle(.white.opacity(0.7))
                }
                ForEach(Array(items.enumerated()), id: \.offset) { _, it in
                    TrailerCallRow(item: it, rating: ratings[EEGView.int(it["id"])] ?? (it["rating"] as? NSNumber)?.intValue) { r in
                        rate(EEGView.int(it["id"]), r)
                    }
                }
                Button(action: done) {
                    Text("Done").font(.system(size: 16, weight: .bold)).frame(maxWidth: .infinity).padding(.vertical, 12)
                        .background(Color.white, in: RoundedRectangle(cornerRadius: 10)).foregroundStyle(.black)
                }
                .buttonStyle(.plain)
                .padding(.top, 8)
            }
            .padding(20)
        }
    }
}

struct TrailerCallRow: View {
    let item: [String: Any]
    let rating: Int?
    let onRate: (Int) -> Void

    static let labels = ["No way", "Meh", "Maybe", "Want to", "Must see"]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 12) {
                poster
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.system(size: 16, weight: .semibold)).foregroundStyle(.white)
                    Text(callText).font(.system(size: 14, weight: .semibold)).foregroundStyle(callColor)
                    ForEach(Array(drivers.enumerated()), id: \.offset) { _, d in
                        Text("· " + d).font(.system(size: 12)).foregroundStyle(.white.opacity(0.65))
                    }
                }
            }
            HStack(spacing: 6) {
                ForEach(1...5, id: \.self) { r in
                    Button { onRate(r) } label: {
                        Text(TrailerCallRow.labels[r - 1])
                            .font(.system(size: 11, weight: .semibold))
                            .frame(maxWidth: .infinity).padding(.vertical, 8)
                            .background(rating == r ? Color.white : Color.white.opacity(0.12), in: Capsule())
                            .foregroundStyle(rating == r ? Color.black : Color.white)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(12)
        .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
    }

    private var title: String {
        let n = item["name"] as? String ?? "?"
        guard let y = item["year"] as? String else { return n }
        return "\(n) (\(y))"
    }

    @ViewBuilder
    private var poster: some View {
        if let s = item["poster"] as? String, let u = URL(string: s) {
            AsyncImage(url: u) { img in img.resizable().scaledToFill() } placeholder: { Color.white.opacity(0.1) }
                .frame(width: 54, height: 80).clipShape(RoundedRectangle(cornerRadius: 6))
        }
    }

    private var callText: String {
        guard let p = EEGView.num(item["p_like"]) else {
            switch item["status"] as? String {
            case "failed": return "No call: " + (item["error"] as? String ?? "scoring failed")
            case "no_eeg": return "No call: the headband wasn't streaming"
            case "skipped", "waiting": return "Didn't play"
            default: return "Still reading…"
            }
        }
        let label = item["label"] as? String ?? "best guess"
        let verdict = p >= 0.5 ? "you'll want it" : "you'll pass"
        return Play.pct(p) + " · " + verdict + " · " + label
    }

    private var callColor: Color {
        guard let p = EEGView.num(item["p_like"]) else { return .white.opacity(0.6) }
        return p >= 0.5 ? Color.green : Color.orange
    }

    private var drivers: [String] {
        (item["drivers"] as? [[String: Any]] ?? []).prefix(3).compactMap { $0["text"] as? String }
    }
}

// MARK: - coffee vs decaf

struct CoffeeExperimentView: View {
    @EnvironmentObject var store: Store
    @State private var data: [String: Any] = [:]
    @State private var error: String?
    @State private var cups = "14"
    @State private var helper = ""
    @State private var dose = ""
    @State private var showHelper = false
    @State private var cupNo = 1
    @State private var drankAt = Date()
    @State private var guess = ""
    @State private var conf = "2"
    @State private var reactionCup: Int?
    @State private var confirmUnblind = false
    @State private var confirmAbandon = false

    private var exp: [String: Any]? { data["experiment"] as? [String: Any] }
    private var active: Bool { (exp?["status"] as? String) == "active" }
    private var cupRows: [[String: Any]] { data["cups"] as? [[String: Any]] ?? [] }
    private var nCups: Int { max(EEGView.int(exp?["n_cups"]), 1) }

    var body: some View {
        ZStack {
            Theme.page.ignoresSafeArea()
            ScrollView {
                LazyVStack(spacing: 14) {
                    if let error { Text(error).font(.footnote).foregroundStyle(.red) }
                    if active {
                        progressCard
                        logCard
                        CoffeeCupsCard(cups: cupRows, windowTo: EEGView.int(exp?["window_to_min"])) { reactionCup = $0 }
                        endCard
                    } else {
                        if let r = data["results"] as? [String: Any], (r["blinded"] as? Bool) == false {
                            CoffeeResultsCard(results: r)
                        }
                        setupCard
                    }
                }
                .reportPage(pdf: nil)
            }
            .refreshable { await load() }
        }
        .navigationTitle("Coffee vs decaf")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .fullScreenCover(isPresented: $showHelper) {
            CoffeeHelperView(id: EEGView.int(exp?["id"])) { showHelper = false }
        }
        .sheet(item: Binding(get: { reactionCup.map { CupID(n: $0) } }, set: { reactionCup = $0?.n })) { c in
            ReactionTestView { result in
                reactionCup = nil
                Task { await saveCheck(c.n, result) }
            }
        }
        .confirmationDialog("Unblind now?", isPresented: $confirmUnblind, titleVisibility: .visible) {
            Button("Unblind") { Task { await act("app_eeg_coffee_unblind") } }
        } message: {
            Text(unblindWarning)
        }
        .confirmationDialog("Abandon this experiment?", isPresented: $confirmAbandon, titleVisibility: .visible) {
            Button("Abandon", role: .destructive) { Task { await act("app_eeg_coffee_abandon") } }
        }
    }

    private var setupCard: some View {
        Card(title: "New experiment", intro: "Half the cups are regular, half decaf, in a shuffled order only your helper sees. Same mug, same amount, same time of day; the helper never says which. Wear the headband for the 3 hours after each cup. At the end you unblind and see what caffeine really does to your brain, and whether you could tell.") {
            PickerRow(label: "Cups (one a day)", selection: $cups, options: [("10", "10"), ("14", "14"), ("20", "20")])
            TextField("Helper's name", text: $helper).textFieldStyle(.roundedBorder).padding(.top, 6)
            TextField("The cup (e.g. 1 mug drip, 12 oz)", text: $dose).textFieldStyle(.roundedBorder).padding(.top, 6)
            BigButton(title: "Draw the schedule") { Task { await start() } }.padding(.top, 10)
            Muted(text: "7 vs 7 cups find a 12-point focus change about half the time (simulated, day-to-day SD 10); 10 vs 10 about two thirds.").padding(.top, 6)
        }
    }

    private var progressCard: some View {
        let logged = cupRows.count
        let withEEG = cupRows.filter { ($0["enough"] as? Bool) == true }.count
        let helperName: String = exp?["helper"] as? String ?? "-"
        let cup: String = exp?["dose"] as? String ?? "same cup each day"
        return Card(title: "Blinded experiment", intro: "Helper: " + helperName + " · " + cup) {
            ProgressView(value: Double(logged), total: Double(nCups)).tint(Theme.accent)
            Muted(text: "\(logged) of \(nCups) cups logged · \(withEEG) with enough clean EEG (5+ min in the 30–180 min after)").padding(.top, 4)
            Button { showHelper = true } label: {
                Label("Helper's screen (hidden list)", systemImage: "eye.slash")
                    .font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.accent)
            }
            .buttonStyle(.plain)
            .padding(.top, 8)
        }
    }

    private var logCard: some View {
        Card(title: "Log a cup", intro: "Log it when you drink it, then make your guess.") {
            Stepper("Cup #\(cupNo)", value: $cupNo, in: 1...nCups).font(.system(size: 14))
            DatePicker("Drank at", selection: $drankAt).font(.system(size: 14))
            HStack(spacing: 8) {
                guessButton("caf", "Regular")
                guessButton("decaf", "Decaf")
            }
            .padding(.top, 6)
            PickerRow(label: "How sure", selection: $conf, options: [("1", "Unsure"), ("2", "Fairly sure"), ("3", "Sure")])
            BigButton(title: "Save cup #\(cupNo)") { Task { await saveCup() } }.padding(.top, 8)
        }
    }

    private func guessButton(_ tag: String, _ title: String) -> some View {
        Button { guess = tag } label: {
            Text(title).font(.system(size: 14, weight: .semibold))
                .frame(maxWidth: .infinity).padding(.vertical, 10)
                .background(guess == tag ? Theme.accent : Theme.line, in: RoundedRectangle(cornerRadius: 8))
                .foregroundStyle(guess == tag ? Color.white : Theme.text)
        }
        .buttonStyle(.plain)
    }

    private var endCard: some View {
        Card(title: "Finish") {
            BigButton(title: "Unblind and see the result", color: Theme.good) { confirmUnblind = true }
            Button("Abandon the experiment") { confirmAbandon = true }
                .font(.system(size: 13)).foregroundStyle(.red).padding(.top, 10)
        }
    }

    private var unblindWarning: String {
        let logged = cupRows.count
        let open = cupRows.filter { ($0["window_done"] as? Bool) == false }.count
        var s = "\(logged) of \(nCups) cups logged."
        if logged < nCups { s += " Unblinding early ends the blinding for the rest." }
        if open > 0 { s += " \(open) cup's 3-hour window is still open." }
        return s
    }

    private func nextCup() -> Int {
        let done = Set(cupRows.map { EEGView.int($0["cup"]) })
        return (1...nCups).first { !done.contains($0) } ?? nCups
    }

    private func load() async {
        let d = await Play.call(store.creds, "app_eeg_coffee_status")
        error = d["error"] as? String
        if error == nil {
            data = d
            cupNo = nextCup()
        }
    }

    private func start() async {
        let d = await Play.call(store.creds, "app_eeg_coffee_start", ["p_cups": Int(cups) ?? 14, "p_helper": helper, "p_dose": dose])
        error = d["error"] as? String
        if error == nil { data = d; cupNo = 1; showHelper = true }
    }

    private func saveCup() async {
        var payload: [String: Any] = ["p_id": EEGView.int(exp?["id"]), "p_cup": cupNo,
                                   "p_drank_at": ISO8601DateFormatter().string(from: drankAt), "p_conf": Int(conf) ?? 2]
        if !guess.isEmpty { payload["p_guess"] = guess }
        let d = await Play.call(store.creds, "app_eeg_coffee_cup", payload)
        error = d["error"] as? String
        if error == nil {
            data = d
            guess = ""
            drankAt = Date()
            cupNo = nextCup()
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        }
    }

    private func saveCheck(_ cup: Int, _ result: [String: Any]) async {
        let d = await Play.call(store.creds, "app_eeg_coffee_check", ["p_id": EEGView.int(exp?["id"]), "p_cup": cup, "p_check": result])
        error = d["error"] as? String
        if error == nil { data = d }
    }

    private func act(_ fn: String) async {
        let d = await Play.call(store.creds, fn, ["p_id": EEGView.int(exp?["id"])])
        error = d["error"] as? String
        if error == nil { data = d }
    }
}

struct CupID: Identifiable {
    let n: Int
    var id: Int { n }
}

struct CoffeeCupsCard: View {
    let cups: [[String: Any]]
    let windowTo: Int
    let onCheck: (Int) -> Void

    var body: some View {
        Card(title: "Cups", intro: "The EEG outcome is the clean awake minutes 30 min–\(windowTo / 60) h after each cup. The values stay hidden until you unblind.") {
            if cups.isEmpty { Muted(text: "No cups logged yet.") }
            ForEach(Array(cups.enumerated()), id: \.offset) { _, c in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Cup #\(EEGView.int(c["cup"])) · " + EEGView.when(c["drank_at"] as? String))
                            .font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text)
                        Muted(text: CoffeeCupsCard.line(c))
                    }
                    Spacer()
                    if (c["has_check"] as? Bool) != true {
                        Button("Reaction test") { onCheck(EEGView.int(c["cup"])) }
                            .font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.accent)
                    }
                }
                .padding(.vertical, 4)
            }
        }
    }

    static func line(_ c: [String: Any]) -> String {
        let g: String? = c["guess"] as? String
        var s = "Guess: " + (g == nil ? "none" : (g == "caf" ? "regular" : "decaf"))
        let n = EEGView.int(c["n_clean"])
        if (c["enough"] as? Bool) == true {
            s += " · EEG ✓ \(n / 2) clean min"
        } else if (c["window_done"] as? Bool) == true {
            s += n > 0 ? " · only \(n / 2) clean min (5 needed)" : " · no EEG in the window"
        } else {
            s += " · window open, \(n / 2) clean min so far"
        }
        if (c["has_check"] as? Bool) == true { s += " · reaction test ✓" }
        return s
    }
}

/// The helper's screen: the hidden list behind a press-and-hold.
struct CoffeeHelperView: View {
    let id: Int
    let close: () -> Void
    @EnvironmentObject var store: Store
    @State private var data: [String: Any] = [:]
    @State private var revealed = false

    var body: some View {
        ZStack {
            Color(red: 0.12, green: 0.09, blue: 0.07).ignoresSafeArea()
            VStack(spacing: 16) {
                Text("For the helper only").font(.system(size: 22, weight: .bold)).foregroundStyle(.white)
                if revealed {
                    list
                } else {
                    Text("Hand the phone to your helper. Helper: press and hold the cup to see which cups are regular and which decaf.")
                        .font(.system(size: 15)).foregroundStyle(.white.opacity(0.75)).multilineTextAlignment(.center)
                    Image(systemName: "cup.and.saucer.fill").font(.system(size: 72)).foregroundStyle(.white.opacity(0.85))
                        .padding(30)
                        .onLongPressGesture(minimumDuration: 1.2) { Task { await reveal() } }
                }
                Button(revealed ? "Hide the list and hand back" : "Close") { close() }
                    .font(.system(size: 16, weight: .semibold)).foregroundStyle(.white).padding(.top, 8)
            }
            .padding(20)
        }
    }

    private var list: some View {
        let sched = data["schedule"] as? [[String: Any]] ?? []
        let logged = Set((data["logged"] as? [Any] ?? []).compactMap { ($0 as? NSNumber)?.intValue })
        return ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                Text("Make each cup look and taste the same; never say which. Next up: the first cup without a tick.")
                    .font(.system(size: 13)).foregroundStyle(.white.opacity(0.7))
                ForEach(Array(sched.enumerated()), id: \.offset) { _, s in
                    HelperCupRow(cup: EEGView.int(s["cup"]), regular: (s["arm"] as? String) == "caf",
                                 done: logged.contains(EEGView.int(s["cup"])))
                }
            }
        }
    }

    private func reveal() async {
        data = await Play.call(store.creds, "app_eeg_coffee_helper", ["p_id": id])
        revealed = data["error"] == nil
    }
}

struct HelperCupRow: View {
    let cup: Int
    let regular: Bool
    let done: Bool

    var body: some View {
        HStack {
            Text("Cup #\(cup)").font(.system(size: 16, weight: .semibold)).foregroundStyle(.white)
            Spacer()
            Text(regular ? "REGULAR" : "DECAF")
                .font(.system(size: 15, weight: .heavy))
                .padding(.horizontal, 10).padding(.vertical, 4)
                .background(regular ? Color.brown : Color.green.opacity(0.7), in: Capsule())
                .foregroundStyle(.white)
            Image(systemName: done ? "checkmark.circle.fill" : "circle").foregroundStyle(.white.opacity(done ? 0.9 : 0.3))
        }
        .padding(.vertical, 4)
    }
}

struct CoffeeResultsCard: View {
    let results: [String: Any]

    private var outcomes: [[String: Any]] { results["outcomes"] as? [[String: Any]] ?? [] }

    var body: some View {
        Card(title: "Unblinded: caffeine vs decaf", intro: "Each outcome: regular-cup days minus decaf days (percentile points against your own baseline; heart rate in bpm; reaction time in ms), with the 95% interval. A clear difference is one whose interval stays off zero.") {
            ForEach(Array(outcomes.enumerated()), id: \.offset) { _, o in
                CoffeeOutcomeRow(o: o)
            }
            Text(guessLine).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text).padding(.top, 10)
            if let g = guessNote { Muted(text: g) }
            if let t = trialLine { Muted(text: t).padding(.top, 6) }
        }
    }

    private var guess: [String: Any] { results["guess"] as? [String: Any] ?? [:] }

    private var guessLine: String {
        let n = EEGView.int(guess["n"])
        guard n > 0 else { return "No guesses logged." }
        return "Your guesses: \(EEGView.int(guess["right"])) of \(n) right (" + Play.pct(Double(EEGView.int(guess["right"])) / Double(n)) + ")"
    }

    private var guessNote: String? {
        guard let p = EEGView.num(guess["p"]) else { return nil }
        if p < 0.05 {
            return String(format: "Better than coin flips (p = %.3f): you could tell, so expectation may be part of the effect.", p)
        }
        return String(format: "Within coin-flip luck (p = %.2f): the blinding held.", p)
    }

    private var trialLine: String? {
        guard let t = results["trial"] as? [String: Any], let cur = (t["current"] as? [[String: Any]])?.first,
              let p = EEGView.num(cur["p"]) else { return nil }
        return String(format: "Shared trial analysis (all unblinded experiments, randomization test): focus p = %.3f.", p)
    }
}

struct CoffeeOutcomeRow: View {
    let o: [String: Any]

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(o["name"] as? String ?? "").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text)
            Muted(text: line)
            if let lo = EEGView.num(o["lo"]), let hi = EEGView.num(o["hi"]) {
                CIBar(lo: lo, hi: hi, diff: EEGView.num(o["diff"]) ?? 0)
            }
        }
        .padding(.vertical, 6)
    }

    private var line: String {
        let na = EEGView.int(o["n_a"])
        let nb = EEGView.int(o["n_b"])
        guard let d = EEGView.num(o["diff"]) else { return "Not enough cups with data (regular \(na), decaf \(nb))." }
        var s = "Regular " + EEGView.fmt(o["mean_a"], "%.1f") + " vs decaf " + EEGView.fmt(o["mean_b"], "%.1f") + ": " + Play.signed(d)
        if let lo = EEGView.num(o["lo"]), let hi = EEGView.num(o["hi"]) {
            s += " (" + Play.signed(lo) + " to " + Play.signed(hi) + ")"
            s += (o["clears_zero"] as? Bool) == true ? " · clear difference" : " · no clear difference"
        } else {
            s += " · best guess (2+ cups per arm needed for an interval)"
        }
        return s + " · \(na) vs \(nb) cups"
    }
}

/// A 95 % interval on a symmetric axis around zero.
struct CIBar: View {
    let lo: Double
    let hi: Double
    let diff: Double

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let span = max(abs(lo), abs(hi), 1) * 1.15
            let x0 = w / 2 + CGFloat(lo / span) * w / 2
            let x1 = w / 2 + CGFloat(hi / span) * w / 2
            let xd = w / 2 + CGFloat(diff / span) * w / 2
            ZStack(alignment: .topLeading) {
                Rectangle().fill(Theme.line).frame(width: w, height: 2).offset(y: 7)
                Rectangle().fill(Theme.muted).frame(width: 1, height: 16).offset(x: w / 2)
                Capsule().fill(Theme.accent.opacity(0.35)).frame(width: max(x1 - x0, 3), height: 8).offset(x: x0, y: 4)
                Circle().fill(Theme.accent).frame(width: 10, height: 10).offset(x: xd - 5, y: 3)
            }
        }
        .frame(height: 16)
    }
}

/// A 60-s simple reaction test: 12 targets after 1.5-4.5 s waits; median reaction time, lapses (> 500 ms), false starts.
struct ReactionTestView: View {
    let done: ([String: Any]) -> Void
    @State private var phase = "intro"        // intro | wait | go | done
    @State private var rts: [Double] = []
    @State private var falseStarts = 0
    @State private var shownAt: CFTimeInterval = 0
    @State private var token = 0

    static let n = 12

    var body: some View {
        ZStack {
            (phase == "go" ? Color.green : Color(white: 0.12)).ignoresSafeArea()
            VStack(spacing: 14) {
                Text(title).font(.system(size: 26, weight: .bold)).foregroundStyle(.white)
                Text(sub).font(.system(size: 15)).foregroundStyle(.white.opacity(0.75)).multilineTextAlignment(.center)
            }
            .padding(24)
        }
        .contentShape(Rectangle())
        .onTapGesture { tap() }
    }

    private var title: String {
        switch phase {
        case "intro": return "Reaction test"
        case "wait": return "Wait…"
        case "go": return "TAP!"
        default: return "Done"
        }
    }

    private var sub: String {
        switch phase {
        case "intro": return "Tap anywhere the moment the screen turns green. \(ReactionTestView.n) times, about a minute. Tap to start."
        case "done": return "Saving…"
        default: return "\(rts.count) of \(ReactionTestView.n)"
        }
    }

    private func tap() {
        switch phase {
        case "intro":
            next()
        case "wait":
            falseStarts += 1
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            next()
        case "go":
            rts.append((CACurrentMediaTime() - shownAt) * 1000)
            if rts.count >= ReactionTestView.n { finish() } else { next() }
        default:
            break
        }
    }

    private func next() {
        phase = "wait"
        token += 1
        let my = token
        let wait = Double.random(in: 1.5...4.5)
        Task {
            try? await Task.sleep(for: .seconds(wait))
            if my == token && phase == "wait" {
                phase = "go"
                shownAt = CACurrentMediaTime()
            }
        }
    }

    private func finish() {
        phase = "done"
        let s = rts.sorted()
        let median = s.isEmpty ? 0 : (s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2)
        let lapses = rts.filter { $0 > 500 }.count
        done(["median_rt_ms": (median * 10).rounded() / 10, "lapses": lapses, "false_starts": falseStarts,
              "n": rts.count, "rts": rts.map { ($0 * 10).rounded() / 10 }])
    }
}
