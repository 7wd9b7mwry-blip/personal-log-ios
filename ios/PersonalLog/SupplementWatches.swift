import SwiftUI

/// Supplement product watches (phone request #248): one product watch per supplement taken / top recommended
/// (scripts/supplement_watch.py; stores incl. Nootropics Depot), judged on the research-backed form and dose,
/// third-party testing, the brand, cost a day and the seller. Mark the product you take on its page ("I take this
/// one"); a watch whose best-ranked product clearly beats yours (8+ points, or about as good and 25 %+ cheaper a day)
/// shows "switch". RPCs: public.app_supplement_watches, app_supplement_watch_start, app_supplement_watch_run (run now
/// / run all, #259), app_hunt_candidate {mine}.
enum SupplementWatches {
    static func load(_ creds: Credentials) async throws -> [[String: Any]] {
        let d = try await API(creds: creds).rpc("app_supplement_watches")
        return (try JSONSerialization.jsonObject(with: d) as? [[String: Any]]) ?? []
    }

    /// Queues one watch ({"id"}) or every switched-on one ({"all": true}) for the hunt worker's next pass (#259).
    static func run(_ p: [String: Any], _ creds: Credentials) async throws -> Int {
        let r = try await Hunt.call("app_supplement_watch_run", p, creds) as? [String: Any]
        return Hunt.int(r?["queued"]) ?? 0
    }

    /// The best combinations (phone request #254, public.app_supplement_plans): scope "stack" / "stack_plus".
    static func plans(_ creds: Credentials) async throws -> [[String: Any]] {
        let d = try await API(creds: creds).rpc("app_supplement_plans")
        return (try JSONSerialization.jsonObject(with: d) as? [[String: Any]]) ?? []
    }

    /// "$0.51 a day (now $1.41) · 6 of 51 covered · quality 65"
    static func planLine(_ p: [String: Any]) -> String {
        if let e = p["error"] as? String { return e }
        var parts: [String] = []
        if let u = Hunt.num(p["usd_per_day"]) {
            var t = String(format: "$%.2f a day", u)
            if let n = Hunt.num(p["now_usd_per_day"]), n > 0 { t += String(format: " (now $%.2f)", n) }
            parts.append(t)
        }
        parts.append("\(Hunt.int(p["covered"]) ?? 0) of \(Hunt.int(p["targets"]) ?? 0) covered")
        if let q = Hunt.num(p["quality"]) { parts.append("quality \(Int(q.rounded()))") }
        return parts.joined(separator: " · ")
    }

    /// "$0.25 a day · score 90 · Amazon · saves $0.24 a day vs the next best"
    static func pickLine(_ p: [String: Any]) -> String {
        var parts: [String] = []
        if let u = Hunt.num(p["usd_per_day"]) { parts.append(String(format: "$%.2f a day", u)) }
        if let t = Hunt.num(p["total"]) { parts.append("score \(Int(t.rounded()))") }
        if let s = p["store"] as? String { parts.append(s) }
        if let v = Hunt.num(p["value"]), v >= 0.005 { parts.append(String(format: "worth $%.2f a day over the next best", v)) }
        return parts.joined(separator: " · ")
    }

    /// "Thorne Magnesium Bisglycinate · $0.21 a day · 74"
    static func line(_ p: [String: Any]?) -> String? {
        guard let p, let t = p["title"] as? String else { return nil }
        var parts = [t]
        if let u = Hunt.num(p["usd_per_day"]) { parts.append(String(format: "$%.2f a day", u)) }
        else if let m = Hunt.money(p["price"]) { parts.append(m) }
        if let s = Hunt.num(p["total"]) { parts.append(String(Int(s.rounded()))) }
        return parts.joined(separator: " · ")
    }
}

/// Meds & supplements > Product watches: the best combinations, switch suggestions, then what you take grouped by the
/// pack you take it in (its combo watch first: multis covering the pack, #254), then the recommended ones.
struct SupplementWatchesView: View {
    @EnvironmentObject var store: Store
    @State private var items: [[String: Any]] = []
    @State private var plans: [[String: Any]] = []
    @State private var error: String?
    @State private var loaded = false
    @State private var runMsg: String?
    @State private var confirmRunAll = false

    private func part(_ f: ([String: Any]) -> Bool) -> [[String: Any]] { items.filter(f) }

