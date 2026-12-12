import SwiftUI

/// The Log tab's merged hubs (asked 2026-12-06: "merge similar sections; if it's logging focused, it should be a plus
/// on the section's page"). Each hub is one row on the tab (LogTodaySection) opening one page; its + opens a sheet with
/// the buttons that log into it (the TimeBar's "Earlier…" time applies there too). The button groups still come from the
/// server's `app` setting: hubs pick them by title, and a group no hub claims stays listed on the tab as before.
struct MedsHubPage: Hashable {}
struct BodyHubPage: Hashable {}
struct DayHubPage: Hashable {}

/// Where the Body hub's + sheet sends you (pushed onto Log's stack after the sheet closes).
enum HubLink: String, Identifiable {
    case labs, urine, ecg
    var id: String { rawValue }
}

@MainActor
enum LogHubs {
    static let nightSupplements = "Night Supplements"
    /// the group titles a hub shows; the rest stay as their own rows on the Log tab
    static let claimed: Set<String> = ["Day", "Sessions", "Routine", "Medication", "Supplements", "Symptoms"]

    static func group(_ store: Store, _ title: String) -> ButtonGroup? {
        store.config.groups.first { $0.title.caseInsensitiveCompare(title) == .orderedSame }
    }

    /// Medication, then Supplements with Night Supplements (a Routine button) added: one place for what you take
    static func medsGroups(_ store: Store) -> [ButtonGroup] {
        var out: [ButtonGroup] = []
        if let m = group(store, "Medication") { out.append(m) }
        var supp = group(store, "Supplements") ?? ButtonGroup(title: "Supplements", buttons: [])
        if let n = group(store, "Routine")?.buttons.first(where: { $0.name == nightSupplements }),
           !supp.buttons.contains(where: { $0.name == n.name }) {
            supp.buttons.append(n)
        }
        if !supp.buttons.isEmpty { out.append(supp) }
        return out
    }

    /// Sessions, then Routine without Night Supplements (that one sits with the supplements)
    static func activityGroups(_ store: Store) -> [ButtonGroup] {
        var out: [ButtonGroup] = []
        if let s = group(store, "Sessions") { out.append(s) }
        if var r = group(store, "Routine") {
            r.buttons.removeAll { $0.name == nightSupplements }
            if !r.buttons.isEmpty { out.append(r) }
        }
        return out
    }

    static func others(_ store: Store) -> [ButtonGroup] {
        store.config.groups.filter { !claimed.contains($0.title) }
    }
}

/// A button's amount prompt and a Bowel Movement's stool type, for a page or sheet with its own ButtonGrids (a sheet
/// can't show the Log tab's: one sheet at a time per view).
private struct HubButtonSheets: ViewModifier {
    @Binding var amountFor: ButtonSpec?
    @Binding var stoolPrompt: StoolPrompt?
    @AppStorage("stoolSkipped") private var stoolSkipped = ""

    func body(content: Content) -> some View {
        content
            .sheet(item: $amountFor) { b in AmountSheet(button: b) }
            .sheet(item: $stoolPrompt) { p in
                StoolFormSheet(at: p.at) {
                    let kept = stoolSkipped.split(separator: ",").suffix(20).map(String.init)
                    stoolSkipped = (kept + [StoolPendingRows.key(p.at)]).joined(separator: ",")
                }
            }
    }
}

