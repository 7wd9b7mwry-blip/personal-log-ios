import SwiftUI

/// What a title is like in the shared media vocabulary (setting, world, mood, pacing, action, themes, game mechanics...):
/// the top values per facet over every source (reviews, synopsis, stills, Claude's tags on the stills, trailers,
/// TV-frame scenes, subtitles), each with where it came from and how sure (public.app_title_attrs, media.title_attr).
/// Lab 'media_scene_attrs' tests these as score-model inputs. Hidden when the title has no attributes.
struct TitleAttributesSection: View {
    @EnvironmentObject var store: Store
    let ref: String
    @State private var data: [String: Any]?
    @State private var expanded = false

    private var facets: [[String: Any]] { data?["facets"] as? [[String: Any]] ?? [] }
    private var sources: [[String: Any]] { data?["sources"] as? [[String: Any]] ?? [] }
    private var scales: [[String: Any]] { data?["scales"] as? [[String: Any]] ?? [] }
    /// my boss attempts per boss (media.title_bosses: TV screenshots' HUD bars)
    private var bosses: [[String: Any]] { data?["bosses"] as? [[String: Any]] ?? [] }

    /// scale -> (name, low end, high end)
    static let scaleNames: [String: (String, String, String)] = [
        "valence": ("Feel", "grim", "cheerful"), "arousal": ("Energy", "calm", "intense"),
        "pace": ("Motion", "still", "fast"), "cut_rate": ("Cuts", "long shots", "rapid cuts"),
        "brightness": ("Light", "dark", "bright"), "warmth": ("Colour", "cold", "warm"),
        "dialogue": ("Talk", "wordless", "talky"), "violence": ("Violence", "none", "brutal"),
        "humour": ("Humour", "serious", "funny"), "epic": ("Scale", "intimate", "epic"),
        "dominance": ("Control", "overpowered", "in control"), "tension": ("Tension", "relaxed", "suspenseful"),
        "fear": ("Fear", "safe", "frightening"), "sadness": ("Sadness", "upbeat", "sad"),
        "romance": ("Romance", "none", "tender"), "awe": ("Awe", "mundane", "awe-inspiring"),
        "surprise": ("Surprise", "predictable", "surprising"), "darkness": ("Tone", "light", "dark"),
        "realism": ("Look", "stylized", "realistic"), "scale": ("Scale", "intimate", "epic"),
        "clutter": ("Clutter", "clean", "busy"), "saturation": ("Saturation", "muted", "vivid"),
        "social": ("People", "alone", "crowd"), "complexity": ("Complexity", "simple", "complex"),
        "challenge": ("Difficulty", "easy", "punishing"), "freedom": ("Freedom", "linear", "open"),
        "action_share": ("Play", "exploring", "fighting"), "puzzle": ("Puzzles", "none", "puzzle-heavy"),
        "openness": ("Space", "enclosed", "vast"), "water": ("Water", "none", "everywhere"),
        "vegetation": ("Plants", "barren", "lush"), "cold": ("Climate", "hot", "freezing"),
        "boss_share": ("Boss fights", "none", "boss-heavy"), "boss_rate": ("Bosses / hour", "rare", "frequent"),
        "cutscene_share": ("Cutscenes", "pure play", "cinematic"), "combat_share": ("Fighting", "peaceful", "combat-heavy"),
        "menu_burden": ("Menus / loading", "straight in", "menu-heavy"), "retry": ("Retries", "rarely", "constantly"),
    ]

    static let facetNames: [String: String] = [
        "screen": "On screen", "setting": "Setting", "world": "World", "lighting": "Lighting", "palette": "Picture",
        "mood": "Mood", "intensity": "Intensity", "pacing": "Pacing", "action": "Action", "dialogue": "Dialogue",
        "theme": "Themes", "humor": "Humour", "content": "Content", "social": "With", "perspective": "Perspective",
        "mechanic": "Mechanics", "form": "Form", "biome": "Terrain", "weather": "Weather", "season": "Season",
        "time_of_day": "Time of day", "enclosure": "Indoors / outdoors", "architecture": "Architecture",
        "colour": "Colours", "structure": "Structure",
    ]
    static let envFacets = ["biome", "weather", "season", "time_of_day", "enclosure", "architecture", "colour"]
    static let sourceNames: [String: String] = [
        "reviews": "reviews", "synopsis": "synopsis", "stills": "stills", "stills_ai": "stills (AI)",
        "trailer": "trailer", "scenes": "TV scenes", "scenes_clip": "TV scenes (CLIP)", "subtitles": "subtitles",
        "llm": "Claude's rating",
    ]
    /// shown first; the rest behind "All facets"
    private static let main = ["setting", "world", "mood", "action", "theme", "mechanic", "pacing", "biome", "weather",
                               "time_of_day", "architecture"]
    /// scales shown before "All facets"
    private static let mainScales = ["valence", "arousal", "tension", "humour", "violence", "darkness", "scale",
                                     "complexity", "pace", "challenge", "freedom", "boss_share", "cutscene_share"]

