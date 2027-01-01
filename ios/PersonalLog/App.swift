import BackgroundTasks
import SwiftUI

@main
struct PersonalLogApp: App {
    @StateObject private var store = Store.shared
    @Environment(\.scenePhase) private var phase

    init() {
        // a background relaunch for a location event (visit, significant change, a key place's geofence) needs the
        // location manager and its delegate back before iOS hands the event over
        MainActor.assumeIsolated {
            LocationSync.shared.resume(Credentials.load())
            HealthSync.shared.observe()   // Health's new-data deliveries (sleep, HRV, workouts) need their queries at launch
            AppleWatch.shared.observeHeartRate()   // the habit watch keeper (restarts the watch session when it stopped)
        }
        Self.sweepExports()
    }

    /// The shared PDFs / .tex / videos (Focus reports, resume versions, venture captures) are written to tmp for the
    /// share sheet and never removed: anything there over a day old goes at launch (#2823).
    nonisolated static func sweepExports() {
        let fm = FileManager.default, tmp = fm.temporaryDirectory
        let cut = Date().addingTimeInterval(-86_400)
        for u in (try? fm.contentsOfDirectory(at: tmp, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        where ["pdf", "tex", "mp4"].contains(u.pathExtension.lowercased()) {
            let m = (try? u.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            if m < cut { try? fm.removeItem(at: u) }
        }
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(store)
                .preferredColorScheme(.light)   // the email's white look
                .onOpenURL { store.handle(url: $0) }
        }
        .onChange(of: phase) { _, p in
            if p == .active {
                store.askForHealth()
                AppleWatch.shared.sync(store.creds)   // the watch app's database settings, new watch ECGs
                AppleWatch.shared.askNotifications()   // "Watch logging stopped: tap to restart" (asked once by iOS)
                Task { await AppleWatch.shared.keepRunning(store.creds, background: false) }   // habit watch stopped?
                Task { await HealthSync.shared.sync(store.creds) }   // Apple Health, in place of Health Auto Export
                LocationSync.shared.resume(store.creds)   // location, in place of Overland
                Task { await HeadMotion.shared.resume(store.creds) }   // Labs: AirPods head tilt, only while open
                Task { await store.refresh(); await store.flush(); await store.flushPhotos(); await BMWalkStop.shared.check(store) }
                Task { await ScreenUsage.shared.foreground(store.creds) }   // screen opens for usage tracking (#109)
                Task { _ = try? await TextMessageLog.flush() }   // texts saved while offline (#4316)
                Task {   // the Tasks tab's plan and goal progress (water, calories): not last night's when reopened
                    let c = Chores.shared
                    if c.loadedAt == nil || Date().timeIntervalSince(c.loadedAt!) > 60 { await c.refresh() }
                }
            }
            if p == .background {
                Self.scheduleMorningRefresh()
                HeadMotion.shared.pause()   // iOS stops headphone motion in the background (no audio mode)
                ScreenUsage.shared.background()
            }
        }
        // the wake alarms follow Home Assistant's wake-up schedule without the app opened: iOS wakes the app now and
        // then (a few times a day at most) to reschedule them
        .backgroundTask(.appRefresh(Self.morningTask)) {
            Self.scheduleMorningRefresh()
            await Chores.shared.refreshMorning()
            await AppleWatch.shared.keepRunning(Credentials.load(), background: true)
            await HealthSync.shared.sync(Credentials.load(), force: true)
            await LocationSync.shared.send(Credentials.load())   // fixes a failed post left queued (#2956)
        }
        // (#2956) a failed location post asks for this wake-up, so it doesn't wait for the next fix
        .backgroundTask(.appRefresh(LocationSync.retryTask)) {
            await LocationSync.shared.send(Credentials.load())
        }
    }

    nonisolated static let morningTask = "morning-alarms"

    nonisolated static func scheduleMorningRefresh() {
        let r = BGAppRefreshTaskRequest(identifier: morningTask)
        r.earliestBeginDate = Date().addingTimeInterval(3 * 3600)
        try? BGTaskScheduler.shared.submit(r)
    }
}

struct RootView: View {
    @EnvironmentObject var store: Store
    @ObservedObject private var chores = Chores.shared
    @State private var tab = 0
    @State private var homePath = NavigationPath()   // pushPage pushes detail pages by value (#252)
    @State private var morePath = NavigationPath()   // a link (a price push) pushes Searches > search > product

    var body: some View {
        if store.creds.isComplete {
            tabs
                .undoToast()   // Undo after a delete (UndoDelete.swift)
                // the wake alarm's "Take photos" opens the photo steps over whichever tab is showing
                .fullScreenCover(isPresented: $chores.showMorningPhotos) { MorningPhotosView().environmentObject(store) }
        } else {
            OwnStack { SettingsView() }
        }
    }

    // Four tabs + our own More. Past five tabs iOS hosts the rest in its own More navigation controller, and a screen
    // there that owns a NavigationStack got a second nav bar (an empty "<" bar over the screen's own, 2026-12-06).
    // Here More is one NavigationStack and every screen it opens is pushed onto it: one bar, one back button.
    private var tabs: some View {
        TabView(selection: $tab) {
            LogView().trackScreen("Log").tabItem { Label("Log", systemImage: "square.grid.2x2") }.tag(0)
            ChoresView().trackScreen("Tasks").tabItem { Label("Tasks", systemImage: "checklist") }.tag(1)
            NavigationStack(path: $homePath) { HomeView().entityRoutes(track: "Home") }.pushRoutes($homePath).trackScreen("Home").tabItem { Label("Home", systemImage: "house") }.tag(2)   // the map and the controls
            // Report holds the analysis, the media recommendations and the daily news; Food is a category of Log
            ReportView().trackScreen("Report").tabItem { Label("Report", systemImage: "chart.xyaxis.line") }.tag(3)
            NavigationStack(path: $morePath) { MoreView().entityRoutes(track: "More") }.pushRoutes($morePath).trackScreen("More").tabItem { Label("More", systemImage: "ellipsis") }.tag(4)
        }
        .onChange(of: store.openHunt) { _, _ in openHunt() }
        .onChange(of: store.openDecision) { _, _ in openDecision() }
        .onChange(of: store.openPage) { _, _ in openPage() }
        .onAppear { openHunt(); openDecision(); openPage() }
    }

    /// personallog://tab/<name> or more/<page> (a push's tap, #304): that tab, or More > the page on a fresh stack.
    private func openPage() {
        guard let l = store.openPage else { return }
        store.openPage = nil
        if let m = l.more {
            var p = NavigationPath()
            p.append(m)
            morePath = p
        }
        tab = l.tab
    }

    /// personallog://hunt/<search>/<candidate>: More > Searches > the search > the product.
    private func openHunt() {
        guard let l = store.openHunt else { return }
        store.openHunt = nil
        var p = NavigationPath()
        p.append(MorePage.searches)
        p.append(HuntLink(search: l.search, candidate: nil))
        if l.candidate != nil { p.append(l) }
        morePath = p
        tab = 4
    }

    /// personallog://decision/<id>/review: More > Searches > Decisions > the decision, its "How did it go?" open.
    private func openDecision() {
        guard let l = store.openDecision else { return }
        store.openDecision = nil
        var p = NavigationPath()
        p.append(MorePage.searches)
        p.append(l)
        morePath = p
        tab = 4
    }
}

/// A tab root's own stack, or none when the screen is pushed onto another stack (from More): never two nav bars.
struct RootStack<Content: View>: View {
    var embedded = false
    @ViewBuilder var content: Content

    var body: some View {
        if embedded { content } else { OwnStack { content } }
    }
}

/// A tab (0-4, as in RootView) and optionally a More page, from a push's personallog:// link (Store.handle).
struct PageLink: Equatable {
    static let tabs = ["log", "tasks", "home", "report", "more"]
    let tab: Int
    let more: MorePage?
}

enum MorePage: String, CaseIterable, Hashable {
    case tools, find, cups, games, work, resume, searches, ventures, issues, ratings, maintenance, integrations, vibes, alarms, meds, devices, labs, settings

    var label: (String, String) {
        switch self {
        case .tools: ("Tools", "wrench.adjustable")                      // small helpers: Find, the cup tracker (ToolsView)
        case .find: ("Find", "magnifyingglass")                          // in Tools
        case .cups: ("Cup tracker", "cup.and.saucer")                    // in Tools
        case .games: ("Games", "gamecontroller")                          // Gatekeeper / Freeze
        case .work: ("Work sessions", "hammer")                         // every Claude session: running, queue, earlier
        case .resume: ("Resume", "doc.text")                             // the self-improving resume + its knowledge bank
        case .searches: ("Searches", "scope")                            // apartments / products found + ranked by your criteria (#111)
        case .ventures: ("Venture ideas", "lightbulb")                   // in Searches; on More only in the Most used row (#2518)
        case .issues: ("Ideas & issues", "ladybug")                       // secondary: a row on Work sessions
        case .ratings: ("Ratings", "star")                                // my movie / show / game ratings
        case .maintenance: ("Maintenance", "wrench.and.screwdriver")
        case .integrations: ("Integrations", "link")                      // what's connected, fix what isn't
        case .vibes: ("Vibes", "water.waves")                             // the Pebble's waves, smooth, on the phone
        case .alarms: ("Alarms", "alarm")                                 // secondary: toolbar button on Home (#353)
        case .meds: ("Meds & supplements", "pills")                       // supplement / medication regimen
        case .devices: ("Devices", "sensor.tag.radiowaves.forward")       // tracked devices and tags
        case .labs: ("Labs", "flask")                                     // experiments behind a switch
        case .settings: ("Settings", "gearshape")
        }
    }

    /// The More list: Find and the cup tracker are in Tools; Ideas & issues is reached from Work sessions; Alarms is in Home's toolbar (one-in-one-out for Searches, #353).
    static var listed: [MorePage] { allCases.filter { ![.issues, .alarms, .find, .cups, .ventures].contains($0) } }

    /// The page, counted by usage tracking under its More label (ScreenUsage). VentureView tracks itself (it's also
    /// pushed from Searches), so it isn't counted twice.
    @ViewBuilder var destination: some View {
        if self == .ventures { page } else { page.trackScreen(label.0, under: "More") }   // More's clock stops meanwhile (#294)
    }

    @ViewBuilder private var page: some View {
        switch self {
        case .tools: ToolsView()
        case .find: FindView(embedded: true)
        case .cups: CupTrackerView()
        case .games: BrainGamesView()
        case .work: DevRequestsView()
        case .resume: ResumeView()
        case .searches: SearchesView()
        case .ventures: VentureView()
        case .issues: IssuesView()
        case .ratings: RatingsView(embedded: true)
        case .maintenance: MaintenanceView(embedded: true)
        case .integrations: IntegrationsView(embedded: true)
        case .vibes: VibesView(embedded: true)
        case .alarms: AlarmsView()
        case .meds: DosesView()
        case .devices: DevicesView()
        case .labs: LabsView()
        case .settings: SettingsView()
        }
    }
}

/// The More tab: the screens past the first four, pushed by value onto this one stack.
/// Pages the sunset role retired (Labs row sunset.screen.<page> = off, migration 20261218770500) are left out; switching
/// the lab on in Labs > Retired screens brings one back. Work sessions, Labs and Settings are never hidden.
struct MoreView: View {
    @EnvironmentObject var store: Store
    @AppStorage("retiredMorePages") private var retired = ""   // last known, so the list doesn't jump on open
    @AppStorage("mostUsedMorePages") private var mostUsed = ""   // (#2518) last known top 4, same reason

    var body: some View {
        let hidden = Set(retired.split(separator: ",").map(String.init)).subtracting(["work", "labs", "settings"])
        let top = mostUsed.split(separator: ",").compactMap { MorePage(rawValue: String($0)) }.filter { !hidden.contains($0.rawValue) }
        List(MorePage.listed.filter { !hidden.contains($0.rawValue) }, id: \.self) { p in
            NavigationLink(value: p) { Label(p.label.0, systemImage: p.label.1) }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            // (#2518) the screens opened most in the last 14 days, one tap away; the full list stays below. Outside the
            // List: several links in one list row all fire on a tap.
            if !top.isEmpty {
                HStack(spacing: 8) {
                    ForEach(top, id: \.self) { p in
                        NavigationLink(value: p) {
                            VStack(spacing: 4) {
                                Image(systemName: p.label.1).font(.system(size: 18))
                                Text(p.label.0).font(.caption2).lineLimit(2).multilineTextAlignment(.center)
                            }
                            .frame(maxWidth: .infinity, minHeight: 52)
                            .padding(.vertical, 6)
                            .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Most used: \(p.label.0)")
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 8)
                .background(.bar)
            }
        }
        .navigationTitle("More")
        .navigationDestination(for: MorePage.self) { $0.destination }
        .navigationDestination(for: HuntLink.self) { HuntLinkPage(link: $0) }
        .navigationDestination(for: DecisionLink.self) { DecisionView(id: $0.id, openReview: $0.review) }
        .task { await loadRetired() }
        .task { await loadMostUsed() }
    }

    /// (#2518) app_screen_top: opens per screen over 14 days (>= 5); the first 4 that are More destinations.
    private func loadMostUsed() async {
        guard let d = try? await API(creds: store.creds).rpc("app_screen_top", json: ["p_days": 14]),
              let rows = try? JSONSerialization.jsonObject(with: d) as? [[String: Any]] else { return }
        let byLabel = Dictionary(MorePage.allCases.filter { ![.issues, .alarms, .find, .cups].contains($0) }.map { ($0.label.0, $0) },
                                 uniquingKeysWith: { a, _ in a })
        let pages = rows.compactMap { ($0["screen"] as? String).flatMap { byLabel[$0] } }
        mostUsed = pages.prefix(4).map(\.rawValue).joined(separator: ",")
    }

    /// the retired screens' keys only (app_retired_screens, #2323: app_labs was ~466 KB on every More open)
    private func loadRetired() async {
        guard let d = try? await API(creds: store.creds).rpc("app_retired_screens"),
              let keys = try? JSONSerialization.jsonObject(with: d) as? [String] else { return }
        retired = keys.sorted().joined(separator: ",")
    }
}

/// "Now", or an earlier time for the next tap (then back to now).
struct TimeBar: View {
    @EnvironmentObject var store: Store

    var body: some View {
        HStack {
            Image(systemName: "clock")
            if let d = store.backdate {
                DatePicker("", selection: Binding(get: { d }, set: { store.backdate = $0 }), in: ...Date())
                    .labelsHidden()
                Spacer()
                Button("Now") { store.backdate = nil }
            } else {
                Text("Logging at: now").foregroundStyle(.secondary)
                Spacer()
                Button("Earlier…") { store.backdate = Date().addingTimeInterval(-15 * 60) }
            }
        }
        .font(.subheadline)
        .padding(.horizontal)
        .padding(.vertical, 8)
        .background(store.backdate == nil ? Color.clear : Color.orange.opacity(0.15))
    }
}

struct StatusLine: View {
    @EnvironmentObject var store: Store

    var body: some View {
        if let m = store.message {
            Text(m).font(.footnote).foregroundStyle(.secondary).padding(.horizontal).frame(maxWidth: .infinity, alignment: .leading)
        } else if !store.queue.isEmpty {
            Text("\(store.queue.count) waiting to send").font(.footnote).foregroundStyle(.orange).padding(.horizontal)
        }
    }
}
