import SwiftUI
import WebKit

/// The interactive home map: Home Assistant's own map page (map.html, a copy of home_assistant/www/map.html) in app
/// mode (window.PDB_APP: it fetches nothing), fed from the database (public.app_home_map: the logger's map.json every
/// 5 s and the floor plan), so it works away from home too. Pan, pinch / double-tap to zoom, tap a person, item, tag
/// or sensor for what's known about it, chips to show / hide kinds.
final class MapFeed: ObservableObject {
    private final class Ref { weak var web: WKWebView?; init(_ w: WKWebView) { web = w } }
    private var webs: [Ref] = []   // the pinned map and the full-screen one share the feed
    private var plan: String?
    private var last: String?
    @Published var at: Date?

    func attach(_ web: WKWebView) { webs = webs.filter { $0.web != nil } + [Ref(web)] }

    /// the page's data; the plan (a data URL) once, then sent along each time
    func feed(page: Any, plan planB64: String?) {
        if let p = planB64 {   // no line breaks: one inside the JavaScript string breaks the call
            plan = "data:image/png;base64," + p.components(separatedBy: .newlines).joined()
        }
        guard let d = try? JSONSerialization.data(withJSONObject: page), let json = String(data: d, encoding: .utf8) else { return }
        let planArg = plan.map { "\"\($0)\"" } ?? "null"
        last = "window.pdbFeed && pdbFeed(\(json), \(planArg));"
        for r in webs { if let w = r.web, !w.isLoading, let js = last { w.evaluateJavaScript(js) } }
    }

    func loaded(_ web: WKWebView) { if let js = last { web.evaluateJavaScript(js) } }
}

struct MapWebView: UIViewRepresentable {
    @ObservedObject var feed: MapFeed

    func makeCoordinator() -> Coordinator { Coordinator(feed) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.userContentController.addUserScript(WKUserScript(source: "window.PDB_APP = true;",
                                                                injectionTime: .atDocumentStart, forMainFrameOnly: true))
        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = context.coordinator
        web.scrollView.isScrollEnabled = false   // the page pans and zooms itself
        web.isOpaque = false
        web.backgroundColor = .clear
        feed.attach(web)
        if let url = Bundle.main.url(forResource: "map", withExtension: "html") {
            web.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        }
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate {
        let feed: MapFeed
        init(_ feed: MapFeed) { self.feed = feed }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { feed.loaded(webView) }
    }
}
