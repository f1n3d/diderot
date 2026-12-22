import Foundation
import Synchronization
import Testing
import WebKit
@testable import Diderot

/// The web editor keeps page copies and the signed-in profile in a store per server, so signing out of one removes
/// exactly its data, also for a host without a public suffix (WebKit lists no records for those). A load that fails
/// says why instead of leaving the sheet empty.
struct WebEditorViewTests {
    private static let home = URL(string: "diderot-test://wiki/")!
    private static let pageURL = URL(string: "diderot-test://wiki/p/abc")!

    /// Offline, WebKit draws nothing: the load throws the reason for the sheet, and the page isn't asked for. "Try
    /// Again" in the same sheet: once the server answers, the editor opens on the page, its shell trimmed.
    @Test(.timeLimit(.minutes(1))) func aFailedLoadSaysWhyAndTryAgainOpens() async throws {
        let server = EditorServer()
        server.isOffline.withLock { $0 = true }
        let (page, home) = Self.editorPages(server)
        let error = await #expect(throws: (any Error).self) {
            try await WebEditorView.open(Self.pageURL, in: page, home: Self.home, in: home)
        }
        #expect((error as NSError?)?.domain == NSURLErrorDomain)
        #expect((error as NSError?)?.code == NSURLErrorNotConnectedToInternet)
        #expect(error?.userMessage == URLError(.notConnectedToInternet).localizedDescription)
        #expect(server.urls.withLock { $0 } == [Self.home])

        server.isOffline.withLock { $0 = false }
        try await WebEditorView.open(Self.pageURL, in: page, home: Self.home, in: home)
        #expect(page.url == Self.pageURL)
        #expect(try await page.callJavaScript("return document.getElementById('docmost-ios-style') !== null") as? Bool == true)
    }

    /// The web client reloads its home page when a request of it is stopped, as loading the page over it did: the editor
    /// stayed on the server's home page.
    @Test(.timeLimit(.minutes(1))) func theHomePageDoesntTakeThePagesPlace() async throws {
        let server = EditorServer()
        server.homeKeepsAsking.withLock { $0 = true }
        let (page, home) = Self.editorPages(server)
        try await WebEditorView.open(Self.pageURL, in: page, home: Self.home, in: home)
        #expect(page.url == Self.pageURL)
        #expect(try await page.callJavaScript("return document.getElementById('docmost-ios-style') !== null") as? Bool == true)
    }

    /// The editor's web page and the one for the server's home page, with one store as in the app.
    private static func editorPages(_ server: EditorServer) -> (page: WebPage, home: WebPage) {
        var configuration = WebPage.Configuration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.urlSchemeHandlers[URLScheme("diderot-test")!] = server
        return (WebPage(configuration: configuration), WebPage(configuration: configuration))
    }

    /// A server that sends the editor elsewhere (a sign-in in front of it): the editor's limit stops that load, which
    /// WebKit calls "Frame load interrupted". The sheet names the address and the way out instead.
    @Test func aRedirectElsewhereIsNamed() {
        let elsewhere = URL(string: "https://auth.example.com/login?next=%2F")!
        let stopped = NSError(domain: "WebKitErrorDomain", code: 102, userInfo: [
            NSURLErrorFailingURLErrorKey: elsewhere, NSLocalizedDescriptionKey: "Frame load interrupted",
        ])
        #expect(WebEditorView.reason(stopped) as? WebEditorView.RedirectedAway == .init(address: "https://auth.example.com"))
        #expect(WebEditorView.reason(stopped).userMessage.contains("https://auth.example.com"))
        // The server's own host on another port is another address: the port tells them apart.
        let otherPort = NSError(domain: "WebKitErrorDomain", code: 102, userInfo: [NSURLErrorFailingURLErrorKey: URL(string: "http://wiki.local:9000/login")!])
        #expect(WebEditorView.reason(otherPort) as? WebEditorView.RedirectedAway == .init(address: "http://wiki.local:9000"))
        // Any other failure keeps its own words.
        let offline = URLError(.notConnectedToInternet)
        #expect(WebEditorView.reason(offline) as? URLError == offline)
        let other = NSError(domain: "WebKitErrorDomain", code: 101, userInfo: [NSURLErrorFailingURLErrorKey: elsewhere])
        #expect(WebEditorView.reason(other) as NSError == other)
    }

    @Test func signingOutRemovesExactlyThatServersData() async throws {
        let defaults = Self.defaults("removal")
        let local = URL(string: "http://docmost.local:3000")!, wiki = URL(string: "https://wiki.example.com")!
        for url in [local, wiki] {
            #expect(try await storedValue(at: url, defaults: defaults, setting: "v") == "v")
        }

        await WebEditorStores.remove(for: local, defaults: defaults)
        #expect(try await storedValue(at: local, defaults: defaults) == nil)
        #expect(try await storedValue(at: wiki, defaults: defaults) == "v")

        await WebEditorStores.remove(for: wiki, defaults: defaults)
        #expect(try await storedValue(at: wiki, defaults: defaults) == nil)
    }

    /// Signing out removes a store's cookies also when this launch only read them, as each launch does to remove
    /// leftover auth cookies. Removing such a store took its files and left its cookies in memory until the app ended,
    /// where the next sign-in with that store got them.
    @Test func signingOutRemovesCookiesTheLaunchOnlyRead() async {
        let defaults = Self.defaults("cookies")
        // The first server gets the shared store, which the test above uses too.
        _ = WebEditorStores.identifier(for: URL(string: "https://first.example.com")!, defaults: defaults)
        let server = URL(string: "https://wiki.example.com")!
        let store = WebEditorStores.identifier(for: server, defaults: defaults)
        _ = WKWebsiteDataStore.default()
        let cookie = HTTPCookie(properties: [.name: "k", .value: "v", .domain: "wiki.example.com", .path: "/", .expires: Date.now.addingTimeInterval(86_400)])!
        await WKWebsiteDataStore(forIdentifier: store).httpCookieStore.setCookie(cookie)
        #expect(await cookieCount(in: store) == 1)

        await WebEditorStores.remove(for: server, defaults: defaults)
        #expect(await cookieCount(in: store) == 0)
        try? await WKWebsiteDataStore.remove(forIdentifier: store)
    }

    /// Each server keeps its store across launches; the address is compared as the sign-ins compare it.
    /// iPad windows share a server's store: its auth cookie goes with the last editor closed there, not with the first,
    /// while another window still saves a drawing with it.
    @Test func cookieGoesWithTheLastEditorOfAStore() {
        let store = UUID()
        WebEditorStores.editorOpened(store)
        WebEditorStores.editorOpened(store)
        #expect(!WebEditorStores.editorClosed(store))
        #expect(WebEditorStores.editorClosed(store))
        #expect(WebEditorStores.editorClosed(UUID()), "one never counted")
    }

    @Test func eachServerKeepsItsOwnStore() {
        let defaults = Self.defaults("identifiers")
        let a = WebEditorStores.identifier(for: URL(string: "https://a.example.com")!, defaults: defaults)
        let b = WebEditorStores.identifier(for: URL(string: "https://b.example.com")!, defaults: defaults)
        #expect(a != b)
        #expect(WebEditorStores.identifier(for: URL(string: "https://A.example.com/")!, defaults: defaults) == a)
    }

    private static func defaults(_ name: String) -> UserDefaults {
        let suite = "WebEditorViewTests.\(name)"
        UserDefaults().removePersistentDomain(forName: suite)
        return UserDefaults(suiteName: suite)!
    }

    /// Without holding the store: one held is in use, and WebKit doesn't remove it.
    private func cookieCount(in store: UUID) async -> Int {
        await WKWebsiteDataStore(forIdentifier: store).httpCookieStore.allCookies().count
    }

    /// Loads `url` with the server's store and returns its `localStorage` value, set first to `value` if given.
    private func storedValue(at url: URL, defaults: UserDefaults, setting value: String? = nil) async throws -> String? {
        var configuration = WebPage.Configuration()
        configuration.websiteDataStore = WKWebsiteDataStore(forIdentifier: WebEditorStores.identifier(for: url, defaults: defaults))
        let page = WebPage(configuration: configuration)
        for try await _ in page.load(html: "<p></p>", baseURL: url) {}
        if let value {
            _ = try await page.callJavaScript("localStorage.setItem('k', value)", arguments: ["value": value])
        }
        return try await page.callJavaScript("return localStorage.getItem('k')") as? String
    }
}

