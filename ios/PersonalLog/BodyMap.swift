import SwiftUI

/// Training > Muscles: a front and a back figure with each muscle region filled by its state in the per-muscle model
/// (analysis.muscle_state via public.app_training): calm green when recovered, yellow -> red the further fatigue is
/// above the ready line, a red outline for a heavy week, gray when not trained in the last 120 days. Default (12-06
/// follow-up): "Needs a look", each muscle coloured by its most notable flag across the five dimensions with the
/// flag's letter on it (R V T B S). A "Colour by" menu switches the colouring to weekly volume against the 10-20 set range, time since trained, or the Withings segment's
/// muscle-mass trend (2026-12-06); a dashed orange outline marks "ease back in" muscles (first session after a break).
/// Tap a region to highlight it with its group and open the inline card (Details opens the muscle). Lats and upper back are coloured separately from muscle.parts (Hevy's own finer muscle names;
/// its 'shoulders' and 'abdominals' have no finer split). The figure is drawn here from simple original shapes in a
/// 100 x 210 box (left half, mirrored); each shape is a small static array so the type checker stays fast.
struct BodyMapRegion: Identifiable {
    let id: String
    let group: String       // the model's muscle group ('back', 'quads', ...)
    let part: String?       // a finer Hevy muscle within the group ('lats', 'upper back'), when the payload has it
    let front: Bool
    let pts: [CGFloat]      // x, y pairs, left half of the figure

    var centroid: CGPoint {
        var sx: CGFloat = 0
        var sy: CGFloat = 0
        let n = pts.count / 2
        for i in 0..<n { sx += pts[2 * i]; sy += pts[2 * i + 1] }
        return CGPoint(x: sx / CGFloat(max(n, 1)), y: sy / CGFloat(max(n, 1)))
    }
}

enum BodyMapShapes {
    static let width: CGFloat = 100
    static let height: CGFloat = 210

    // silhouette (left half, top of the neck round to the crotch)
    static let outline: [CGFloat] = [50, 24, 45, 24, 44, 29, 36, 30, 28, 32, 24, 37, 22, 47, 21, 58, 20, 68, 18, 80,
                                     16, 93, 17, 100, 20, 101, 23, 94, 26, 84, 29, 73, 31, 64, 33, 73, 34, 86, 33, 97,
                                     32, 112, 32, 130, 34, 146, 33, 160, 34, 176, 35, 192, 32, 198, 41, 199, 43, 192,
                                     44, 174, 45, 158, 45, 146, 47, 130, 48.5, 112, 50, 104]

    // front
    static let fTraps: [CGFloat] = [45, 27, 38, 30.5, 45.5, 31.5]
    static let fDelts: [CGFloat] = [38, 31, 31, 31.5, 26, 36, 25, 44, 29, 47, 33, 41, 37, 36]
    static let fChest: [CGFloat] = [49, 33, 40, 32.5, 34, 40, 34.5, 50, 42, 54, 49, 52]
    static let fBiceps: [CGFloat] = [26, 48, 23.5, 56, 23, 65, 26.5, 69, 30.5, 62, 31.5, 51]
    static let fForearms: [CGFloat] = [23, 71, 20.5, 80, 18.5, 92, 21, 94, 25.5, 84, 28.5, 73]
    static let fAbs: [CGFloat] = [49, 56, 43.5, 57, 42.5, 70, 43.5, 84, 46, 92, 49, 94]
    static let fObliques: [CGFloat] = [41, 57, 35.5, 55, 35.5, 66, 37, 80, 41.5, 87, 41, 70]
    static let fQuads: [CGFloat] = [46.5, 101, 38, 97, 34, 108, 34, 130, 37, 145, 43, 146, 45.5, 131, 47.5, 113]
    static let fAdductors: [CGFloat] = [49.3, 104, 48.2, 114, 47, 128, 48.8, 131]
    static let fShins: [CGFloat] = [37, 154, 35.5, 168, 37, 187, 40.5, 189, 43, 172, 43, 156]

