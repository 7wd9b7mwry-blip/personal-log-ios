import PhotosUI
import SwiftUI

/// Urine test strips (Log > Urine strip): a weekly photo of a dipped strip, read on the PC (scripts/urine_worker.py:
/// locally against the bottle chart's colours, or by the AI until the local reading has proved itself), one metric per
/// pad. The bottle's colour chart is photographed once (the calibration). Each reading shows every pad with its chart
/// value, the normal range and how it was read; tap a pad to correct it, + to enter a reading by hand for any day.
/// Guest test (a toggle under New reading): someone else's strip, read the same way but sent as "Urine Strip Guest":
/// it never becomes a metric, an outcome, a report line or the weekly chore, and shows under Guest results only.
struct UrineState: Decodable {
    var strip: String?
    var retake_pitch_px: Double? = nil     // a reading whose pads are narrower than this in the photo asks for a retake
    @LossyArray var pads: [UrinePadSpec]
    var claude_fallback: Bool
    var auto_trusted: Bool
    @LossyOptional var calibration: UrineCalibration? = nil
    @LossyArray var readings: [UrineReading]   // a malformed reading is left out, not the screen
    @LossyOptionalArray var guest_readings: [UrineReading]? = nil
    // the clinic's urinalysis per pad (on the pad's scale) and blood tests of the same analyte (UrineTrends.swift)
    @LossyOptional var clinical: [String: [UrineClinicalPoint]]? = nil
    @LossyOptional var related: [String: [UrineRelatedTest]]? = nil

    func reading(_ id: Int) -> UrineReading? {
        readings.first { $0.id == id } ?? guest_readings?.first { $0.id == id }
    }
}

struct UrinePadSpec: Decodable, Hashable {
    let key: String
    let name: String
    let unit: String
    let seconds: Int
    let normal: [Double]
    @LossyArray var blocks: [UrineBlock]

    /// "Negative", "5.0–8.0", "0.2–1 mg/dL"
    var normalText: String {
        guard normal.count == 2 else { return "" }
        if normal[1] == 0 { return blocks.first?.label ?? "Negative" }
        let u = unit.isEmpty ? "" : " " + unit
        if normal[0] == 0 { return "up to " + (blocks.first { $0.value == normal[1] }?.label ?? Fmt.num(normal[1])) + u }
        return Fmt.num(normal[0]) + "–" + Fmt.num(normal[1]) + u
    }

    func isNormal(_ v: Double) -> Bool { normal.count == 2 ? (v >= normal[0] - 1e-9 && v <= normal[1] + 1e-9) : true }
}

struct UrineBlock: Decodable, Hashable {
    let value: Double
    let label: String
}

struct UrineCalibration: Decodable {
    let id: Int
    let status: String
    let method: String?
    let taken_at: String
    let error: String?
    let has_refs: Bool
}

struct UrinePad: Decodable, Hashable {
    var block: Int?
    var value: Double?
    var label: String?
    var method: String?
    var dist: Double?
    var auto_block: Int?
    var confidence: String?
    var check_block: Int?   // the AI check's block (urine_worker), when it ran
    var uncertain: Bool?    // app_urine (urine.pad_uncertain): the AI check read another block or the chart match was close

    /// Out of range and not contested: the orange ones. A contested one reads "<label> (unsure)" in plain text (#1359).
    func off(_ p: UrinePadSpec) -> Bool { value.map { !p.isNormal($0) } ?? false && !(uncertain ?? false) }
    func unsure(_ p: UrinePadSpec) -> Bool { value.map { !p.isNormal($0) } ?? false && (uncertain ?? false) }
}

struct UrineReading: Decodable, Identifiable, Hashable {
    let id: Int
    let taken_at: String
    let status: String
    let method: String?
    @LossyDictionary var pads: [String: UrinePad]
    let error: String?
    let attempts: Int
    let has_photo: Bool
    let notes: String?
    var guest: Bool?
    var pitch_px: Double?       // pixels per pad in the photo (urine_strip quality)

    var date: Date? { DevicesView.date(taken_at) }
    var isGuest: Bool { guest ?? false }

    /// "agrees on 8 of 10 pads": the AI check against the read, over the pads it checked (#1359); nil when it didn't run
    var checkText: String? {
        let checked = pads.values.filter { $0.check_block != nil && $0.block != nil && $0.method != "manual" }
        guard !checked.isEmpty else { return nil }
        let agree = checked.filter { $0.check_block == $0.block }.count
        return "agrees on \(agree) of \(checked.count) pads"
    }

