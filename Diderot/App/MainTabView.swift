import SwiftUI
import DocmostKit

enum AppTab: String, Hashable {
    case spaces, search, favorites
}

/// Main view after sign-in: tab bar (sidebar on iPad), one navigation stack per tab. Pages push in the active tab, deep
/// links in Spaces. Notifications open from Home's bell; the Search tab is Home with a search field at the top.
struct MainTabView: View {
    @Environment(AppSession.self) private var session
    @Environment(AppNavigation.self) private var appNavigation
    @Environment(\.scenePhase) private var scenePhase
    @State private var tab: AppTab = .spaces
    @State private var spacesNavigation = ReaderNavigation()
    @State private var searchNavigation = ReaderNavigation()
    @State private var favoritesNavigation = ReaderNavigation()
    @State private var favorites: FavoritesStore
    @State private var notifications: NotificationsStore
    @State private var spaces: SpacesStore
    @State private var recentlyOpened: RecentlyOpenedStore
    @State private var announcements: AnnouncementsStore
    @State private var changes = ContentChanges()
    @State private var offline = OfflineMonitor()
    @State private var notices = AppNotices()

    init(session: AppSession) {
        self._favorites = State(initialValue: FavoritesStore(session: session))
        self._notifications = State(initialValue: NotificationsStore(session: session))
        self._spaces = State(initialValue: SpacesStore(session: session))
        self._recentlyOpened = State(initialValue: RecentlyOpenedStore(cache: session.ready?.cache))
        self._announcements = State(initialValue: AnnouncementsStore(session: session))
    }

