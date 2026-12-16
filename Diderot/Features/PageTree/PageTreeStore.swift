import Foundation
import Observation
import DocmostKit

/// Page tree of a space: children load lazily on expand; the server order is kept.
@MainActor
@Observable
final class PageTreeStore {
    struct Row: Identifiable, Hashable {
        let page: SidebarPage
        let depth: Int
        var id: String { page.id }
    }

    let spaceId: String
    /// Children per parent page; the root level is under `rootKey`.
    private(set) var children: [String: [SidebarPage]] = [:]
    private(set) var loadingParents: Set<String> = []
    private(set) var expanded: Set<String> = []
    private(set) var rootState: LoadState<Void> = .idle

    private static let rootKey = "__root__"
    private let loader: (@MainActor (_ parentPageId: String?, _ cursor: String?) async throws -> Paginated<SidebarPage>)?
    private let cache: DiskCache?
    @ObservationIgnored private var reloads = 0
    /// The subpage loads running, by page (`loadChildren`).
    @ObservationIgnored private var childLoads: [String: Task<Void, Never>] = [:]

    /// - Parameters:
    ///   - loader: loads one batch of children (`nil` = root); without one the tree stays local (tests).
    ///   - cache: offline copy per level, shown when loading fails unless the level is gone (403, 404) or the load was
    ///     cancelled.
    init(spaceId: String, cache: DiskCache? = nil, loader: (@MainActor (String?, String?) async throws -> Paginated<SidebarPage>)? = nil) {
        self.spaceId = spaceId
        self.cache = cache
        self.loader = loader
    }

    // MARK: - Reading

    var hasLoader: Bool { loader != nil }

    var rootPages: [SidebarPage] { children[Self.rootKey] ?? [] }

    func children(of pageId: String) -> [SidebarPage] { children[pageId] ?? [] }

    func isExpanded(_ pageId: String) -> Bool { expanded.contains(pageId) }

    func isLoading(_ pageId: String) -> Bool { loadingParents.contains(pageId) }

    /// Visible rows in display order (depth-first over expanded nodes).
    var visibleRows: [Row] {
        var rows: [Row] = []
        // Each page once: levels load at different times, so a page a collaborator moved meanwhile can turn up under its
        // old and its new parent, even below itself, and the walk went on forever.
        var shown: Set<String> = []
        func visit(_ pages: [SidebarPage], depth: Int) {
            for page in pages where shown.insert(page.id).inserted {
                rows.append(Row(page: page, depth: depth))
                if expanded.contains(page.id), let kids = children[page.id] {
                    visit(kids, depth: depth + 1)
                }
            }
        }
        visit(rootPages, depth: 0)
        return rows
    }

    /// A visible row's ancestors are visible too, so a row's subtree is the run of deeper rows right below it.
    func isDescendant(_ pageId: String, of ancestorId: String) -> Bool {
        let rows = visibleRows
        guard let start = rows.firstIndex(where: { $0.id == ancestorId }) else { return false }
        return rows[(start + 1)...].prefix { $0.depth > rows[start].depth }.contains { $0.id == pageId }
    }

    // MARK: - Moving

    /// Where `pageId` goes when dropped on `target` in `zone`, as the web's tree places it: its parent and position for
    /// `pages/move`, `nil` if it stays where it is or can't go there (onto itself or into its own subtree). Nesting loads
    /// the target's subpages first, or waits for their load if it runs, to go after the last. Throws
    /// `FractionalIndex.KeyError` if no position can be made. The space view did this itself, without the cards' check
    /// for "already in place" and fallback for keys out of order.
    func placement(of pageId: String, relativeTo target: SidebarPage, zone: TreeDropZone) async throws
        -> (parentPageId: String?, position: String)? {
        guard target.id != pageId, !isDescendant(target.id, of: pageId) else { return nil }
        let current = page(pageId)
        let parentPageId: String?
        let siblings: [SidebarPage]
        let index: Int
        switch zone {
        case .nest:
            if !isExpanded(target.id) { await toggle(target.id) } else if children(of: target.id).isEmpty { await loadChildren(of: target.id) }
            parentPageId = target.id
            siblings = children(of: target.id).filter { $0.id != pageId }
            index = siblings.endIndex
        case .before, .after:
            parentPageId = target.parentPageId
            siblings = (parentPageId.map { children(of: $0) } ?? rootPages).filter { $0.id != pageId }
            guard let targetIndex = siblings.firstIndex(where: { $0.id == target.id }) else { return nil }
            index = zone == .before ? targetIndex : targetIndex + 1
        }
        let samePlace = current.map { $0.parentPageId == parentPageId } ?? false
        guard let position = try FractionalIndex.key(placing: samePlace ? current?.position : nil, at: index, among: siblings.map(\.position))
        else { return nil }
        return (parentPageId, position)
    }

