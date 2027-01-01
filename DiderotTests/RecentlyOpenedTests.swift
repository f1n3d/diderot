import SwiftUI
import Testing
import DocmostKit
@testable import Diderot

extension AppSessionRaceTests {
    @Suite struct RecentlyOpened: SessionStubbing {
        let store = SessionStore(keychain: MemorySecretStore())

        /// "Clear Saved Content" takes the pages opened before along. Their titles stayed on Home, and the next page opened
        /// wrote them back to the device, where they survived a restart.
        @Test(.timeLimit(.minutes(1))) func clearingSavedContentForgetsThem() async throws {
            let session = try await sessionOnA()
            let cache = try #require(session.ready?.cache)
            await cache.remove(key: CacheKey.recentlyOpened)
            let navigation = AppNavigation()
            let window = UIWindow(windowScene: try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene))
            window.rootViewController = UIHostingController(rootView: MainTabView(session: session).environment(session).environment(navigation))
            window.isHidden = false
            defer {
                window.isHidden = true
                window.rootViewController = nil
                StubURLProtocol.body.withLock { $0 = nil }
            }
            /// The titles on the device once `page` was opened.
            func titles(after page: String) async -> [String?] {
                StubURLProtocol.body.withLock { $0 = #"{"data": {"id": "\#(page)", "title": "\#(page)"}}"# }
                navigation.pendingSelection = PageSelection(pageId: page)
                var items: [RecentlyOpenedItem] = []
                await until(timeout: .seconds(20)) {
                    items = await cache.read([RecentlyOpenedItem].self, key: CacheKey.recentlyOpened) ?? []
                    return items.contains { $0.id == page }
                }
                return items.map(\.title)
            }
            #expect(await titles(after: "Gehälter") == ["Gehälter"])
            await session.clearCache()
            #expect(await titles(after: "Willkommen") == ["Willkommen"])
            await removeCaches()
        }
    }
}
