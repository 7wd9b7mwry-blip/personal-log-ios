import SwiftUI
import UIKit

/// Every connection, problems first (public.app_integrations): the database's syncs (PlayStation, Oura, Withings...),
/// the feeds that push (Pebble, Apple Watch, location) and Home Assistant's integrations. Tap one to fix it: a Home
/// Assistant one opens its page in the Home Assistant app (Reconfigure / Re-authenticate there); PlayStation and
/// Stremio sign in right here (public.app_integration_connect); the rest say what to do. Signals gone quiet (an event
/// that used to log and stopped: the Shower log, a Screen Time shortcut) can be marked stopped on purpose or snoozed
/// (public.app_signal_ack).
struct IntegrationsView: View {
    var embedded = false   // pushed from More: the More stack's bar, not a second one
    @EnvironmentObject var store: Store
    @State private var items: [Item] = []
    @State private var checked: Date?
    @State private var error: String?
    @State private var loading = false
    @State private var coverage: [CoverageSource] = []   // analysis.coverage_summary (CoverageView.swift)
    @State private var silentActiveCount = 0             // non-retired silent HA devices (app_ha_devices, #461)

    struct Item: Identifiable, Hashable {
        let key, kind, name, detail: String
        let ok: Bool
        let last: Date?
        let fixKind, fixNote, fixURL, fixLabel: String?
        var signal: String? = nil
        var id: String { key }
    }

