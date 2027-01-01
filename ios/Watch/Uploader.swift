import Foundation
import Security
import WatchConnectivity
import WidgetKit

/// The database's URL, key and ingest token arrive from the iPhone app (WatchConnectivity application context) and stay
/// in the watch's Keychain. Records, minutes and food logs wait in a file until a post (public.app_applewatch_log)
/// succeeds. Also: the food list (public.app_applewatch_foods, kept for offline), the chore nudges once a minute
/// (public.app_applewatch_poll) and a chore's Done / Later (public.app_chore_action).
@MainActor
final class Uploader: NSObject, ObservableObject, WCSessionDelegate {
    static let shared = Uploader()

    @Published private(set) var configured = false
    @Published private(set) var pending = 0
    @Published private(set) var lastSent: Date?
    @Published private(set) var lastError: String?
    @Published private(set) var lastPoll: Date?
    @Published private(set) var pollError: String?

    private var records: [[String: Any]] = []
    private var minutes: [[String: Any]] = []
    private var foodLogs: [[String: Any]] = []
    @Published private(set) var foods: [WatchFood] = []
    @Published private(set) var foodCategories: [String] = []
    private var lastNudge: Int?
    /// Home Assistant's reason to keep habit buzzes quiet ("bed", "bathroom"), from the last poll; stale after 3 min.
    @Published private(set) var serverQuiet: (reason: String, at: Date)?
    /// The Labs the watch acts on (the poll's 'labs', e.g. habit_bouts: on / off); kept, so they hold offline.
    private(set) var labs: [String: String] = UserDefaults.standard.dictionary(forKey: "labs") as? [String: String] ?? [:]
    /// The shared notification budget (routine.notify_budget_state via the poll, 2026-12-03): window (night /
    /// wind_down / work), max_priority (1 safety .. 3 habit buzzes .. 5 suggestions), habit_per_hour, bedtime / wake
    /// (epoch s). Kept, so it holds offline.
    private(set) var budget: [String: Any] = UserDefaults.standard.dictionary(forKey: "budget") ?? [:]
    private(set) var budgetAt: Date? = UserDefaults.standard.object(forKey: "budgetAt") as? Date
    /// The time screen's extras (applewatch.face via the poll): kept for the next open, shown while fresh.
    @Published private(set) var face: WatchFace? = UserDefaults.standard.data(forKey: "face")
        .flatMap { try? JSONDecoder().decode(WatchFace.self, from: $0) }
    /// What the complications last showed (their reload budget is small: reload only when it changes, or hourly)
    private var widgetSig = ""
    private var polling = false
    private var sending = false
    /// Counts of items from the currently in-flight batch still at the front of each queue.
    /// Decremented if cap-trimming drops from the front while a request is in flight (#2006).
    private var inFlightRecords = 0
    private var inFlightMinutes = 0
    private var inFlightFoods = 0
    private let file = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("queue.json")

