import PhotosUI
import SwiftUI

/// Searches > Decisions (the user, 2026-12-10: "Decision expected value ... objectively break it into options with
/// criteria and compute an expected value"). A situation typed here (with screenshots) goes to the PC
/// (scripts/decision_worker.py): the AI structures it (options, weighted criteria, uncertainties, a tree with later
/// decisions) and puts a low / likely / high range with a source on every number; scripts/decision_engine.py solves it
/// (expectimax, Monte Carlo P(best) / interval / downside, tornado, EVPI). Edits recompute here at once (the likely
/// values' expectimax, DecisionMath) and on the PC within seconds (the rest). RPCs: public.app_decisions,
/// app_decision, app_decision_new / save / redo / ask / choose / review / delete.
enum Dec {
    typealias J = [String: Any]
    static func pct(_ v: Double?) -> String { v.map { "\(Int(($0 * 100).rounded())) %" } ?? "–" }
    static func n0(_ v: Double?) -> String { v.map { String(Int($0.rounded())) } ?? "–" }
    static func usd(_ v: Double?) -> String { v.map { "$" + Int($0.rounded()).formatted() } ?? "–" }
    static func pending(_ s: String?) -> Bool { ["queued", "structuring", "estimating", "computing"].contains(s ?? "") }
    static func ago(_ v: Any?) -> String {
        guard let d = Hunt.date(v) else { return "" }
        return d.formatted(.relative(presentation: .named))
    }

    /// "N reviewed, Brier ..." once 3 decisions are reviewed (the calibration nudge, 2026-12-10); nothing before.
    static func calibration(_ c: J, reviewed: Int) -> String? {
        guard reviewed >= 3 else { return nil }
        var t = "\(reviewed) reviewed"
        if let n = Hunt.int(c["n_uncertainties"]), n > 0, let b = Hunt.num(c["brier"]) {
            t += ", Brier " + String(format: "%.2f", b) + " over \(n) uncertainties (0 = perfect, 0.5 = a coin flip on a yes / no)"
        }
        if let s = Hunt.num(c["satisfaction"]) { t += "; satisfaction " + String(format: "%.1f", s) + " / 5" }
        return t + "."
    }

    /// An option's simulation line: range, P(best), best in N of K models, downside, expected dollars and (careful)
    /// the certainty equivalent.
    static func simLine(_ o: J, _ sim: J, _ mc: String?, k: Int) -> String {
        var t = "range " + n0(Hunt.num(sim["lo"])) + "–" + n0(Hunt.num(sim["hi"]))
        t += " · best in " + pct(Hunt.num(sim["p_best"]))
        if k > 1, let n = Hunt.int(o["best_in"]) { t += " · best in \(n) of \(k) models" }
        t += " · downside " + n0(Hunt.num(sim["downside"]))
        if let mc {
            if let v = (o["money"] as? J)?[mc] { t += " · " + usd(Hunt.num(v)) }
            if let v = (o["ce"] as? J)?[mc] { t += " (for sure: " + usd(Hunt.num(v)) + ")" }
        }
        return t
    }

    static func pts(_ p: Double?, _ dollars: Double?) -> String {
        String(format: "%.1f pts", p ?? 0) + (dollars.map { " · " + usd($0) } ?? "")
    }

    static func bestIf(_ r: J) -> [String] {
        (r["best_if"] as? [J] ?? []).map { (x: J) -> String in
            (x["outcome"] as? String ?? "") + ": " + (x["best"] as? String ?? "")
        }
    }

    static func evpiFooter(_ ev: J) -> String {
        let base = "The expected value of perfect information: how much better the decision gets on average if you knew the answer before choosing"
        if let m = ev["money_criterion"] as? String { return base + "; dollars through " + m + "'s scale." }
        return base + "."
    }

    /// An uncertainty's outcomes: "label: likely (low–high)".
    static func outcomes(_ u: J) -> String {
        (u["outcomes"] as? [J] ?? []).map { (o: J) -> String in
            let p = o["p"] as? J
            return (o["label"] as? String ?? "") + ": " + pct(Hunt.num(p?["likely"])) + " (" + pct(Hunt.num(p?["low"]))
                + "–" + pct(Hunt.num(p?["high"])) + ")"
        }.joined(separator: " · ")
    }
}

/// The likely-value expectimax of scripts/decision_engine.py's point(): max at decision nodes, probability-weighted
/// mean at chance nodes, criteria by weighted sum, money criteria scaled 0-100 over the model's own range (concave
/// with "careful"). Instant numbers while editing; the PC's run replaces them within seconds of saving.
enum DecisionMath {
    typealias J = [String: Any]

    static func likely(_ v: Any?) -> Double? { Hunt.num((v as? J)?["likely"]) ?? Hunt.num(v) }
    static func low(_ v: Any?) -> Double? { Hunt.num((v as? J)?["low"]) ?? likely(v) }
    static func high(_ v: Any?) -> Double? { Hunt.num((v as? J)?["high"]) ?? likely(v) }

    static func leaves(_ n: J) -> [J] {
        switch n["type"] as? String ?? "" {
        case "chance": return ((n["branches"] as? J) ?? [:]).keys.sorted().compactMap { (n["branches"] as? J)?[$0] as? J }.flatMap(leaves)
        case "decide": return ((n["choices"] as? [J]) ?? []).compactMap { $0["node"] as? J }.flatMap(leaves)
        default: return [n]
        }
    }

