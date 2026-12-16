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

    func record(_ kind: String, rpc: String? = nil, code: Int? = nil, message: String) {
        if rpc == "app_errors" || rpc == "app_screen_views" { return }   // the reporting itself failing: not looped
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""
        lock.lock()
        defer { lock.unlock() }
        let msg = String(message.prefix(300))
        let dedupe = [screen, rpc ?? "", kind, msg].joined(separator: "|")
        if let t = lastSeen[dedupe], Date().timeIntervalSince(t) < 600 { return }
        lastSeen[dedupe] = Date()
        var e: [String: Any] = ["at": ISO8601DateFormatter().string(from: Date()), "kind": kind, "message": msg,
                                "screen": screen, "build": build]
        if let rpc { e["rpc"] = rpc }
        if let code { e["code"] = code }
        var buf = UserDefaults.standard.array(forKey: key) as? [[String: Any]] ?? []
        buf.append(e)
        UserDefaults.standard.set(Array(buf.suffix(200)), forKey: key)
    }

    /// A failed request: cancelled ones (pull-to-refresh races, leaving a screen) aren't errors.
    func request(_ error: Error, rpc: String) {
        if error is CancellationError { return }
        if let u = error as? URLError {
            switch u.code {
            case .cancelled: return
            case .timedOut: record("timeout", rpc: rpc, message: u.localizedDescription)
            case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed: record("offline", rpc: rpc, message: u.localizedDescription)
            default: record("network", rpc: rpc, code: u.code.rawValue, message: u.localizedDescription)
            }
        } else if let api = error as? APIError, case let .http(code, body) = api {
            record("http", rpc: rpc, code: code, message: body)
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
