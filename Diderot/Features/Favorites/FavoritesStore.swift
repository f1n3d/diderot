import Foundation
import Observation
import DocmostKit

/// The user's favorites: IDs for the star in the reader, the list for the favorites view. Updates are optimistic.
@MainActor
@Observable
final class FavoritesStore {
    private(set) var pageIds: Set<String> = []
    private(set) var spaceIds: Set<String> = []
    private(set) var listState: LoadState<[Favorite]> = .idle
    /// A change the server didn't take (`MainTabView` shows it): the star or the swiped-away row comes back, and used to
    /// say nothing.
    var toast: String?
    /// Counts list loads, so an older answer arriving last doesn't win.
    @ObservationIgnored private var listLoads = 0
    /// Counts ids loads and the server's lists, which set the ids too, so an older ids answer arriving last doesn't win.
    @ObservationIgnored private var idLoads = 0
    /// The pages and spaces whose star the user changed since the ids were asked for: the answer may be from before the
    /// change, so they keep the star it left. A change the server didn't take leaves them to the answer.
    @ObservationIgnored private var changedPages: Set<String> = []
    @ObservationIgnored private var changedSpaces: Set<String> = []
    /// Stars whose request is on its way: an ids load that starts meanwhile can still answer from before the server
    /// took them, so they count as changed for it too.
    @ObservationIgnored private var togglingPages: Set<String> = []
    @ObservationIgnored private var togglingSpaces: Set<String> = []
    private unowned let session: AppSession

    init(session: AppSession) {
        self.session = session
    }

    func isFavorite(pageId: String) -> Bool { pageIds.contains(pageId) }
    func isFavorite(spaceId: String) -> Bool { spaceIds.contains(spaceId) }

    func loadIds() async {
        guard let ready = session.ready else { return }
        idLoads += 1
        let load = idLoads
        changedPages = togglingPages
        changedSpaces = togglingSpaces
        do {
            async let pages = session.load(Endpoints.Favorites.ids(type: .page), of: ready)
            async let spaces = session.load(Endpoints.Favorites.ids(type: .space), of: ready)
            let pageAnswer = try await pages.items
            if load == idLoads { pageIds = Self.merge(pageAnswer, into: pageIds, changed: changedPages) }
            let spaceAnswer = try await spaces.items
            if load == idLoads { spaceIds = Self.merge(spaceAnswer, into: spaceIds, changed: changedSpaces) }
        } catch {
            AppLog.ui.debug("Favorite ids failed: \(error.userMessage, privacy: .public)")
        }
    }

    /// The server's ids, except those whose star changed since they were asked for: those stay as they are.
    private static func merge(_ answer: [String], into current: Set<String>, changed: Set<String>) -> Set<String> {
        Set(answer).subtracting(changed).union(current.intersection(changed))
    }

    func loadList() async {
        guard let ready = session.ready else { return }
        if listState.value == nil {
            if let cached = await ready.cache.read([Favorite].self, key: CacheKey.favorites) {
                apply(cached)
            } else {
                listState = .loading
            }
        }
        listLoads += 1
        let load = listLoads
        do {
            let favorites = try await Paginated.all { cursor in
                try await session.load(Endpoints.Favorites.list(cursor: cursor), of: ready)
            }
            guard load == listLoads else { return }
            // The server's list is newer than an ids answer still on its way. The cached one above isn't: that answer
            // still decides when this request fails.
            idLoads += 1
            apply(favorites)
            await ready.cache.write(favorites, key: CacheKey.favorites)
        } catch is CancellationError {
        } catch {
            if listState.value == nil { listState = .failed(error) }
        }
    }

    private func apply(_ favorites: [Favorite]) {
        listState = .loaded(favorites)
        pageIds = Set(favorites.compactMap { $0.favoriteType == .page ? $0.pageId : nil })
        spaceIds = Set(favorites.compactMap { $0.favoriteType == .space ? $0.spaceId : nil })
    }

    /// A tap while the star's last change is on its way does nothing: of two changes the server didn't take, the second
    /// put back the star the first had only shown.
    func togglePage(_ pageId: String) async {
        guard session.client != nil, togglingPages.insert(pageId).inserted else { return }
        let wasFavorite = pageIds.contains(pageId)
        if wasFavorite { pageIds.remove(pageId) } else { pageIds.insert(pageId) }
        changedPages.insert(pageId)
        do {
            _ = try await session.send(wasFavorite ? Endpoints.Favorites.removePage(pageId) : Endpoints.Favorites.addPage(pageId))
            togglingPages.remove(pageId)
            if listState.value != nil { await loadList() }
        } catch {
            if wasFavorite { pageIds.insert(pageId) } else { pageIds.remove(pageId) }
            changedPages.remove(pageId)
            togglingPages.remove(pageId)
            AppLog.ui.error("Favorite toggle failed: \(error.userMessage, privacy: .public)")
            toast = Self.failure(error, removing: wasFavorite)
        }
    }

    /// As `togglePage`.
    func toggleSpace(_ spaceId: String) async {
        guard session.client != nil, togglingSpaces.insert(spaceId).inserted else { return }
        let wasFavorite = spaceIds.contains(spaceId)
        if wasFavorite { spaceIds.remove(spaceId) } else { spaceIds.insert(spaceId) }
        changedSpaces.insert(spaceId)
        do {
            _ = try await session.send(wasFavorite ? Endpoints.Favorites.removeSpace(spaceId) : Endpoints.Favorites.addSpace(spaceId))
            togglingSpaces.remove(spaceId)
            if listState.value != nil { await loadList() }
        } catch {
            if wasFavorite { spaceIds.insert(spaceId) } else { spaceIds.remove(spaceId) }
            changedSpaces.remove(spaceId)
            togglingSpaces.remove(spaceId)
            AppLog.ui.error("Favorite toggle failed: \(error.userMessage, privacy: .public)")
            toast = Self.failure(error, removing: wasFavorite)
        }
    }

    private static func failure(_ error: Error, removing: Bool) -> String {
        removing
            ? String(localized: "Not removed from Favorites: \(error.userMessage)")
            : String(localized: "Not added to Favorites: \(error.userMessage)")
    }
}
