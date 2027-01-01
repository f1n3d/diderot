import SwiftUI
import DocmostKit

/// What block views need to render: server URL for relative links and media, their requests (`send`, `perform`),
/// media loader, token for media cookies, current page.
struct RenderContext: Sendable {
    let baseURL: URL?
    let mediaLoader: MediaLoader?
    let token: String?
    let pageId: String?
    /// The page's space, for the page lists that search it (Docmost 0.98.1's "Recently updated").
    let spaceId: String?
    private let requests: Requests?

    /// Where block views' requests go: through the session the page showed with (`AppSession.perform(on:)`), so a 401
    /// ends only that session and nothing goes out once a switch or sign-out has replaced it. They went out with its
    /// bare client, past the session's handling of a 401. Tests give a client.
    private enum Requests: Sendable {
        case session(AppSession, ReadySession)
        case client(APIClient)
    }

    init(baseURL: URL?, client: APIClient?, mediaLoader: MediaLoader?, token: String?, pageId: String?, spaceId: String? = nil) {
        self.baseURL = baseURL
        self.mediaLoader = mediaLoader
        self.token = token
        self.pageId = pageId
        self.spaceId = spaceId
        requests = client.map(Requests.client)
    }

    static let empty = RenderContext(baseURL: nil, client: nil, mediaLoader: nil, token: nil, pageId: nil)

    /// Whether requests can go out: signed in.
    var canRequest: Bool { requests != nil }

    /// Runs requests of the page's session; without one it throws `CancellationError`: there's nothing to show them for.
    func perform<T: Sendable>(_ operation: (APIClient) async throws -> T) async throws -> T {
        switch requests {
        case .session(let session, let owner): return try await session.perform(on: owner, operation)
        case .client(let client): return try await operation(client)
        case nil: throw CancellationError()
        }
    }

    /// One request through `perform`.
    func send<Response>(_ endpoint: Endpoint<Response>) async throws -> Response {
        try await perform { try await $0.send(endpoint) }
    }

    func isOnServer(_ url: URL) -> Bool {
        baseURL.map { WebNavigationLimit.sameOrigin(url, $0) } ?? false
    }

    /// `authToken` cookie for AVFoundation (the server checks the cookie before the bearer header), nil unless `url` is on
    /// the server. It names the server's port, as a cookie without one counts for the whole host.
    func authCookie(for url: URL) -> HTTPCookie? {
        guard isOnServer(url) else { return nil }
        return HTTPCookie.docmostAuth(token: token, serverURL: baseURL, port: Origin(url).port)
    }

    /// Content media `src` resolved against the server URL (nil without a server).
    func mediaURL(_ src: String?) -> URL? {
        baseURL.flatMap { ImageURL.resolveContentMedia(src, baseURL: $0) }
    }

    /// Whether media at `url` loads by itself: from the server, or from anywhere with Settings › "Load Content from Other
    /// Servers" on. From another host it loads only after a tap otherwise (`OtherServerCard`): it would tell that host who
    /// reads the page and when, as a tracking pixel does, while nothing is to leave the device but to the own server.
    func loadsByItself(_ url: URL) -> Bool {
        Self.loadsByItself(url, server: baseURL)
    }

    nonisolated static let loadsOtherServersKey = "loadsContentFromOtherServers"

    /// The other server a file comes from, named before the tap that downloads it (`OtherServerCard`'s words): a page's
    /// attachment or a database file from another host downloaded on a tap that looked like one of the server's, and
    /// told that host the reader's address and the time, past the setting for content from other servers (review V31).
    /// Nil for the server's own files, and with that setting on.
    func otherServer(of url: URL) -> String? {
        Self.otherServer(of: url, server: baseURL)
    }

    nonisolated static func otherServer(of url: URL, server: URL?) -> String? {
        loadsByItself(url, server: server) ? nil : url.host() ?? url.absoluteString
    }

    nonisolated static func loadsByItself(_ url: URL, server: URL?) -> Bool {
        // A file on the device tells nobody anything.
        if url.isFileURL { return true }
        guard let server else { return false }
        return WebNavigationLimit.sameOrigin(url, server) || UserDefaults.standard.bool(forKey: loadsOtherServersKey)
    }
}

/// Media from another server in place of the media, until tapped (`RenderContext.loadsByItself`).
struct OtherServerCard: View {
    let icon: String
    let title: String
    let url: URL
    let load: () -> Void

