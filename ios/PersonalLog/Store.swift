import CryptoKit
import Foundation
import HealthKit
import Network
import UIKit

/// The app's state: buttons and recipes (cached, refreshed from the server), the queue of events not yet sent (kept
/// on disk, so a tap with no signal is sent later), sessions running and the recent taps.
@MainActor
final class Store: ObservableObject {
    static let shared = Store()   // the app and its Shortcuts actions (Intents.swift) share one
    @Published var creds = Credentials.load()
    @Published var config = AppConfig()
    @Published var recipes = RecipeBook()
    @Published var queue: [OutEvent] = []
    @Published var foodLogs: [FoodLog] = []         // recipes logged, not yet in the food log (food_logs.json)
    @Published var foodDay: FoodDay?                // today's food log (app_food_day)
    @Published var foodSuggest: [FoodSuggestion] = []   // what to eat next (app_food_suggest)
    private var foodFlushing = false
    @Published var recent: [OutEvent] = []          // the last taps, newest first (sent or not)
    @Published var running: [String: Date] = [:]
    @Published var last: [String: Date] = [:]
    @Published var focusReports: [FocusReport] = []      // the Report tab's focused reports
    @Published var backdate: Date?                  // nil = now; set to log something that happened earlier
    @Published var message: String?
    @Published var undo: UndoOffer?                 // the last delete, offered for Undo for 6 s (UndoDelete.swift)
    @Published var deletedChange = 0                // bumped on each delete / restore: lists reload, Recently deleted too
    @Published var refreshedAt: Date?
    @Published var report: ReportData?             // the latest report's browsable data (Report tab)
    @Published var reportDate: String?
    @Published var reportError: String?
    @Published var openHunt: HuntLink?             // personallog://hunt/<search>/<candidate> (a price push): RootView opens it
    @Published var openDecision: DecisionLink?     // personallog://decision/<id>/review (the review-day push): RootView opens it
    @Published var openPage: PageLink?             // personallog://tab/<name>, more/<page>, work/<id> (a push): RootView opens it
    @Published var openWorkKey: String?            // personallog://work/<id>: Work sessions pushes that request's page
    @Published var openVentureLine: Int?           // personallog://more/ventures/<line id> (a venture push, #2774): VentureView pushes it
    private var reportId: Int?
    private var catalogAt: Date?   // when app_catalog was last loaded (loadCatalog)
    private var reportFetching = false
    private var series: [Int: [DayValue]] = [:]      // app_metric, this session
    private var seriesBreaks: [Int: [SeriesBreak]] = [:]   // app_metric's measurement breaks (#2158)
    @Published var catalog: [CatalogGroup] = []      // app_catalog, this session
    private var prefetched = Set<InsightPage>()       // AI answers asked for ahead, this session

    private var flushing = false
    private let monitor = NWPathMonitor()
    private let dir: URL = {
        let d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PersonalLog", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    init() {
        config = read("config.json") ?? AppConfig()
        recipes = read("recipes.json") ?? RecipeBook()
        // (#2127) taps saved by builds before queuedAt existed wait from now, not from `at` (a past-day tap's time)
        let stored: [OutEvent] = read("queue.json") ?? []
        queue = stored.map {
            var e = $0
            if e.queuedAt == nil { e.queuedAt = Date() }
            return e
        }
        foodLogs = read("food_logs.json") ?? []
        foodDay = read("food_day.json")
        recent = read("recent.json") ?? []
        excludeExistingFromBackup()
        // #2162: keep the back-filled queuedAt, or every relaunch restarts the wait and queue_stuck never fires
        if stored.contains(where: { $0.queuedAt == nil }) { write("queue.json", queue) }
        running = config.running
        last = config.last
        applyQueue()
        if let meta: [String: String] = read("report_meta.json") {
            reportId = meta["id"].flatMap { Int($0) }
            reportDate = meta["date"]
            report = (try? Data(contentsOf: dir.appendingPathComponent("report_data.json")))
                .flatMap { try? JSONDecoder().decode(ReportData.self, from: $0) }?.pruned(hidden: config.hiddenDomains)
        }
        monitor.pathUpdateHandler = { [weak self] path in
            guard path.status == .satisfied else { return }
            Task { @MainActor [weak self] in
                await self?.flush()
                await self?.flushFood()
                await self?.flushPhotos()
                await DoseQueue.shared.flush()
                if let creds = self?.creds { LocationSync.shared.flush(creds) }
            }
        }
        monitor.start(queue: DispatchQueue(label: "net"))
    }

    // MARK: taps

    /// The time a tap is logged at: now, or the picked earlier time (used once, then back to now).
    private func takeTime() -> Date {
        defer { backdate = nil }
        return backdate ?? Date()
    }

    func tap(_ b: ButtonSpec) {
        switch b.kind {
        case "session":
            if running[b.name] != nil { enqueue(OutEvent(name: b.name, kind: "end", at: takeTime())) }
            else { enqueue(OutEvent(name: b.name, kind: "start", at: takeTime())) }
        default:
            enqueue(OutEvent(name: b.name, kind: "log", at: takeTime()))
        }
    }

    func logAmount(_ b: ButtonSpec, _ amount: Double) {
        enqueue(OutEvent(name: b.name, kind: "val", at: takeTime(), val: amount, unit: b.unit))
    }

    func enqueue(_ e: OutEvent, autoFlush: Bool = true) {
        var e = e
        e.queuedAt = Date()
        queue.append(e)
        recent.insert(e, at: 0)
        if recent.count > 40 { recent.removeLast(recent.count - 40) }
        applyQueue()
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        save()
        if autoFlush {
            Task { await flush() }
        }
    }

    /// Takes back a tap that hasn't been sent yet.
    func cancel(_ e: OutEvent) {
        queue.removeAll { $0.id == e.id }
        recent.removeAll { $0.id == e.id }
        running = config.running
        last = config.last
        applyQueue()
        save()
    }

    /// The server's view plus the taps still queued, in order.
    private func applyQueue() {
        for e in queue.sorted(by: { $0.at < $1.at }) {
            if e.kind == "start" { running[e.name] = e.at }
            if e.kind == "end" { running[e.name] = nil }
            if (last[e.name] ?? .distantPast) < e.at { last[e.name] = e.at }
        }
    }

    // MARK: photos