    // back
    static let bTraps: [CGFloat] = [49, 24.5, 44, 27, 36.5, 31, 43, 36, 49, 46]
    static let bDelts: [CGFloat] = [35, 31, 29, 31.5, 25, 37, 25, 45, 29, 47, 33.5, 40]
    static let bUpperBack: [CGFloat] = [48.5, 47, 43.5, 37.5, 37.5, 39, 37, 46, 41, 51, 48.5, 53]
    static let bLats: [CGFloat] = [36, 44, 33, 47, 34, 58, 38, 70, 44, 77, 46, 65, 43, 55, 38.5, 51]
    static let bTriceps: [CGFloat] = [26, 48, 23.5, 56, 23, 65, 26.5, 69, 30.5, 62, 31.5, 51]
    static let bForearms: [CGFloat] = [23, 71, 20.5, 80, 18.5, 92, 21, 94, 25.5, 84, 28.5, 73]
    static let bLowerBack: [CGFloat] = [49, 58, 46.5, 62, 45, 75, 46.5, 86, 49, 88]
    static let bAbductors: [CGFloat] = [46, 86, 39, 84, 35, 90, 41.5, 90, 47.5, 90]
    static let bGlutes: [CGFloat] = [49, 93, 41, 91, 35, 96, 34.5, 107, 39, 113, 46, 113, 49, 107]
    static let bHamstrings: [CGFloat] = [47, 117, 39, 116, 35, 121, 35, 138, 38, 148, 42, 148, 45, 138, 47, 127]
    static let bCalves: [CGFloat] = [37, 152, 34.5, 162, 35, 175, 38, 180, 42, 176, 44, 164, 43, 152]

    static let regions: [BodyMapRegion] = [
        BodyMapRegion(id: "f-traps", group: "traps", part: nil, front: true, pts: fTraps),
        BodyMapRegion(id: "f-shoulders", group: "shoulders", part: nil, front: true, pts: fDelts),
        BodyMapRegion(id: "f-chest", group: "chest", part: nil, front: true, pts: fChest),
        BodyMapRegion(id: "f-biceps", group: "biceps", part: nil, front: true, pts: fBiceps),
        BodyMapRegion(id: "f-forearms", group: "forearms", part: nil, front: true, pts: fForearms),
        BodyMapRegion(id: "f-abs", group: "abs", part: nil, front: true, pts: fAbs),
        BodyMapRegion(id: "f-obliques", group: "abs", part: nil, front: true, pts: fObliques),
        BodyMapRegion(id: "f-quads", group: "quads", part: nil, front: true, pts: fQuads),
        BodyMapRegion(id: "f-adductors", group: "adductors", part: nil, front: true, pts: fAdductors),
        BodyMapRegion(id: "f-calves", group: "calves", part: nil, front: true, pts: fShins),
        BodyMapRegion(id: "b-traps", group: "traps", part: nil, front: false, pts: bTraps),
        BodyMapRegion(id: "b-shoulders", group: "shoulders", part: nil, front: false, pts: bDelts),
        BodyMapRegion(id: "b-upperback", group: "back", part: "upper back", front: false, pts: bUpperBack),
        BodyMapRegion(id: "b-lats", group: "back", part: "lats", front: false, pts: bLats),
        BodyMapRegion(id: "b-triceps", group: "triceps", part: nil, front: false, pts: bTriceps),
        BodyMapRegion(id: "b-forearms", group: "forearms", part: nil, front: false, pts: bForearms),
        BodyMapRegion(id: "b-lowerback", group: "lower back", part: nil, front: false, pts: bLowerBack),
        BodyMapRegion(id: "b-abductors", group: "abductors", part: nil, front: false, pts: bAbductors),
        BodyMapRegion(id: "b-glutes", group: "glutes", part: nil, front: false, pts: bGlutes),
        BodyMapRegion(id: "b-hamstrings", group: "hamstrings", part: nil, front: false, pts: bHamstrings),
        BodyMapRegion(id: "b-calves", group: "calves", part: nil, front: false, pts: bCalves),
    ]

    /// A smooth closed curve through the points (Catmull-Rom as cubic Beziers), scaled into rect.
    static func smooth(_ pts: [CGFloat], in rect: CGRect, mirrored: Bool) -> Path {
        let n = pts.count / 2
        var path = Path()
        guard n >= 3 else { return path }
        let sx = rect.width / width
        let sy = rect.height / height
        func pt(_ i: Int) -> CGPoint {
            let k = ((i % n) + n) % n
            let x = mirrored ? width - pts[2 * k] : pts[2 * k]
            return CGPoint(x: rect.minX + x * sx, y: rect.minY + pts[2 * k + 1] * sy)
        }
        path.move(to: pt(0))
        for i in 0..<n {
            let p0 = pt(i - 1)
            let p1 = pt(i)
            let p2 = pt(i + 1)
            let p3 = pt(i + 2)
            let c1 = CGPoint(x: p1.x + (p2.x - p0.x) / 6, y: p1.y + (p2.y - p0.y) / 6)
            let c2 = CGPoint(x: p2.x - (p3.x - p1.x) / 6, y: p2.y - (p3.y - p1.y) / 6)
            path.addCurve(to: p2, control1: c1, control2: c2)
        }
        path.closeSubpath()
        return path
    }