    var body: some View {
        Button(action: load) {
            PlaceholderCard(icon: icon, title: title, detail: String(localized: "From \(url.host() ?? url.absoluteString). Tap to load."))
        }
        .buttonStyle(.plain)
        .accessibilityHint(Text("Loads it from that server"))
    }
}

extension RenderContext {
    init(session: AppSession, pageId: String?, spaceId: String? = nil) {
        baseURL = session.server?.url
        mediaLoader = session.ready?.mediaLoader
        token = session.ready?.token
        self.pageId = pageId
        self.spaceId = spaceId
        requests = session.ready.map { .session(session, $0) }
    }
}

extension HTTPCookie {
    /// `authToken` cookie for WebViews and AVFoundation; HttpOnly and SameSite=Lax like the server's, so page scripts
    /// can't read the token. With `port`, it goes to that port only; otherwise to every port of the host.
    static func docmostAuth(token: String?, serverURL: URL?, port: Int? = nil) -> HTTPCookie? {
        guard let token, let host = serverURL?.host() else { return nil }
        var properties: [HTTPCookiePropertyKey: Any] = [
            .name: "authToken", .value: token, .domain: host, .path: "/",
            HTTPCookiePropertyKey("HttpOnly"): "TRUE", .sameSitePolicy: HTTPCookieStringPolicy.sameSiteLax,
        ]
        if serverURL?.scheme == "https" {
            properties[.secure] = "TRUE"
        }
        if let port {
            // Only a cookie of version 1 has ports.
            properties[.version] = "1"
            properties[.port] = String(port)
        }
        return HTTPCookie(properties: properties)
    }
}

extension EnvironmentValues {
    @Entry var renderContext: RenderContext = .empty
    @Entry var listDepth: Int = 0
    /// Numbered lists around a view, at any depth and through other blocks: a numbered list counts 1., a. or i. by it,
    /// as the web's ordered-list.css does for `ol ol` and `ol ol ol` (`ListBlockView.number`).
    @Entry var orderedListDepth: Int = 0
    /// The synced blocks shown around a view ("sourcePageId/transclusionId", outermost first): one that contains itself
    /// would load and nest forever.
    @Entry var syncedBlockChain: [String] = []
    /// Set on a page (`DocumentBody`); elsewhere a block keeps what it loaded itself.
    @Entry var blockValues: BlockValues?
}

/// What a page's blocks loaded, as long as the page shows. Its lazy list drops a block's own state once it is scrolled
/// about a screen away: a synced block came back as a spinner, the page jumped as it grew, and without network an error
/// took the place of text that was readable a moment ago. Back in view, a block shows this and loads again behind it.
/// Blocks that load the same share it, so they load with `loadsBlock`.
@MainActor
final class BlockValues {
    private struct Key: Hashable {
        let type: ObjectIdentifier
        let query: AnyHashable
    }

    private var values: [Key: AnyObject] = [:]

    func value<Value: Sendable>(for query: some Hashable) -> RemoteValue<Value> {
        let key = Key(type: ObjectIdentifier(Value.self), query: query)
        if let value = values[key] as? RemoteValue<Value> { return value }
        let value = RemoteValue<Value>(isShared: true)
        values[key] = value
        return value
    }

    /// The next look loads anew, with a spinner ("Refresh").
    func forget<Value: Sendable>(_ type: Value.Type, for query: some Hashable) {
        values[Key(type: ObjectIdentifier(type), query: query)] = nil
    }
}

extension View {
    /// `task(id:)` for a block that loads into `BlockValues`: the load goes on to its end once the block scrolls away.
    /// Cancelled there, it had already overtaken the load of another block with the same value, whose answer was dropped:
    /// that one's spinner never ended.
    func loadsBlock(id: some Hashable, _ load: @escaping @MainActor () async -> Void) -> some View {
        task(id: id) { await Task { await load() }.value }
    }
}

/// Navigation stack of a tab (`MainTabView`); the reader pushes internal links, mentions and subpages onto it.
@MainActor
@Observable
final class ReaderNavigation {
    var path = NavigationPath()
    /// Space views on screen in this stack (`SpaceView`); on iPhone the Search tab hides while one shows. A count, as a
    /// push may show the next view before the last one has gone.
    var shownSpaces = 0
    /// Opens pages elsewhere instead of pushing them: the page history, a sheet, hands them to its page.
    @ObservationIgnored var redirect: ((PageSelection) -> Void)?

    func open(_ selection: PageSelection) {
        if let redirect { redirect(selection) } else { path.append(selection) }
    }
}