    override init() {
        super.init()
        if let d = try? Data(contentsOf: file), let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
            records = j["records"] as? [[String: Any]] ?? []
            minutes = j["minutes"] as? [[String: Any]] ?? []
            foodLogs = j["foods"] as? [[String: Any]] ?? []
        }
        if let d = try? Data(contentsOf: foodsFile), let b = try? JSONDecoder().decode(FoodBook.self, from: d) {
            foods = b.recipes
            foodCategories = b.categories ?? []
        }
        pending = records.count + minutes.count + foodLogs.count
        configured = Self.creds() != nil
        if let c = Self.creds() { SharedFace.saveLogin(url: c.url, key: c.key, token: c.token) }
        if WCSession.isSupported() {
            WCSession.default.delegate = self
            WCSession.default.activate()
        }
    }

    static func iso(_ d: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.string(from: d)
    }

    func add(record: [String: Any]) { records.append(record); save() }
    func add(minute: [String: Any]) { minutes.append(minute); save() }

    func logFood(_ name: String, servings: Double) {
        foodLogs.append(["id": UUID().uuidString, "name": name, "servings": servings, "at": Self.iso(Date())])
        save(now: true)
        flush()
    }

    /// The queue file is written at most every 30 s, off the main thread: rewriting thousands of queued records on the
    /// main thread at every record kept the app from opening while the uploads were failing (2026-11-30). A crash
    /// loses up to 30 s; a food log is written at once.
    private var saveScheduled = false
    private static let io = DispatchQueue(label: "uploader.io", qos: .utility)

    private func save(now: Bool = false) {
        // a day offline at most: the oldest go first
        if records.count > 5000 {
            let drop = records.count - 5000
            records.removeFirst(drop)
            inFlightRecords = max(0, inFlightRecords - drop)
        }
        if minutes.count > 2000 {
            let drop = minutes.count - 2000
            minutes.removeFirst(drop)
            inFlightMinutes = max(0, inFlightMinutes - drop)
        }
        pending = records.count + minutes.count + foodLogs.count
        if now { write(); return }
        guard !saveScheduled else { return }
        saveScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in
            guard let self else { return }
            self.saveScheduled = false
            self.write()
        }
    }

    private func write() {
        let snapshot: [String: Any] = ["records": records, "minutes": minutes, "foods": foodLogs]
        let file = self.file
        Self.io.async {
            if let d = try? JSONSerialization.data(withJSONObject: snapshot) { d.writeUnbacked(to: file) }
        }
    }

    /// '<version> (<build>)' like the phone's check-in: the DB keeps when each Watch build was first seen (#1389)
    static let app: String = {
        let info = Bundle.main.infoDictionary
        return "\(info?["CFBundleShortVersionString"] as? String ?? "?") (\(info?["CFBundleVersion"] as? String ?? "?"))"
    }()

    func flush() {
        guard !sending, !(records.isEmpty && minutes.isEmpty && foodLogs.isEmpty), Self.creds() != nil else { return }
        sending = true
        Task {
            defer {
                inFlightRecords = 0
                inFlightMinutes = 0
                inFlightFoods = 0
                sending = false
            }
            var batches = 0
            var refusedError: String?
            while !(records.isEmpty && minutes.isEmpty && foodLogs.isEmpty) && batches < 5 {
                let r = Array(records.prefix(500)), m = Array(minutes.prefix(500)), f = Array(foodLogs.prefix(50))
                inFlightRecords = r.count
                inFlightMinutes = m.count
                inFlightFoods = f.count
                do {
                    let data = try await rpc("app_applewatch_log", ["p": ["records": r, "minutes": m, "foods": f, "app": Self.app]])
                    let rr = min(inFlightRecords, records.count)
                    if rr > 0 { records.removeFirst(rr) }
                    let rm = min(inFlightMinutes, minutes.count)
                    if rm > 0 { minutes.removeFirst(rm) }
                    let rf = min(inFlightFoods, foodLogs.count)
                    if rf > 0 { foodLogs.removeFirst(rf) }   // refused ones too (a recipe gone): not retried
                    inFlightRecords = 0
                    inFlightMinutes = 0
                    inFlightFoods = 0
                    save(now: true)
                    lastSent = Date()
                    batches += 1
                    if let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                       let bad = j["refused"] as? [[String: Any]], let e = bad.first?["error"] as? String {
                        refusedError = "Food refused: \(e)"
                    }
                    lastError = refusedError
                } catch {
                    lastError = failed("app_applewatch_log", error)
                    break
                }
            }
            // #2054: a backlog past the cap goes on in the next pass (after `sending` clears) instead of the next trigger
            if batches >= 5 && !(records.isEmpty && minutes.isEmpty && foodLogs.isEmpty) {
                Task { [weak self] in
                    try? await Task.sleep(for: .seconds(5))
                    self?.flush()
                }
            }
        }
    }

    /// #1399: a failed call in short words for the watch screen (the phone's APIError.friendly), not PostgREST's JSON body.
    struct HTTPError: LocalizedError {
        let code: Int, body: String
        var json: [String: Any]? { (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any] }
        var errorDescription: String? {
            if code == 0 { return body == "not set up" ? "Not set up: open the iPhone app" : body }
            let j = json
            let msg = (j?["message"] as? String) ?? String(body.prefix(80))
            if j?["code"] as? String == "57014" || msg.contains("statement timeout") { return "Database slow, try again" }
            switch code {
            case 401, 403: return "Not allowed: check Settings"
            case 404: return "Not on the server (404)"
            case 500...599 where j == nil: return "Server down (\(code)), try again"
            default: return msg.isEmpty ? "Server error \(code)" : String(msg.prefix(80))
            }
        }
    }

    nonisolated static func describe(_ error: Error) -> String {
        if let h = error as? HTTPError { return h.errorDescription ?? "Server error" }
        if let u = error as? URLError {
            switch u.code {
            case .notConnectedToInternet, .networkConnectionLost: return "No connection"
            case .timedOut: return "Server took too long, try again"
            default: break
            }
        }
        return error.localizedDescription
    }

    private var errorLogged: [String: Date] = [:]

    /// A failed call: its text for the screen, and (#1399) one 'rpc_error' record per RPC per 10 min, uploaded with the
    /// rest, so watch failures are counted next to the phone's (no record while offline).
    func failed(_ rpc: String, _ error: Error) -> String {
        let offline = (error as? URLError).map { $0.code == .notConnectedToInternet || $0.code == .networkConnectionLost } ?? false
        if !offline, errorLogged[rpc].map({ Date().timeIntervalSince($0) > 600 }) ?? true {
            errorLogged[rpc] = Date()
            var f: [String: Any] = ["rpc": rpc]
            if let h = error as? HTTPError {
                f["code"] = h.code
                if let pg = h.json?["code"] as? String { f["pg_code"] = pg }
                f["message"] = String(((h.json?["message"] as? String) ?? h.body).prefix(200))
            } else {
                if let u = error as? URLError { f["url_error"] = u.code.rawValue }
                f["message"] = String(error.localizedDescription.prefix(200))
            }
            Monitor.shared.log("rpc_error", f)
        }
        return Self.describe(error)
    }

    func rpc(_ name: String, _ body: [String: Any] = [:]) async throws -> Data {
        guard let c = Self.creds() else { throw HTTPError(code: 0, body: "not set up") }
        var base = c.url
        while base.hasSuffix("/") { base.removeLast() }
        guard let url = URL(string: base + "/rest/v1/rpc/" + name) else { throw HTTPError(code: 0, body: "bad URL") }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 30
        req.setValue(c.key, forHTTPHeaderField: "apikey")
        req.setValue(c.token, forHTTPHeaderField: "x-ingest-token")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            let e = HTTPError(code: code, body: String(data: data, encoding: .utf8) ?? "")
            if code == 401 || code == 403 { tokenRefused(rpc: name, e) }
            throw e
        }
        return data
    }

    private var refusedAsked: Date?
    private var scopeLogged: [String: Date] = [:]

    /// #4765: the server refused the token: ask the phone, at most every 10 min, which answers with the main token;
    /// queued uploads stay queued and go with the flush take() starts. #4774: only when the token itself is refused
    /// (routine.token_client's 28000 'unauthorized', or no PostgREST body); a 42501 'token for watch may not call X' is
    /// a gap in app_watch_client_token's allowlist: the narrow token stays and the gap is logged ('token_scope', once an
    /// hour per RPC). Every main-token ask is logged too ('token_fallback').
    private func tokenRefused(rpc: String, _ e: HTTPError) {
        let pg = e.json?["code"] as? String
        if pg == "42501" {
            if scopeLogged[rpc].map({ Date().timeIntervalSince($0) > 3600 }) ?? true {
                scopeLogged[rpc] = Date()
                Monitor.shared.log("token_scope", ["rpc": rpc, "code": e.code,
                                                   "message": String(((e.json?["message"] as? String) ?? "").prefix(200))])
            }
            return
        }
        guard refusedAsked.map({ Date().timeIntervalSince($0) > 600 }) ?? true, WCSession.isSupported(),
              WCSession.default.activationState == .activated, WCSession.default.isReachable else { return }
        refusedAsked = Date()
        Monitor.shared.log("token_fallback", ["rpc": rpc, "code": e.code, "pg_code": pg ?? ""])
        WCSession.default.sendMessage(["want": "settings", "reason": "denied"], replyHandler: { r in
            Task { @MainActor in self.take(r) }
        }, errorHandler: { e in
            Task { @MainActor in self.pollError = "phone: \(e.localizedDescription)" }
        })
    }

    // MARK: food list

    private var foodsFile: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("foods.json")
    }

    func refreshFoods() async {
        guard let d = try? await rpc("app_applewatch_foods"),
              let b = try? JSONDecoder().decode(FoodBook.self, from: d) else { return }
        foods = b.recipes
        foodCategories = b.categories ?? []
        d.writeUnbacked(to: foodsFile)
    }

    // MARK: chores

    /// New chore nudges since the last poll (the first poll only learns the newest id: nothing old replayed).
    func poll() {
        guard !polling, Self.creds() != nil else { return }
        polling = true
        Task {
            defer { polling = false }
            let body: [String: Any] = lastNudge.map { ["p_after": $0] } ?? [:]
            let d: Data
            do {
                d = try await rpc("app_applewatch_poll", body)
                lastPoll = Date()
                pollError = nil
            } catch {
                pollError = failed("app_applewatch_poll", error)   // shown on the Upload row (it failed silently before)
                return
            }
            guard let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return }
            for n in j["nudges"] as? [[String: Any]] ?? [] { ChoreAlerts.shared.nudged(n) }
            if let id = j["last_id"] as? Int { lastNudge = max(id, lastNudge ?? 0) }
            if let q = j["quiet"] as? String { serverQuiet = (reason: q, at: Date()) } else { serverQuiet = nil }
            if let l = j["labs"] as? [String: String] {
                labs = l
                UserDefaults.standard.set(l, forKey: "labs")
            }
            if let b = j["budget"] as? [String: Any] {
                let clean = b.filter { !($0.value is NSNull) }   // nulls can't be kept in UserDefaults
                budget = clean
                budgetAt = Date()
                UserDefaults.standard.set(clean, forKey: "budget")
                UserDefaults.standard.set(budgetAt, forKey: "budgetAt")
            }
            PacerPrompt.shared.check()   // Labs 'breath_pacer_trial': tonight's breathing prompt (Pacer.swift)
            if let f = j["face"] as? [String: Any], f["error"] == nil,
               let fd = try? JSONSerialization.data(withJSONObject: f),
               var wf = try? JSONDecoder().decode(WatchFace.self, from: fd) {
                wf.at = Date()
                face = wf
                let data = try? JSONEncoder().encode(wf)
                UserDefaults.standard.set(data, forKey: "face")
                SharedFace.save(data)
                let sig = "\(wf.kcal ?? -1)|\(wf.kcalTarget ?? -1)|\(wf.waterMl ?? -1)|\(wf.waterTarget ?? -1)|"
                    + "\(wf.room ?? "")|\(wf.next?.title ?? "")|\(wf.next?.at ?? 0)|\(Int(Date().timeIntervalSince1970 / 3600))"
                if sig != widgetSig {
                    widgetSig = sig
                    WidgetCenter.shared.reloadAllTimelines()
                }
            }
        }
    }

    func budgetInt(_ key: String) -> Int? { (budget[key] as? NSNumber)?.intValue }

    /// The highest priority the budget lets through now (5: everything), from a poll under 10 min old.
    var budgetMaxPriority: Int {
        guard let at = budgetAt, Date().timeIntervalSince(at) < 600, budget["enabled"] as? Bool ?? true else { return 5 }
        return budgetInt("max_priority") ?? 5
    }

    /// Tonight's night by the budget (bedtime to the wake-up), from a poll in the last day.
    var budgetNight: (from: Date, to: Date)? {
        guard let at = budgetAt, Date().timeIntervalSince(at) < 86_400,
              let b = budgetInt("bedtime"), let w = budgetInt("wake"), w > b else { return nil }
        return (Date(timeIntervalSince1970: Double(b)), Date(timeIntervalSince1970: Double(w)))
    }

    func choreAction(_ choreId: Int, _ action: String, minutes: Int? = nil) async throws {
        var b: [String: Any] = ["p_id": choreId, "p_action": action]
        if let minutes { b["p_minutes"] = minutes }
        _ = try await rpc("app_chore_action", b)
    }

    // MARK: credentials from the iPhone

    struct Creds { let url: String, key: String, token: String }

    /// The Keychain copy (ThisDeviceOnly); the plaintext "dbSettings" fallback only while the Keychain refuses them
    /// (#2984: UserDefaults rides in backups): moved into the Keychain and removed as soon as that works.
    static func creds() -> Creds? {
        let fallback = UserDefaults.standard.dictionary(forKey: "dbSettings") as? [String: String]
        if let u = Keychain.get("url"), let k = Keychain.get("key"), let t = Keychain.get("token"),
           !u.isEmpty, !k.isEmpty, !t.isEmpty {
            if fallback != nil { UserDefaults.standard.removeObject(forKey: "dbSettings") }
            return Creds(url: u, key: k, token: t)
        }
        if let d = fallback, let u = d["url"], let k = d["key"], let t = d["token"], !u.isEmpty, !k.isEmpty, !t.isEmpty {
            if Keychain.setAll(url: u, key: k, token: t) { UserDefaults.standard.removeObject(forKey: "dbSettings") }
            return Creds(url: u, key: k, token: t)
        }
        return nil
    }

    private func take(_ ctx: [String: Any]) {
        guard let u = ctx["url"] as? String, let k = ctx["key"] as? String, let t = ctx["token"] as? String,
              !u.isEmpty, !k.isEmpty, !t.isEmpty else { return }
        SharedFace.saveLogin(url: u, key: k, token: t)   // for the complications' own refresh
        // a copy outside the Keychain only when the Keychain refuses them (the read falls back to it, #2984)
        if Keychain.setAll(url: u, key: k, token: t) {
            UserDefaults.standard.removeObject(forKey: "dbSettings")
        } else {
            UserDefaults.standard.set(["url": u, "key": k, "token": t], forKey: "dbSettings")
        }
        configured = Self.creds() != nil
        flush()
        poll()
    }

    /// open without settings: ask the phone directly (its app answers from its own Keychain)
    func askPhone() {
        guard !configured, WCSession.isSupported(), WCSession.default.activationState == .activated,
              WCSession.default.isReachable else { return }
        WCSession.default.sendMessage(["want": "settings"], replyHandler: { r in
            Task { @MainActor in self.take(r) }
        }, errorHandler: { e in
            Task { @MainActor in self.pollError = "phone: \(e.localizedDescription)" }
        })
    }

    nonisolated func session(_ s: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {
        let ctx = s.receivedApplicationContext
        Task { @MainActor in self.take(ctx); self.askPhone() }
    }

    nonisolated func session(_ s: WCSession, didReceiveApplicationContext ctx: [String: Any]) {
        Task { @MainActor in self.take(ctx) }
    }

    nonisolated func session(_ s: WCSession, didReceiveUserInfo info: [String: Any]) {
        Task { @MainActor in self.take(info) }
    }

    nonisolated func session(_ s: WCSession, didReceiveMessage message: [String: Any], replyHandler: @escaping ([String: Any]) -> Void) {
        Task { @MainActor in self.take(message) }
        replyHandler(["ok": true])
    }
}

