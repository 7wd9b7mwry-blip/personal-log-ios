import SwiftUI
import WebKit

/// More > Tools: small helpers that do one thing. A new one is a MorePage case + a row here.
struct ToolsView: View {
    private struct Tool { let page: MorePage; let what: String }
    private let tools = [
        Tool(page: .find, what: "Where a lost item is: its tag, your steps, or the camera"),
        Tool(page: .cups, what: "Point the camera at a cup shuffle and it says which cup has the ball"),
    ]

    var body: some View {
        List(tools, id: \.page) { t in
            NavigationLink(value: t.page) {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(t.page.label.0)
                        Text(t.what).font(.footnote).foregroundStyle(.secondary)
                    }
                } icon: { Image(systemName: t.page.label.1) }
            }
        }
        .navigationTitle("Tools")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// The cup shuffle tracker: a web page (cup_tracker.html) that reads the camera on the phone. The newest version comes
/// from the database (app_tool_page) and is kept on the phone, so it opens at once and works without a connection; the
/// app's own copy is the fallback. Each game's video is saved for improving it (ToolClips).
struct CupTrackerView: View {
    @EnvironmentObject var store: Store
    @State private var html = ToolPage.stored("cup_tracker")

    var body: some View {
        Group {
            if let html {
                ToolWebView(html: html, tool: "cup_tracker", creds: store.creds).ignoresSafeArea(edges: .bottom)
            } else {
                ContentUnavailableView("The tracker is missing from this build", systemImage: "cup.and.saucer")
            }
        }
        .navigationTitle("Cup tracker")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
        .task {
            ToolClips.shared.send(store.creds)   // recordings an earlier visit couldn't send
            await ToolPage.refresh("cup_tracker", store.creds)   // for the next opening: never swapped mid-game
        }
    }
}

/// A tool's web page: the newest one fetched, else the app's copy.
enum ToolPage {
    private static func file(_ name: String) -> URL {
        URL.applicationSupportDirectory.appendingPathComponent("tool_\(name).html")
    }
    private static func key(_ name: String) -> String { "toolPage.\(name).version" }
    private static var build: String { Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "" }

    static func stored(_ name: String) -> String? {
        if UserDefaults.standard.string(forKey: key(name)) != nil, let s = try? String(contentsOf: file(name), encoding: .utf8) { return s }
        guard let u = Bundle.main.url(forResource: name, withExtension: "html") else { return nil }
        return try? String(contentsOf: u, encoding: .utf8)
    }

    static func refresh(_ name: String, _ creds: Credentials) async {
        var body: [String: Any] = ["p_name": name]
        if let v = UserDefaults.standard.string(forKey: key(name)) { body["p_version"] = v }
        guard let d = try? await API(creds: creds).rpc("app_tool_page", json: body),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let version = o["version"] as? String, let html = o["html"] as? String else { return }
        try? FileManager.default.createDirectory(at: .applicationSupportDirectory, withIntermediateDirectories: true)
        guard let bytes = html.data(using: .utf8) else { return }
        bytes.writeUnbacked(to: file(name))   // downloaded again (#3805)
        guard FileManager.default.fileExists(atPath: file(name).path) else { return }
        UserDefaults.standard.set(version, forKey: key(name))
    }
}

/// Runs a tool's page with the camera (never the microphone). The page can do one thing in the app: hand over a
/// recording. It can't open other pages.
struct ToolWebView: UIViewRepresentable {
    let html: String
    let tool: String
    let creds: Credentials
    static let origin = URL(string: "https://tools.personallog.invalid/")!   // the camera needs a secure origin
    /// (#3805) The page holds the camera and is swapped live from the database, so it may load nothing from outside:
    /// every http(s) / ws(s) request is blocked (fetch, XHR, WebSocket, script / img src), like VentureWebBuild (#2870).
    /// Separate rules per scheme: WebKit's url-filter syntax has no '|' alternation, so one combined filter fails to compile.
    private static let blockExternalRules = """
    [{"trigger":{"url-filter":"^https?://"},"action":{"type":"block"}},
     {"trigger":{"url-filter":"^wss?://"},"action":{"type":"block"}},
     {"trigger":{"url-filter":"^https://tools[.]personallog[.]invalid/"},"action":{"type":"ignore-previous-rules"}}]
    """

    /// What claude.ai gives the page (assets + db), answered by the app: the video's parts, then its details.
    private static let bridge = """
    window.PDB_APP = true;
    (() => {
      const app = m => window.webkit.messageHandlers.tool.postMessage(m);
      const b64 = b => new Promise((ok, no) => { const r = new FileReader(); r.onload = () => ok(r.result.split(',')[1] || ''); r.onerror = no; r.readAsDataURL(b); });
      window.claude = { use: async what => what === 'assets'
        ? { upload: async blob => { const id = 'c' + Date.now().toString(36) + Math.random().toString(36).slice(2, 6), size = 1500000;
              for (let i = 0; i * size < blob.size; i++) await app({ id, i, data: await b64(blob.slice(i * size, (i + 1) * size)) });
              return { id }; } }
        : { doc: () => ({ set: async o => { await app({ id: o.asset, meta: o }); } }) } };
    })();
    """

    func makeCoordinator() -> Coordinator { Coordinator(tool, creds) }