    static func eus(_ m: J) -> [String: Double] {
        let crit = (m["criteria"] as? [J]) ?? []
        guard !crit.isEmpty else { return [:] }
        let tw = crit.map { max(0, Hunt.num($0["weight"]) ?? 0) }.reduce(0, +)
        let opts = (m["options"] as? [J]) ?? []
        let careful = m["careful"] as? Bool ?? false
        var probs: [String: [String: Double]] = [:]
        for u in (m["uncertainties"] as? [J]) ?? [] {
            guard let uk = u["key"] as? String else { continue }
            var ps: [String: Double] = [:]
            for o in (u["outcomes"] as? [J]) ?? [] {
                if let ok = o["key"] as? String { ps[ok] = min(1, max(0, likely(o["p"]) ?? 0)) }
            }
            let t = ps.values.reduce(0, +)
            probs[uk] = ps.mapValues { t > 0 ? $0 / t : 1 / Double(max(ps.count, 1)) }
        }
        var scales: [String: (worst: Double, best: Double)] = [:]
        let all = opts.compactMap { $0["node"] as? J }.flatMap(leaves)
        for c in crit where c["money"] as? Bool == true {
            guard let ck = c["key"] as? String else { continue }
            var vals: [Double] = []
            for lf in all {
                let s = (lf["scores"] as? J)?[ck]
                vals.append(low(s) ?? 0)
                vals.append(high(s) ?? 0)
            }
            guard let lo = vals.min(), let hi = vals.max() else { continue }
            scales[ck] = c["direction"] as? String == "lower" ? (hi, lo) : (lo, hi)
        }
        let spans = scales.values.map { abs($0.best - $0.worst) }
        let rt = Hunt.num(m["risk_tolerance_usd"]) ?? 0
        let R = rt > 0 ? rt : max(spans.max() ?? 1, 1)

        func util(_ c: J, _ x: Double) -> Double {
            guard c["money"] as? Bool == true, let ck = c["key"] as? String, let s = scales[ck] else {
                return min(100, max(0, x))
            }
            let span = s.best - s.worst
            if span == 0 { return 100 }
            let g = min(1, max(0, (x - s.worst) / span))
            if !careful { return 100 * g }
            let k = abs(span) / R
            return 100 * (1 - exp(-k * g)) / (1 - exp(-k))
        }
        func leafU(_ lf: J) -> Double {
            var u = 0.0
            for c in crit {
                let ck = c["key"] as? String ?? ""
                let w = tw > 0 ? max(0, Hunt.num(c["weight"]) ?? 0) / tw : 1 / Double(crit.count)
                let money = c["money"] as? Bool == true
                let s = (lf["scores"] as? J)?[ck]
                let x = likely(s) ?? (money ? 0 : 50)
                u += w * util(c, money ? x : min(100, max(0, x)))
            }
            return u
        }
        func eu(_ n: J) -> Double {
            switch n["type"] as? String ?? "" {
            case "chance":
                let uk = n["u"] as? String ?? ""
                var num = 0.0, den = 0.0
                for (k, v) in (n["branches"] as? J) ?? [:] {
                    guard let sub = v as? J else { continue }
                    let p = probs[uk]?[k] ?? 0
                    num += p * eu(sub)
                    den += p
                }
                return den > 0 ? num / den : 0
            case "decide":
                return ((n["choices"] as? [J]) ?? []).compactMap { $0["node"] as? J }.map { eu($0) }.max() ?? 0
            default:
                return leafU(n)
            }
        }
        var out: [String: Double] = [:]
        for o in opts {
            if let k = o["key"] as? String, let n = o["node"] as? J { out[k] = eu(n) }
        }
        return out
    }

    /// The node with leaf `id`'s criterion range field set (low <= likely <= high kept).
    static func setScore(_ n: J, id: String, crit: String, field: String, value: Double) -> J {
        var n = n
        switch n["type"] as? String ?? "" {
        case "chance":
            var br = (n["branches"] as? J) ?? [:]
            for (k, v) in br { if let sub = v as? J { br[k] = setScore(sub, id: id, crit: crit, field: field, value: value) } }
            n["branches"] = br
        case "decide":
            n["choices"] = ((n["choices"] as? [J]) ?? []).map { c -> J in
                var c = c
                if let sub = c["node"] as? J { c["node"] = setScore(sub, id: id, crit: crit, field: field, value: value) }
                return c
            }
        default:
            if n["id"] as? String == id {
                var sc = (n["scores"] as? J) ?? [:]
                sc[crit] = ordered((sc[crit] as? J) ?? ["likely": Hunt.num(sc[crit]) ?? value], field, value)
                n["scores"] = sc
            }
        }
        return n
    }

    /// A range with one field set and the other two moved so low <= likely <= high.
    static func ordered(_ r: J, _ field: String, _ v: Double) -> J {
        var r = r
        var lo = Hunt.num(r["low"]) ?? likely(r) ?? v, mid = likely(r) ?? v, hi = Hunt.num(r["high"]) ?? likely(r) ?? v
        switch field {
        case "low": lo = v; mid = max(mid, v); hi = max(hi, v)
        case "high": hi = v; mid = min(mid, v); lo = min(lo, v)
        default: mid = v; lo = min(lo, v); hi = max(hi, v)
        }
        r["low"] = lo; r["likely"] = mid; r["high"] = hi
        return r
    }
}

// MARK: - The list

struct DecisionsView: View {
    @EnvironmentObject var store: Store
    @State private var items: [Dec.J] = []
    @State private var calib: Dec.J = [:]
    @State private var error: String?
    @State private var adding = false

    var body: some View {
        List {
            if let error { Text(error).font(.footnote).foregroundStyle(.red) }
            Section {
                Button { adding = true } label: { Label("New decision", systemImage: "sparkles") }
            } footer: {
                Text("Describe a situation; the AI breaks it into options, weighted criteria and the uncertainties that matter, with a range and a source on every number, and the expected value of each option is computed.")
            }
            if !items.isEmpty {
                Section {
                    ForEach(Array(items.enumerated()), id: \.offset) { _, d in
                        NavigationLink { DecisionView(id: Hunt.int(d["id"]) ?? 0) } label: { row(d) }
                    }
                    .onDelete { idx in Task { await delete(idx) } }
                } footer: {
                    if let line = Dec.calibration(calib, reviewed: items.filter { $0["reviewed"] as? Bool == true }.count) { Text(line) }
                }
            }
        }
        .navigationTitle("Decisions")
        .task {
            while !Task.isCancelled {
                await load()
                let busy = items.contains { Dec.pending($0["status"] as? String) }
                try? await Task.sleep(nanoseconds: (busy ? 4 : 30) * 1_000_000_000)
            }
        }
        .refreshable { await load() }
        .sheet(isPresented: $adding) { NewDecisionSheet { await load() } }
    }

    private func row(_ d: Dec.J) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(d["title"] as? String ?? "Decision").font(.headline).lineLimit(2)
                Spacer()
                if d["review_due"] as? Bool == true {
                    Text("how did it go?").font(.caption.bold()).foregroundStyle(.orange)
                } else if d["pick_due"] as? Bool == true {
                    Text("pick one?").font(.caption.bold()).foregroundStyle(.orange)
                }
            }
            if Dec.pending(d["status"] as? String) && (d["recommendation"] as? String) == nil {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text(d["step"] as? String ?? "Working on it…").font(.caption).foregroundStyle(.secondary)
                }
            } else if let r = d["recommendation"] as? String {
                if d["tossup"] as? Bool == true {   // (#1315) a 1-point lead isn't an answer
                    (Text("Toss-up: any of the top options is fine. ").bold().foregroundColor(.orange) + Text(r))
                        .font(.caption).lineLimit(3)
                } else {
                    Text(r).font(.caption).lineLimit(2)
                }
            } else if let e = d["error"] as? String {
                Text(e).font(.caption).foregroundStyle(.red).lineLimit(2)
            }
            HStack(spacing: 8) {
                if let c = d["chosen_label"] as? String { Label(c, systemImage: "checkmark.circle").font(.caption).foregroundStyle(.green) }
                Text("edited " + Dec.ago(d["updated_at"])).font(.caption).foregroundStyle(.secondary)
            }
            // (#1315) decisions whose titles share a key word (the same UPS, the same award)
            if let rel = d["related"] as? [Dec.J], !rel.isEmpty {
                Label("Related: " + rel.map { "#\(Hunt.int($0["id"]) ?? 0) \($0["title"] as? String ?? "")" }.joined(separator: "; "),
                      systemImage: "link")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
        }
    }

    private func load() async {
        do {
            let j = try await Hunt.call("app_decisions", [:], store.creds) as? Dec.J ?? [:]
            items = j["decisions"] as? [Dec.J] ?? []
            calib = j["calibration"] as? Dec.J ?? [:]
            error = nil
        } catch { self.error = APIError.describe(error) }
    }

    private func delete(_ idx: IndexSet) async {
        for i in idx {
            guard items.indices.contains(i), let id = Hunt.int(items[i]["id"]) else { continue }
            _ = try? await Hunt.call("app_decision_delete", ["id": id], store.creds)
        }
        await load()
    }
}

