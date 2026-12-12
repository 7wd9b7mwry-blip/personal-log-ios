import SwiftUI

/// Supplement product watches (phone request #248): one product watch per supplement taken / top recommended
/// (scripts/supplement_watch.py; stores incl. Nootropics Depot), judged on the research-backed form and dose,
/// third-party testing, the brand, cost a day and the seller. Mark the product you take on its page ("I take this
/// one"); a watch whose best-ranked product clearly beats yours (8+ points, or about as good and 25 %+ cheaper a day)
/// shows "switch". RPCs: public.app_supplement_watches, app_supplement_watch_start, app_hunt_candidate {mine}.
enum SupplementWatches {
    static func load(_ creds: Credentials) async throws -> [[String: Any]] {
        let d = try await API(creds: creds).rpc("app_supplement_watches")
        return (try JSONSerialization.jsonObject(with: d) as? [[String: Any]]) ?? []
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

/// Meds & supplements > Product watches: switch suggestions first, then what you take, then the recommended ones.
struct SupplementWatchesView: View {
    @EnvironmentObject var store: Store
    @State private var items: [[String: Any]] = []
    @State private var error: String?
    @State private var loaded = false

    private func part(_ f: ([String: Any]) -> Bool) -> [[String: Any]] { items.filter(f) }

    var body: some View {
        List {
            if let error { Text(error).font(.footnote).foregroundStyle(.red) }
            Section {
                Text("One product watch per supplement you take and the top recommended ones: stores incl. Nootropics Depot, ranked on the research-backed form and dose, third-party testing, the brand, cost a day and the seller. Open a product and tap \"I take this one\"; a better or much cheaper one then shows as a switch.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            let sw = part { $0["switch"] as? Bool == true }
            if !sw.isEmpty { Section("Switch suggested") { ForEach(Array(sw.enumerated()), id: \.offset) { _, w in row(w) } } }
            let taken = part { $0["switch"] as? Bool != true && $0["taken"] as? Bool == true }
            if !taken.isEmpty { Section("What you take") { ForEach(Array(taken.enumerated()), id: \.offset) { _, w in row(w) } } }
            let recs = part { $0["switch"] as? Bool != true && $0["taken"] as? Bool != true }
            if !recs.isEmpty { Section("Recommended") { ForEach(Array(recs.enumerated()), id: \.offset) { _, w in row(w) } } }
            if loaded && items.isEmpty && error == nil { Text("No supplement watches yet.").foregroundStyle(.secondary) }
        }
        .navigationTitle("Product watches")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .refreshable { await load() }
    }

    private func row(_ w: [String: Any]) -> some View {
        NavigationLink { HuntView(id: Hunt.int(w["search_id"]) ?? 0) } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(w["name"] as? String ?? "?").font(.subheadline.bold())
                    if w["switch"] as? Bool == true { Pill(text: "switch", kind: .warn) }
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
    }

    private func load() async {
        do { items = try await SupplementWatches.load(store.creds); error = nil } catch { self.error = error.localizedDescription }
        loaded = true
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