    static func methodText(_ m: String?) -> String {
        switch m {
        case "auto": return "read on the PC"
        case "claude": return "read by the AI"
        case "auto+claude": return "read on the PC, the rest by the AI"   // urine_worker: local read, AI filled some pads
        case "manual": return "entered by hand"
        case "mixed": return "read, then corrected"
        default: return m ?? ""
        }
    }
}

struct UrinePage: Hashable {}

struct UrineView: View {
    @EnvironmentObject var store: Store
    @State private var state: UrineState?
    @State private var error: String?
    @State private var message: String?
    @State private var camera: String?          // "Urine Strip" | "Urine Chart": the camera is open for it
    @State private var libraryStrip: PhotosPickerItem?
    @State private var libraryChart: [PhotosPickerItem] = []   // the chart's sides: several photos at once
    @State private var dippedAt: Date?
    @State private var adding = false
    @State private var guestTest = false        // the next strip is someone else's (not my data)

    private var stripName: String { guestTest ? "Urine Strip Guest" : "Urine Strip" }

    var body: some View {
        List {
            if let error { Text(error).foregroundStyle(.red).font(.footnote) }
            if let message { Text(message).font(.footnote).foregroundStyle(.secondary) }
            HubInsightCard(report: "Medical", starters: ["Which strip pads moved lately, and what went with it?",
                                                         "Does my home urine strip agree with the clinic's urinalysis?"])
                .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
            Section {
                if let d = dippedAt {
                    TimelineView(.periodic(from: d, by: 1)) { ctx in
                        timer(Int(ctx.date.timeIntervalSince(d)))
                    }
                } else {
                    Button { dippedAt = Date() } label: { Label("Dipped: start the timer", systemImage: "timer") }
                }
                Button { camera = stripName } label: {
                    Label(guestTest ? "Take guest strip photo" : "Take strip photo", systemImage: "camera.fill")
                }
                PhotosPicker(selection: $libraryStrip, matching: .images) {
                    Label(guestTest ? "Choose guest strip photo" : "Choose strip photo", systemImage: "photo.on.rectangle")
                }
                Toggle(isOn: $guestTest) {
                    Label("Guest test (someone else's strip)", systemImage: "person.badge.clock")
                }
                .tint(.purple)
            } header: { Text("New reading") } footer: {
                Text(guestTest
                     ? "Guest test: read the same way and shown under Guest results, but never part of your data (no metrics, outcomes, report or chore). Lay the strip flat on the usual background, pads up."
                     : "Lay the strip flat on the usual background, pads up, the whole strip in view, no flash glare on the pads. The PC reads it in a minute or two.")
            }
            calibrationSection
            if let s = state {
                // one chart per pad, the clinic's urinalysis beside the strips (UrineTrends.swift)
                UrineTrendsSection(state: s)
                Section("Readings") {
                    if s.readings.isEmpty { Text("None yet").foregroundStyle(.secondary) }
                    ForEach(s.readings) { r in
                        NavigationLink(value: EntityRoute.urineReading(r.id)) { row(r, s.pads) }
                    }
                }
                guestSection(s)
                RecentlyDeletedSection(area: "urine")   // deleted readings (photo kept), with Restore
                Section {
                    Text(s.auto_trusted ? "The PC's own reading is trusted: it has agreed with the AI and your corrections on the last readings."
                         : s.claude_fallback ? "Until the PC's own reading has agreed with a second read on a few strips, the AI reads each photo (with the chart photo) and the PC's reading is kept beside it."
                         : "The AI fallback is off: the PC reads the strips on its own.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("Urine strip")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { Button { adding = true } label: { Image(systemName: "plus") } }
        .refreshable { await load() }
        .task { await load() }
        .onChange(of: store.deletedChange) { _, _ in Task { await load() } }   // an Undo / Restore
        .loadsRecentlyDeleted("urine")
        .fullScreenCover(item: Binding(get: { camera.map { CameraFor(name: $0) } }, set: { camera = $0?.name })) { c in
            CameraPicker(front: false, flash: .off) { img in
                camera = nil
                if let img { send(img, as: c.name) }
            }
            .ignoresSafeArea()
        }
        .onChange(of: libraryStrip) { _, item in
            guard let item else { return }
            Task { await pickFromLibrary(item, as: stripName); libraryStrip = nil }
        }
        .onChange(of: libraryChart) { _, items in
            guard !items.isEmpty else { return }
            Task {
                for item in items { await pickFromLibrary(item, as: "Urine Chart") }
                libraryChart = []
            }
        }
        .sheet(isPresented: $adding, onDismiss: { Task { await load() } }) {
            if let s = state { UrineManualView(pads: s.pads) }
        }
    }

    /// Guest results: someone else's strips, kept until deleted here (nothing deletes them automatically).
    @ViewBuilder private func guestSection(_ s: UrineState) -> some View {
        if let g = s.guest_readings, !g.isEmpty {
            Section {
                ForEach(g) { r in
                    NavigationLink(value: EntityRoute.urineReading(r.id)) { row(r, s.pads) }
                        .swipeActions { Button("Delete", role: .destructive) { Task { await deleteReading(r.id) } } }   // Undo follows
                }
            } header: { Text("Guest results") } footer: {
                Text("Someone else's strips: not part of your data. Kept until you delete them (swipe left).")
            }
        }
    }

    private func deleteReading(_ id: Int) async {
        do {
            store.offerUndo(try await API(creds: store.creds).rpc("app_urine_save", json: ["p": ["id": id, "delete": true]]),
                            fallback: "urine reading")
            error = nil
        } catch {
            self.error = APIError.describe(error)
        }
        await load()
    }

    private func timer(_ s: Int) -> some View {
        let hint: String
        let color: Color
        if s < 60 {
            hint = "Photo at 1:00 to 2:00 (the pads read from 30 s to 2 min)"
            color = .secondary
        } else if s <= 120 {
            hint = "Take the photo now"
            color = .green
        } else {
            hint = "Past 2 min: the colours keep changing, read it soon"
            color = .orange
        }
        return VStack(alignment: .leading, spacing: 4) {
            Text(String(format: "%d:%02d since dipping", s / 60, s % 60)).font(.title3.monospacedDigit().bold())
            Text(hint).font(.caption).foregroundStyle(color)
        }
    }

    @ViewBuilder private var calibrationSection: some View {
        Section {
            if let c = state?.calibration {
                VStack(alignment: .leading, spacing: 2) {
                    Text(c.status == "done" ? (c.has_refs ? "Chart colours stored" : "Chart photo kept for the AI (colours not found)")
                         : c.status == "queued" ? "Chart photo waiting for the PC" : "The chart photo couldn't be read")
                    Text(calText(c)).font(.caption).foregroundStyle(.secondary)
                }
                Button { camera = "Urine Chart" } label: { Label("Add a chart photo (another side)", systemImage: "camera") }
            } else {
                Button { camera = "Urine Chart" } label: { Label("Take chart photo", systemImage: "camera.fill") }
            }
            PhotosPicker(selection: $libraryChart, maxSelectionCount: 6, matching: .images) {
                Label("Choose chart photos", systemImage: "photo.on.rectangle")
            }
        } header: { Text("Bottle colour chart") } footer: {
            Text("The chart wraps around the bottle: take 3-4 photos turning it a little each time, so every row is fully in at least one, in the same light as the strips. Photos sent within 10 minutes of each other make one chart (each row from the photo where it's flattest); photos sent later start a new chart.")
        }
    }

    private func calText(_ c: UrineCalibration) -> String {
        var parts: [String] = []
        if let d = DevicesView.date(c.taken_at) { parts.append("taken " + Fmt.ago(d)) }
        if let e = c.error, !e.isEmpty { parts.append(e) }
        return parts.joined(separator: " · ")
    }

    private func row(_ r: UrineReading, _ specs: [UrinePadSpec]) -> some View {
        let off = specs.filter { p in r.pads[p.key].map { $0.off(p) || $0.unsure(p) } ?? false }
        let orange = off.contains { p in r.pads[p.key]?.off(p) ?? false }
        return VStack(alignment: .leading, spacing: 3) {
            Text(r.date.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? r.taken_at)
            Group {
                switch r.status {
                case "queued": Text(r.attempts > 0 ? "waiting to retry: \(r.error ?? "")" : "waiting for the PC").foregroundStyle(.secondary)
                case "failed": Text("couldn't be read: \(r.error ?? "")").foregroundStyle(.red)
                default:
                    Text(offText(r, off)).foregroundStyle(orange ? Color.orange : Color.secondary)
                }
            }
            .font(.caption).lineLimit(2)
            if r.status == "done" { Text(UrineReading.methodText(r.method)).font(.caption2).foregroundStyle(.tertiary) }
        }
    }

    private func offText(_ r: UrineReading, _ off: [UrinePadSpec]) -> String {
        if off.isEmpty { return "all in the normal range" }
        let parts: [String] = off.map { p in
            p.name + " " + (r.pads[p.key]?.label ?? "") + ((r.pads[p.key]?.unsure(p) ?? false) ? " (unsure)" : "")
        }
        return parts.joined(separator: ", ")
    }

    private func pickFromLibrary(_ item: PhotosPickerItem, as name: String) async {
        if let data = try? await item.loadTransferable(type: Data.self), let img = UIImage(data: data) {
            send(img, as: name)
        } else {
            error = "That photo couldn't be loaded."
        }
    }

    private func send(_ img: UIImage, as name: String) {
        guard let data = img.resized(width: 1600).jpegData(compressionQuality: 0.88) else {
            error = "That photo couldn't be saved."
            return
        }
        store.enqueuePhoto(["id": "app-photo-" + UUID().uuidString, "name": name, "kind": "photo",
                            "time": Fmt.iso(Date()), "photo": data.base64EncodedString()])
        if name.hasPrefix("Urine Strip") { dippedAt = nil }
        message = name == "Urine Chart" ? "Chart photo sent: the PC stores its colours in a minute or two."
            : name == "Urine Strip Guest" ? "Guest strip sent: it shows under Guest results in a minute or two (not your data). Pull down to refresh."
            : "Strip photo sent: the PC reads it in a minute or two. Pull down to refresh."
        Task {
            try? await Task.sleep(for: .seconds(4))
            await load()
        }
    }

    private func load() async {
        do {
            let d = try await API(creds: store.creds).rpc("app_urine")
            state = try JSONDecoder().decode(UrineState.self, from: d)
            error = nil
        } catch {
            self.error = APIError.describe(error)
        }
    }
}

private struct CameraFor: Identifiable {
    let name: String
    var id: String { name }
}

/// One reading: every pad with its chart value, the normal range, the chart's range and how it was read. Tap a pad to
/// correct it (the metric changes with it).
struct UrineReadingView: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    let readingID: Int
    @State private var state: UrineState?
    @State private var editing: UrinePadSpec?
    @State private var error: String?

    private var reading: UrineReading? { state?.reading(readingID) }

    var body: some View {
        List {
            if let error { Text(error).foregroundStyle(.red).font(.footnote) }
            if let r = reading, let s = state {
                Section {
                    if r.isGuest {
                        Label("Guest test: not part of your data", systemImage: "person.badge.clock")
                            .font(.subheadline.weight(.semibold)).foregroundStyle(.purple)
                    }
                    LabeledContent("Taken", value: r.date.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? r.taken_at)
                    LabeledContent("Read", value: r.status == "done" ? UrineReading.methodText(r.method) : r.status)
                    if r.status == "done", let c = r.checkText { LabeledContent("AI check", value: c) }
                    if let e = r.error, r.status != "done" { Text(e).font(.caption).foregroundStyle(.red) }
                    if let n = r.notes, !n.isEmpty { Text(n).font(.caption).foregroundStyle(.secondary) }
                    if r.status == "done", let px = r.pitch_px, let limit = s.retake_pitch_px, px < limit {
                        // #1359 part 3: a small strip in the photo is what the AI check disagrees on most
                        Label("The strip was small in the photo (\(Int(px.rounded())) px per pad, under \(Int(limit))): "
                              + "take the next one closer, the strip filling most of the frame.", systemImage: "camera.metering.spot")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if r.status != "done" && r.has_photo {
                        Button("Try again") { Task { await save(["id": r.id, "retry": true]) } }
                    }
                }
                Section {
                    ForEach(s.pads, id: \.key) { p in
                        Button { editing = p } label: { padRow(p, r.pads[p.key]) }
                            .foregroundStyle(.primary)
                    }
                } header: { Text("Pads") } footer: {
                    Text("Tap a pad to correct it. \"(unsure)\": outside normal, but the AI check read another level or the colour match was close.")
                }
                Section {
                    Button(r.isGuest ? "Mine after all: move it to my readings" : "Someone else's: make it a guest test") {
                        Task { await save(["id": r.id, "guest": !r.isGuest]) }
                    }
                    Button("Delete reading", role: .destructive) {   // at once, with Undo (the photo is kept 60 days)
                        Task { await save(["id": readingID, "delete": true]); dismiss() }
                    }
                } footer: {
                    if r.isGuest { Text("Kept until you delete it; nothing deletes guest results automatically.") }
                }
            }
        }
        .navigationTitle("Reading")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await load() }
        .task { await load() }
        .sheet(item: $editing) { p in
            UrineBlockPicker(pad: p, current: reading?.pads[p.key]?.block) { b in
                Task { await save(["id": readingID, "pad": p.key, "block": b]) }
            }
        }
    }

    private func padRow(_ p: UrinePadSpec, _ v: UrinePad?) -> some View {
        let abnormal = v?.off(p) ?? false
        return VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(p.name)
                Spacer()
                Text(valueText(p, v)).bold().foregroundStyle(abnormal ? Color.orange : Color.primary)
            }
            Text(detail(p, v)).font(.caption).foregroundStyle(.secondary).lineLimit(2)
        }
    }

    private func valueText(_ p: UrinePadSpec, _ v: UrinePad?) -> String {
        guard let l = v?.label else { return "–" }
        let unsure = (v?.unsure(p) ?? false) ? " (unsure)" : ""
        if p.unit.isEmpty || l == "Negative" { return l + unsure }
        return l + " " + p.unit + unsure
    }

    /// "normal Negative · chart Negative … Large +++ · AI (high) · PC read Trace"
    private func detail(_ p: UrinePadSpec, _ v: UrinePad?) -> String {
        var parts: [String] = []
        parts.append("normal " + p.normalText)
        let first = p.blocks.first?.label ?? ""
        let last = p.blocks.last?.label ?? ""
        parts.append("chart " + first + " … " + last)
        if let m = v?.method {
            switch m {
            case "auto": parts.append("PC")
            case "claude":
                let conf: String = v?.confidence ?? ""
                parts.append(conf.isEmpty ? "AI" : "AI (" + conf + ")")
            default: parts.append("by hand")
            }
            if m != "auto", let ab = v?.auto_block, ab != v?.block, !p.blocks.isEmpty {
                let i: Int = min(ab, p.blocks.count - 1)
                parts.append("PC read " + p.blocks[i].label)
            }
            if m != "manual", let cb = v?.check_block, cb != v?.block, !p.blocks.isEmpty {
                parts.append("AI check read " + p.blocks[max(0, min(cb, p.blocks.count - 1))].label)
            }
        }
        return parts.joined(separator: " · ")
    }

    private func save(_ p: [String: Any]) async {
        do {
            let r = try await API(creds: store.creds).rpc("app_urine_save", json: ["p": p])
            if p["delete"] as? Bool == true { store.offerUndo(r, fallback: "urine reading"); return }
            error = nil
        } catch {
            self.error = APIError.describe(error)
        }
        await load()
    }

    private func load() async {
        do {
            let d = try await API(creds: store.creds).rpc("app_urine")
            state = try JSONDecoder().decode(UrineState.self, from: d)
        } catch {
            self.error = APIError.describe(error)
        }
    }
}

extension UrinePadSpec: Identifiable { var id: String { key } }

/// The chart's blocks for one pad, to pick the right one.
struct UrineBlockPicker: View {
    @Environment(\.dismiss) private var dismiss
    let pad: UrinePadSpec
    let current: Int?
    let pick: (Int) -> Void

