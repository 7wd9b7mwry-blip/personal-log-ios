import Network
import SwiftUI
import UIKit

/// Coordinates Home polling so periodic ticks, pull-to-refresh, foreground wakes and post-control refreshes never
/// overlap, back off exponentially on connection failures, stop when backgrounded, and wake within <1 s when
/// NWPathMonitor reports restored connectivity (#4890).
@MainActor
private final class HomePollCoordinator: ObservableObject {
    private var stateTask: Task<Bool, Never>?
    private var mapTask: Task<Void, Never>?
    private var mapTaskHasPlan = false
    private var sleepTask: Task<Void, Never>?
    private var postControlTask: Task<Void, Never>?
    private var monitor: NWPathMonitor?
    private let monitorQueue = DispatchQueue(label: "personallog.home.path")
    private var lastSatisfied = true
    private(set) var failures = 0

    static func pollDelay(failures: Int) -> Double {
        guard failures > 0 else { return 5.0 }
        return min(30.0, 5.0 * pow(2.0, Double(min(failures, 3))))
    }

    static func isCancellation(_ error: Error) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled
    }

    static func rpcBounded(_ creds: Credentials, _ name: String, json: [String: Any],
                           timeout: TimeInterval = 10, ignoreTransient: Bool) async throws -> Data {
        try await withThrowingTaskGroup(of: Data.self) { group in
            group.addTask {
                try await API(creds: creds).rpc(name, json: json, timeout: timeout,
                                                screen: "Home", ignoreTransientTimeout: ignoreTransient)
            }
            group.addTask {
                try await Task.sleep(for: .seconds(timeout + 2))
                throw URLError(.timedOut)
            }
            guard let first = try await group.next() else { throw URLError(.timedOut) }
            group.cancelAll()
            return first
        }
    }

    func startMonitoring() {
        guard monitor == nil else { return }
        let m = NWPathMonitor()
        m.pathUpdateHandler = { [weak self] path in
            let satisfied = path.status == .satisfied
            Task { @MainActor [weak self] in
                guard let self else { return }
                let restored = satisfied && (!self.lastSatisfied || self.failures > 0)
                self.lastSatisfied = satisfied
                if restored {
                    self.failures = 0
                    self.sleepTask?.cancel()
                }
            }
        }
        monitor = m
        m.start(queue: monitorQueue)
    }

    func stopAll() {
        monitor?.cancel()
        monitor = nil
        sleepTask?.cancel()
        sleepTask = nil
        postControlTask?.cancel()
        postControlTask = nil
        stateTask?.cancel()
        stateTask = nil
        mapTask?.cancel()
        mapTask = nil
    }

    func resetBackoff() {
        failures = 0
        sleepTask?.cancel()
    }

    func noteOutcome(ok: Bool) {
        failures = ok ? 0 : (failures + 1)
    }

    func waitNextTick() async {
        let delay = Self.pollDelay(failures: failures)
        let t: Task<Void, Never> = Task { _ = try? await Task.sleep(for: .seconds(delay)) }
        sleepTask = t
        await t.value
        if sleepTask == t { sleepTask = nil }
    }

    func runState(_ work: @escaping @MainActor () async -> Bool) async -> Bool {
        if let existing = stateTask { return await existing.value }
        let t = Task { @MainActor in await work() }
        stateTask = t
        let ok = await t.value
        if stateTask == t { stateTask = nil }
        return ok
    }

    func runMap(plan: Bool, _ work: @escaping @MainActor (Bool) async -> Void) async {
        if let existing = mapTask {
            let coveredPlan = mapTaskHasPlan
            await existing.value
            guard plan && !coveredPlan && !Task.isCancelled else { return }
        }
        mapTaskHasPlan = plan
        let t = Task { @MainActor in await work(plan) }
        mapTask = t
        await t.value
        if mapTask == t { mapTask = nil; mapTaskHasPlan = false }
    }

    func schedulePostControl(_ refresh: @escaping @MainActor () async -> Void) {
        postControlTask?.cancel()
        postControlTask = Task { @MainActor in
            for wait in [1.5, 3.0, 5.0, 10.0] {
                try? await Task.sleep(for: .seconds(wait))
                guard !Task.isCancelled else { return }
                await refresh()
            }
        }
    }
}