/// A hub's +: its button groups as tiles, with the time bar (now or an earlier time) on top; optional links into the
/// flows that live on their own screens (lab results, the urine strip, ECG). Stays open for several taps.
struct HubLogSheet: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    let title: String
    let groups: [ButtonGroup]
    var links: [(link: HubLink, title: String, icon: String)] = []
    var open: (HubLink) -> Void = { _ in }
    @State private var amountFor: ButtonSpec?
    @State private var stoolPrompt: StoolPrompt?

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                TimeBar()
                StatusLine()
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        ForEach(groups) { g in
                            Text(g.title).font(.headline)
                            ButtonGrid(buttons: g.buttons, amountFor: $amountFor, stoolFor: $stoolPrompt)
                        }
                        if !links.isEmpty {
                            Text("Add elsewhere").font(.headline)
                            ForEach(links.indices, id: \.self) { i in
                                let l = links[i]
                                Button {
                                    dismiss()
                                    // after the sheet is gone, or the push is lost
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { open(l.link) }
                                } label: {
                                    Label(l.title, systemImage: l.icon).frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(12)
                                        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .padding()
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .modifier(HubButtonSheets(amountFor: $amountFor, stoolPrompt: $stoolPrompt))
    }
}

/// Today's events from the Log buttons (all, or only these names): tap to change, swipe to delete, as in History.
struct TodayEventsSection: View {
    @EnvironmentObject var store: Store
    let title: String
    var names: Set<String>?
    var empty = "Nothing logged yet today."
    @State private var events: [LoggedEvent] = []
    @State private var loaded = false
    @State private var editing: LoggedEvent?
    @State private var error: String?

    var body: some View {
        Section {
            if let error { Text(error).font(.footnote).foregroundStyle(.red) }
            if loaded && events.isEmpty { Text(empty).font(.subheadline).foregroundStyle(.secondary) }
            ForEach(events) { e in
                Button { editing = e } label: {
                    HStack {
                        Text(e.title).foregroundStyle(.primary)
                        Spacer()
                        if let v = e.value, e.kind == "val" {
                            Text("\(Fmt.amount(v)) \(e.unit ?? "")").foregroundStyle(.secondary)
                        }
                        Text(e.at.formatted(date: .omitted, time: .shortened)).foregroundStyle(.secondary)
                    }
                    .font(.subheadline)
                }
                .swipeActions {
                    Button("Delete", role: .destructive) {
                        Task { error = await store.editEvent(e.id, delete: true); await load() }
                    }
                }
            }
            // the sheets and loading hang on this row: it's always there
            NavigationLink(value: EntityRoute.history) {   // by value (view pushes misroute later value links)
                Label("History: any day, add, edit", systemImage: "clock.arrow.circlepath").font(.subheadline)
            }
            .sheet(item: $editing, onDismiss: { Task { await load() } }) { e in EventEditView(event: e) }
            .task(id: store.last.values.max()) { await load() }   // again after a new tap
            .onChange(of: store.deletedChange) { _, _ in Task { await load() } }   // a delete's Undo
        } header: {
            Text(title)
        }
    }

    private func load() async {
        switch await store.eventsResult(LogDay.key(LogDay.today()), all: false) {
        case let .success(d):
            events = d.events.filter { names?.contains($0.name) ?? true }.sorted { $0.at > $1.at }
            error = nil
        case let .failure(e):
            error = APIError.describe(e)
        }
        loaded = true
    }
}

/// Meds & supplements: today's doses (the box's Morning / Night, "Did you take it?"), the levels in your system now
/// (caffeine, medications, sleep pressure: what Log > Levels was), what was logged today, and when each was last taken.
/// + logs a Medication / Supplements button (amounts asked as before).
struct MedsHubView: View {
    @EnvironmentObject var store: Store
    @State private var curves: TodayCurves?
    @State private var curvesError: String?
    @State private var adding = false

    var body: some View {
        let groups = LogHubs.medsGroups(store)
        List {
            SupplementsSection()
            // Rankings / Recommendations / product watches from the hub (phone request #248)
            Section("Research and products") {
                NavigationLink(value: EntityRoute.supplementRecs) {
                    Label("Recommended: new ones and changes", systemImage: "sparkles").font(.subheadline)
                }
                NavigationLink(value: EntityRoute.recs(section: "supplements", title: "Supplements")) {
                    Label("Rankings: what you take, by effect", systemImage: "list.number").font(.subheadline)
                }
                NavigationLink(value: EntityRoute.supplementWatches) {
                    Label("Product watches: best product, switch", systemImage: "scope").font(.subheadline)
                }
            }
            Section {
                if let d = curves {
                    Group {
                        if !d.meds.isEmpty { MedsCurveCard(d: d) }
                        SleepPressureCard(d: d)
                    }
                    .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
                    .listRowBackground(Color.clear)
                } else {
                    Text(curvesError ?? "Loading…").font(.footnote).foregroundStyle(curvesError == nil ? Color.secondary : Color.red)
                }
                NavigationLink(value: EntityRoute.levels) {
                    Label("Levels today, full page (PDF)", systemImage: "waveform.path.ecg").font(.subheadline)
                }
            } header: {
                Text("Levels now")
            }
            TodayEventsSection(title: "Taken today", names: Set(groups.flatMap(\.buttons).map(\.name)),
                               empty: "No medication or supplement buttons logged today.")
            Section("Last taken") {
                ForEach(groups.flatMap(\.buttons)) { b in
                    LabeledContent(b.name) {
                        Text(store.last[b.name].map { Fmt.ago($0, now: Date()) } ?? "never")
                    }
                    .font(.subheadline)
                }
            }
        }
        .navigationTitle("Meds & supplements")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { adding = true } label: { Image(systemName: "plus") }
            }
        }
        .sheet(isPresented: $adding) { HubLogSheet(title: "Log a medication or supplement", groups: groups) }
        .refreshable { await store.refresh(); await store.flush(); await loadCurves() }
        .task { await loadCurves() }
    }

    private func loadCurves() async {
        do {
            let raw = try await API(creds: store.creds).rpc("app_today_curves")
            let j = (try JSONSerialization.jsonObject(with: raw) as? [String: Any]) ?? [:]
            curves = TodayCurves(j)
            curvesError = curves == nil ? "No curves came back." : nil
        } catch {
            curvesError = error.localizedDescription
        }
    }
}

