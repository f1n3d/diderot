import Foundation

/// A public link: the page `pageId`, with `includeSubPages` those below it too, readable on the web without signing in.
public struct PageShare: Decodable, Sendable, Hashable, Identifiable {
    public let id: String
    /// Names the share in its web address (`/share/<key>/p/<slug>`); a page shared again gets another.
    public let key: String
    public let pageId: String
    public let includeSubPages: Bool?
    /// Whether search engines may list it.
    public let searchIndexing: Bool?
    /// The page `pageId` names; `shares/for-page` only.
    public let sharedPage: PageRef?
    public let spaceId: String?
    public let createdAt: Date?
    /// The page, its space and who shared it; `shares` (the list) only.
    public let page: PageRef?
    public let space: SpaceRef?
    public let creator: UserRef?
}
