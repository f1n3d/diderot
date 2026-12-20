import Foundation
import Synchronization
import Testing
import WebKit
@testable import Diderot

/// Web views stay on the pages the app loads into them: a tapped link goes outside, frames load only where allowed,
/// formula and diagram islands reach nothing beyond their bundled files, and the web layout takes images from elsewhere
/// only when allowed.
struct WebNavigationLimitTests {
    private let server = URL(string: "https://wiki.example.com")!

    @Test func decidesWhereAWebViewMayGo() {
        func decide(_ url: String, reach: WebNavigationLimit.Reach = .page, frames: Bool = false, mainFrame: Bool? = true,
                    linkTap: Bool = false) -> WebNavigationLimit.Decision {
            WebNavigationLimit.decision(for: URL(string: url)!, home: server, reach: reach, frames: frames, mainFrame: mainFrame,
                                        linkTap: linkTap)
        }
        // Its own page, also at an anchor; nowhere else, and a tapped link goes outside.
        #expect(decide("https://wiki.example.com/") == .allow)
        #expect(decide("https://wiki.example.com#top") == .allow)
        #expect(decide("https://wiki.example.com/p/abc") == .cancel)
        #expect(decide("https://evil.example.com/") == .cancel)
        #expect(decide("https://evil.example.com/", linkTap: true) == .openOutside)
        // The web editor: the server's pages, not another scheme or port.
        #expect(decide("https://wiki.example.com/p/abc", reach: .origin) == .allow)
        #expect(decide("https://WIKI.example.com:443/p/abc", reach: .origin) == .allow)
        #expect(decide("http://wiki.example.com/p/abc", reach: .origin) == .cancel)
        #expect(decide("https://wiki.example.com:8443/", reach: .origin, linkTap: true) == .openOutside)
        // A sign-in: any web page, nothing else; a tapped link to another app goes outside.
        #expect(decide("https://github.com/login/oauth/authorize?client_id=x", reach: .web) == .allow)
        #expect(decide("http://gitlab.local/oauth/authorize", reach: .web) == .allow)
        #expect(decide("about:blank", reach: .web) == .cancel)
        #expect(decide("data:text/html,<p>x</p>", reach: .web) == .cancel)
        #expect(decide("mailto:help@example.com", reach: .web, linkTap: true) == .openOutside)
        // Frames only where allowed; a new window goes outside.
        #expect(decide("https://www.youtube-nocookie.com/embed/x", mainFrame: false) == .cancel)
        #expect(decide("https://www.youtube-nocookie.com/embed/x", frames: true, mainFrame: false) == .allow)
        #expect(decide("https://example.com/", mainFrame: nil) == .openOutside)
        // The app's own links go nowhere, tapped or as a new window: handed outside, the web layout's opened a comment or
        // another block's atom sheet (review V30).
        #expect(decide("docmost-atom://edit?block=path:0&type=integrationMention&index=0", linkTap: true) == .cancel)
        #expect(decide("docmost-comment://c1", mainFrame: nil) == .cancel)
        #expect(decide("diderot://open?url=https%3A%2F%2Fother.example.com", reach: .web, linkTap: true) == .cancel)
    }

    /// WebKit asks before it loads: a frame, or a script leaving the page, never sends a request.
    @Test func framesAndNavigationsAwayDontLoad() async throws {
        let home = URL(string: "diderot-test://home/")!
        func requests(frames: Bool) async throws -> [String] {
            let log = RequestLog()
            var configuration = WebPage.Configuration()
            configuration.urlSchemeHandlers[URLScheme("diderot-test")!] = log
            let page = WebPage(configuration: configuration, navigationDecider: WebNavigationLimit(home: home, frames: frames))
            for try await _ in page.load(html: "<iframe src='diderot-test://frame/'></iframe>", baseURL: home) {}
            _ = try await page.callJavaScript("location.href = 'diderot-test://away/'; return true")
            try await Task.sleep(for: .seconds(1))
            return log.urls.withLock { $0.map(\.absoluteString) }
        }
        #expect(try await requests(frames: false).isEmpty)
        #expect(try await requests(frames: true) == ["diderot-test://frame/"])
    }

    /// The web client opens links with `window.open`, which WebKit drops in these web views: the limit hands them
    /// outside instead, resolved against the page.
    @Test func windowOpenGoesOutside() async throws {
        let limit = WebNavigationLimit(home: server, reach: .origin, frames: true)
        var opened: [URL] = []
        limit.openOutside = { opened.append($0) }
        var configuration = WebPage.Configuration()
        limit.catchesWindowOpen(in: &configuration)
        let page = WebPage(configuration: configuration, navigationDecider: limit)
        for try await _ in page.load(html: "<p></p>", baseURL: server) {}
        _ = try await page.callJavaScript("window.open('/p/abc', '_blank', 'noopener,noreferrer'); return true")
        await until { !opened.isEmpty }
        #expect(opened == [URL(string: "https://wiki.example.com/p/abc")!])
    }