    var body: some View {
        RootStack(embedded: embedded) {
            List {
                if let error { Text(error).font(.footnote).foregroundStyle(.red) }
                Section {
                    NavigationLink { GamesView() } label: { Label("Games: who played", systemImage: "gamecontroller") }
                    // Oura vs Watch vs Eight Sleep night by night: what selling the Oura would lose (WearablesCompareView.swift)
                    NavigationLink { WearablesCompareView() } label: { Label("Wearables side by side", systemImage: "applewatch.and.arrow.forward") }
                    // the Muse S Athena: live signal, sensor contact, sessions (EEGView.swift)
                    NavigationLink(value: EntityRoute.eeg) { Label("EEG headband", systemImage: "brain.head.profile") }
                    // every wearable / sensor vs when it is expected to log, 14 days of gaps (CoverageView.swift)
                    NavigationLink { CoverageView(sources: coverage) } label: {
                        Label(coverageLabel, systemImage: "waveform.path.ecg.rectangle")
                    }
                    // auto-detector recall & false fires from your taps, undos and buttons (#450)
                    NavigationLink { DetectorScorecardView() } label: {
                        Label("Detectors", systemImage: "checkmark.seal")
                    }
                    // unavailable / silent HA devices grouped by device, with Retire / Restore (#461)
                    NavigationLink { SilentDevicesView(onChanged: load) } label: {
                        Label(silentDevicesLabel, systemImage: "wifi.exclamationmark")
                    }
                    NavigationLink { AddPSNView(reload: load) } label: { Label("Add a PlayStation account", systemImage: "plus.circle") }
                    // the PC's AI jobs: Claude subscription / Claude API (monthly cap) / ChatGPT (LLMBudgetView.swift)
                    NavigationLink { LLMBudgetView() } label: { Label("AI budget", systemImage: "creditcard") }
                }
                let bad = items.filter { !$0.ok }
                if !bad.isEmpty {
                    Section("Needs attention") { ForEach(bad) { row($0) } }
                }
                ForEach(["sync", "feed", "coverage", "ha", "signal"], id: \.self) { k in
                    let ok = items.filter { $0.ok && $0.kind == k }
                    if !ok.isEmpty {
                        Section(Self.sectionTitle(k)) {
                            ForEach(ok) { row($0) }
                        }
                    }
                }
                if let checked {
                    Text("Checked \(checked.formatted(date: .omitted, time: .shortened))")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Integrations")
            .navigationDestination(for: Item.self) { IntegrationDetailView(item: $0, reload: load) }
            // report pages (metric / pair rows) pushed inside this tab, e.g. from the headband's brain health markers
            .navigationDestination(for: EntityRoute.self) { $0.destination }   // a metric's own page (MetricView), by value
            .navigationDestination(for: Route.self) { route in LogRouteView(route: route) }
            .refreshable { await load() }
            .task { await load() }
            .overlay { if loading && items.isEmpty { ProgressView() } }
        }
    }

    static func sectionTitle(_ k: String) -> String {
        switch k {
        case "sync": return "Syncs"
        case "feed": return "Devices"
        case "coverage": return "Coverage now"
        case "ha": return "Home Assistant"
        default: return "Signals"
        }
    }

    /// "Coverage: 2 with gaps" over the last 14 days
    private var coverageLabel: String {
        let n = coverage.filter { $0.gapMin > 0 }.count
        return n == 0 ? "Coverage" : "Coverage: \(n) with gaps (14 days)"
    }

    /// "Silent HA devices: 2" when non-retired silent devices exist (#461)
    private var silentDevicesLabel: String {
        switch silentActiveCount {
        case 0: return "Silent HA devices"
        case ..<0: return "Silent HA devices (couldn't count)"
        default: return "Silent HA devices: \(silentActiveCount)"
        }
    }

    private func row(_ i: Item) -> some View {
        NavigationLink(value: i) {
            HStack(spacing: 10) {
                Image(systemName: i.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(i.ok ? Color.green : Color.orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text(i.name)
                    Text(i.detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
            }
        }
    }

    func load() async {
        loading = true
        defer { loading = false }
        do {
            let d = try await API(creds: store.creds).rpc("app_integrations")
            guard let j = try JSONSerialization.jsonObject(with: d) as? [String: Any] else { return }
            let iso = ISO8601DateFormatter()
            iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            let iso2 = ISO8601DateFormatter()
            func date(_ v: Any?) -> Date? { (v as? String).flatMap { iso.date(from: $0) ?? iso2.date(from: $0) } }
            items = (j["items"] as? [[String: Any]] ?? []).compactMap { x in
                guard let key = x["key"] as? String else { return nil }
                let fix = x["fix"] as? [String: Any]
                return Item(key: key, kind: x["kind"] as? String ?? "", name: x["name"] as? String ?? key,
                            detail: x["detail"] as? String ?? "", ok: x["ok"] as? Bool ?? false, last: date(x["last"]),
                            fixKind: fix?["kind"] as? String, fixNote: fix?["note"] as? String, fixURL: fix?["url"] as? String,
                            fixLabel: fix?["label"] as? String, signal: fix?["signal"] as? String)
            }
            coverage = ((j["coverage"] as? [String: Any])?["sources"] as? [[String: Any]] ?? []).map(CoverageSource.init)
            checked = date(j["checked"]) ?? Date()
            error = nil
            // #1954: the same decoder as SilentDevicesView; a failed count shows on the row, not a silent 0
            do {
                silentActiveCount = try SilentDevicesView.decode(try await API(creds: store.creds).rpc("app_ha_devices"))
                    .devices?.filter { !$0.retired }.count ?? 0
            } catch {
                silentActiveCount = -1
            }
        } catch {
            self.error = "Couldn't load: \(APIError.describe(error))"
        }
    }
}

struct IntegrationDetailView: View {
    @EnvironmentObject var store: Store
    let item: IntegrationsView.Item
    let reload: () async -> Void
    @State private var busy = false
    @State private var result: String?
    @ObservedObject private var watch = AppleWatch.shared
    @Environment(\.openURL) private var openURL

    var body: some View {
        List {
            Section {
                Label(item.ok ? "Connected" : "Needs attention",
                      systemImage: item.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(item.ok ? Color.green : Color.orange)
                Text(item.detail)
                if let l = item.last {
                    LabeledContent("Last", value: l.formatted(date: .abbreviated, time: .shortened))
                }
            }
            if let note = item.fixNote {
                Section("To fix") {
                    Text(note)
                    if let u = item.fixURL, let url = URL(string: u) {
                        Button(item.fixKind == "ha" || item.fixKind == "signal" ? "Open in Home Assistant" : "Open sign-in page") { openURL(url) }
                    }
                    if item.fixKind == "applewatch" {   // the habit watch: startWatchApp from here
                        Button("Start on the watch") { watch.startOnWatch() }
                        if let m = watch.message { Text(m).font(.footnote).foregroundStyle(.secondary) }
                    }
                    if item.fixKind == "psn" || item.fixKind == "stremio" {
                        Button(busy ? "Connecting…" : "Paste & connect") { Task { await connect() } }.disabled(busy)
                    }
                    if item.fixKind == "signal", let s = item.signal {
                        Button("Stopped on purpose") { Task { await ack(s, "retired") } }.disabled(busy)
                        Button("Snooze a week") { Task { await ack(s, "snoozed") } }.disabled(busy)
                    }
                }
            }
            if let result { Section { Text(result) } }
        }
        .navigationTitle(item.name)
    }

    private func ack(_ signal: String, _ status: String) async {
        busy = true
        defer { busy = false }
        do {
            _ = try await API(creds: store.creds).rpc("app_signal_ack", json: ["p_name": signal, "p_status": status, "p_days": 7])
            result = status == "retired" ? "Marked stopped: it's off the list until it logs again." : "Snoozed for a week."
            await reload()
        } catch {
            result = "Couldn't save: \(APIError.describe(error))"
        }
    }

    private func connect() async {
        busy = true
        defer { busy = false }
        let raw = UIPasteboard.general.string ?? ""
        do {
            var payload: [String: Any]
            if item.fixKind == "psn" {
                guard let npsso = raw.firstMatch(of: #/"?npsso"?\s*:\s*"([A-Za-z0-9]+)"/#).map({ String($0.1) })
                        ?? raw.wholeMatch(of: #/\s*([A-Za-z0-9]{40,})\s*/#).map({ String($0.1) }) else {
                    result = "No npsso on the clipboard: open the sign-in page while signed in to playstation.com and copy what it shows."
                    return
                }
                payload = ["code": try await PSNSignIn.code(npsso: npsso)]
                if let l = item.fixLabel { payload["label"] = l }
            } else {
                let key = raw.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                payload = ["key": key]
            }
            let src = item.fixKind == "psn" ? "psn" : "stremio"
            let d = try await API(creds: store.creds).rpc("app_integration_connect", json: ["p_source": src, "p": payload])
            let j = (try? JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
            let st = j["status"] as? String ?? "?"
            result = st == "success" ? "Connected, and a sync ran." : "Signed in, but the sync said: \(j["error"] as? String ?? st)"
            await reload()
        } catch {
            result = "Couldn't connect: \(APIError.describe(error))"
        }
    }
}

/// Another PlayStation account (e.g. a shared one): a short label, then the same sign-in as the first; it syncs as
/// psn_<label>, and its games join the Who played list.
struct AddPSNView: View {
    @EnvironmentObject var store: Store
    let reload: () async -> Void
    @State private var label = ""
    @State private var busy = false
    @State private var result: String?
    @Environment(\.openURL) private var openURL

    private var valid: Bool { label.wholeMatch(of: #/[a-z][a-z0-9]{0,19}/#) != nil }

    var body: some View {
        Form {
            Section {
                TextField("Label, e.g. shared", text: $label)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
            } footer: { Text("Lowercase letters and digits.") }
            Section("Sign in") {
                Text("Sign in to playstation.com as that account (a private tab if another one is signed in), open the sign-in page, copy what it shows, then Paste & connect.")
                Button("Open sign-in page") { openURL(URL(string: "https://ca.account.sony.com/api/v1/ssocookie")!) }
                Button(busy ? "Connecting…" : "Paste & connect") { Task { await connect() } }.disabled(busy || !valid)
            }
            if let result { Section { Text(result) } }
        }
        .navigationTitle("Add PlayStation")
    }

    private func connect() async {
        busy = true
        defer { busy = false }
        let raw = UIPasteboard.general.string ?? ""
        guard let npsso = raw.firstMatch(of: #/"?npsso"?\s*:\s*"([A-Za-z0-9]+)"/#).map({ String($0.1) })
                ?? raw.wholeMatch(of: #/\s*([A-Za-z0-9]{40,})\s*/#).map({ String($0.1) }) else {
            result = "No npsso on the clipboard."
            return
        }
        do {
            let code = try await PSNSignIn.code(npsso: npsso)
            let d = try await API(creds: store.creds).rpc("app_integration_connect",
                                                          json: ["p_source": "psn", "p": ["code": code, "label": label]])
            let j = (try? JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
            result = (j["status"] as? String) == "success" ? "Connected as PlayStation (\(label)), and a sync ran."
                : "Signed in, but the sync said: \(j["error"] as? String ?? "?")"
            await reload()
        } catch {
            result = "Couldn't connect: \(APIError.describe(error))"
        }
    }
}

/// Sony's authorize step: the npsso cookie for an authorization code (the PlayStation app's public client id; the
/// code goes to the database, which does the token step).
enum PSNSignIn {
    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ s: URLSession, task: URLSessionTask, willPerformHTTPRedirection r: HTTPURLResponse,
                        newRequest: URLRequest) async -> URLRequest? { nil }
    }

    struct Failed: LocalizedError { var errorDescription: String? }

    static func code(npsso: String) async throws -> String {
        var c = URLComponents(string: "https://ca.account.sony.com/api/authz/v3/oauth/authorize")!
        c.queryItems = [.init(name: "access_type", value: "offline"),
                        .init(name: "client_id", value: "09515159-7237-4370-9b40-3806e67c0891"),
                        .init(name: "redirect_uri", value: "com.scee.psxandroid.scecompcall://redirect"),
                        .init(name: "response_type", value: "code"),
                        .init(name: "scope", value: "psn:mobile.v2.core psn:clientapp")]
        var req = URLRequest(url: c.url!)
        req.setValue("npsso=\(npsso)", forHTTPHeaderField: "Cookie")
        req.httpShouldHandleCookies = false
        let session = URLSession(configuration: .ephemeral, delegate: NoRedirect(), delegateQueue: nil)
        let (_, resp) = try await session.data(for: req)
        guard let loc = (resp as? HTTPURLResponse)?.value(forHTTPHeaderField: "Location"),
              let code = URLComponents(string: loc)?.queryItems?.first(where: { $0.name == "code" })?.value else {
            throw Failed(errorDescription: "PlayStation didn't accept the npsso (expired? sign in to playstation.com again and copy a fresh one)")
        }
        return code
    }
}

/// Auto-detector scorecard (#450, public.app_detector_scorecard): misses and false fires per detector measured from
/// manual taps, undos and bathroom buttons. Flagged detectors (< 70 % recall with >= 4 events, or >= 2 false fires)
/// sort to the top; tap any row with misses / false fires to inspect its recent examples.
struct DetectorScorecardView: View {
    @EnvironmentObject var store: Store
    @State private var days = 30
    @State private var detectors: [Row] = []
    @State private var loading = false
    @State private var error: String?

    struct Example: Decodable, Hashable {
        let at: String?
        let kind: String?
        let detail: String?
    }

    struct Row: Decodable, Identifiable, Hashable {
        let detector: String
        let label: String
        let kind: String?
        let window_days: Int?
        let auto_hits: Int
        let misses: Int
        let false_fires: Int
        let recall: Double?
        let precision: Double?
        let flag: Bool?
        let examples: [Example]?
        var id: String { detector }
        var isFlagged: Bool { flag == true }
    }

    private struct Payload: Decodable {
        let days: Int?
        @LossyOptionalArray var detectors: [Row]? = nil   // #1760: a row with a null count is skipped, not the screen
    }

    private var flaggedRows: [Row] { detectors.filter(\.isFlagged) }
    private var healthyRows: [Row] {
        detectors.filter { !$0.isFlagged }.sorted { a, b in
            if a.misses + a.false_fires != b.misses + b.false_fires {
                return a.misses + a.false_fires > b.misses + b.false_fires
            }
            return a.label < b.label
        }
    }

    var body: some View {
        List {
            Section {
                Picker("Window", selection: $days) {
                    Text("14 d").tag(14)
                    Text("30 d").tag(30)
                    Text("90 d").tag(90)
                }
                .pickerStyle(.segmented)
                if !detectors.isEmpty {
                    let ok = flaggedRows.isEmpty
                    Label(ok
                          ? "\(detectors.count) detectors checked (\(days) d): all ≥ 70% recall and < 2 false fires"
                          : "\(flaggedRows.count) of \(detectors.count) flagged in \(days) d",
                          systemImage: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .font(.callout)
                        .foregroundStyle(ok ? .green : .orange)
                }
            }
            if let error {
                Text(error).font(.footnote).foregroundStyle(.red)
            }
            if !flaggedRows.isEmpty {
                Section("Needs attention") {
                    ForEach(flaggedRows) { detectorRow($0) }
                }
            }
            if !healthyRows.isEmpty {
                Section(flaggedRows.isEmpty ? "Detectors" : "Passing") {
                    ForEach(healthyRows) { detectorRow($0) }
                }
            } else if !loading && detectors.isEmpty && error == nil {
                Text("No detector activity in the last \(days) days.").foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Detectors")
        .navigationBarTitleDisplayMode(.inline)
        .trackScreen("Detectors")
        .refreshable { await load() }
        .task(id: days) { await load() }
        .overlay { if loading && detectors.isEmpty { ProgressView() } }
    }

    @ViewBuilder private func detectorRow(_ r: Row) -> some View {
        let exs = r.examples ?? []
        if exs.isEmpty {
            detectorLabel(r)
        } else {
            DisclosureGroup {
                ForEach(Array(exs.enumerated()), id: \.offset) { _, ex in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Pill(text: ex.kind == "false_fire" ? "false fire" : "miss",
                             kind: ex.kind == "false_fire" ? .warn : .info)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(ex.detail ?? (ex.kind ?? "")).font(.caption)
                            if let ts = Self.formatTime(ex.at) {
                                Text(ts).font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            } label: {
                detectorLabel(r)
            }
        }
    }

    private func detectorLabel(_ r: Row) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: r.isFlagged ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(r.isFlagged ? .orange : .green)
                Text(r.label).font(.callout.weight(.medium))
                Spacer(minLength: 4)
                if let k = r.kind, !k.isEmpty {
                    Text(k).font(.caption2).foregroundStyle(.secondary)
                }
            }
            HStack(spacing: 10) {
                // #2994: no manual tap in the window = nothing to check recall against
                Text("Recall " + (r.recall == nil ? "unchecked (no taps)" : Self.pct(r.recall)))
                    .foregroundStyle((r.recall ?? 1) < 0.70 && (r.auto_hits + r.misses) >= 4 ? .orange : .primary)
                Text("Precision " + Self.pct(r.precision))
                    .foregroundStyle((r.precision ?? 1) < 0.80 && r.false_fires > 0 ? .orange : .primary)
            }
            .font(.caption.monospacedDigit())
            Text("\(r.auto_hits) auto · \(r.misses) missed · \(r.false_fires) false")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }

    private static func pct(_ v: Double?) -> String {
        guard let v else { return "–" }
        return "\(Int((v * 100).rounded()))%"
    }

    private static let isoFrac: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let isoPlain = ISO8601DateFormatter()

    private static func formatTime(_ raw: String?) -> String? {
        guard let raw, let dt = isoFrac.date(from: raw) ?? isoPlain.date(from: raw) else { return raw }
        return dt.formatted(date: .abbreviated, time: .shortened)
    }

    private func load() async {
        loading = true
        defer { loading = false }
        do {
            let d = try await API(creds: store.creds).rpc("app_detector_scorecard", json: ["p_days": days])
            let p = try JSONDecoder().decode(Payload.self, from: d)
            detectors = p.detectors ?? []
            error = nil
        } catch {
            self.error = APIError.describe(error)
        }
    }
}

/// Home Assistant devices silent > 24 h, grouped by device with Retire / Restore (#461).
/// Calls public.app_ha_devices() and public.app_ha_device_retire(p_device, p_retire).
struct SilentDevicesView: View {
    @EnvironmentObject var store: Store
    let onChanged: () async -> Void
    @State private var devices: [Device] = []
    @State private var ignore: [String] = []
    @State private var checkedAt: String?
    @State private var busyDevice: String?
    @State private var loading = false
    @State private var error: String?

    struct Device: Decodable, Identifiable {
        let device: String
        let entities: Int
        let entity_ids: [String]?
        let since: String?
        let retired: Bool
        var id: String { device }
    }

    struct Payload: Decodable {
        let devices: [Device]?
        let ignore: [String]?
        let checked_at: String?
    }

    var body: some View {
        let active = devices.filter { !$0.retired }
        let retired = devices.filter { $0.retired }
        List {
            if let error {
                Text(error).font(.footnote).foregroundStyle(.red)
            }
            if !active.isEmpty {
                Section {
                    ForEach(active) { d in row(d) }
                } header: {
                    Text("Silent > 24 h (\(active.count))")
                } footer: {
                    Text("Retiring adds the device to the HA health ignore list so it stops alerting; nothing in Home Assistant is changed.")
                }
            } else if !loading {
                Section {
                    Label("No active silent Home Assistant devices.", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                        .font(.subheadline)
                }
            }
            if !retired.isEmpty {
                Section("Retired (\(retired.count))") {
                    ForEach(retired) { d in row(d) }
                }
            }
            if !ignore.isEmpty {
                Section("Ignore patterns") {
                    Text(ignore.joined(separator: ", "))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if let checkedAt, let label = Self.formatTime(checkedAt) {
                Section {
                    Text("Checked \(label)")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("Silent HA devices")
        .navigationBarTitleDisplayMode(.inline)
        .trackScreen("Silent HA devices")
        .refreshable { await load() }
        .task { await load() }
        .overlay { if loading && devices.isEmpty { ProgressView() } }
    }

    private func row(_ d: Device) -> some View {
        let ids = d.entity_ids ?? []
        let isBusy = busyDevice == d.device
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: d.retired ? "eye.slash" : "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(d.retired ? Color.secondary : Color.orange)
                    .padding(.top, 3)
                VStack(alignment: .leading, spacing: 2) {
                    Text(d.device).font(.callout.weight(.semibold))
                    Text("\(d.entities) entit\(d.entities == 1 ? "y" : "ies")"
                         + (Self.formatDay(d.since).map { " · no value since \($0)" } ?? ""))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Button(d.retired ? "Restore" : "Retire") {
                    Task { await toggle(d) }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .tint(d.retired ? .blue : .orange)
                .disabled(isBusy || busyDevice != nil)
            }
            if !ids.isEmpty {
                DisclosureGroup("Entities (\(ids.count))") {
                    ForEach(ids, id: \.self) { eid in
                        Text(eid).font(.caption2.monospaced()).foregroundStyle(.secondary)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }

    private static let isoFrac: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let isoPlain = ISO8601DateFormatter()

    private static func formatDay(_ raw: String?) -> String? {
        guard let raw, let dt = isoFrac.date(from: raw) ?? isoPlain.date(from: raw) else { return nil }
        return dt.formatted(date: .abbreviated, time: .omitted)
    }

    private static func formatTime(_ raw: String?) -> String? {
        guard let raw, let dt = isoFrac.date(from: raw) ?? isoPlain.date(from: raw) else { return raw }
        return dt.formatted(date: .abbreviated, time: .shortened)
    }

    static func decode(_ d: Data) throws -> Payload { try JSONDecoder().decode(Payload.self, from: d) }

    private func apply(_ d: Data) throws {
        let p = try Self.decode(d)
        devices = p.devices ?? []
        ignore = p.ignore ?? []
        checkedAt = p.checked_at
    }

    private func load() async {
        loading = true
        defer { loading = false }
        do {
            let d = try await API(creds: store.creds).rpc("app_ha_devices")
            try apply(d)
            error = nil
        } catch {
            self.error = APIError.describe(error)
        }
    }

    private func toggle(_ dev: Device) async {
        busyDevice = dev.device
        defer { busyDevice = nil }
        do {
            let d = try await API(creds: store.creds).rpc("app_ha_device_retire",
                                                          json: ["p_device": dev.device, "p_retire": !dev.retired])
            try apply(d)
            error = nil
            await onChanged()
        } catch {
            self.error = APIError.describe(error)
        }
    }
}
