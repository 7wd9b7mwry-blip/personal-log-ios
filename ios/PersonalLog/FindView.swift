import CryptoKit
import SwiftUI
import WebKit

/// The lost-item finder (tools/finder on the PC): retrace your steps and a live camera search. It is expensive (the
/// PC's GPU and 2.5 GB of RAM), so nothing runs until Start; the PC loads the models (about a minute), then its page
/// opens here. It stops itself after 10 idle minutes, or with Stop. Home Wi-Fi only (it is served from the PC).
struct FindView: View {
    var embedded = false   // pushed from More: the More stack's bar, not a second one
    @EnvironmentObject var store: Store
    @State private var state = FinderState()
    @State private var busy = false
    @State private var polling = false

    var body: some View {
        RootStack(embedded: embedded) {
            ZStack {
                Theme.page.ignoresSafeArea()
                if state.state == "ready", let url = state.url.flatMap(URL.init(string:)),
                   FinderWebView.isAllowedFinderURL(url) {
                    FinderWebView(url: url, fingerprint: state.fingerprint ?? "")
                } else {
                    ScrollView {
                        VStack(spacing: 14) {
                            FindTagsCard()   // where each tagged item was last heard (#148)
                            RetraceCard()
                            Card(title: "Find something", intro: "Search with the camera: the PC spots what you describe (and, if you add one, matches a photo) and buzzes when it sees it.") {
                                VStack(alignment: .leading, spacing: 10) {
                                    statusLine
                                    if state.active {
                                        Button(role: .destructive) { Task { await act("stop") } } label: {
                                            Label("Stop", systemImage: "stop.circle").frame(maxWidth: .infinity)
                                        }
                                        .buttonStyle(.bordered).disabled(busy)
                                    } else {
                                        Button { Task { await act("start") } } label: {
                                            Label("Start the finder", systemImage: "magnifyingglass.circle.fill").frame(maxWidth: .infinity)
                                        }
                                        .buttonStyle(.borderedProminent).tint(Theme.accent).disabled(busy)
                                    }
                                    Muted(text: "Runs on the PC's graphics card, so it only starts when you tap Start and stops itself after 10 minutes without use. Works on the home Wi-Fi.")
                                }
                            }
                        }
                        .reportPage(pdf: "Find")
                    }
                }
            }
            .navigationTitle("Find")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if state.state == "ready" {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Stop", role: .destructive) { Task { await act("stop") } }
                    }
                }
            }
            .task { await refresh(); if state.active { await poll() } }
        }
    }

    @ViewBuilder
    private var statusLine: some View {
        switch state.state {
        case "requested": HStack { ProgressView(); Muted(text: "Asking the PC to start it…") }
        case "starting": HStack { ProgressView(); Muted(text: (state.message ?? "Starting") + " (about a minute)…") }
        case "error": Muted(text: "It didn't start: \(state.message ?? "unknown error")")
        default: Muted(text: state.message.map { "Off (\($0))." } ?? "Off.")
        }
    }

    private func act(_ action: String) async {
        busy = true
        defer { busy = false }
        if let s = try? await store.finder(action) { state = s }
        if action == "start" { await poll() }
    }

    private func refresh() async {
        if let s = try? await store.finder(nil) { state = s }
    }

    /// Every 2 s while it is on its way up (or running, to notice it stopping), up to 4 minutes for the start.
    private func poll() async {
        guard !polling else { return }
        polling = true
        defer { polling = false }
        var waited = 0
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            await refresh()
            if !state.active { return }
            if state.state != "ready" {
                waited += 2
                if waited > 240 { state.message = "The PC didn't answer: is it on, with the HA logger running?"; return }
            }
        }
    }
}

struct RetraceResult: Decodable {
    struct Place: Decodable {
        let area: String
        let label: String
        let minutes: Double
        let arrivals: Int
        let first: Bool
        let why: [String]
    }
    struct Stop: Decodable {
        let name: String
        let start: String
        let end: String?
        let minutes: Double
    }
    @LossyOptionalArray var places: [Place]? = nil   // a malformed row is left out, not the result
    @LossyOptionalArray var away: [Stop]? = nil
    let tips: [String]?
    let error: String?
}

