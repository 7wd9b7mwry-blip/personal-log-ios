import Charts
import SwiftUI

/// One play / watch session on one time axis (public.app_media_timeline), opened from a game / film / episode row of
/// the day replay. Lanes: scenes from the TV picture (class colours, Claude's label in wide blocks; tap for keyframes
/// and "Correct this"), progress (trophies, achievements, story-% steps, Stremio playheads), who played (your marks +
/// the inference, media.play_who), controller motion per minute, the EEG combined state and the EEG chapters (films:
/// the chapters are the main lane). Each lane scrubs on its own: drag along it to read what was there.
struct MediaTimelineView: View {
    @EnvironmentObject var store: Store
    let source: String
    let item: String
    let title: String
    let start: Date
    let end: Date
    @State private var raw: [String: Any] = [:]
    @State private var loaded = false
    @State private var error: String?
    @State private var picked: MTSpan?
    @State private var whoError: String?
    @State private var whoSkill: String?   // #842: loso:overall agreement from app_model_skill_history('media_who')
    @State private var moodSpan: MTSpan?   // the scene under the finger on the Environment / mood lane
    @State private var moodAt: Date?

    private var from: Date { MT.date(raw["start"]) ?? start }
    private var to: Date { MT.date(raw["end"]) ?? end }
    private var isGame: Bool { (raw["kind"] as? String ?? "game") == "game" }
    private var scenes: [MTSpan] { MT.spans(raw["scenes"], name: "class") }
    private var who: [MTSpan] { MT.spans(raw["who"], name: "who") }
    private var eeg: [MTSpan] { MT.spans(raw["eeg"], name: "state") }
    private var chapters: [MTSpan] { MT.spans(raw["chapters"], name: "label") }
    private var marks: [[String: Any]] { raw["marks"] as? [[String: Any]] ?? [] }
    /// boss attempts read from the HUD bars (media.timeline_attempts)
    private var attempts: [MTSpan] { MT.spans(raw["attempts"], name: "outcome") }
    private var controllers: [MTPoint] {
        var out: [MTPoint] = []
        for c in raw["controllers"] as? [[String: Any]] ?? [] {
            let name = c["name"] as? String ?? "Controller"
            for p in c["points"] as? [[Any]] ?? [] where p.count == 2 {
                if let t = MT.num(p[0]), let v = MT.num(p[1]) {
                    out.append(MTPoint(id: out.count, name: name, at: Date(timeIntervalSince1970: t), value: v))
                }
            }
        }
        return out
    }

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Text(raw["title"] as? String ?? title).font(.headline)
                    Text(rangeLine).font(.caption).foregroundStyle(.secondary)
                }
                MTAxis(from: from, to: to)
            }
            if !loaded {
                ProgressView()
            } else if let error {
                Text(error).font(.footnote).foregroundStyle(.red)
            } else {
                if isGame || !scenes.isEmpty { scenesSection }
                if scenes.contains(where: { $0.extra["setting"] != nil }) { moodSection }
                if !chapters.isEmpty { chaptersSection }
                if !marks.isEmpty { marksSection }
                whoSection
                if !controllers.isEmpty { controllerSection }
                if !eeg.isEmpty { eegSection }
            }
        }
        .navigationTitle("Session")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .refreshable { await load() }
        .sheet(item: $picked, onDismiss: { Task { await load() } }) { s in
            MTSceneSheet(s: s, source: source, item: item).environmentObject(store)
        }
    }

    private var rangeLine: String {
        let a = from.formatted(date: .abbreviated, time: .shortened)
        let b = to.formatted(date: .omitted, time: .shortened)
        return a + " – " + b + " · " + MT.dur(to.timeIntervalSince(from))
    }

    // MARK: lanes

    private var scenesSection: some View {
        Section {
            if scenes.isEmpty {
                Text("No scenes from the TV picture for this session (they are cut on the PC about 10 minutes after play stops).")
                    .font(.footnote).foregroundStyle(.secondary)
            } else {
                MTLane(spans: scenes, from: from, to: to, color: { MT.classColor($0.name) },
                       text: { $0.label ?? MT.className($0.name) },
                       caption: { s in MT.className(s.name) + ((s.extra["digest"] as? String).map { " · " + $0 }
                                                                ?? s.label.map { ": " + $0 } ?? "") },
                       onTap: { picked = $0 })
                MTLegend(items: MT.classOrder.filter { c in scenes.contains { $0.name == c } }
                    .map { ($0 == "boss" ? "Boss" : MT.className($0), MT.classColor($0)) })
                if !attempts.isEmpty {
                    // the boss attempts on the same axis, right under the scenes: one mark per attempt
                    MTLane(spans: attempts, from: from, to: to, color: { MT.attemptColor($0.name) },
                           text: { MT.attemptShort($0) }, caption: { MT.attemptLine($0) })
                    ForEach(attempts) { a in
                        HStack(spacing: 8) {
                            Circle().fill(MT.attemptColor(a.name)).frame(width: 8, height: 8)
                            Text(MT.attemptLine(a)).font(.caption)
                        }
                    }
                }
                ForEach(scenes) { s in
                    Button { picked = s } label: {
                        HStack(alignment: .top, spacing: 8) {
                            RoundedRectangle(cornerRadius: 3).fill(MT.classColor(s.name)).frame(width: 10, height: 30)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(MT.className(s.name) + (s.label.map { ": " + $0 } ?? "")).lineLimit(2)
                                Text(MT.sceneLine(s)).font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
        } header: { Text("Scenes") } footer: {
            if !scenes.isEmpty {
                Text("From the TV's picture (games every second since 12-09, every 3 s before): the classes come from the picture, the labels from Claude reading keyframes. Tap a scene to see it and correct it; corrections score the classifier."
                     + (attempts.isEmpty ? "" : " Boss attempts are read from the health bars on screen: a death is a fade then the bars back full; with frames seconds apart, quick hits merge into one."))
            }
        }
    }

    private var chaptersSection: some View {
        Section("Chapters") {
            MTLane(spans: chapters, from: from, to: to, color: { _ in .teal.opacity(0.75) },
                   text: { $0.extra["note"] as? String ?? $0.label },
                   caption: { s in (s.extra["note"] as? String ?? s.label ?? "") + " · " + MT.dur(s.end.timeIntervalSince(s.start)) })
            ForEach(chapters) { c in
                VStack(alignment: .leading, spacing: 2) {
                    Text((c.extra["note"] as? String) ?? c.name).font(.subheadline)
                    if let sm = c.extra["summary"] as? String { Text(sm).font(.caption).foregroundStyle(.secondary).lineLimit(4) }
                    Text(MT.chapterLine(c)).font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
    }

    /// per-frame values (media.frame_bin via app_media_timeline 'frames', <= 300 points)
    private var frames: [MTFrame] {
        (raw["frames"] as? [[String: Any]] ?? []).enumerated().compactMap { i, o in
            guard let t = MT.date(o["t"]) else { return nil }
            return MTFrame(id: i, at: t, extra: o)
        }
    }

    /// Environment / mood per scene (Claude's keyframe reading + the picture), coloured by intensity 1-5. The line on
    /// top is the session summary; while a finger is on the lane it is that scene's own values (+ the frames there).
    private var moodSection: some View {
        Section {
            if let s = moodSpan {
                Text(MT.time(moodAt ?? s.start) + " · " + MT.moodLine(s)).font(.subheadline)
                if let f = MT.frame(near: moodAt ?? s.start, in: frames) { Text(MT.frameLine(f)).font(.caption).foregroundStyle(.secondary) }
            } else if let sum = MT.descSummary(raw["descriptors"] as? [String: Any]) {
                Text(sum).font(.subheadline)
            }
            // console home / No Signal / menus out of the lane
            MTLane(spans: scenes.filter { ($0.extra["intensity"] != nil || $0.extra["setting"] != nil)
                                          && !["other", "menu", "loading"].contains($0.name) }, from: from, to: to,
                   color: { MT.intensityColor(MT.num($0.extra["intensity"])) },
                   text: { MT.moodShort($0) },
                   caption: { s in MT.moodLine(s) },
                   onTap: { picked = $0 },
                   onScrub: { s, t in moodSpan = s; moodAt = t })
            MTLegend(items: [("1 calm", MT.intensityColor(1)), ("2", MT.intensityColor(2)), ("3", MT.intensityColor(3)),
                             ("4", MT.intensityColor(4)), ("5 frantic", MT.intensityColor(5))])
            if frames.contains(where: { $0.extra["arousal"] != nil }) {
                MTFrameChart(frames: frames, from: from, to: to)
            }
        } header: { Text("Environment / mood") } footer: {
            Text("Blocks: setting, lighting and mood from Claude reading each scene's keyframes; intensity 1-5 (colour). Drag along the lane for that scene's own values. Line: every kept frame (3 s, shown in 15 s steps) read by CLIP: energy (calm-intense) and feel (grim-cheerful), 0-1. Guest play, menus and the console are left out of the summary. Tap a block to correct it.")
        }
    }

    private var marksSection: some View {
        Section("Progress") {
            MTTicks(marks: marks, from: from, to: to)
            ForEach(Array(marks.enumerated()), id: \.offset) { _, m in
                HStack {
                    Image(systemName: MT.markIcon(m["kind"] as? String)).foregroundStyle(.yellow)
                    Text(m["label"] as? String ?? "").lineLimit(2)
                    Spacer()
                    Text(MT.date(m["at"]).map(MT.time) ?? "").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
        }
    }

    private var whoSection: some View {
        Section {
            if who.isEmpty {
                Text("No call yet: who played is worked out on the PC every 10 minutes.").font(.footnote).foregroundStyle(.secondary)
            } else {
                MTLane(spans: who, from: from, to: to, color: { MT.whoColor($0.name) },
                       text: { MT.whoName($0.name) },
                       caption: { s in MT.whoLine(s) })
                ForEach(who) { w in
                    HStack(alignment: .top) {
                        Circle().fill(MT.whoColor(w.name)).frame(width: 10, height: 10).padding(.top, 5)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(MT.whoLine(w)).font(.subheadline)
                            Text(MT.time(w.start) + " – " + MT.time(w.end)).font(.caption2).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Menu {
                            Button("Me") { Task { await setWho(w.start, w.end, "me") } }
                            Button("Not me playing") { Task { await setWho(w.start, w.end, "guest") } }
                            Button("Both of us") { Task { await setWho(w.start, w.end, "both") } }
                            if (w.extra["manual"] as? Bool) == true {
                                Button("Clear my mark", role: .destructive) { Task { await setWho(w.start, w.end, nil) } }
                            }
                        } label: { Image(systemName: "person.crop.circle.badge.questionmark") }
                    }
                }
            }
            Menu("Mark the whole session") {
                Button("Me") { Task { await setWho(from, to, "me") } }
                Button("Not me playing") { Task { await setWho(from, to, "guest") } }
                Button("Both of us") { Task { await setWho(from, to, "both") } }
            }
            if let whoError { Text(whoError).font(.footnote).foregroundStyle(.red) }
        } header: { Text("Who played") } footer: {
            Text(whoFooter)
        }
    }

    private var whoFooter: String {
        let base = (raw["guest_counts"] as? Bool) == true
            ? "Guest stretches (yours or inferred) and Not playing stretches are left out of my taste, engagement and play-time models; capture still runs."
            : "Your marks leave guest stretches out of my taste, engagement and play-time models; the inferred calls only show here until the Lab 'Who played' is on."
        return whoSkill.map { base + " " + $0 } ?? base
    }

    private var controllerSection: some View {
        Section {
            MTControllerChart(points: controllers, from: from, to: to)
        } header: { Text("Controllers") } footer: {
            Text("Tag motion per minute (g): the controller in someone's hands moves.")
        }
    }

    private var eegSection: some View {
        Section("Brain (EEG)") {
            MTLane(spans: eeg, from: from, to: to, color: { MT.stateColor($0.name) }, text: { $0.name },
                   caption: { s in s.name + " · " + MT.dur(s.end.timeIntervalSince(s.start)) })
            MTLegend(items: EEGStateLane.order.filter { st in eeg.contains { $0.name == st } }
                .map { ($0, MT.stateColor($0)) })
        }
    }

    // MARK: data

    private func load() async {
        defer { loaded = true }
        let iso = ISO8601DateFormatter()
        do {
            let d = try await API(creds: store.creds).rpc("app_media_timeline", json: [
                "p_source": source, "p_item": item, "p_start": iso.string(from: start), "p_end": iso.string(from: end)])
            raw = (try JSONSerialization.jsonObject(with: d)) as? [String: Any] ?? [:]
            error = nil
            if whoSkill == nil { whoSkill = await MT.whoSkillLine(store.creds) }
        } catch {
            self.error = APIError.describe(error)
        }
    }

    private func setWho(_ a: Date, _ b: Date, _ who: String?) async {
        let iso = ISO8601DateFormatter()
        var body: [String: Any] = ["p_start": iso.string(from: a), "p_end": iso.string(from: b), "p_source": source, "p_item": item]
        if let who { body["p_who"] = who } else { body["p_who"] = NSNull() }
        do {
            _ = try await API(creds: store.creds).rpc("app_play_who_set", json: body)
            whoError = nil
        } catch {
            whoError = APIError.describe(error)
        }
        await load()
    }
}

// MARK: - pieces

struct MTSpan: Identifiable {
    let id: Int
    let start: Date
    let end: Date
    let name: String
    var label: String?
    var extra: [String: Any]
}

struct MTPoint: Identifiable {
    let id: Int
    let name: String
    let at: Date
    let value: Double
}

enum MT {
    static let classOrder = ["menu", "loading", "cutscene", "exploration", "combat", "boss", "other"]
    // the descriptor vocabularies (scripts/game_frames.py SETTING_KINDS / LIGHTING / MOODS)
    static let settingKinds = ["menu", "interior", "industrial", "underground", "forest", "mountain", "water", "town",
                               "temple", "ruins", "arena", "sky", "snow", "desert", "space", "abstract", "other"]
    static let lightings = ["dark", "dim", "daylight", "bright", "night", "fire-lit", "neon", "foggy", "rain", "snow", "sunset"]
    static let moods = ["tense", "eerie", "melancholic", "triumphant", "serene", "chaotic", "mysterious", "playful", "epic",
                        "somber", "calm", "neutral"]

    static func strings(_ v: Any?) -> [String] { v as? [String] ?? [] }

    /// #1955: one copy for the Games tab and the timeline, re-read after an hour (the history moves daily).
    @MainActor private static var whoSkillCache: (at: Date, line: String)?

    /// #842: latest leave-one-signal-out agreement for media_who when n >= 30, from app_model_skill_history.
    @MainActor static func whoSkillLine(_ creds: Credentials) async -> String? {
        if let c = whoSkillCache, Date().timeIntervalSince(c.at) < 3600 { return c.line }
        let line = await readWhoSkillLine(creds)
        if let line { whoSkillCache = (Date(), line) }
        return line
    }

    private static func readWhoSkillLine(_ creds: Credentials) async -> String? {
        guard creds.isComplete,
              let d = try? await API(creds: creds).rpc("app_model_skill_history", json: ["p_model": "media_who", "p_days": 30]),
              let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let series = j["series"] as? [[String: Any]],
              let overall = series.first(where: { ($0["scope"] as? String) == "loso:overall" && ($0["metric"] as? String) == "agreement" }),
              let pts = overall["points"] as? [[String: Any]],
              let pt = pts.last(where: { (num($0["n"]) ?? 0) >= 30 && num($0["value"]) != nil }),
              let val = num(pt["value"]), let n = num(pt["n"]) else { return nil }
        let pct = Int((val * 100).rounded())
        let ci: String
        if let lo = num(pt["lo"]), let hi = num(pt["hi"]) {
            ci = " (\(Int((lo * 100).rounded()))–\(Int((hi * 100).rounded()))%)"
        } else {
            ci = ""
        }
        return "Detector agreement: \(pct)%\(ci) over \(Int(n)) min (leave-one-signal-out)."
    }

    static func moodShort(_ s: MTSpan) -> String? {
        let set = s.extra["setting"] as? String
        let mood = strings(s.extra["mood"]).first
        let env = (s.extra["env"] as? [String: Any])?["biome"] as? String   // media.scene_env (media attributes)
        if set == nil && mood == nil && env == nil { return nil }
        return [set, env, mood].compactMap { $0 }.joined(separator: " · ")
    }

    static func moodLine(_ s: MTSpan) -> String {
        var parts: [String] = []
        if let v = s.extra["setting"] as? String { parts.append(v) }
        if let v = s.extra["lighting"] as? String { parts.append(v) }
        if let e = (s.extra["env"] as? [String: Any])?["line"] as? String { parts.append(e) }   // biome · weather · time · architecture
        let m = strings(s.extra["mood"])
        if !m.isEmpty { parts.append(m.joined(separator: ", ")) }
        if let i = num(s.extra["intensity"]) { parts.append("intensity \(Int(i))/5") }
        if let t = s.extra["tone"] as? String, let p = s.extra["pace"] as? String { parts.append("picture \(t), \(p)") }
        return parts.isEmpty ? "not described" : parts.joined(separator: " · ")
    }

    static func intensityColor(_ i: Double?) -> Color {
        guard let i else { return Color.gray.opacity(0.4) }
        let t = max(0, min(1, (i - 1) / 4))
        return Color(hue: 0.55 - 0.55 * t, saturation: 0.75, brightness: 0.85)
    }

    /// "Mostly tense, eerie · temple, arena · intensity 3.2 / 5"
    static func descSummary(_ d: [String: Any]?) -> String? {
        guard let d else { return nil }
        func top(_ k: String, _ n: Int) -> [String] {
            guard let m = d[k] as? [String: Any] else { return [] }
            return m.compactMap { e in num(e.value).map { (e.key, $0) } }.sorted { $0.1 > $1.1 }.prefix(n)
                .map { "\($0.0) \(Int(($0.1 * 100).rounded()))%" }
        }
        var parts: [String] = []
        let mood = top("mood", 3)
        if !mood.isEmpty { parts.append(mood.joined(separator: ", ")) }
        let set = top("setting", 2)
        if !set.isEmpty { parts.append(set.joined(separator: ", ")) }
        if let i = num(d["intensity"]) { parts.append(String(format: "intensity %.1f / 5", i)) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// the frame bin nearest to t, within 15 s
    static func frame(near t: Date, in fr: [MTFrame]) -> MTFrame? {
        guard let f = fr.min(by: { abs($0.at.timeIntervalSince(t)) < abs($1.at.timeIntervalSince(t)) }),
              abs(f.at.timeIntervalSince(t)) <= 15, f.extra["arousal"] != nil else { return nil }
        return f
    }

    /// "Frames 14:39:15 · epic, somber · ruins · arena · energy 0.70 · feel 0.23 · tension 0.84"
    static func frameLine(_ f: MTFrame) -> String {
        var p: [String] = ["Frames " + f.at.formatted(date: .omitted, time: .standard)]
        let moods = [f.extra["mood"] as? String, f.extra["mood2"] as? String].compactMap { $0 }
        if !moods.isEmpty { p.append(moods.joined(separator: ", ")) }
        if let b = f.extra["biome"] as? String { p.append(b) }
        if let st = f.extra["setting"] as? String { p.append(st) }
        for (k, n) in [("arousal", "energy"), ("valence", "feel"), ("tension", "tension")] {
            if let v = num(f.extra[k]) { p.append(n + String(format: " %.2f", v)) }
        }
        return p.joined(separator: " · ")
    }

    static func chapterLine(_ c: MTSpan) -> String {
        var t = time(c.start) + " – " + time(c.end) + " · " + dur(c.end.timeIntervalSince(c.start))
        if let e = c.extra["estimated"] as? String { t += " · " + e }
        return t
    }

    static func date(_ v: Any?) -> Date? {
        guard let s = v as? String else { return nil }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)
    }

    static func num(_ v: Any?) -> Double? {
        if let d = v as? Double { return d }
        if let i = v as? Int { return Double(i) }
        if let n = v as? NSNumber { return n.doubleValue }
        if let s = v as? String { return Double(s) }
        return nil
    }

    static func spans(_ v: Any?, name: String) -> [MTSpan] {
        var out: [MTSpan] = []
        for o in v as? [[String: Any]] ?? [] {
            guard let a = date(o["start"]) else { continue }
            let b = date(o["end"]) ?? a.addingTimeInterval(3)
            let n = (o[name] as? String) ?? (o[name] as? Bool).map { $0 ? "provisional" : "counted" } ?? ""
            out.append(MTSpan(id: out.count, start: a, end: max(b, a.addingTimeInterval(1)), name: n,
                              label: o["label"] as? String, extra: o))
        }
        return out
    }

    static func time(_ d: Date) -> String { d.formatted(date: .omitted, time: .shortened) }

    static func sceneLine(_ s: MTSpan) -> String {
        var t = time(s.start) + " · " + dur(s.end.timeIntervalSince(s.start))
        if (s.extra["corrected"] as? Bool) == true { t += " · corrected" }
        if (s.extra["labelled_by"] as? String) != "claude" { t += " · picture only" }
        return t
    }

    static func saidLine(_ s: MTSpan) -> String? {
        guard let c = s.extra["clip_class"] as? String else { return nil }
        var t = "Picture said " + className(c)
        if (s.extra["labelled_by"] as? String) == "claude", let a = s.extra["auto_class"] as? String {
            t += ", Claude said " + className(a)
        }
        return t
    }

    static func dur(_ s: TimeInterval) -> String {
        let m = Int((s / 60).rounded())
        if m < 1 { return "\(Int(s)) s" }
        return m < 60 ? "\(m) min" : "\(m / 60) h \(m % 60) min"
    }

    static func attemptColor(_ o: String) -> Color {
        switch o {
        case "win": return .green
        case "death": return .red
        default: return .gray
        }
    }

    /// on the lane: "#2 ✕ 34 %", "#3 ✓"
    static func attemptShort(_ a: MTSpan) -> String {
        let n = num(a.extra["attempt"]).map { "#\(Int($0)) " } ?? ""
        switch a.name {
        case "death": return n + (num(a.extra["boss_left"]).map { "✕ \(Int($0)) %" } ?? "✕")
        case "win": return n + "✓"
        default: return n + "left"
        }
    }

    /// "Attempt 2 · Boss 1 · died with the boss at 34 % · 3 min · 2.1 hits/min"
    static func attemptLine(_ a: MTSpan) -> String {
        var t = "Attempt " + (num(a.extra["attempt"]).map { "\(Int($0))" } ?? "?")
        if let b = a.extra["boss"] as? String { t += " · " + b.prefix(1).uppercased() + b.dropFirst() }
        switch a.name {
        case "death": t += num(a.extra["boss_left"]).map { " · died with the boss at \(Int($0)) %" } ?? " · died"
        case "win": t += " · beat it"
        default: t += " · left the fight"
        }
        t += " · " + dur(a.end.timeIntervalSince(a.start))
        if let h = num(a.extra["hits_per_min"]) { t += String(format: " · %.1f hits/min", h) }
        if (a.extra["who"] as? String) == "guest" { t += " · guest" }
        return t
    }

    static func className(_ c: String) -> String {
        switch c {
        case "boss": return "Boss fight"
        case "": return "Scene"
        default: return c.prefix(1).uppercased() + c.dropFirst()
        }
    }

    static func classColor(_ c: String) -> Color {
        switch c {
        case "menu": return .gray
        case "loading": return Color(white: 0.25)
        case "cutscene": return .purple
        case "exploration": return .green
        case "combat": return .orange
        case "boss": return .red
        case "scene": return .teal
        case "credits", "browse": return .gray
        case "paused": return Color(white: 0.4)
        default: return .blue
        }
    }

    static func whoName(_ w: String) -> String {
        switch w {
        case "me": return "Me"
        case "guest": return "Guest"
        case "both": return "Both"
        case "paused": return "Paused"
        default: return "Unknown"
        }
    }

    static func whoColor(_ w: String) -> Color {
        switch w {
        case "me": return .green
        case "guest": return .orange
        case "both": return .purple
        case "paused": return Color.gray.opacity(0.45)
        default: return .gray
        }
    }

    static func whoLine(_ s: MTSpan) -> String {
        // not playing (media.play_who 'paused'): no one's play, so no "Me", no controller, no confidence
        if s.name == "paused" {
            return ["Not playing", s.extra["by"] as? String].compactMap { $0 }.joined(separator: " · ")
        }
        var parts = [whoName(s.name)]
        if (s.extra["manual"] as? Bool) == true {
            parts.append("you said")
        } else {
            if let c = s.extra["my_controller"] as? String { parts.append("mine: " + c) }
            if let by = s.extra["by"] as? String { parts.append(by) }
            if let c = s.extra["confidence"] as? String { parts.append(c + " confidence") }
        }
        return parts.joined(separator: " · ")
    }

    /// The EEG page's state colors, so a state looks the same everywhere (gray: no clean read, never Neutral).
    static func stateColor(_ s: String) -> Color { EEGStateLane.color(s) }

    static func markIcon(_ k: String?) -> String {
        switch k {
        case "trophy", "achievement": return "trophy.fill"
        case "progress": return "flag.fill"
        default: return "play.circle"
        }
    }
}

/// Clock labels under the session's title: start, middle, end.
struct MTAxis: View {
    let from: Date
    let to: Date
    var body: some View {
        HStack {
            Text(MT.time(from))
            Spacer()
            Text(MT.time(from.addingTimeInterval(to.timeIntervalSince(from) / 2)))
            Spacer()
            Text(MT.time(to))
        }
        .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
    }
}

/// One lane of blocks on the session's time axis. Drag along it: a line and what is under it (its own scrub);
/// a tap opens the block (when the lane has an action).
struct MTLane: View {
    let spans: [MTSpan]
    let from: Date
    let to: Date
    let color: (MTSpan) -> Color
    let text: (MTSpan) -> String?
    let caption: (MTSpan) -> String
    var onTap: ((MTSpan) -> Void)? = nil
    var onScrub: ((MTSpan?, Date) -> Void)? = nil
    @State private var x: CGFloat?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            GeometryReader { g in
                let w = g.size.width
                let total = max(to.timeIntervalSince(from), 1)
                ZStack(alignment: .topLeading) {
                    RoundedRectangle(cornerRadius: 4).fill(Color.secondary.opacity(0.1))
                    ForEach(spans) { s in
                        let x0 = CGFloat(max(0, s.start.timeIntervalSince(from)) / total) * w
                        let x1 = CGFloat(min(total, s.end.timeIntervalSince(from)) / total) * w
                        // a 1.5 pt gap between neighbours (two blue scenes no longer run together), rounded ends,
                        // the block under the finger outlined
                        let bw = max(2, x1 - x0 - 1.5)
                        let on = x.map { $0 >= x0 && $0 < x1 } ?? false
                        // the selected block framed inside its own edges (strokeBorder), its label centered; the
                        // finger's line only while dragging, so a tapped block has no line through it
                        ZStack {
                            RoundedRectangle(cornerRadius: 3).fill(color(s))
                            if bw > 46, let t = text(s) {
                                Text(t).font(.system(size: 9, weight: .medium)).foregroundStyle(.white)
                                    .lineLimit(1).padding(.horizontal, 2)
                            }
                        }
                        .frame(width: bw, height: g.size.height)
                        .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(on ? Color.primary : Color.clear, lineWidth: 2))
                        .offset(x: x0)
                    }
                    if dragging, let x {
                        Rectangle().fill(Color.primary).frame(width: 1.5, height: g.size.height).offset(x: x)
                    }
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { v in
                        dragging = true
                        lastW = w
                        x = min(max(0, v.location.x), w)
                        if let onScrub, let x {
                            onScrub(span(at: x, width: w), from.addingTimeInterval(Double(x / w) * total))
                        }
                    }
                    .onEnded { v in
                        dragging = false
                        if abs(v.translation.width) < 4, let s = span(at: v.location.x, width: w) { onTap?(s) }
                    })
            }
            .frame(height: 30)
            if let x, let s = span(at: x, width: nil) {
                Text(caption(s)).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
            }
        }
    }

    @State private var lastW: CGFloat = 0
    @State private var dragging = false

    private func span(at px: CGFloat, width w: CGFloat?) -> MTSpan? {
        let total = max(to.timeIntervalSince(from), 1)
        let ww = w ?? lastW
        guard ww > 0 else { return nil }
        let t = from.addingTimeInterval(Double(px / ww) * total)
        return spans.last { $0.start <= t && t < $0.end }
    }
}

struct MTFrame: Identifiable {
    let id: Int
    let at: Date
    let extra: [String: Any]
}

/// Energy (arousal) and feel (valence) per frame bin, 0-1; its own scrub shows the frame's values.
struct MTFrameChart: View {
    let frames: [MTFrame]
    let from: Date
    let to: Date
    @State private var sel: Date?

    private struct P: Identifiable {
        let id: Int
        let at: Date
        let v: Double
        let series: String
    }

    private var points: [P] {
        var out: [P] = []
        for f in frames {
            for (k, n) in [("arousal", "Energy"), ("valence", "Feel")] {
                if let v = MT.num(f.extra[k]) { out.append(P(id: out.count, at: f.at, v: v, series: n)) }
            }
        }
        return out
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Chart {
                ForEach(points) { p in
                    LineMark(x: .value("Time", p.at), y: .value("Value", p.v))
                        .foregroundStyle(by: .value("Series", p.series))
                        .interpolationMethod(.monotone)
                }
                if let sel { RuleMark(x: .value("Time", sel)).foregroundStyle(Color.primary.opacity(0.5)) }
            }
            .chartXScale(domain: from...to)
            .chartYScale(domain: 0...1)
            .chartForegroundStyleScale(["Energy": Color.orange, "Feel": Color.teal])
            .chartLegend(position: .top, alignment: .leading)
            .chartOverlay { proxy in
                GeometryReader { g in
                    Rectangle().fill(.clear).contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                            if let plot = proxy.plotFrame {
                                let x = v.location.x - g[plot].origin.x
                                sel = proxy.value(atX: x, as: Date.self)
                            }
                        })
                }
            }
            .frame(height: 90)
            if let sel, let f = MT.frame(near: sel, in: frames) {
                Text(MT.frameLine(f)).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
            }
        }
    }
}

/// Progress marks as ticks on the time axis.
struct MTTicks: View {
    let marks: [[String: Any]]
    let from: Date
    let to: Date
    var body: some View {
        GeometryReader { g in
            let total = max(to.timeIntervalSince(from), 1)
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 4).fill(Color.secondary.opacity(0.1))
                ForEach(Array(marks.enumerated()), id: \.offset) { _, m in
                    if let at = MT.date(m["at"]) {
                        let x = CGFloat(min(max(0, at.timeIntervalSince(from)), total) / total) * g.size.width
                        Rectangle().fill(Color.yellow).frame(width: 2, height: g.size.height).offset(x: x)
                    }
                }
            }
        }
        .frame(height: 18)
    }
}

struct MTLegend: View {
    let items: [(String, Color)]
    var body: some View {
        HStack(spacing: 10) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, it in
                HStack(spacing: 4) {
                    RoundedRectangle(cornerRadius: 2).fill(it.1).frame(width: 10, height: 10)
                    Text(it.0).font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
    }
}

/// Controller tag motion per minute, one line per controller, with its own scrub.
struct MTControllerChart: View {
    let points: [MTPoint]
    let from: Date
    let to: Date
    @State private var sel: Date?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Chart {
                ForEach(points) { p in
                    LineMark(x: .value("Time", p.at), y: .value("Motion", p.value))
                        .foregroundStyle(by: .value("Controller", p.name))
                        .interpolationMethod(.stepCenter)
                }
                if let sel {
                    RuleMark(x: .value("Time", sel)).foregroundStyle(Color.primary.opacity(0.5))
                }
            }
            .chartXScale(domain: from...to)
            .chartXAxis { AxisMarks(values: .automatic(desiredCount: 3)) }
            .chartLegend(position: .bottom)
            .chartXSelection(value: $sel)
            .frame(height: 110)
            if let sel {
                Text(MT.time(sel) + " · " + readout(sel)).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
            }
        }
    }

    private func readout(_ t: Date) -> String {
        var parts: [String] = []
        for name in Set(points.map(\.name)).sorted() {
            let near = points.filter { $0.name == name }.min { abs($0.at.timeIntervalSince(t)) < abs($1.at.timeIntervalSince(t)) }
            if let near, abs(near.at.timeIntervalSince(t)) <= 90 {
                parts.append(name + " " + String(format: "%.2f", near.value))
            }
        }
        return parts.isEmpty ? "no tag reading" : parts.joined(separator: ", ")
    }
}

