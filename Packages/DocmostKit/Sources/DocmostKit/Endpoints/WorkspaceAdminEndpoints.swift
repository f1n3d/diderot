import Foundation

/// What admins switch on or off for the whole workspace. A switch the server's license doesn't have gets a 403.
public enum WorkspaceSwitch: String, CaseIterable, Sendable {
    case allowMemberTemplates, allowPersonalSpaces, disablePublicSharing, disableExport
    case enforceMfa, restrictApiToAdmins
    case aiSearch, generativeAi, aiChat, aiChatReadOnly, aiChatWorkspaceKnowledgeOnly, mcpEnabled, enforceMcpOauth

    /// Where the workspace's settings keep it; nil for what the workspace itself has.
    var path: (String, String)? {
        switch self {
        case .enforceMfa: nil
        case .restrictApiToAdmins: ("api", "restrictToAdmins")
        case .aiSearch: ("ai", "search")
        case .generativeAi: ("ai", "generative")
        case .aiChat: ("ai", "chat")
        case .aiChatReadOnly: ("ai", "chatReadOnly")
        case .aiChatWorkspaceKnowledgeOnly: ("ai", "chatWorkspaceKnowledgeOnly")
        case .mcpEnabled: ("ai", "mcp")
        case .enforceMcpOauth: ("ai", "enforceMcpOauth")
        case .allowMemberTemplates: ("templates", "allowMemberTemplates")
        case .allowPersonalSpaces: ("spaces", "allowPersonal")
        case .disablePublicSharing: ("sharing", "disabled")
        case .disableExport: ("export", "disabled")
        }
    }

    /// The license feature it needs.
    public var feature: String {
        switch self {
        case .allowMemberTemplates, .disablePublicSharing: "security:settings"
        case .allowPersonalSpaces: "spaces:personal"
        case .disableExport: "export:controls"
        case .enforceMfa: "mfa"
        case .restrictApiToAdmins: "api:keys"
        case .aiSearch, .generativeAi, .aiChat: "ai"
        case .aiChatReadOnly, .aiChatWorkspaceKnowledgeOnly: "ai:controls"
        case .mcpEnabled: "mcp"
        case .enforceMcpOauth: "mcp:controls"
        }
    }
}

extension Workspace {
    public func isOn(_ setting: WorkspaceSwitch) -> Bool {
        guard let path = setting.path else { return enforceMfa == true }
        return settings?[path.0]?[path.1]?.boolValue == true
    }

    /// The language of new members and shared pages on the web (Docmost 0.98).
    public var defaultLocale: String { settings?["defaultLocale"]?.stringValue ?? Self.locales[0] }

    /// The languages Docmost's web client has (0.98.2), its default first.
    public static let locales = ["en-US", "de-DE", "es-ES", "fr-FR", "it-IT", "ja-JP", "ko-KR", "nl-NL", "pt-BR", "ru-RU", "uk-UA", "zh-CN"]
}

/// Admins and owners manage the workspace and its members (observed on Docmost 0.98.2); everyone else gets a 403. Only
/// an owner changes an owner, nobody deactivates or deletes themselves, and one owner stays.
extension Endpoints.Workspace {
    /// The answer to each change is the whole workspace anew.
    public static func update(name: String) -> Endpoint<Workspace> {
        .post("workspace/update", body: ["name": name])
    }

    /// Turning public sharing off (`disablePublicSharing`) deletes every public link for good.
    public static func update(_ setting: WorkspaceSwitch, isOn: Bool) -> Endpoint<Workspace> {
        .post("workspace/update", body: [setting.rawValue: isOn])
    }

    public static func update(defaultLocale: String) -> Endpoint<Workspace> {
        .post("workspace/update", body: ["defaultLocale": defaultLocale])
    }

    /// How long deleted pages and spaces stay in the trash (license feature `retention`), at least a day.
    public static func update(trashRetentionDays: Int) -> Endpoint<Workspace> {
        .post("workspace/update", body: ["trashRetentionDays": trashRetentionDays])
    }

    public struct MembersBody: Encodable, Sendable {
        let limit: Int
        let cursor: String?
        let status: String
    }

