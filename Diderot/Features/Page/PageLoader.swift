import Foundation
import DocmostKit

/// Where a page comes from (`PageView`), in the session it loads in: its saved copy, shown at once, then the server's
/// page with its breadcrumbs and space, kept for the next time; and the document model made for it. Forgets what the
/// device keeps of a page gone for good.
struct PageLoader {
    /// The id the page was opened with (`PageSelection.pageId`): its id or slug id.
    let pageId: String
    /// The session the page loads in: its requests, its saved copies, its unsent changes.
    let owner: ReadySession
    let session: AppSession

    private var cache: DiskCache { owner.cache }

    /// The saved copy, with the document its unsent changes make (`UnsentChanges`) and its breadcrumbs.
    func saved() async -> (page: Page, unsent: PMNode?, breadcrumbs: [Breadcrumb])? {
        guard let page = await cache.read(Page.self, key: CacheKey.page(pageId)) else { return nil }
        let unsent = try? await owner.unsentChanges.read(PMNode.self, key: CacheKey.unsentDocument(page.id))
        return (page, unsent, await cache.read([Breadcrumb].self, key: CacheKey.breadcrumbs(page.id)) ?? [])
    }

    /// The server's page. One deleted for good or no longer shared throws that (`APIError.isGone`), in the app's language
    /// (the server's is English).
    func fetch() async throws -> Page {
        do {
            return try await session.load(Endpoints.Pages.info(pageId: pageId), of: owner)
        } catch let error as APIError where error.isGone {
            if case .forbidden = error { throw APIError.forbidden(message: String(localized: "You no longer have access to this page.")) }
            throw APIError.notFound(message: String(localized: "This page doesn't exist anymore."))
        }
    }

    /// Saves the server's page for the next time, under its id and its slug id (links use either).
    func keep(_ page: Page) async {
        await cache.write(page, key: CacheKey.page(page.id))
        if let slugId = page.slugId, slugId != page.id {
            await cache.write(page, key: CacheKey.page(slugId))
        }
    }

    /// Forgets a page gone for good: its saved copy (`stale`, the one shown), its breadcrumbs, its level in the page
    /// tree and, for a database, its views' rows.
    func forget(_ stale: Page?) async {
        guard let stale else { return }
        for key in [stale.id, stale.slugId].compactMap({ $0 }) {
            await cache.remove(key: CacheKey.page(key))
        }
        await cache.remove(key: CacheKey.breadcrumbs(stale.id))
        if let spaceId = stale.spaceId {
            await cache.remove(key: CacheKey.tree(spaceId: spaceId, parentPageId: stale.id))
        }
        if let base = await cache.read(Base.self, key: CacheKey.base(stale.id)) {
            for view in base.views { await cache.remove(key: CacheKey.baseView(stale.id, viewId: view.id)) }
            await cache.remove(key: CacheKey.base(stale.id))
        }
    }

    /// The page's breadcrumbs from the server, saved for the next time under `page`'s id; nil if they didn't come.
    func breadcrumbs(of page: Page?) async -> [Breadcrumb]? {
        guard let crumbs = try? await session.load(Endpoints.Pages.breadcrumbs(pageId: pageId), of: owner) else { return nil }
        if let id = page?.id { await cache.write(crumbs, key: CacheKey.breadcrumbs(id)) }
        return crumbs
    }

    /// The page's space, whose settings say whether readers may comment; nil if it didn't come.
    func space(of page: Page?) async -> Space? {
        guard let spaceId = page?.spaceId else { return nil }
        return try? await session.load(Endpoints.Spaces.info(spaceId: spaceId), of: owner)
    }

    /// Whether pages of `owner` ask before an edit takes their verification back: with the license feature
    /// `page:verification` on Docmost 0.98, whose edits take it back. 0.97 kept it, and its web didn't ask.
    static func checksVerification(on owner: ReadySession) -> Bool {
        owner.entitlements.has("page:verification") && owner.hasDocmost098Features
    }

