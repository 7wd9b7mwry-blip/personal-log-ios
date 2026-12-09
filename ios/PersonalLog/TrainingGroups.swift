import SwiftUI
import Charts

/// Log > Training's muscle groups (2026-12-06): the list under the body map grouped by the payload's groups (Arms,
/// Shoulders, Chest, Back, Core, Legs; analysis.training_regions), a header per group with its summary that opens the
/// group and highlights it on the map, and the inline card the map shows for the highlighted group: each muscle's
/// state, weekly sets against the range, last trained and the ease-back advice, then the Withings segment's body
/// composition (latest, 30-day and since-shift trends with 90 % intervals, left / right) next to that segment's
/// training volume as a plain pattern line, and Details for the muscle.
struct TrainingListGroup: Identifiable {
    let id: String
    let name: String
    let names: [String]               // every muscle in the group, trained or not
    let muscles: [[String: Any]]      // the trained ones, in the payload's order
}

extension TrainingModel {
    var listGroups: [TrainingListGroup] {
        var out: [TrainingListGroup] = []
        var seen = Set<String>()
        for g in groups {
            let key = g["key"] as? String ?? ""
            let names = g["muscles"] as? [String] ?? []
            seen.formUnion(names)
            let ms = muscles.filter { names.contains($0["muscle"] as? String ?? "") }
            out.append(TrainingListGroup(id: key, name: g["name"] as? String ?? key.capitalized, names: names, muscles: ms))
        }
        let rest = muscles.filter { !seen.contains($0["muscle"] as? String ?? "") }
        if !rest.isEmpty {
            out.append(TrainingListGroup(id: "other", name: "Other", names: rest.compactMap { $0["muscle"] as? String }, muscles: rest))
        }
        return out
    }

    /// "Recovering: Biceps ~10 h" / "Heavy week: Chest" / "Recovered", for a set of muscles.
    static func stateSummary(_ ms: [[String: Any]]) -> (String, Color) {
        let heavy = ms.filter { ($0["state"] as? String) == "heavy" }
        if !heavy.isEmpty {
            return ("Heavy week: " + heavy.compactMap { ($0["muscle"] as? String)?.capitalized }.joined(separator: ", "), .red)
        }
        let rec = ms.filter { ($0["state"] as? String) == "recovering" }
        if !rec.isEmpty {
            let t = rec.compactMap { m -> String? in
                guard let n = m["muscle"] as? String else { return nil }
                return n.capitalized + (TrainingView.num(m["ready_in_h"]).map { " ~\(Int($0.rounded(.up))) h" } ?? "")
            }
            return ("Recovering: " + t.joined(separator: ", "), .orange)
        }
        return ("Recovered", .green)
    }
}

/// A group's header row in the list: its state, this week's sets per muscle against the range, ease-back muscles.
/// Tap: open / close and highlight on the map; the figure button also scrolls up to the map.
struct TrainingGroupHeader: View {
    @ObservedObject var model: TrainingModel
    let g: TrainingListGroup

    /// the group's highest focus level among its trained muscles
    static func groupColor(_ g: TrainingListGroup) -> Color {
        if g.muscles.isEmpty { return TrainingDims.focusColor(nil) }
        let levels: [Double] = g.muscles.map { TrainingView.num($0["focus_level"]) ?? 0 }
        return TrainingDims.focusColor(levels.max())
    }

    static func setsText(avg: Double, lo: Double, hi: Double, trained: Int, of total: Int) -> String {
        let a: String = Fmt.num((avg * 10).rounded() / 10)
        return "\(a) hard sets per muscle this week (\(Fmt.num(lo))-\(Fmt.num(hi))) · \(trained) of \(total) trained"
    }

