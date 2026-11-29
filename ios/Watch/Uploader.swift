import Foundation
import Security
import WatchConnectivity

/// The database's URL, key and ingest token arrive from the iPhone app (WatchConnectivity application context) and stay
/// in the watch's Keychain. Records and minutes wait in a file until a post (public.app_applewatch_log) succeeds.
@MainActor
final class Uploader: NSObject, ObservableObject, WCSessionDelegate {
    static let shared = Uploader()

    @Published private(set) var configured = false
    @Published private(set) var pending = 0
    @Published private(set) var lastSent: Date?
    @Published private(set) var lastError: String?

    private var records: [[String: Any]] = []
    private var minutes: [[String: Any]] = []
    private var sending = false
    private let file = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("queue.json")

    override init() {
        super.init()
        if let d = try? Data(contentsOf: file), let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
            records = j["records"] as? [[String: Any]] ?? []
            minutes = j["minutes"] as? [[String: Any]] ?? []
        }
        pending = records.count + minutes.count
        configured = Self.creds() != nil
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

    private func save() {
        // a day offline at most: the oldest go first
        if records.count > 5000 { records.removeFirst(records.count - 5000) }
        if minutes.count > 2000 { minutes.removeFirst(minutes.count - 2000) }
        pending = records.count + minutes.count
        if let d = try? JSONSerialization.data(withJSONObject: ["records": records, "minutes": minutes]) {
            try? d.write(to: file, options: .atomic)
        }
    }

    func flush() {
        guard !sending, !(records.isEmpty && minutes.isEmpty), let c = Self.creds() else { return }
        sending = true
        let r = Array(records.prefix(500)), m = Array(minutes.prefix(500))
        Task {
            defer { sending = false }
            do {
                var base = c.url
                while base.hasSuffix("/") { base.removeLast() }
                guard let url = URL(string: base + "/rest/v1/rpc/app_applewatch_log") else { return }
                var req = URLRequest(url: url)
                req.httpMethod = "POST"
                req.timeoutInterval = 30
                req.setValue(c.key, forHTTPHeaderField: "apikey")
                req.setValue(c.token, forHTTPHeaderField: "x-ingest-token")
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                req.httpBody = try JSONSerialization.data(withJSONObject: ["p": ["records": r, "minutes": m]])
                let (data, resp) = try await URLSession.shared.data(for: req)
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                guard (200..<300).contains(code) else {
                    lastError = "HTTP \(code): \(String(data: data, encoding: .utf8)?.prefix(120) ?? "")"
                    return
                }
                records.removeFirst(min(r.count, records.count))
                minutes.removeFirst(min(m.count, minutes.count))
                save()
                lastSent = Date()
                lastError = nil
            } catch {
                lastError = error.localizedDescription
            }
        }
    }

    // MARK: credentials from the iPhone

    struct Creds { let url: String, key: String, token: String }

    static func creds() -> Creds? {
        guard let u = Keychain.get("url"), let k = Keychain.get("key"), let t = Keychain.get("token"),
              !u.isEmpty, !k.isEmpty, !t.isEmpty else { return nil }
        return Creds(url: u, key: k, token: t)
    }

    private func take(_ ctx: [String: Any]) {
        guard let u = ctx["url"] as? String, let k = ctx["key"] as? String, let t = ctx["token"] as? String,
              !u.isEmpty, !k.isEmpty, !t.isEmpty else { return }
        Keychain.set("url", u); Keychain.set("key", k); Keychain.set("token", t)
        configured = true
        flush()
    }

    nonisolated func session(_ s: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {
        let ctx = s.receivedApplicationContext
        Task { @MainActor in self.take(ctx) }
    }

    nonisolated func session(_ s: WCSession, didReceiveApplicationContext ctx: [String: Any]) {
        Task { @MainActor in self.take(ctx) }
    }
}

enum Keychain {
    static func get(_ account: String) -> String? {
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
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(add as CFDictionary, nil)
    }
}