enum Keychain {
    static func get(_ account: String) -> String? {
        _ = moved
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: account,
                                kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    static func set(_ account: String, _ value: String) -> Bool {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: account]
        SecItemDelete(q as CFDictionary)
        var add = q
        add[kSecValueData as String] = Data(value.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    /// all three saved (each one tried even if an earlier one failed)
    static func setAll(url: String, key: String, token: String) -> Bool {
        [set("url", url), set("key", key), set("token", token)].allSatisfy { $0 }
    }

    /// Items saved before #2823 were ...AfterFirstUnlock, which travels in backups to another device: switched in
    /// place (SecItemUpdate keeps the value, so a failure leaves the old item and the login as they were), once a run.
    private static let moved: Void = {
        for a in ["url", "key", "token"] {
            let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: a]
            SecItemUpdate(q as CFDictionary,
                          [kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly] as CFDictionary)
        }
    }()
}

extension Data {
    /// An atomic write kept out of backups (#2823, as the phone's Store.swift): the upload queues and downloaded lists.
    /// The flag sits on the file and an atomic write makes a new one, so it's set each time.
    func writeUnbacked(to url: URL) {
        guard (try? write(to: url, options: .atomic)) != nil else { return }
        var u = url
        var v = URLResourceValues()
        v.isExcludedFromBackup = true
        try? u.setResourceValues(v)
    }
}
