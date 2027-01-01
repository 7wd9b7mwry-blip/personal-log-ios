import Foundation
import Security

/// Where the app sends things: the Supabase project URL, its publishable key and the ingest token (the same three a
/// Shortcut uses). Kept in the Keychain, typed in once in Settings; never in the code.
struct Credentials: Equatable {
    var url = ""
    var key = ""
    var token = ""

    var isComplete: Bool { !url.isEmpty && !key.isEmpty && !token.isEmpty }

    static func load() -> Credentials {
        Credentials(url: Keychain.get("url") ?? "", key: Keychain.get("key") ?? "", token: Keychain.get("token") ?? "")
    }

    func save() {
        Keychain.set("url", url.trimmingCharacters(in: .whitespacesAndNewlines))
        Keychain.set("key", key.trimmingCharacters(in: .whitespacesAndNewlines))
        Keychain.set("token", token.trimmingCharacters(in: .whitespacesAndNewlines))
        Keychain.set("watch_token", "")   // #4741: minted under the old login; the next watch sync fetches it again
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

    static func set(_ account: String, _ value: String) {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: account]
        SecItemDelete(q as CFDictionary)
        var add = q
        add[kSecValueData as String] = Data(value.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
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

enum APIError: LocalizedError {
    case notConfigured
    case http(Int, String)

    var errorDescription: String? {
        switch self {
        case .notConfigured: return "Not set up: add the URL, key and token in Settings."
        case let .http(code, body): return APIError.friendly(code, body)
        }
    }

    /// A server error in words: the database's raw text ("canceling statement due to statement timeout", 2026-11-30
    /// on Tasks) said nothing useful; the code and message stay at the end for reporting.
    static func friendly(_ code: Int, _ body: String) -> String {
        let j = (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any]
        let msg = (j?["message"] as? String) ?? (j?["error"] as? String) ?? String(body.prefix(200))
        let pg = j?["code"] as? String ?? ""
        if pg == "57014" || msg.contains("statement timeout") {
            return "The database was too slow to answer. Try again in a moment."
        }
        switch code {
        case 401, 403: return "Not allowed: check the key and token in Settings."
        case 404: return "Not found on the server (the app may be newer than the database): \(msg)"
        case 500...599 where j == nil: return "The server isn't answering right now (\(code)). Try again in a minute."
        default: return msg.isEmpty ? "Server error \(code)" : msg
        }
    }

    /// Any error in words: server errors as above, network ones as the system says them ("The request timed out.").
    /// #1331: the retry hint names no gesture: these also come from sheet saves, buttons and the watch link, not only
    /// from pull-to-refresh lists.
    static func describe(_ error: Error) -> String {
        if let e = error as? APIError { return e.errorDescription ?? "Error" }
        if let u = error as? URLError {
            switch u.code {
            case .notConnectedToInternet, .networkConnectionLost: return "No connection. Try again once you're online."
            case .timedOut: return "The server took too long. Try again in a moment."
            default: break
            }
        }
        if error is DecodingError {
            let field = Lenient.describe(error)
            AppErrors.shared.record("decode", message: field)   // #1062
            return "Unexpected data at " + field
        }
        return error.localizedDescription
    }
}

/// (#3532) How long each call takes on the phone, round trip included: per rpc + screen, the calls, median and
/// longest ms and failures, sent in one batch with the screen views (public.app_rpc_timing -> analysis.app_rpc_timing).
/// Called from any thread, so lock-guarded like AppErrors; kept in memory only (a killed app loses its batch).
final class RPCTiming {
    static let shared = RPCTiming()
    private struct Bucket { var ms: [Int] = []; var n = 0; var fail = 0; var since = Date(); var last = Date() }
    private let lock = NSLock()
    private var buckets: [String: Bucket] = [:]
    private var sending = false
    private static let skip: Set<String> = ["app_rpc_timing", "app_errors", "app_screen_views"]   // the reporting itself

    func add(_ rpc: String, _ seconds: TimeInterval, ok: Bool, screen: String?) {
        if Self.skip.contains(rpc) { return }
        let sc = screen ?? AppErrors.shared.currentScreen
        lock.lock()
        defer { lock.unlock() }
        let k = rpc + "|" + sc
        var b = buckets[k] ?? Bucket()
        b.n += 1
        if !ok { b.fail += 1 }
        if b.ms.count < 200 { b.ms.append(Int((seconds * 1000).rounded())) }
        b.last = Date()
        buckets[k] = b
    }

    func flush(_ creds: Credentials) async {
        let iso = ISO8601DateFormatter()
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""
        lock.lock()
        let taken = buckets
        let go = !taken.isEmpty && !sending && creds.isComplete
        if go { buckets = [:]; sending = true }
        lock.unlock()
        guard go else { return }
        let rows: [[String: Any]] = taken.map { k, b in
            let parts = k.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            let ms = b.ms.sorted()
            return ["rpc": parts[0], "screen": parts.count > 1 ? parts[1] : "", "n": b.n, "fail": b.fail,
                    "p50_ms": ms.isEmpty ? NSNull() : ms[ms.count / 2], "max_ms": ms.last ?? NSNull(),
                    "since": iso.string(from: b.since), "at": iso.string(from: b.last), "build": build]
        }
        let ok = (try? await API(creds: creds).rpc("app_rpc_timing", json: ["p": ["rows": rows]])) != nil
        lock.lock()
        if !ok {   // kept for the next try, merged with what came meanwhile (counts add up; samples capped)
            for (k, b) in taken {
                var m = buckets[k] ?? Bucket()
                m.n += b.n; m.fail += b.fail; m.ms = Array((b.ms + m.ms).prefix(200)); m.since = min(m.since, b.since)
                m.last = max(m.last, b.last)
                buckets[k] = m
            }
        }
        sending = false
        lock.unlock()
    }
}

/// The database's RPC endpoints (PostgREST): POST /rest/v1/rpc/<name> with the apikey and x-ingest-token headers.
struct API {
    let creds: Credentials

    func rpc(_ name: String, json: Any = [String: Any](), timeout: TimeInterval = 20,
             screen: String? = nil, ignoreTransientTimeout: Bool = false) async throws -> Data {
        try await post("/rest/v1/rpc/" + name, json: json, timeout: timeout,
                       screen: screen, ignoreTransientTimeout: ignoreTransientTimeout)
    }

    /// An Edge Function (/functions/v1/<name>) with the same headers; the AI one can take a minute.
    func function(_ name: String, json: Any, timeout: TimeInterval = 120) async throws -> Data {
        try await post("/functions/v1/" + name, json: json, timeout: timeout)
    }

    func post(_ path: String, json: Any, timeout: TimeInterval,
              screen: String? = nil, ignoreTransientTimeout: Bool = false) async throws -> Data {
        var base = creds.url.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base.removeLast() }
        guard creds.isComplete, let url = URL(string: base + path) else { throw APIError.notConfigured }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = timeout
        req.setValue(creds.key, forHTTPHeaderField: "apikey")
        req.setValue(creds.token, forHTTPHeaderField: "x-ingest-token")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: json)
        let rpcName = path.components(separatedBy: "/").last ?? path
        let started = Date()
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(code) else {
                RPCTiming.shared.add(rpcName, Date().timeIntervalSince(started), ok: false, screen: screen)
                throw APIError.http(code, String(data: data, encoding: .utf8) ?? "")
            }
            RPCTiming.shared.add(rpcName, Date().timeIntervalSince(started), ok: true, screen: screen)
            return data
        } catch {
            if let u = error as? URLError, u.code != .cancelled {   // http errors were counted above
                RPCTiming.shared.add(rpcName, Date().timeIntervalSince(started), ok: false, screen: screen)
            }
            AppErrors.shared.request(error, rpc: path.components(separatedBy: "/").last ?? path,
                                     screenOverride: screen, ignoreTransientTimeout: ignoreTransientTimeout)   // #1062, #1605
            throw error
        }
    }
}