    var body: some View {
        TabView(selection: $tab) {
            Tab("Spaces", systemImage: "square.grid.2x2", value: AppTab.spaces) {
                tabStack(spacesNavigation) { HomeView() }
            }
            // No search role: with it the tab would stand apart at the bar's right on iPhone, not among the others.
            Tab("Search", systemImage: "magnifyingglass", value: AppTab.search) {
                tabStack(searchNavigation) { HomeSearchView() }
            }
            .hidden(hidesSearchTab)
            Tab("Favorites", systemImage: "star", value: AppTab.favorites) {
                tabStack(favoritesNavigation) { FavoritesView() }
            }
        }
        .tabViewStyle(.sidebarAdaptable)
        .tabBarMinimizeBehavior(.onScrollDown)
        .environment(favorites)
        .environment(notifications)
        .environment(spaces)
        .environment(recentlyOpened)
        .environment(announcements)
        .environment(changes)
        .environment(offline)
        .environment(notices)
        // Above the floating tab bar, in its style; pages (no tab bar on iPhone) show their own status.
        .tabViewBottomAccessory(isEnabled: offline.isOffline || session.ready?.restoredOffline == true) {
            OfflineNotice(isOffline: offline.isOffline)
        }
        .onChange(of: offline.isOffline) { _, isOffline in
            guard !isOffline else { return }
            Task {
                // As back in the app: an offline start loads fully, and the license and version that a return without
                // network couldn't get are asked for now.
                await session.refreshCurrentUser()
                await sendUnsentChanges()
                await session.sendPendingLogouts()
            }
        }
        // An offline start loaded fully: what it showed from the device, or not at all (the stars), comes from the server.
        .onChange(of: session.ready?.restoredOffline) { before, isOffline in
            guard before == true, isOffline == false else { return }
            Task {
                await favorites.loadIds()
                await spaces.load()
            }
        }
        // In every window, whichever one cleared it.
        .onChange(of: session.savedContentClears) { recentlyOpened.clear() }
        .onChange(of: appNavigation.pendingSelection, initial: true) { _, pending in
            guard let pending else { return }
            tab = .spaces
            spacesNavigation.open(pending)
            appNavigation.pendingSelection = nil
        }
        // Polls while the scene is active; SwiftUI cancels it when a server switch or sign-out removes the view.
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            // Page titles and database fields kept while the server was away go out once it may be back: here (app
            // active, or this view new after a sign-in or switch) and when the network returns (above).
            await sendUnsentChanges()
            while !Task.isCancelled {
                await notifications.refreshUnreadCount()
                try? await Task.sleep(for: NotificationsStore.pollInterval)
            }
        }
        // Announcements load when the app becomes active and every five minutes, and every 30 s the bar shows the one
        // running then, as on the web.
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            while !Task.isCancelled {
                await announcements.load()
                let checks = Int(AnnouncementsStore.loadInterval / AnnouncementsStore.checkInterval)
                for _ in 0..<checks {
                    try? await Task.sleep(for: AnnouncementsStore.checkInterval)
                    if Task.isCancelled { return }
                    announcements.update()
                }
            }
        }
        .task {
            offline.start()
            await recentlyOpened.load()
            await favorites.loadIds()
            #if DEBUG
            await applyDebugLaunch()
            #endif
        }
        // Here, not in HomeView: a tab switch or a page opened at launch hides Home and would cancel the first load.
        .task { await spaces.loadIfNeeded() }
        // Titles and database fields kept for the server that it refused for good, uploads that failed or found no page.
        .toast($notices.message)
        // A favorite's failed change, from any page, list or menu.
        .toast($favorites.toast)
    }

    /// On iPhone a space hides the Search tab: the space has a search field of its own at the top. Not while the Search
    /// tab itself is in use, where a space opens from its home screen too.
    private var hidesSearchTab: Bool {
        guard UIDevice.current.userInterfaceIdiom == .phone else { return false }
        switch tab {
        case .spaces: return spacesNavigation.shownSpaces > 0
        case .favorites: return favoritesNavigation.shownSpaces > 0
        case .search: return false
        }
    }

    private func sendUnsentChanges() async {
        let titles = await session.sendUnsentTitles()
        changes.pagesChanged(in: titles.spaces)
        let dropped = titles.dropped + (await session.sendUnsentCells())
        if let notice = UnsentEdits.DroppedChange.notice(for: dropped) { notices.post(notice) }
    }

    /// A tab's navigation stack with every destination reachable from any view.
    private func tabStack<Root: View>(_ navigation: ReaderNavigation, @ViewBuilder root: () -> Root) -> some View {
        @Bindable var navigation = navigation
        return NavigationStack(path: $navigation.path) {
            root()
                .navigationDestination(for: PageSelection.self) { selection in
                    PageView(selection: selection)
                }
                .navigationDestination(for: Space.self) { space in
                    SpaceView(space: space)
                }
                .navigationDestination(for: SpaceRoute.self) { route in
                    SpaceRouteView(route: route)
                }
                .navigationDestination(for: SpaceTrashRoute.self) { route in
                    TrashView(route: route)
                }
                .navigationDestination(for: SpaceSettingsRoute.self) { route in
                    SpaceSettingsView(route: route)
                }
                .navigationDestination(for: SpaceMembersRoute.self) { route in
                    SpaceMembersView(route: route)
                }
                .navigationDestination(for: HomeRoute.self) { route in
                    switch route {
                    case .recent: RecentPagesView()
                    case .members: WorkspaceMembersView()
                    case .groups: GroupsView()
                    case .group(let group): GroupView(group: group)
                    case .workspace: WorkspaceSettingsView()
                    case .deletedSpaces: DeletedSpacesView()
                    case .announcements: AnnouncementsView()
                    case .ai: AISettingsView()
                    case .apiKeys(let ofEveryone): APIKeysView(ofEveryone: ofEveryone)
                    case .auditLog: AuditLogView()
                    case .verifiedPages: VerifiedPagesView()
                    case .shared: SharedPagesView()
                    case .profile: ProfileView()
                    }
                }
                .navigationDestination(for: UserProfileRoute.self) { route in
                    UserProfileView(route: route)
                }
        }
        .environment(navigation)
    }

    #if DEBUG
    /// Debug builds: jump to a space, page or tab (screenshots, UI tests).
    private func applyDebugLaunch() async {
        guard let ready = session.ready else { return }
        if let spaceId = DebugLaunch.spaceId {
            if let space = try? await session.load(Endpoints.Spaces.info(spaceId: spaceId), of: ready) {
                spacesNavigation.path.append(space)
            } else if let cached = await ready.cache.read([Space].self, key: CacheKey.spaces)?
                        .first(where: { $0.id == spaceId || $0.slug == spaceId })
            {
                spacesNavigation.path.append(cached)
            }
        }
        switch DebugLaunch.route {
        case "search": tab = .search
        case "favorites": tab = .favorites
        case "recent": spacesNavigation.path.append(HomeRoute.recent)
        default: break
        }
        if let pageId = DebugLaunch.pageId {
            spacesNavigation.open(PageSelection(pageId: pageId))
        }
    }
    #endif
}

/// Destinations of every tab's stack that have no model of their own.
enum HomeRoute: Hashable {
    case recent, members, groups, shared, workspace, deletedSpaces, profile, announcements, ai, auditLog, verifiedPages
    case apiKeys(ofEveryone: Bool)
    case group(MemberGroup)
}

/// Offline notice in the tab bar accessory; short while the scrolled-down tab bar shows it beside its button.
private struct OfflineNotice: View {
    let isOffline: Bool
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement

    var body: some View {
        Label {
            Text(text)
        } icon: {
            Image(systemName: "wifi.slash").foregroundStyle(.orange)
        }
        .font(.footnote.weight(.medium))
        .accessibilityAddTraits(.isStaticText)
    }

    private var text: LocalizedStringKey {
        if placement == .inline { return isOffline ? "Offline" : "Server unreachable" }
        return isOffline ? "Offline – showing saved content" : "Server unreachable – showing saved content"
    }
}
