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
            return "The database was too slow to answer. Pull down to try again."
        }
        switch code {
        case 401, 403: return "Not allowed: check the key and token in Settings."
        case 404: return "Not found on the server (the app may be newer than the database): \(msg)"
        case 500...599 where j == nil: return "The server isn't answering right now (\(code)). Try again in a minute."
        default: return msg.isEmpty ? "Server error \(code)" : msg
        }
    }

    /// Any error in words: server errors as above, network ones as the system says them ("The request timed out.").
    static func describe(_ error: Error) -> String {
        if let e = error as? APIError { return e.errorDescription ?? "Error" }
        if let u = error as? URLError {
            switch u.code {
            case .notConnectedToInternet, .networkConnectionLost: return "No connection. Pull down to try again."
            case .timedOut: return "The server took too long. Pull down to try again."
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
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(code) else { throw APIError.http(code, String(data: data, encoding: .utf8) ?? "") }
            return data
        } catch {
            AppErrors.shared.request(error, rpc: path.components(separatedBy: "/").last ?? path,
                                     screenOverride: screen, ignoreTransientTimeout: ignoreTransientTimeout)   // #1062, #1605
            throw error
        }
    }
}