/// Retrace my steps (app_find_retrace): where I was since I last had it, ranked by where to look first, without
/// starting the PC's camera finder (works anywhere, in under a second).
struct RetraceCard: View {
    @EnvironmentObject var store: Store
    @State private var since = Date().addingTimeInterval(-3 * 3600)
    @State private var result: RetraceResult?
    @State private var loading = false
    @State private var failed: String?

    var body: some View {
        Card(title: "Retrace my steps", intro: "Where you were since you last had it: the rooms (room model), what you used there, and the places you stopped at while out. Look first at the top of the list.") {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Text("Had it").font(.system(size: 13)).foregroundStyle(Theme.muted)
                    ForEach([1, 3, 8, 24], id: \.self) { h in
                        Button("\(h) h") {
                            since = Date().addingTimeInterval(-Double(h) * 3600)
                            Task { await load() }
                        }
                        .buttonStyle(.bordered).controlSize(.small)
                    }
                    Text("ago").font(.system(size: 13)).foregroundStyle(Theme.muted)
                }
                DatePicker("Last had it", selection: $since, in: Date().addingTimeInterval(-14 * 86400)...Date(),
                           displayedComponents: [.date, .hourAndMinute])
                    .font(.system(size: 14))
                Button { Task { await load() } } label: {
                    Label("Retrace", systemImage: "figure.walk").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).tint(Theme.accent).disabled(loading)
                if loading { ProgressView().frame(maxWidth: .infinity) }
                if let failed { Muted(text: failed) }
                if let r = result { results(r) }
            }
        }
    }

    @ViewBuilder
    private func results(_ r: RetraceResult) -> some View {
        if let e = r.error {
            Muted(text: e)
        } else if (r.places ?? []).isEmpty && (r.away ?? []).isEmpty {
            Muted(text: "Nothing recorded in this window: the room model and the phone's places have no data for it.")
        } else {
            placesList(r.places ?? [])
            stopsList(r.away ?? [])
            ForEach(r.tips ?? [], id: \.self) { t in Muted(text: t) }
        }
    }

    @ViewBuilder
    private func placesList(_ places: [RetraceResult.Place]) -> some View {
        if !places.isEmpty {
            Text("Look here first").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text)
            ForEach(Array(places.enumerated()), id: \.offset) { i, p in
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(i + 1). \(p.label)").font(.system(size: 15, weight: .medium)).foregroundStyle(Theme.text)
                    Text(Self.placeLine(p)).font(.system(size: 13)).foregroundStyle(Theme.muted)
                }
            }
        }
    }

    @ViewBuilder
    private func stopsList(_ stops: [RetraceResult.Stop]) -> some View {
        if !stops.isEmpty {
            Text("While out").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text).padding(.top, 4)
            ForEach(Array(stops.enumerated()), id: \.offset) { _, s in
                Text(Self.stopLine(s)).font(.system(size: 14)).foregroundStyle(Theme.sub)
            }
        }
    }

    static func placeLine(_ p: RetraceResult.Place) -> String {
        var parts = ["\(Int(p.minutes)) min", p.arrivals == 1 ? "1 visit" : "\(p.arrivals) visits"]
        if p.first { parts.append("where you were then") }
        if !p.why.isEmpty { parts.append(p.why.joined(separator: ", ")) }
        return parts.joined(separator: " · ")
    }

    static func stopLine(_ s: RetraceResult.Stop) -> String {
        let f = DateFormatter()
        f.dateFormat = "EEE h:mm a"
        let start = parse(s.start).map { f.string(from: $0) } ?? ""
        let end = s.end.flatMap(parse).map { f.string(from: $0) } ?? "now"
        return "\(s.name): \(start) to \(end) (\(Int(s.minutes)) min)"
    }

    static func parse(_ t: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: t) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: t)
    }

    private func load() async {
        loading = true
        failed = nil
        defer { loading = false }
        do {
            result = try await store.findRetrace(since: since)
        } catch {
            failed = "Couldn't retrace: \(APIError.describe(error))"
        }
    }
}