    /// Photos waiting to be sent: one file each in photos/ (they're large: one per request), kept until the server has
    /// them, so taking a photo (the morning ones stop the alarm) never waits on the network. The event id is fixed
    /// when it's taken, so a retry after a lost answer doesn't store it twice.
    private var photoDir: URL {
        let d = dir.appendingPathComponent("photos", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }
    private var flushingPhotos = false

    func enqueuePhoto(_ event: [String: Any]) {
        if let data = try? JSONSerialization.data(withJSONObject: event) {
            let name = String(format: "%.3f", Date().timeIntervalSince1970) + "-" + UUID().uuidString + ".json"
            data.writeUnbacked(to: photoDir.appendingPathComponent(name))   // body / urine photos stay off backups (#2987)
        }
        Task { await flushPhotos() }
    }

    func flushPhotos() async {
        guard !flushingPhotos, creds.isComplete else { return }
        flushingPhotos = true
        defer { flushingPhotos = false }
        let files = ((try? FileManager.default.contentsOfDirectory(at: photoDir, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        for (i, f) in files.enumerated() {
            guard let data = try? Data(contentsOf: f),
                  let ev = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                try? FileManager.default.removeItem(at: f)
                continue
            }
            do {
                let r = try await API(creds: creds).rpc("ingest_event", json: ["events": [ev]],
                                                        ignoreTransientTimeout: true)   // #2116: kept and retried
                let j = (try? JSONSerialization.jsonObject(with: r)) as? [String: Any] ?? [:]
                guard j["received"] != nil else {
                    message = "Photo not accepted: \(String(data: r, encoding: .utf8) ?? "")"
                    // (#2987) a photo the server keeps refusing is dropped after 7 days instead of staying on the phone
                    let taken = Double(f.lastPathComponent.prefix { $0 != "-" }).map { Date(timeIntervalSince1970: $0) }
                    if let taken, Date().timeIntervalSince(taken) > 7 * 86400 {
                        try? FileManager.default.removeItem(at: f)
                        message = "Photo dropped after 7 days not accepted: \(String(data: r, encoding: .utf8) ?? "")"
                        continue
                    }
                    return
                }
                if let rejected = j["rejected"] as? [[String: Any]], !rejected.isEmpty {   // sending again won't help
                    message = "Photo rejected: \(rejected.first?["error"] ?? "")"
                }
                try? FileManager.default.removeItem(at: f)
            } catch {
                message = "Photos queued (\(files.count - i)): \(APIError.describe(error))"
                // the file name starts with the time it was taken
                let taken = Double(f.lastPathComponent.prefix { $0 != "-" }).map { Date(timeIntervalSince1970: $0) }
                if let taken, Date().timeIntervalSince(taken) > 7200 {
                    reportStuckOnce("photos", oldest: f.lastPathComponent) {
                        AppErrors.shared.record("queue_stuck", rpc: "ingest_event",
                                                message: "\(files.count - i) photos queued, oldest \(Int(Date().timeIntervalSince(taken) / 3600)) h: \(APIError.describe(error))")
                    }
                }
                return
            }
        }
        clearStuck("photos")
    }

    /// (#2125) a stuck queue is recorded once per oldest item, not on every retry while it stays stuck; the mark is
    /// cleared once that queue drains, so a later stuck spell is recorded again.
    private func reportStuckOnce(_ queueName: String, oldest: String, _ record: () -> Void) {
        let key = "queueStuckReported." + queueName
        guard UserDefaults.standard.string(forKey: key) != oldest else { return }
        UserDefaults.standard.set(oldest, forKey: key)
        record()
    }

    private func clearStuck(_ queueName: String) {
        UserDefaults.standard.removeObject(forKey: "queueStuckReported." + queueName)
    }

    // MARK: server

    func flush(fromIntent: Bool = false) async {
        guard !flushing, !queue.isEmpty, creds.isComplete else { return }
        flushing = true
        defer { flushing = false }
        let bg = fromIntent ? BackgroundHold("PersonalLog.IntentFlush") : nil
        defer { bg?.end() }
        let batch = queue
        // (#2116) a dropped connection or timeout isn't an app error: the queue is saved and retried (foreground,
        // network back, next tap), and every such send has arrived later. Only a queue stuck for 2 h is recorded.
        let waited = batch.map { Date().timeIntervalSince($0.queuedAt ?? $0.at) }.max() ?? 0
        do {
            let data = try await API(creds: creds).rpc(
                "ingest_event",
                json: ["events": batch.map(\.payload)],
                timeout: fromIntent ? 8 : 20,
                screen: fromIntent ? "Intent" : nil,
                ignoreTransientTimeout: true
            )
            let r = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
            guard r["received"] != nil else { message = "Not accepted: \(String(data: data, encoding: .utf8) ?? "")"; return }
            let ids = Set(batch.map(\.id))
            queue.removeAll { ids.contains($0.id) }
            for i in recent.indices where ids.contains(recent[i].id) { recent[i].sent = true }
            clearStuck("taps")
            if let rejected = r["rejected"] as? [[String: Any]], !rejected.isEmpty {
                message = "Rejected: " + rejected.map { "\($0["name"] ?? "?"): \($0["error"] ?? "")" }.joined(separator: "; ")
            } else {
                message = nil
            }
            save()
        } catch {
            message = "Queued (\(queue.count)): \(APIError.describe(error))"
            if waited > 7200, let oldest = batch.min(by: { ($0.queuedAt ?? $0.at) < ($1.queuedAt ?? $1.at) }) {
                reportStuckOnce("taps", oldest: oldest.id) {
                    AppErrors.shared.record("queue_stuck", rpc: "ingest_event",
                                            message: "\(queue.count) taps queued, oldest \(Int(waited / 3600)) h: \(APIError.describe(error))",
                                            screenOverride: fromIntent ? "Intent" : nil)
                }
            }
        }
    }

    func refresh() async {
        guard creds.isComplete else { return }
        let api = API(creds: creds)
        async let recipeData = try? api.rpc("macrofactor_recipes")   // asked together with app_config (#3532)
        do {
            let dec = JSONDecoder()
            dec.dateDecodingStrategy = .iso8601
            let hiddenBefore = config.hiddenDomains
            config = try dec.decode(AppConfig.self, from: try await api.rpc("app_config"))
            if config.hiddenDomains != hiddenBefore {   // the saved report again, with the new hidden domains
                report = (try? Data(contentsOf: dir.appendingPathComponent("report_data.json")))
                    .flatMap { try? JSONDecoder().decode(ReportData.self, from: $0) }?.pruned(hidden: config.hiddenDomains) ?? report
            }
            if let r = await recipeData, let book = try? dec.decode(RecipeBook.self, from: r) { recipes = book }
            running = config.running
            last = config.last
            applyQueue()
            refreshedAt = Date()
            if message?.hasPrefix("Queued") != true { message = nil }
            save()
        } catch {
            message = (error is URLError ? "Offline: " : "Couldn't refresh: ") + APIError.describe(error)
        }
    }

    /// The latest report's data: only downloaded when the server has a newer report than the copy on the phone.
    func refreshReport() async {
        guard creds.isComplete, !reportFetching else { return }
        reportFetching = true
        defer { reportFetching = false }
        do {
            var body: [String: Any] = [:]
            if let id = reportId, report != nil { body["p_known_id"] = id }
            let data = try await API(creds: creds).rpc("app_report", json: body)
            let r = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
            reportError = nil
            guard let id = (r["id"] as? NSNumber)?.intValue else { return }
            if id != reportId { series = [:]; seriesBreaks = [:]; catalogAt = nil }   // a new report: series (+ their breaks, #2169) and the catalog reload
            reportDate = r["report_date"] as? String
            if let d = r["data"] as? [String: Any], let raw = try? JSONSerialization.data(withJSONObject: d) {
                report = try JSONDecoder().decode(ReportData.self, from: raw).pruned(hidden: config.hiddenDomains)
                reportId = id
                raw.writeUnbacked(to: dir.appendingPathComponent("report_data.json"))
            } else if id != reportId {
                report = nil   // a report from before the app data existed
                reportId = id
            }
            write("report_meta.json", ["id": String(id), "date": reportDate ?? ""])
        } catch {
            reportError = APIError.describe(error)
        }
    }

    /// Every metric with data in the last year, by domain and entity (app_catalog), for browsing. Their names also go
    /// into the report's metric list, so any of them can be opened.
    func loadCatalog() async {
        // reloads after a new report or an hour (newly analysed metrics get their Analysis links without a relaunch)
        let fresh = catalogAt.map { Date().timeIntervalSince($0) < 3600 } ?? false
        guard catalog.isEmpty || !fresh, creds.isComplete,
              let data = try? await API(creds: creds).rpc("app_catalog", json: ["p_days": 365]),
              let groups = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else { return }
        catalogAt = Date()
        catalog = groups.map { g in
            CatalogGroup(domain: g["domain"] as? String ?? "other", entity: g["entity"] as? String ?? "",
                         metrics: ((g["metrics"] as? [[String: Any]]) ?? []).compactMap { m in
                             guard let id = (m["id"] as? NSNumber)?.intValue else { return nil }
                             return CatalogMetric(id: id, key: m["key"] as? String ?? "", name: m["name"] as? String ?? "#\(id)",
                                                  unit: m["unit"] as? String, n: (m["n"] as? NSNumber)?.intValue ?? 0,
                                                  muscle: m["muscle"] as? String, muscles: m["muscles"] as? [String] ?? [],
                                                  muscleLabel: m["muscle_label"] as? String)
                         })
        }
        // the server's one muscle vocabulary (app cohesion #308): muscle_* key -> Training muscle
        var muscles: [String: String] = [:]
        for g in catalog { for m in g.metrics { if let x = m.muscle { muscles[m.key] = x } } }
        EntityPages.muscleByKey = muscles
        for g in catalog { for m in g.metrics where report?.metrics[String(m.id)] == nil {
            report?.metrics[String(m.id)] = RMetric(key: m.key, name: m.name, unit: m.unit, domain: g.domain, entity: g.entity)
        } }
    }

    /// Metrics with days in the analysis (app_catalog) whose key starts with one of the prefixes, in catalog order.
    /// Domain pages use it to open the same entity's report page (chart, what moves it, AI).
    func catalogMetrics(prefixes: [String]) async -> [CatalogMetric] {
        await loadCatalog()
        return catalog.flatMap(\.metrics).filter { m in prefixes.contains { m.key.hasPrefix($0) } }
    }

    /// A Training muscle's metrics with days in the analysis (the model's and Hevy's, by the server's muscle map).
    func catalogMetrics(muscle: String) async -> [CatalogMetric] {
        await loadCatalog()
        let all = catalog.flatMap(\.metrics)
        // the muscle's own metrics first, then the ones it shares (its Withings segment, a group strength score)
        return all.filter { $0.muscle == muscle } + all.filter { $0.muscle != muscle && $0.muscles.contains(muscle) }
    }

    /// A metric with days in the analysis, by its key (nil: no such metric or no days in the last year).
    func catalogMetric(key: String) async -> CatalogMetric? {
        await loadCatalog()
        for g in catalog { if let m = g.metrics.first(where: { $0.key == key }) { return m } }
        return nil
    }

    // MARK: AI answers saved on the phone

    /// Every AI look and answer the server returns is saved on the phone (insights/, one file per page or question),
    /// so it shows at once and without a connection. One shown from here is marked `unsynced` (the screen says so)
    /// until the server answers again.
    private var insightDir: URL {
        let d = dir.appendingPathComponent("insights", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    private func cacheFile(_ key: [String: Any]) -> URL {
        let data = (try? JSONSerialization.data(withJSONObject: key, options: [.sortedKeys])) ?? Data()
        return insightDir.appendingPathComponent(SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() + ".json")
    }

    /// The page's AI look saved on the phone, marked unsynced.
    func cachedInsight(_ page: InsightPage, error: String? = nil) -> Insight? {
        guard let data = try? Data(contentsOf: cacheFile(page.body)),
              var i = try? JSONDecoder().decode(Insight.self, from: data), i.ready else { return nil }
        i.unsynced = true
        i.syncError = error
        return i
    }

    private func askKey(_ page: InsightPage, _ section: String, _ question: String, _ thread: [(String, String)]) -> [String: Any] {
        ["page": page.body, "section": section, "question": question, "thread": thread.map(\.0)]
    }

    private static func message(_ error: Error) -> String {
        APIError.describe(error)
    }

    /// The AI's take on a report page (the app-insight Edge Function). `cachedOnly`: the stored answer, or a status
    /// (none / pending / error); otherwise a new one is queued for the PC's Claude Code worker unless one is stored.
    /// A finished one is saved on the phone; when the server can't be reached, the saved one comes back (unsynced).
    func insight(_ page: InsightPage, cachedOnly: Bool, refresh: Bool = false) async throws -> Insight {
        var body: [String: Any] = page.body
        if cachedOnly { body["cached_only"] = true }
        if refresh { body["refresh"] = true }
        do {
            let data = try await API(creds: creds).function("app-insight", json: body, timeout: 30)
            let i = try JSONDecoder().decode(Insight.self, from: data)
            if i.ready { data.writeUnbacked(to: cacheFile(page.body)) }
            return i
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if let c = cachedInsight(page, error: Self.message(error)) { return c }
            if case let APIError.http(code, text) = error {
                let msg = ((try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any])?["error"] as? String
                throw APIError.http(code, msg ?? text)
            }
            throw error
        }
    }

    /// The questions asked on a page for the current report, in the order asked (with their answers, or pending).
    func asks(_ page: InsightPage) async -> [SavedAsk] {
        var body: [String: Any] = page.body
        body["asks"] = true
        struct R: Decodable { @LossyArray var asks: [SavedAsk] }
        guard let data = try? await API(creds: creds).function("app-insight", json: body, timeout: 30),
              let r = try? JSONDecoder().decode(R.self, from: data) else { return [] }
        return r.asks
    }

    /// A question about one idea of a page's AI look: answered by the PC's Claude Code worker with the page's data, the
    /// AI look and the thread so far as context; stored, so the same question again is instant.
    func ask(_ page: InsightPage, section: String, question: String, thread: [(String, String)], cachedOnly: Bool,
             item: String? = nil) async throws -> AskAnswer {
        var body: [String: Any] = page.body
        var a: [String: Any] = ["section": section, "question": question, "thread": thread.map { ["q": $0.0, "a": $0.1] }]
        if let item { a["item"] = item }   // one supplement (its sheet): its full record goes in the context
        body["ask"] = a
        if cachedOnly { body["cached_only"] = true }
        let file = cacheFile(askKey(page, section, question, thread))
        do {
            let data = try await API(creds: creds).function("app-insight", json: body, timeout: 30)
            let a = try JSONDecoder().decode(AskAnswer.self, from: data)
            if a.ready { data.writeUnbacked(to: file) }
            return a
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if let d = try? Data(contentsOf: file), var a = try? JSONDecoder().decode(AskAnswer.self, from: d), a.ready {
                a.unsynced = true
                a.syncError = Self.message(error)
                return a
            }
            if case let APIError.http(code, text) = error {
                let msg = ((try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any])?["error"] as? String
                throw APIError.http(code, msg ?? text)
            }
            throw error
        }
    }

    /// Prepares the AI answers of the pages one tap away (queued behind the pages being looked at; skipped when
    /// answered or queued already). Each page is asked for once per session.
    func prefetch(_ routes: [Route]) {
        let pages = routes.compactMap(InsightPage.init(route:)).filter { prefetched.insert($0).inserted }
        guard !pages.isEmpty, creds.isComplete else { return }
        Task { _ = try? await API(creds: creds).function("app-insight", json: ["prefetch": pages.map(\.body)], timeout: 30) }
    }

    /// The PC's lost-item finder: its state, or start / stop it (app_finder).
    func finder(_ action: String?) async throws -> FinderState {
        var body: [String: Any] = [:]
        if let action { body["p_action"] = action }
        let data = try await API(creds: creds).rpc("app_finder", json: body)
        return try JSONDecoder().decode(FinderState.self, from: data)
    }

    /// Retrace my steps since I last had something (app_find_retrace): the rooms ranked by where to look, the places
    /// I stopped at while out. Straight from the database: the PC's camera finder doesn't have to be started.
    func findRetrace(since: Date) async throws -> RetraceResult {
        let data = try await API(creds: creds).rpc("app_find_retrace", json: ["p_since": ISO8601DateFormatter().string(from: since)])
        return try JSONDecoder().decode(RetraceResult.self, from: data)
    }

    /// A metric's daily values over the last year (app_metric), kept for the session.
    func metricSeries(_ id: Int) async throws -> [DayValue] {
        if let s = series[id] { return s }
        let data = try await API(creds: creds).rpc("app_metric", json: ["p_id": id, "p_days": 365])
        let r = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        if report?.metrics[String(id)] == nil, let name = r["name"] as? String {   // a metric the report doesn't name
            report?.metrics[String(id)] = RMetric(key: r["key"] as? String ?? "", name: name, unit: r["unit"] as? String,
                                                  domain: r["domain"] as? String, entity: nil)
        }
        let rows = (r["days"] as? [[Any]]) ?? []
        let s = rows.compactMap { row -> DayValue? in
            guard row.count >= 2, let d = DayParse.day(row[0]), let v = DayParse.num(row[1]) else { return nil }
            return DayValue(day: d, value: v, filled: (row.count > 2 ? row[2] as? Bool : nil) ?? false)
        }
        series[id] = s
        seriesBreaks[id] = ((r["breaks"] as? [[String: Any]]) ?? []).compactMap { x in
            DayParse.day(x["day"]).map { SeriesBreak(day: $0, keepAfter: (x["keep"] as? String) != "before") }
        }
        return s
    }

    /// The measurement breaks app_metric returned with a metric's series (empty until metricSeries loaded it).
    func metricBreaks(_ id: Int) -> [SeriesBreak] { seriesBreaks[id] ?? [] }

    /// A scale metric's weigh-ins with their context (app_weigh_ins); empty for other metrics.
    func weighIns(_ id: Int) async throws -> WeighIns {
        let data = try await API(creds: creds).rpc("app_weigh_ins", json: ["p_id": id, "p_limit": 60])
        let r = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        let rows = (r["readings"] as? [[String: Any]]) ?? []
        return WeighIns(
            definition: r["definition"] as? String, mode: r["mode"] as? String,
            readings: rows.enumerated().map { i, x in
                WeighIn(id: i, when: x["when"] as? String ?? "", value: DayParse.num(x["value"]),
                        standard: x["standard"] as? Bool ?? false, meets: x["meets"] as? Bool ?? false,
                        whyNot: x["why_not"] as? [String] ?? [], tags: x["tags"] as? [String] ?? [])
            })
    }

    /// Today vs my usual day (app_day_strip, idea #324): a day's 48 half hours over the usual day of its kind.
    func dayStrip(_ day: String? = nil) async throws -> DayStrip {
        var args: [String: Any] = [:]
        if let day { args["p_day"] = day }
        let data = try await API(creds: creds).rpc("app_day_strip", json: args)
        let r = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        let states = { (k: String) -> [String?] in ((r[k] as? [Any]) ?? []).map { $0 as? String } }
        return DayStrip(day: r["day"] as? String ?? "", kind: r["kind"] as? String ?? "free",
                        partial: r["partial"] as? Bool ?? false, usualDay: r["usual_day"] as? String,
                        startHour: (r["day_start_hour"] as? NSNumber)?.intValue ?? 5,
                        slots: states("slots"), usual: states("usual"),
                        differ: (r["differ"] as? NSNumber)?.intValue ?? 0,
                        compared: (r["compared"] as? NSNumber)?.intValue ?? 0,
                        distance: (r["distance"] as? NSNumber)?.doubleValue)
    }

    /// Both metrics on the days both were measured (app_pair): (day, lever that day, target, lever the day before).
    func pairDays(lever: Int, target: Int) async throws -> [(Date, Double?, Double, Double?)] {
        let data = try await API(creds: creds).rpc("app_pair", json: ["p_a": lever, "p_b": target, "p_days": 365])
        let r = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        return ((r["days"] as? [[Any]]) ?? []).compactMap { row in
            guard row.count >= 4, let d = DayParse.day(row[0]), let y = DayParse.num(row[2]) else { return nil }
            return (d, DayParse.num(row[1]), y, DayParse.num(row[3]))
        }
    }

    // MARK: MacroFactor

    /// Logs a recipe: habit amounts go straight to the database; the foods and water go to the Shortcut (only a Shortcut
    /// can call MacroFactor's Log Foods), which comes back to the app when done.
    func logRecipe(_ name: String, servings: Double) -> URL? {
        guard recipes.recipes[name] != nil else { return nil }
        let at = takeTime()
        // our food log first (queued, sent when online); MacroFactor gets a copy while the two are compared
        foodLogs.append(FoodLog(name: name, servings: servings, at: at))
        write("food_logs.json", foodLogs)
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        let api = API(creds: creds)
        Task { _ = try? await api.rpc("app_recipe_used", json: ["p_name": name]) }   // for the usual-first order
        Task { await flushFood() }
        // off MacroFactor the Shortcut isn't used at all: the water is in our log (the analysis counts it from there) and
        // goes to Apple Health from the app when it may write it
        if !(foodDay?.mirror_macrofactor ?? false) {
            _ = recipeInput(name, servings: servings, at: at)   // queues the recipe's habit amounts
            saveWater(name, servings: servings, at: at, queueHabits: false)
            return nil
        }
        guard let text = recipeInput(name, servings: servings, at: at) else { return nil }
        return shortcutURL(config.foodShortcut, input: text)
    }

    /// Water goes to Apple Health from the app (HealthKit) once that's allowed; until then through the Shortcut.
    private func recipeHasWater(_ name: String) -> Bool {
        recipes.recipes[name]?.items.contains { $0.kind == "water" } ?? false
    }

    // MARK: Apple Health (water)

    private let health = HKHealthStore()
    private let waterType = HKQuantityType(.dietaryWater)

    var canWriteWater: Bool {
        HKHealthStore.isHealthDataAvailable() && health.authorizationStatus(for: waterType) == .sharingAuthorized
    }

    /// Asks once for leave to write water to Apple Health (the system sheet; at the app's first open after this).
    func askForHealth() {
        guard HKHealthStore.isHealthDataAvailable(), health.authorizationStatus(for: waterType) == .notDetermined else { return }
        health.requestAuthorization(toShare: [waterType], read: []) { _, _ in }
    }

    /// A recipe's water written straight to Apple Health: true when it has water and that's allowed, false when it has
    /// none or the app may not write it. Not asked yet: asks (the system sheet) and saves once allowed; turned off:
    /// says where to turn it on (the water is in our log either way).
    @discardableResult
    private func saveWater(_ name: String, servings: Double, at: Date, queueHabits: Bool = true) -> Bool {
        let oz = (recipes.recipes[name]?.items ?? []).filter { $0.kind == "water" }.reduce(0) { $0 + ($1.fl_oz ?? 0) } * servings
        guard oz > 0, HKHealthStore.isHealthDataAvailable() else { return false }
        if !canWriteWater {
            if health.authorizationStatus(for: waterType) == .notDetermined {
                health.requestAuthorization(toShare: [waterType], read: []) { [weak self] ok, _ in
                    Task { @MainActor in
                        guard ok, let self, self.canWriteWater else { return }
                        self.saveWater(name, servings: servings, at: at, queueHabits: false)
                    }
                }
            } else if UserDefaults.standard.string(forKey: "waterDeniedNote") != dayKey(Date()) {
                UserDefaults.standard.set(dayKey(Date()), forKey: "waterDeniedNote")
                message = "Water is in your log. To also send it to Apple Health: Settings > Health > Data Access & Devices > Log > Water."
            }
            return false
        }
        if queueHabits { _ = recipeInput(name, servings: servings, at: at) }   // its habit amounts are queued there
        let sample = HKQuantitySample(type: waterType, quantity: HKQuantity(unit: .literUnit(with: .milli), doubleValue: (oz * 29.5735).rounded()),
                                      start: at, end: at, metadata: [HKMetadataKeyFoodType: name])
        health.save(sample) { [weak self] ok, error in
            guard !ok else { return }
            Task { @MainActor in self?.message = "Water not saved to Apple Health: \(error?.localizedDescription ?? "unknown")" }
        }
        return true
    }

    /// Calories of the logs not sent yet (so Today counts them already).
    var pendingFoodEnergy: Double {
        foodLogs.reduce(0) { $0 + recipeEnergy($1.name, servings: $1.servings) }
    }

    /// A recipe's calories for so many servings, from its foods (nil: none of them has calories).
    func recipeEnergy(_ name: String, servings: Double) -> Double {
        (recipes.recipes[name]?.items ?? []).reduce(0) { s, it in
            guard it.kind == "food", let g = it.grams, let kcal = it.per_g?["energy"] else { return s }
            return s + kcal * g * (it.count ?? 1) * servings
        }
    }

    /// #1720: A recipe's caffeine in mg for so many servings, from its foods (`per_g["caffeine"]`) and habit markers.
    func recipeCaffeineMg(_ name: String, servings: Double) -> Double {
        (recipes.recipes[name]?.items ?? []).reduce(0) { s, it in
            if it.kind == "food", let g = it.grams, let c = it.per_g?["caffeine"], c > 0 {
                return s + c * g * (it.count ?? 1) * servings
            }
            if it.kind == "habit", let p = it.prefix?.lowercased(), p.contains("caffeine"), let v = it.value, v > 0 {
                return s + v * servings
            }
            return s
        }
    }

    /// #1720: Caffeine-free recipe swap suggestion from the user's own recipe catalog when logging late caffeine.
    func caffeineFreeSwap(for name: String) -> String? {
        let lower = name.lowercased()
        let candidates: [String]
        if lower.contains("preworkout") {
            candidates = ["Preworkout (No Caffeine)", "12oz Water"]
        } else if lower.contains("coke") || lower.contains("cola") {
            candidates = ["Caffeine-Free Coke Zero", "Coke Zero (Caffeine Free)", "12oz Water"]
        } else {
            candidates = ["12oz Water"]
        }
        return candidates.first { $0 != name && recipes.recipes[$0] != nil && recipeCaffeineMg($0, servings: 1) < 1 }
    }

    /// Sends the queued food logs, oldest first; a log the server refuses (a recipe gone) is dropped with a message.
    func flushFood() async {
        guard !foodFlushing, !foodLogs.isEmpty, creds.isComplete else { return }
        foodFlushing = true
        defer { foodFlushing = false }
        let api = API(creds: creds)
        for l in foodLogs {
            do {
                _ = try await api.rpc("app_food_log", json: ["p_name": l.name, "p_servings": l.servings,
                                                             "p_at": Fmt.iso(l.at), "p_log_id": l.id, "p_source": l.source])
                foodLogs.removeAll { $0.id == l.id }
            } catch APIError.http(let code, let body) where (400..<500).contains(code) && code != 401 && code != 408 {
                foodLogs.removeAll { $0.id == l.id }
                message = "Food log refused \(l.name): \(APIError.friendly(code, body))"
            } catch {
                break   // offline or the server is busy: the rest wait too
            }
        }
        write("food_logs.json", foodLogs)
        await loadFoodDay()
    }

    /// The server's ISO times, with or without fractions of a second.
    static let isoDecoder: JSONDecoder = {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .custom { d in
            let s = try d.singleValueContainer().decode(String.self)
            let f = ISO8601DateFormatter()
            f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let t = f.date(from: s) { return t }
            f.formatOptions = [.withInternetDateTime]
            if let t = f.date(from: s) { return t }
            throw DecodingError.dataCorrupted(.init(codingPath: d.codingPath, debugDescription: "date \(s)"))
        }
        return dec
    }()

    func loadFoodDay() async {
        guard let d = await fetchFoodDay(nil) else { return }
        foodDay = d
        write("food_day.json", foodDay)
        await loadFoodSuggest()
    }

    /// The recipes that best fill what's left of today's calories (public.app_food_suggest, best first).
    func loadFoodSuggest() async {
        guard creds.isComplete,
              let data = try? await API(creds: creds).rpc("app_food_suggest", json: ["p_limit": 3]),
              let s = try? Lenient.array(FoodSuggestion.self, from: data)
        else { return }
        foodSuggest = s
    }

    /// One RPC decoded, or why not (no credentials, the network, or data the app can't read: its path in the
    /// response), so a screen can say "Couldn't load" instead of showing an empty day.
    func rpcResult<T: Decodable>(_ type: T.Type, _ name: String, json: Any = [String: Any]()) async -> Result<T, Error> {
        guard creds.isComplete else { return .failure(APIError.notConfigured) }
        do {
            let data = try await API(creds: creds).rpc(name, json: json)
            return .success(try Self.isoDecoder.decode(T.self, from: data))
        } catch {
            return .failure(error)
        }
    }

    /// One day's food log (public.app_food_day; nil = today, by the day boundary).
    func foodDayResult(_ day: String?) async -> Result<FoodDay, Error> {
        let r = await rpcResult(FoodDay.self, "app_food_day", json: day.map { ["p_day": $0] } ?? [:])
        if case let .failure(e) = r, e is DecodingError { message = "Food: " + APIError.describe(e) }
        return r
    }

    func fetchFoodDay(_ day: String?) async -> FoodDay? {
        try? await foodDayResult(day).get()
    }

    /// One day's logged events (public.app_events; nil = today, by the day boundary).
    func eventsResult(_ day: String?, all: Bool = false) async -> Result<EventDay, Error> {
        var args: [String: Any] = ["p_all": all]
        if let day { args["p_day"] = day }
        return await rpcResult(EventDay.self, "app_events", json: args)
    }

    /// One day replayed (public.app_day_replay): sleep, rooms, places, events, food, habit episodes, media in time order.
    func dayReplayResult(_ day: String) async -> Result<DayReplay, Error> {
        await rpcResult(DayReplay.self, "app_day_replay", json: ["p_day": day])
    }

    /// Logs anything at a past time (public.app_event_add): kind log (once), val (an amount) or session (start and end).
    func addEvent(name: String, kind: String, at: Date, end: Date? = nil, value: Double? = nil, unit: String? = nil,
                  notes: String? = nil) async -> String? {
        var args: [String: Any] = ["p_name": name, "p_kind": kind, "p_at": Fmt.iso(at)]
        if let end { args["p_end_at"] = Fmt.iso(end) }
        if let value { args["p_value"] = value }
        if let unit, !unit.isEmpty { args["p_unit"] = unit }
        if let notes, !notes.isEmpty { args["p_notes"] = notes }
        do {
            _ = try await API(creds: creds).rpc("app_event_add", json: args)
            await refresh()
            return nil
        } catch {
            return APIError.describe(error)
        }
    }

    /// The focused reports (public.app_focus_list).
    func loadFocusReports() async {
        guard creds.isComplete, let data = try? await API(creds: creds).rpc("app_focus_list"),
              let list = try? Lenient.array(FocusReport.self, from: data) else { return }
        focusReports = list
    }

    /// Adds (id nil) or changes a focused report; nil, or the error.
    func saveFocus(id: Int?, title: String, question: String) async -> String? {
        var args: [String: Any] = ["p_title": title, "p_question": question]
        if let id { args["p_id"] = id }
        do {
            _ = try await API(creds: creds).rpc("app_focus_save", json: args)
            await loadFocusReports()
            return nil
        } catch {
            return APIError.describe(error)
        }
    }

    func deleteFocus(_ id: Int) async -> String? {
        do {
            _ = try await API(creds: creds).rpc("app_focus_save", json: ["p_id": id, "p_delete": true])
            await loadFocusReports()
            return nil
        } catch {
            return APIError.describe(error)
        }
    }

    /// Every open idea and issue in one priority order (public.app_backlog; phone request #115).
    func fetchBacklog() async -> [BacklogItem] {
        guard creds.isComplete, let data = try? await API(creds: creds).rpc("app_backlog", json: [:]) else { return [] }
        return (try? Lenient.array(BacklogItem.self, from: data, decoder: Self.isoDecoder)) ?? []
    }

    /// The ideas list (public.app_ideas_list, #2323; app_features was ~4 MB): the open ideas and the 50 most recently
    /// done / declined ones (allClosed: every one), details cut to 240 characters (Feature.details_cut), no history;
    /// closedTotal counts every done / declined one. The idea page loads its full row with fetchFeature.
    func fetchFeatures(allClosed: Bool = false) async -> (rows: [Feature], closedTotal: Int) {
        struct Page: Decodable { @LossyArray var rows: [Feature]; var closed_total: Int? }
        guard creds.isComplete,
              let data = try? await API(creds: creds).rpc("app_ideas_list", json: ["p": allClosed ? ["closed": "all"] : [:]]),
              let page = try? Self.isoDecoder.decode(Page.self, from: data) else { return ([], 0) }
        return (page.rows, page.closed_total ?? 0)
    }

    /// One idea in full: details, history (public.app_feature).
    func fetchFeature(_ id: Int) async -> Feature? {
        guard creds.isComplete, let data = try? await API(creds: creds).rpc("app_feature", json: ["p_id": id]) else { return nil }
        return try? Self.isoDecoder.decode(Feature.self, from: data)
    }

    /// Add, change or delete an idea (public.app_feature_save); nil when saved, else the error.
    func saveFeature(_ p: [String: Any]) async -> String? {
        do {
            let r = try await API(creds: creds).rpc("app_feature_save", json: ["p": p])
            if p["delete"] as? Bool == true { offerUndo(r, fallback: "idea") }   // Undo (UndoDelete.swift)
            return nil
        } catch {
            return APIError.describe(error)
        }
    }

    /// Delete a logged event, or change its time / value; nil when saved, else the error.
    func editEvent(_ id: Int, delete: Bool = false, at: Date? = nil, value: Double? = nil,
                   name: String? = nil, notes: String? = nil) async -> String? {
        var args: [String: Any] = ["p_id": id, "p_delete": delete]
        if let at { args["p_at"] = Fmt.iso(at) }
        if let value { args["p_value"] = value }
        if let name { args["p_name"] = name }
        if let notes { args["p_notes"] = notes }
        do {
            let r = try await API(creds: creds).rpc("app_event_edit", json: args)
            if delete { offerUndo(r, fallback: "event") }
            await refresh()
            return nil
        } catch {
            return APIError.describe(error)
        }
    }

    func deleteFood(log: String? = nil, entry: Int? = nil) async {
        var args: [String: Any] = [:]
        if let log { args["p_log_id"] = log }
        if let entry { args["p_entry_id"] = entry }
        offerUndo(try? await API(creds: creds).rpc("app_food_delete", json: args), fallback: "food")
        await loadFoodDay()
    }

    /// A log's servings (every food and its water scaled), or one food's amount; nil when saved, else the error.
    func editFood(log: String? = nil, servings: Double? = nil, entry: Int? = nil, count: Double? = nil,
                  at: Date? = nil) async -> String? {
        var args: [String: Any] = [:]
        if let log { args["p_log_id"] = log }
        if let servings { args["p_servings"] = servings }
        if let at { args["p_at"] = ISO8601DateFormatter().string(from: at) }
        if let entry { args["p_entry_id"] = entry }
        if let count { args["p_count"] = count }
        do {
            _ = try await API(creds: creds).rpc("app_food_edit", json: args)
            await loadFoodDay()
            return nil
        } catch {
            return APIError.describe(error)
        }
    }

    /// nil when saved, else the error.
    func setFoodTargets(_ t: [String: Any]) async -> String? {
        do {
            _ = try await API(creds: creds).rpc("app_food_target", json: ["p_target": t])
            await loadFoodDay()
            return nil
        } catch {
            return APIError.describe(error)
        }
    }

    /// The Shortcut's input for a recipe (its habit amounts are queued here); nil without foods or water.
    func recipeInput(_ name: String, servings: Double, at: Date) -> String? {
        guard let recipe = recipes.recipes[name] else { return nil }
        // off MacroFactor (food.mirror_macrofactor false): the Shortcut only takes the water to Apple Health
        let mirror = foodDay?.mirror_macrofactor ?? false
        var items: [[String: Any]] = []
        for it in recipe.items {
            switch it.kind {
            case "food":
                guard mirror else { continue }
                let count = (it.count ?? 1) * servings
                var line: [String: Any] = ["kind": "food", "name": it.name ?? "", "serving": it.serving ?? "", "count": count]
                if let mf = it.macroFactorJSON(count: count) { line["mf"] = mf }   // the Shortcut logs it by JSON
                items.append(line)
            case "water":
                let oz = (it.fl_oz ?? 0) * servings
                items.append(["kind": "water", "fl_oz": oz, "ml": (oz * 29.5735).rounded()])   // Apple Health, in mL
            default:
                if let p = it.prefix {
                    enqueue(OutEvent(name: p, kind: "val", at: at, val: (it.value ?? 0) * servings, unit: it.unit))
                }
            }
        }
        guard !items.isEmpty,
              let json = try? JSONSerialization.data(withJSONObject: ["recipe": name, "time": Fmt.iso(at), "items": items]),
              let text = String(data: json, encoding: .utf8) else { return nil }
        return text
    }

    // MARK: office day (Intents.swift; iOS automations)

    /// Today's stays at Work as [start, end] (end 0 while there), from the Arrive / Leave automations.
    private var workStays: [[Double]] {
        get {
            guard UserDefaults.standard.string(forKey: "workStaysDay") == dayKey(Date()) else { return [] }
            return UserDefaults.standard.array(forKey: "workStays") as? [[Double]] ?? []
        }
        set {
            UserDefaults.standard.set(dayKey(Date()), forKey: "workStaysDay")
            UserDefaults.standard.set(newValue, forKey: "workStays")
        }
    }

    private func dayKey(_ d: Date) -> String {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: d)
    }

    func arrivedAtWork(now: Date = Date()) { workStays.append([now.timeIntervalSince1970, 0]) }

    func leftWork(now: Date = Date()) {
        var s = workStays
        if let i = s.indices.last, s[i][1] == 0 { s[i][1] = now.timeIntervalSince1970; workStays = s }
    }

    /// The "Office Food" action (a weekday time automation, e.g. 10:00, then Run Shortcut Log Foods From App with its
    /// result): on a working day (not Saturday, Sunday or one of the `holidays`), once a stay at Work that began before
    /// `day_type.office_before` (14:00) has lasted `office_min_minutes` (20; walking by isn't an office day), logs
    /// Office at that arrival (unless logged today) and, once a day, returns the office food (`day_type.office_food`)
    /// as the Shortcut's input. MacroFactor logs it at the current time. Otherwise an empty list of items.
    func officeFood(now: Date = Date()) -> String {
        let none = #"{"items": []}"#
        let day = dayKey(now)
        if Calendar.current.isDateInWeekend(now) || config.holidays.contains(day) { return none }
        let cutoff = (Calendar.current.date(bySettingHour: config.officeBefore.hour, minute: config.officeBefore.minute,
                                            second: 0, of: now) ?? now).timeIntervalSince1970
        let minStay = Double(config.officeMinMinutes * 60)
        guard let stay = workStays.first(where: { $0[0] < cutoff && ($0[1] == 0 ? now.timeIntervalSince1970 : $0[1]) - $0[0] >= minStay })
        else { return none }
        let arrived = Date(timeIntervalSince1970: stay[0])
        if !(last["Office"].map { Calendar.current.isDate($0, inSameDayAs: now) } ?? false) {
            enqueue(OutEvent(name: "Office", kind: "log", at: arrived))
        }
        guard UserDefaults.standard.string(forKey: "officeFoodDay") != day,
              let text = recipeInput(config.officeFood, servings: 1, at: now) else { return none }
        UserDefaults.standard.set(day, forKey: "officeFoodDay")
        foodLogs.append(FoodLog(name: config.officeFood, servings: 1, at: now, source: "office"))
        write("food_logs.json", foodLogs)
        Task { await flushFood() }
        if !(foodDay?.mirror_macrofactor ?? false) {   // off MacroFactor the Shortcut gets nothing to log (see logRecipe)
            saveWater(config.officeFood, servings: 1, at: now, queueHabits: false)
            return none
        }
        return text
    }

    private func shortcutURL(_ shortcut: String, input: String) -> URL? {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        func enc(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s }
        let q = ["name=" + enc(shortcut), "input=text", "text=" + enc(input),
                 "x-success=" + enc("personallog://food-done"), "x-cancel=" + enc("personallog://food-cancel"),
                 "x-error=" + enc("personallog://food-error")]
        return URL(string: "shortcuts://x-callback-url/run-shortcut?" + q.joined(separator: "&"))
    }

    func handle(url: URL) {
        switch url.host {
        case "food-done": message = "Logged in MacroFactor"
        case "food-cancel": message = "MacroFactor logging cancelled"
        case "food-error": message = "The Shortcut failed: is \"\(config.foodShortcut)\" set up?"
        case "hunt":   // personallog://hunt/<search_id>/<candidate_id>
            let ids = url.pathComponents.compactMap { Int($0) }
            if let s = ids.first { openHunt = HuntLink(search: s, candidate: ids.count > 1 ? ids[1] : nil) }
        case "decision":   // personallog://decision/<id>/review
            if let d = url.pathComponents.compactMap({ Int($0) }).first {
                openDecision = DecisionLink(id: d, review: url.pathComponents.contains("review"))
            }
        case "tab":   // personallog://tab/<log|tasks|home|report|more>
            if let i = PageLink.tabs.firstIndex(of: url.pathComponents.dropFirst().first ?? "") {
                openPage = PageLink(tab: i, more: nil)
            }
        case "more":   // personallog://more/<MorePage raw value>, e.g. more/integrations
            if let p = MorePage(rawValue: url.pathComponents.dropFirst().first ?? "") {
                // more/ventures/<line id>: Venture ideas, then that idea (#2774)
                if p == .ventures, let id = url.pathComponents.dropFirst(2).first.flatMap({ Int($0) }) { openVentureLine = id }
                openPage = PageLink(tab: 4, more: p)
            }
        case "work":   // personallog://work/<dev_request id>: More > Work sessions > the request
            if let id = url.pathComponents.compactMap({ Int($0) }).first {
                openWorkKey = "request-\(id)"
                openPage = PageLink(tab: 4, more: .work)
            }
        default: break
        }
    }

    // MARK: settings / storage

    func saveCredentials(_ c: Credentials) async {
        c.save()
        creds = Credentials.load()
        await refresh()
        await flush()
    }

    private func save() {
        write("config.json", config)
        write("recipes.json", recipes)
        write("queue.json", queue)
        write("recent.json", recent)
    }

    private func read<T: Decodable>(_ file: String) -> T? {
        guard let data = try? Data(contentsOf: dir.appendingPathComponent(file)) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    private func write<T: Encodable>(_ file: String, _ value: T) {
        if let data = try? JSONEncoder().encode(value) {
            data.writeUnbacked(to: dir.appendingPathComponent(file))   // all downloaded again or queues (#2987)
        }
    }

    /// (#2987) files written before every write here went through writeUnbacked (pending food logs, recent taps,
    /// queued body / urine photos) are flagged once, so they leave iCloud and the PC's iPhone backup too.
    private func excludeExistingFromBackup() {
        let key = "unbackedPass2987"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        let fm = FileManager.default
        let photos = dir.appendingPathComponent("photos", isDirectory: true)
        let files = ((try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
            + ((try? fm.contentsOfDirectory(at: photos, includingPropertiesForKeys: nil)) ?? [])
        for f in files {
            var u = f
            var v = URLResourceValues()
            v.isExcludedFromBackup = true
            try? u.setResourceValues(v)
        }
        UserDefaults.standard.set(true, forKey: key)
    }
}

extension Data {
    /// An atomic write kept out of iCloud / PC backups (#2823): the report and AI answer caches (downloaded again) and
    /// the short-lived upload queues. The flag sits on the file and an atomic write makes a new one, so it's set each time.
    /// Returns whether the write landed (#4531: an old copy on disk doesn't say the new one did).
    @discardableResult
    func writeUnbacked(to url: URL) -> Bool {
        guard (try? write(to: url, options: .atomic)) != nil else { return false }
        var u = url
        var v = URLResourceValues()
        v.isExcludedFromBackup = true
        try? u.setResourceValues(v)
        return true
    }
}
