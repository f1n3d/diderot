import Foundation

/// A key other programs reach the workspace with, as the person who made it (license feature `api:keys`).
public struct APIKey: Decodable, Sendable, Hashable, Identifiable {
    public let id: String
    public let name: String
    /// The key itself: the server names it once, when it is made.
    public let token: String?
    /// `read` and `write`; nil on a server without them (before Docmost 0.98), where every key does both.
    public let scopes: [String]?
    public let expiresAt: Date?
    public let lastUsedAt: Date?
    public let creator: Creator?

    public struct Creator: Decodable, Sendable, Hashable {
        public let id: String?
        public let name: String?
    }

    public var isReadOnly: Bool { scopes.map { !$0.contains("write") } ?? false }
}