    var body: some View {
        Group {
            if data == nil {
                Section("Attributes") { ProgressView() }
            } else if !facets.isEmpty || !scales.isEmpty || !bosses.isEmpty {
                Section {
                    if let st = structureLine { Text(st).font(.subheadline) }
                    ForEach(Array(bosses.enumerated()), id: \.offset) { _, b in
                        Text(Self.bossLine(b)).font(.subheadline)
                    }
                    let shownScales = expanded ? scales : scales.filter { Self.mainScales.contains($0["scale"] as? String ?? "") }
                    ForEach(Array(shownScales.enumerated()), id: \.offset) { _, sc in
                        ScaleRow(scale: sc)
                    }
                    let shown = expanded ? facets : facets.filter { Self.main.contains($0["facet"] as? String ?? "") }
                    ForEach(Array(shown.enumerated()), id: \.offset) { _, f in
                        FacetRow(facet: f)
                    }
                    if facets.count > shown.count || scales.count > shownScales.count || expanded {
                        Button(expanded ? "Fewer" : "All facets and scales (\(facets.count + scales.count))") { expanded.toggle() }
                            .font(.footnote)
                    }
                } header: {
                    Text("Attributes")
                } footer: {
                    Text(footer)
                }
            }
        }
        .task { await load() }
    }

    /// "Structure (your play): boss fights 21 %, ~1 per 25 min; cutscenes 4 %; menus / loading 29 %" (measured from my
    /// TV-frame scenes), else what reviews say ("reviews: boss-heavy, cinematic")
    private var structureLine: String? {
        if let st = (data?["structure"] as? [String: Any])?["measured"] as? [String: Any] {
            let sh = st["shares"] as? [String: Any] ?? [:]
            func pct(_ k: String) -> Int { Int((((sh[k] as? NSNumber)?.doubleValue) ?? 0) * 100) }
            var parts: [String] = []
            let bph = (st["boss_per_hour"] as? NSNumber)?.doubleValue ?? 0
            parts.append("boss fights \(pct("boss")) %" + (bph > 0 ? String(format: ", ~1 per %.0f min", 60 / bph) : ""))
            parts.append("cutscenes \(pct("cutscene")) %")
            parts.append("fighting \(pct("combat")) %")
            parts.append("exploring \(pct("exploration")) %")
            parts.append("menus / loading \(pct("menu") + pct("loading")) %")
            let mins = (st["minutes"] as? NSNumber)?.doubleValue ?? 0
            return "Structure (your play, \(Int(mins)) min): " + parts.joined(separator: "; ")
        }
        if let t = data?["structure_text"] as? [String: Any], !t.isEmpty {
            let top = t.sorted { (($0.value as? NSNumber)?.doubleValue ?? 0) > (($1.value as? NSNumber)?.doubleValue ?? 0) }
                .prefix(3).map { $0.key }
            return "Structure (what reviews say): " + top.joined(separator: ", ")
        }
        return nil
    }

