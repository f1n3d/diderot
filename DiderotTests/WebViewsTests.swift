import Foundation
import Testing
import WebKit
@testable import Diderot

/// The app's web views by role (`WebViews`): the data they keep, the scripts they run and where they may go.
struct WebViewsTests {
    private let server = URL(string: "https://wiki.example.com")!

    /// The islands and the diagram viewer keep no website data, and the viewer's page runs no scripts.
    @Test func islandsKeepNothing() {
        #expect(!WebViews.islandStore.isPersistent)
        let viewer = WebViews.diagramViewer()
        #expect(!viewer.view.configuration.websiteDataStore.isPersistent)
        #expect(!viewer.view.configuration.defaultWebpagePreferences.allowsContentJavaScript)
    }

    /// The diagram viewer stays on its page: its web view asks the limit, which lets it go nowhere but there. It had no
    /// limit, and its web view went wherever its page led. Without a page loaded, as on GitHub's runners a page's web
    /// process took up to 70 s to launch: WebKit asks a navigation delegate by the method's Objective-C selector, and
    /// only if it has that.
    @Test func diagramViewerStaysOnItsPage() async {
        let viewer = WebViews.diagramViewer()
        #expect(viewer.view.navigationDelegate === viewer.limit)
        #expect(viewer.limit.responds(to: NSSelectorFromString("webView:decidePolicyForNavigationAction:decisionHandler:")))
        #expect(await viewer.limit.webView(viewer.view, decidePolicyFor: MainFrameNavigation(to: IslandHTML.baseURL)) == .allow)
        #expect(await viewer.limit.webView(viewer.view, decidePolicyFor: MainFrameNavigation(to: URL(string: "about:blank")!)) == .cancel)
    }

    /// Signed-in views keep nothing but the web editor's IndexedDB; connecting an integration passes other services'
    /// sign-in pages with their frames, the web layout stays on the page's.
    @Test func rolesSetTheirLimits() {
        let connect = WebViews.integrationConnect(server: server)
        #expect(connect.limit.reach == .web && connect.limit.frames)
        #expect(!connect.dataStore.isPersistent)
        let layout = WebViews.webLayout(server: server)
        #expect(layout.limit.reach == .page && layout.limit.frames)
        #expect(!layout.dataStore.isPersistent)
        #expect(!WebViews.browserSignIn().dataStore.isPersistent)
    }
}

/// A navigation of a web view's main frame to `url`, not a tapped link, as WebKit hands it to the navigation delegate.
private final class MainFrameNavigation: WKNavigationAction {
    private let url: URL

    init(to url: URL) {
        self.url = url
        super.init()
    }

    override var request: URLRequest { URLRequest(url: url) }
    override var navigationType: WKNavigationType { .other }
    override var targetFrame: WKFrameInfo? { MainFrame() }

    private final class MainFrame: WKFrameInfo {
        override var isMainFrame: Bool { true }
    }
}
