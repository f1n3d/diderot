import Foundation

extension Endpoints {
    /// Workspace announcements (license feature `announcements`, Docmost 0.98). 404 where the server has no enterprise
    /// code.
    public enum Announcements {
        public static var visible: Endpoint<VisibleAnnouncements> { .post("announcements/visible") }

        /// All of them, archived ones too. This and what follows is for admins.
        public static func list(cursor: String? = nil) -> Endpoint<Paginated<Announcement>> {
            .post("announcements", body: ListBody(cursor: cursor))
        }

        public struct ListBody: Encodable, Sendable {
            let status = "all"
            let limit = 100
            let cursor: String?
        }

        public static func create(_ draft: AnnouncementDraft) -> Endpoint<Announcement> {
            .post("announcements/create", body: draft)
        }

        public static func update(id: String, to draft: AnnouncementDraft) -> Endpoint<Announcement> {
            .post("announcements/update", body: UpdateBody(id: id, draft: draft))
        }

        public struct UpdateBody: Encodable, Sendable {
            let id: String
            let draft: AnnouncementDraft

            private enum CodingKeys: CodingKey { case announcementId }

            public func encode(to encoder: any Encoder) throws {
                try draft.encode(to: encoder)
                var container = encoder.container(keyedBy: CodingKeys.self)
                try container.encode(id, forKey: .announcementId)
            }
        }

        /// Takes it off the pages; it can come back.
        public static func archive(id: String) -> Endpoint<NoContent> {
            .post("announcements/archive", body: ["announcementId": id])
        }

        public static func unarchive(id: String) -> Endpoint<NoContent> {
            .post("announcements/unarchive", body: ["announcementId": id])
        }

        /// Only an archived one (400 else).
        public static func delete(id: String) -> Endpoint<NoContent> {
            .post("announcements/delete", body: ["announcementId": id])
        }
    }
}