    /// The server took the move: the page leaves its level and joins its new parent's in key order, so a second drag
    /// before the tree reloads works from the new keys, not the old ones.
    func moved(_ pageId: String, to parentPageId: String?, position: String) {
        guard let page = page(pageId) else { return }
        let moved = SidebarPage(id: page.id, slugId: page.slugId, title: page.title, icon: page.icon, position: position,
                                parentPageId: parentPageId, spaceId: page.spaceId, isBase: page.isBase,
                                hasChildren: page.hasChildren, canEdit: page.canEdit, updatedAt: page.updatedAt)
        for key in children.keys { children[key]?.removeAll { $0.id == pageId } }
        // A level not loaded yet shows it once it loads.
        guard var level = children[parentPageId ?? Self.rootKey] else { return }
        level.insert(moved, at: level.firstIndex { ($0.position ?? "") > position } ?? level.endIndex)
        children[parentPageId ?? Self.rootKey] = level
    }

    private func page(_ pageId: String) -> SidebarPage? {
        children.values.lazy.flatMap(\.self).first { $0.id == pageId }
    }

    // MARK: - Loading

    /// Also after a failure: SwiftUI cancels the space view's load when a push or tab switch hides it.
    func loadRootIfNeeded() async {
        switch rootState {
        case .idle, .failed: await reload()
        case .loading, .loaded: break
        }
    }

    func reload() async {
        reloads += 1
        let generation = reloads
        // A loaded tree stays while refreshing and when the refresh fails.
        if rootState.value == nil { rootState = .loading }
        let wasExpanded = expanded
        let root: [SidebarPage]
        do {
            root = try await loadAll(parent: nil)
        } catch is CancellationError {
            // A push or tab switch cancelled the first load: with nothing shown, the spinner stayed for good.
            // `loadRootIfNeeded` starts it again when the space shows again.
            if generation == reloads, rootState.value == nil { rootState = .idle }
            return
        } catch let error as APIError where error.isGone {
            // The space was deleted or unshared: say so instead of leaving the shown tree up.
            rootState = .failed(error)
            return
        } catch {
            if rootState.value == nil { rootState = .failed(error) }
            return
        }
        // A refresh started meanwhile shows the newer tree; this one sends nothing more. It used to walk on to its end.
        guard generation == reloads else { return }
        // Drop collapsed levels so a tap during the walk loads them fresh.
        children = children.filter { $0.key == Self.rootKey || expanded.contains($0.key) }
        // Reload each expanded level still in the tree, a depth at a time with its levels side by side, and show the result
        // in one step. One after another, ten open pages took ten round trips in a row.
        var levels = [Self.rootKey: root]
        var depth = root
        while !depth.isEmpty {
            var open: [String] = []
            for page in depth where expanded.contains(page.id) && levels[page.id] == nil && !open.contains(page.id) {
                open.append(page.id)
            }
            let loaded = await loadLevels(below: open, generation: generation)
            guard generation == reloads else { return }
            // A cancelled refresh would collapse the pages whose levels it didn't reload: the tree stays as it was, and
            // with nothing shown `loadRootIfNeeded` starts again.
            if Task.isCancelled {
                if rootState.value == nil { rootState = .idle }
                return
            }
            depth = []
            for parent in open {
                guard let level = loaded[parent] else { continue }
                levels[parent] = level
                depth += level
            }
        }
        // Pages the walk didn't reach (gone, or under a collapsed page) or that failed to load collapse, so the next
        // tap loads them again. A page expanded meanwhile keeps the level its tap loaded.
        expanded.subtract(wasExpanded.subtracting(levels.keys))
        children = levels.merging(children.filter { expanded.contains($0.key) }) { fresh, _ in fresh }
        rootState = .loaded(())
    }