    func makeUIView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.allowsInlineMediaPlayback = true
        cfg.mediaTypesRequiringUserActionForPlayback = []
        cfg.userContentController.addUserScript(WKUserScript(source: Self.bridge, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        cfg.userContentController.addScriptMessageHandler(context.coordinator, contentWorld: .page, name: "tool")
        let v = WKWebView(frame: .zero, configuration: cfg)
        v.navigationDelegate = context.coordinator
        v.uiDelegate = context.coordinator
        v.scrollView.isScrollEnabled = false
        v.isOpaque = false
        v.backgroundColor = .black
        let html = html
        WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "tool-page-block-external",
                                                                encodedContentRuleList: Self.blockExternalRules) { list, _ in
            guard let list else {   // fail closed: never run the camera page without the outbound block
                v.loadHTMLString("<body style=\"font-family:-apple-system;padding:24px;color:#aaa\">The tool couldn't start safely.</body>", baseURL: nil)
                return
            }
            v.configuration.userContentController.add(list)
            v.loadHTMLString(html, baseURL: Self.origin)
        }
        return v
    }

    func updateUIView(_ v: WKWebView, context: Context) {}

    /// Leaving mid-game: stop the camera at once, and keep the page a few seconds so the recording gets handed over.
    static func dismantleUIView(_ v: WKWebView, coordinator: Coordinator) {
        v.evaluateJavaScript("window.toolStop && toolStop()")
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) {
            v.configuration.userContentController.removeAllScriptMessageHandlers()   // else page and handler hold each other
            _ = coordinator
        }
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandlerWithReply {
        let tool: String
        let creds: Credentials
        init(_ tool: String, _ creds: Credentials) { self.tool = tool; self.creds = creds }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            let u = navigationAction.request.url
            decisionHandler(u?.host == ToolWebView.origin.host || u?.scheme == "about" ? .allow : .cancel)
        }

        func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                     initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
                     decisionHandler: @escaping (WKPermissionDecision) -> Void) {
            decisionHandler(frame.isMainFrame && type == .camera && origin.host == ToolWebView.origin.host ? .grant : .deny)
        }

        func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage,
                                   replyHandler: @escaping (Any?, String?) -> Void) {
            guard message.frameInfo.isMainFrame, let m = message.body as? [String: Any], let id = m["id"] as? String,
                  id.range(of: "^[a-z0-9]{4,40}$", options: .regularExpression) != nil else { replyHandler(nil, "not understood"); return }
            do {
                if let i = m["i"] as? Int, let s = m["data"] as? String, (0..<60).contains(i) {
                    try ToolClips.shared.part(id, i, s)
                } else if let meta = m["meta"] as? [String: Any] {
                    try ToolClips.shared.finish(id, tool: tool, meta: meta)
                    ToolClips.shared.send(creds)
                }
                replyHandler(true, nil)
            } catch { replyHandler(nil, "the phone couldn't store it") }
        }
    }
}

/// A tool's recordings: on the phone first (one folder each), then sent in parts to the database, where the PC picks
/// them up; the phone's copy goes once every part is stored. Unsent ones go the next time the tool is opened.
@MainActor
final class ToolClips {
    static let shared = ToolClips()
    private var sending = false
    private let root = URL.applicationSupportDirectory.appendingPathComponent("tool_clips")
    private var unbacked = false

    func part(_ id: String, _ i: Int, _ base64: String) throws {
        let dir = root.appendingPathComponent(id)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if !unbacked {   // (#3805) camera videos (bystanders) stay out of iCloud / the PC's iPhone backup: the folder flag covers its contents
            var u = root
            var v = URLResourceValues()
            v.isExcludedFromBackup = true
            unbacked = (try? u.setResourceValues(v)) != nil
        }
        try base64.write(to: dir.appendingPathComponent("\(i).part"), atomically: true, encoding: .utf8)
    }

    func finish(_ id: String, tool: String, meta: [String: Any]) throws {
        let d = try JSONSerialization.data(withJSONObject: ["tool": tool, "meta": meta])
        try d.write(to: root.appendingPathComponent(id).appendingPathComponent("clip.json"), options: .atomic)
    }

    func send(_ creds: Credentials) {
        guard !sending, creds.isComplete else { return }
        sending = true
        Task { await sendAll(creds); sending = false }
    }

    private func sendAll(_ creds: Credentials) async {
        let fm = FileManager.default
        for dir in (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.creationDateKey])) ?? [] {
            guard let d = try? Data(contentsOf: dir.appendingPathComponent("clip.json")),
                  let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any], let meta = o["meta"] as? [String: Any] else {
                // parts without their details: a page closed halfway; dropped after a day
                if let made = try? dir.resourceValues(forKeys: [.creationDateKey]).creationDate, made < Date().addingTimeInterval(-86400) { try? fm.removeItem(at: dir) }
                continue
            }
            let n = ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.hasSuffix(".part") }.count
            var stored = 0
            for i in 0..<n {
                guard let s = try? String(contentsOf: dir.appendingPathComponent("\(i).part"), encoding: .utf8) else { break }
                let body: [String: Any] = ["p_id": dir.lastPathComponent, "p_tool": o["tool"] ?? "", "p_i": i, "p_parts": n, "p_data": s,
                                           "p_mime": meta["type"] ?? NSNull(), "p_size": meta["size"] ?? NSNull(), "p_meta": meta]
                guard let r = try? await API(creds: creds).rpc("app_tool_clip", json: body, timeout: 90, ignoreTransientTimeout: true),
                      let a = try? JSONSerialization.jsonObject(with: r) as? [String: Any] else { return }
                guard let k = a["stored"] as? Int else {
                    // (#3805) the database's clip space is full: say so (app_error) instead of silently keeping them here
                    if a["full"] as? Bool == true {
                        let waiting = ((try? fm.contentsOfDirectory(atPath: root.path)) ?? []).count
                        AppErrors.shared.record("tool_clips_full", rpc: "app_tool_clip",
                                                message: "\(o["tool"] ?? "") recordings not sent: the clip space is full (\(waiting) waiting on the phone)")
                    }
                    return
                }
                stored = k
            }
            if n > 0 && stored == n { try? fm.removeItem(at: dir) }
        }
    }
}