/// "New decision": the situation in words, screenshots optional (like a fix request).
struct NewDecisionSheet: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    var onDone: () async -> Void = {}
    @State private var text = ""
    @State private var images: [UIImage] = []
    @State private var sending = false
    @State private var askWeights = false
    @State private var error: String?
    @FocusState private var focused: Bool

    var body: some View {
        OwnStack {
            List {
                Section {
                    TextField("e.g. Buy the UPS now at ~$230 or wait for a deal before my birthday in January", text: $text, axis: .vertical)
                        .lineLimit(3...10)
                        .focused($focused)
                    ScreenshotPicker(images: $images)
                } footer: {
                    Text("Say what you're choosing between, what you care about and any deadline. Claude looks up your data (prices the product watch has seen, spending, the PC's numbers, past decisions) and the web, then lists the options, criteria with weights and the uncertainties, each number with a range and its source. Takes a few minutes; you can edit everything after.")
                }
                Section {
                    Toggle("Set the weights myself first", isOn: $askWeights)
                } footer: {
                    Text("The AI stops after laying out the criteria and waits for how much each matters to you, before showing any option's value.")
                }
                if let error { Text(error).font(.footnote).foregroundStyle(.red) }
            }
            .navigationTitle("New decision")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(sending ? "Sending…" : "Analyze") { Task { await send() } }
                        .disabled(sending || (text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && images.isEmpty))
                }
            }
            .onAppear { focused = true }
        }
    }

    private func send() async {
        sending = true
        defer { sending = false }
        let shots = images.prefix(4).compactMap { $0.resized(width: 1400).jpegData(compressionQuality: 0.75)?.base64EncodedString() }
        do {
            _ = try await Hunt.call("app_decision_new", ["text": text, "images": shots, "ask_weights": askWeights], store.creds)
            await onDone()
            dismiss()
        } catch { self.error = APIError.describe(error) }
    }
}

// MARK: - One decision

/// A decision to open from a push (personallog://decision/<id>/review): the page, its review sheet open.
struct DecisionLink: Hashable {
    let id: Int
    let review: Bool
}

struct DecisionView: View {
    @EnvironmentObject var store: Store
    let id: Int
    var openReview = false
    @State private var d: Dec.J = [:]
    @State private var draft: [String: Double]?   // weights being tapped (percent per criterion), not saved yet
    @State private var opened = false
    @State private var error: String?
    @State private var question = ""
    @State private var details = ""
    @State private var choosing: String?
    @State private var reviewing = false
    @State private var busy = false

    private var savedModel: Dec.J { d["model"] as? Dec.J ?? [:] }
    /// The saved model with the weights being tapped: the numbers on the page recompute from it at once.
    private var model: Dec.J {
        guard let dw = draft else { return savedModel }
        var m = savedModel
        m["criteria"] = (m["criteria"] as? [Dec.J] ?? []).map { c -> Dec.J in
            var c = c
            if let k = c["key"] as? String, let w = dw[k] { c["weight"] = w }
            return c
        }
        return m
    }
    private var results: Dec.J { d["results"] as? Dec.J ?? [:] }
    private var status: String { d["status"] as? String ?? "" }
    private var asks: [Dec.J] { d["asks"] as? [Dec.J] ?? [] }
    private var options: [Dec.J] { model["options"] as? [Dec.J] ?? [] }
    private var stale: Bool { draft != nil || (Hunt.int(d["results_rev"]) ?? -1) < (Hunt.int(d["rev"]) ?? 0) }
    private var setupsK: Int { Hunt.int(results["k"]) ?? 1 }