    /// The silhouette: both halves of the outline as one closed curve, plus the head.
    static func silhouette(in rect: CGRect) -> Path {
        let n = outline.count / 2
        var both: [CGFloat] = outline
        for i in stride(from: n - 2, through: 1, by: -1) {
            both.append(width - outline[2 * i])
            both.append(outline[2 * i + 1])
        }
        var path = smooth(both, in: rect, mirrored: false)
        let sx = rect.width / width
        let sy = rect.height / height
        path.addEllipse(in: CGRect(x: rect.minX + 40.5 * sx, y: rect.minY + 3 * sy, width: 19 * sx, height: 22 * sy))
        return path
    }
}

/// One region, both sides of the body.
struct BodyRegionShape: Shape {
    let pts: [CGFloat]

    func path(in rect: CGRect) -> Path {
        var p = BodyMapShapes.smooth(pts, in: rect, mirrored: false)
        p.addPath(BodyMapShapes.smooth(pts, in: rect, mirrored: true))
        return p
    }
}

struct BodySilhouetteShape: Shape {
    func path(in rect: CGRect) -> Path { BodyMapShapes.silhouette(in: rect) }
}

/// The state of one region, from the muscle (and its finer part when there is one).
struct BodyRegionState {
    let fatigue: Double?
    let readySets: Double
    let state: String?          // heavy / recovering / recovered, nil = no sets in 120 days
    let readyInH: Double?
    let name: String

    /// Recovered: green, a little stronger as fatigue nears the ready line. Above it: yellow at the line -> red at 3.5x.
    var fill: Color {
        guard let f = fatigue, state != nil else { return Color(.systemGray4).opacity(0.6) }
        let x = f / max(readySets, 0.1)
        if x < 1 || (readyInH ?? 0) < 1 { return Color.green.opacity(0.3 + 0.35 * min(x, 1)) }
        let t = min((x - 1) / 2.5, 1)
        return Color(hue: 0.15 * (1 - t), saturation: 0.85, brightness: 0.95)
    }

    var a11yValue: String {
        switch state {
        case "heavy": return "Heavy week: rest or go light"
        case "recovering": return "Recovering, ready in about \(Int((readyInH ?? 0).rounded(.up))) hours"
        case "recovered": return "Recovered"
        default: return "No sets in the last 120 days"
        }
    }
}

/// What the map colours (a "Show" menu row on the map; one choice, no segmented control).
enum BodyMapMode: String, CaseIterable {
    case focus, recovery, volume, since, comp

    var title: String {
        switch self {
        case .focus: return "Needs a look"
        case .recovery: return "Recovery"
        case .volume: return "Weekly volume"
        case .since: return "Time since trained"
        case .comp: return "Body composition"
        }
    }
}

/// The fills of the non-recovery modes.
enum BodyMapPalette {
    static let none = Color(.systemGray4).opacity(0.6)

    /// Hard sets in the last 7 days against the weekly range: ~10-20 hard sets per muscle a week is the common
    /// evidence-based range (Schoenfeld, Ogborn & Krieger 2017 dose-response meta-analysis; Baz-Valle et al. 2022);
    /// under 5 ('low' in the muscle_load setting) is the maintenance end.
    static func volume(_ sets: Double?, lo: Double, hi: Double, low: Double) -> Color {
        guard let s = sets else { return none }
        if s > hi { return Color.red.opacity(0.75) }
        if s >= lo { return Color.green.opacity(0.6) }
        if s >= low { return Color.blue.opacity(0.55) }
        return Color.blue.opacity(0.22)
    }

    /// Days since the last hard set: strength and size hold for ~3 weeks off and decline after (Bosquet et al. 2013
    /// detraining meta-analysis; Ogasawara et al. 2013: 3-week breaks, retrained, end like continuous training), and
    /// the first session back after 2+ weeks brings more soreness (repeated-bout effect fades; McHugh 2003).
    static func since(_ days: Double?) -> Color {
        guard let d = days else { return none }
        if d <= 3 { return Color.green.opacity(0.6) }
        if d <= 7 { return Color.yellow.opacity(0.75) }
        if d <= 20 { return Color.orange.opacity(0.8) }
        return Color.purple.opacity(0.5)
    }