/// Stands in for a Docmost server: the home page caches the signed-in user and a page has the web client's shell once
/// one is cached, or every request fails as on a device that is offline. Remembers what was asked for.
private nonisolated final class EditorServer: URLSchemeHandler, Sendable {
    let isOffline = Mutex(false)
    /// Whether the home page has a request running, which gets no answer, and reloads when that is stopped.
    let homeKeepsAsking = Mutex(false)
    let urls = Mutex<[URL]>([])

    func reply(for request: URLRequest) -> AsyncThrowingStream<URLSchemeTaskResult, any Error> {
        let url = request.url ?? URL(string: "diderot-test://unknown/")!
        urls.withLock { $0.append(url) }
        let isOffline = isOffline.withLock { $0 }
        let asks = homeKeepsAsking.withLock { $0 } ? "fetch('/api/slow').catch(() => location.reload());" : ""
        return AsyncThrowingStream { continuation in
            guard !isOffline else { return continuation.finish(throwing: URLError(.notConnectedToInternet)) }
            if url.path == "/api/slow" { return }
            let html = url.path.hasPrefix("/p/")
                ? "<div id='root'></div><script>if (localStorage.getItem('currentUser')) { root.className = 'mantine-AppShell-main' }</script>"
                : "<script>\(asks) localStorage.setItem('currentUser', '{}')</script>"
            let data = Data(html.utf8)
            continuation.yield(.response(URLResponse(url: url, mimeType: "text/html", expectedContentLength: data.count, textEncodingName: "utf-8")))
            continuation.yield(.data(data))
            continuation.finish()
        }
    }
}
