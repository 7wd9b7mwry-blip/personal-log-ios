import SwiftUI

/// Supplement and medication doses (public.app_doses / app_dose_set): grouped by what each is taken with (Morning /
/// Night Supplements, a bottle's own event). Tap one to change its dose (from today or a date), stop it, or move it to
/// another event; + adds a new one. A dose stays the same every day until changed (carry-forward), so the analysis
/// sees each change from its date.
struct DosesView: View {
    @EnvironmentObject var store: Store
    @State private var doses: [[String: Any]] = []
    @State private var editing: Dose?
    @State private var adding = false
    @State private var error: String?

    struct Dose: Identifiable {
        let key, name, unit, kind: String
        var with: String
        var dose: Double
        let since: String?
        let addedInApp: Bool
        var id: String { key }
        init(_ j: [String: Any]) {
            key = j["key"] as? String ?? ""
            name = j["name"] as? String ?? key
            unit = j["unit"] as? String ?? ""
            kind = j["kind"] as? String ?? "supplement"
            with = j["with"] as? String ?? "Morning Supplements"
            dose = (j["dose"] as? NSNumber)?.doubleValue ?? 0
            since = j["since"] as? String
            addedInApp = j["added_in_app"] as? Bool ?? false
        }
    }

    private var groups: [(String, [Dose])] {
        // Labs switched on are tracked as 'routine' rows (labs_<key>, so the analysis sees the date): not doses; with
        // no event they landed under Morning Supplements as "Lab: Caffeine cutoff nudge  1 on"
        let all = doses.map(Dose.init).filter { $0.kind != "routine" }
        let order = ["Morning Supplements", "Night Supplements"]
        let keys = Array(Set(all.map(\.with))).sorted { (order.firstIndex(of: $0) ?? 9, $0) < (order.firstIndex(of: $1) ?? 9, $1) }
        return keys.map { k in (k, all.filter { $0.with == k && $0.dose > 0 }) }.filter { !$0.1.isEmpty }
            + [("Stopped", all.filter { $0.dose <= 0 })].filter { !$0.1.isEmpty }
    }

    static func fmt(_ v: Double) -> String { v == v.rounded() ? String(Int(v)) : String(format: "%g", v) }

    var body: some View {
        List {
            if let error { Text(error).foregroundStyle(.red).font(.footnote) }
            HubInsightCard(report: "Supplements & medications",
                           starters: ["Which of my supplements show any effect?", "How consistent am I with my doses?"])
                .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
            Section {
                NavigationLink(value: EntityRoute.doseDay) {   // by value (view pushes misroute later value links)
                    Label("Taken and skipped, by day", systemImage: "calendar")   // log / skip a dose, any day
                }
            }
            ForEach(groups, id: \.0) { g in
                Section(g.0) {
                    ForEach(g.1) { d in
                        Button { editing = d } label: {
                            HStack {
                                Text(d.name).foregroundStyle(.primary)
                                Spacer()
                                Text(d.dose > 0 ? "\(Self.fmt(d.dose)) \(d.unit)" : "stopped").foregroundStyle(.secondary).monospacedDigit()
                            }
                        }
                    }
                }
            }
            RecentlyDeletedSection(area: "doses")   // doses removed as added by mistake, with Restore
        }
        .navigationTitle("Meds & supplements")   // the Log hub's name too (app cohesion #310)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { Button { adding = true } label: { Image(systemName: "plus") } }
        .sheet(item: $editing, onDismiss: { Task { await load() } }) { d in DoseEdit(dose: d, events: events) }
        .sheet(isPresented: $adding, onDismiss: { Task { await load() } }) { DoseEdit(dose: nil, events: events) }
        .refreshable { await load() }
        .task { await load() }
        .onChange(of: store.deletedChange) { _, _ in Task { await load() } }   // an Undo / Restore
        .loadsRecentlyDeleted("doses")
    }