    /// The region's 30-day muscle-mass trend (gaining / losing only when the 90 % interval excludes zero).
    static func comp(_ direction: String?) -> Color {
        switch direction {
        case "gaining": return Color.green.opacity(0.6)
        case "losing": return Color.orange.opacity(0.8)
        case "steady": return Color.teal.opacity(0.3)
        default: return none
        }
    }

    static func compWord(_ direction: String?) -> String {
        switch direction {
        case "gaining": return "gaining"
        case "losing": return "losing"
        case "steady": return "steady (within noise)"
        default: return "too few weigh-ins"
        }
    }
}

struct BodyMapView: View {
    @ObservedObject var model: TrainingModel
    /// default "Needs a look": every dimension at once, no switching; the menu colours by one dimension
    @AppStorage("trainingMapMode2") private var mode = BodyMapMode.focus.rawValue

    private var mm: BodyMapMode { BodyMapMode(rawValue: mode) ?? .focus }
    /// Weekly volume over the last 7 days or as a 4-week average (#279): one light week vs a steady pattern.
    @AppStorage("trainingMapVolumeSpan") private var span = "7d"
    private var avg4: Bool { span == "4w" }

    /// A muscle's weekly hard sets for the volume mode: the last 7 days, or the mean of the last 4 rolling weeks
    /// (muscle_state 'weeks', oldest first, the last entry = the last 7 days).
    private func weekly(_ m: [String: Any]) -> Double? {
        guard avg4 else { return TrainingView.num(m["sets_7d"]) }
        let w = (m["weeks"] as? [Any] ?? []).map { TrainingView.num($0) ?? 0 }
        guard w.count >= 4 else { return TrainingView.num(m["sets_7d"]) }
        return (w.suffix(4).reduce(0, +) / 4 * 10).rounded() / 10
    }

    /// "Needs a look": the muscle's most notable flag across recovery / volume / time since / body / strength
    /// (analysis.training_dims): orange attention, yellow worth a look, calm green fine, grey not trained.
    private func focusFill(_ group: String) -> Color {
        guard let m = byGroup[group] else { return BodyMapPalette.none }
        let level: Double = TrainingView.num(m["focus_level"]) ?? 0
        if level >= 2 { return Color.orange.opacity(0.85) }
        if level >= 1 { return Color.yellow.opacity(0.7) }
        return Color.green.opacity(0.4)
    }

    private func focusWhy(_ group: String) -> String {
        guard let m = byGroup[group], let k = m["focus_dim"] as? String,
              let d = (m["dims"] as? [String: Any])?[k] as? [String: Any] else { return "Nothing needs a look" }
        return TrainingDims.title(k) + ": " + (d["why"] as? String ?? "")
    }

    private var byGroup: [String: [String: Any]] {
        var d: [String: [String: Any]] = [:]
        for m in model.muscles { if let k = m["muscle"] as? String { d[k] = m } }
        return d
    }

    private var parts: [String: [String: Any]] {
        var d: [String: [String: Any]] = [:]
        let all = model.muscle["parts"] as? [String: Any] ?? [:]
        for (_, v) in all {
            for p in v as? [[String: Any]] ?? [] { if let k = p["part"] as? String { d[k] = p } }
        }
        return d
    }

    private var lo: Double { TrainingView.num(model.range["lo"]) ?? 10 }
    private var hi: Double { TrainingView.num(model.range["hi"]) ?? 20 }
    private var low: Double { TrainingView.num(model.range["low"]) ?? 5 }

    func state(_ r: BodyMapRegion) -> BodyRegionState {
        let m = byGroup[r.group]
        let p = r.part.flatMap { parts[$0] }
        let ready = TrainingView.num(m?["ready_sets"]) ?? 2
        let name = (r.part ?? r.group).capitalized
        guard let m else { return BodyRegionState(fatigue: nil, readySets: ready, state: nil, readyInH: nil, name: name) }
        let f = TrainingView.num(p?["fatigue"]) ?? TrainingView.num(m["fatigue"])
        let rin = p != nil ? TrainingView.num(p?["ready_in_h"]) : TrainingView.num(m["ready_in_h"])
        return BodyRegionState(fatigue: f, readySets: ready, state: m["state"] as? String, readyInH: rin, name: name)
    }

