import Foundation

extension Endpoints {
    public enum Spaces {
        /// Which of the user's spaces a list holds. Docmost 0.98 archives spaces and lists only active ones unless
        /// asked otherwise; older servers ignore it and list all.
        public enum Status: String, Encodable, Sendable {
            case active, archived, all
        }

        public struct ListBody: Encodable, Sendable {
            public var limit: Int?
            public var cursor: String?
            public var status: Status
        }

        /// Spaces the user is a member of, sorted by name; archived ones too unless `status` says otherwise.
        public static func list(_ pagination: PaginationOptions = PaginationOptions(), status: Status = .all) -> Endpoint<Paginated<Space>> {
            .post("spaces", body: ListBody(limit: pagination.limit, cursor: pagination.cursor, status: status))
        }

        public struct SpaceIdBody: Encodable, Sendable {
            public let spaceId: String
        }

        /// `spaceId` may be a UUID or a slug.
        public static func info(spaceId: String) -> Endpoint<Space> {
            .post("spaces/info", body: SpaceIdBody(spaceId: spaceId))
        }

        /// Restores an archived space (Docmost 0.98), for its admins; the answer is the space without its archive.
        public static func unarchive(spaceId: String) -> Endpoint<Space> {
            .post("spaces/unarchive", body: SpaceIdBody(spaceId: spaceId))
        }
    }

    public enum Pages {
        /// Root pages of a space or children of a page; `limit` is at most 100.
        public struct SidebarBody: Encodable, Sendable {
            public var spaceId: String?
            public var pageId: String?
            public var limit: Int?
            public var cursor: String?
        }

        public static func sidebar(spaceId: String, cursor: String? = nil, limit: Int = 100) -> Endpoint<Paginated<SidebarPage>> {
            .post("pages/sidebar-pages", body: SidebarBody(spaceId: spaceId, limit: limit, cursor: cursor))
        }

        public static func children(of pageId: String, cursor: String? = nil, limit: Int = 100) -> Endpoint<Paginated<SidebarPage>> {
            .post("pages/sidebar-pages", body: SidebarBody(pageId: pageId, limit: limit, cursor: cursor))
        }

        public struct PageIdBody: Encodable, Sendable {
            public let pageId: String
        }

        /// Root first, the page itself last. The envelope holds a plain array, not `Paginated`.
        public static func breadcrumbs(pageId: String) -> Endpoint<[Breadcrumb]> {
            .post("pages/breadcrumbs", body: PageIdBody(pageId: pageId))
        }

        public struct RecentlyUpdatedBody: Encodable, Sendable {
            public let spaceId: String
            public let scope: String
            /// Only with the scope `spaces`: with another scope the server answers no pages.
            public let spaceIds: [String]?
            public let excludeSpaceIds: [String]?
            public let labels: [String]?
            public let excludeLabels: [String]?
            public let match: String
            public let limit: Int
        }

        /// A "Recently updated" block's pages (Docmost 0.98.1), newest change first; `spaceId` is the page's own space,
        /// which the scope `current` means. A plain array, from the spaces the user may read.
        public static func recentlyUpdated(_ query: RecentlyUpdatedQuery, spaceId: String) -> Endpoint<[RecentlyUpdatedPage]> {
            .post("pages/recently-updated", body: RecentlyUpdatedBody(
                spaceId: spaceId, scope: query.scope.rawValue, spaceIds: query.scope == .spaces ? query.spaceIds : nil,
                excludeSpaceIds: query.excludeSpaceIds.isEmpty ? nil : query.excludeSpaceIds,
                labels: query.labels.isEmpty ? nil : query.labels,
                excludeLabels: query.excludeLabels.isEmpty ? nil : query.excludeLabels,
                match: query.match.rawValue, limit: query.limit
            ))
        }

        public struct RecentBody: Encodable, Sendable {
            public var spaceId: String?
            public var limit: Int?
            public var cursor: String?
        }

        /// Recently changed pages, workspace-wide or per space.
        public static func recent(spaceId: String? = nil, cursor: String? = nil, limit: Int = 20) -> Endpoint<Paginated<Page>> {
            .post("pages/recent", body: RecentBody(spaceId: spaceId, limit: limit, cursor: cursor))
        }

        public struct InfoBody: Encodable, Sendable {
            public let pageId: String
            public var format: String?
        }

        /// `pageId` may be a UUID or slugId. Without `format`, `content` comes back as JSON.
        public static func info(pageId: String, format: String? = nil) -> Endpoint<Page> {
            .post("pages/info", body: InfoBody(pageId: pageId, format: format))
        }

        /// A page's verification or approval (license feature `page:verification`), `{status: "none"}` without one; 404
        /// where the server has no enterprise code. `pageId` is the page's UUID: servers refuse a slug id with 400.
        public static func verificationInfo(pageId: String) -> Endpoint<PageVerification> {
            .post("pages/verification-info", body: PageIdBody(pageId: pageId))
        }

        /// Every page with a verification that the person may read.
        public static func verifications(cursor: String? = nil) -> Endpoint<Paginated<PageVerification.Listed>> {
            .post("pages/verifications", body: PaginationOptions(limit: 100, cursor: cursor))
        }
    }

    public enum Labels {
        public struct QueryPagesBody: Encodable, Sendable {
            public let labels: [String]
            public let match: String
            public let excludeLabels: [String]?
            public let scope: String
            public let spaceIds: [String]?
            public let pageId: String?
            public let sortBy: String
            public let sortDirection: String
            public let limit: Int
            public let excludeCurrentPage: Bool?
            public let showLabels: Bool
        }

        /// A "Pages by label" block's pages (Docmost 0.98.1). `pageId` is the page the block is on: the scope `current`
        /// means its space, and the block can leave it out of the list.
        public static func queryPages(_ query: PagesByLabelQuery, pageId: String?) -> Endpoint<LabeledPages> {
            .post("labels/query-pages", body: QueryPagesBody(
                labels: query.labels, match: query.match.rawValue,
                excludeLabels: query.excludeLabels.isEmpty ? nil : query.excludeLabels, scope: query.scope.rawValue,
                spaceIds: query.scope == .spaces ? query.spaceIds : nil, pageId: pageId, sortBy: query.sortBy.rawValue,
                sortDirection: query.ascending ? "asc" : "desc", limit: query.limit,
                excludeCurrentPage: pageId == nil ? nil : query.excludesCurrentPage, showLabels: query.showsLabels
            ))
        }
    }
}