    /// The page's verification from the server (`checksVerification`); none where the server has no enterprise code
    /// (404), nil where it didn't answer. Not kept with the saved copy: as on the web, only an answer since the page
    /// opened lets it edit (`PageView.checkVerification`).
    func verification(of page: Page) async -> PageVerification? {
        let none = PageVerification(status: "none")
        guard Self.checksVerification(on: owner) else { return none }
        do {
            return try await session.load(Endpoints.Pages.verificationInfo(pageId: page.id), of: owner)
        } catch APIError.notFound {
            return none
        } catch {
            AppLog.session.error("Page verification not checked: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// Where the page's verification stands when its model is made.
    enum Verification: Equatable {
        /// Nothing to ask: no license feature, no lock, or the person chose to edit through it.
        case open
        case locked(PageVerification.Lock)
        /// Not known yet on a server with the license feature: the engine waits, as its first sync sends unsent changes.
        case unknown
        /// The server didn't answer since the page opened: editing waits for it, as on the web, where only the first
        /// answer can pause it ("Editing is paused…").
        case unavailable
    }

    /// Why the page is read-only, nil where it can be edited.
    static func readOnlyReason(of page: Page, isOffline: Bool, newerServerVersion: String?, verification: Verification) -> DocumentModel.ReadOnlyReason? {
        if page.isInTrash { return .trash }
        if !page.canEdit { return .noPermission }
        if isOffline { return .offline }
        if let newerServerVersion { return .newerServer(newerServerVersion) }
        return switch verification {
        case .open: nil
        case .locked(let lock): .verified(lock)
        case .unknown: .checkingVerification
        case .unavailable: .verificationUnavailable
        }
    }

    /// Whether the page's open editor (`model`'s engine) stays as `page` loads again in `owner`, `verification` known: the
    /// page still takes edits, and the engine holds its changes where `owner` checks verification. An engine reads that only
    /// when it opens: one opened before returning to the app found the check turned on (a Docmost upgrade, a license
    /// change) would hold none, not on a reconnect after someone verified the page either. One that lost the right to edit
    /// stays read-only for good: the right back, the page gets a new one.
    static func keepsEditor(of model: DocumentModel, for page: Page, verification: Verification, on owner: ReadySession) -> Bool {
        page.canEdit && !page.isInTrash && verification == .open && model.readOnlyReason != .noPermission
            && (model.engine?.holdsChanges == true || !checksVerification(on: owner))
    }

    /// Whether the device keeps changes of the page that the server doesn't have; also where that can't be read.
    static func keepsChanges(of page: Page, in store: UnsentStore) async -> Bool {
        do { return try await store.readData(key: CacheKey.unsentChanges(page.id)) != nil } catch { return true }
    }

    /// The page's document model: editable with an engine, or read-only with the reason; nil for a database page, whose
    /// content is rows. `unsent`: the document with changes the server doesn't have yet, shown offline and until the
    /// engine's first sync (which sends them), not where they can't go. A page left open in the engine shortly before
    /// (`LiveDocuments`) starts from that document.
    func model(for page: Page, unsent: PMNode?, isOffline: Bool, verification: Verification, notices: AppNotices,
               changes: ContentChanges) -> DocumentModel? {
        if page.isBase == true { return nil }
        let reason = Self.readOnlyReason(of: page, isOffline: isOffline, newerServerVersion: owner.newerServerVersion, verification: verification)
        let engine = reason == nil ? WebDocumentEngine(session: session) : nil
        // Each connect's sync waits for the page's verification, also a reconnect's (`PageView.verifyHeld`).
        engine?.holdsChanges = Self.checksVerification(on: owner)
        let showsUnsent = reason == nil || reason == .offline || reason == .checkingVerification || reason == .verificationUnavailable
        return DocumentModel(page: page, initialDocument: document(of: page, unsent: showsUnsent ? unsent : nil), engine: engine, readOnlyReason: reason,
                             dependencies: dependencies(of: page, liveOwner: LiveDocuments.Owner(owner), notices: notices, changes: changes))
    }

    /// The same for a page just fetched, with its unsent changes as the device keeps them now. Not where the server has a
    /// later state: an engine that can't take the page sends them before it says so, and never hears they arrived.
    func document(of page: Page) async -> PMNode? {
        let key = CacheKey.unsentDocument(page.id)
        guard let written = await owner.unsentChanges.written(key: key),
              page.updatedAt.map({ $0 - owner.client.serverClockOffset <= written }) ?? true else { return document(of: page, unsent: nil) }
        return document(of: page, unsent: try? await owner.unsentChanges.read(PMNode.self, key: key))
    }

    /// What `page` shows until its engine sends its own: the document a page closed just now left (`LiveDocuments`),
    /// `unsent`, or the content as loaded.
    func document(of page: Page, unsent: PMNode?) -> PMNode? {
        LiveDocuments.document(for: page.id, owner: LiveDocuments.Owner(owner), newerThan: page.updatedAt,
                               serverClockOffset: owner.client.serverClockOffset)
            ?? unsent ?? PMNode(json: page.content ?? .null)
    }

    /// What the page's model needs from the session it loaded in. Its requests are that session's: once a switch (a link
    /// to another server) has replaced it, nothing goes out, as another server would get them.
    func dependencies(of page: Page, liveOwner: LiveDocuments.Owner?, notices: AppNotices, changes: ContentChanges) -> DocumentModel.Dependencies {
        let session = session, owner = owner
        var dependencies = DocumentModel.Dependencies(
            serverURL: owner.server.url, currentUserId: owner.currentUser.user.id, liveOwner: liveOwner,
            linkPreviews: session.linkPreviews, canCreateBases: owner.entitlements.has("bases"),
            hasDocmost097Features: owner.hasDocmost097Features, hasDocmost098Features: owner.hasDocmost098Features,
            unknownTypes: ReadySession.typesUnknown(to: owner.serverVersion)
        )
        dependencies.postAppNotice = { message in notices.post(message) }
        dependencies.suggest = { query in
            try await session.load(Endpoints.Search.suggest(query: query, users: true, pages: true, spaceId: page.spaceId, limit: 8), of: owner)
        }
        dependencies.lookUpPage = { slugId in try? await session.load(Endpoints.Pages.info(pageId: slugId), of: owner) }
        dependencies.createBase = { template in
            let base = try await session.send(Endpoints.Bases.create(parentPageId: page.id, template: template), on: owner)
            changes.pageChanged(in: page.spaceId)
            return base.id
        }
        dependencies.sendUpload = { file in
            try await session.perform(on: owner) { client in
                try await client.uploadAttachment(pageId: page.id, fileName: file.fileName, mimeType: file.mimeType, fileURL: file.fileURL)
            }
        }
        return dependencies
    }
}