    private var events: [String] {
        Array(Set(doses.compactMap { $0["with"] as? String } + ["Morning Supplements", "Night Supplements"])).sorted()
    }

    private func load() async {
        do {
            let d = try await API(creds: store.creds).rpc("app_doses")
            doses = (try JSONSerialization.jsonObject(with: d) as? [[String: Any]]) ?? []
            error = nil
        } catch {
            self.error = APIError.describe(error)
        }
    }
}

struct DoseEdit: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    let dose: DosesView.Dose?
    let events: [String]
    @State private var name = ""
    @State private var unit = "mg"
    @State private var kind = "supplement"
    @State private var amount = ""
    @State private var with = "Morning Supplements"
    @State private var from = Date()
    @State private var error: String?
    @State private var metric: CatalogMetric?   // the dose's own metric (its key), when it has days in the analysis

    var body: some View {
        OwnStack {
            Form {
                if let error { Text(error).foregroundStyle(.red).font(.footnote) }
                if dose == nil {
                    TextField("Name", text: $name)
                    Picker("Kind", selection: $kind) { Text("Supplement").tag("supplement"); Text("Medication").tag("medication") }
                    TextField("Unit (mg, mcg, g, pill)", text: $unit).textInputAutocapitalization(.never)
                }
                Section {
                    TextField("Dose", text: $amount).keyboardType(.decimalPad)
                    DatePicker("From", selection: $from, displayedComponents: .date)
                } header: {
                    Text(dose.map { "Dose (\($0.unit))" } ?? "Dose")
                } footer: {
                    Text(dose?.since.map { "Current since \($0)." } ?? "Stays the same every day until changed.")
                }
                Picker("Taken with", selection: $with) { ForEach(events, id: \.self) { Text($0).tag($0) } }
                if let d = dose {
                    // the same supplement's report view and effects (analysis/out/app_cohesion_2026-12-06.md)
                    Section("Analysis") {
                        if let m = metric {
                            NavigationLink(value: EntityRoute.analysis(m.id)) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(d.name + ": what it moves")
                                    Text("\(m.n) days in the analysis").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        } else {
                            Text("Not in the daily analysis yet.").font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    .task { metric = await store.catalogMetric(key: d.key) }
                }
                if let d = dose, d.dose > 0 {
                    Button("Stop it from this date", role: .destructive) { Task { await save(["key": d.key, "dose": 0, "from": day]) } }
                }
                if let d = dose, d.addedInApp {
                    Button("Remove (added by mistake)", role: .destructive) { Task { await save(["key": d.key, "remove": true]) } }
                }
            }
            .navigationTitle(dose?.name ?? "New dose")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: Route.self) { route in LogRouteView(route: route) }
            .navigationDestination(for: EntityRoute.self) { $0.destination }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save") { Task { await saveTapped() } } }
            }
            .onAppear {
                if let d = dose { amount = DosesView.fmt(d.dose); with = d.with }
            }
        }
    }

    private var day: String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: from)
    }

    private func saveTapped() async {
        let v = Double(amount.replacingOccurrences(of: ",", with: "."))
        if let d = dose {
            var p: [String: Any] = ["key": d.key]
            if let v, v != d.dose { p["dose"] = v; p["from"] = day }
            if with != d.with { p["with"] = with }
            if p.count == 1 { dismiss(); return }
            await save(p)
        } else {
            guard !name.trimmingCharacters(in: .whitespaces).isEmpty, let v else { error = "A name and a dose are needed"; return }
            await save(["new": true, "name": name, "kind": kind, "unit": unit, "dose": v, "with": with, "from": day])
        }
    }

    private func save(_ p: [String: Any]) async {
        do {
            let r = try await API(creds: store.creds).rpc("app_dose_set", json: ["p": p])
            if p["remove"] as? Bool == true { store.offerUndo(r, fallback: "dose") }   // Undo (UndoDelete.swift)
            dismiss()
        } catch {
            self.error = APIError.describe(error)
        }
    }
}
