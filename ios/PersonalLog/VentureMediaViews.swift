import SwiftUI
import AVKit
import WebKit

/// What an MVP looks like right now, on its idea page (the user, 2026-12-18: "we should see screenshots, video, etc
/// at least", and use it in the app where it can run). venture.media via app_venture_line 'media' (thumbnails) and
/// app_venture_media (one capture's bytes): screenshots, a walkthrough video, and a self-contained web build the app
/// runs in a private web view.
struct VentureMediaSection: View {
    let items: [[String: Any]]
    let stage: String

    var body: some View {
        if !items.isEmpty || stage == "mvp" {
            Section {
                if items.isEmpty {
                    Text("No captures yet: the next prototype shift adds screenshots and a video.")
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                    if let web = items.first(where: { ($0["kind"] as? String) == "web" }), let id = Hunt.int(web["id"]) {
                        NavigationLink { VentureMediaView(id: id, kind: "web", caption: web["caption"] as? String) } label: {
                            Label("Try it in the app", systemImage: "hand.tap").font(.callout.bold())
                        }
                    }
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 10) {
                            ForEach(Array(items.enumerated()), id: \.offset) { _, m in tile(m) }
                        }
                        .padding(.vertical, 4)
                    }
                    if let c = items.first?["commit"] as? String, !c.isEmpty {
                        Text("Shows commit " + c).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    }
                    if let at = Hunt.ago(items.first?["created_at"]) {
                        Text("Captured " + at).font(.caption2).foregroundStyle(.secondary)
                    }
                }
            } header: { Text("What it looks like") }
        }
    }

    @ViewBuilder private func tile(_ m: [String: Any]) -> some View {
        let kind = m["kind"] as? String ?? "image"
        let id = Hunt.int(m["id"]) ?? 0
        NavigationLink { VentureMediaView(id: id, kind: kind, caption: m["caption"] as? String) } label: {
            VStack(alignment: .leading, spacing: 4) {
                ZStack {
                    if let s = m["thumb"] as? String, let d = Data(base64Encoded: s, options: .ignoreUnknownCharacters),
                       let img = UIImage(data: d) {
                        Image(uiImage: img).resizable().scaledToFill()
                    } else {
                        Color.secondary.opacity(0.15)
                    }
                    if kind == "video" {
                        Image(systemName: "play.circle.fill").font(.largeTitle).foregroundStyle(.white).shadow(radius: 3)
                    } else if kind == "web" {
                        Image(systemName: "hand.tap.fill").font(.title).foregroundStyle(.white).shadow(radius: 3)
                    }
                }
                .frame(width: 120, height: 160).clipShape(RoundedRectangle(cornerRadius: 8))
                Text(m["caption"] as? String ?? Hunt.cap(kind)).font(.caption2).lineLimit(2).frame(width: 120, alignment: .leading)
                    .foregroundStyle(.primary)
            }
        }
        .buttonStyle(.plain)
    }
}

/// One capture full size: a picture (pinch to zoom), the video, or the web build to use.
struct VentureMediaView: View {
    @EnvironmentObject var store: Store
    let id: Int
    let kind: String
    let caption: String?
    @State private var image: UIImage?
    @State private var player: AVPlayer?
    @State private var html: String?
    @State private var error: String?
    @State private var zoom: CGFloat = 1

    var body: some View {
        Group {
            if let error {
                Text(error).foregroundStyle(.red).padding()
            } else if let image {
                ScrollView([.horizontal, .vertical]) {
                    Image(uiImage: image).resizable().scaledToFit()
                        .frame(width: UIScreen.main.bounds.width * zoom)
                }
                .gesture(MagnificationGesture().onChanged { zoom = min(max($0, 1), 5) })
            } else if let player {
                VideoPlayer(player: player).onAppear { player.play() }
            } else if let html {
                VentureWebBuild(html: html)
            } else {
                ProgressView()
            }
        }
        .navigationTitle(caption ?? Hunt.cap(kind))
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .onDisappear { player?.pause() }
    }

    private func load() async {
        do {
            let r = try await Ven.call("app_venture_media", ["id": id], store.creds) as? [String: Any] ?? [:]
            guard let s = r["data"] as? String, let d = Data(base64Encoded: s, options: .ignoreUnknownCharacters) else {
                error = "Nothing stored for this capture"; return
            }
            switch r["kind"] as? String ?? kind {
            case "video":
                let url = FileManager.default.temporaryDirectory.appendingPathComponent("venture-media-\(id).mp4")
                try d.write(to: url, options: .atomic)
                player = AVPlayer(url: url)
            case "web":
                html = String(data: d, encoding: .utf8) ?? ""
            default:
                image = UIImage(data: d)
                if image == nil { error = "Couldn't read the picture" }
            }
        } catch { self.error = APIError.describe(error) }
    }
}

/// The MVP's single-file web build, run on the phone: its own non-persistent store, offline-only (no outbound
/// network requests or external navigation, #2870), nothing published.
struct VentureWebBuild: UIViewRepresentable {
    let html: String

    // One rule per scheme: WebKit's url-filter syntax has no '|' alternation, so a combined filter never compiles.
    private static let blockExternalRules = """
    [{"trigger":{"url-filter":"^https?://"},"action":{"type":"block"}},
     {"trigger":{"url-filter":"^wss?://"},"action":{"type":"block"}}]
    """

    private static let fallbackCSP =
        "<meta http-equiv=\"Content-Security-Policy\" content=\"default-src 'none'; script-src 'unsafe-inline'; " +
        "style-src 'unsafe-inline'; img-src data: blob:; font-src data:; connect-src 'none'; form-action 'none'; " +
        "frame-src 'none';\">"

    private static let sandboxErrorHTML =
        "<!doctype html><meta name=\"viewport\" content=\"width=device-width,initial-scale=1\">" +
        "<body style=\"font-family:-apple-system;padding:24px;color:#555\">" +
        "<p>Could not initialize the offline sandbox for this preview.</p></body>"

    private static func sandboxedHTML(_ raw: String) -> String {
        // Always inject the strict fallback CSP (#2870): multiple CSPs intersect, so an MVP's own
        // permissive policy or comment containing "Content-Security-Policy" can never loosen it.
        if let r = raw.range(of: "<head[^>]*>", options: [.regularExpression, .caseInsensitive]) {
            var s = raw
            s.insert(contentsOf: "\n" + fallbackCSP + "\n", at: r.upperBound)
            return s
        }
        return fallbackCSP + "\n" + raw
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = context.coordinator
        let safeHTML = Self.sandboxedHTML(html)
        WKContentRuleListStore.default().compileContentRuleList(
            forIdentifier: "venture-web-block-external",
            encodedContentRuleList: Self.blockExternalRules
        ) { list, _ in
            guard let list else {
                // Fail closed (#2870): never load untrusted MVP HTML without the outbound-block rule list.
                web.loadHTMLString(Self.sandboxErrorHTML, baseURL: nil)
                return
            }
            web.configuration.userContentController.add(list)
            web.loadHTMLString(safeHTML, baseURL: nil)
        }
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate {
        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard let url = navigationAction.request.url else {
                decisionHandler(.allow)
                return
            }
            let scheme = url.scheme?.lowercased() ?? ""
            if ["about", "data", "blob"].contains(scheme) {
                decisionHandler(.allow)
                return
            }
            if navigationAction.navigationType == .linkActivated && scheme == "https" {
                UIApplication.shared.open(url)
            }
            decisionHandler(.cancel)
        }
    }
}
