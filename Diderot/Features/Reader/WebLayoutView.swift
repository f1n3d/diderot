import SwiftUI
import WebKit

/// Fallback "Web Layout": `pages/info format: html` in a WebView. API images and attachments load via the `authToken`
/// cookie in a non-persistent data store. Links open as on the page, embeds play as on the web.
struct WebLayoutView: View {
    let html: String
    let title: String
    let serverURL: URL
    let token: String?
    @State private var dataStore: WKWebsiteDataStore
    @State private var limit: WebNavigationLimit
    @State private var page: WebPage
    @State private var isReady = false
    @Environment(\.openURL) private var openURL
    @AppStorage(AppTheme.key) private var theme = AppTheme.sage

    init(html: String, title: String, serverURL: URL, token: String?) {
        self.html = html
        self.title = title
        self.serverURL = serverURL
        self.token = token
        let layout = WebViews.webLayout(server: serverURL)
        self._dataStore = State(initialValue: layout.dataStore)
        self._limit = State(initialValue: layout.limit)
        self._page = State(initialValue: layout.page)
    }

    var body: some View {
        WebView(page)
            .opacity(isReady ? 1 : 0)
            .overlay {
                if !isReady { ProgressView() }
            }
            .task(id: html) {
                limit.openOutside = { [openURL] in openURL($0) }
                await installCookie()
                let loadsOtherServers = UserDefaults.standard.bool(forKey: RenderContext.loadsOtherServersKey)
                page.load(html: Self.wrap(html, title: title, loadsOtherServers: loadsOtherServers, accent: theme.accentHex),
                          baseURL: serverURL)
                isReady = true
            }
    }

    private func installCookie() async {
        guard let cookie = HTTPCookie.docmostAuth(token: token, serverURL: serverURL) else { return }
        await dataStore.httpCookieStore.setCookie(cookie)
    }

    /// Minimal stylesheet so the exported HTML is readable and follows the system appearance.
    static func wrap(_ body: String, title: String, loadsOtherServers: Bool,
                     accent: (light: String, dark: String)) -> String {
        let escapedTitle = title
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
        // script-src 'none': page scripts can't run signed in on the server's origin; cross-origin embeds keep theirs.
        // Images and media come from the server only, as on the page, unless Settings › "Load Content from Other
        // Servers" is on (`RenderContext.loadsByItself`): from elsewhere, they told that host who read the page and when.
        let media = loadsOtherServers ? "" : "; img-src 'self' data: blob:; media-src 'self' data: blob:"
        return """
        <!doctype html>
        <html>
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <meta http-equiv="Content-Security-Policy" content="script-src 'none'\(media)">
        <meta name="color-scheme" content="light dark">
        <style>
          :root { color-scheme: light dark; --accent: \(accent.light); }
          @media (prefers-color-scheme: dark) { :root { --accent: \(accent.dark); } }
          body { font: -apple-system-body; font-family: -apple-system, system-ui; line-height: 1.5;
                 margin: 16px; max-width: 760px; word-wrap: break-word; }
          img, video, iframe { max-width: 100%; height: auto; }
          pre { overflow-x: auto; padding: 12px; background: rgba(127,127,127,0.12); border-radius: 8px; }
          code { font-family: ui-monospace, Menlo, monospace; font-size: 0.92em; }
          blockquote { border-left: 3px solid color-mix(in srgb, var(--accent) 60%, transparent); margin: 0; padding-left: 12px; }
          table { border-collapse: collapse; } td, th { border: 1px solid rgba(127,127,127,0.4); padding: 6px 8px; }
          [data-type="callout"] { padding: 12px; border-radius: 10px; background: color-mix(in srgb, var(--accent) 12%, transparent); }
          a { color: var(--accent); }
        </style>
        </head>
        <body><h1>\(escapedTitle)</h1>\(body)</body>
        </html>
        """
    }
}
