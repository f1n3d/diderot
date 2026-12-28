import SwiftUI
import DocmostKit

/// Space view: header card with search, "Hierarchy | Recent" switcher with "+" for new pages, page tree as a card.
struct SpaceView: View {
    @Environment(AppSession.self) private var session
    @Environment(ContentChanges.self) private var changes
    @Environment(ReaderNavigation.self) private var navigation
    @Environment(SpacesStore.self) private var spaces
    let space: Space
    /// The space as `spaces/info` gives it, with what the list leaves out: its home page and who archived it.
    @State private var info: Space?
    @State private var store: PageTreeStore
    @State private var runner: PageActionRunner?
    @State private var mode: Mode = .hierarchy
    /// Only the newest load's answer shows: a change, a pull and a switch to Recent each load.
    @State private var recent = RemoteValue<[Page]>()
    @State private var search: SearchModel
    @State private var isCreatingPage = false
    @State private var showsTemplates = false
    @FocusState private var searchFocused: Bool

    private enum Mode: Hashable { case hierarchy, recent }

    init(space: Space) {
        self.space = space
        self._store = State(initialValue: PageTreeStore(spaceId: space.id))
        self._search = State(initialValue: SearchModel(spaceId: space.id))
    }

    /// The settings may have changed it since the list was loaded.
    private var shown: Space { info ?? space }
    private var canEdit: Bool { space.membership?.canEditPages ?? false }
    private var exportOffReason: String? { ExportPolicy.offReason(workspace: session.ready?.currentUser.workspace, space: shown) }
    /// Templates need the Enterprise feature; without it the web shows them disabled, the app not at all.
    private var offersTemplates: Bool { session.ready?.entitlements.has("templates") == true }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                if shown.isArchived {
                    ArchivedSpaceNotice(space: shown, restore: shown.role == .admin ? { await restore() } : nil)
                }
                hero
                if let home = shown.homePage, !search.isActive {
                    homePageRow(home)
                }
                if search.isActive {
                    SearchResultsCard(search: search)
                } else {
                    HStack(spacing: 12) {
                        Picker("View", selection: $mode) {
                            Text("Hierarchy").tag(Mode.hierarchy)
                            Text("Recent").tag(Mode.recent)
                        }
                        .pickerStyle(.segmented)
                        // As the web's "Pages +" above the tree: a page at the top level; each row's "+" adds below it.
                        if canEdit { newPageButton }
                    }
                    switch mode {
                    case .hierarchy: treeCard
                    case .recent: recentCard
                    }
                }
            }
            .padding()
            .frame(maxWidth: 900)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(.themeGround)
        .navigationTitle(shown.name)
        .toolbarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if canEdit {
                    NavigationLink(value: SpaceTrashRoute(spaceId: space.id)) {
                        Label("Trash", systemImage: "trash")
                    }
                    .accessibilityIdentifier("space-trash")
                }
                NavigationLink(value: SpaceSettingsRoute(spaceId: space.id)) {
                    Label("Space Settings", systemImage: "gearshape")
                }
                .accessibilityIdentifier("space-settings")
                WorkspaceMenu()
            }
        }
        .background {
            // ⌘N on a hardware keyboard, also while search results hide the "+".
            if canEdit {
                Button("New Page") { Task { await createPage(parentPageId: nil) } }
                    .keyboardShortcut("n", modifiers: .command)
                    .opacity(0)
                    .frame(width: 0, height: 0)
                    .accessibilityHidden(true)
            }
        }
        // The search field at the top stands in for the Search tab, which MainTabView hides meanwhile on iPhone.
        .onAppear { navigation.shownSpaces += 1 }
        .onDisappear { navigation.shownSpaces -= 1 }
        .linkSheet(isPresented: $showsTemplates) {
            TemplatePickerView(spaceId: space.id, action: "Create Page") { template, values in
                try await createPage(from: template, values: values)
            }
        }
        .modifier(OptionalPageActionSheets(runner: runner))
        .onChange(of: changes.version) { _, _ in
            if changes.lastChangedSpaceId == nil || changes.lastChangedSpaceId == space.id {
                Task { await store.reload() }
                if mode == .recent { Task { await loadRecent() } }
            }
        }
        .refreshable {
            // While results show, pulling searches again: returning from a result keeps them as they were.
            if search.isActive {
                await search.refresh()
                return
            }
            await store.reload()
            if mode == .recent { await loadRecent() }
            await loadInfo()
        }
        // On every appearance, as the tree: a home page set or a space restored on the web meanwhile shows.
        .task { await loadInfo() }
        .task {
            configureStoreIfNeeded()
            await store.loadRootIfNeeded()
            #if DEBUG
            if DebugLaunch.expandsTree {
                for page in store.rootPages where page.mayHaveChildren {
                    await store.toggle(page.id)
                }
            }
            #endif
        }
        .task(id: mode) {
            // On every switch: `onChange` reloads Recent only while it shows, so tree changes would stay hidden.
            if mode == .recent { await loadRecent() }
        }
        .task(id: search.key) {
            search.session = session
            await search.run()
        }
    }

    // MARK: - Header

    private var hero: some View {
        @Bindable var search = search
        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                SpaceLogoView(space: shown, baseURL: session.server?.url, size: 60)
                VStack(alignment: .leading, spacing: 4) {
                    Text(shown.name)
                        .font(.title2.weight(.bold))
                        .lineLimit(2)
                    if let description = shown.description, !description.isEmpty {
                        Text(description)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    HStack(spacing: 6) {
                        if let role = space.role {
                            Chip(text: String(localized: role.title), symbol: "person.badge.key")
                        }
                        if let count = shown.memberCount ?? space.memberCount {
                            Chip(text: String(localized: "\(count) members"), symbol: "person.2")
                        }
                    }
                }
            }
            // Inline search: with a query, results replace the tree and "Recent".
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search in \(space.name)", text: $search.query)
                    .submitLabel(.search)
                    .autocorrectionDisabled()
                    .focused($searchFocused)
                    .accessibilityIdentifier("space-search")
                if search.isSearching {
                    ProgressView().controlSize(.small)
                } else if !search.query.isEmpty {
                    Button {
                        search.clear()
                        searchFocused = false
                    } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear search")
                    .accessibilityIdentifier("space-search-clear")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(.themeGround, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.themeCard, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }

    /// The page the web opens the space on (Docmost 0.98). The app shows it first instead, where the tree stays a tap
    /// away: on a phone the web's sidebar is the step back.
    private func homePageRow(_ home: SpaceHomePage) -> some View {
        NavigationLink(value: PageSelection(pageId: home.id, title: home.title)) {
            HStack(spacing: 12) {
                PageIconView(icon: home.icon, size: 28, isBase: false)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Home Page")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(PageTitle.display(home.title))
                        .font(.headline)
                        .lineLimit(2)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.themeCard, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("space-home-page")
    }

    // MARK: - Tree

    @ViewBuilder
    private var treeCard: some View {
        AsyncContentView(state: store.rootState, layout: .inline(), retry: { await store.reload() }) { _ in
            if store.rootPages.isEmpty {
                ContentUnavailableView("No pages yet", systemImage: "doc", description: Text("Pages created in this space will show up here."))
                    .padding(.vertical, 20)
            } else if let runner {
                let rows = store.visibleRows
                LazyVStack(spacing: 0) {
                    ForEach(rows) { row in
                        TreeRow(row: row, store: store, runner: runner, canEdit: canEdit, exportOffReason: exportOffReason) {
                            Task { await createPage(parentPageId: row.page.id) }
                        }
                        .modifier(TreeDragModifier(page: row.page, depth: row.depth, spaceId: space.id, enabled: canEdit, store: store) { draggedId, zone in
                            Task { await movePage(draggedId, relativeTo: row.page, zone: zone) }
                        })
                        if row.id != rows.last?.id {
                            Divider().padding(.leading, 16 + CGFloat(row.depth) * 20)
                        }
                    }
                }
                .padding(.vertical, 6)
                .background(.themeCard, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            }
        }
    }

    @ViewBuilder
    private var recentCard: some View {
        AsyncContentView(state: recent.state, layout: .inline(), retry: { await loadRecent() }) { pages in
            if pages.isEmpty {
                ContentUnavailableView("Nothing here yet", systemImage: "clock", description: Text("Recently updated pages in this space show up here."))
                    .padding(.vertical, 20)
            } else if let runner {
                LazyVStack(spacing: 0) {
                    ForEach(pages) { page in
                        NavigationLink(value: PageSelection(page: page)) {
                            HStack(spacing: 10) {
                                PageIconView(icon: page.icon, size: 22, isBase: page.isBase == true)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(page.displayTitle).lineLimit(2)
                                    if let updatedAt = page.updatedAt {
                                        Text(updatedAt, format: .relative(presentation: .named))
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .contextMenu { PageActionsMenu(page: PageRef(page), runner: runner, canEdit: canEdit, exportOffReason: exportOffReason) }
                        .trashConfirmation(for: PageRef(page), runner: runner)
                        if page.id != pages.last?.id {
                            Divider().padding(.leading, 16)
                        }
                    }
                }
                .padding(.vertical, 6)
                .background(.themeCard, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            }
        }
    }

    // MARK: - Loading

    /// What the list leaves out of the space; the list's copy shows meanwhile and where it doesn't come.
    private func loadInfo() async {
        guard let ready = session.ready else { return }
        if let loaded = try? await session.load(Endpoints.Spaces.info(spaceId: space.id), of: ready) { info = loaded }
    }

    /// "Restore Space" (its admins): the space is active again, here and in the Spaces tab.
    private func restore() async {
        do {
            info = try await session.send(Endpoints.Spaces.unarchive(spaceId: space.id))
            runner?.toast = String(localized: "Space restored")
            await spaces.load()
        } catch {
            runner?.toast = error.userMessage
        }
    }

    /// The store needs the session and a loader, which exist only once the environment is available.
    private func configureStoreIfNeeded() {
        if runner == nil {
            runner = PageActionRunner(session: session, changes: changes)
        }
        guard !store.hasLoader, let ready = session.ready else { return }
        let spaceId = space.id
        let session = session
        store = PageTreeStore(spaceId: spaceId, cache: ready.cache) { parent, cursor in
            if let parent {
                return try await session.load(Endpoints.Pages.children(of: parent, cursor: cursor), of: ready)
            }
            return try await session.load(Endpoints.Pages.sidebar(spaceId: spaceId, cursor: cursor), of: ready)
        }
    }

    /// Reorders or reparents a page (`pages/move` with a fractional-index position, like the web client).
    private func movePage(_ pageId: String, relativeTo target: SidebarPage, zone: TreeDropZone) async {
        guard session.client != nil else { return }
        do {
            guard let move = try await store.placement(of: pageId, relativeTo: target, zone: zone) else { return }
            _ = try await session.send(Endpoints.Pages.move(pageId: pageId, position: move.position, parentPageId: move.parentPageId))
            store.moved(pageId, to: move.parentPageId, position: move.position)
            changes.pageChanged(in: space.id)
        } catch {
            runner?.toast = error.userMessage
        }
    }

    /// Creates an empty page and opens it for editing right away (title focused).
    private func createPage(parentPageId: String?) async {
        // The "+" beside the switcher, Cmd-N and every row's "+" land here: a second tap during the request must not
        // create a second page.
        guard !isCreatingPage, session.client != nil else { return }
        isCreatingPage = true
        defer { isCreatingPage = false }
        do {
            let created = try await session.send(Endpoints.Pages.create(spaceId: space.id, parentPageId: parentPageId, title: nil))
            // `pageChanged` below makes `onChange` reload the tree, including the expanded parent's children.
            if let parentPageId { store.setExpanded(parentPageId, true) }
            changes.pageChanged(in: space.id)
            var selection = PageSelection(page: created)
            selection.focusTitle = true
            navigation.open(selection)
        } catch {
            runner?.toast = error.userMessage
        }
    }

    private var newPageButton: some View {
        Group {
            if offersTemplates {
                // A tap creates a page at once; held, it offers a template, as Safari's "+" offers more.
                Menu {
                    Button("New Page from Template", systemImage: "doc.on.doc") { showsTemplates = true }
                } label: {
                    newPageLabel
                } primaryAction: {
                    Task { await createPage(parentPageId: nil) }
                }
                .menuStyle(.button)
            } else {
                Button {
                    Task { await createPage(parentPageId: nil) }
                } label: {
                    newPageLabel
                }
            }
        }
        .buttonStyle(.glassProminent)
        .buttonBorderShape(.circle)
        .disabled(isCreatingPage)
        .accessibilityLabel("New Page")
        .accessibilityIdentifier("space-new-page")
    }

    private var newPageLabel: some View {
        Image(systemName: "plus")
            .font(.body.weight(.semibold))
            .foregroundStyle(Color.onAccent)
            .frame(width: 20, height: 20)
    }

    /// A new page from a template at the top of the space, as the web's space menu creates it, with the values of its
    /// fields (Docmost 0.98); it opens.
    private func createPage(from template: PageTemplate, values: [String: String]?) async throws {
        let created = try await session.send(Endpoints.Templates.use(template: template, spaceId: space.id, variableValues: values))
        changes.pageChanged(in: space.id)
        navigation.open(PageSelection(page: created))
    }

    private func loadRecent() async {
        guard let ready = session.ready else { return }
        await recent.load { try await session.load(Endpoints.Pages.recent(spaceId: space.id, limit: 50), of: ready).items }
    }
}

/// Page tree row: indent guide lines, chevron, icon, title, menu and "+" for subpages.
private struct TreeRow: View {
    let row: PageTreeStore.Row
    let store: PageTreeStore
    let runner: PageActionRunner
    let canEdit: Bool
    let exportOffReason: String?
    let onAddSubpage: () -> Void

    private var page: SidebarPage { row.page }

    var body: some View {
        HStack(spacing: 4) {
            ForEach(0..<row.depth, id: \.self) { _ in
                Rectangle()
                    .fill(.quaternary)
                    .frame(width: 1)
                    .padding(.horizontal, 9.5)
            }
            disclosureButton
            NavigationLink(value: PageSelection(page: page)) {
                HStack(spacing: 8) {
                    PageIconView(icon: page.icon, isBase: page.isBase == true)
                    Text(page.displayTitle)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("page-\(page.id)")
            Menu {
                PageActionsMenu(page: PageRef(page), runner: runner, canEdit: canEdit && (page.canEdit ?? true), exportOffReason: exportOffReason)
            } label: {
                Image(systemName: "ellipsis")
                    .foregroundStyle(.secondary)
                    .frame(width: 30, height: 36)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("More")
            .trashConfirmation(for: PageRef(page), runner: runner)
            if canEdit {
                Button(action: onAddSubpage) {
                    Image(systemName: "plus")
                        .foregroundStyle(.secondary)
                        .frame(width: 30, height: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("New Subpage")
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, 8)
        .padding(.vertical, 2)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("tree-row-\(page.id)")
    }

    @ViewBuilder
    private var disclosureButton: some View {
        if store.isLoading(page.id) {
            ProgressView()
                .controlSize(.small)
                .frame(width: 24, height: 24)
        } else if page.mayHaveChildren {
            Button {
                Task { await store.toggle(page.id) }
            } label: {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(store.isExpanded(page.id) ? 90 : 0))
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(store.isExpanded(page.id) ? "Collapse" : "Expand")
        } else {
            Color.clear.frame(width: 24, height: 24)
        }
    }
}

/// Attaches the action dialogs only once the runner exists.
struct OptionalPageActionSheets: ViewModifier {
    let runner: PageActionRunner?

    func body(content: Content) -> some View {
        if let runner {
            content.pageActionSheets(runner)
        } else {
            content
        }
    }
}
