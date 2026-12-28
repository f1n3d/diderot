import Foundation

public enum WorkspaceRole: String, Sendable, Hashable, Codable {
    case owner, admin, member
}

public struct User: Codable, Sendable, Hashable, Identifiable {
    public let id: String
    public let email: String
    public let name: String?
    public let avatarUrl: String?
    public let role: String?
    /// The time zone Docmost keeps for the user (an IANA name), which the web sets from the browser's; `users/me` only.
    public let timezone: String?
    /// The person's preferences, e.g. `notifications`; `users/me` only, nil where none were set.
    public let settings: JSONValue?
    /// Signed up through SSO: the password is one the server made up, which the person doesn't know. `users/me` only.
    public let hasGeneratedPassword: Bool?

    public var workspaceRole: WorkspaceRole {
        role.flatMap(WorkspaceRole.init(rawValue:)) ?? .member
    }

    public var displayName: String {
        name?.isEmpty == false ? name! : email
    }

    public func receives(_ notification: EmailNotification) -> Bool {
        settings?["notifications"]?[notification.rawValue]?.boolValue ?? true
    }
}

/// Abbreviated user as embedded in `creator`, `lastUpdatedBy`, `actor`, etc.
public struct UserRef: Codable, Sendable, Hashable, Identifiable {
    public let id: String
    public let name: String?
    public let avatarUrl: String?

    public init(id: String, name: String?, avatarUrl: String?) {
        self.id = id
        self.name = name
        self.avatarUrl = avatarUrl
    }
}

/// Response of `POST /api/users/me`.
public struct CurrentUser: Codable, Sendable, Hashable {
    public var user: User
    public var workspace: Workspace
}
