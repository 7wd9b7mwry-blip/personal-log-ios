import SwiftUI

/// Home: tonight's pick (feature request #91, public.app_tonight_pick): one movie, show or game from the combined
/// rankings (not seen / played yet) that fits the time left before tonight's wind-down: a suggestion, not something
/// playing. No guess of who's home (the user, 2026-12-02). A tap opens the title sheet (rate / details). The server
/// logs each showing (analysis.rec_exposure), so uptake is measured like the other lists.
struct TonightSection: View {
    @EnvironmentObject var store: Store
    @State private var data: [String: Any] = [:]
    @State private var looking: WatchedView.Title?
    @State private var rating: WatchedView.Title?
    @State private var error: String?

    private var pick: [String: Any]? { data["pick"] as? [String: Any] }
    /// Solo / Co-op (the user, 2026-12-02): co-op limits games to couch co-op / split screen; sticks until changed
    private var coop: Binding<String> {
        Binding(get: { data["company"] as? String == "together" ? "together" : "alone" },
                set: { v in Task { await load(v) } })
    }

    var body: some View {
        Section {
            if let p = pick {
                let t = WatchedView.Title(p)
                Button { looking = t } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(t.name).font(.headline).foregroundStyle(.primary)
                        Text(line(p, t)).font(.subheadline).foregroundStyle(.secondary)
                        if let why = t.why, !why.isEmpty {
                            Text(why).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        }
                    }
                }
                .buttonStyle(.plain)
            } else if let why = data["why"] as? String {
                Text("No pick: \(why)").font(.footnote).foregroundStyle(.secondary)
            } else if let error {
                Text(error).font(.footnote).foregroundStyle(.red)
            }
            PickerRow(label: "Playing", selection: coop, options: [("alone", "Solo"), ("together", "Co-op")])
        } header: {
            Text("Suggested for tonight")
        }
        .task { await load() }
        .sheet(item: $looking) { t in
            LookupSheet(title: t, rate: {
                looking = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { rating = t }
            })
        }
        .sheet(item: $rating, onDismiss: { Task { await load() } }) { t in RateSheet(title: t) }
    }

    /// "Show · 3 × 21 min · wind-down 11:30 PM · score 91"
    private func line(_ p: [String: Any], _ t: WatchedView.Title) -> String {
        let kind = t.kind == "series" ? "Show" : t.isGame ? "Game" : "Movie"
        var parts = ["\(kind) you haven't started"]
        if let fits = p["fits"] as? String { parts.append(fits) }
        if let w = data["wind_down"] as? String { parts.append("wind-down \(w)") }
        if let c = t.combined { parts.append("score \(c)") }
        return parts.joined(separator: " · ")
    }

    private func load(_ mode: String? = nil) async {
        do {
            var args: [String: Any] = [:]
            if let mode { args["p_company"] = mode }
            let d = try await API(creds: store.creds).rpc("app_tonight_pick", json: args)
            data = (try JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}