    var body: some View {
        OwnStack {
            List {
                ForEach(Array(pad.blocks.enumerated()), id: \.offset) { i, b in
                    Button {
                        pick(i)
                        dismiss()
                    } label: {
                        HStack {
                            Text(b.label + (pad.unit.isEmpty || b.label == "Negative" ? "" : " " + pad.unit))
                            Spacer()
                            if i == current { Image(systemName: "checkmark") }
                        }
                    }
                    .foregroundStyle(.primary)
                }
            }
            .navigationTitle(pad.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }
}

/// A reading entered by hand (any day): pick each pad's chart block; pads left at "Not read" are left out.
struct UrineManualView: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    let pads: [UrinePadSpec]
    @State private var when = Date()
    @State private var picked: [String: Int] = [:]
    @State private var error: String?

    var body: some View {
        OwnStack {
            Form {
                DatePicker("Taken", selection: $when)
                Section("Pads") {
                    ForEach(pads, id: \.key) { p in
                        Picker(p.name, selection: Binding(get: { picked[p.key] ?? -1 }, set: { picked[p.key] = $0 < 0 ? nil : $0 })) {
                            Text("Not read").tag(-1)
                            ForEach(Array(p.blocks.enumerated()), id: \.offset) { i, b in Text(b.label).tag(i) }
                        }
                        .pickerStyle(.menu)
                    }
                }
                if let error { Text(error).foregroundStyle(.red) }
            }
            .navigationTitle("Enter a reading")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        Task {
                            do {
                                _ = try await API(creds: store.creds).rpc("app_urine_save",
                                    json: ["p": ["taken_at": Fmt.iso(when), "pads": picked]])
                                dismiss()
                            } catch {
                                self.error = APIError.describe(error)
                            }
                        }
                    }
                    .disabled(picked.isEmpty)
                }
            }
        }
    }
}