    var body: some View {
        let open = model.expanded.contains(g.id)
        let highlighted = model.selGroup == g.id
        let (state, color) = TrainingModel.stateSummary(g.muscles)
        let sets = g.muscles.compactMap { TrainingView.num($0["sets_7d"]) }
        let lo = TrainingView.num(model.range["lo"]) ?? 10
        let hi = TrainingView.num(model.range["hi"]) ?? 20
        let ease = g.muscles.filter { $0["ease_back"] as? Bool == true }.compactMap { ($0["muscle"] as? String)?.capitalized }
        let avg = sets.isEmpty ? 0 : sets.reduce(0, +) / Double(sets.count)
        return HStack(alignment: .top, spacing: 8) {
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                .rotationEffect(.degrees(open ? 90 : 0))
                .padding(.top, 3)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Circle().fill(g.muscles.isEmpty ? Color(.systemGray4) : color).frame(width: 8, height: 8)
                    Text(g.name).font(.subheadline.weight(.bold))
                    if !g.muscles.isEmpty {
                        Text(state).font(.caption).foregroundStyle(color).lineLimit(1).minimumScaleFactor(0.8)
                    }
                }
                if g.muscles.isEmpty {
                    Text("No sets in the last 120 days").font(.caption).foregroundStyle(.secondary)
                } else {
                    Text(Self.setsText(avg: avg, lo: lo, hi: hi, trained: g.muscles.count, of: g.names.count))
                        .font(.caption).foregroundStyle(.secondary)
                    DimStrip(dims: TrainingDims.worst(g.muscles), showValues: false)
                        .frame(maxWidth: 220)
                }
                if !ease.isEmpty {
                    Text("Ease back in: " + ease.joined(separator: ", ")).font(.caption).foregroundStyle(.orange)
                }
            }
            Spacer(minLength: 4)
            Button {
                if model.selGroup != g.id || model.selMuscle != nil {
                    model.selGroup = g.id
                    model.selMuscle = nil
                }
                model.scrollTick += 1
            } label: {
                MiniBodyMap(groups: g.names, color: Self.groupColor(g))
                    .padding(2)
                    .background(RoundedRectangle(cornerRadius: 5).stroke(highlighted ? Color.accentColor : Color.clear, lineWidth: 1.5))
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Show \(g.name) on the map")
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .onTapGesture { model.tapGroup(g.id) }
        .listRowBackground(highlighted ? Color.accentColor.opacity(0.08) : nil)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint(open ? "Closes the group" : "Opens the group and highlights it on the map")
    }
}

/// The inline card under the map for the highlighted group (no navigation until Details).
struct TrainingGroupCard: View {
    static func lineText(sets: Double, place: String, lo: Double, hi: Double, ago: String) -> String {
        let last: String = ago.isEmpty ? "" : " · last " + ago
        return "\(Fmt.num(sets)) hard sets this week, \(place) (\(Fmt.num(lo))-\(Fmt.num(hi)))\(last)"
    }

    @ObservedObject var model: TrainingModel
    let key: String

    private var names: [String] {
        let all = model.groupMuscles(key)
        guard let sel = model.selMuscle, all.contains(sel) else { return all }
        return [sel] + all.filter { $0 != sel }
    }

    private var target: String? {
        if let s = model.selMuscle, model.muscleData(s) != nil { return s }
        return names.first { model.muscleData($0) != nil }
    }

