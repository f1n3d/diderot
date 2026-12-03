import Foundation

/// A page in a "Recently updated" block's list (Docmost 0.98.1's `pages/recently-updated`).
public struct RecentlyUpdatedPage: Codable, Sendable, Hashable, Identifiable {
    public let id: String
    public let slugId: String?
    public let title: String?
    public let icon: String?
    public let isBase: Bool?
    public let updatedAt: Date?
    public let spaceSlug: String?
    public let spaceName: String?
    public let lastEditorName: String?

    public init(id: String, slugId: String? = nil, title: String? = nil, icon: String? = nil, isBase: Bool? = nil,
                updatedAt: Date? = nil, spaceSlug: String? = nil, spaceName: String? = nil, lastEditorName: String? = nil) {
        self.id = id
        self.slugId = slugId
        self.title = title
        self.icon = icon
        self.isBase = isBase
        self.updatedAt = updatedAt
        self.spaceSlug = spaceSlug
        self.spaceName = spaceName
        self.lastEditorName = lastEditorName
    }

    public var displayTitle: String { PageTitle.display(title) }
}

/// The answer of `labels/query-pages` (Docmost 0.98.1): the pages, without pagination.
public struct LabeledPages: Codable, Sendable, Hashable {
    public let items: [LabeledPage]
}

/// A page in a "Pages by label" block's list.
public struct LabeledPage: Codable, Sendable, Hashable, Identifiable {
    public struct Space: Codable, Sendable, Hashable {
        public let id: String?
        public let name: String?
        public let slug: String?
    }

    public let id: String
    public let slugId: String?
    public let title: String?
    public let icon: String?
    public let isBase: Bool?
    /// `createdAt` when the block sorts by it; else `updatedAt`.
    public let updatedAt: Date?
    public let createdAt: Date?
    public let space: Space?
    /// By name; only when the block shows labels.
    public let labels: [String]?

    public init(id: String, slugId: String? = nil, title: String? = nil, icon: String? = nil, isBase: Bool? = nil,
                updatedAt: Date? = nil, createdAt: Date? = nil, space: Space? = nil, labels: [String]? = nil) {
        self.id = id
        self.slugId = slugId
        self.title = title
        self.icon = icon
        self.isBase = isBase
        self.updatedAt = updatedAt
        self.createdAt = createdAt
        self.space = space
        self.labels = labels
    }

    public var displayTitle: String { PageTitle.display(title) }
}
