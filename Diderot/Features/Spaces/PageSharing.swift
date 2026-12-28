import Foundation
import DocmostKit

/// Public sharing turned off by an admin: the workspace's setting first, then the space's, as exports (`ExportPolicy`).
/// The server then refuses new shares, and the ones there are don't open.
enum SharePolicy {
    /// Why pages of `space` can't be public, nil where they can.
    static func offReason(workspace: Workspace?, space: Space?) -> String? {
        if workspace?.settings?["sharing"]?["disabled"]?.boolValue == true {
            return String(localized: "Public sharing is turned off for the whole workspace.")
        }
        if space?.settings?["sharing"]?["disabled"]?.boolValue == true {
            return String(localized: "Public sharing is turned off for this space.")
        }
        return nil
    }
}

/// Whether a page is public on the web, and its changes (`SharePageSheet`).
@MainActor
@Observable
final class PageSharing {
    struct Status: Equatable {
        /// The page's own share, or that of a page above it shared with its subpages; nil where the page isn't public.
        var share: PageShare?
        /// Whether the link opens: an own share stays, without opening, while the page is restricted or sharing turned off.
        var opens = true
    }

    /// What the sheet's switches say.
    struct Settings: Equatable {
        var isPublic = false
        // Off at first: only what the person shares becomes public.
        var includeSubPages = false
        var searchIndexing = false
    }

    private(set) var state: LoadState<Status> = .idle
    /// What the person chose, until the server has answered: a switch would jump back meanwhile.
    private(set) var pending: Settings?
    private(set) var errorMessage: String?
    let page: PageRef
    private let session: AppSession
    private let owner: ReadySession?

    init(page: PageRef, session: AppSession) {
        self.page = page
        self.session = session
        owner = session.ready
    }

    var settings: Settings {
        if let pending { return pending }
        guard let share = state.value?.share else { return Settings() }
        return Settings(isPublic: true, includeSubPages: share.includeSubPages ?? false, searchIndexing: share.searchIndexing ?? false)
    }

    /// The page above whose share makes this page public: only there can that end.
    var sharedAbove: PageShare? {
        guard let share = state.value?.share, share.pageId != page.id else { return nil }
        return share
    }

    var publicURL: URL? {
        guard let status = state.value, status.opens, let share = status.share, let slugId = page.slugId, let owner else { return nil }
        return ContentLinkRouter.publicPageURL(server: owner.server.url, shareKey: share.key, slugId: slugId)
    }

    /// Why the page is public without a share of its own, or its share opens nothing; nil otherwise.
    var notice: String? {
        if let above = sharedAbove {
            return String(localized: "Public because “\(above.sharedPage?.displayTitle ?? "")” is shared with its subpages.")
        }
        if state.value?.opens == false {
            return String(localized: "The public link doesn't open now: access to this page is restricted, or public sharing is turned off.")
        }
        return nil
    }

    func load() async {
        guard let owner else { return }
        if state.value == nil { state = .loading }
        do {
            state = .loaded(try await status(owner))
        } catch is CancellationError {
        } catch {
            state = .failed(error)
        }
    }

    private func status(_ owner: ReadySession) async throws -> Status {
        let share: PageShare
        do {
            share = try await session.load(Endpoints.Shares.forPage(pageId: page.id), of: owner)
        } catch APIError.unexpectedPayload {
            return Status()
        }
        do {
            _ = try await session.load(Endpoints.Shares.publicPage(pageId: page.id), of: owner)
            return Status(share: share)
        } catch let error as APIError where error.isGone {
            return share.pageId == page.id ? Status(share: share, opens: false) : Status()
        }
    }

    /// Sends `wanted` and asks for the status again, also after an error: the server may have taken the change. Without
    /// an answer the sheet says so, never that a page isn't public which may be. A page no longer shared itself can still
    /// be public through one above it.
    func change(to wanted: Settings) async {
        guard pending == nil, sharedAbove == nil, let owner, let status = state.value else { return }
        let shown = settings
        pending = wanted
        defer { pending = nil }
        errorMessage = nil
        do {
            if let share = status.share {
                if wanted.isPublic {
                    // Only what the person changed: the rest could bring back what someone else turned off meanwhile.
                    _ = try await session.send(Endpoints.Shares.update(
                        shareId: share.id,
                        includeSubPages: wanted.includeSubPages == shown.includeSubPages ? nil : wanted.includeSubPages,
                        searchIndexing: wanted.searchIndexing == shown.searchIndexing ? nil : wanted.searchIndexing), on: owner)
                } else {
                    _ = try await session.send(Endpoints.Shares.delete(shareId: share.id), on: owner)
                }
            } else if wanted.isPublic {
                _ = try await session.send(Endpoints.Shares.create(
                    pageId: page.id, includeSubPages: wanted.includeSubPages, searchIndexing: wanted.searchIndexing), on: owner)
            }
        } catch {
            errorMessage = error.userMessage
        }
        await load()
        // The status that didn't come says why itself.
        if state.value == nil { errorMessage = nil }
    }
}
