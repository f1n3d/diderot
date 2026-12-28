import Foundation

/// What a space's admins switch on or off for it. A switch the server's license doesn't have gets a 403.
public enum SpaceSwitch: String, CaseIterable, Sendable {
    case disablePublicSharing, disableExport, allowViewerComments

    /// Where the space's settings keep it.
    var path: (String, String) {
        switch self {
        case .disablePublicSharing: ("sharing", "disabled")
        case .disableExport: ("export", "disabled")
        case .allowViewerComments: ("comments", "allowViewerComments")
        }
    }

    /// The license feature it needs.
    public var feature: String {
        switch self {
        case .disablePublicSharing: "security:settings"
        case .disableExport: "export:controls"
        case .allowViewerComments: "comment:viewer"
        }
    }
}

extension Space {
    public func isOn(_ setting: SpaceSwitch) -> Bool {
        settings?[setting.path.0]?[setting.path.1]?.boolValue == true
    }

    /// Whether the person manages the space's settings and members.
    public var isManaged: Bool { membership?.can("manage", "settings") == true }

    /// This answer to a change, with what only `spaces/info` names taken from `old`.
    public func keeping(_ old: Space) -> Space {
        var space = self
        space.membership = old.membership
        space.memberCount = memberCount ?? old.memberCount
        // Archiving answers with the home page's id alone.
        if homePage == nil, let home = old.homePage, home.id == homePageId { space.homePage = home }
        return space
    }
}

/// A space's admins manage it; the workspace's admins make spaces, restore deleted ones and delete them for good (observed
/// on Docmost 0.98.2). Everyone else gets a 403.
extension Endpoints.Spaces {
    /// `slug`: the space's address, 2 to 100 letters, digits, "-" and "_", unique in the workspace.
    public static func create(name: String, slug: String, description: String) -> Endpoint<Space> {
        .post("spaces/create", body: ["name": name, "slug": slug, "description": description])
    }

    /// `slug` only when it changes: the server refuses the one the space has already.
    public static func update(spaceId: String, name: String, slug: String?, description: String) -> Endpoint<Space> {
        .post("spaces/update", body: ["spaceId": spaceId, "name": name, "description": description].merging(slug.map { ["slug": $0] } ?? [:]) { $1 })
    }

    /// Turning public sharing off (`disablePublicSharing`) deletes the space's public links for good.
    public static func update(spaceId: String, _ setting: SpaceSwitch, isOn: Bool) -> Endpoint<Space> {
        .post("spaces/update", body: ["spaceId": .string(spaceId), setting.rawValue: .bool(isOn)] as [String: JSONValue])
    }

    /// The page the web opens the space on, one of its own (Docmost 0.98); nil takes it back.
    public static func update(spaceId: String, homePageId: String?) -> Endpoint<Space> {
        .post("spaces/update", body: ["spaceId": .string(spaceId), "homePageId": homePageId.map(JSONValue.string) ?? .null] as [String: JSONValue])
    }

    /// Docmost 0.98; not for personal spaces. `unarchive` takes it back.
    public static func archive(spaceId: String) -> Endpoint<Space> {
        .post("spaces/archive", body: SpaceIdBody(spaceId: spaceId))
    }

    /// From Docmost 0.98 on the space goes to the workspace's deleted spaces; older servers delete it for good.
    public static func delete(spaceId: String) -> Endpoint<NoContent> {
        .post("spaces/delete", body: SpaceIdBody(spaceId: spaceId))
    }

    /// Deletes a space for good, with its pages and files (Docmost 0.98).
    public static func deletePermanently(spaceId: String) -> Endpoint<NoContent> {
        .post("spaces/delete", body: ["spaceId": .string(spaceId), "permanentlyDelete": true] as [String: JSONValue])
    }

    /// The workspace's deleted spaces (Docmost 0.98), the last one first.
    public static func trash(cursor: String? = nil) -> Endpoint<Paginated<Space>> {
        .post("spaces/trash", body: PaginationOptions(limit: 100, cursor: cursor))
    }

    public static func restore(spaceId: String) -> Endpoint<NoContent> {
        .post("spaces/restore", body: SpaceIdBody(spaceId: spaceId))
    }

    /// The whole space as a ZIP, for its admins; use `APIClient.download`.
    public static func export(spaceId: String, format: Endpoints.Pages.ExportFormat, includeAttachments: Bool) -> Endpoint<NoContent> {
        .post("spaces/export", body: [
            "spaceId": .string(spaceId), "format": .string(format.rawValue), "includeAttachments": .bool(includeAttachments),
        ] as [String: JSONValue], timeout: Endpoints.Pages.longWorkTimeout)
    }

    // MARK: - Members

    public struct MembersBody: Encodable, Sendable {
        let spaceId: String
        let limit = 100
        let cursor: String?
    }

    /// The people and groups with access (`WorkspaceMember.isGroup`), each with their role in the space.
    public static func members(spaceId: String, cursor: String? = nil) -> Endpoint<Paginated<WorkspaceMember>> {
        .post("spaces/members", body: MembersBody(spaceId: spaceId, cursor: cursor))
    }

    public struct AddMembersBody: Encodable, Sendable {
        let spaceId: String
        let role: SpaceRole
        let userIds: [String]
        let groupIds: [String]
    }

    /// At most 25 people and 25 groups at a time.
    public static func addMembers(spaceId: String, userIds: [String], groupIds: [String], role: SpaceRole) -> Endpoint<NoContent> {
        .post("spaces/members/add", body: AddMembersBody(spaceId: spaceId, role: role, userIds: userIds, groupIds: groupIds))
    }

    /// One admin stays: the server refuses to change or remove the last.
    public static func changeRole(spaceId: String, of member: WorkspaceMember, to role: SpaceRole) -> Endpoint<NoContent> {
        .post("spaces/members/change-role", body: ["spaceId": spaceId, member.isGroup ? "groupId" : "userId": member.id, "role": role.rawValue])
    }

    public static func remove(_ member: WorkspaceMember, spaceId: String) -> Endpoint<NoContent> {
        .post("spaces/members/remove", body: ["spaceId": spaceId, member.isGroup ? "groupId" : "userId": member.id])
    }
}