    /// Under their content security policy, the islands still render (bundled script, styles and fonts), but
    /// neither a request nor an image reaches anywhere else; without it, the same script would. One page for all: on
    /// GitHub's runners a page's web process took up to 70 s to launch. The page without the policy goes last, so what
    /// it loads can't come from WebKit's cache for the islands after it.
    @Test func islandsReachNothingBeyondTheBundle() async throws {
        let reachOut = "fetch('diderot-test://fetch/').catch(() => {}); new Image().src = 'diderot-test://image/'; return true"
        let log = RequestLog()
        var configuration = WebPage.Configuration()
        configuration.urlSchemeHandlers[URLScheme("diderot-test")!] = log
        let page = WebPage(configuration: configuration)
        func requests(_ html: String, until rendered: String, expected: Int = 0) async throws -> [String] {
            log.urls.withLock { $0 = [] }
            for try await _ in page.load(html: html, baseURL: IslandHTML.baseURL) {}
            let done = await until(every: .milliseconds(100)) {
                (try? await page.callJavaScript("return \(rendered)")) as? Bool == true
            }
            #expect(done, "Not rendered: \(rendered)")
            _ = try await page.callJavaScript(reachOut)
            // The requests that go out are waited for; those that mustn't get a second to show up.
            await until { log.urls.withLock { $0.count } >= expected }
            try await Task.sleep(for: .seconds(1))
            return log.urls.withLock { $0.map(\.absoluteString).sorted() }
        }
        #expect(try await requests(IslandHTML.math("x^2", displayMode: true), until: "document.querySelector('.katex') !== null").isEmpty)
        #expect(try await requests(IslandHTML.mermaid("graph TD; A-->B"), until: "document.querySelector('#d svg') !== null").isEmpty)
        #expect(try await requests("<p></p>", until: "true", expected: 2) == ["diderot-test://fetch/", "diderot-test://image/"])
    }

    /// The web layout loads images from the server only, as the page does, unless Settings › "Load Content from Other
    /// Servers" is on: one from elsewhere loaded by itself and told that host who read the page (code review R14). Both
    /// in one page, each with images of its own, so none comes from WebKit's cache.
    @Test func webLayoutTakesImagesFromElsewhereOnlyWhenAllowed() async throws {
        let home = URL(string: "diderot-test://home/")!
        let log = RequestLog()
        var configuration = WebPage.Configuration()
        configuration.urlSchemeHandlers[URLScheme("diderot-test")!] = log
        let page = WebPage(configuration: configuration)
        func requests(loadsOtherServers: Bool) async throws -> [String] {
            log.urls.withLock { $0 = [] }
            let name = loadsOtherServers ? "allowed" : "blocked"
            let body = "<img src='diderot-test://home/\(name).png'><img src='diderot-test://elsewhere/\(name).png'>"
            let html = WebLayoutView.wrap(body, title: "Page", loadsOtherServers: loadsOtherServers,
                                          accent: AppTheme.sage.accentHex)
            for try await _ in page.load(html: html, baseURL: home) {}
            // The requests that go out are waited for; those that mustn't get a second to show up.
            let expected = loadsOtherServers ? 2 : 1
            await until { log.urls.withLock { $0.count } >= expected }
            try await Task.sleep(for: .seconds(1))
            return log.urls.withLock { $0.map(\.absoluteString).sorted() }
        }
        #expect(try await requests(loadsOtherServers: false) == ["diderot-test://home/blocked.png"])
        #expect(try await requests(loadsOtherServers: true) == ["diderot-test://elsewhere/allowed.png", "diderot-test://home/allowed.png"])
    }
}

/// Answers every request with an empty page and remembers its URL.
private nonisolated final class RequestLog: URLSchemeHandler, Sendable {
    let urls = Mutex<[URL]>([])

    func reply(for request: URLRequest) -> AsyncThrowingStream<URLSchemeTaskResult, any Error> {
        let url = request.url ?? URL(string: "diderot-test://unknown/")!
        urls.withLock { $0.append(url) }
        return AsyncThrowingStream { continuation in
            continuation.yield(.response(URLResponse(url: url, mimeType: "text/html", expectedContentLength: 0, textEncodingName: "utf-8")))
            continuation.finish()
        }
    }
}