    var body: some View {
        List {
            Section {
                summary.listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
            }
            if let error { Text(error).font(.footnote).foregroundStyle(.red) }
            if status == "weights" { weightsSection }
            if !options.isEmpty && status != "weights" { optionsSection }
            if !options.isEmpty && status != "weights" { weightsSection }
            if let tor = results["tornado"] as? Dec.J, let rows = tor["rows"] as? [Dec.J], !rows.isEmpty, !stale {
                Section {
                    ForEach(Array(rows.prefix(8).enumerated()), id: \.offset) { _, r in TornadoRow(r: r, scale: tornadoScale(rows)) }
                } header: { Text("What would change the answer") } footer: {
                    Text("Each input from its low to its high, one at a time: the bar is the lead of \(tor["best"] as? String ?? "the best option") over the next best (left of the line: another option wins).")
                }
            }
            if let ev = results["evpi"] as? Dec.J, let rows = ev["rows"] as? [Dec.J], !rows.isEmpty, !stale { evpiSection(ev, rows) }
            if !options.isEmpty { modelSection }
            questionsSection
            askSection
            if !options.isEmpty { journalSection }
            sourcesSection
            Section {
                if let w = d["written_by"] as? String { Text("Model by " + w).font(.caption).foregroundStyle(.secondary) }
                Text("\(Hunt.int(d["versions"]) ?? 0) versions · \(Hunt.int(results["n_sim"]) ?? 0) simulations").font(.caption).foregroundStyle(.secondary)
            }
        }
        .navigationTitle(d["title"] as? String ?? "Decision")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            while !Task.isCancelled {
                await load()
                if openReview && !opened, d["chosen_label"] is String {
                    opened = true
                    reviewing = true
                }
                let waiting = Dec.pending(status) || asks.contains { ["open", "running"].contains($0["status"] as? String ?? "") }
                try? await Task.sleep(nanoseconds: (waiting ? 3 : 30) * 1_000_000_000)
            }
        }
        .refreshable { await load() }
        .sheet(item: Binding(get: { choosing.map { ChoiceKey(key: $0) } }, set: { choosing = $0?.key })) { c in
            ChooseSheet(id: id, option: c.key, label: optionLabel(c.key)) { await load() }
        }
        .sheet(isPresented: $reviewing) { ReviewSheet(id: id, d: d) { await load() } }
    }

    // MARK: summary

    private var summary: some View {
        var notes: [String] = []
        let best = (results["options"] as? [Dec.J])?.first
        if let b = best, let s = b["sim"] as? Dec.J, !stale {
            var t = "Downside (5th percentile of what you'd actually get): \(Dec.n0(Hunt.num(s["downside"]))); expected range \(Dec.n0(Hunt.num(s["lo"])))–\(Dec.n0(Hunt.num(s["hi"])))."
            if let mc = results["money_criterion"] as? String, let mon = (b["money"] as? Dec.J)?[mc] {
                t += " Expected \(critLabel(mc).lowercased()): \(Dec.usd(Hunt.num(mon)))."
            }
            notes.append(t)
        }
        if let ss = results["setups"] as? [Dec.J], ss.count > 1, !stale {
            var counts: [String: Int] = [:]
            for x in ss { counts[x["best_label"] as? String ?? "?", default: 0] += 1 }
            notes.append("\(ss.count) independently built models of this decision: " + counts.sorted { $0.value > $1.value }
                .map { "\($0.key) best in \($0.value)" }.joined(separator: ", ") + ".")
        }
        if let l = results["evpi_line"] as? String, !stale { notes.append(l) }
        if let o = results["other_mode"] as? Dec.J, o["disagrees"] as? Bool == true, !stale {
            notes.append((o["mode"] as? String == "careful" ? "Careful with money: " : "Risk-neutral: ")
                         + "\(o["best_label"] as? String ?? "") would be best instead.")
        }
        if let f = ((results["tornado"] as? Dec.J)?["rows"] as? [Dec.J])?.first(where: { $0["flip_to"] is String }), !stale {
            notes.append("Flips to \(f["flip_to"] as? String ?? "") if \(f["label"] as? String ?? "") goes to \(fmt(f["flip_at"], kind: f["kind"] as? String)).")
        }
        notes += (model["key_points"] as? [String] ?? [])
        let st: AISummaryCard.Status
        if Dec.pending(status) {
            st = .working(d["step"] as? String ?? (status == "computing" ? "Recomputing" : "Working on it…"))
        } else if status == "error" {
            st = .failed(d["error"] as? String ?? "Failed", retry: { Task { await redo("") } })
        } else if let e = d["error"] as? String {
            st = .failed(e, retry: nil)
        } else { st = .ready }
        let refresh: (() -> Void)? = Dec.pending(status) ? nil : { Task { await redo("") } }
        if status == "weights" {
            return AISummaryCard(headline: "Set your weights first: how much each criterion matters to you. The options' values show after.",
                                 notes: [], status: .ready, onRefresh: nil)
        }
        return AISummaryCard(headline: stale ? liveHeadline : results["recommendation"] as? String, notes: notes, status: st,
                             onRefresh: refresh)
    }

    /// While the PC recomputes an edit: the phone's expectimax of the likely values.
    private var liveHeadline: String? {
        let e = DecisionMath.eus(model)
        let s = options.sorted { (e[$0["key"] as? String ?? ""] ?? 0) > (e[$1["key"] as? String ?? ""] ?? 0) }
        guard s.count >= 2, let a = e[s[0]["key"] as? String ?? ""], let b = e[s[1]["key"] as? String ?? ""] else { return nil }
        return "\(s[0]["label"] as? String ?? ""), \(Dec.n0(a)) vs \(Dec.n0(b)) expected (simulations updating)"
    }

    // MARK: options

    private var optionsSection: some View {
        let live = DecisionMath.eus(model)
        let rows: [Dec.J] = stale ? options.sorted { (live[$0["key"] as? String ?? ""] ?? 0) > (live[$1["key"] as? String ?? ""] ?? 0) }
                                  : (results["options"] as? [Dec.J] ?? [])
        let mc = results["money_criterion"] as? String
        return Section {
            ForEach(Array(rows.enumerated()), id: \.offset) { i, o in
                let key = o["key"] as? String ?? ""
                let sim = o["sim"] as? Dec.J
                DisclosureGroup {
                    if let why = options.first(where: { $0["key"] as? String == key })?["why"] as? String {
                        Text(why).font(.caption).foregroundStyle(.secondary)
                    }
                    if let t = o["tree"] as? Dec.J, !stale { DecisionTreeNode(n: t, depth: 0) }
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(o["label"] as? String ?? key).font(.subheadline.weight(i == 0 ? .semibold : .regular))
                            Spacer()
                            Text(Dec.n0(stale ? live[key] : Hunt.num(o["eu"]))).font(.title3.bold().monospacedDigit())
                                .foregroundStyle(i == 0 ? Color.accentColor : .primary)
                        }
                        if let sim, !stale {
                            Text(Dec.simLine(o, sim, mc, k: setupsK))
                                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        } header: { Text("Options · expected value (0-100)") } footer: {
            Text("Expected value = expectimax over the tree with the likely numbers (later choices take their best branch). Range, best in % and downside from \(Hunt.int(results["n_sim"]) ?? 10000) simulations" + (setupsK > 1 ? " pooled over \(setupsK) independently built models" : "") + ", every number drawn from its range (read as 10th–90th percentiles), the AI's weights drawn around themselves until you set them. Tap an option for its tree.")
        }
    }

    private func evpiSection(_ ev: Dec.J, _ rows: [Dec.J]) -> some View {
        Section {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, r in
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(r["label"] as? String ?? "").font(.subheadline)
                        Spacer()
                        Text(Dec.pts(Hunt.num(r["points"]), Hunt.num(r["usd"])))
                            .font(.caption.monospacedDigit().bold())
                    }
                    let bi = Dec.bestIf(r)
                    if !bi.isEmpty { Text("If known — " + bi.joined(separator: "; ")).font(.caption).foregroundStyle(.secondary) }
                }
            }
            if let a = Hunt.num(ev["all_points"]) {
                Text("Knowing all of them: " + Dec.pts(a, Hunt.num(ev["all_usd"])))
                    .font(.caption).foregroundStyle(.secondary)
            }
        } header: { Text("Worth finding out first") } footer: {
            Text(Dec.evpiFooter(ev))
        }
    }

    // MARK: model, questions, ask

    private var modelSection: some View {
        Section {
            NavigationLink {
                DecisionEditView(id: id, model: model) { await load() }
            } label: { Label("Edit options, weights, chances, scores", systemImage: "slider.horizontal.3") }
            .disabled(["queued", "structuring", "estimating"].contains(status))
            Toggle(isOn: Binding(get: { model["careful"] as? Bool ?? false }, set: { v in Task { await setCareful(v) } })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Careful with money")
                    Text("Losses weigh more than equal gains (concave utility, risk tolerance \(Dec.usd(Hunt.num(results["risk_tolerance_usd"]))))")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .disabled(busy || Dec.pending(status) || !((model["criteria"] as? [Dec.J]) ?? []).contains { $0["money"] as? Bool == true })
            ForEach(Array((model["uncertainties"] as? [Dec.J] ?? []).enumerated()), id: \.offset) { _, u in
                VStack(alignment: .leading, spacing: 2) {
                    Text(u["label"] as? String ?? "").font(.subheadline)
                    Text(Dec.outcomes(u)).font(.caption).foregroundStyle(.secondary)
                }
            }
        } header: { Text("Uncertainties and the model") }
    }

    /// The criteria weights, first-class: steppers recompute the values above at once (the phone's expectimax);
    /// "Use these weights" saves them as yours (weights_by "you": the simulations stop treating them as a guess).
    private var weightsSection: some View {
        let crit = model["criteria"] as? [Dec.J] ?? []
        let tw = max(crit.map { Hunt.num($0["weight"]) ?? 0 }.reduce(0, +), 1)
        let yours = savedModel["weights_by"] as? String == "you"
        return Section {
            if let l = results["weights_line"] as? String, !stale, status != "weights" { Text(l).font(.subheadline) }
            ForEach(Array(crit.enumerated()), id: \.offset) { _, c in
                let k = c["key"] as? String ?? ""
                Stepper(onIncrement: { bump(k, 5) }, onDecrement: { bump(k, -5) }) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(c["label"] as? String ?? k)
                            if c["money"] as? Bool == true { Image(systemName: "dollarsign.circle").foregroundStyle(.secondary) }
                            Spacer()
                            Text("\(Int(((Hunt.num(c["weight"]) ?? 0) / tw * 100).rounded())) %").monospacedDigit()
                                .foregroundStyle(draft?[k] != nil ? Color.accentColor : .secondary)
                        }
                        if status == "weights", let w = c["why"] as? String { Text(w).font(.caption).foregroundStyle(.secondary) }
                    }
                }
            }
            if draft != nil || !yours {
                HStack {
                    Button(draft != nil || status == "weights" ? "Use these weights" : "These are right") { Task { await saveWeights() } }
                        .buttonStyle(.borderless)
                        .disabled(busy || Dec.pending(status))
                    Spacer()
                    if draft != nil { Button("Reset") { draft = nil }.buttonStyle(.borderless) }
                }
            }
        } header: { Text("Your weights") } footer: {
            Text(yours ? "Your weights: the simulations use them as set."
                       : "The AI's guess at what matters to you: the simulations treat it as uncertain until you set or confirm it. The values above recompute as you tap.")
        }
    }

    /// One criterion's weight +- 5 points, the others rescaled to fill the rest (percent of the total).
    private func bump(_ k: String, _ step: Double) {
        let crit = model["criteria"] as? [Dec.J] ?? []
        let tw = max(crit.map { Hunt.num($0["weight"]) ?? 0 }.reduce(0, +), 1)
        var w: [String: Double] = [:]
        for c in crit { if let ck = c["key"] as? String { w[ck] = (Hunt.num(c["weight"]) ?? 0) / tw * 100 } }
        let t = min(100, max(0, (w[k] ?? 0) + step))
        let rest = w.filter { $0.key != k }.values.reduce(0, +)
        for key in w.keys where key != k {
            w[key] = rest > 0 ? (w[key] ?? 0) / rest * (100 - t) : (100 - t) / Double(max(w.count - 1, 1))
        }
        w[k] = t
        draft = w
    }

    private func saveWeights() async {
        var m = model
        m["weights_by"] = "you"
        await run("app_decision_save", ["id": id, "model": m, "note": "weights set"])
        if error == nil { draft = nil }
    }

    @ViewBuilder private var questionsSection: some View {
        let qs = model["questions"] as? [Dec.J] ?? []
        if !Dec.pending(status) || !qs.isEmpty {
            Section {
                ForEach(Array(qs.enumerated()), id: \.offset) { _, q in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(q["q"] as? String ?? "").font(.subheadline)
                        if let w = q["why"] as? String { Text(w).font(.caption).foregroundStyle(.secondary) }
                    }
                }
                TextField(qs.isEmpty ? "Add details (a deadline, a new option, what matters more)" : "Your answers, or more details",
                          text: $details, axis: .vertical).lineLimit(1...5)
                Button {
                    let t = details
                    Task { await redo(t); details = "" }
                } label: { Label("Restructure with this", systemImage: "arrow.triangle.2.circlepath") }
                .disabled(details.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || Dec.pending(status) || busy)
            } header: { Text(qs.isEmpty ? "More details" : "The AI's questions") } footer: {
                Text("The AI rebuilds the structure with this, keeping your edits unless the new details change them.")
            }
        }
    }

    private var askSection: some View {
        Section {
            ForEach(Array(asks.enumerated()), id: \.offset) { _, a in
                VStack(alignment: .leading, spacing: 4) {
                    Text(a["question"] as? String ?? "").font(.subheadline.weight(.semibold))
                    switch a["status"] as? String ?? "" {
                    case "done":
                        Text(a["answer"] as? String ?? "").font(.subheadline)
                        if a["changed"] as? Bool == true {
                            Label("Changed the model", systemImage: "arrow.triangle.2.circlepath").font(.caption).foregroundStyle(.green)
                        }
                    case "error": Text(a["error"] as? String ?? "Failed").font(.caption).foregroundStyle(.red)
                    default: HStack(spacing: 6) { ProgressView().controlSize(.mini); Text("Thinking…").font(.caption).foregroundStyle(.secondary) }
                    }
                }
            }
            if let fu = asks.last?["followups"] as? [String], !fu.isEmpty {
                ForEach(fu, id: \.self) { f in
                    Button { Task { await ask(f) } } label: { Label(f, systemImage: "arrow.turn.down.right").font(.caption) }
                }
            }
            HStack {
                TextField("Ask, or change something (\"add an option: buy refurbished\")", text: $question, axis: .vertical).lineLimit(1...4)
                Button {
                    let q = question
                    Task { await ask(q); question = "" }
                } label: { Image(systemName: "arrow.up.circle.fill").font(.title2) }
                .buttonStyle(.borderless)
                .disabled(question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || busy)
            }
        } header: { Text("Ask about this decision") }
    }

    // MARK: journal

    @ViewBuilder private var journalSection: some View {
        Section {
            if let c = d["chosen_label"] as? String {
                HStack {
                    Label("You chose \(c)", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    Spacer()
                    Text(Hunt.date(d["chosen_at"])?.formatted(date: .abbreviated, time: .omitted) ?? "").font(.caption).foregroundStyle(.secondary)
                }
                if d["reviewed_at"] != nil && !(d["reviewed_at"] is NSNull) {
                    Text(reviewLine)
                        .font(.subheadline)
                    Button("Change how it went") { reviewing = true }
                } else {
                    if let r = d["review_on"] as? String { Text("Reminder on \(r)").font(.caption).foregroundStyle(.secondary) }
                    Button { reviewing = true } label: { Label("How did it go?", systemImage: "star.leadinghalf.filled") }
                }
                Button("Undo the choice", role: .destructive) { Task { await choose(nil) } }
            } else {
                Menu {
                    ForEach(Array(options.enumerated()), id: \.offset) { _, o in
                        Button(o["label"] as? String ?? "") { choosing = o["key"] as? String }
                    }
                } label: { Label("I went with…", systemImage: "checkmark.circle") }
            }
        } header: { Text("Decision journal") } footer: {
            Text("Marking your choice keeps today's probabilities; scoring how it went later tells how well-calibrated these analyses are (Brier score across decisions).")
        }
    }

    @ViewBuilder private var sourcesSection: some View {
        let asm = model["assumptions"] as? [Dec.J] ?? []
        let used = model["data_used"] as? [String] ?? []
        let web = model["web_sources"] as? [String] ?? []
        let critic = (model["critic"] as? Dec.J)?["changes"] as? [String] ?? []
        if !asm.isEmpty || !used.isEmpty || !web.isEmpty || !critic.isEmpty {
            Section {
                ForEach(Array(asm.enumerated()), id: \.offset) { _, a in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(a["text"] as? String ?? "").font(.subheadline)
                        if let s = a["source"] as? String { Text(s).font(.caption).foregroundStyle(.secondary) }
                    }
                }
                if !critic.isEmpty {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("A second model's review added / changed").font(.caption.bold())
                        ForEach(Array(critic.enumerated()), id: \.offset) { _, c in Text("• " + c).font(.caption) }
                    }
                }
                if !used.isEmpty { Text("From your data: " + used.joined(separator: "; ")).font(.caption).foregroundStyle(.secondary) }
                ForEach(web.prefix(12), id: \.self) { w in
                    if let u = URL(string: w), w.hasPrefix("http") { Link(u.host ?? w, destination: u).font(.caption) } else { Text(w).font(.caption) }
                }
            } header: { Text("Assumptions and sources") }
        }
    }

    // MARK: helpers

    private var reviewLine: String {
        var t = "How it went: " + (Hunt.int(d["satisfaction"]).map { String($0) + " / 5" } ?? "–")
        if let n = d["review_note"] as? String, !n.isEmpty { t += " · " + n }
        return t
    }

    private func optionLabel(_ k: String) -> String {
        let o = options.first(where: { ($0["key"] as? String) == k })
        return o?["label"] as? String ?? k
    }

    private func critLabel(_ k: String) -> String {
        let c = (model["criteria"] as? [Dec.J] ?? []).first(where: { ($0["key"] as? String) == k })
        return c?["label"] as? String ?? k
    }

    private func fmt(_ v: Any?, kind: String?) -> String {
        guard let x = Hunt.num(v) else { return "–" }
        return kind == "probability" ? Dec.pct(x) : kind == "weight" ? "\(Int(x.rounded())) %" : String(format: "%.0f", x)
    }

    private func tornadoScale(_ rows: [Dec.J]) -> Double {
        max(1, rows.prefix(8).flatMap { [abs(Hunt.num($0["m_low"]) ?? 0), abs(Hunt.num($0["m_high"]) ?? 0)] }.max() ?? 1)
    }

    private func load() async {
        do {
            d = try await Hunt.call("app_decision", ["id": id], store.creds) as? Dec.J ?? [:]
            error = nil
        } catch { self.error = APIError.describe(error) }
    }

    private func run(_ name: String, _ p: Dec.J) async {
        busy = true
        defer { busy = false }
        do {
            _ = try await Hunt.call(name, p, store.creds)
            error = nil
        } catch { self.error = APIError.describe(error) }
        await load()
    }

    private func redo(_ text: String) async { await run("app_decision_redo", ["id": id, "text": text]) }
    private func ask(_ q: String) async { await run("app_decision_ask", ["id": id, "question": q]) }
    private func choose(_ key: String?) async { await run("app_decision_choose", ["id": id, "option": key ?? ""]) }

    private func setCareful(_ v: Bool) async {
        var m = model
        m["careful"] = v
        await run("app_decision_save", ["id": id, "model": m, "note": v ? "careful with money" : "risk-neutral"])
    }
}

