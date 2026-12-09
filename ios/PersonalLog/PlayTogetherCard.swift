import SwiftUI

/// Media > Games report: "Play together" (request #233, public.app_coop_picks, analysis/coop_picks.py): co-op games
/// for two ranked by how close they are to the co-op games we loved, built-for-two design, how forgiving they are and
/// whether they work on the couch (PC / Deck) or with crossplay to the PS5. Played games are left out. Hand-entered
/// Switch games follow, marked as not scored. A row opens the game's title sheet.
struct PlayTogetherCard: View {
    @EnvironmentObject var store: Store
    var open: (WatchedView.Title) -> Void
    @State private var data: [String: Any] = [:]
    @State private var showAll = false
    @State private var failed = false

    private var items: [[String: Any]] { data["items"] as? [[String: Any]] ?? [] }
    private var extra: [[String: Any]] { data["extra"] as? [[String: Any]] ?? [] }

    var body: some View {
        Card(title: "Play together", intro: data["note"] as? String
             ?? "Co-op games for two, like the ones we loved; played games left out.") {
            if items.isEmpty && extra.isEmpty {
                Muted(text: failed ? "Couldn't load the co-op picks." : "Loading…")
            }
            ForEach(Array(items.prefix(showAll ? 25 : 8).enumerated()), id: \.offset) { _, g in
                Button { open(WatchedView.Title(["imdb": "steam:\(g["appid"] as? String ?? "")",
                                                 "name": g["name"] as? String ?? "?", "kind": "game"])) } label: {
                    PlayTogetherRow(item: g)
                }
                .buttonStyle(.plain)
            }
            if items.count > 8 {
                Button(showAll ? "Show fewer" : "Show all \(min(items.count, 25))") { showAll.toggle() }
                    .font(.system(size: 14)).padding(.top, 6)
            }
            if !extra.isEmpty {
                SubHeader(text: "Switch (not scored by the model)")
                ForEach(Array(extra.enumerated()), id: \.offset) { _, e in PlayTogetherExtraRow(item: e) }
            }
            if let h = heldOutLine { Muted(text: h).padding(.top, 8) }
        }
        .task { await load() }
    }

    /// "Check: It Takes Two ranked 3rd of 400 when held out, ..."
    private var heldOutLine: String? {
        let rows = data["heldout"] as? [[String: Any]] ?? []
        guard !rows.isEmpty else { return nil }
        let parts = rows.compactMap { r -> String? in
            guard let g = r["game"] as? String, let k = (r["rank"] as? NSNumber)?.intValue else { return nil }
            return "\(g) #\(k)"
        }
        let n = (rows.first?["n"] as? NSNumber)?.intValue ?? 0
        return "Check: each loved co-op game scored from the others ranked " + parts.joined(separator: ", ")
            + " of \(n) candidates."
    }

    private func load() async {
        guard let d = try? await API(creds: store.creds).rpc("app_coop_picks"),
              let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { failed = true; return }
        data = j
        failed = false
    }
}

struct PlayTogetherRow: View {
    let item: [String: Any]

    var body: some View {
        CardLine(chevron: true) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("\((item["rank"] as? NSNumber)?.intValue ?? 0). " + (item["name"] as? String ?? "?"))
                    .font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                TierPill(tier: (item["label"] as? String ?? "best guess").lowercased())
            }
            if let w = item["why"] as? String, !w.isEmpty {
                Muted(text: w).fixedSize(horizontal: false, vertical: true)
            }
            Muted(text: facts).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var facts: String {
        var p: [String] = []
        if let pl = item["platforms"] as? [String], !pl.isEmpty { p.append(pl.joined(separator: ", ")) }
        if let o = item["owned_on"] as? [String], !o.isEmpty {
            p.append("owned on " + o.joined(separator: " + "))
        } else if let c = (item["price_cents"] as? NSNumber)?.doubleValue {
            p.append(c == 0 ? "free" : (c / 100).formatted(.currency(code: "USD")))
        }
        return p.joined(separator: " · ")
    }
}

struct PlayTogetherExtraRow: View {
    let item: [String: Any]

    var body: some View {
        CardLine {
            Text(item["name"] as? String ?? "?").font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text)
            Muted(text: [item["platform"] as? String, item["players"] as? String].compactMap { $0 }.joined(separator: " · "))
            if let n = item["notes"] as? String { Muted(text: n).fixedSize(horizontal: false, vertical: true) }
        }
    }
}
