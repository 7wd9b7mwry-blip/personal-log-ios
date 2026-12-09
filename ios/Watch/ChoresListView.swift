import SwiftUI

struct ChoresListView: View {
    @ObservedObject var list = ChoreList.shared

    private var days: [String] { list.items.map(\.day).reduce(into: []) { if !$0.contains($1) { $0.append($1) } } }

    var body: some View {
        List {
            if list.items.isEmpty {
                Text(list.loading ? "Loading…" : (list.message ?? "Nothing planned.")).font(.footnote)
            }
            ForEach(Array(days.enumerated()), id: \.element) { i, d in
                Section(i == 0 ? "Today" : "Tomorrow") {
                    ForEach(list.items.filter { $0.day == d }) { c in
                        NavigationLink { ChoreDetailView(chore: c) } label: {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(c.name).lineLimit(2)
                                Text(c.start.formatted(date: .omitted, time: .shortened) + (c.minutes > 0 ? " · \(c.minutes) min" : "")
                                     + (c.room.map { " · \($0)" } ?? ""))
                                    .font(.caption2).foregroundStyle(c.late ? Color.orange : Color.secondary)
                            }
                        }
                    }
                }
            }
            if let m = list.message, !list.items.isEmpty { Text(m).font(.footnote).foregroundStyle(.red) }
        }
        .navigationTitle("Chores")
        .task { await list.refresh() }
    }
}

struct ChoreDetailView: View {
    let chore: WatchChore
    @ObservedObject var list = ChoreList.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            Text(chore.name).font(.headline)
            Button { Task { await list.act(chore, "done"); dismiss() } } label: { Label("Done", systemImage: "checkmark.circle") }
                .handGestureShortcut(.primaryAction)
            Button { Task { await list.act(chore, "later", minutes: 30); dismiss() } } label: { Label("In 30 min", systemImage: "clock") }
            Button { Task { await list.act(chore, "tomorrow"); dismiss() } } label: { Label("Tomorrow", systemImage: "moon") }
        }
        .navigationTitle("Chore")
    }
}
