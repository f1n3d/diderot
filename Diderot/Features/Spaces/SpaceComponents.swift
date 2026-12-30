import SwiftUI
import DocmostKit

/// Space logo, or its initial in the app's forest green (Docmost has no colors for spaces).
struct SpaceLogoView: View {
    let name: String
    let logo: String?
    let baseURL: URL?
    var size: CGFloat = 36

    init(space: Space, baseURL: URL?, size: CGFloat = 36) {
        self.init(name: space.name, logo: space.logo, baseURL: baseURL, size: size)
    }

    /// A space known by its name and logo alone (a profile's).
    init(name: String, logo: String?, baseURL: URL?, size: CGFloat = 36) {
        self.name = name
        self.logo = logo
        self.baseURL = baseURL
        self.size = size
    }

    var body: some View {
        RemoteThumbnail(url: baseURL.flatMap { ImageURL.resolve(logo, kind: .spaceIcon, baseURL: $0) }, server: baseURL,
                        size: size, shape: RoundedRectangle(cornerRadius: size * 0.25)) { initial }
    }

    private var initial: some View {
        RoundedRectangle(cornerRadius: size * 0.25)
            .fill(.themeTile)
            .frame(width: size, height: size)
            .overlay {
                Text(String(name.prefix(1)).uppercased())
                    .font(.system(size: size * 0.45, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
            }
            .accessibilityHidden(true)
    }
}

/// Remote avatar or logo at a fixed size and shape; placeholder without a URL, while loading and on failure. From another
/// server only with Settings › "Load Content from Other Servers" on, as page media (`RenderContext.loadsByItself`): a
/// logo from elsewhere told that host who opened the app and when.
struct RemoteThumbnail<ClipShape: Shape, Placeholder: View>: View {
    let url: URL?
    /// The server the avatar or logo belongs to.
    let server: URL?
    let size: CGFloat
    let shape: ClipShape
    @ViewBuilder let placeholder: Placeholder
    @Environment(\.displayScale) private var displayScale
    @State private var image: UIImage?
    @State private var loaded: URL?

    /// What it loads: `url` where it may load by itself.
    var source: URL? {
        url.flatMap { RenderContext.loadsByItself($0, server: server) ? $0 : nil }
    }

    var body: some View {
        if let url = source {
            Group {
                if let image {
                    ResizableImage(image: image).scaledToFill()
                } else {
                    placeholder
                }
            }
            .frame(width: size, height: size)
            .clipShape(shape)
            // Decoded at the size shown, as content images are. AsyncImage decoded the whole file: a member's avatar that
            // is small as a file but huge unpacked ended the app wherever it showed. Same request as before: no token.
            .task(id: url) {
                if loaded == url, image != nil { return }
                image = nil
                guard let data = try? await URLSession.thumbnails.data(from: url, maxBytes: MediaLoader.maxAutomaticBytes) else { return }
                let decoded = await MediaLoader.decode(data, targetPixelWidth: Int((size * displayScale).rounded(.up)))
                // Another address by now: its picture stays.
                guard !Task.isCancelled else { return }
                image = decoded
                loaded = url
            }
        } else {
            placeholder
        }
    }
}

/// Emoji icon of a page, or a placeholder.
struct PageIconView: View {
    let icon: String?
    var size: CGFloat = 18
    /// Base (database) page: without an emoji it shows a table symbol, not the document one (web parity).
    var isBase = false

    var body: some View {
        if let icon, !icon.isEmpty {
            Text(icon)
                .font(.system(size: size))
                .frame(width: size + 6, height: size + 6)
                .accessibilityHidden(true)
        } else {
            Image(systemName: isBase ? "tablecells" : "doc.text")
                .font(.system(size: size - 2))
                .foregroundStyle(.secondary)
                .frame(width: size + 6, height: size + 6)
                .accessibilityHidden(true)
        }
    }
}

extension Color {
    /// Stable color per user name, so people's initials stay recognizable.
    static func tint(for id: String) -> Color {
        let palette: [Color] = [.blue, .green, .orange, .purple, .pink, .teal, .indigo, .mint]
        let hash = id.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0x7fff_ffff }
        return palette[hash % palette.count]
    }
}

/// Navigation to a space by ID only (favorites, deep links); loads the space info afterwards.
struct SpaceRoute: Hashable {
    let spaceId: String
}

struct SpaceRouteView: View {
    @Environment(AppSession.self) private var session
    let route: SpaceRoute
    @State private var state: LoadState<Space> = .idle

    var body: some View {
        AsyncContentView(state: state, retry: load) { space in
            SpaceView(space: space)
        }
        .task { if state.value == nil { await load() } }
    }

    private func load() async {
        guard let ready = session.ready else { return }
        state = .loading
        do {
            state = .loaded(try await session.send(Endpoints.Spaces.info(spaceId: route.spaceId)))
        } catch is CancellationError {
        } catch let error as APIError where error.isGone {
            // Deleted or no longer shared: say so instead of showing the saved header.
            state = .failed(error)
        } catch {
            // Offline or server error: use the saved space list (the Spaces tab opens the same entries).
            if let cached = await ready.cache.read([Space].self, key: CacheKey.spaces)?.first(where: { $0.id == route.spaceId }) {
                state = .loaded(cached)
            } else {
                state = .failed(error)
            }
        }
    }
}

extension URLSession {
    /// Avatars and logos (`RemoteThumbnail`), without cookies: one set by a host elsewhere would mark the reader with
    /// each later picture from there. Their answers stay in the shared URL cache, which removing a server's data clears.
    static let thumbnails: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCache = .shared
        return URLSession(configuration: configuration)
    }()

    /// The file at `url`, nil once it is larger than `maxBytes`: refused as the answer names its size, or as soon as more
    /// has arrived, so a huge one is never held in memory. Off the main actor: byte by byte on it, 1 MB took 12 s.
    @concurrent func data(from url: URL, maxBytes: Int64) async throws -> Data? {
        let (bytes, response) = try await bytes(from: url)
        guard response.expectedContentLength <= maxBytes else { return nil }
        var data = Data()
        for try await byte in bytes {
            data.append(byte)
            if data.count > maxBytes { return nil }
        }
        return data
    }
}