/// Home: the live people map and the controls used most, so the Home Assistant and Eight Sleep apps aren't needed
/// (public.app_home_state / app_home_control; Home Assistant gets each call through the logger within ~2 s).
/// The map is the logger's copy (home.map_image, every 30 s), so it shows away from home too.
struct HomeView: View {
    @EnvironmentObject var store: Store
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var poller = HomePollCoordinator()
    @State private var entities: [String: [String: Any]] = [:]
    @State private var map: UIImage?
    @State private var mapAt: Date?
    @State private var error: String?
    @State private var sending: Set<String> = []
    @State private var sent: [String: Date] = [:]
    @State private var level: Double = 0
    @State private var head: Double = 0
    @State private var feet: Double = 0
    @State private var brightness: [String: Double] = [:]
    @State private var bigMap = false
    @StateObject private var mapFeed = MapFeed()
    @StateObject private var venture = VentureCalloutModel()   // "A venture is ready for you" + what waits on you (#2774)
    @State private var ventureOpen: Int?
    @State private var allLights: Double = 80
    @State private var allBlinds: Double = 100
    // the nightly profile's levels as last set here (the integration doesn't report them back)
    @AppStorage("bedProfileBedtime") private var bedtimeLevel = 0.0
    @AppStorage("bedProfileEarly") private var earlyLevel = 0.0
    @AppStorage("bedProfileLate") private var lateLevel = 0.0

    // the Eight Sleep side's entities are found by suffix: their ids carry the owner's name, which stays out of the
    // public repo (#2599). #4359: one side for every control, picked the same way each render (a Dictionary has no
    // order): the side whose bed_temperature sorts first, so a partner's side never mixes in
    private func eight(_ suffix: String) -> String {
        let tail = "_eight_sleep_side_"
        let side = entities.keys.filter { $0.hasPrefix("sensor.") && $0.hasSuffix(tail + "bed_temperature") }.min()
        // #4767: a found side keeps its own key even when that entity is missing; only no side at all scans
        if let side { return String(side.dropLast("bed_temperature".count)) + suffix }
        return entities.keys.filter { $0.hasPrefix("sensor.") && $0.hasSuffix(tail + suffix) }.min() ?? "sensor.eight_sleep_side_" + suffix
    }
    private var bed: String { eight("bed_temperature") }

