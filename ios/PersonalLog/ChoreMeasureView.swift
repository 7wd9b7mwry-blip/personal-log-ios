import SwiftUI

/// One number a task records (routine.chore.measures): its field, range and help, or a value derived from the others
/// (waist-to-height, heart-rate recovery); with its last value and daily series (any source).
struct ChoreMeasure: Identifiable {
    let key: String
    let label: String
    let unit: String
    let altUnit: String?          // shown instead of unit when the sheet's unit switch is on (in for cm)
    let altFactor: Double         // value in unit = value in altUnit * altFactor
    let min: Double?
    let max: Double?
    let decimals: Int
    let help: String
    let prefill: String?          // hr_peak | hr_1min: filled from the Watch's heart rate
    let derive: String?           // per_height | diff
    let of: [String]
    let lastValue: Double?
    let lastAt: Date?
    let series: [DayValue]
    var id: String { key }
    var isDerived: Bool { derive != nil }

    init?(_ j: [String: Any]) {
        guard let k = j["key"] as? String else { return nil }
        key = k
        label = j["label"] as? String ?? k
        unit = j["unit"] as? String ?? ""
        altUnit = j["alt_unit"] as? String
        altFactor = (j["alt_factor"] as? NSNumber)?.doubleValue ?? 1
        min = (j["min"] as? NSNumber)?.doubleValue
        max = (j["max"] as? NSNumber)?.doubleValue
        decimals = (j["decimals"] as? NSNumber)?.intValue ?? 1
        help = j["help"] as? String ?? ""
        prefill = j["prefill"] as? String
        derive = j["derive"] as? String
        if let a = j["of"] as? [String] { of = a } else if let s = j["of"] as? String { of = [s] } else { of = [] }
        let last = j["last"] as? [String: Any]
        lastValue = (last?["value"] as? NSNumber)?.doubleValue
        lastAt = (last?["at"] as? String).flatMap(ChoreTime.instant)
        series = ((j["series"] as? [[Any]]) ?? []).compactMap { r in
            guard r.count == 2, let d = (r[0] as? String).flatMap(ChoreTime.day), let v = (r[1] as? NSNumber)?.doubleValue
            else { return nil }
            return DayValue(day: d, value: v)
        }
    }
}

/// A saved entry (routine.measure_entry): its time, the numbers typed (in each measure's unit), notes.
struct MeasureEntry: Identifiable, Hashable {
    let id: Int
    let at: Date
    let vals: [String: Double]
    let notes: String

    init?(_ j: [String: Any]) {
        guard let i = (j["id"] as? NSNumber)?.intValue, let a = (j["at"] as? String).flatMap(ChoreTime.instant) else { return nil }
        id = i
        at = a
        vals = ((j["vals"] as? [String: Any]) ?? [:]).compactMapValues { ($0 as? NSNumber)?.doubleValue }
        notes = j["notes"] as? String ?? ""
    }
}

/// The entry sheet of a task with measurements (Tasks: tap the task, or its row in a group card; or its editor >
/// Numbers): a field per number with its last value and trend, values derived live (waist-to-height, recovery), the
/// Watch's heart rate filled in for the step test, the time (any past day). Saving records the numbers and marks the
/// task done; past entries below, tap to edit, swipe to delete.
struct ChoreMeasureView: View {
    let choreId: Int
    let name: String
    @Environment(\.dismiss) private var dismiss
    @State private var measures: [ChoreMeasure] = []
    @State private var entries: [MeasureEntry] = []
    @State private var heightM: Double?
    @State private var text: [String: String] = [:]   // key -> typed value, in the unit shown
    @State private var at = Date()
    @State private var notes = ""
    @State private var editing: MeasureEntry?
    @State private var useAlt = UserDefaults.standard.bool(forKey: "measureAltUnits")
    @State private var loaded = false
    @State private var saving = false
    @State private var error: String?
    @State private var hrNote: String?
    @State private var deleting: MeasureEntry?

    private var api: API { API(creds: Store.shared.creds) }
    private var inputs: [ChoreMeasure] { measures.filter { !$0.isDerived } }
    private var derived: [ChoreMeasure] { measures.filter(\.isDerived) }
    private var altPair: (String, String)? {
        measures.first { $0.altUnit != nil }.map { ($0.unit, $0.altUnit!) }
    }

