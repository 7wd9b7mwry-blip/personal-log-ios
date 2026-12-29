import SwiftUI

/// Done list (phone request #1498): the bigger things that got done each day, week and month, a few short lines each.
/// scripts/done_log.py condenses each day's commits across the repos (small fixes left out); weeks and months are
/// condensed from the day lists. Reads public.app_done_log().
struct DoneListView: View {
    @EnvironmentObject var store: Store
    @State private var d: [String: Any] = [:]
    @State private var error: String?
    @State private var kind = "day"

    private func periods(_ k: String) -> [[String: Any]] { d[k] as? [[String: Any]] ?? [] }
    private func items(_ p: [String: Any]) -> [[String: Any]] { p["items"] as? [[String: Any]] ?? [] }

    var body: some View {
        List {
            if let e = error { Text(e).font(.footnote).foregroundStyle(.red) }
            if let w = periods("week").first {
                AISummaryCard(headline: items(w).isEmpty ? "Nothing big done this week yet"
                                  : "This week: \(items(w).count) bigger things done",
                              notes: items(w).prefix(3).map { $0["text"] as? String ?? "" })
                    .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
            }
            Picker("Period", selection: $kind) {
                Text("Day").tag("day"); Text("Week").tag("week"); Text("Month").tag("month")
            }
            .pickerStyle(.segmented)
            if periods(kind).isEmpty && error == nil {
                Text("No lists yet: they're written hourly from the day's work.").foregroundStyle(.secondary)
            }
            ForEach(periods(kind).indices, id: \.self) { i in
                let p = periods(kind)[i]
                Section {
                    if items(p).isEmpty { Text("Nothing big").font(.callout).foregroundStyle(.secondary) }
                    ForEach(items(p).indices, id: \.self) { k in
                        let it = items(p)[k]
                        VStack(alignment: .leading, spacing: 2) {
                            Text(it["text"] as? String ?? "").font(.callout)
                            if let a = it["area"] as? String, !a.isEmpty {
                                Text(a).font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                    }
                } header: {
                    HStack {
                        Text(label(p))
                        Spacer()
                        if (p["partial"] as? Bool) == true { Text("so far").font(.caption2) }
                    }
                }
            }
        }
        .navigationTitle("Done list")
        .refreshable { await load() }
        .task { await load() }
    }

    private func label(_ p: [String: Any]) -> String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.timeZone = TimeZone(identifier: "America/New_York")
        guard let s = p["period_start"] as? String, let day = f.date(from: s) else { return "" }
        let o = DateFormatter(); o.timeZone = f.timeZone
        switch kind {
        case "week": o.dateFormat = "'Week of' MMM d"
        case "month": o.dateFormat = "MMMM yyyy"
        default: o.dateFormat = "EEE MMM d"
        }
        return o.string(from: day)
    }

    private func load() async {
        do {
            let data = try await API(creds: store.creds).rpc("app_done_log")
            d = (try JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
            error = nil
        } catch { self.error = APIError.describe(error) }
    }
}