    var body: some View {
        List {
            if let error { Text(error).font(.footnote).foregroundStyle(.red) }
            Section {
                Text("One product watch per supplement you take and the top recommended ones: stores incl. Nootropics Depot, ranked on the research-backed form and dose, third-party testing, the brand, cost a day and the seller. Open a product and tap \"I take this one\"; a better or much cheaper one then shows as a switch. Swipe a watch right (or long-press it) to run it now.")
                    .font(.caption).foregroundStyle(.secondary)
                let active = items.filter { $0["active"] as? Bool == true }.count
                if active > 0 {
                    HStack {
                        if let runMsg { Text(runMsg).font(.caption2).foregroundStyle(.secondary) }
                        Spacer()
                        Button("Run all (\(active))") { confirmRunAll = true }.buttonStyle(.bordered)
                    }
                }
            }
            if !plans.isEmpty {
                Section {
                    ForEach(Array(plans.enumerated()), id: \.offset) { _, p in
                        NavigationLink { SupplementPlanView(plan: p) } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(SupplementPlanView.title(p)).font(.subheadline.bold())
                                Text(SupplementWatches.planLine(p)).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                } header: { Text("Best combination") } footer: {
                    Text("The cheapest set of products, single supplements and multis, covering each supplement at its dose, weighted by quality.")
                }
            }
            let sw = part { $0["switch"] as? Bool == true }
            if !sw.isEmpty { Section("Switch suggested") { ForEach(Array(sw.enumerated()), id: \.offset) { _, w in row(w) } } }
            let taken = part { $0["switch"] as? Bool != true && $0["taken"] as? Bool == true }
            let packs = Array(Set(taken.compactMap { $0["pack"] as? String })).sorted()
            ForEach(packs, id: \.self) { pk in
                let ws = taken.filter { $0["pack"] as? String == pk }
                    .sorted { ($0["combo"] as? Bool == true ? 0 : 1) < ($1["combo"] as? Bool == true ? 0 : 1) }
                Section(pk) { ForEach(Array(ws.enumerated()), id: \.offset) { _, w in row(w) } }
            }
            let single = taken.filter { ($0["pack"] as? String) == nil }
            if !single.isEmpty {
                Section(packs.isEmpty ? "What you take" : "Taken on their own") { ForEach(Array(single.enumerated()), id: \.offset) { _, w in row(w) } }
            }
            let recs = part { $0["switch"] as? Bool != true && $0["taken"] as? Bool != true }
            if !recs.isEmpty { Section("Recommended") { ForEach(Array(recs.enumerated()), id: \.offset) { _, w in row(w) } } }
            if loaded && items.isEmpty && error == nil { Text("No supplement watches yet.").foregroundStyle(.secondary) }
        }
        .navigationTitle("Product watches")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Run all supplement watches now?", isPresented: $confirmRunAll, titleVisibility: .visible) {
            Button("Run all") { Task { await run(["all": true]) } }
        } message: {
            Text("They run one at a time, about 15 minutes each, so all of them take several hours; other product searches wait behind them.")
        }
        .task { await load() }
        .refreshable { await load() }
    }

    private func row(_ w: [String: Any]) -> some View {
        NavigationLink { HuntView(id: Hunt.int(w["search_id"]) ?? 0) } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(w["combo"] as? Bool == true ? "Multis covering all of it" : w["name"] as? String ?? "?").font(.subheadline.bold())
                    if w["switch"] as? Bool == true { Pill(text: "switch", kind: .warn) }
                    if w["queued"] as? Bool == true { Pill(text: "queued", kind: .info) }
                    Spacer()
                    Text("\(Hunt.int(w["products"]) ?? 0) products").font(.caption2).foregroundStyle(.secondary)
                }
                if let m = SupplementWatches.line(w["mine"] as? [String: Any]) {
                    Text("Yours: " + m).font(.caption).lineLimit(2)
                }
                if let b = SupplementWatches.line(w["best"] as? [String: Any]),
                   Hunt.int((w["best"] as? [String: Any])?["id"]) != Hunt.int((w["mine"] as? [String: Any])?["id"]) {
                    Text("Best: " + b).font(.caption).foregroundStyle(w["switch"] as? Bool == true ? Theme.good : .secondary).lineLimit(2)
                } else if w["best"] == nil || w["best"] is NSNull {
                    Text(Hunt.int(w["products"]) ?? 0 > 0 ? "Products found; scoring them." : "Not run yet (each watch runs once a day).")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .swipeActions(edge: .leading) {
            Button { Task { await run(["id": Hunt.int(w["search_id"]) ?? 0]) } } label: { Label("Run now", systemImage: "play.fill") }
                .tint(.blue)
        }
        .contextMenu {
            Button { Task { await run(["id": Hunt.int(w["search_id"]) ?? 0]) } } label: { Label("Run now", systemImage: "play.fill") }
        }
    }

    private func run(_ p: [String: Any]) async {
        do {
            let n = try await SupplementWatches.run(p, store.creds)
            runMsg = n == 1 ? "Queued: the PC starts it within ~10 minutes."
                : "Queued \(n): the PC runs them one at a time, about 15 minutes each."
            await load()
        } catch { self.error = APIError.describe(error) }
    }