private struct ChoiceKey: Identifiable { let key: String; var id: String { key } }

/// One row of the tornado: the input's label, a bar from the margin at its low to the margin at its high around the
/// zero line (left of it another option wins), and where it flips.
struct TornadoRow: View {
    let r: Dec.J
    let scale: Double

    var body: some View {
        let a = Hunt.num(r["m_low"]) ?? 0, b = Hunt.num(r["m_high"]) ?? 0
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(r["label"] as? String ?? "").font(.caption).lineLimit(2)
                Spacer()
                Text("\(v(r["low"]))–\(v(r["high"]))").font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
            }
            GeometryReader { g in
                let w = g.size.width, mid = w / 2
                let x0 = mid + CGFloat(min(a, b) / scale) * mid, x1 = mid + CGFloat(max(a, b) / scale) * mid
                ZStack(alignment: .leading) {
                    Rectangle().fill(Color.secondary.opacity(0.12)).frame(height: 10)
                    Rectangle().fill(min(a, b) < 0 ? Color.orange : Color.accentColor)
                        .frame(width: max(2, x1 - x0), height: 10).offset(x: x0)
                    Rectangle().fill(Color.primary).frame(width: 1, height: 16).offset(x: mid)
                }
            }
            .frame(height: 16)
            if let to = r["flip_to"] as? String {
                Text("Flips to \(to) at \(v(r["flip_at"]))").font(.caption2).foregroundStyle(.orange)
            } else {
                Text("Doesn't flip anywhere in its range").font(.caption2).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }

    private func v(_ x: Any?) -> String {
        guard let d = Hunt.num(x) else { return "–" }
        switch r["kind"] as? String ?? "" {
        case "probability": return Dec.pct(d)
        case "weight": return "\(Int(d.rounded())) %"
        default: return String(format: "%.0f", d)
        }
    }
}

/// The tree under an option (results' annotated tree): chance nodes with each outcome's probability, later decisions
/// with the branch expectimax takes, outcomes with their value.
struct DecisionTreeNode: View {
    let n: Dec.J
    let depth: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            switch n["type"] as? String ?? "" {
            case "chance":
                line("questionmark.circle", n["label"] as? String ?? "", Hunt.num(n["eu"]), .secondary)
                ForEach(Array((n["branches"] as? [Dec.J] ?? []).enumerated()), id: \.offset) { _, b in
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(Dec.pct(Hunt.num(b["p"]))) · \(b["label"] as? String ?? "")").font(.caption.bold())
                        if let s = b["node"] as? Dec.J { DecisionTreeNode(n: s, depth: depth + 1) }
                    }
                    .padding(.leading, 12)
                }
            case "decide":
                line("arrow.triangle.branch", n["label"] as? String ?? "Then decide", Hunt.num(n["eu"]), .secondary)
                ForEach(Array((n["choices"] as? [Dec.J] ?? []).enumerated()), id: \.offset) { i, c in
                    VStack(alignment: .leading, spacing: 2) {
                        Text((Hunt.int(n["best"]) == i ? "✓ " : "") + (c["label"] as? String ?? "")).font(.caption.bold())
                            .foregroundStyle(Hunt.int(n["best"]) == i ? Color.accentColor : .secondary)
                        if let s = c["node"] as? Dec.J { DecisionTreeNode(n: s, depth: depth + 1) }
                    }
                    .padding(.leading, 12)
                }
            default:
                line("circle.fill", n["label"] as? String ?? "", Hunt.num(n["eu"]), .primary)
            }
        }
    }

    private func line(_ icon: String, _ t: String, _ v: Double?, _ c: Color) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: icon).font(.system(size: 9)).foregroundStyle(.secondary)
            Text(t).font(.caption).foregroundStyle(c)
            Spacer()
            Text(Dec.n0(v)).font(.caption.monospacedDigit())
        }
    }
}