    /// "Boss 1: beaten on attempt 2 · closest death 67 % left" / "Boss 2: 5 attempts, not beaten yet · closest death 12 % left ·
    /// getting closer, 4 points a try · hit less each try (-0.3 hits/min)"
    static func bossLine(_ b: [String: Any]) -> String {
        func n(_ k: String) -> Double? { (b[k] as? NSNumber)?.doubleValue }
        let name = (b["boss"] as? String ?? "Boss")
        var parts: [String] = []
        let tries = Int(n("attempts") ?? 0)
        if (b["won"] as? Bool) == true, let w = n("attempts_to_win") {
            parts.append(w <= 1 ? "beaten first try" : "beaten on attempt \(Int(w))")
        } else {
            parts.append("\(tries) attempt\(tries == 1 ? "" : "s"), not beaten yet")
        }
        if let best = n("best_left_pct") { parts.append("closest death \(Int(best.rounded())) % left") }
        if let sl = n("left_slope_pp"), abs(sl) >= 0.5 {
            parts.append(sl < 0 ? String(format: "getting closer, %.0f points a try", -sl)
                                : String(format: "further each try (+%.0f points)", sl))
        }
        if let h = n("hits_per_min_slope"), abs(h) >= 0.05 {
            parts.append(String(format: h < 0 ? "hit less each try (%.1f hits/min)" : "hit more each try (+%.1f hits/min)", h))
        }
        return name.prefix(1).uppercased() + name.dropFirst() + ": " + parts.joined(separator: " · ")
    }

    private var footer: String {
        let s = sources.map { s -> String in
            let key = s["source"] as? String ?? ""
            let n = (s["n"] as? NSNumber)?.intValue
            return (Self.sourceNames[key] ?? key) + (n.map { " (\($0))" } ?? "")
        }
        return "From " + s.joined(separator: ", ")
            + ". Bars: 0-1 scales from the pictures (CLIP), the words (sentence vectors) and Claude's rating, put on Claude's 0-10 scale where they agree with it (else the title's rank within that source)."
            + " % = share of that source's reviews / images / run time; sure / thin = how much evidence is behind it."
    }

    struct ScaleRow: View {
        let scale: [String: Any]
        var body: some View {
            let key = scale["scale"] as? String ?? ""
            let t = TitleAttributesSection.scaleNames[key] ?? (key, "", "")
            let name = t.0
            let lo = t.1
            let hi = t.2
            let v = min(max((scale["value"] as? NSNumber)?.doubleValue ?? 0.5, 0), 1)
            let src = (scale["sources"] as? [[String: Any]] ?? []).compactMap {
                TitleAttributesSection.sourceNames[$0["source"] as? String ?? ""]
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(name).font(.caption)
                    Spacer()
                    Text(src.joined(separator: ", ")).font(.caption2).foregroundStyle(.secondary)
                }
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.secondary.opacity(0.18))
                        Circle().fill(Color.accentColor).frame(width: 10, height: 10)
                            .offset(x: max(0, min(g.size.width - 10, g.size.width * v - 5)))
                    }
                }
                .frame(height: 10)
                HStack {
                    Text(lo)
                    Spacer()
                    Text(hi)
                }
                .font(.caption2).foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(name): \(Int(v * 100)) of 100, \(lo) to \(hi)")
        }
    }

    struct FacetRow: View {
        let facet: [String: Any]
        var body: some View {
            let key = facet["facet"] as? String ?? ""
            let vals = facet["values"] as? [[String: Any]] ?? []
            VStack(alignment: .leading, spacing: 3) {
                Text(TitleAttributesSection.facetNames[key] ?? key).font(.caption).foregroundStyle(.secondary)
                ForEach(Array(vals.enumerated()), id: \.offset) { _, v in
                    HStack(alignment: .firstTextBaseline) {
                        Text(v["value"] as? String ?? "")
                        Spacer()
                        Text(detail(v))
                            .font(.caption).foregroundStyle(.secondary).lineLimit(2).multilineTextAlignment(.trailing)
                    }
                }
            }
        }

        private func detail(_ v: [String: Any]) -> String {
            let share = (v["share"] as? NSNumber)?.doubleValue ?? 0
            let src = (v["sources"] as? [[String: Any]] ?? []).compactMap {
                TitleAttributesSection.sourceNames[$0["source"] as? String ?? ""]
            }
            var s = String(format: "%.0f%%", share * 100) + " · " + src.joined(separator: ", ")
            if let c = (v["confidence"] as? NSNumber)?.doubleValue {
                s += c >= 0.7 ? " · sure" : c >= 0.4 ? " · fairly sure" : " · thin"
            }
            return s
        }
    }

    private func load() async {
        if let d = try? await API(creds: store.creds).rpc("app_title_attrs", json: ["p_ref": ref]),
           let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
            data = j
        } else {
            data = [:]
        }
    }
}