/// A scene: its keyframe, class, label and time; "Correct this" stores the right class / label / setting (words:
/// ground truth for the classifier, media.moment_correction). Scales are passive: read-only in the Scales section above.
struct MTSceneSheet: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    let s: MTSpan
    let source: String
    let item: String
    @State private var thumb: UIImage?
    @State private var cls = ""
    @State private var label = ""
    @State private var setting = ""
    @State private var kind = ""
    @StateObject private var attrs = SceneAttrModel()
    @State private var saving = false
    @State private var error: String?

    private var key: String { s.extra["key"] as? String ?? "" }

    var body: some View {
        OwnStack {
            Form {
                Section {
                    if let thumb {
                        Image(uiImage: thumb).resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: 6))
                    } else if (s.extra["thumb"] as? Bool) == true {
                        ProgressView()
                    }
                    Text(MT.className(s.name) + (s.label.map { ": " + $0 } ?? "")).font(.headline)
                    Text(MT.time(s.start) + " – " + MT.time(s.end) + " · " + MT.dur(s.end.timeIntervalSince(s.start)))
                        .font(.caption).foregroundStyle(.secondary)
                    if let said = MT.saidLine(s) {
                        Text(said).font(.caption).foregroundStyle(.secondary)
                    }
                }
                SceneAttributesSections(model: attrs, source: source, item: item, key: key)   // every facet / scale (media attributes)
                Section {
                    Picker("Class", selection: $cls) {
                        ForEach(MT.classOrder, id: \.self) { Text(MT.className($0)).tag($0) }
                    }
                    .pickerStyle(.menu)
                    TextField("What's on screen (optional)", text: $label)
                    TextField("Setting (e.g. lava foundry)", text: $setting)
                    Picker("Kind of place", selection: $kind) {
                        Text("—").tag("")
                        ForEach(MT.settingKinds, id: \.self) { Text($0).tag($0) }
                    }
                    .pickerStyle(.menu)
                    Button(saving ? "Saving…" : "Save correction") { Task { await save(clear: false) } }.disabled(saving)
                    if (s.extra["corrected"] as? Bool) == true {
                        Button("Clear my correction", role: .destructive) { Task { await save(clear: true) } }
                    }
                    if let error { Text(error).font(.footnote).foregroundStyle(.red) }
                } header: { Text("Correct this") } footer: {
                    Text("Save correction stores the class, description and setting.")
                }
            }
            .navigationTitle("Scene")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
        .onAppear {
            cls = MT.classOrder.contains(s.name) ? s.name : "other"
            label = s.label ?? ""
            setting = s.extra["setting"] as? String ?? ""
            kind = s.extra["setting_kind"] as? String ?? ""
        }
        .task { await loadThumb() }
    }

    private func loadThumb() async {
        guard (s.extra["thumb"] as? Bool) == true,
              let d = try? await API(creds: store.creds).rpc("app_moment_thumb", json: ["p_source": source, "p_item": item, "p_key": key]),
              let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any], let b = o["jpeg"] as? String,
              let data = Data(base64Encoded: b, options: .ignoreUnknownCharacters) else { return }
        thumb = UIImage(data: data)
    }

    private func save(clear: Bool) async {
        saving = true
        defer { saving = false }
        var body: [String: Any] = ["p_source": source, "p_item": item, "p_key": key]
        if clear {
            body["p_class"] = NSNull()
            body["p_label"] = NSNull()
        } else {
            body["p_class"] = cls
            body["p_label"] = label
            body["p_setting"] = setting
            body["p_setting_kind"] = kind.isEmpty ? NSNull() as Any : kind as Any
        }
        do {
            _ = try await API(creds: store.creds).rpc("app_moment_correct", json: body)
            dismiss()
        } catch {
            self.error = APIError.describe(error)
        }
    }
}
