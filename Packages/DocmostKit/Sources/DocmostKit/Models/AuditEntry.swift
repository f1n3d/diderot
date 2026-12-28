import Foundation

/// One thing that happened in the workspace (`audit`, license feature `audit:logs`, owners only).
public struct AuditEntry: Decodable, Sendable, Hashable, Identifiable {
    public let id: String
    /// What happened, e.g. `space.member_added`.
    public let event: String
    public let createdAt: Date?
    public let ipAddress: String?
    /// Who did it; nil where the server itself did.
    public let actor: Party?
    /// What it happened to; not named for every kind, nor once it is gone.
    public let resource: Party?
    public let changes: Changes?

    /// The name of what it happened to: its own, else the one it had or got then.
    public var subject: String? { resource?.name ?? changes?.after?["name"]?.stringValue ?? changes?.before?["name"]?.stringValue }

    public struct Changes: Decodable, Sendable, Hashable {
        public let before: JSONValue?
        public let after: JSONValue?
    }

    public struct Party: Decodable, Sendable, Hashable {
        public let name: String?
    }
}

public struct AuditRetention: Decodable, Sendable, Hashable {
    public let retentionDays: Int
}