    var body: some View {
        let regionKey = model.group(key)?["region"] as? String
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(model.selMuscle.map { $0.capitalized + " · " + model.groupName(key) } ?? model.groupName(key))
                    .font(.headline)
                Spacer()
                Button {
                    model.selGroup = nil
                    model.selMuscle = nil
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Clear the highlight")
            }
            dimsBlock
            ForEach(names, id: \.self) { n in muscleLine(n) }
            if let rk = regionKey, let reg = model.region(rk) {
                Divider()
                RegionCompView(reg: reg)
            } else if regionKey != nil {
                Text("No Withings segmental weigh-ins in the last 120 days.").font(.caption).foregroundStyle(.secondary)
            }
            if let t = target {
                Button {
                    model.openDim = nil
                    model.openMuscle = t
                } label: {
                    Label("Details: \(t.capitalized)", systemImage: "chevron.right.circle")
                        .font(.subheadline.weight(.semibold))
                }
                .buttonStyle(.borderless)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(.secondarySystemBackground)))
    }

    /// The selected muscle's five dimensions, or the group's worst per dimension: the strip (tap a cell for that
    /// dimension's chart), the one that needs a look first with why, then the other four in a line each.
    private var stripDims: [String: [String: Any]] {
        if let s = model.selMuscle, let m = model.muscleData(s) { return TrainingDims.dims(m) }
        return TrainingDims.worst(names.compactMap { model.muscleData($0) })
    }

    private func showDim(_ k: String) {
        let d = stripDims[k]
        guard let muscle = (d?["muscle"] as? String) ?? model.selMuscle ?? target else { return }
        model.openDim = k
        model.openMuscle = muscle
    }

    @ViewBuilder
    private var dimsBlock: some View {
        let dims = stripDims
        if !dims.isEmpty {
            let focus: String? = TrainingDims.focus(dims)
            VStack(alignment: .leading, spacing: 6) {
                DimStrip(dims: dims, showValues: true, onTap: { k in showDim(k) })
                if let f = focus, let d = dims[f] {
                    TrainingDimWhy(key: f, d: d, prominent: true)
                } else {
                    Text("Nothing needs a look: recovered, trained recently, no falling trend.")
                        .font(.subheadline).foregroundStyle(Theme.good)
                }
                ForEach(TrainingDims.order.filter { $0 != focus }, id: \.self) { k in
                    if let d = dims[k] { TrainingDimWhy(key: k, d: d, prominent: false) }
                }
                Text("Tap a symbol for its chart.").font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    private func muscleLine(_ n: String) -> some View {
        let m = model.muscleData(n)
        let selected = model.selMuscle == n
        return Button {
            model.selMuscle = selected ? nil : n
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Circle().fill(m == nil ? Color(.systemGray4) : MuscleRow.color(m?["state"] as? String)).frame(width: 7, height: 7)
                    Text(n.capitalized).font(.subheadline.weight(selected ? .bold : .medium)).foregroundStyle(.primary)
                    Spacer()
                    if let m {
                        Text(m["label"] as? String ?? "").font(.caption).foregroundStyle(MuscleRow.color(m["state"] as? String))
                            .lineLimit(1).minimumScaleFactor(0.75)
                    }
                }
                if let m {
                    DimStrip(dims: TrainingDims.dims(m), showValues: false)
                    if let note = m["note"] as? String {
                        Text((m["ease_back"] as? Bool == true ? "Ease back in. " : "") + note)
                            .font(.caption).foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    Text("No sets in the last 120 days").font(.caption).foregroundStyle(.secondary)
                }
            }
            .multilineTextAlignment(.leading)
            .padding(6)
            .background(RoundedRectangle(cornerRadius: 6).fill(selected ? Color.accentColor.opacity(0.1) : Color.clear))
        }
        .buttonStyle(.borderless)
    }

    static func signed(_ x: Double) -> String {
        let sign: String = x > 0 ? "+" : ""
        return sign + Fmt.num(x)
    }

    static func massText(_ reg: [String: Any]) -> String {
        var s = ""
        if let kg = TrainingView.num(reg["muscle_kg"]) { s = Fmt.num(kg) + " kg" }
        if let f = TrainingView.num(reg["fat_pct"]) { s += " · fat " + Fmt.num(f) + " %" }
        return s
    }

    static func asymText(_ a: [String: Any], left l: Double, right r: Double, arms: Bool) -> String {
        let larger: String = a["larger"] as? String ?? "even"
        let pct: Double = TrainingView.num(a["pct"]) ?? 0
        let part: String = arms ? "arm" : "leg"
        let side: String = larger == "even" ? ": even" : ": \(larger) \(Fmt.num(pct)) % larger"
        return "Right \(part) \(Fmt.num(r)) kg, left \(Fmt.num(l)) kg\(side) (30-day medians)"
    }

    static func shiftText(day d: String, jump j: Double, name: String) -> String {
        let when: String = LogDay.date(d).formatted(.dateTime.month(.abbreviated).day())
        return "\(when): the scale's \(name.lowercased()) estimate jumped \(signed(j)) kg overnight "
            + "(its segment model, not tissue); trends start there."
    }

}

/// A Withings segment's numbers: latest muscle and fat, the 30-day and since-shift trends with 90 % intervals,
/// left / right, the volume pattern line, the shift note and the scrubbable chart.
struct RegionCompView: View {
    let reg: [String: Any]

    private func trendLine(_ t: [String: Any], label: String) -> String? {
        guard let c = TrainingView.num(t["change_kg"]), let lo = TrainingView.num(t["lo_kg"]), let hi = TrainingView.num(t["hi_kg"]) else { return nil }
        let n = TrainingView.num(t["n"]).map { Int($0) } ?? 0
        let word: String = BodyMapPalette.compWord(t["direction"] as? String)
        let sc: String = TrainingGroupCard.signed(c)
        let sl: String = TrainingGroupCard.signed(lo)
        let sh: String = TrainingGroupCard.signed(hi)
        return "\(label): \(sc) kg (90 % \(sl) to \(sh)), \(word) · \(n) weigh-in days"
    }

    var body: some View {
        let name = reg["name"] as? String ?? ""
        let adj = name == "Arms" ? "Arm" : (name == "Legs" ? "Leg" : name)
        let trend = reg["trend"] as? [String: Any] ?? [:]
        let t30 = trend["30"] as? [String: Any]
        let t90 = trend["90"] as? [String: Any]
        let shift = reg["shift"] as? [String: Any]
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text("\(adj) muscle (Withings)").font(.subheadline.weight(.semibold))
                Spacer()
                Text(TrainingGroupCard.massText(reg)).font(.subheadline).monospacedDigit()
            }
            if let t30, let s = trendLine(t30, label: "30 days") {
                Text(s).font(.caption)
            }
            if let t90, let from = t90["from"] as? String, let days = TrainingView.num(t90["days"]),
               let s = trendLine(t90, label: days < 80 ? "Since " + LogDay.date(from).formatted(.dateTime.month(.abbreviated).day()) : "90 days") {
                Text(s).font(.caption).foregroundStyle(.secondary)
            }
            if let a = reg["asym"] as? [String: Any], let l = TrainingView.num(a["left_kg"]), let r = TrainingView.num(a["right_kg"]) {
                Text(TrainingGroupCard.asymText(a, left: l, right: r, arms: name == "Arms"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let p = reg["pattern"] as? String {
                Text(p).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if let shift, let d = shift["day"] as? String, let j = TrainingView.num(shift["jump_kg"]) {
                Text(TrainingGroupCard.shiftText(day: d, jump: j, name: name))
                    .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            BodyCompChart(series: reg["series"] as? [[Any]] ?? [], shift: shift?["day"] as? String,
                          direction: t30?["direction"] as? String)
        }
    }
}

/// The segment's muscle mass per weigh-in day, last 90 days; scrub to read a day. Dashed: the scale's model shift.
struct BodyCompChart: View {
    let series: [[Any]]
    let shift: String?
    let direction: String?
    @State private var sel: Date?

    struct Point: Identifiable {
        let id: Int
        let t: Date
        let kg: Double
    }

    private var points: [Point] {
        var out: [Point] = []
        for a in series {
            guard a.count >= 2, let d = a[0] as? String, let v = TrainingView.num(a[1]) else { continue }
            out.append(Point(id: out.count, t: LogDay.date(d), kg: v))
        }
        return out
    }

    var body: some View {
        let pts = points
        let hit = Scrub.nearest(pts, at: sel, by: { $0.t })
        let line: Color = direction == "gaining" ? .green : (direction == "losing" ? .orange : (direction == "steady" ? .teal : .secondary))
        if pts.count >= 2 {
          ChartBox("Segment muscle") { big in   // full screen like every other chart (app cohesion #305)
            Chart {
                if let s = shift {
                    RuleMark(x: .value("Shift", LogDay.date(s)))
                        .foregroundStyle(Color.secondary)
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                }
                ForEach(pts) { p in
                    LineMark(x: .value("Day", p.t), y: .value("kg", p.kg))
                        .foregroundStyle(line)
                    PointMark(x: .value("Day", p.t), y: .value("kg", p.kg))
                        .foregroundStyle(line)
                        .symbolSize(10)
                }
                if let h = hit {
                    ScrubRule(x: h.t, title: Scrub.day(h.t), lines: [ScrubLine(name: "Muscle", value: Fmt.num(h.kg) + " kg", color: line)])
                }
            }
            .chartXSelection(value: $sel)
            .sensoryFeedback(.selection, trigger: hit?.id)
            .chartYScale(domain: .automatic(includesZero: false))
            .chartYAxisLabel("kg")
            .frame(height: big ? nil : 110)
            .accessibilityElement()
            .accessibilityLabel("Segment muscle mass, last 90 days")
            .accessibilityValue(pts.last.map { "Latest \(Fmt.num($0.kg)) kg" } ?? "")
          }
        }
    }
}


// MARK: - The five dimensions ("Needs a look", analysis.training_dims, migration 20261216203500_training_dims)

enum TrainingDims {
    static let order = ["recovery", "volume", "since", "body", "strength"]
    /// focus order on ties: what can be acted on first (matches the payload's focus_dim)
    static let focusOrder = ["since", "recovery", "strength", "volume", "body"]

    static func letter(_ k: String) -> String {
        switch k {
        case "recovery": return "R"
        case "volume": return "V"
        case "since": return "T"
        case "body": return "B"
        default: return "S"
        }
    }

    /// The cell's picture (SF Symbols): battery = recovery, bars = weekly volume, clock = time since trained,
    /// scale = body composition, dumbbell = strength.
    static func symbol(_ k: String) -> String {
        switch k {
        case "recovery": return "battery.75percent"
        case "volume": return "chart.bar.fill"
        case "since": return "clock.arrow.circlepath"
        case "body": return "scalemass.fill"
        default: return "dumbbell.fill"
        }
    }

    /// The map colour of a focus level (2 attention, 1 worth a look, 0 fine; nil not trained).
    static func focusColor(_ level: Double?) -> Color {
        guard let level else { return Color(.systemGray3) }
        if level >= 2 { return Color.orange }
        if level >= 1 { return Color.yellow }
        return Color.green.opacity(0.7)
    }

    static func title(_ k: String) -> String {
        switch k {
        case "recovery": return "Recovery"
        case "volume": return "Volume"
        case "since": return "Time since trained"
        case "body": return "Body composition"
        default: return "Strength"
        }
    }

    static func color(_ state: String?) -> Color {
        switch state {
        case "good": return Color.green.opacity(0.7)
        case "watch": return Color.yellow.opacity(0.85)
        case "attention": return Color.orange
        default: return Color(.systemGray4)
        }
    }

    static func rank(_ state: String?) -> Int {
        switch state {
        case "attention": return 2
        case "watch": return 1
        case "good": return 0
        default: return -1
        }
    }

    static func dims(_ m: [String: Any]?) -> [String: [String: Any]] {
        var out: [String: [String: Any]] = [:]
        for (k, v) in m?["dims"] as? [String: Any] ?? [:] { if let d = v as? [String: Any] { out[k] = d } }
        return out
    }

    /// Per dimension the worst muscle's entry (its name attached as "muscle"), for a group.
    static func worst(_ ms: [[String: Any]]) -> [String: [String: Any]] {
        var out: [String: [String: Any]] = [:]
        for m in ms {
            let name = m["muscle"] as? String ?? ""
            for (k, d) in dims(m) {
                if out[k] == nil || rank(d["state"] as? String) > rank(out[k]?["state"] as? String) {
                    var e = d
                    e["muscle"] = name
                    out[k] = e
                }
            }
        }
        return out
    }

    static func focus(_ dims: [String: [String: Any]]) -> String? {
        var best: String?
        var r = 0
        for k in focusOrder {
            let x = rank(dims[k]?["state"] as? String)
            if x > r {
                r = x
                best = k
            }
        }
        return best
    }
}

/// Five small cells, R V T B S, coloured good / watch / attention / no data, with the short value under each.
struct DimStrip: View {
    let dims: [String: [String: Any]]
    var showValues = true
    var onTap: ((String) -> Void)?

    var body: some View {
        HStack(alignment: .top, spacing: 4) {
            ForEach(TrainingDims.order, id: \.self) { k in
                if let onTap {
                    Button { onTap(k) } label: { cell(k) }.buttonStyle(.borderless)
                } else {
                    cell(k)
                }
            }
        }
    }

    private func cell(_ k: String) -> some View {
        let d = dims[k]
        let state = d?["state"] as? String
        let value: String = d?["value"] as? String ?? "No data"
        let who: String = (d?["muscle"] as? String).map { $0.capitalized + ": " } ?? ""
        let a11y: String = who + value + ", " + (state ?? "no data")
        return VStack(spacing: 2) {
            Image(systemName: TrainingDims.symbol(k))
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color.black.opacity(0.75))
                .frame(maxWidth: .infinity, minHeight: 20)
                .background(RoundedRectangle(cornerRadius: 4).fill(TrainingDims.color(state)))
            if showValues {
                Text(value)
                    .font(.caption2).monospacedDigit()
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(TrainingDims.title(k))
        .accessibilityValue(a11y)
    }
}

/// One dimension's sentence: the focus one in a tinted box, the rest as a line.
struct TrainingDimWhy: View {
    let key: String
    let d: [String: Any]
    let prominent: Bool

    var body: some View {
        let state = d["state"] as? String
        let who: String = (d["muscle"] as? String).map { $0.capitalized + ": " } ?? ""
        let why: String = d["why"] as? String ?? (d["value"] as? String ?? "")
        let title: String = TrainingDims.title(key) + ". "
        let tint: Color = prominent ? TrainingDims.color(state).opacity(0.18) : Color.clear
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Circle().fill(TrainingDims.color(state)).frame(width: 8, height: 8)
            (Text(title).bold() + Text(who + why))
                .font(prominent ? .subheadline : .caption)
                .foregroundStyle(prominent ? Color.primary : Color.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(prominent ? 8 : 0)
        .background(RoundedRectangle(cornerRadius: 8).fill(tint))
    }
}

/// A muscle's strength over 8 weeks: each session's best set (bodyweight: average reps) against that exercise's 8-week
/// median (%), one line per exercise, secondary exercises dashed and thinner; scrub to read a session.
struct StrengthChart: View {
    let series: [[Any]]
    var height: CGFloat? = 180   // nil: fill (ChartBox full screen)
    @State private var sel: Date?

    struct Point: Identifiable {
        let id: Int
        let t: Date
        let exercise: String
        let pct: Double
        let primary: Bool
    }

    private var points: [Point] {
        var out: [Point] = []
        for a in series {
            guard a.count >= 3, let d = a[0] as? String, let e = a[1] as? String, let v = TrainingView.num(a[2]) else { continue }
            let primary = a.count < 4 || (a[3] as? Bool ?? true)
            out.append(Point(id: out.count, t: LogDay.date(d), exercise: primary ? e : e + " (secondary)", pct: v, primary: primary))
        }
        return out
    }

    private static func lines(_ same: [Point]) -> [ScrubLine] {
        same.map { p in ScrubLine(name: p.exercise, value: TrainingGroupCard.signed(p.pct) + " %", color: Theme.accent) }
    }

    private static func stroke(_ primary: Bool) -> StrokeStyle {
        primary ? StrokeStyle(lineWidth: 2) : StrokeStyle(lineWidth: 1.2, dash: [4, 3])
    }

    var body: some View {
        let pts = points
        let hit = Scrub.nearest(pts, at: sel, by: { $0.t })
        let same: [Point] = hit.map { h in pts.filter { Calendar.current.isDate($0.t, inSameDayAs: h.t) } } ?? []
        if pts.count >= 2 {
            Chart {
                RuleMark(y: .value("Median", 0)).foregroundStyle(Color.secondary.opacity(0.5))
                ForEach(pts) { p in
                    LineMark(x: .value("Day", p.t), y: .value("Percent", p.pct), series: .value("Exercise", p.exercise))
                        .foregroundStyle(by: .value("Exercise", p.exercise))
                        .lineStyle(Self.stroke(p.primary))
                    PointMark(x: .value("Day", p.t), y: .value("Percent", p.pct))
                        .foregroundStyle(by: .value("Exercise", p.exercise))
                        .symbolSize(p.primary ? 14 : 8)
                }
                if let h = hit {
                    ScrubRule(x: h.t, title: Scrub.day(h.t), lines: Self.lines(same))
                }
            }
            .chartXSelection(value: $sel)
            .sensoryFeedback(.selection, trigger: hit?.id)
            .chartYAxisLabel("% vs the exercise's median")
            .chartLegend(position: .bottom, alignment: .leading)
            .frame(height: height)
            .accessibilityElement()
            .accessibilityLabel("Best set per session against each exercise's 8-week median")
        } else {
            Text("Not enough sessions in 8 weeks to draw a trend.").font(.caption).foregroundStyle(.secondary)
        }
    }
}
