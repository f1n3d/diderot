import Foundation

/// Keys in a server's offline cache (`DiskCache`) and in its unsent changes (`UnsentChanges`).
nonisolated enum CacheKey {
    static let currentUser = "users/me"
    static let entitlements = "workspace/entitlements"
    /// The server's last known Docmost version.
    static let serverVersion = "version"
    /// What a start without network reads (`AppSession.restore`). Photos and PDFs share the cache, and `DiskCache.prune`
    /// keeps these whatever their age and the cache's size.
    static let offlineStart: Set<String> = [currentUser, entitlements, serverVersion]
    static let spaces = "spaces"
    static let recent = "pages/recent"
    static let favorites = "favorites"
    static let recentlyOpened = "recentlyOpened"
    static func page(_ id: String) -> String { "page/\(id)" }
    /// Yjs state with changes the server hadn't confirmed when the page closed (in `UnsentChanges`).
    static func unsentChanges(_ pageId: String) -> String { "unsent/\(pageId)" }
    /// The document with them, shown while offline.
    static func unsentDocument(_ pageId: String) -> String { "unsentDocument/\(pageId)" }
    /// Page titles the server didn't get, by page id (`UnsentTitle`).
    static let unsentTitles = "unsentTitles"
    /// Database fields the server didn't get, by `UnsentCell.key`.
    static let unsentCells = "unsentCells"
    /// What is still being typed as the app leaves the front (`HeldInput`).
    static let heldInput = "heldInput"
    /// The note being written for the page in "Append Note" (`NoteDraft`).
    static func noteDraft(_ pageId: String) -> String { "noteDraft/\(pageId)" }
    /// The comment or reply being written on the page (`PageComments.draft`).
    static func commentDraft(_ pageId: String) -> String { "commentDraft/\(pageId)" }
    /// The comment being written on a passage of the page (`PageComments.inlineDraft`).
    static func inlineCommentDraft(_ pageId: String) -> String { "inlineCommentDraft/\(pageId)" }
    static func breadcrumbs(_ pageId: String) -> String { "breadcrumbs/\(pageId)" }
    static func base(_ pageId: String) -> String { "base/\(pageId)" }
    static func baseView(_ pageId: String, viewId: String) -> String { "base/\(pageId)/view/\(viewId)" }
    static func tree(spaceId: String, parentPageId: String?) -> String { "tree/\(spaceId)/\(parentPageId ?? "root")" }
}
