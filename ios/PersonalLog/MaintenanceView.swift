import SwiftUI

/// What needs looking after (public.app_maintenance_with_integrations: app_maintenance plus the broken integrations): the water bottles' water and batteries, the robot vacuum's
/// filter / brushes / sensors / tanks, the bed's water, what charges, every battery sensor, and how long each
/// supplement / medication lasts (food.supplement_left, from the amount set here less what's logged since). Most
/// pressing first; each says which task takes care of it (the Tasks tab adds it when it's low).
struct MaintenanceView: View {
    var embedded = false   // pushed from More: the More stack's bar, not a second one
    @EnvironmentObject var store: Store
    @State private var items: [[String: Any]] = []
    @State private var supplements: [[String: Any]] = []
    @State private var lowDays = 10.0
    @State private var updated: Date?
    @State private var error: String?
    @State private var editing: Stock?

    struct Stock: Identifiable {
        let key, name, unit: String
        let perDay: Double
        var count: Double
        var each: Double
        var id: String { key }
    }

    private func urgency(_ x: [String: Any]) -> Double { (x["urgency"] as? NSNumber)?.doubleValue ?? 0 }

    var body: some View {
        RootStack(embedded: embedded) {
            List {
                if let error { Text(error).font(.footnote).foregroundStyle(.red) }
                let tracked = supplements.filter { $0["days_left"] is NSNumber }
                let pressing = (items.filter { urgency($0) >= 0.5 }.map { ("item", $0) }
                                + tracked.filter { urgency($0) >= 0.5 }.map { ("supplement", $0) })
                    .sorted { urgency($0.1) > urgency($1.1) }
                if !pressing.isEmpty {
                    Section("Most pressing") {
                        ForEach(Array(pressing.enumerated()), id: \.offset) { _, p in
                            if p.0 == "item" { itemRow(p.1, showGroup: true) } else { supplementRow(p.1) }
                        }
                    }
                }
                let groups = Array(Set(items.compactMap { $0["group"] as? String })).sorted()
                ForEach(groups, id: \.self) { g in
                    let rest = items.filter { $0["group"] as? String == g && urgency($0) < 0.5 }
                    if !rest.isEmpty {
                        Section(g) { ForEach(Array(rest.enumerated()), id: \.offset) { _, x in itemRow(x, showGroup: false) } }
                    }
                }
                Section {
                    ForEach(Array(tracked.filter { urgency($0) < 0.5 }.enumerated()), id: \.offset) { _, x in supplementRow(x) }
                    let untracked = supplements.filter { !($0["days_left"] is NSNumber) }
                    if !untracked.isEmpty {
                        DisclosureGroup("Not tracked (\(untracked.count))") {
                            ForEach(Array(untracked.enumerated()), id: \.offset) { _, x in supplementRow(x) }
                        }
                    }
                } header: { Text("Supplements & medications") } footer: {
                    Text("Tap one to set how many are left; what you log comes off it. \"Reorder supplements\" goes on Tasks when one has \(Int(lowDays)) days or less.")
                }
                if let updated { Text("Home Assistant readings as of \(Fmt.ago(updated))").font(.caption).foregroundStyle(.secondary) }
            }
            .navigationTitle("Maintenance")
            .navigationBarTitleDisplayMode(.inline)
            .refreshable { await load() }
            .task { await load() }
            .sheet(item: $editing) { s in StockSheet(stock: s) { await load() } }
        }
    }

    private func itemRow(_ x: [String: Any], showGroup: Bool) -> some View {
        let u = urgency(x)
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(x["label"] as? String ?? "").fontWeight(u >= 1 ? .semibold : .regular)
                Spacer()
                Text(x["text"] as? String ?? "").monospacedDigit()
                    .foregroundStyle(u >= 1 ? .red : u >= 0.5 ? .orange : .secondary)
            }
            if let v = (x["value"] as? NSNumber)?.doubleValue {
                ProgressView(value: min(max(v, 0), 100), total: 100).tint(u >= 1 ? .red : u >= 0.6 ? .orange : .green)
            }
            let sub = [showGroup ? x["group"] as? String : nil, (x["chore"] as? String).map { "Task: \($0)" }].compactMap { $0 }
            if !sub.isEmpty { Text(sub.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary) }
        }
    }

    private func supplementRow(_ x: [String: Any]) -> some View {
        let u = urgency(x)
        let unit = x["unit"] as? String ?? ""
        let per = (x["per_day"] as? NSNumber)?.doubleValue ?? 0
        let days = (x["days_left"] as? NSNumber)?.doubleValue
        return Button {
            let count = (x["count_left"] as? NSNumber)?.doubleValue ?? 30
            let stock = (x["stock"] as? NSNumber)?.doubleValue
            let left = (x["left_amount"] as? NSNumber)?.doubleValue
            let each = stock != nil && count > 0 ? (left ?? 0) / count : per
            editing = Stock(key: x["key"] as? String ?? "", name: x["name"] as? String ?? "", unit: unit, perDay: per,
                            count: count.rounded(), each: each > 0 ? each : per)
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(x["name"] as? String ?? "").foregroundStyle(Color.primary).fontWeight(u >= 1 ? .semibold : .regular)
                    Text(per > 0 ? "\(Fmt.amount(per)) \(unit) a day" : "not taken lately").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if let days {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(days < 1 ? "out" : "\(Int(days.rounded())) days").monospacedDigit()
                            .foregroundStyle(u >= 1 ? .red : u >= 0.5 ? .orange : .secondary)
                        if let c = (x["count_left"] as? NSNumber)?.doubleValue {
                            Text("\(Fmt.amount(c)) left").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                } else {
                    Text("Set").foregroundStyle(.tint)
                }
            }
        }
    }

    private func load() async {
        do {
            let data = try await API(creds: store.creds).rpc("app_maintenance_with_integrations")
            let j = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
            items = j["items"] as? [[String: Any]] ?? []
            supplements = j["supplements"] as? [[String: Any]] ?? []
            lowDays = (j["supplement_low_days"] as? NSNumber)?.doubleValue ?? 10
            updated = (j["updated"] as? String).flatMap(ChoreTime.instant)
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// How many of a supplement are left and how much each is (in its unit); what's logged from now on comes off it.
private struct StockSheet: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    @State var stock: MaintenanceView.Stock
    let done: () async -> Void
    @State private var error: String?

    init(stock: MaintenanceView.Stock, done: @escaping () async -> Void) {
        _stock = State(initialValue: stock)
        self.done = done
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("How many left") {
                        TextField("Count", value: $stock.count, format: .number).keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                    }
                    LabeledContent("Each (\(stock.unit))") {
                        TextField("Amount", value: $stock.each, format: .number).keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                    }
                } footer: {
                    Text(stock.perDay > 0
                         ? "At \(Fmt.amount(stock.perDay)) \(stock.unit) a day that's about \(Int((stock.count * stock.each / stock.perDay).rounded())) days."
                         : "Not taken in the last 30 days.")
                }
                Section {
                    Button("Stop tracking", role: .destructive) { Task { await save(count: nil) } }
                }
                if let error { Text(error).font(.footnote).foregroundStyle(.red) }
            }
            .navigationTitle(stock.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save") { Task { await save(count: stock.count) } } }
            }
        }
    }

    private func save(count: Double?) async {
        do {
            var args: [String: Any] = ["p_key": stock.key, "p_each": stock.each]
            if let count { args["p_count"] = count } else { args["p_count"] = NSNull() }
            _ = try await API(creds: store.creds).rpc("app_supplement_stock_set", json: args)
            await done()
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
