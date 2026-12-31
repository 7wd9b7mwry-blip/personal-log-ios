import Foundation

/// The errors the app runs into, so the system sees a broken screen before the user has to report it (#1062): server /
/// network failures with the RPC name (API.post), decode errors with the field path (APIError.describe) and the items
/// lenient decoding drops (Lenient.dropped). Buffered on the phone (UserDefaults, the same message on the same screen +
/// RPC once per 10 min, at most 200 waiting) and sent with the screen views to public.app_errors (analysis.app_error).
/// Called from any thread, so it's lock-guarded rather than main-actor.
final class AppErrors {
    static let shared = AppErrors()
    private let key = "appErrorBuffer"
    private let lock = NSLock()
    private var lastSeen: [String: Date] = [:]
    private var sending = false
    /// The screen showing (set by ScreenUsage.appeared).
    private var screen = ""

    func showing(_ name: String) {
        lock.lock(); screen = name; lock.unlock()
    }
    var currentScreen: String { lock.lock(); defer { lock.unlock() }; return screen }

    func record(_ kind: String, rpc: String? = nil, code: Int? = nil, message: String, screenOverride: String? = nil) {
        if rpc == "app_errors" || rpc == "app_screen_views" { return }   // the reporting itself failing: not looped
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""
        lock.lock()
        defer { lock.unlock() }
        let sc = screenOverride ?? screen
        let msg = String(message.prefix(300))
        let dedupe = [sc, rpc ?? "", kind, msg].joined(separator: "|")
        if let t = lastSeen[dedupe], Date().timeIntervalSince(t) < 600 { return }
        lastSeen[dedupe] = Date()
        var e: [String: Any] = ["at": ISO8601DateFormatter().string(from: Date()), "kind": kind, "message": msg,
                                "screen": sc, "build": build]
        if let rpc { e["rpc"] = rpc }
        if let code { e["code"] = code }
        var buf = UserDefaults.standard.array(forKey: key) as? [[String: Any]] ?? []
        buf.append(e)
        UserDefaults.standard.set(Array(buf.suffix(200)), forKey: key)
    }

    /// A failed request: cancelled ones (pull-to-refresh races, leaving a screen) aren't errors. `ignoreTransientTimeout`
    /// (queued sends that are retried) also skips timeouts and dropped connections (#1605, #2116).
    func request(_ error: Error, rpc: String, screenOverride: String? = nil, ignoreTransientTimeout: Bool = false) {
        if error is CancellationError { return }
        if let u = error as? URLError {
            switch u.code {
            case .cancelled: return
            case .timedOut:
                if ignoreTransientTimeout { return }
                record("timeout", rpc: rpc, message: u.localizedDescription, screenOverride: screenOverride)
            case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed:
                if ignoreTransientTimeout { return }
                record("offline", rpc: rpc, message: u.localizedDescription, screenOverride: screenOverride)
            default:
                record("network", rpc: rpc, code: u.code.rawValue, message: u.localizedDescription, screenOverride: screenOverride)
            }
        } else if let api = error as? APIError, case let .http(code, body) = api {
            record("http", rpc: rpc, code: code, message: body, screenOverride: screenOverride)
        }
    }

    func flush(_ creds: Credentials) async {
        lock.lock()
        let batch = UserDefaults.standard.array(forKey: key) as? [[String: Any]] ?? []
        let go = !batch.isEmpty && !sending && creds.isComplete
        if go { sending = true }
        lock.unlock()
        guard go else { return }
        let ok = (try? await API(creds: creds).rpc("app_errors", json: ["p": ["errors": batch]])) != nil
        lock.lock()
        if ok {
            let buf = UserDefaults.standard.array(forKey: key) as? [[String: Any]] ?? []
            UserDefaults.standard.set(Array(buf.dropFirst(batch.count)), forKey: key)
        }
        sending = false
        lock.unlock()
    }
}
