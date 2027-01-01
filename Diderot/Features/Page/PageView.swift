import SwiftUI
import UIKit
import PhotosUI
import UniformTypeIdentifiers
import DocmostKit

/// Reading and editing in one view: a tapped text block becomes an editor and changes go live through the engine;
/// read-only without write permission, in the trash, or offline.
struct PageView: View {
    @Environment(AppSession.self) private var session
    @Environment(ReaderNavigation.self) private var navigation
    @Environment(FavoritesStore.self) private var favorites
    @Environment(RecentlyOpenedStore.self) private var recentlyOpened
    @Environment(ContentChanges.self) private var changes
    @Environment(OfflineMonitor.self) private var offline
    @Environment(SpacesStore.self) private var spaces
    @Environment(AppNotices.self) private var notices
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.scenePhase) private var scenePhase
    /// Between `onAppear` and `onDisappear`: not under a pushed page or in another tab.
    @State private var isOnScreen = false
    let selection: PageSelection

    @State private var state: LoadState<Page> = .idle
    /// Pulls to refresh, for the page lists in the page (`pageRefreshes`).
    @State private var refreshes = 0
    @State private var model: DocumentModel?
    @State private var breadcrumbs: [Breadcrumb] = []
    @State private var position = ScrollPosition(edge: .top)
    @State private var toast: String?
    @State private var titleEdit = PageTitleEdit()
    @FocusState private var titleFocused: Bool
    /// The cover while it changes (`PageCoverBand`).
    @State private var coverEdit = PageCoverEdit()
    /// The session the page loaded in: an edited title waits in its store when that session ends (401) or a link switches
    /// to another server, as the page's text does.
    @State private var pageSession: ReadySession?
    // A debug launch opens the web layout or a sheet at once (`DOCMOST_DEBUG_WEB`, `DOCMOST_DEBUG_ROUTE`).
    #if DEBUG
    private static var launchesWebLayout: Bool { DebugLaunch.webLayout }
    private static var launchRoute: String? { DebugLaunch.route }
    #else
    private static let launchesWebLayout = false
    private static let launchRoute: String? = nil
    #endif
    @State private var showsWebLayout = PageView.launchesWebLayout
    @State private var webHTML: String?
    @State private var showsComments = PageView.launchRoute == "comments"
    @State private var comments: PageComments?
    /// Comment the sheet jumps to on open (tap on a highlighted passage).
    @State private var commentsFocusId: String?
    /// A link's comment, shown once the page has pushed in: a sheet asked for mid-push doesn't show.
    @State private var pendingCommentId: String?
    /// A new page's title takes the cursor once the page has pushed in: focus asked for mid-push is dropped.
    @State private var focusesTitle = false
    /// The new page's title had the cursor asked for: once, when it first shows editable, which may wait for the page's
    /// verification.
    @State private var askedTitleFocus = false
    /// The comment whose passage the page shows once the comments are gone ("Show on Page").
    @State private var revealsComment: String?
    /// A web page in the in-app browser (an integration mention's link).
    @State private var browsing: URL?
    /// The page's space; its settings say whether readers may comment.
    @State private var space: Space?
    /// The page's verification as the server last said it since the page opened (license feature `page:verification`).
    /// With a lock the page opens read-only and asks before editing, as the web does; until an answer, the engine waits.
    @State private var verification: PageVerification?
    /// When the server last said it: an engine's first connect within 5 s needs no other answer, as the web counts one
    /// that recent for a page being opened (`verifyHeld`).
    @State private var verifiedAt: Date?
    /// The first answer didn't come: editing waits for one, as on the web (`PageLoader.Verification.unavailable`).
    @State private var verificationUnavailable = false
    /// "Try Again" on a paused page is on its way.
    @State private var retriesVerification = false
    /// The lock the person chose to edit through ("Edit"), for as long as the page stays open, as on the web. A status
    /// that turns into another lock asks again.
    @State private var unlockedLock: PageVerification.Lock?
    @State private var verificationAsk: VerifiedPage.Ask?
    /// The page with changes the server doesn't have, from its saved copy or an editor closed for a lock: for a model
    /// made once the page may be edited, which shows it until the engine's first sync. Until then a verified page's
    /// banner says that they wait.
    @State private var keptUnsent: PMNode?
    @State private var showsHistory = PageView.launchRoute == "history"
    @State private var showsEmojiPicker = false
    @State private var showsAppendNote = false
    @State private var showsWebEditor = PageView.launchRoute == "webeditor"
    @State private var showsArrange = false
    /// The page for the presentation mode, as it was when it opened (as on the web).
    @State private var presentation: Presentation?
    @State private var showsAttachments = false
    @State private var showsShare = false
    /// Whether the page's public link opens, its own or that of a page above it (`PageSharing`); false until known.
    @State private var isPublic = false
    @State private var publicChecks = 0
    @State private var confirmsTrash = false
    @State private var showsPhotoPicker = false
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var showsCamera = false
    @State private var showsFileImporter = false
    /// Height of the page view below the navigation bar (ignoring the keyboard); sizes the trailing space.
    @State private var scrollHeight: CGFloat = 0
    @State private var find = PageFind()
    /// The templates for an empty page ("Get started with").
    @State private var showsTemplates = false
    #if DEBUG
    /// Test hook: counts full keyboard dismissals so UI tests can check the keyboard stays up across block switches.
    @State private var debugKeyboardHides = 0
    @State private var appliedDebugHooks = false
    #endif

    /// Content with navigation bar, toolbars and floating buttons.
    private var chrome: some View {
        AsyncContentView(state: state, retry: { await load(force: true) }) { page in
            Group {
                if page.isBase == true {
                    baseDocument(page)
                } else if showsWebLayout, let webHTML, let serverURL = session.server?.url {
                    WebLayoutView(html: webHTML, title: page.displayTitle, serverURL: serverURL, token: session.ready?.token)
                        .handlesLinks(handle)
                } else {
                    document(page)
                }
            }
            .background {
                AfterTransition {
                    guard let commentId = pendingCommentId else { return }
                    pendingCommentId = nil
                    openComments(focus: commentId)
                }
            }
        }
        .environment(\.renderContext, RenderContext(session: session, pageId: state.value?.id, spaceId: state.value?.spaceId))
        .environment(\.pageRefreshes, refreshes)
        .environment(\.linkPreviews, session.linkPreviews)
        .navigationTitle(state.value?.displayTitle ?? selection.title ?? "")
        .toolbarTitleDisplayMode(.inline)
        .toolbar {
            if let model {
                // Own capsule without glass: inside the shared glass group the pill sits askew at the left edge.
                // On an iPad at the left: right of the tab bar in the middle there isn't room for it and the buttons (11 inches
                // upright), and iOS put the comments and the page's menu into a menu of its own.
                ToolbarItem(placement: UIDevice.current.userInterfaceIdiom == .pad && horizontalSizeClass == .regular ? .topBarLeading : .topBarTrailing) {
                    StatusPill(model: model, compact: horizontalSizeClass == .compact)
                }
                .sharedBackgroundVisibility(.hidden)
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                if let model {
                    ForEach(model.participants.prefix(2)) { participant in
                        AvatarView(name: participant.name, avatarUrl: participant.avatarUrl, baseURL: session.server?.url, size: 22)
                    }
                }
                if let comments {
                    Button {
                        openComments(focus: nil)
                    } label: {
                        Label("Comments", systemImage: "bubble.left.and.bubble.right")
                    }
                    .badge(comments.openCount)
                    .accessibilityIdentifier("page-comments")
                }
                pageMenu
            }
            ToolbarItemGroup(placement: .keyboard) {
                if let model, model.active != nil {
                    EditorToolbar(model: model, sideBySide: horizontalSizeClass == .regular)
                        // A new bar each time editing starts. iOS keeps the last one while the keyboard is away: it came back with
                        // the row it had shown, and after the second time its questions came up at the top of the screen. Not
                        // each time it shows: after a callout's emoji keyboard it goes on with the callout's row.
                        .id(model.editingStarts)
                        .modifier(KeyboardBar())
                }
            }
            .sharedBackgroundVisibility(.hidden)
        }
        .overlay {
            if let model, model.uploads > 0 {
                ProgressView("Uploading…")
                    .padding(20)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            } else if model?.isCreatingBase == true {
                ProgressView("Creating database…")
                    .padding(20)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
        }
        .overlay(alignment: .bottomTrailing) {
            // Hidden, not removed, while editing: removing it while its menu still fades out makes SwiftUI rebuild the
            // view and re-parent the focused editor, which loses focus.
            if let model, model.isEditable, !showsWebLayout {
                let hidden = model.active != nil || find.isShown || model.selectsBlocks
                Menu {
                    AddBlockMenuContent(model: model)
                } label: {
                    Image(systemName: "plus")
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(Color.onAccent)
                        .frame(width: 52, height: 52)
                }
                .buttonStyle(.glassProminent)
                .buttonBorderShape(.circle)
                .padding(20)
                .accessibilityLabel("Add block")
                .accessibilityIdentifier("page-add-block")
                .opacity(hidden ? 0 : 1)
                .allowsHitTesting(!hidden)
                .accessibilityHidden(hidden)
            }
        }
    }

    /// The page's sheets, full-screen covers and pickers.
    private var presentations: some View {
        chrome
        .opensExternalLinks()
        .confirmationDialog("Paste As", isPresented: Binding { model?.pastedLink != nil } set: { if !$0 { model?.finishPastedLink(nil) } },
                            titleVisibility: .visible, presenting: model?.pastedLink) { link in
            if link.base != nil {
                Button("Inline Database") { model?.finishPastedLink(.embeddedBase) }
                Button("Mention") { model?.finishPastedLink(.mention) }
            } else {
                if link.allowsBlock { Button("Card") { model?.finishPastedLink(.card) } }
                Button("Mention") { model?.finishPastedLink(.mention) }
                Button("URL") { model?.finishPastedLink(.link) }
            }
        } message: { link in
            Text(link.url.absoluteString)
        }
        .linkSheet(item: $browsing) { url in
            SafariView(url: url).ignoresSafeArea()
        }
        .confirmationDialog("Link", isPresented: Binding { model?.mentionActions != nil } set: { if !$0 { model?.mentionActions = nil } },
                            titleVisibility: .hidden, presenting: model?.mentionActions) { target in
            if let url = target.webURL {
                Button("Open Link") { browsing = url }
            }
            if target.canShowAsCard {
                Button("Show as Card") { Task { await model?.showMention(target, as: .card) } }
            }
            Button("Show as URL") { Task { await model?.showMention(target, as: .link) } }
            Button("Remove", role: .destructive) {
                Task { await model?.removeMention(target) }
            }
        }
        .linkSheet(isPresented: $showsComments, onDismiss: dismissedComments) {
            if let page = state.value, let comments {
                CommentsView(page: page, comments: comments, canComment: canComment(on: page),
                             isSpaceAdmin: spaces.state.value?.first { $0.id == page.spaceId }?.role == .admin,
                             focusId: commentsFocusId, onShowInPage: { showInPage($0) },
                             onDeleted: { comment in
                                 // Only an inline comment marks a passage.
                                 if comment.isInline { await model?.removeMarks(ofComment: comment.id) }
                             },
                             onResolved: { comment, resolved in
                                 // The server marks it for those who may comment but not edit.
                                 if comment.isInline, page.canEdit { await model?.markComment(comment.id, resolved: resolved) }
                             })
                .handlesLinks { url, outside in
                    // Pages and anchors open on the page, so the comments make way; web links open over them.
                    switch LinkTarget.of(url, serverURL: session.server?.url) {
                    case .page, .anchor:
                        showsComments = false
                        handle(url, outside: outside)
                    case .user where session.ready?.hasDocmost098Features == true:
                        // A mention's profile (Docmost 0.98) opens on the page's stack too.
                        showsComments = false
                        handle(url, outside: outside)
                    case .user, .none: break
                    case .outside(let external): outside(external)
                    }
                }
            }
        }
        .linkSheet(isPresented: Binding(get: { model?.editsComment ?? false }, set: { model?.editsComment = $0 })) {
            if let model, let comments { InlineCommentSheet(model: model, comments: comments) }
        }
        .linkSheet(isPresented: $showsHistory) {
            if let page = state.value { HistoryView(page: page) }
        }
        .linkSheet(isPresented: $showsAppendNote) {
            if let page = state.value {
                AppendNoteSheet(page: page) { Task { await load(force: true) } }
            }
        }
        .linkSheet(isPresented: $showsArrange) {
            if let model { ArrangeSheet(model: model) }
        }
        .linkSheet(isPresented: $showsShare, onDismiss: { Task { await checkPublic() } }) {
            if let page = state.value { SharePageSheet(page: PageRef(page), canEdit: page.canEdit, session: session) }
        }
        .linkSheet(isPresented: $showsAttachments) {
            if let page = state.value { PageAttachmentsView(page: page, canDelete: canDeleteAttachments(of: page)) }
        }
        .linkSheet(isPresented: Binding(get: { model?.editsLink ?? false }, set: { model?.editsLink = $0 })) {
            if let model { LinkSheet(model: model) }
        }
        .linkSheet(item: Binding(get: { model?.editorSheet }, set: { model?.editorSheet = $0 }), onDismiss: { model?.editorSheetDismissed() }) { sheet in
            if let model { EditorSheetView(model: model, sheet: sheet) }
        }
        .linkSheet(item: Binding(get: { model?.sharedFile }, set: { model?.sharedFile = $0 })) { ShareSheet(items: [$0]) }
        .linkFullScreenCover(isPresented: $showsWebEditor) {
            if let page = state.value, let serverURL = session.server?.url, let token = session.ready?.token {
                WebEditorView(page: page, serverURL: serverURL, token: token) {
                    Task { await load(force: true) }
                    changes.pageChanged(in: page.spaceId)
                }
            }
        }
        // One photo for an image's "Replace".
        .photosPicker(isPresented: $showsPhotoPicker, selection: $photoItems, maxSelectionCount: model?.pendingMedia?.replacing == nil ? nil : 1,
                      matching: model?.pendingMedia?.action == .videos ? .videos : .images)
        .onChange(of: photoItems) { _, items in
            guard !items.isEmpty, let model else { return }
            let target = model.takeMediaTarget()
            photoItems = []
            model.upload(items.count, to: target) { try await UploadFile.photo(items[$0], server: $1) }
        }
        .linkFullScreenCover(item: $presentation) { presentation in
            PresentationView(pageId: presentation.pageId, spaceId: state.value?.spaceId, title: presentation.title, document: presentation.document) { url in
                handle(url, outside: OpenURLAction { _ in .discarded })
            }
        }
        .linkFullScreenCover(isPresented: $showsCamera) {
            CameraPicker { data in
                guard let model else { return false }
                let target = model.takeMediaTarget()
                return await model.upload(1, to: target) { try UploadFile.camera(data, server: $1) }.value
            } report: { notices.post($0) }
            .ignoresSafeArea()
        }
        .fileImporter(isPresented: $showsFileImporter, allowedContentTypes: importTypes, allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls):
                guard let model else { return }
                let target = model.takeMediaTarget()
                model.upload(urls.count, to: target) { try await UploadFile.file(at: urls[$0], server: $1) }
            case .failure(let error):
                toast = error.userMessage
                model?.cancelMedia()
            }
        }
        .onChange(of: model?.pendingMedia?.id) { _, _ in
            switch model?.pendingMedia?.action {
            case .images, .videos:
                showsPhotoPicker = true
            case .camera:
                // Offered only with a camera (`availableCommands`).
                showsCamera = true
            case .audio, .pdf, .attachment:
                showsFileImporter = true
            case nil: break
            }
        }
        .onChange(of: model?.requestsWebEditor) { _, requested in
            guard requested == true else { return }
            model?.requestsWebEditor = false
            showsWebEditor = true
        }
        .onChange(of: model?.notice) { _, notice in
            guard let notice else { return }
            toast = notice
            model?.notice = nil
        }
        .background {
            // "/emoji": the iOS emoji keyboard takes over; the chosen emoji is inserted at the cursor. Also a callout's icon.
            EmojiPickerField(isPresented: Binding(get: { model?.editsEmoji ?? false }, set: { if !$0 { model?.finishEmoji(.dismissed) } }),
                             identifier: "insert-emoji-field") { emoji in
                model?.finishEmoji(emoji.map(DocumentModel.EmojiAnswer.picked) ?? .removed)
            }
            .frame(width: 1, height: 1)
        }
    }

    var body: some View {
        presentations
        // The engine runs as a visible page while this page is on the screen (`EngineHost`).
        .background {
            if let page = model?.engine?.webPage { EngineHost(page: page) }
        }
        #if DEBUG
        // Beside the host, not in it: the answer is the engine's, whether or not the page shows it.
        .background {
            if DebugLaunch.readsEngineVisibility, let page = model?.engine?.webPage { EngineVisibilityProbe(page: page).id(ObjectIdentifier(page)) }
        }
        #endif
        .toast($toast)
        // Refreshes on every appearance, as the web does: coming back to a page deleted or unshared meanwhile shows that
        // instead of its old content, and a refresh cancelled by opening a subpage runs again.
        .task(id: selection.pageId) { await load(force: state.value != nil) }
        .task(id: state.value?.id) { await showUnsentTitle() }
        #if DEBUG
        .onChange(of: model?.isLive) { _, live in
            if let model, live == true, !appliedDebugHooks {
                appliedDebugHooks = true
                Task { await model.applyDebugHooks() }
            }
        }
        #endif
        .onChange(of: showsWebLayout) { _, enabled in
            if enabled { Task { await loadWebHTML() } }
        }
        .onChange(of: titleFocused) { _, focused in
            if focused { model?.deselectBlock() } else { commitTitle() }
        }
        // Back online: a page opened offline (read-only) becomes editable by itself; before, it stayed read-only until
        // pulled down or opened again.
        .onChange(of: offline.isOffline) { _, isOffline in
            if !isOffline, model?.readOnlyReason == .offline || model?.readOnlyReason == .verificationUnavailable {
                Task { await load(force: true) }
            }
        }
        // Returning to the app found the verification check turned on or off (a Docmost upgrade, a license change): the
        // page asks for its verification as on opening, so an editor built without the check doesn't take a
        // verification back, and the title doesn't wait for an answer nothing asks for.
        .onChange(of: checksVerification) { _, _ in
            Task { await load(force: true) }
        }
        .onChange(of: titleEdit.text) { old, _ in
            // Only while the user types: a title shown with a line break would otherwise be saved without it.
            if titleFocused, titleEdit.isTyped, titleEdit.takeReturn(after: old) { titleFocused = false }
        }
        // The app sends kept titles on its own (back online, back in the app): sent, this page's no longer waits.
        .onChange(of: changes.version) { _, _ in
            if titleEdit.unsent != nil { Task { await showUnsentTitle() } }
        }
        .onAppear {
            isOnScreen = true
            model?.resume()
            answerHeldChanges()
        }
        .onChange(of: model?.heldChanges) { answerHeldChanges() }
        // Back in the app: an editor that failed to open, or whose web process ended while opening, tries again.
        .onChange(of: scenePhase) { old, phase in
            if phase == .active { titleEdit.dropHeld(session: session) }
            if phase == .active, isOnScreen { model?.resume() }
            // A page paused for its verification asks again, as the web does once the browser is back.
            if phase == .active, isOnScreen, model?.readOnlyReason == .verificationUnavailable { Task { await load(force: true) } }
            // iOS may end the app in the background, and an app swiped away in the app switcher never gets there: keep
            // unsent changes as leaving the page would. A title being typed is held there, and goes from the background
            // (kept first, see `commitTitle`), also on a database page.
            if phase != .active {
                let savingTitle = !titleFocused ? nil : phase == .background ? commitTitle() : old == .active ? holdTitle() : nil
                BackgroundWork.run("Keep unsent changes") {
                    await model?.saveUnsentChanges()
                    await comments?.keepDraftNow()
                    await savingTitle?.value
                }
            }
        }
        .onDisappear {
            isOnScreen = false
            find.forgetSearched()
            // The page can leave while its title still has focus (no `onChange` then): save the edit, like the web.
            if titleFocused { commitTitle() }
            // The camera's full-screen cover is the page's own picker: the page stays live under it, for the photo.
            if showsCamera { model?.deactivate() } else { model?.leave(title: titleEdit.text) }
        }
        // No automatic keyboard avoidance (it jumps before centering runs); `CentersAboveKeyboard` handles the keyboard.
        .ignoresSafeArea(.keyboard, edges: .bottom)
        // Find bar outside of that: it sits above the keyboard and the document gets bottom space for it.
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if find.isShown {
                PageFindBar(find: find)
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { find.barMoved(to: $0) }
                    .onDisappear { find.barMoved(to: nil) }
                    // A changed document (the engine's sync, a collaborator's edit) is searched again. Here, not on the
                    // page: its body reads the document nowhere else, so with find closed it needn't run again, nor
                    // compare the old document with the new, at each engine event. Find opens with an empty query: the
                    // first key searches the document as it is then.
                    .onChange(of: model?.document) { _, _ in updateFind(restart: false) }
                    // A preview that arrives gives a mention the service's title, on the page and so in the matches.
                    // Read only while the bar shows: previews arrive as blocks scroll in, and with find closed the
                    // page's body needn't run again for each. By the titles alone: each search goes through the whole
                    // document, and a link being asked about, or one without a preview, changes nothing on the page.
                    // Previews load as their blocks are built: a mention in a block not built yet (in a collapsed
                    // toggle, further down) is searched by its address's title until then (BACKLOG).
                    .onChange(of: session.linkPreviews?.titles) { _, _ in updateFind(restart: false) }
            } else if let model, !showsWebLayout {
                BlockRangeBar(model: model)
            }
        }
        // No tab bar on iPhone pages: more room, and its Search tab (for pages) isn't needed here.
        .toolbar(UIDevice.current.userInterfaceIdiom == .phone ? .hidden : .automatic, for: .tabBar)
        // At each key, on the main thread: the blocks highlight the query as typed, and the bar counts the same (BACKLOG).
        .onChange(of: find.query) { _, _ in updateFind(restart: true) }
        .onChange(of: find.matchCase) { _, _ in updateFind(restart: true) }
        .onChange(of: model?.active?.ref) { _, _ in
            // Tapping into the text ends find; the user continues typing there.
            if model?.active != nil, find.isShown { find.close() }
        }
        #if DEBUG
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { note in
            // Count only real dismissals (keyboard leaves the screen). On device, iOS also sends "will hide" on a focus
            // change (frame stays) and when XCUITest types (hardware keyboard mode, only the keyboard toolbar stays).
            let end = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue ?? .zero
            let window = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
            if let window, window.convert(end, from: window.screen.coordinateSpace).minY >= window.bounds.maxY - 1 {
                debugKeyboardHides += 1
            }
        }
        .overlay(alignment: .topLeading) {
            Text(verbatim: "\(debugKeyboardHides)")
                .font(.system(size: 2))
                .opacity(0.02)
                .allowsHitTesting(false)
                .accessibilityIdentifier("debug-keyboard-hides")
        }
        #endif
    }

    // MARK: - Content

    private func baseDocument(_ page: Page) -> some View {
        BaseScreen(page: page, linkedRowId: selection.rowId) {
            VStack(alignment: .leading, spacing: 10) {
                if !breadcrumbs.isEmpty {
                    BreadcrumbsView(crumbs: breadcrumbs)
                }
                if page.isInTrash {
                    TrashBanner(page: page)
                }
                header(page)
            }
        }
    }

    private func document(_ page: Page) -> some View {
        ScrollView {
            VStack(spacing: 0) {
                PageCoverBand(page: page, edit: coverEdit, actions: coverActions(for: page))
                VStack(alignment: .leading, spacing: 14) {
                    if !breadcrumbs.isEmpty {
                        BreadcrumbsView(crumbs: breadcrumbs)
                    }
                    if page.isInTrash {
                        TrashBanner(page: page)
                    }
                    if case .verified(let lock) = model?.readOnlyReason, let verification {
                        VerifiedPageBanner(verification: verification, keepsChanges: keptUnsent != nil) {
                            verificationAsk = VerifiedPage.Ask(lock: lock, then: .edit)
                        }
                    }
                    if model?.readOnlyReason == .verificationUnavailable {
                        VerificationPausedBanner(retrying: retriesVerification) { Task { await retryVerification() } }
                    }
                    if let space, space.isArchived {
                        ArchivedSpaceNotice(space: space, restore: space.role == .admin ? { await restore(space) } : nil)
                    }
                    header(page)
                    Divider()
                    if let model {
                        if model.showsEmptyPlaceholder {
                            Text("This page is empty.")
                                .foregroundStyle(.secondary)
                        }
                        DocumentBody(model: model)
                        getStarted(model)
                    }
                }
                .padding()
                .frame(maxWidth: 760, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .center)
                // Space below the last block: tapping it puts the cursor at the end.
                Color.clear
                    .frame(height: trailingSpace)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        titleFocused = false
                        Task { await model?.activateTrailing() }
                    }
                    .accessibilityHidden(true)
            }
            .overlay(alignment: .topLeading) {
                if let model { PageEditor(model: model) }
            }
            .overlay {
                if let model { PageSelectionLayer(model: model) }
            }
            .coordinateSpace(.named(DocumentModel.documentSpace))
        }
        .scrollPosition($position, anchor: .top)
        .scrollDismissesKeyboard(.interactively)
        // A drag on the cover moves its image while it is being repositioned.
        .scrollDisabled(coverEdit.isRepositioning)
        // Here, not with the page's other sheets: that chain is at the type checker's limit.
        .modifier(TemplatePickerSheet(isPresented: $showsTemplates, spaceId: page.spaceId) { template, values in
            try await fill(page, with: template, values: values)
        })
        .modifier(CentersAboveKeyboard(model: $model, find: find, position: $position, scrollHeight: $scrollHeight))
        .alert(verificationAsk.map { VerifiedPage.title($0.lock) } ?? "", isPresented: Binding { verificationAsk != nil } set: {
            if !$0 { verificationAsk = nil }
        }, presenting: verificationAsk) { ask in
            Button("Edit") { unlock(ask) }
            Button("Cancel", role: .cancel) {}
        } message: { ask in
            Text(VerifiedPage.message(ask.lock))
        }
        .modifier(ReleasedActions(refresh: refresh, open: handle))
        .onTapGesture {
            // Tap on empty space: unfocus the title; an active block editor stays active, a selected image's menu goes.
            titleFocused = false
            model?.deselectBlock()
        }
        .environment(\.pageFind, find)
        .background {
            // ⌘F on a hardware keyboard.
            Button("Find on Page") { openFind() }
                .keyboardShortcut("f", modifiers: .command)
                .opacity(0)
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
        }
        // Outside `CentersAboveKeyboard`: the banner is part of the scroll view's safe area there, so centering above the
        // keyboard keeps the cursor below it.
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(spacing: 0) {
                if case .newerServer(let version) = model?.readOnlyReason {
                    // Meant so, not an error: a lock in gray instead of the red warning.
                    EditorMessageBanner(message: String(localized: "This server runs Docmost \(version); this version of the app supports up to \(ReadySession.newestSupportedVersion). To protect your content, pages are read-only here. You can edit them in the web editor."),
                                        symbol: "lock", tint: .secondary)
                }
                if let error = model?.errorMessage { EditorMessageBanner(message: error) }
                if let warning = model?.unsentWarning { EditorMessageBanner(message: warning) }
            }
        }
    }

    /// Generous space while editing so even the last block can be centered above the keyboard
    /// (the keyboard doesn't shrink the scroll area, see `ignoresSafeArea(.keyboard)`).
    private var trailingSpace: CGFloat {
        model?.isEditable == true ? max(240, scrollHeight * 0.7) : 80
    }

    // MARK: - Find on page

    private func openFind() {
        guard !showsWebLayout, model != nil else { return }
        titleFocused = false
        model?.deactivate()
        model?.deselectBlock()
        find.show()
    }

    private func updateFind(restart: Bool) {
        guard let model else { return }
        // The titles the page's text blocks show (`TextNodeView`), so find searches what they highlight.
        find.update(document: model.document, baseURL: session.server?.url, previewTitles: session.linkPreviews?.titles ?? [:],
                    restart: restart)
    }

    private func header(_ page: Page) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            AddCoverButton(page: page, edit: coverEdit, actions: coverActions(for: page))
            HStack(alignment: .top, spacing: 10) {
                Button {
                    titleFocused = false
                    model?.deactivate()
                    showsEmojiPicker = true
                } label: {
                    if let icon = page.icon, !icon.isEmpty {
                        Text(icon).font(.system(size: 36))
                    } else {
                        Image(systemName: page.isBase == true ? "tablecells" : "doc.text")
                            .font(.system(size: 28))
                            .foregroundStyle(.tertiary)
                    }
                }
                .buttonStyle(.plain)
                .disabled(!canEditMeta(page))
                .accessibilityLabel("Page icon")
                .accessibilityValue(page.icon ?? "")
                .accessibilityIdentifier("page-icon")
                .background {
                    // Opens the emoji keyboard; the typed emoji becomes the icon directly.
                    EmojiPickerField(isPresented: $showsEmojiPicker) { emoji in
                        Task { await setIcon(emoji) }
                    }
                    .frame(width: 1, height: 1)
                }
                if canEditMeta(page) {
                    TextField("Untitled", text: $titleEdit.text, axis: .vertical)
                        .font(.largeTitle.bold())
                        .foregroundStyle(.themeInk)
                        .focused($titleFocused)
                        .submitLabel(.done)
                        .accessibilityIdentifier("page-title")
                        .background {
                            AfterTransition {
                                guard focusesTitle else { return }
                                focusesTitle = false
                                titleFocused = true
                            }
                        }
                } else {
                    Text(titleEdit.unsent ?? page.displayTitle)
                        .font(.largeTitle.bold())
                        .foregroundStyle(.themeInk)
                        .textSelection(.enabled)
                        .accessibilityAddTraits(.isHeader)
                }
            }
            if titleEdit.unsent != nil {
                Group {
                    if case .locked = verificationGate {
                        // Sent, the title would take the verification back (`AppSession.sendUnsentTitles`).
                        Label("Not sent yet: the title goes to the server once you choose Edit.", systemImage: "icloud.and.arrow.up")
                    } else {
                        Label("Not sent yet: the title goes to the server once it can be reached.", systemImage: "icloud.and.arrow.up")
                    }
                }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("page-title-unsent")
            }
            // The name and time get a line of their own where the badges leave too little of one.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { badges(page); lastEdit(page) }
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) { badges(page) }
                    HStack(spacing: 8) { lastEdit(page) }
                }
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func badges(_ page: Page) -> some View {
        if let space = page.space {
            NavigationLink(value: SpaceRoute(spaceId: space.id)) {
                Chip(text: space.name ?? space.slug ?? "Space", symbol: "folder")
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("page-space")
        }
        // The page the space opens on (Docmost 0.98), as the web's badge says.
        if space?.homePage?.id == page.id {
            Chip(text: String(localized: "Home Page"), symbol: "house")
                .accessibilityHint("The page people see when they open this space.")
                .accessibilityIdentifier("page-home-badge")
        }
        if isPublic {
            Button { showsShare = true } label: { Chip(text: String(localized: "Public"), symbol: "globe") }
                .buttonStyle(.plain)
                .accessibilityHint("Anyone with the link can read a public page without signing in.")
                .accessibilityIdentifier("page-public-badge")
        }
    }

    @ViewBuilder
    private func lastEdit(_ page: Page) -> some View {
        if let editor = page.lastUpdatedBy?.name ?? page.creator?.name {
            Text(editor)
        }
        if let updatedAt = page.updatedAt {
            Text("·")
            Text("Updated \(updatedAt, format: .relative(presentation: .named))")
        }
    }

    private var pageMenu: some View {
        Menu {
            if let page = state.value {
                let isFavorite = favorites.isFavorite(pageId: page.id)
                Button(isFavorite ? "Remove from Favorites" : "Add to Favorites", systemImage: isFavorite ? "star.fill" : "star") {
                    Task { await favorites.togglePage(page.id) }
                }
                if page.isBase == true {
                    baseMenuItems(page)
                } else {
                    documentMenuItems(page)
                }
            }
        } label: {
            Label("More", systemImage: "ellipsis.circle")
        }
        .accessibilityIdentifier("page-more")
        .disabled(state.value == nil)
        // On the menu, not the page: iOS shows the confirmation as a popover from the view it's attached to.
        .confirmationDialog("Move this page and its subpages to the trash?", isPresented: $confirmsTrash, titleVisibility: .visible) {
            Button("Move to Trash", role: .destructive) { Task { await moveToTrash() } }
        }
    }

    /// Database (base) page: its document is empty and invisible in the web client, so offer nothing that writes to it.
    @ViewBuilder
    private func baseMenuItems(_ page: Page) -> some View {
        if page.canEdit {
            Divider()
            if page.isInTrash {
                Button("Restore from Trash", systemImage: "arrow.uturn.backward") { Task { await restore() } }
            } else {
                Button("Edit in Web Editor", systemImage: "pencil.and.scribble") { showsWebEditor = true }
                Button("Move to Trash", systemImage: "trash", role: .destructive) { confirmsTrash = true }
            }
        }
        if let url = webURL {
            Divider()
            Link(destination: url) { Label("Open in Browser", systemImage: "safari") }
            ShareLink(item: url) {
                Label("Share Link", systemImage: "square.and.arrow.up")
            }
        }
    }

    @ViewBuilder
    private func documentMenuItems(_ page: Page) -> some View {
        Button("Find on Page", systemImage: "text.magnifyingglass") { openFind() }
            .disabled(showsWebLayout)
        Button("Page History", systemImage: "clock.arrow.circlepath") { showsHistory = true }
        Button("Attachments", systemImage: "paperclip") { showsAttachments = true }
        Button("Presentation Mode", systemImage: "play.rectangle") { Task { await present(page) } }
        if page.canEdit {
            Divider()
            if page.isInTrash {
                Button("Restore from Trash", systemImage: "arrow.uturn.backward") { Task { await restore() } }
            } else {
                Button("New Subpage", systemImage: "doc.badge.plus") { Task { await createSubpage() } }
                if model?.isEditable == true {
                    Button("Arrange Blocks", systemImage: "arrow.up.arrow.down") { showsArrange = true }
                }
                Button("Append Note", systemImage: "text.append") {
                    // An appended note takes a verification back like any edit.
                    if case .locked(let lock) = verificationGate {
                        verificationAsk = VerifiedPage.Ask(lock: lock, then: .appendNote)
                    } else {
                        showsAppendNote = true
                    }
                }
                // Until the verification is known it could be one.
                .disabled(verificationGate == .unknown || verificationGate == .unavailable)
                Button("Edit in Web Editor", systemImage: "pencil.and.scribble") { showsWebEditor = true }
                Button("Move to Trash", systemImage: "trash", role: .destructive) { confirmsTrash = true }
            }
        }
        Divider()
        Toggle("Web Layout", systemImage: "globe", isOn: $showsWebLayout)
        let exportOff = ExportPolicy.offReason(workspace: session.ready?.currentUser.workspace, space: space)
        Button {
            Task { await copyMarkdown() }
        } label: {
            Label("Copy as Markdown", systemImage: "doc.on.doc")
            if let exportOff { Text(exportOff) }
        }
        .disabled(exportOff != nil)
        if let url = webURL {
            Link(destination: url) { Label("Open in Browser", systemImage: "safari") }
            // A page in the trash is never public.
            if page.isInTrash {
                ShareLink(item: url) {
                    Label("Share Link", systemImage: "square.and.arrow.up")
                }
            } else {
                Button("Share…", systemImage: "square.and.arrow.up") { showsShare = true }
            }
        }
    }

    /// Opens the presentation mode with the page as it is now, the text being typed included, as the web takes the
    /// live editor's content.
    private func present(_ page: Page) async {
        await model?.flush()
        model?.deactivate()
        let shownTitle: String? = canEditMeta(page) ? titleEdit.text : titleEdit.unsent ?? page.title
        presentation = Presentation(pageId: page.id, title: PageTitle.display(shownTitle),
                                    document: model.map { ContentParser.parse($0.document) } ?? ContentDocument(json: page.content))
    }

    /// As on the web: the server deletes a page's files since Docmost 0.97, only for space admins who may edit the page.
    private func canDeleteAttachments(of page: Page) -> Bool {
        session.ready?.hasDocmost097Features == true && page.canEdit && !page.isInTrash && !offline.isOffline
            && spaces.state.value?.first { $0.id == page.spaceId }?.role == .admin
    }

    /// Title and icon go through REST and need no engine.
    /// Offline the title and icon are read-only, like the text: a change couldn't be saved. On a verified page they wait
    /// for "Edit", as the text does: a rename takes the verification back too.
    private func canEditMeta(_ page: Page) -> Bool {
        page.canEdit && !page.isInTrash && !offline.isOffline && verificationGate == .open
    }

    // MARK: - Verification

    /// Whether the current session's pages ask before an edit takes their verification back (`PageLoader.checksVerification`).
    private var checksVerification: Bool {
        session.ready.map(PageLoader.checksVerification) ?? false
    }

    /// Where the page's verification stands for its editor (`PageLoader.Verification`).
    private var verificationGate: PageLoader.Verification {
        guard checksVerification else { return .open }
        guard let verification else { return verificationUnavailable ? .unavailable : .unknown }
        guard let lock = verification.lock, lock != unlockedLock else { return .open }
        return .locked(lock)
    }

    /// Takes the page's verification as the server says it. One that turns into another lock (verified again since, say)
    /// asks again, as the web's does.
    private func learn(_ new: PageVerification) {
        if new.lock != verification?.lock { unlockedLock = nil }
        verification = new
    }

    /// Asks whether the page is public, as the web does for each page it opens: `pages/info` doesn't say it.
    private func checkPublic() async {
        publicChecks += 1
        let check = publicChecks
        guard let page = state.value, page.isBase != true, !page.isInTrash else { return isPublic = false }
        let sharing = PageSharing(page: PageRef(page), session: session)
        await sharing.load()
        // Without an answer the badge stays as it was; one that a later check overtook is outdated.
        if check == publicChecks, sharing.state.value != nil { isPublic = sharing.publicURL != nil }
    }

    /// Asks the server for the page's verification. Only the first answer since the page opened can pause editing: one
    /// that doesn't come later keeps the last, as on the web.
    private func checkVerification(of page: Page, with loader: PageLoader) async {
        let answer = await loader.verification(of: page)
        // The page left meanwhile: nothing was answered.
        guard !Task.isCancelled else { return }
        if let answer {
            learn(answer)
            verifiedAt = .now
            verificationUnavailable = false
        } else if verification == nil {
            verificationUnavailable = true
        }
    }

    /// Takes the model's held connect (`DocumentModel.heldChanges`) and answers it.
    private func answerHeldChanges() {
        guard let model, let hold = model.takeHeldChanges() else { return }
        Task { await verifyHeld(hold, of: model) }
    }

    /// A connect of the page's engine holds its changes (`DocumentEngine.holdsChanges`): they go if the page is still
    /// editable. A reconnect asks the server again and takes back "Edit", as the web does after a lost connection: the
    /// page may have been verified again meanwhile. The first connect counts an answer of the last 5 s.
    private func verifyHeld(_ hold: EngineHold, of heldModel: DocumentModel) async {
        guard let page = state.value, let pageSession, model === heldModel else { return }
        if hold.connect > 1 { unlockedLock = nil }
        if VerifiedPage.asksFirst(hold, answeredAt: verifiedAt) {
            await checkVerification(of: page, with: PageLoader(pageId: selection.pageId, owner: pageSession, session: session))
        }
        guard model === heldModel, let page = state.value else { return }
        if verificationGate == .open {
            heldModel.releaseChanges(hold)
        } else {
            // Locked meanwhile, or "Edit" taken back: read-only, with its changes on the device until "Edit".
            apply(page: page)
        }
    }

    /// "Try Again" on a paused page: the page and its verification once more.
    private func retryVerification() async {
        retriesVerification = true
        defer { retriesVerification = false }
        await load(force: true)
    }

    /// "Edit" confirmed: the page becomes editable for as long as it stays open; a note goes on to its sheet, and a title
    /// kept for it goes out.
    private func unlock(_ ask: VerifiedPage.Ask) {
        unlockedLock = ask.lock
        if let page = state.value { apply(page: page) }
        if ask.then == .appendNote { showsAppendNote = true }
        if titleEdit.unsent != nil { Task { await showUnsentTitle() } }
    }

    /// What the header and menu change, in the session the page loaded in.
    private var edits: PageEdits? {
        guard let page = state.value, let pageSession else { return nil }
        return PageEdits(page: page, owner: pageSession, session: session, changes: changes)
    }

    private var webURL: URL? {
        guard let server = session.server?.url, let slugId = state.value?.slugId else { return nil }
        return ContentLinkRouter.webPageURL(server: server, slugId: slugId)
    }

    // MARK: - Loading

    /// The saved copy first, then the server's page (`PageLoader`), in the session current now: the page's from then on.
    private func load(force: Bool) async {
        // Back in the app while the license and version are asked for, the editor is built by their answer: whether it
        // holds the page's changes for its verification, whether it opens at all on a newer Docmost. Left meanwhile, the
        // page loads when it shows again.
        guard let ready = await session.readyOnceAnswered(), !Task.isCancelled else { return }
        pageSession = ready
        let loader = PageLoader(pageId: selection.pageId, owner: ready, session: session)
        if state.value == nil || force {
            if state.value == nil {
                if let saved = await loader.saved() {
                    keptUnsent = saved.unsent
                    apply(page: saved.page, unsent: saved.unsent)
                    breadcrumbs = saved.breadcrumbs
                } else {
                    state = .loading
                }
            }
            do {
                let page = try await loader.fetch()
                if PageLoader.checksVerification(on: ready) {
                    // A page with no saved copy shows while its verification is asked for; only its editor waits.
                    if state.value == nil { apply(page: page) }
                    await checkVerification(of: page, with: loader)
                }
                apply(page: page)
                if let document = await loader.document(of: page) { model?.loaded(document) }
                recentlyOpened.record(page)
                await loader.keep(page)
                #if DEBUG
                if let target = DebugLaunch.scrollBlockId {
                    position.scrollTo(id: target, anchor: .top)
                }
                #endif
            } catch let error as APIError where error.isGone {
                // Deleted for good or access removed: show that instead of the saved copy, and drop the copy.
                let stale = state.value
                model?.suspend()
                model = nil
                comments = nil
                find.close()
                state = .failed(error)
                recentlyOpened.remove(pageId: stale?.id ?? selection.pageId)
                await loader.forget(stale)
                return
            } catch is CancellationError {
                return
            } catch {
                // The saved copy stays, read-only until the server says the page's verification: as on the web, only an
                // answer lets the page edit.
                if verificationGate == .unknown, let page = state.value {
                    verificationUnavailable = true
                    apply(page: page)
                }
                if state.value == nil {
                    state = .failed(error)
                } else if offline.isOffline || ready.restoredOffline {
                    // The app's offline banner says it already.
                } else if case .network = error as? APIError {
                    toast = String(localized: "Offline – showing saved version")
                } else {
                    // Other server errors (e.g. 5xx): say so, as the web does; the saved copy stays.
                    toast = error.userMessage
                }
                return
            }
            if showsWebLayout { await loadWebHTML() }
        }
        if let crumbs = await loader.breadcrumbs(of: state.value) {
            breadcrumbs = crumbs
        }
        if let info = await loader.space(of: state.value) {
            space = info
            if let page = state.value { model?.canComment = canComment(on: page) }
        }
        await checkPublic()
    }

    /// Applies page data; builds a new model unless the current one has an engine and the page stays editable.
    /// `unsent`: the document with changes the server doesn't have yet (`UnsentChanges`). Shown offline and until the
    /// engine's first sync (which sends them), also if the server can't be reached; not where they can't go.
    private func apply(page: Page, unsent: PMNode? = nil) {
        let isFirst = state.value == nil
        state = .loaded(page)
        titleEdit.show(page, typing: titleFocused)
        if selection.focusTitle, !askedTitleFocus, canEditMeta(page) {
            askedTitleFocus = true
            focusesTitle = true
        }
        // A link to a comment: show it once the page is there.
        if isFirst, let commentId = selection.commentId, page.isBase != true {
            pendingCommentId = commentId
        }
        // Load comments right away for the button badge; database pages have none.
        if page.isBase != true, comments?.pageId != page.id {
            let store = PageComments.of(pageId: page.id, session: session)
            comments = store
            Task {
                await store.restoreDraft()
                await store.load()
            }
        }
        model?.canComment = canComment(on: page)
        // Turned into a database ("Get started with"): the text editor stops, the page shows the rows.
        if page.isBase == true, let model {
            model.suspend()
            self.model = nil
            return
        }
        if let model, let engine = model.engine {
            if let pageSession, PageLoader.keepsEditor(of: model, for: page, verification: verificationGate, on: pageSession) { return }
            // Trashed, edit rights lost since the cached state, or verified meanwhile: the collab server drops every edit,
            // or an edit would take the verification back, so rebuild read-only. Built before the verification check
            // turned on, the engine holds nothing: rebuilt, it holds. Edit rights back: rebuilt, it edits.
            keptUnsent = model.unsentDocument
            let closing = model.suspend()
            // The sync of a connect counts as unconfirmed too, and closing waits for confirmations on their way: what the
            // device keeps then says whether anything waits.
            if keptUnsent != nil, let pageSession {
                Task {
                    await closing.value
                    if await !PageLoader.keepsChanges(of: page, in: pageSession.unsentChanges) { keptUnsent = nil }
                }
            }
        }
        // A database page gets none: no document and no engine; its content is rows, not text.
        guard let pageSession, let created = PageLoader(pageId: selection.pageId, owner: pageSession, session: session)
            .model(for: page, unsent: unsent ?? keptUnsent, isOffline: offline.isOffline, verification: verificationGate,
                   notices: notices, changes: changes) else { return }
        if created.engine != nil { keptUnsent = nil }
        created.canComment = canComment(on: page)
        if created.dependencies.hasDocmost097Features, let previews = session.linkPreviews {
            // A pasted link is recognized only with the workspace's integrations known.
            Task { await previews.loadInstalled() }
        }
        // A read-only page gets a new model at each load, also on return from a linked page: the toggles opened and the
        // tabs chosen there stay.
        if let model { created.takeReaderState(of: model) }
        model = created
        // A page that loaded after it left the screen (e.g. offline, back online under a pushed page) connects when it
        // shows again (`onAppear`), not hidden.
        if isOnScreen {
            created.resume()
        }
    }

    /// "Restore Space" above a page of an archived space (its admins).
    private func restore(_ archived: Space) async {
        do {
            space = try await session.send(Endpoints.Spaces.unarchive(spaceId: archived.id))
            toast = String(localized: "Space restored")
            await spaces.load()
        } catch {
            toast = error.userMessage
        }
    }

    // MARK: - Comments

    private func canComment(on page: Page) -> Bool {
        Self.canComment(on: page, in: space, signedIn: session.ready != nil)
    }

    /// The server's rule (`validateCanComment`, also the web client's): with write permission, or as a reader when the
    /// space allows reader comments; never in the trash. The workspace role plays no part.
    static func canComment(on page: Page, in space: Space?, signedIn: Bool) -> Bool {
        signedIn && !page.isInTrash && (page.canEdit || space?.settings?["comments"]?["allowViewerComments"]?.boolValue == true)
    }

    private func openComments(focus commentId: String?) {
        commentsFocusId = commentId
        showsComments = true
    }

    private func dismissedComments() {
        commentsFocusId = nil
        // The page can only scroll once the sheet is gone; the passage is looked up then, in the page as it is.
        if let id = revealsComment {
            revealsComment = nil
            if let passage = passage(ofComment: id) { find.reveal(passage: passage) }
        }
    }

    /// Shows a comment's passage once the comments are gone (`dismissedComments`).
    private func showInPage(_ comment: PageComment) {
        revealsComment = comment.id
    }

    /// Where "Show on Page" goes, as find goes to a match: the text block holding the comment's mark, centered above the
    /// keyboard (the top-level block went to the middle of the screen, behind the keyboard). Where find doesn't look, the
    /// top-level block around the mark.
    private func passage(ofComment id: String) -> FindMatch? {
        guard let model else { return nil }
        return FindMatcher.passage(ofComment: id, in: model.document)
            ?? model.topLevel.first { $0.node.holdsComment(id) }.map { FindMatch(ref: $0.ref, occurrence: 0, topLevel: $0.ref) }
    }

    private func loadWebHTML() async {
        guard let edits else { return }
        do {
            webHTML = try await edits.content(as: "html")
        } catch is CancellationError {
        } catch {
            toast = error.userMessage
            showsWebLayout = false
        }
    }

    // MARK: - Actions

    /// Saves an edited title in the session the page loaded in (`PageTitleEdit.commit`).
    @discardableResult
    private func commitTitle() -> Task<Void, Never>? {
        guard let page = state.value, let pageSession else { return nil }
        return titleEdit.commit(page, in: pageSession, session: session, changes: changes,
                                sent: { await load(force: true) }, report: { toast = $0 })
    }

    private func holdTitle() -> Task<Void, Never>? {
        guard let page = state.value, let pageSession else { return nil }
        return titleEdit.hold(page, in: pageSession, session: session)
    }

    /// "Get started with" (`GetStartedRow`), as on the web: databases need the `bases` license feature, templates the
    /// `templates` one; without them it offers nothing.
    private var offersDatabases: Bool { session.ready?.entitlements.has("bases") == true }
    private var offersTemplates: Bool { session.ready?.entitlements.has("templates") == true }

    /// An empty page's "Get started with" (`GetStartedRow`).
    @ViewBuilder
    private func getStarted(_ model: DocumentModel) -> some View {
        if model.isEditable, model.isBlank, offersDatabases || offersTemplates {
            GetStartedRow(offersDatabases: offersDatabases, offersTemplates: offersTemplates, start: startWith)
        }
    }

    private func startWith(_ choice: GetStartedRow.Choice) {
        switch choice {
        case .database: Task { await convertToDatabase(template: nil) }
        case .kanban: Task { await convertToDatabase(template: "kanban") }
        case .template: showsTemplates = true
        }
    }

    /// Turns the empty page into a database, as the web's "Get started with" does; the page then shows its rows.
    private func convertToDatabase(template: String?) async {
        guard let edits else { return }
        do {
            try await edits.convertToDatabase(template: template)
            await load(force: true)
        } catch {
            toast = error.userMessage
        }
    }

    /// Fills the empty page with a template as the web does: its content, and its title if the page has none. On Docmost
    /// 0.98 the server fills in the fields and copies the template's files to the page first (`templates/apply`).
    private func fill(_ page: Page, with template: PageTemplate, values: [String: String]?) async throws {
        guard let model else { return }
        let full: PageTemplate
        if session.ready?.hasDocmost098Features == true {
            full = try await session.send(Endpoints.Templates.apply(template: template, pageId: page.id, variableValues: values))
        } else {
            full = template.content == nil ? try await session.send(Endpoints.Templates.info(templateId: template.id)) : template
        }
        guard await model.fill(with: full.content.flatMap(PMNode.init(json:))?.children ?? []) else {
            throw TemplateError.pageNotEmpty
        }
        if titleEdit.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, let templateTitle = full.title, !templateTitle.isEmpty {
            titleEdit.text = templateTitle
            commitTitle()
        }
    }

    /// Shows the page's kept title, and sends it right away if the server answers again.
    private func showUnsentTitle() async {
        let sent = await titleEdit.showUnsent(of: state.value, consented: unlockedLock, typing: { titleFocused },
                                              isOffline: { offline.isOffline }, session: session, changes: changes) { toast = $0 }
        if sent { await load(force: true) }
    }

    private func setIcon(_ emoji: String?) async {
        guard let edits else { return }
        do {
            try await edits.setIcon(emoji)
            await load(force: true)
        } catch {
            toast = error.userMessage
        }
    }

    /// The cover changes as the title and icon do (`canEditMeta`), on Docmost 0.98, which has covers; nil otherwise.
    private func coverActions(for page: Page) -> PageCoverActions? {
        guard canEditMeta(page), pageSession?.hasDocmost098Features == true, let edits else { return nil }
        return PageCoverActions(edits: edits, reload: { await load(force: true) }, report: { toast = $0 })
    }

    // MARK: - Media

    private var importTypes: [UTType] {
        switch model?.pendingMedia?.action {
        case .audio: [.audio]
        case .pdf: [.pdf]
        default: [.item]
        }
    }

    private func createSubpage() async {
        guard let edits else { return }
        do {
            if let next = try await edits.createSubpage() { navigation.open(next) }
        } catch {
            toast = error.userMessage
        }
    }

    private func copyMarkdown() async {
        guard let edits else { return }
        do {
            UIPasteboard.general.string = try await edits.content(as: "markdown")
            toast = String(localized: "Copied as Markdown")
        } catch {
            toast = error.userMessage
        }
    }

    private func moveToTrash() async {
        guard let edits else { return }
        do {
            // Queued like leaving the page: stopped beside it, an open still running would start the engine again.
            await model?.suspend().value
            model = nil
            try await edits.moveToTrash()
            toast = String(localized: "Moved to Trash")
            await load(force: true)
        } catch {
            toast = error.userMessage
            // Brings back the model stopped for the move, with the document `stop` kept; no request, so also offline.
            if model == nil, let current = state.value { apply(page: current) }
        }
    }

    private func restore() async {
        guard let edits else { return }
        do {
            try await edits.restore()
            toast = String(localized: "Page restored")
            await load(force: true)
        } catch {
            toast = error.userMessage
        }
    }

    private func refresh() async {
        guard model?.isEditable != true else { return }
        refreshes += 1
        await load(force: true)
        model?.resume()
    }

    // MARK: - Links

    /// A tapped link: pages, anchors, comments and atoms open here; links that leave the app go `outside`.
    private func handle(_ url: URL, outside: OpenURLAction) {
        let pageIds = [state.value?.slugId, state.value?.id, selection.pageId]
        switch PageLinkAction.action(for: url, serverURL: session.server?.url, pageIds: pageIds,
                                     opensProfiles: session.ready?.hasDocmost098Features == true) {
        case .showComment(let commentId):
            openComments(focus: commentId)
        case .editAtom(let block, let type, let index):
            model?.editAtom(blockIdentity: block, type: type, index: index)
        case .scroll(let anchor):
            scroll(to: anchor)
        case .anchor(let anchor):
            if model?.focusFootnote(dataId: anchor) == true { return }
            scroll(to: anchor)
        case .open(let selection):
            navigation.open(selection)
        case .showProfile(let userId):
            navigation.path.append(UserProfileRoute(userId: userId))
        case .outside(let external):
            outside(external)
        case .none:
            break
        }
    }

    private func scroll(to anchor: String) {
        guard let model, let id = Self.scrollTarget(for: anchor, in: model.document) else { return }
        withAnimation { position.scrollTo(id: id, anchor: .top) }
    }

    /// View id for a link to `#anchor` (a block's `id` or `data-id`, as on the web). Only footnotes and top-level
    /// blocks have view ids, so a nested target (heading in columns, toggle, table) scrolls to its top-level block.
    static func scrollTarget(for anchor: String, in document: PMNode) -> String? {
        let parsed = ContentParser.parse(document)
        // Footnotes first: the reference in the text has the same `data-id` as its footnote.
        if let footnote = parsed.anchors[anchor], parsed.footnotes.contains(where: { $0.id == footnote }) { return footnote }
        func contains(_ node: PMNode) -> Bool {
            node.string("id") == anchor || node.string("data-id") == anchor || node.children.contains(where: contains)
        }
        return NodeEntry.entries(document.children, parentPath: []).first { contains($0.node) }?.ref.anchorId
    }
}

/// Pull to refresh and links for content with a rich `TextEditor`, held only while it shows. SwiftUI keeps such an editor's
/// environment after the editor is gone, and with it these actions: they kept every page whose text was tapped, document and
/// all, until the app ended.
struct ReleasedActions: ViewModifier {
    let refresh: () async -> Void
    let open: (URL, OpenURLAction) -> Void
    @State private var held = Held()

    private final class Held {
        var refresh: (() async -> Void)?
        var open: ((URL, OpenURLAction) -> Void)?
    }

    func body(content: Content) -> some View {
        content
            .refreshable { [held] in await held.refresh?() }
            .handlesLinks { [held] url, outside in held.open?(url, outside) }
            .onAppear {
                held.refresh = refresh
                held.open = open
            }
            .onDisappear {
                held.refresh = nil
                held.open = nil
            }
    }
}