    /// The members with those deactivated and deleted, for those who manage them; other people get the active ones.
    public static func allMembers(cursor: String? = nil) -> Endpoint<Paginated<WorkspaceMember>> {
        .post("workspace/members", body: MembersBody(limit: 100, cursor: cursor, status: "all"))
    }

    public static func changeRole(userId: String, to role: WorkspaceRole) -> Endpoint<NoContent> {
        .post("workspace/members/change-role", body: ["userId": userId, "role": role.rawValue])
    }

    /// Signs the person out and keeps them from signing in; what they wrote stays.
    public static func deactivate(userId: String) -> Endpoint<NoContent> {
        .post("workspace/members/deactivate", body: ["userId": userId])
    }

    public static func activate(userId: String) -> Endpoint<NoContent> {
        .post("workspace/members/activate", body: ["userId": userId])
    }

    public static func delete(userId: String) -> Endpoint<NoContent> {
        .post("workspace/members/delete", body: ["userId": userId])
    }

    // MARK: Invitations

    public static func invitations(cursor: String? = nil) -> Endpoint<Paginated<WorkspaceInvitation>> {
        .post("workspace/invites", body: PaginationOptions(limit: 100, cursor: cursor))
    }

    public struct InviteBody: Encodable, Sendable {
        let emails: [String]
        let role: String
        let groupIds: [String]
        let message: String?
    }

    /// At most 50 addresses. One that belongs to a member or has an invitation already is left out without a word.
    /// `message` goes into the email (Docmost 0.98, 500 characters).
    public static func invite(emails: [String], role: WorkspaceRole, groupIds: [String], message: String?) -> Endpoint<NoContent> {
        .post("workspace/invites/create", body: InviteBody(emails: emails, role: role.rawValue, groupIds: groupIds, message: message))
    }

    /// The link the invitation's email has, for a server without a mail server (403 in Docmost's cloud).
    public static func inviteLink(invitationId: String) -> Endpoint<InviteLink> {
        .post("workspace/invites/link", body: ["invitationId": invitationId])
    }

    /// Sends the email again; the invitation lasts another week.
    public static func resendInvite(invitationId: String) -> Endpoint<NoContent> {
        .post("workspace/invites/resend", body: ["invitationId": invitationId])
    }

    public static func revokeInvite(invitationId: String) -> Endpoint<NoContent> {
        .post("workspace/invites/revoke", body: ["invitationId": invitationId])
    }
}

/// The workspace's groups: everyone sees them, admins change them. The default one ("Everyone") holds all members and
/// can't be changed.
extension Endpoints {
    public enum Groups {
        public static func list(cursor: String? = nil) -> Endpoint<Paginated<MemberGroup>> {
            .post("groups", body: PaginationOptions(limit: 100, cursor: cursor))
        }

        /// A name of 2 to 100 characters.
        public static func create(name: String, description: String) -> Endpoint<MemberGroup> {
            .post("groups/create", body: ["name": name, "description": description])
        }

        public static func update(groupId: String, name: String, description: String) -> Endpoint<MemberGroup> {
            .post("groups/update", body: ["groupId": groupId, "name": name, "description": description])
        }

        public static func delete(groupId: String) -> Endpoint<NoContent> {
            .post("groups/delete", body: ["groupId": groupId])
        }

        public struct MembersBody: Encodable, Sendable {
            let groupId: String
            let limit = 100
            let cursor: String?
        }

        public static func members(groupId: String, cursor: String? = nil) -> Endpoint<Paginated<WorkspaceMember>> {
            .post("groups/members", body: MembersBody(groupId: groupId, cursor: cursor))
        }

        public struct AddBody: Encodable, Sendable {
            let groupId: String
            let userIds: [String]
        }

        /// At most 50 people at a time.
        public static func add(userIds: [String], to groupId: String) -> Endpoint<NoContent> {
            .post("groups/members/add", body: AddBody(groupId: groupId, userIds: userIds))
        }

        public static func remove(userId: String, from groupId: String) -> Endpoint<NoContent> {
            .post("groups/members/remove", body: ["groupId": groupId, "userId": userId])
        }
    }
}