    private func load() async {
        do { items = try await SupplementWatches.load(store.creds); error = nil } catch { self.error = error.localizedDescription }
        plans = (try? await SupplementWatches.plans(store.creds)) ?? []
        loaded = true
    }
}

/// One best combination (phone request #254): its picks, most effective first (how much worse the best plan without
/// each one is), what each covers, extras a multi adds (none harmful: those are left out), and what isn't covered yet.
struct SupplementPlanView: View {
    let plan: [String: Any]

    static func title(_ p: [String: Any]) -> String {
        p["scope"] as? String == "stack_plus" ? "What you take + recommended" : "What you take"
    }

    var body: some View {
        let picks = plan["picks"] as? [[String: Any]] ?? []
        List {
            Section {
                Text(SupplementWatches.planLine(plan)).font(.subheadline)
                Text(plan["scope"] as? String == "stack_plus"
                     ? "The supplements you want plus the top recommended ones, each at its research-effective dose."
                     : "The supplements you want, each at its research-effective dose; \"now\" is what the covered ones cost you today.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if !picks.isEmpty {
                Section("Most effective picks first") {
                    ForEach(Array(picks.enumerated()), id: \.offset) { _, p in
                        NavigationLink { HuntView(id: Hunt.int(p["search_id"]) ?? 0) } label: { pickRow(p) }
                    }
                }
            }
            if let m = plan["missing"] as? [String], !m.isEmpty {
                Section {
                    Text(m.joined(separator: ", ")).font(.caption).foregroundStyle(.secondary)
                } header: { Text("Not covered yet (\(m.count))") } footer: {
                    Text("No checked product with a price and a dose count yet. It fills in as the watches run (every 3 days; combinations daily).")
                }
            }
            if let f = plan["filler"] as? [String], !f.isEmpty {
                Section {
                    Text(f.joined(separator: ", ")).font(.caption).foregroundStyle(.secondary)
                } header: { Text("Filler, not required (\(f.count))") } footer: {
                    Text("Token amounts that come with your packs, or nutrients your diet covers: fine if a product has them, never searched for on their own.")
                }
            }
        }
        .navigationTitle(Self.title(plan))
        .navigationBarTitleDisplayMode(.inline)
    }

    private func pickRow(_ p: [String: Any]) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(p["title"] as? String ?? "?").font(.subheadline.bold()).lineLimit(2)
                if p["combo"] as? Bool == true { Pill(text: "multi", kind: .info) }
                if p["mine"] as? Bool == true { Pill(text: "yours", kind: .good) }
            }
            Text(SupplementWatches.pickLine(p)).font(.caption).foregroundStyle(.secondary)
            if let c = p["covers"] as? [String], !c.isEmpty {
                Text("Covers: " + c.joined(separator: ", ")).font(.caption).lineLimit(3)
            }
            if let x = p["extras"] as? [String], !x.isEmpty {
                Text("Also gives: " + x.joined(separator: ", ")).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
            }
        }
    }
}

/// A supplement sheet's "Products" section (Rankings and Recommendations): its product watch, or start one.
struct SupplementWatchSection: View {
    @EnvironmentObject var store: Store
    let key: String
    @State private var watch: [String: Any]?
    @State private var startedID: Int?
    @State private var error: String?
    @State private var busy = false

    var body: some View {
        Section {
            if let id = Hunt.int(watch?["search_id"]) ?? startedID {
                NavigationLink { HuntView(id: id) } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Label("Product watch", systemImage: "scope")
                            if watch?["switch"] as? Bool == true { Pill(text: "switch", kind: .warn) }
                        }
                        if let m = SupplementWatches.line(watch?["mine"] as? [String: Any]) { Text("Yours: " + m).font(.caption).foregroundStyle(.secondary) }
                        if let b = SupplementWatches.line(watch?["best"] as? [String: Any]) { Text("Best: " + b).font(.caption).foregroundStyle(.secondary) }
                    }
                }
            } else {
                Button(busy ? "Starting…" : "Start a product watch") { Task { await start() } }.disabled(busy)
            }
            if let error { Text(error).font(.caption).foregroundStyle(.red) }
        } header: {
            Text("Products")
        } footer: {
            Text("Stores incl. Nootropics Depot, ranked on form and dose, third-party testing, brand, cost a day and seller.")
        }
        .task {
            if let all = try? await SupplementWatches.load(store.creds) { watch = all.first { $0["key"] as? String == key } }
        }
    }

    private func start() async {
        busy = true
        defer { busy = false }
        do {
            let r = try await Hunt.call("app_supplement_watch_start", ["key": key], store.creds) as? [String: Any]
            startedID = Hunt.int(r?["id"])
            error = nil
        } catch { self.error = error.localizedDescription }
    }
}