    /// Weekly hard sets for a region (lats / upper back from their finer part over 7 days; parts carry no weekly
    /// history, so the 4-week average reads the whole group).
    private func sets(_ r: BodyMapRegion) -> Double? {
        guard let m = byGroup[r.group] else { return nil }
        if !avg4, let p = r.part.flatMap({ parts[$0] }) { return TrainingView.num(p["sets_7d"]) }
        return weekly(m)
    }

    private func days(_ group: String) -> Double? { TrainingView.num(byGroup[group]?["hours_since"]).map { $0 / 24 } }

    private func compDirection(_ group: String) -> String? {
        guard let k = model.regionKey(ofMuscle: group), let reg = model.region(k) else { return nil }
        return ((reg["trend"] as? [String: Any])?["30"] as? [String: Any])?["direction"] as? String
    }

    private func fill(_ r: BodyMapRegion) -> Color {
        switch mm {
        case .focus: return focusFill(r.group)
        case .recovery: return state(r).fill
        case .volume: return BodyMapPalette.volume(sets(r), lo: lo, hi: hi, low: low)
        case .since: return BodyMapPalette.since(days(r.group))
        case .comp: return BodyMapPalette.comp(compDirection(r.group))
        }
    }

    private func a11yValue(_ r: BodyMapRegion) -> String {
        var s: String
        switch mm {
        case .focus: s = byGroup[r.group] == nil ? "No sets in the last 120 days" : focusWhy(r.group)
        case .recovery: s = state(r).a11yValue
        case .volume: s = sets(r).map { "\(Fmt.num($0)) hard sets \(avg4 ? "a week over 4 weeks" : "this week"), target \(Fmt.num(lo)) to \(Fmt.num(hi))" } ?? "No sets in the last 120 days"
        case .since: s = days(r.group).map { "Last trained \(Int($0.rounded())) days ago" } ?? "No sets in the last 120 days"
        case .comp: s = "Muscle mass " + BodyMapPalette.compWord(compDirection(r.group))
        }
        if mm != .comp && model.easeBack(r.group) { s += ". Ease back in: start lighter next session" }
        return s
    }

    private var recovering: [[String: Any]] {
        model.muscles.filter { ($0["state"] as? String) == "recovering" }
    }

    var body: some View {
        VStack(spacing: 10) {
            PickerRow(label: "Colour by", selection: $mode, options: BodyMapMode.allCases.map { ($0.rawValue, $0.title) })
            if mm == .volume {
                PickerRow(label: "Weeks", selection: $span, options: [("7d", "Last 7 days"), ("4w", "4-week average")])
            }
            HStack(alignment: .top, spacing: 8) {
                figure(front: true)
                figure(front: false)
            }
            .frame(maxWidth: 360)
            muscleChips
            legend
            caption
            if let g = model.selGroup {
                TrainingGroupCard(model: model, key: g)
                    .transition(.opacity)
            }
        }
        .padding(.vertical, 4)
        .animation(.easeInOut(duration: 0.2), value: model.selGroup)
        .animation(.easeInOut(duration: 0.2), value: model.selMuscle)
        .animation(.easeInOut(duration: 0.2), value: mode)
        .animation(.easeInOut(duration: 0.2), value: span)
        .sensoryFeedback(.selection, trigger: model.selMuscle)
        .sensoryFeedback(.selection, trigger: model.selGroup)
    }

