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

    /// #294: a page pushed over a screen ("More/resume" over "More") stops that screen's clock until it closes, so
    /// a menu isn't counted for the time spent on the pages opened from it. Open children per parent, and the
    /// parents waiting under them.
    private var children: [String: Int] = [:]
    private var covered: Set<String> = []
    /// Pages named on their own that open over another screen (More's pages: "Resume" over "More").
    private var under: [String: String] = [:]
    private func parent(_ screen: String) -> String? {
        under[screen] ?? screen.lastIndex(of: "/").map { String(screen[..<$0]) }
    }

    /// #294: iOS launching the app in the background (refresh, location, HealthKit) builds its screens too; nil until
    /// the first background / foreground, then the app's own phase.
    private var hidden: Bool?
    private var isHidden: Bool { hidden ?? (UIApplication.shared.applicationState == .background) }

    func appeared(_ screen: String, under owner: String? = nil) {
        if let owner { under[screen] = owner }
        AppErrors.shared.showing(screen)
        if isHidden { paused.append(screen); return }   // its clock starts when the app comes to the front
        if let p = parent(screen) {
            children[p, default: 0] += 1
            if stop(p) { covered.insert(p) }
        }
        if children[screen, default: 0] > 0 { covered.insert(screen) } else { start(screen) }   // back under its page
    }

    func disappeared(_ screen: String) {
        let wasOpen = stop(screen)
        if covered.remove(screen) == nil && !wasOpen {
            // closed before the app came to the front: never counted, nothing to undo
            if let i = paused.firstIndex(of: screen) { paused.remove(at: i) }
            return
        }
        if let p = parent(screen), let n = children[p] {
            children[p] = n > 1 ? n - 1 : nil
            if n <= 1, covered.remove(p) != nil { start(p) }   // its last page closed: the parent shows again
        }
    }

    /// One visit's clock: start / stop (records it) without the parent / page bookkeeping above.
    private func start(_ screen: String) { open[screen, default: []].append(Date()) }
    @discardableResult private func stop(_ screen: String) -> Bool {
        guard var opens = open[screen], !opens.isEmpty else { return false }
        let t0 = opens.removeFirst()
        open[screen] = opens.isEmpty ? nil : opens
        let secs = Int(Date().timeIntervalSince(t0))
        guard secs >= 1 else { return true }   // passed through on the way somewhere else
        buffer.append(["screen": screen, "at": ISO8601DateFormatter().string(from: t0), "seconds": secs])
        if buffer.count >= 20 { Task { await flush(Credentials.load()) } }
        return true
    }

    /// The app went to the background: the screens showing end there; they start again when it comes back.
    private var paused: [String] = []
    func background() {
        hidden = true
        // open ones first: closing a page restarts the parent under it, which then closes too
        let showing = open.flatMap { name, opens in Array(repeating: name, count: opens.count) } + covered.sorted()
        paused += showing   // += : screens built by a background launch are waiting here already
        showing.forEach(disappeared)
    }
    func foreground(_ creds: Credentials) async {
        hidden = false
        let resume = paused
        paused = []
        resume.forEach { appeared($0) }
        await flush(creds)
        await AppErrors.shared.flush(creds)   // the errors go with the screen views (#1062)
        await RPCTiming.shared.flush(creds)   // and the phone-side call times (#3532)
    }

    func flush(_ creds: Credentials) async {
        let batch = buffer
        guard !batch.isEmpty, !sending, creds.isComplete else { return }
        sending = true
        defer { sending = false }
        do {
            _ = try await API(creds: creds).rpc("app_screen_views", json: ["p": ["views": batch]])
            buffer = Array(buffer.dropFirst(batch.count))
        } catch APIError.http(let code, _) where code == 400 || code == 422 {
            // the server refused the batch's data (one bad row fails the insert): resending it would fail forever (#352)
            buffer = Array(buffer.dropFirst(batch.count))
        } catch {}
    }
}

extension View {
    /// Counts this screen's opens for usage tracking (name + time only). New top-level screens get one. `under`: the
    /// screen it opens over when its name doesn't say so (a More page), whose clock stops meanwhile (#294).
    func trackScreen(_ name: String, under owner: String? = nil) -> some View {
        onAppear { ScreenUsage.shared.appeared(name, under: owner) }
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
