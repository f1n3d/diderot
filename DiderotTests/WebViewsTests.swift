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

    /// The diagram viewer stays on its page: its web view asks a limit that lets it go nowhere but there. It had no
    /// limit, and its web view went wherever its page led. Without a page loaded, as on GitHub's runners a page's web
    /// process took up to 70 s to launch: WebKit asks a navigation delegate by the method's Objective-C selector, and
    /// only if it has that; what the limit answers is `decision`'s, checked in `WebNavigationLimitTests`.
    @Test func diagramViewerStaysOnItsPage() {
        let viewer = WebViews.diagramViewer()
        #expect(viewer.view.navigationDelegate === viewer.limit)
        #expect(viewer.limit.responds(to: NSSelectorFromString("webView:decidePolicyForNavigationAction:decisionHandler:")))
        #expect(viewer.limit.reach == .page && !viewer.limit.frames)
        let away = WebNavigationLimit.decision(for: URL(string: "about:blank")!, home: IslandHTML.baseURL, reach: viewer.limit.reach,
                                               frames: viewer.limit.frames, mainFrame: true, linkTap: false)
        #expect(away == .cancel)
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