// MARK: - Editing

/// Edit everything the numbers come from; the expected values at the top recompute as you move a slider (the
/// likely values' expectimax), Save sends the model to the PC for the simulations.
struct DecisionEditView: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    let id: Int
    @State var model: Dec.J
    var onSaved: () async -> Void = {}
    @State private var tab = "Weights"
    @State private var saving = false
    @State private var error: String?

    private var crit: [Dec.J] { model["criteria"] as? [Dec.J] ?? [] }
    private var uncs: [Dec.J] { model["uncertainties"] as? [Dec.J] ?? [] }
    private var opts: [Dec.J] { model["options"] as? [Dec.J] ?? [] }

    var body: some View {
        let e = DecisionMath.eus(model)
        let best = e.max { $0.value < $1.value }?.key
        List {
            Section {
                ForEach(Array(opts.enumerated()), id: \.offset) { _, o in
                    let k = o["key"] as? String ?? ""
                    HStack {
                        Text(o["label"] as? String ?? k).fontWeight(k == best ? .semibold : .regular)
                        Spacer()
                        Text(Dec.n0(e[k])).monospacedDigit().foregroundStyle(k == best ? Color.accentColor : .primary)
                    }
                }
            } header: { Text("Expected value now") }
            Picker("", selection: $tab) {
                ForEach(["Weights", "Chances", "Scores", "Names"], id: \.self) { Text($0) }
            }
            .pickerStyle(.segmented)
            .listRowBackground(Color.clear)
            if let error { Text(error).font(.footnote).foregroundStyle(.red) }
            switch tab {
            case "Weights": weights
            case "Chances": chances
            case "Scores": scores
            default: names
            }
        }
        .navigationTitle("Edit decision")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button(saving ? "Saving…" : "Save") { Task { await save() } }.disabled(saving)
            }
        }
    }

    private var weights: some View {
        let tw = crit.map { Hunt.num($0["weight"]) ?? 0 }.reduce(0, +)
        return Section {
            ForEach(Array(crit.enumerated()), id: \.offset) { i, c in
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(c["label"] as? String ?? "")
                        Spacer()
                        Text("\(Int(((Hunt.num(c["weight"]) ?? 0) / max(tw, 1) * 100).rounded())) %").monospacedDigit().foregroundStyle(.secondary)
                    }
                    Slider(value: Binding(get: { Hunt.num(crit[i]["weight"]) ?? 0 }, set: { v in setCrit(i, "weight", v) }), in: 0...100, step: 1)
                    if let w = c["why"] as? String { Text(w).font(.caption).foregroundStyle(.secondary) }
                }
            }
        } footer: { Text("Weights are relative: they're rescaled to sum to 100 %.") }
    }

    private var chances: some View {
        ForEach(Array(uncs.enumerated()), id: \.offset) { ui, u in
            Section {
                ForEach(Array((u["outcomes"] as? [Dec.J] ?? []).enumerated()), id: \.offset) { oi, o in
                    RangeEditor(title: o["label"] as? String ?? "", r: o["p"] as? Dec.J ?? [:], bounds: 0...1, step: 0.01, percent: true,
                                note: [o["why"] as? String, (o["source"] as? String).map { "Source: " + $0 }].compactMap { $0 }.joined(separator: " · ")) { f, v in
                        setProb(ui, oi, f, v)
                    }
                }
            } header: { Text(u["label"] as? String ?? "") } footer: {
                Text("The likely chances are rescaled to sum to 100 % when computed.")
            }
        }
    }

    private var scores: some View {
        ForEach(Array(opts.enumerated()), id: \.offset) { oi, o in
            Section {
                ForEach(Array(DecisionMath.leaves(o["node"] as? Dec.J ?? [:]).enumerated()), id: \.offset) { _, lf in
                    let lid = lf["id"] as? String ?? ""
                    VStack(alignment: .leading, spacing: 6) {
                        Text(lf["label"] as? String ?? lid).font(.subheadline.weight(.semibold))
                        ForEach(Array(crit.enumerated()), id: \.offset) { _, c in
                            let ck = c["key"] as? String ?? ""
                            let r = (lf["scores"] as? Dec.J)?[ck] as? Dec.J ?? [:]
                            let money = c["money"] as? Bool == true
                            RangeEditor(title: c["label"] as? String ?? ck, r: r, bounds: money ? nil : 0...100, step: money ? 5 : 1,
                                        percent: false, note: [r["why"] as? String, (r["source"] as? String).map { "Source: " + $0 }].compactMap { $0 }.joined(separator: " · ")) { f, v in
                                setScore(oi, lid, ck, f, v)
                            }
                        }
                    }
                }
            } header: { Text(o["label"] as? String ?? "") }
        }
    }

    private var names: some View {
        Group {
            Section("Options") {
                ForEach(Array(opts.enumerated()), id: \.offset) { i, o in
                    HStack {
                        TextField("Option", text: Binding(get: { opts[i]["label"] as? String ?? "" }, set: { setOpt(i, $0) }))
                        if opts.count > 2 {
                            Button(role: .destructive) { removeOpt(i) } label: { Image(systemName: "minus.circle.fill").foregroundStyle(.red) }
                                .buttonStyle(.borderless)
                        }
                    }
                    .id(o["key"] as? String ?? "\(i)")
                }
            }
            Section {
                ForEach(Array(crit.enumerated()), id: \.offset) { i, _ in
                    TextField("Criterion", text: Binding(get: { crit[i]["label"] as? String ?? "" }, set: { setCrit(i, "label", $0) }))
                }
            } header: { Text("Criteria") } footer: {
                Text("To add an option, criterion or uncertainty, ask on the decision page (\"add an option: buy refurbished\").")
            }
        }
    }

    private func setCrit(_ i: Int, _ f: String, _ v: Any) {
        var c = crit
        guard c.indices.contains(i) else { return }
        c[i][f] = v
        model["criteria"] = c
        if f == "weight" { model["weights_by"] = "you" }
    }

    private func setOpt(_ i: Int, _ label: String) {
        var o = opts
        guard o.indices.contains(i) else { return }
        o[i]["label"] = label
        model["options"] = o
    }

    private func removeOpt(_ i: Int) {
        var o = opts
        guard o.indices.contains(i), o.count > 2 else { return }
        o.remove(at: i)
        model["options"] = o
    }

    private func setProb(_ ui: Int, _ oi: Int, _ f: String, _ v: Double) {
        var us = uncs
        guard us.indices.contains(ui) else { return }
        var outs = us[ui]["outcomes"] as? [Dec.J] ?? []
        guard outs.indices.contains(oi) else { return }
        outs[oi]["p"] = DecisionMath.ordered(outs[oi]["p"] as? Dec.J ?? [:], f, v)
        us[ui]["outcomes"] = outs
        model["uncertainties"] = us
    }

    private func setScore(_ oi: Int, _ leaf: String, _ crit: String, _ f: String, _ v: Double) {
        var o = opts
        guard o.indices.contains(oi), let n = o[oi]["node"] as? Dec.J else { return }
        o[oi]["node"] = DecisionMath.setScore(n, id: leaf, crit: crit, field: f, value: v)
        model["options"] = o
    }

    private func save() async {
        saving = true
        defer { saving = false }
        do {
            _ = try await Hunt.call("app_decision_save", ["id": id, "model": model, "note": "edited in the app"], store.creds)
            await onSaved()
            dismiss()
        } catch { self.error = APIError.describe(error) }
    }
}

