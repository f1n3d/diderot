import Foundation

extension Endpoints {
    /// Pages public on the web (observed on Docmost 0.96 to 0.98.2). `pageId` is the page's UUID.
    public enum Shares {
        /// The shared pages the person may read in their spaces, the last changed first. A restricted page is among
        /// them, though its link doesn't open.
        public static func list(_ options: PaginationOptions = .init()) -> Endpoint<Paginated<PageShare>> {
            .post("shares", body: options)
        }

        /// The page's own share, or that of a page above it shared with its subpages. The answer has no data where there
        /// is none (`APIError.unexpectedPayload`). It also names a share the page doesn't show through, as a restricted
        /// page or one below it: `publicPage` tells.
        public static func forPage(pageId: String) -> Endpoint<PageShare> {
            .post("shares/for-page", body: Pages.PageIdBody(pageId: pageId))
        }

        /// The page as its public link shows it, asked for signed out as its readers are; 404 where it isn't public.
        public static func publicPage(pageId: String) -> Endpoint<NoContent> {
            .post("shares/page-info", body: Pages.PageIdBody(pageId: pageId), requiresAuth: false)
        }

        public struct CreateBody: Encodable, Sendable {
            public let pageId: String
            public let includeSubPages: Bool
            public let searchIndexing: Bool
        }

        /// A page that has a share already keeps it as it is.
        public static func create(pageId: String, includeSubPages: Bool, searchIndexing: Bool) -> Endpoint<PageShare> {
            .post("shares/create", body: CreateBody(pageId: pageId, includeSubPages: includeSubPages, searchIndexing: searchIndexing))
        }

        public struct UpdateBody: Encodable, Sendable {
            public let shareId: String
            public let includeSubPages: Bool?
            public let searchIndexing: Bool?
        }

        /// What is nil stays as it is on the server, where someone else may have changed it meanwhile.
        public static func update(shareId: String, includeSubPages: Bool? = nil, searchIndexing: Bool? = nil) -> Endpoint<PageShare> {
            .post("shares/update", body: UpdateBody(shareId: shareId, includeSubPages: includeSubPages, searchIndexing: searchIndexing))
        }

        public struct ShareIdBody: Encodable, Sendable {
            public let shareId: String
        }

        /// Its link stops working at once.
        public static func delete(shareId: String) -> Endpoint<NoContent> {
            .post("shares/delete", body: ShareIdBody(shareId: shareId))
        }
    }
}