    var body: some View {
        // the map sits above the list, not in it: dragging it moved the page (2026-11-30)
        VStack(spacing: 0) {
            mapPane
            List {
            if let error { Text(error).foregroundStyle(.red).font(.footnote) }
            HubInsightCard(report: "Room conditions", starters: ["Which room runs warmest or stuffiest at night?",
                                                                 "How do bedroom temperature and CO2 go with my sleep?"])
                .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
            VentureCalloutSection(model: venture, opened: $ventureOpen)
            quickSection
            TonightSection()   // a suggested movie / show / game that fits the time before wind-down (#91)
            bedSection
            lightsSection
            blindsSection
            otherSection
            }
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Home")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {   // the wake-ups live on Home (the user, 2026-12-02; pushed by value, #353)
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink(value: EntityRoute.alarms) { Label("Alarms", systemImage: "alarm") }
            }
        }
        .navigationDestination(item: $ventureOpen) { VentureLineView(id: $0) }
        .refreshable {
            poller.resetBackoff()
            async let s: Void = { _ = await load(map: false) }()
            async let m: Void = loadMap(plan: true)
            async let v: Void = venture.load(store.creds)
            _ = await (s, m, v)
        }
        .task(id: scenePhase == .active) {
            guard scenePhase == .active else {
                poller.stopAll()
                return
            }
            poller.startMonitoring()
            poller.resetBackoff()
            Task { await venture.load(store.creds) }
            await pollTick(plan: true)
            while !Task.isCancelled && scenePhase == .active {
                await poller.waitNextTick()
                guard !Task.isCancelled && scenePhase == .active else { break }
                await pollTick(plan: false)
            }
        }
        .onDisappear { poller.stopAll() }
        .fullScreenCover(isPresented: $bigMap) {
            ZStack(alignment: .topTrailing) {
                MapWebView(feed: mapFeed).ignoresSafeArea(edges: .bottom)
                Button { bigMap = false } label: { Image(systemName: "xmark.circle.fill").font(.title) }
                    .padding()
            }
        }
    }

    // MARK: sections

    private var mapPane: some View {
        VStack(alignment: .leading, spacing: 4) {
            MapWebView(feed: mapFeed)
                .frame(height: 300)
                .clipShape(RoundedRectangle(cornerRadius: 12))
            HStack {
                Text([state("sensor.personaldb_zone").map { "You: \($0)" }, mapFeed.at.map { "updated \(Fmt.ago($0))" }]
                        .compactMap { $0 }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button { bigMap = true } label: { Label("Full screen", systemImage: "arrow.up.left.and.arrow.down.right") }
                    .font(.caption)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }

    @ViewBuilder private var quickSection: some View {
        Section {
            HStack {
                Button("Go to sleep") { call("script.turn_on", "script.go_to_sleep") }
                Spacer()
                Button("Wake up now") { call("script.turn_on", "script.wake_up_now") }
            }
            .buttonStyle(.bordered)
            Toggle("Away for a few days", isOn: Binding(get: { state("input_boolean.personaldb_away") == "on" },
                                                        set: { call($0 ? "input_boolean.turn_on" : "input_boolean.turn_off", "input_boolean.personaldb_away") }))
        }
    }

    @ViewBuilder private var bedSection: some View {
        Section {
            let on = !(state(eight("bed_state_type")) ?? "off").hasPrefix("off")
            LabeledContent("Bed", value: [state(eight("bed_state_type"))?.replacingOccurrences(of: ":", with: ", "),
                                          state(bed).map { "\($0)°F now" },
                                          state(eight("target_temperature")).map { "target \($0)°F" }]
                                            .compactMap { $0 }.joined(separator: " · "))
            HStack {
                Button(on ? "Turn off" : "Turn on") { call(on ? "eight_sleep.side_off" : "eight_sleep.side_on", bed) }
                    .buttonStyle(.bordered)
                Spacer()
                Text("Level \(Int(level))").monospacedDigit()
            }
            Slider(value: $level, in: -100...100, step: 5) { editing in
                if !editing { call("eight_sleep.heat_set", bed, ["target": Int(level), "duration": 8 * 3600, "sleep_stage": "current"]) }
            }
            DisclosureGroup("Nightly profile") {
                profile("Bedtime", $bedtimeLevel, "bedTimeLevel")
                profile("Early sleep", $earlyLevel, "initialSleepLevel")
                profile("Late sleep", $lateLevel, "finalSleepLevel")
                Text("The levels the bed follows through the night, as in the Eight Sleep app (shown as last set here).")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Picker("Base", selection: Binding(get: { state("select.sleep_pod_base_bed_preset") ?? "" },
                                              set: { call("select.select_option", "select.sleep_pod_base_bed_preset", ["option": $0]) })) {
                Text("Sleep").tag("sleep"); Text("Relaxing").tag("relaxing"); Text("Reading").tag("reading")
            }
            .pickerStyle(.segmented)
            angle("Head", $head, 45, "number.sleep_pod_base_head_angle")
            angle("Feet", $feet, 20, "number.sleep_pod_base_feet_angle")
            HStack {
                Button("Stop alarm") { call("eight_sleep.alarm_stop", bed) }
                Spacer()
                Button("Snooze") { call("eight_sleep.alarm_snooze", bed, ["duration": 9]) }
                Spacer()
                Button("Skip next") { call("eight_sleep.alarm_dismiss", bed) }
            }
            .buttonStyle(.bordered)
            .font(.footnote)
        } header: {
            Text("Bed")
        } footer: {
            Text("Level -100 (coolest) to 100 (warmest), held 8 h. Next alarm: \(nextAlarm).")
        }
    }

    private func profile(_ label: String, _ v: Binding<Double>, _ stage: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("\(label) \(Int(v.wrappedValue))").font(.footnote).monospacedDigit()
            Slider(value: v, in: -100...100, step: 5) { editing in
                if !editing { call("eight_sleep.heat_set", bed, ["target": Int(v.wrappedValue), "duration": 0, "sleep_stage": stage]) }
            }
        }
    }

    private func angle(_ label: String, _ v: Binding<Double>, _ max: Double, _ entity: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("\(label) \(Int(v.wrappedValue))°").font(.footnote)
            Slider(value: v, in: 0...max, step: 1) { editing in
                if !editing { call("number.set_value", entity, ["value": Int(v.wrappedValue)]) }
            }
        }
    }

    /// the room lights (the sensors' own LEDs left out)
    private var lights: [String] {
        entities.keys.filter { $0.hasPrefix("light.") && $0 != "light.all_lights" && !$0.contains("apollo") && !$0.contains("atom_lite") }
            .sorted { name($0) < name($1) }
    }

    @ViewBuilder private var lightsSection: some View {
        Section("Lights") {
            Toggle("All lights", isOn: Binding(get: { state("light.all_lights") == "on" },
                                               set: { call($0 ? "light.turn_on" : "light.turn_off", "light.all_lights") }))
            VStack(alignment: .leading, spacing: 2) {
                Text("Brightness \(Int(allLights))%").font(.footnote).monospacedDigit()
                Slider(value: $allLights, in: 1...100, step: 1) { editing in
                    if !editing { call("light.turn_on", "light.all_lights", ["brightness_pct": Int(allLights)]) }
                }
            }
            DisclosureGroup("Each light") {
            ForEach(lights, id: \.self) { e in
                // a light Home Assistant can't reach says so instead of a switch that does nothing
                let gone = state(e) == "unavailable"
                VStack(alignment: .leading, spacing: 2) {
                    Toggle(name(e) + (gone ? " (not responding)" : ""), isOn: Binding(get: { state(e) == "on" },
                                                  set: { call($0 ? "light.turn_on" : "light.turn_off", e) }))
                        .disabled(gone)
                    if state(e) == "on" {
                        Slider(value: Binding(get: { brightness[e] ?? 80 }, set: { brightness[e] = $0 }), in: 1...100, step: 1) { editing in
                            if !editing { call("light.turn_on", e, ["brightness_pct": Int(brightness[e] ?? 80)]) }
                        }
                    }
                }
            }
            }
        }
    }

    @ViewBuilder private var blindsSection: some View {
        Section("Blinds") {
            VStack(alignment: .leading, spacing: 2) {
                Text("All blinds: \(Int(allBlinds))% open").font(.footnote).monospacedDigit()
                Slider(value: $allBlinds, in: 0...100, step: 5) { editing in
                    // the tilt: 0 closed (slats down) .. 50 open
                    if !editing { call("cover.set_cover_tilt_position", "cover.all_blinds", ["tilt_position": Int(allBlinds / 2)]) }
                }
            }
            DisclosureGroup("Each blind") {
                ForEach(entities.keys.filter { $0.hasPrefix("cover.") && $0 != "cover.all_blinds" }.sorted { name($0) < name($1) }, id: \.self) {
                    blindRow($0, name($0))
                }
            }
        }
    }

    private func blindRow(_ e: String, _ label: String) -> some View {
        HStack {
            Text(label)
            Spacer()
            Text(state(e) ?? "").font(.footnote).foregroundStyle(.secondary)
            Button("Open") { call("cover.set_cover_tilt_position", e, ["tilt_position": 50]) }.buttonStyle(.bordered)
            Button("Close") { call("cover.close_cover_tilt", e) }.buttonStyle(.bordered)
        }
    }

    @ViewBuilder private var otherSection: some View {
        Section("Other") {
            if let v = state("vacuum.l50_ultra") {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Vacuum: \(v.replacingOccurrences(of: "_", with: " "))")
                    HStack {   // as the vacuum's smart button: vacuum + mop each
                        actionButton("Clean kitchen", key: "vac_kitchen") { call("script.turn_on", "script.vacuum_clean_kitchen", key: "vac_kitchen") }
                        actionButton("Clean all", key: "vac_all") { call("script.turn_on", "script.vacuum_clean_all", key: "vac_all") }
                        actionButton("Return to dock", key: "vac_dock") { call("vacuum.return_to_base", "vacuum.l50_ultra", key: "vac_dock") }
                    }
                    .font(.footnote)
                }
            }
            ForEach(entities.keys.filter { $0.hasPrefix("humidifier.") }.sorted(), id: \.self) { e in
                Toggle(name(e), isOn: Binding(get: { state(e) == "on" },
                                              set: { call($0 ? "humidifier.turn_on" : "humidifier.turn_off", e) }))
            }
        }
    }

    // MARK: data

    private func state(_ e: String) -> String? { entities[e]?["state"] as? String }
    private func name(_ e: String) -> String { (entities[e]?["name"] as? String) ?? e }

    private var nextAlarm: String {
        guard let s = state(eight("next_alarm")), let d = ISO8601DateFormatter().date(from: s) else { return "none" }
        return d.formatted(.dateTime.weekday(.abbreviated).hour().minute())
    }

    /// A button that shows it was pressed: a spinner while the command is sent, then a filled "✓" for 30 s (the device's
    /// own state can take a while to change, e.g. the vacuum leaving the dock).
    @ViewBuilder private func actionButton(_ title: String, key: String, action: @escaping () -> Void) -> some View {
        if sending.contains(key) {
            Button { } label: { HStack(spacing: 4) { ProgressView().controlSize(.mini); Text(title) } }
                .buttonStyle(.bordered).disabled(true)
        } else if sent[key] != nil {
            Button { action() } label: { Label(title, systemImage: "checkmark") }
                .buttonStyle(.borderedProminent)
        } else {
            Button(title) { action() }.buttonStyle(.bordered)
        }
    }

    private func call(_ service: String, _ entity: String, _ data: [String: Any]? = nil, key: String? = nil) {
        if let key {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            sending.insert(key)
        }
        Task {
            do {
                var args: [String: Any] = ["p_service": service, "p_entity": entity]
                if let data { args["p_data"] = data }
                _ = try await API(creds: store.creds).rpc("app_home_control", json: args)
                error = nil
                if let key {
                    sending.remove(key)
                    let at = Date()
                    sent[key] = at
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                    Task {
                        try? await Task.sleep(for: .seconds(30))
                        if sent[key] == at { sent[key] = nil }
                    }
                }
                // devices report their new state at their own pace: refresh a few times, not once (single-flight, #4890)
                poller.resetBackoff()
                poller.schedulePostControl { _ = await load(map: false) }
            } catch {
                if let key { sending.remove(key) }
                if !HomePollCoordinator.isCancellation(error) {
                    self.error = APIError.describe(error)
                }
            }
        }
    }

    private func pollTick(plan: Bool) async {
        async let stateOk = load(map: false)
        async let mapDone: Void = loadMap(plan: plan)
        let (ok, _) = await (stateOk, mapDone)
        if !Task.isCancelled && scenePhase == .active {
            poller.noteOutcome(ok: ok)
        }
    }

    private func loadMap(plan: Bool) async {
        let creds = store.creds
        let hadMap = mapFeed.at != nil
        await poller.runMap(plan: plan) { wantPlan in
            guard let d = try? await HomePollCoordinator.rpcBounded(
                creds, "app_home_map", json: ["p_plan": wantPlan], timeout: 10, ignoreTransient: hadMap),
                  let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                  let page = j["page"], !(page is NSNull) else { return }
            mapFeed.feed(page: page, plan: j["plan"] as? String)
            if let at = j["at"] as? String {
                mapFeed.at = ISO8601DateFormatter.withFractions.date(from: at) ?? ISO8601DateFormatter().date(from: at)
            }
        }
    }

    @discardableResult
    private func load(map withMap: Bool) async -> Bool {
        let creds = store.creds
        let hasEntities = !entities.isEmpty
        return await poller.runState {
            do {
                let d = try await HomePollCoordinator.rpcBounded(
                    creds, "app_home_state", json: ["p_map": withMap], timeout: 10, ignoreTransient: hasEntities)
                guard let j = try JSONSerialization.jsonObject(with: d) as? [String: Any] else { return true }
                if let next = j["entities"] as? [String: [String: Any]], (!next.isEmpty || entities.isEmpty) {
                    entities = next
                }
                if let m = j["map"] as? [String: Any], let b = m["png"] as? String,
                   let data = Data(base64Encoded: b, options: .ignoreUnknownCharacters) {
                    map = UIImage(data: data)
                    if let at = m["at"] as? String {
                        mapAt = ISO8601DateFormatter.withFractions.date(from: at) ?? ISO8601DateFormatter().date(from: at)
                    }
                }
                if let h = Double(state("number.sleep_pod_base_head_angle") ?? "") { head = h }
                if let f = Double(state("number.sleep_pod_base_feet_angle") ?? "") { feet = f }
                if let l = Double(state(eight("bed_state")) ?? "") { level = l }
                error = nil
                return true
            } catch {
                if HomePollCoordinator.isCancellation(error) { return true }
                if entities.isEmpty || poller.failures >= 1 {
                    self.error = APIError.describe(error)
                }
                return false
            }
        }
    }
}

private extension ISO8601DateFormatter {
    static let withFractions: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
}
