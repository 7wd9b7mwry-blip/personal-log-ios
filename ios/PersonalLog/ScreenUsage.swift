import SwiftUI

/// Which screens are opened, so features can be judged by use (phone request #109; the monthly sunset role reads it):
/// a screen name + when it opened + how long it stayed, nothing about what's on it. Buffered on the phone
/// (UserDefaults) and sent in batches to public.app_screen_views (analysis.app_screen_view) when the app comes to the
/// front, or once 20 are waiting. Never shared anywhere else.
@MainActor
final class ScreenUsage {
    static let shared = ScreenUsage()
    private let key = "screenUsageBuffer"
    private var open: [String: Date] = [:]
    private var sending = false

    private var buffer: [[String: Any]] {
        get { UserDefaults.standard.array(forKey: key) as? [[String: Any]] ?? [] }
        set { UserDefaults.standard.set(Array(newValue.suffix(500)), forKey: key) }
    }

    func appeared(_ screen: String) { open[screen] = Date() }

    func disappeared(_ screen: String) {
        guard let t0 = open.removeValue(forKey: screen) else { return }
        let secs = Int(Date().timeIntervalSince(t0))
        guard secs >= 1 else { return }   // passed through on the way somewhere else
        buffer.append(["screen": screen, "at": ISO8601DateFormatter().string(from: t0), "seconds": secs])
        if buffer.count >= 20 { Task { await flush(Credentials.load()) } }
    }

    /// The app went to the background: the screens showing end there; they start again when it comes back.
    private var paused: [String] = []
    func background() {
        paused = Array(open.keys)
        paused.forEach(disappeared)
    }
    func foreground(_ creds: Credentials) async {
        paused.forEach(appeared)
        paused = []
        await flush(creds)
    }

    func flush(_ creds: Credentials) async {
        let batch = buffer
        guard !batch.isEmpty, !sending, creds.isComplete else { return }
        sending = true
        defer { sending = false }
        if (try? await API(creds: creds).rpc("app_screen_views", json: ["p": ["views": batch]])) != nil {
            buffer = Array(buffer.dropFirst(batch.count))
        }
    }
}

extension View {
    /// Counts this screen's opens for usage tracking (name + time only). New top-level screens get one.
    func trackScreen(_ name: String) -> some View {
        onAppear { ScreenUsage.shared.appeared(name) }
            .onDisappear { ScreenUsage.shared.disappeared(name) }
    }
}
