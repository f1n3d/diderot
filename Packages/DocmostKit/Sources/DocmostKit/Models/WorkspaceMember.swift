import Foundation

/// Entry from `workspace/members`, `groups/members` or `spaces/members`, where a group can stand for its members.
public struct WorkspaceMember: Codable, Sendable, Hashable, Identifiable {
    public let id: String
    public let name: String?
    public let email: String?
    public let avatarUrl: String?
    public let role: String?
    /// Set for those who can't sign in any more; the server names them only to admins.
    public let deactivatedAt: Date?
    public let deletedAt: Date?
    /// "group" or "user", in a space only.
    public let type: String?
    /// How many people a group has.
    public let memberCount: Int?

    public var isGroup: Bool { type == "group" }

    public var displayName: String {
        if let name, !name.isEmpty { return name }
        return email ?? ""
    }
}

/// Entry from `workspace/invites`; it goes once the person has joined.
public struct WorkspaceInvitation: Decodable, Sendable, Hashable, Identifiable {
    public let id: String
    public let email: String
    public let role: String?
    /// A week after it was sent (Docmost 0.98).
    public let expiresAt: Date?
}

public struct InviteLink: Decodable, Sendable {
    public let inviteLink: String
}

/// Entry from `groups`.
public struct MemberGroup: Codable, Sendable, Hashable, Identifiable {
    public let id: String
    public let name: String
    public var description: String?
    public let isDefault: Bool?
    public let memberCount: Int?
}
