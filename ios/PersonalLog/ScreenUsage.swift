import SwiftUI

/// Which screens are opened, so features can be judged by use (phone request #109; the monthly sunset role reads it):
/// a screen name + when it opened + how long it stayed, nothing about what's on it. Buffered on the phone
/// (UserDefaults) and sent in batches to public.app_screen_views (analysis.app_screen_view) when the app comes to the
/// front, or once 20 are waiting. Never shared anywhere else.
@MainActor
final class ScreenUsage {
    static let shared = ScreenUsage()
    private let key = "screenUsageBuffer"
    /// Open times per screen name, oldest first: a pushed page of the same kind (metric -> metric) appears before the one
    /// under it disappears, so each disappear closes the oldest open one and both visits keep their own time.
    private var open: [String: [Date]] = [:]
    private var sending = false

    private var buffer: [[String: Any]] {
        get { UserDefaults.standard.array(forKey: key) as? [[String: Any]] ?? [] }
        set { UserDefaults.standard.set(Array(newValue.suffix(500)), forKey: key) }
    }

    func appeared(_ screen: String) {
        open[screen, default: []].append(Date())
        AppErrors.shared.showing(screen)
    }

    func disappeared(_ screen: String) {
        guard var opens = open[screen], !opens.isEmpty else { return }
        let t0 = opens.removeFirst()
        open[screen] = opens.isEmpty ? nil : opens
        let secs = Int(Date().timeIntervalSince(t0))
        guard secs >= 1 else { return }   // passed through on the way somewhere else
        buffer.append(["screen": screen, "at": ISO8601DateFormatter().string(from: t0), "seconds": secs])
        if buffer.count >= 20 { Task { await flush(Credentials.load()) } }
    }

    /// The app went to the background: the screens showing end there; they start again when it comes back.
    private var paused: [String] = []
    func background() {
        paused = open.flatMap { name, opens in Array(repeating: name, count: opens.count) }
        paused.forEach(disappeared)
    }
    func foreground(_ creds: Credentials) async {
        paused.forEach(appeared)
        paused = []
        await flush(creds)
        await AppErrors.shared.flush(creds)   // the errors go with the screen views (#1062)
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

/// A pushed page's usage name (#590): the route's kind only ("metric", "focus", "pair"), never the ids or content in it,
/// except a focus report's id so the report batch can tell which of the perspectives are read.
func usageKey<R>(_ route: R) -> String {
    if let r = route as? Route, case let .focus(f) = r { return "focus:\(f.id)" }
    // an enum case with a payload reflects as one child labelled with the case name; a bare case prints as its name
    return Mirror(reflecting: route).children.first?.label ?? String(describing: route)
}