    func toggle(_ pageId: String) async {
        if expanded.contains(pageId) {
            expanded.remove(pageId)
            return
        }
        expanded.insert(pageId)
        if children[pageId] == nil {
            await loadChildren(of: pageId)
        }
    }

    /// Loads `pageId`'s subpages, one load per page at a time: a second call waits for the running one. It returned at
    /// once, so a page dropped into a page the drag had just opened (`TreeDragModifier.openDelay`) found no subpages
    /// yet and went before them. The load runs on a task of its own: the drop ends the drag's opening, and a load
    /// cancelled with it failed and collapsed the page again.
    func loadChildren(of pageId: String) async {
        if let running = childLoads[pageId] { return await running.value }
        loadingParents.insert(pageId)
        let load = Task {
            defer {
                loadingParents.remove(pageId)
                childLoads[pageId] = nil
            }
            do {
                children[pageId] = try await loadAll(parent: pageId)
            } catch {
                // Expanded with nothing below, it would look like a page without subpages; the next tap loads it again.
                expanded.remove(pageId)
            }
        }
        childLoads[pageId] = load
        await load.value
    }

    /// The levels below `parents`, up to four loading side by side; one that fails to load is left out. Starts no more
    /// once a newer refresh than `generation` runs.
    private func loadLevels(below parents: [String], generation: Int) async -> [String: [SidebarPage]] {
        await withTaskGroup(of: (String, [SidebarPage]?).self) { group in
            var pending = parents[...]
            func next() {
                guard let parent = pending.popFirst() else { return }
                group.addTask { (parent, try? await self.loadAll(parent: parent)) }
            }
            for _ in 0..<4 { next() }
            var levels: [String: [SidebarPage]] = [:]
            for await (parent, level) in group {
                if let level { levels[parent] = level }
                if generation == reloads { next() }
            }
            return levels
        }
    }

    /// For tests.
    func setChildren(_ pages: [SidebarPage], of parentPageId: String?) {
        children[parentPageId ?? Self.rootKey] = pages
        if parentPageId == nil { rootState = .loaded(()) }
    }

    func setExpanded(_ pageId: String, _ isExpanded: Bool) {
        if isExpanded { expanded.insert(pageId) } else { expanded.remove(pageId) }
    }

    /// Loads a level until `hasNextPage` is false, like the web client (`limit: 100`). A load error falls back to the
    /// cached level and rethrows only without one; a level that is gone (403, 404) drops its cache and rethrows, and a
    /// cancelled load rethrows.
    private func loadAll(parent: String?) async throws -> [SidebarPage] {
        guard let loader else { return children[parent ?? Self.rootKey] ?? [] }
        let cacheKey = CacheKey.tree(spaceId: spaceId, parentPageId: parent)
        do {
            let result = try await Paginated.all { try await loader(parent, $0) }
            await cache?.write(result, key: cacheKey)
            return result
        } catch let error as APIError where error.isGone {
            await cache?.remove(key: cacheKey)
            throw error
        } catch is CancellationError {
            // A push or tab switch cancelled the space view's load: the saved copy showed as the current tree, and as
            // loaded, so nothing loaded it again when the space showed again.
            throw CancellationError()
        } catch {
            if let cached = await cache?.read([SidebarPage].self, key: cacheKey) {
                // The level shown, if there is one, has the moves made since it was saved.
                return children[parent ?? Self.rootKey] ?? cached
            }
            throw error
        }
    }
}
