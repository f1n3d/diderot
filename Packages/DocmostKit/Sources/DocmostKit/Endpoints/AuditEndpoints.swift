import Foundation

extension Endpoints {
    /// The workspace's log, for its owners.
    public enum Audit {
        public struct ListBody: Encodable, Sendable {
            let limit = 50
            let cursor: String?
            let resourceType: String?
        }

        /// The newest first; `resourceType` (`user`, `space`, `page` …) asks for one kind only.
        public static func list(of resourceType: String? = nil, cursor: String? = nil) -> Endpoint<Paginated<AuditEntry>> {
            .post("audit", body: ListBody(cursor: cursor, resourceType: resourceType))
        }

        /// How long the server keeps an entry.
        public static var retention: Endpoint<AuditRetention> { .post("audit/retention") }
    }
}