struct FinderState: Decodable, Equatable {
    var state = "stopped"     // stopped | requested | starting | ready | error
    var url: String?
    var fingerprint: String?
    var message: String?
    var wanted: String?

    var active: Bool { ["requested", "starting", "ready"].contains(state) }
}

/// The finder's page, with camera-only permission on the pinned origin, non-persistent storage, strict origin
/// navigation lock, and strict SHA-256 certificate pinning (no CA fallback on mismatch; #2871).
struct FinderWebView: UIViewRepresentable {
    let url: URL
    let fingerprint: String

    /// Require HTTPS to a local LAN (RFC1918), Tailscale (CGNAT / .ts.net), .local, or loopback host.
    static func isAllowedFinderURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(), !host.isEmpty else { return false }
        if host == "localhost" || host == "127.0.0.1" || host.hasSuffix(".local") || host.hasSuffix(".ts.net") {
            return true
        }
        let parts = host.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4, parts.allSatisfy({ (0...255).contains($0) }) else { return false }
        if parts[0] == 10 { return true }
        if parts[0] == 192 && parts[1] == 168 { return true }
        if parts[0] == 172 && (16...31).contains(parts[1]) { return true }
        if parts[0] == 100 && (64...127).contains(parts[1]) { return true }   // Tailscale CGNAT
        return false
    }

    func makeUIView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .nonPersistent()
        cfg.allowsInlineMediaPlayback = true
        cfg.mediaTypesRequiringUserActionForPlayback = []
        let v = WKWebView(frame: .zero, configuration: cfg)
        v.navigationDelegate = context.coordinator
        v.uiDelegate = context.coordinator
        v.load(URLRequest(url: url))
        return v
    }

    func updateUIView(_ v: WKWebView, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(url: url, fingerprint: fingerprint.lowercased()) }

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        let allowedHost: String
        let allowedPort: Int
        let fingerprint: String

        init(url: URL, fingerprint: String) {
            self.allowedHost = (url.host ?? "").lowercased()
            self.allowedPort = url.port ?? 443
            self.fingerprint = fingerprint
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard let reqURL = navigationAction.request.url,
                  reqURL.scheme?.lowercased() == "https",
                  reqURL.host?.lowercased() == allowedHost,
                  (reqURL.port ?? 443) == allowedPort else {
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }

        func webView(_ webView: WKWebView, didReceive challenge: URLAuthenticationChallenge,
                     completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
            guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust else {
                completionHandler(.cancelAuthenticationChallenge, nil)
                return
            }
            guard challenge.protectionSpace.host.lowercased() == allowedHost,
                  challenge.protectionSpace.port == allowedPort,
                  !fingerprint.isEmpty,
                  let trust = challenge.protectionSpace.serverTrust,
                  let leaf = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first else {
                completionHandler(.cancelAuthenticationChallenge, nil)
                return
            }
            let der = SecCertificateCopyData(leaf) as Data
            let hex = SHA256.hash(data: der).map { String(format: "%02x", $0) }.joined()
            if hex == fingerprint {
                completionHandler(.useCredential, URLCredential(trust: trust))
            } else {
                completionHandler(.cancelAuthenticationChallenge, nil)
            }
        }

        /// Camera only, main frame only, matching HTTPS origin and port (never microphone or subframes; #2871).
        func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                     initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
                     decisionHandler: @escaping (WKPermissionDecision) -> Void) {
            let portOK = origin.port == allowedPort || (origin.port == 0 && allowedPort == 443)
            let ok = frame.isMainFrame
                && type == .camera
                && origin.protocol.lowercased() == "https"
                && origin.host.lowercased() == allowedHost
                && portOK
            decisionHandler(ok ? .grant : .deny)
        }
    }
}