/// Body & tests: heart flags, the urine strip, lab results, ECG, weight / body fat, recent symptoms (tap to edit).
/// + logs a symptom (the Symptoms buttons, with their where / how questions), or jumps to adding a lab result, a urine
/// strip photo or an ECG.
struct BodyHubView: View {
    @EnvironmentObject var store: Store
    let open: (HubLink) -> Void
    @State private var info: [String: Any] = [:]
    @State private var adding = false

    private func when(_ key: String) -> String? {
        (info[key] as? String).flatMap(ChoreTime.instant).map(LogTodaySection.dayText)
    }

    var body: some View {
        List {
            // nothing shows when there's nothing (HeartFlags.swift)
            HeartFlagsSection()
            Section("Tests") {
                NavigationLink(value: UrinePage()) {
                    hubLine("Urine strip", "testtube.2", when("urine_last").map { "Last read " + $0 } ?? "Weekly photo, the PC reads it")
                }
                NavigationLink(value: LabResultsPage()) {
                    let n = (info["labs_flagged"] as? NSNumber)?.intValue ?? 0
                    hubLine("Lab results", "cross.vial",
                            [n > 0 ? "\(n) out of range" : nil, when("lab_last").map { "last " + $0 }].compactMap { $0 }.joined(separator: " · "),
                            warn: n > 0)
                }
                NavigationLink(value: ECGListPage()) {
                    hubLine("ECG", "waveform.path.ecg", when("ecg_last").map { "Last " + $0 } ?? "Body Scan / Apple Watch recordings")
                }
                // the scale's metric pages (weigh-ins with their context): MetricView via the Log stack's Route
                NavigationLink(value: Route.metric(50)) { hubLine("Weight", "scalemass", "Weigh-ins and trend") }
                NavigationLink(value: Route.metric(52)) { hubLine("Body fat", "figure.arms.open", "Body composition") }
            }
            Section {
                SymptomHistory()
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 4, leading: 4, bottom: 4, trailing: 4))
            }
        }
        .navigationTitle("Body & tests")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { adding = true } label: { Image(systemName: "plus") }
            }
        }
        .sheet(isPresented: $adding) {
            HubLogSheet(title: "Log a symptom or test",
                        groups: [LogHubs.group(store, "Symptoms")].compactMap { $0 },
                        links: [(.labs, "Add a lab result", "cross.vial"),
                                (.urine, "Urine strip photo", "camera"),
                                (.ecg, "ECG: recordings and symptoms near them", "waveform.path.ecg")],
                        open: open)
        }
        .refreshable { await store.refresh(); await load() }
        .task { await load() }
    }

    private func load() async {
        guard let d = try? await API(creds: store.creds).rpc("app_log_today"),
              let j = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { return }
        info = j["body"] as? [String: Any] ?? [:]
    }
}

/// Day & activities: the day type (WFH / Office / Weekend, today's choice marked), sessions running, everything the Log
/// buttons logged today (tap to change, swipe to delete) and History. + starts a session or logs a Routine button.
struct DayHubView: View {
    @EnvironmentObject var store: Store
    @State private var amountFor: ButtonSpec?
    @State private var stoolPrompt: StoolPrompt?
    @State private var adding = false

    var body: some View {
        let day = LogHubs.group(store, "Day")
        let today = day?.buttons.compactMap { b in store.last[b.name].map { (b.name, $0) } }
            .filter { Calendar.current.isDateInToday($0.1) }.max { $0.1 < $1.1 }?.0
        let running = LogHubs.activityGroups(store).flatMap(\.buttons).filter { store.running[$0.name] != nil }
        List {
            if let day {
                Section {
                    ButtonGrid(buttons: day.buttons, amountFor: $amountFor, stoolFor: $stoolPrompt)
                        .listRowInsets(EdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8))
                } header: {
                    Text("Day type")
                } footer: {
                    Text(today.map { "Today: " + $0 } ?? "Not set today: tap one.")
                }
            }
            if !running.isEmpty {
                Section("Running") {
                    ButtonGrid(buttons: running, amountFor: $amountFor, stoolFor: $stoolPrompt)
                        .listRowInsets(EdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8))
                }
            }
            TodayEventsSection(title: "Logged today")
        }
        .navigationTitle("Day & activities")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { adding = true } label: { Image(systemName: "plus") }
            }
        }
        .modifier(HubButtonSheets(amountFor: $amountFor, stoolPrompt: $stoolPrompt))
        .sheet(isPresented: $adding) { HubLogSheet(title: "Start or log an activity", groups: LogHubs.activityGroups(store)) }
        .refreshable { await store.refresh(); await store.flush() }
    }
}

/// A hub-page line: title with a muted second line.
func hubLine(_ title: String, _ icon: String, _ detail: String, warn: Bool = false) -> some View {
    Label {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            if !detail.isEmpty {
                Text(detail).font(.caption).foregroundStyle(warn ? Color.orange : Color.secondary).lineLimit(2)
            }
        }
    } icon: {
        Image(systemName: icon)
    }
}