    private func figure(front: Bool) -> some View {
        VStack(spacing: 2) {
            ZStack {
                BodySilhouetteShape().fill(Color(.systemGray5))
                ForEach(BodyMapShapes.regions.filter { $0.front == front }) { r in regionView(r) }
                GeometryReader { geo in
                    ForEach(badges(front: front)) { b in
                        Group {
                            if let sym = b.symbol {
                                Image(systemName: sym).font(.system(size: 9, weight: .bold))
                            } else {
                                Text(b.text).font(.system(size: 9, weight: .bold)).monospacedDigit()
                            }
                        }
                            .foregroundStyle(b.color)
                            .padding(.horizontal, 3).padding(.vertical, 1)
                            .background(Capsule().fill(Color(.systemBackground).opacity(0.85)))
                            .position(x: b.at.x / BodyMapShapes.width * geo.size.width,
                                      y: b.at.y / BodyMapShapes.height * geo.size.height)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
            }
            .aspectRatio(BodyMapShapes.width / BodyMapShapes.height, contentMode: .fit)
            Text(front ? "Front" : "Back").font(.caption2).foregroundStyle(.secondary)
        }
    }

    private func regionView(_ r: BodyMapRegion) -> some View {
        let shape = BodyRegionShape(pts: r.pts)
        let heavy = mm == .recovery && state(r).state == "heavy"
        let inGroup: Bool? = model.selGroup.map { model.groupMuscles($0).contains(r.group) }
        let selected = model.selMuscle == r.group
        let ease = mm != .comp && model.easeBack(r.group)
        return shape.fill(fill(r))
            .opacity(inGroup == false ? 0.25 : 1)
            .overlay(shape.stroke(heavy ? Color.red : Color(.systemBackground).opacity(0.5), lineWidth: heavy ? 2 : 0.5))
            .overlay {
                if ease { shape.stroke(Color.orange, style: StrokeStyle(lineWidth: 1.6, dash: [3, 2])) }
            }
            .overlay {
                if inGroup == true { shape.stroke(Color.primary, lineWidth: selected ? 2.4 : 1.2) }
            }
            .contentShape(shape)
            .onTapGesture { model.tapMuscle(r.group) }
            .accessibilityElement()
            .accessibilityLabel(state(r).name)
            .accessibilityValue(a11yValue(r))
            .accessibilityAddTraits(.isButton)
    }

    /// One small label per muscle (on its front region when it has one): hours to ready / ease-back %, sets this
    /// week, days since, or the region's 30-day muscle change.
    struct Badge: Identifiable {
        let id: String
        let text: String
        let at: CGPoint
        var color: Color = .primary
        var symbol: String? = nil
    }

    private func anchor(_ group: String, front: Bool) -> BodyMapRegion? {
        let rs = BodyMapShapes.regions.filter { $0.group == group }
        guard let r = rs.first(where: { $0.front }) ?? rs.first, r.front == front else { return nil }
        return r
    }

    private func badges(front: Bool) -> [Badge] {
        var out: [Badge] = []
        switch mm {
        case .focus:
            for m in model.muscles {
                guard let g = m["muscle"] as? String, let r = anchor(g, front: front),
                      let k = m["focus_dim"] as? String else { continue }
                let level = TrainingView.num(m["focus_level"]) ?? 0
                out.append(Badge(id: r.id, text: TrainingDims.letter(k), at: r.centroid,
                                 color: level >= 2 ? Color.red : Theme.warn, symbol: TrainingDims.symbol(k)))
            }
        case .recovery:
            for m in model.muscles {
                guard let g = m["muscle"] as? String, let r = anchor(g, front: front) else { continue }
                if (m["state"] as? String) == "recovering", let h = TrainingView.num(m["ready_in_h"]) {
                    out.append(Badge(id: r.id, text: "\(Int(h.rounded(.up)))h", at: r.centroid))
                } else if m["ease_back"] as? Bool == true {
                    let pct = TrainingView.num(m["ease_pct"]).map { "\(Int($0))%" } ?? "lighter"
                    out.append(Badge(id: r.id, text: "↓" + pct, at: r.centroid, color: .orange))
                }
            }
        case .volume:
            for m in model.muscles {
                guard let g = m["muscle"] as? String, let r = anchor(g, front: front),
                      let s = weekly(m) else { continue }
                out.append(Badge(id: r.id, text: Fmt.num(s), at: r.centroid))
            }
        case .since:
            for m in model.muscles {
                guard let g = m["muscle"] as? String, let r = anchor(g, front: front),
                      let h = TrainingView.num(m["hours_since"]) else { continue }
                out.append(Badge(id: r.id, text: "\(Int((h / 24).rounded()))d", at: r.centroid,
                                 color: m["ease_back"] as? Bool == true ? .orange : .primary))
            }
        case .comp:
            for (region, muscle) in [("arms", "biceps"), ("legs", "quads"), ("torso", "chest")] {
                guard let r = anchor(muscle, front: front), let reg = model.region(region),
                      let t = (reg["trend"] as? [String: Any])?["30"] as? [String: Any],
                      let c = TrainingView.num(t["change_kg"]) else { continue }
                out.append(Badge(id: r.id, text: TrainingGroupCard.signed(c), at: r.centroid))
            }
        }
        return out
    }

    private var legendItems: [(Color, String, Bool)] {   // swatch, words, dashed outline
        let ease = (Color.orange, "Ease back in", true)
        switch mm {
        case .focus:
            return [(Color.orange.opacity(0.85), "Needs attention", false), (Color.yellow.opacity(0.7), "Worth a look", false),
                    (Color.green.opacity(0.4), "Fine", false), ease, (BodyMapPalette.none, "Not trained", false)]
        case .recovery:
            return [(Color.green.opacity(0.5), "Recovered", false),
                    (Color(hue: 0.08, saturation: 0.85, brightness: 0.95), "Recovering", false),
                    (Color.red, "Heavy week", true), ease, (BodyMapPalette.none, "Not trained", false)]
        case .volume:
            return [(Color.blue.opacity(0.22), "Under \(Fmt.num(low))", false),
                    (Color.blue.opacity(0.55), "\(Fmt.num(low))-\(Fmt.num(lo - 1))", false),
                    (Color.green.opacity(0.6), "\(Fmt.num(lo))-\(Fmt.num(hi)) target", false),
                    (Color.red.opacity(0.75), "Over \(Fmt.num(hi))", false), ease,
                    (BodyMapPalette.none, "Not trained", false)]
        case .since:
            return [(Color.green.opacity(0.6), "0-3 days", false), (Color.yellow.opacity(0.75), "4-7 days", false),
                    (Color.orange.opacity(0.8), "1-3 weeks", false), (Color.purple.opacity(0.5), "3+ weeks", false),
                    ease, (BodyMapPalette.none, "Not trained", false)]
        case .comp:
            return [(Color.green.opacity(0.6), "Gaining", false), (Color.teal.opacity(0.3), "Steady (noise)", false),
                    (Color.orange.opacity(0.8), "Losing", false), (BodyMapPalette.none, "No scale data", false)]
        }
    }

    /// Every muscle as a 44 pt chip under the figures (#4580): adductors, front traps, lower back, abs and obliques are
    /// 4-22 pt wide on the map, below the tap minimum, so a tap there often lands on the silhouette or a neighbour.
    private var muscleChips: some View {
        let firsts: [BodyMapRegion] = BodyMapShapes.regions.reduce(into: []) { acc, r in
            if !acc.contains(where: { $0.group == r.group }) { acc.append(r) }
        }
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(firsts) { r in
                    let selected = model.selMuscle == r.group
                    Button { model.tapMuscle(r.group) } label: {
                        HStack(spacing: 4) {
                            Circle().fill(fill(r)).frame(width: 10, height: 10)
                            Text(r.group.capitalized).font(.caption)
                        }
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(Capsule().fill(Color(.secondarySystemBackground)))
                        .overlay(Capsule().stroke(Color.primary, lineWidth: selected ? 1.5 : 0))
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(r.group.capitalized)
                    .accessibilityValue(a11yValue(r))
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .padding(.horizontal, 2)
        }
    }

    private var legend: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 98), spacing: 6, alignment: .leading)], alignment: .leading, spacing: 4) {
            ForEach(Array(legendItems.enumerated()), id: \.offset) { _, it in
                HStack(spacing: 4) {
                    if it.2 {
                        RoundedRectangle(cornerRadius: 2)
                            .stroke(it.0, style: StrokeStyle(lineWidth: 1.6, dash: it.1 == "Heavy week" ? [] : [3, 2]))
                            .frame(width: 12, height: 10)
                    } else {
                        RoundedRectangle(cornerRadius: 2).fill(it.0).frame(width: 12, height: 10)
                    }
                    Text(it.1).font(.caption2).lineLimit(1).minimumScaleFactor(0.8)
                }
            }
            if mm == .focus {
                ForEach(TrainingDims.order, id: \.self) { k in
                    HStack(spacing: 4) {
                        Image(systemName: TrainingDims.symbol(k)).font(.caption2.weight(.semibold)).frame(width: 14)
                        Text(TrainingDims.title(k)).font(.caption2).lineLimit(1).minimumScaleFactor(0.8)
                    }
                }
            }
        }
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .combine)
    }

    private func names(_ ms: [[String: Any]]) -> String {
        ms.compactMap { ($0["muscle"] as? String)?.capitalized }.joined(separator: ", ")
    }

    /// The mode in a sentence: what the colours mean and what stands out today.
    private var caption: some View {
        let ease = model.muscles.filter { $0["ease_back"] as? Bool == true }
        let pctNum: Double? = ease.first.flatMap { TrainingView.num($0["ease_pct"]) }
        let pct: String = pctNum.map { "~\(Int($0)) %" } ?? "lighter"
        let easeNames: String = names(ease)
        let easeText: String = ease.isEmpty ? ""
            : " Ease back in (dashed): \(easeNames): first session after a break at full volume, so start the next one at \(pct) of the last top set."
        var text: String
        switch mm {
        case .focus:
            var lines: [String] = []
            for k in TrainingDims.focusOrder {
                let ms = model.muscles.filter { ($0["focus_dim"] as? String) == k }
                if ms.isEmpty { continue }
                let title: String = TrainingDims.title(k)
                lines.append("\(title): \(names(ms))")
            }
            text = lines.isEmpty ? "Nothing needs a look: every trained muscle is fine on all five."
                : "The symbol on a muscle is what flagged it. " + lines.joined(separator: "; ") + "."
            text += easeText
        case .recovery:
            let parts = recovering.compactMap { m -> String? in
                guard let g = m["muscle"] as? String, let h = TrainingView.num(m["ready_in_h"]) else { return nil }
                return "\(g.capitalized) ~\(Int(h.rounded(.up))) h"
            }
            let heavy = model.muscles.filter { ($0["state"] as? String) == "heavy" }
            text = parts.isEmpty ? "Every trained muscle is under the ready line." : "Ready in: " + parts.joined(separator: " · ") + "."
            if !heavy.isEmpty { text += " Heavy week: " + names(heavy) + "." }
            text += easeText
        case .volume:
            let under = model.muscles.filter { (weekly($0) ?? 0) < lo }
            let over = model.muscles.filter { (weekly($0) ?? 0) > hi }
            text = (avg4 ? "Hard sets a week averaged over the last 4 weeks" : "Hard sets in the last 7 days")
                + " (the number on each muscle) against \(Fmt.num(lo))-\(Fmt.num(hi)) a week."
            text += under.isEmpty ? " None under the range." : " Under: " + names(under) + "."
            if !over.isEmpty { text += " Over: " + names(over) + "." }
            text += easeText
        case .since:
            let long = model.muscles.filter { (TrainingView.num($0["hours_since"]) ?? 0) > 7 * 24 }
            text = "Days since each muscle's last hard set. Size and strength hold for ~3 weeks off."
            if !long.isEmpty { text += " Over a week: " + names(long) + "." }
            text += easeText
        case .comp:
            let rs = ["arms", "legs", "torso"].compactMap { k -> String? in
                guard let reg = model.region(k), let t = (reg["trend"] as? [String: Any])?["30"] as? [String: Any],
                      let c = TrainingView.num(t["change_kg"]) else { return nil }
                let word: String = BodyMapPalette.compWord(t["direction"] as? String)
                let sign: String = c > 0 ? "+" : ""
                return "\(k.capitalized) \(word) (\(sign)\(Fmt.num(c)) kg)"
            }
            let joined: String = rs.joined(separator: ", ")
            text = rs.isEmpty ? "No segmental weigh-ins in the last 120 days."
                : "Withings muscle mass by segment, last 30 days: \(joined). Arms: biceps, triceps, forearms; legs: hips down; the rest is torso."
        }
        return Text(text + " Tap a muscle to highlight its group.")
            .font(.caption).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
    }
}


/// A small body figure (front or back, whichever shows the muscles) with the given muscle groups filled in a colour:
/// the list's group headers and muscle rows (2026-12-06), from the big map's shapes.
struct MiniBodyMap: View {
    let groups: [String]
    let color: Color

    private var front: Bool {
        let rs = BodyMapShapes.regions.filter { groups.contains($0.group) }
        return rs.isEmpty || rs.contains { $0.front }
    }

    var body: some View {
        let f = front
        ZStack {
            BodySilhouetteShape().fill(Color(.systemGray5))
            ForEach(BodyMapShapes.regions.filter { $0.front == f }) { r in
                BodyRegionShape(pts: r.pts)
                    .fill(groups.contains(r.group) ? color : Color(.systemGray4).opacity(0.5))
            }
        }
        .aspectRatio(BodyMapShapes.width / BodyMapShapes.height, contentMode: .fit)
        .frame(width: 22, height: 46)
        .accessibilityHidden(true)
    }
}
