import SwiftUI

/// One scene's attribute data (public.app_media_scene) for the attribute sections.
@MainActor
final class SceneAttrModel: ObservableObject {
    @Published var data: [String: Any]?
    @Published var error: String?

    var facets: [String: [String: Any]] {
        var out: [String: [String: Any]] = [:]
        for f in data?["facets"] as? [[String: Any]] ?? [] {
            if let k = f["facet"] as? String { out[k] = f }
        }
        return out
    }

    var scales: [String: [String: Any]] {
        var out: [String: [String: Any]] = [:]
        for s in data?["scales"] as? [[String: Any]] ?? [] {
            if let k = s["scale"] as? String { out[k] = s }
        }
        return out
    }

    var vocab: [String: [String]] {
        (data?["vocab"] as? [String: Any] ?? [:]).compactMapValues { $0 as? [String] }
    }

    func load(_ creds: Credentials, _ source: String, _ item: String, _ key: String) async {
        do {
            let d = try await API(creds: creds).rpc("app_media_scene", json: ["p_source": source, "p_item": item, "p_key": key])
            data = (try JSONSerialization.jsonObject(with: d)) as? [String: Any] ?? [:]
            error = nil
        } catch {
            if data == nil { data = [:] }
            self.error = APIError.describe(error)
        }
    }
}

/// The granular scene sheet (public.app_media_scene): every facet of the shared media vocabulary for one scene with
/// its values, weights and where each came from (picture = CLIP on the scene's frames, Claude = the keyframe reading,
/// subtitles, you), and every scale as a bar with the title's average marked, grouped by area (one segmented control).
/// Facets are corrected from the vocabulary; scales are passive (measured, shown read-only, no manual input).
struct SceneAttributesSections: View {
    @EnvironmentObject var store: Store
    @ObservedObject var model: SceneAttrModel
    let source: String
    let item: String
    let key: String
    @State private var editing: EditFacet?
    @State private var area = "Mood & tone"

    struct EditFacet: Identifiable {
        let facet: String
        var id: String { facet }
    }

    static let groups: [(String, [String])] = [
        ("Environment", ["biome", "weather", "season", "time_of_day", "enclosure", "setting", "architecture", "world",
                         "lighting", "palette", "colour"]),
        ("Tone & action", ["mood", "intensity", "action", "pacing", "theme", "humor", "content", "dialogue"]),
        ("Game", ["screen", "perspective", "structure", "mechanic", "social", "form"]),
    ]
    /// the scales by area (all 37 of media_attr_vocab.SCALE_DEFS); a scale the scene lacks is skipped
    static let scaleAreas: [(String, [String])] = [
        ("World", ["brightness", "warmth", "saturation", "realism", "scale", "openness", "clutter", "water", "vegetation",
                   "cold"]),
        ("Mood & tone", ["valence", "arousal", "tension", "darkness", "fear", "sadness", "humour", "awe", "surprise",
                         "dominance", "romance", "violence"]),
        ("Action", ["pace", "cut_rate", "action_share", "combat_share", "boss_share", "boss_rate", "cutscene_share",
                    "freedom", "challenge", "complexity", "puzzle", "retry", "menu_burden"]),
        ("People", ["social", "dialogue"]),
    ]

    var body: some View {
        Group {
            if model.data == nil {
                Section { ProgressView() }
            } else {
                let facets = model.facets
                let scales = model.scales
                if let d = model.data?["digest"] as? String {
                    Section { Text(d).font(.subheadline) } header: { Text("In one line") }
                }
                ForEach(Self.groups, id: \.0) { g in
                    let present = g.1.filter { facets[$0] != nil }
                    if !present.isEmpty {
                        Section {
                            ForEach(present, id: \.self) { f in
                                Button { editing = EditFacet(facet: f) } label: { FacetLine(facet: f, info: facets[f] ?? [:]) }
                                    .buttonStyle(.plain)
                            }
                        } header: { Text(g.0) } footer: {
                            if g.0 == "Environment" {
                                Text("picture = CLIP on this scene's frames (weights are its probabilities), Claude = reading the keyframes, you = your correction. Tap a row to correct it.")
                            }
                        }
                    }
                }
                let areas = Self.scaleAreas.filter { $0.1.contains { scales[$0] != nil } }
                if !areas.isEmpty {
                    let shown = areas.first { $0.0 == area } ?? areas[0]
                    Section {
                        Picker("Area", selection: $area) {
                            ForEach(areas, id: \.0) { Text($0.0).tag($0.0) }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        ForEach(shown.1.filter { scales[$0] != nil }, id: \.self) { k in
                            SceneScaleRow(scale: k, info: scales[k] ?? [:])
                        }
                    } header: { Text("Scales") } footer: {
                        Text("Dot = this scene, tick = the title's average over its play scenes. Measured, not set by hand.")
                    }
                }
                if let error = model.error { Section { Text(error).font(.footnote).foregroundStyle(.red) } }
            }
        }
        .task { await model.load(store.creds, source, item, key) }
        .sheet(item: $editing) { e in
            FacetEditor(facet: e.facet, options: model.vocab[e.facet] ?? [],
                        current: Set(((model.facets[e.facet]?["values"] as? [[String: Any]]) ?? [])
                            .filter { ($0["origin"] as? String) == "you" || ($0["origin"] as? String) == "Claude" }
                            .compactMap { $0["value"] as? String }),
                        save: { vals in await saveFacet(e.facet, vals) })
        }
    }

    private func saveFacet(_ f: String, _ vals: [String]?) async {
        var body: [String: Any] = ["p_source": source, "p_item": item, "p_key": key, "p_facet": f]
        body["p_values"] = vals.map { $0 as Any } ?? NSNull()
        do {
            _ = try await API(creds: store.creds).rpc("app_scene_attr_correct", json: body)
        } catch { model.error = APIError.describe(error) }
        await model.load(store.creds, source, item, key)
    }
}

/// "Terrain   volcanic 1.0 you" / "arena 1.0 Claude · arena 0.69 picture · ruins 0.10 picture"
private struct FacetLine: View {
    let facet: String
    let info: [String: Any]
    var body: some View {
        let vals = info["values"] as? [[String: Any]] ?? []
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(TitleAttributesSection.facetNames[facet] ?? facet).font(.caption).foregroundStyle(.secondary)
                if (info["corrected"] as? Bool) == true {
                    Text("corrected").font(.caption2).foregroundStyle(.green)
                }
                Spacer()
                Image(systemName: "pencil").font(.caption2).foregroundStyle(.secondary)
            }
            Text(vals.isEmpty ? "none" : vals.prefix(6).map { v in
                let w = MT.num(v["weight"]) ?? 0
                return (v["value"] as? String ?? "") + String(format: " %.2f ", w) + (v["origin"] as? String ?? "")
            }.joined(separator: " · "))
            .font(.subheadline).lineLimit(3)
        }
    }
}

