import Foundation

/// A workspace announcement (license feature `announcements`, Docmost 0.98): a line of rich text the web shows as a
/// colored bar across the top of the workspace while it runs (`ee/announcement`).
public struct Announcement: Codable, Sendable, Hashable, Identifiable {
    public let id: String
    /// `info`, `success`, `warning`, `critical` or `neutral`: the bar's icon.
    public let type: String?
    /// `blue`, `green`, `yellow`, `red`, `purple`, `gray` or `black`: the bar's colors.
    public let color: String?
    /// A document of one paragraph: text with bold, italic, underline and links.
    public let content: JSONValue?
    public let isDismissible: Bool?
    /// The time it runs, by the server's clock; open-ended where nil.
    public let startsAt: Date?
    public let endsAt: Date?
    /// What only the admins' list names: the title it goes by there, who sees it (`members`, or `everyone`: public pages
    /// too), and `scheduled`, `active` or `archived`.
    public let title: String?
    public let audience: String?
    public let status: String?
}

/// An announcement as an admin writes it.
public struct AnnouncementDraft: Encodable, Sendable, Hashable {
    public var title = ""
    public var type = "info"
    public var color = "blue"
    public var content: JSONValue = .null
    public var isDismissible = true
    public var audience = "members"
    /// Now where nil, and without end.
    public var startsAt: Date?
    public var endsAt: Date?
    /// Whether it may take another one's time: the one that starts later ends the other. Else that is a 409, which also
    /// answers where the other has a fixed end and the two overlap.
    public var replace = false

    public init() {}

    public init(_ announcement: Announcement) {
        title = announcement.title ?? ""
        type = announcement.type ?? type
        color = announcement.color ?? color
        content = announcement.content ?? .null
        isDismissible = announcement.isDismissible ?? false
        audience = announcement.audience ?? audience
        startsAt = announcement.startsAt
        endsAt = announcement.endsAt
    }

    private enum CodingKeys: CodingKey { case title, type, color, content, isDismissible, audience, startsAt, endsAt, replace }

    /// With null for a time that isn't set: left out, a changed announcement would keep the one it had.
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(title, forKey: .title)
        try container.encode(type, forKey: .type)
        try container.encode(color, forKey: .color)
        try container.encode(content, forKey: .content)
        try container.encode(isDismissible, forKey: .isDismissible)
        try container.encode(audience, forKey: .audience)
        try container.encode(startsAt, forKey: .startsAt)
        try container.encode(endsAt, forKey: .endsAt)
        if replace { try container.encode(true, forKey: .replace) }
    }
}

/// Response of `announcements/visible`: the announcements the person may see, and the server's time, by which they run.
public struct VisibleAnnouncements: Codable, Sendable, Hashable {
    public let now: Date?
    public let items: [Announcement]
}