/// low / likely / high of one number: a slider for the likely value and steppers for the ends (bounded values), or
/// three number fields (dollars).
struct RangeEditor: View {
    let title: String
    let r: Dec.J
    let bounds: ClosedRange<Double>?
    let step: Double
    let percent: Bool
    var note: String = ""
    let apply: (String, Double) -> Void

    private var lo: Double { Hunt.num(r["low"]) ?? mid }
    private var mid: Double { Hunt.num(r["likely"]) ?? 0 }
    private var hi: Double { Hunt.num(r["high"]) ?? mid }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).font(.caption)
                Spacer()
                Text("\(f(lo)) · \(f(mid)) · \(f(hi))").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            if let b = bounds {
                Slider(value: Binding(get: { min(max(mid, b.lowerBound), b.upperBound) }, set: { apply("likely", ($0 / step).rounded() * step) }), in: b)
                HStack {
                    Stepper("low", onIncrement: { apply("low", min(b.upperBound, lo + step * 5)) },
                            onDecrement: { apply("low", max(b.lowerBound, lo - step * 5)) }).font(.caption)
                    Stepper("high", onIncrement: { apply("high", min(b.upperBound, hi + step * 5)) },
                            onDecrement: { apply("high", max(b.lowerBound, hi - step * 5)) }).font(.caption)
                }
            } else {
                HStack {
                    field("low", lo)
                    field("likely", mid)
                    field("high", hi)
                }
            }
            if !note.isEmpty { Text(note).font(.caption2).foregroundStyle(.secondary) }
        }
    }

    private func field(_ k: String, _ v: Double) -> some View {
        TextField(k, value: Binding(get: { v }, set: { apply(k, $0) }), format: .number.precision(.fractionLength(0...2)))
            .keyboardType(.decimalPad).textFieldStyle(.roundedBorder).font(.caption.monospacedDigit())
    }

    private func f(_ v: Double) -> String {
        percent ? Dec.pct(v) : bounds == nil ? Dec.usd(v) : String(format: "%.0f", v)
    }
}

// MARK: - Journal sheets

struct ChooseSheet: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    let id: Int
    let option: String
    let label: String
    var onDone: () async -> Void = {}
    @State private var remind = false
    @State private var date = Calendar.current.date(byAdding: .month, value: 1, to: Date()) ?? Date()
    @State private var error: String?

    var body: some View {
        OwnStack {
            Form {
                Section {
                    Text("You went with \(label).")
                    Toggle("Remind me to say how it went", isOn: $remind)
                    if remind { DatePicker("On", selection: $date, in: Date()..., displayedComponents: .date) }
                } footer: { Text("One reminder on that day, nothing else. Today's probabilities are kept so they can be scored against what happens.") }
                if let error { Text(error).font(.footnote).foregroundStyle(.red) }
            }
            .navigationTitle("Your choice")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save") { Task { await save() } } }
            }
        }
    }

    private func save() async {
        var p: Dec.J = ["id": id, "option": option]
        if remind {
            let f = DateFormatter()
            f.dateFormat = "yyyy-MM-dd"
            p["review_on"] = f.string(from: date)
        }
        do {
            _ = try await Hunt.call("app_decision_choose", p, store.creds)
            await onDone()
            dismiss()
        } catch { self.error = APIError.describe(error) }
    }
}

/// "How did it go": what happened to each uncertainty (scored against the probabilities kept at the choice) and a
/// 1-5 satisfaction.
struct ReviewSheet: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    let id: Int
    let d: Dec.J
    var onDone: () async -> Void = {}
    @State private var picks: [String: String] = [:]
    @State private var stars = 0
    @State private var note = ""
    @State private var error: String?

    struct Item: Identifiable {
        let id: String
        let label: String
        let outcomes: [Item]
    }

    private var uncs: [Item] {
        let pred = ((d["predicted"] as? Dec.J)?["uncertainties"] as? Dec.J) ?? [:]
        return pred.keys.sorted().compactMap { (k: String) -> Item? in
            guard let u = pred[k] as? Dec.J else { return nil }
            let outs = ((u["outcomes"] as? Dec.J) ?? [:])
                .map { Item(id: $0.key, label: (($0.value as? Dec.J)?["label"] as? String) ?? $0.key, outcomes: []) }
                .sorted { $0.label < $1.label }
            return Item(id: k, label: u["label"] as? String ?? k, outcomes: outs)
        }
    }

    var body: some View {
        OwnStack {
            Form {
                ForEach(uncs) { u in
                    Picker(u.label, selection: Binding(get: { picks[u.id] ?? "" }, set: { picks[u.id] = $0 })) {
                        Text("Not known yet").tag("")
                        ForEach(u.outcomes) { o in Text(o.label).tag(o.id) }
                    }
                    .pickerStyle(.menu)
                }
                Section("How happy are you with it") {
                    HStack {
                        ForEach(1...5, id: \.self) { i in
                            Button { stars = i } label: {
                                Image(systemName: i <= stars ? "star.fill" : "star").font(.title2).foregroundStyle(.orange)
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                    TextField("Note (optional)", text: $note, axis: .vertical)
                }
                if let error { Text(error).font(.footnote).foregroundStyle(.red) }
            }
            .navigationTitle("How did it go?")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save") { Task { await save() } }.disabled(stars == 0 && picks.isEmpty) }
            }
            .onAppear {
                for (k, v) in (d["outcome"] as? Dec.J) ?? [:] { if let s = v as? String { picks[k] = s } }
                stars = Hunt.int(d["satisfaction"]) ?? 0
                note = d["review_note"] as? String ?? ""
            }
        }
    }

    private func save() async {
        var p: Dec.J = ["id": id, "outcomes": picks.filter { !$0.value.isEmpty }, "note": note]
        if stars > 0 { p["satisfaction"] = stars }
        do {
            _ = try await Hunt.call("app_decision_review", p, store.creds)
            await onDone()
            dismiss()
        } catch { self.error = APIError.describe(error) }
    }
}