/// a scale: bar with this scene's value (dot; green with a "you" marker while an earlier correction of yours is in effect) and the title's
/// average (tick). Read-only: scales are passive measurements.
struct SceneScaleRow: View {
    let scale: String
    let info: [String: Any]
    var title: String?

    private var machine: Double? {
        if let m = MT.num(info["model"]) { return m }
        let vs = (info["values"] as? [[String: Any]] ?? []).compactMap { MT.num($0["value"]) }
        return vs.isEmpty ? nil : vs.reduce(0, +) / Double(vs.count)
    }

    var body: some View {
        let t = TitleAttributesSection.scaleNames[scale] ?? (scale, "", "")
        let yours = MT.num(info["yours"])
        let v = yours ?? machine ?? 0.5
        let avg = MT.num(info["title_avg"])
        let mine = yours != nil
        let dot: CGFloat = 10
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(title ?? t.0).font(.caption)
                if mine {
                    Text("you").font(.caption2.weight(.semibold)).foregroundStyle(.green)
                        .padding(.horizontal, 4).background(Color.green.opacity(0.15), in: Capsule())
                }
                Spacer()
                Text(String(format: "%.2f", v) + (avg.map { String(format: " · title %.2f", $0) } ?? "")
                     + (mine ? (machine.map { String(format: " · machine %.2f", $0) } ?? "") : ""))
                    .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
            }
            GeometryReader { g in
                let w = g.size.width
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.secondary.opacity(0.18)).frame(height: 6)
                    if let avg {
                        Rectangle().fill(Color.secondary).frame(width: 2, height: 10)
                            .offset(x: max(0, min(w - 2, w * min(max(avg, 0), 1) - 1)))
                    }
                    Circle().fill(mine ? Color.green : Color.accentColor).frame(width: dot, height: dot)
                        .offset(x: max(0, min(w - dot, w * min(max(v, 0), 1) - dot / 2)))
                }
                .frame(maxHeight: .infinity)
            }
            .frame(height: 10)
            HStack {
                Text(t.1)
                Spacer()
                Text(t.2)
            }
            .font(.caption2).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title ?? t.0): \(Int(v * 100)) of 100, \(t.1) to \(t.2)" + (yours != nil ? ", yours" : ""))
    }
}

/// multi-select over the facet's vocabulary; Save stores your values, "Back to the machine's" removes the correction
private struct FacetEditor: View {
    @Environment(\.dismiss) private var dismiss
    let facet: String
    let options: [String]
    let current: Set<String>
    let save: ([String]?) async -> Void
    @State private var picked: Set<String> = []

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(options, id: \.self) { o in
                        Button {
                            if picked.contains(o) { picked.remove(o) } else { picked.insert(o) }
                        } label: {
                            HStack {
                                Text(o)
                                Spacer()
                                if picked.contains(o) { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
                            }
                        }
                        .buttonStyle(.plain)
                    }
                } footer: { Text("Pick every value that fits this scene (none = none of these).") }
                Section {
                    Button("Back to the machine's values", role: .destructive) {
                        Task { await save(nil); dismiss() }
                    }
                }
            }
            .navigationTitle(TitleAttributesSection.facetNames[facet] ?? facet)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { Task { await save(options.filter { picked.contains($0) }); dismiss() } }
                }
            }
            .onAppear { picked = current }
        }
    }
}