    var body: some View {
        NavigationStack {
            Form {
                if let error {
                    Text(error).font(.footnote).foregroundStyle(.red)
                }
                if !loaded {
                    ProgressView()
                }
                if let pair = altPair {
                    Picker("Units", selection: $useAlt) {
                        Text(pair.0).tag(false)
                        Text(pair.1).tag(true)
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: useAlt) { _, alt in switchUnits(alt) }
                }
                ForEach(inputs) { m in
                    Section {
                        fieldRow(m)
                        lastRow(m)
                    } footer: {
                        if !m.help.isEmpty { Text(m.help) }
                    }
                }
                ForEach(derived) { m in
                    Section {
                        LabeledContent(m.label, value: derivedText(m))
                        lastRow(m)
                    } footer: {
                        if !m.help.isEmpty { Text(m.help) }
                    }
                }
                if measures.contains(where: { $0.prefill != nil }) {
                    Section {
                        Button { Task { await fillHeartRate(overwrite: true) } } label: {
                            Label("Fill from the Watch", systemImage: "applewatch")
                        }
                        if let hrNote { Text(hrNote).font(.caption).foregroundStyle(.secondary) }
                    } footer: {
                        Text("The heart rate synced from the Watch around the time below. Sync can lag a minute or two; tap again if it's empty.")
                    }
                }
                Section {
                    DatePicker("Time", selection: $at, in: ...Date())
                    TextField("Notes", text: $notes, axis: .vertical)
                }
                if editing == nil {
                    Section {
                        Button("Mark done without numbers") {
                            Task { await Chores.shared.act(choreId, "done"); dismiss() }
                        }
                    }
                } else {
                    Section {
                        Button("New entry instead") { reset() }
                        Button("Delete this entry", role: .destructive) { deleting = editing }
                    }
                }
                if !entries.isEmpty {
                    Section {
                        ForEach(entries) { e in
                            Button { load(e) } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(e.at.formatted(.dateTime.weekday(.abbreviated).month().day().hour().minute()))
                                        .foregroundStyle(editing?.id == e.id ? Color.accentColor : Color.primary)
                                    Text(summary(e)).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            .swipeActions {
                                Button("Delete", role: .destructive) { deleting = e }
                            }
                        }
                    } header: { Text("Past entries") } footer: {
                        Text("Tap one to change it; swipe to delete it (its numbers and the done it made).")
                    }
                }
            }
            .navigationTitle(editing == nil ? name : "Edit entry")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { Task { await save() } }.disabled(saving || values().isEmpty)
                }
            }
            .confirmationDialog("Delete this entry?", isPresented: deletingShown, titleVisibility: .visible,
                                presenting: deleting) { d in
                Button("Delete", role: .destructive) { Task { await remove(d) } }
            } message: { _ in
                Text("Its numbers leave the trends, and the task is no longer done at that time.")
            }
            .task {
                await reload()
                await fillHeartRate(overwrite: false)
            }
        }
    }

    // MARK: rows

    private func fieldRow(_ m: ChoreMeasure) -> some View {
        HStack {
            Text(m.label)
            Spacer()
            TextField(rangeHint(m), text: Binding(get: { text[m.key] ?? "" }, set: { text[m.key] = $0 }))
                .keyboardType(.decimalPad)
                .multilineTextAlignment(.trailing)
                .frame(maxWidth: 90)
            Text(shownUnit(m)).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func lastRow(_ m: ChoreMeasure) -> some View {
        if let v = m.lastValue {
            HStack {
                Text(lastText(m, v)).font(.caption).foregroundStyle(.secondary)
                Spacer()
                if m.series.count >= 2 {
                    Sparkline(days: m.series).frame(width: 90, height: 24)
                }
            }
        }
    }

    // MARK: values

    private var deletingShown: Binding<Bool> {
        Binding(get: { deleting != nil }, set: { shown in if !shown { deleting = nil } })
    }

    private func derivedText(_ m: ChoreMeasure) -> String {
        guard let v = derivedValue(m) else { return "–" }
        return format(v, m) + suffix(m.unit)
    }

    /// "Last 84.3 cm · Nov 28"
    private func lastText(_ m: ChoreMeasure, _ v: Double) -> String {
        var s = "Last " + format(shown(v, m), m) + suffix(shownUnit(m))
        if let d = m.lastAt { s += " · " + d.formatted(.dateTime.month().day()) }
        return s
    }

    /// "Waist 84.3 cm"
    private func valueText(_ m: ChoreMeasure, _ v: Double) -> String {
        m.label + " " + format(shown(v, m), m) + suffix(shownUnit(m))
    }

    private func shownUnit(_ m: ChoreMeasure) -> String { useAlt && m.altUnit != nil ? m.altUnit! : m.unit }
    private func shown(_ v: Double, _ m: ChoreMeasure) -> Double { useAlt && m.altUnit != nil ? v / m.altFactor : v }
    private func suffix(_ u: String) -> String { u.isEmpty || u == "ratio" ? "" : " " + u }

    private func format(_ v: Double, _ m: ChoreMeasure) -> String {
        String(format: "%.\(Swift.max(0, m.decimals))f", v)
    }

    private func rangeHint(_ m: ChoreMeasure) -> String {
        guard let lo = m.min, let hi = m.max else { return "" }
        return Fmt.num(shown(lo, m)) + "–" + Fmt.num(shown(hi, m))
    }

    /// A typed number in the measure's own unit.
    private func base(_ key: String) -> Double? {
        guard let m = measures.first(where: { $0.key == key }),
              let v = Double((text[key] ?? "").replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces))
        else { return nil }
        return useAlt && m.altUnit != nil ? v * m.altFactor : v
    }

    private func derivedValue(_ m: ChoreMeasure) -> Double? {
        switch m.derive {
        case "per_height":
            guard let k = m.of.first, let v = base(k), let h = heightM, h > 0 else { return nil }
            return v / (h * 100)
        case "diff":
            guard m.of.count == 2, let a = base(m.of[0]), let b = base(m.of[1]) else { return nil }
            return a - b
        default: return nil
        }
    }

    private func values() -> [String: Double] {
        var out: [String: Double] = [:]
        for m in inputs { if let v = base(m.key) { out[m.key] = v } }
        return out
    }

    private func setText(_ m: ChoreMeasure, _ v: Double) {
        text[m.key] = Fmt.num(shown(v, m))
    }

    private func switchUnits(_ alt: Bool) {
        UserDefaults.standard.set(alt, forKey: "measureAltUnits")
        for m in inputs where m.altUnit != nil {
            guard let v = Double((text[m.key] ?? "").replacingOccurrences(of: ",", with: ".")) else { continue }
            text[m.key] = Fmt.num(alt ? v / m.altFactor : v * m.altFactor)
        }
    }

    private func summary(_ e: MeasureEntry) -> String {
        var parts: [String] = []
        for m in inputs { if let v = e.vals[m.key] { parts.append(valueText(m, v)) } }
        if !e.notes.isEmpty { parts.append(e.notes) }
        return parts.joined(separator: " · ")
    }

    private func load(_ e: MeasureEntry) {
        editing = e
        at = e.at
        notes = e.notes
        text = [:]
        for m in inputs { if let v = e.vals[m.key] { setText(m, v) } }
        hrNote = nil
    }

    private func reset() {
        editing = nil
        at = Date()
        notes = ""
        text = [:]
        hrNote = nil
    }

    // MARK: server

    private func apply(_ data: Data) {
        guard let r = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }
        let s = (r["state"] as? [String: Any]) ?? r
        measures = ((s["measures"] as? [[String: Any]]) ?? []).compactMap(ChoreMeasure.init)
        entries = ((s["entries"] as? [[String: Any]]) ?? []).compactMap(MeasureEntry.init)
        heightM = (s["height_m"] as? NSNumber)?.doubleValue
        loaded = true
    }

    private func reload() async {
        do {
            apply(try await api.rpc("app_chore_measures", json: ["p_chore_id": choreId]))
            error = nil
        } catch {
            self.error = APIError.describe(error)
            loaded = true
        }
    }

    /// The step test's heart rate from the Watch: the peak in the 15 min before the time, and a minute after it.
    private func fillHeartRate(overwrite: Bool) async {
        let targets = inputs.filter { $0.prefill != nil }
        guard !targets.isEmpty, editing == nil || overwrite else { return }
        if overwrite { await HealthSync.shared.sync(Store.shared.creds, force: true) }
        guard let data = try? await api.rpc("app_chore_measure_hr", json: ["p_at": Fmt.iso(at)]),
              let r = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            if overwrite { hrNote = "Couldn't read the heart rate." }
            return
        }
        let peak = (r["peak"] as? NSNumber)?.doubleValue
        let one = (r["one_min"] as? NSNumber)?.doubleValue
        let peakAt = (r["peak_at"] as? String).flatMap(ChoreTime.instant)
        guard let peak else {
            hrNote = "No Watch heart rate in the 15 min before \(at.formatted(date: .omitted, time: .shortened)) yet."
            return
        }
        for m in targets {
            let v: Double? = m.prefill == "hr_peak" ? peak : (m.prefill == "hr_1min" ? one : nil)
            if let v, overwrite || (text[m.key] ?? "").isEmpty { setText(m, v) }
        }
        var note = "Peak \(Int(peak)) bpm"
        if let t = peakAt { note += " at " + t.formatted(date: .omitted, time: .shortened) }
        if let one { note += ", \(Int(one)) a minute later" } else { note += ", no reading a minute later (enter it)" }
        hrNote = note
    }

    private func save() async {
        saving = true
        defer { saving = false }
        var p: [String: Any] = ["at": Fmt.iso(at), "values": values(), "notes": notes]
        if let e = editing { p["id"] = e.id } else { p["chore_id"] = choreId }
        do {
            apply(try await api.rpc("app_chore_measure_save", json: ["p": p]))
            error = nil
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            await Chores.shared.refresh()
            if editing == nil { dismiss() } else { reset() }
        } catch {
            self.error = APIError.describe(error)
        }
    }

    private func remove(_ e: MeasureEntry) async {
        do {
            apply(try await api.rpc("app_chore_measure_save", json: ["p": ["id": e.id, "delete": true]]))
            if editing?.id == e.id { reset() }
            error = nil
            await Chores.shared.refresh()
        } catch {
            self.error = APIError.describe(error)
        }
        deleting = nil
    }
}
