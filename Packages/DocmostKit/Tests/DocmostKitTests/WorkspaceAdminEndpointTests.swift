import Foundation
import Testing
@testable import DocmostKit

/// Members, invitations, groups and the workspace's settings as Docmost took and answered them on a dev instance (0.98.1,
/// December 28, 2026).
struct WorkspaceAdminEndpointTests {
    @Test func bodiesNameWhatChanges() throws {
        #expect(try body(of: Endpoints.Workspace.update(.disablePublicSharing, isOn: true)) == ["disablePublicSharing": true])
        #expect(try body(of: Endpoints.Workspace.update(defaultLocale: "de-DE")) == ["defaultLocale": "de-DE"])
        #expect(try body(of: Endpoints.Workspace.allMembers()) == ["limit": 100, "status": "all"])
        #expect(try body(of: Endpoints.Workspace.changeRole(userId: "u1", to: .admin)) == ["userId": "u1", "role": "admin"])
        #expect(try body(of: Endpoints.Workspace.invite(emails: ["sam@example.com"], role: .member, groupIds: ["g1"], message: nil))
            == ["emails": ["sam@example.com"], "role": "member", "groupIds": ["g1"]])
        #expect(try body(of: Endpoints.Groups.add(userIds: ["u1", "u2"], to: "g1")) == ["groupId": "g1", "userIds": ["u1", "u2"]])
        #expect(try body(of: Endpoints.Groups.members(groupId: "g1")) == ["groupId": "g1", "limit": 100])
    }

    /// Each switch reads what the server keeps for it; without settings all are off.
    @Test func switchesReadTheirSetting() throws {
        func workspace(_ settings: String) throws -> Workspace {
            try JSONDecoding.makeDecoder().decode(Workspace.self, from: Data(#"{"id": "w1", "name": "Docs", "settings": \#(settings)}"#.utf8))
        }
        let none = try workspace("null")
        #expect(!WorkspaceSwitch.allCases.contains(where: none.isOn) && none.defaultLocale == "en-US")
        let set = try workspace(#"{"sharing": {"disabled": true}, "templates": {"allowMemberTemplates": true}, "spaces": {"allowPersonal": false}, "defaultLocale": "de-DE"}"#)
        #expect(WorkspaceSwitch.allCases.filter(set.isOn) == [.allowMemberTemplates, .disablePublicSharing] && set.defaultLocale == "de-DE")
    }

    @Test func membersInvitationsAndGroupsDecode() throws {
        let decoder = JSONDecoding.makeDecoder()
        let member = try decoder.decode(WorkspaceMember.self, from: Data(#"""
            {"id": "u1", "email": "sam@example.com", "name": "Sam Lee", "avatarUrl": null, "role": "member", "deactivatedAt": "2026-12-23T09:08:45.391Z", "deletedAt": null}
            """#.utf8))
        #expect(member.deactivatedAt != nil && member.deletedAt == nil)
        let invitation = try decoder.decode(WorkspaceInvitation.self, from: Data(#"""
            {"id": "i1", "email": "alex@example.com", "role": "admin", "workspaceId": "w1", "createdAt": "2026-12-28T15:09:38.778Z", "expiresAt": "2027-01-04T15:09:38.779Z"}
            """#.utf8))
        #expect(invitation.role == "admin" && invitation.expiresAt != nil)
        let group = try decoder.decode(MemberGroup.self, from: Data(#"""
            {"id": "g1", "name": "Everyone", "description": null, "isDefault": true, "isExternal": false, "memberCount": 4}
            """#.utf8))
        #expect(group.isDefault == true && group.memberCount == 4)
    }
}
