import Foundation
import Testing
@testable import DocmostKit

/// Spaces and their members as Docmost took and answered them on a dev instance (0.98.2, December 28, 2026).
struct SpaceAdminEndpointTests {
    private func space(_ json: String) throws -> Space { try JSONDecoding.makeDecoder().decode(Space.self, from: Data(json.utf8)) }

    @Test func bodiesNameWhatChanges() throws {
        #expect(try body(of: Endpoints.Spaces.update(spaceId: "s1", name: "Docs", slug: nil, description: ""))
            == ["spaceId": "s1", "name": "Docs", "description": ""], "the server refuses the address the space has already")
        #expect(try body(of: Endpoints.Spaces.update(spaceId: "s1", .disableExport, isOn: true)) == ["spaceId": "s1", "disableExport": true])
        #expect(try body(of: Endpoints.Spaces.update(spaceId: "s1", homePageId: nil)) == ["spaceId": "s1", "homePageId": nil], "null takes it back")
        #expect(try body(of: Endpoints.Spaces.delete(spaceId: "s1")) == ["spaceId": "s1"], "never for good by itself")
        #expect(try body(of: Endpoints.Spaces.deletePermanently(spaceId: "s1")) == ["spaceId": "s1", "permanentlyDelete": true])
        #expect(try body(of: Endpoints.Spaces.addMembers(spaceId: "s1", userIds: ["u1"], groupIds: [], role: .reader))
            == ["spaceId": "s1", "userIds": ["u1"], "groupIds": [], "role": "reader"])
    }

    /// A group is named by `groupId`, a person by `userId`: mixed up, the server changes nobody.
    @Test func membersAreNamedByTheirKind() throws {
        let decoder = JSONDecoding.makeDecoder()
        let group = try decoder.decode(WorkspaceMember.self, from: Data(#"{"id": "g1", "name": "Editors", "memberCount": 3, "isDefault": false, "type": "group", "role": "writer"}"#.utf8))
        let person = try decoder.decode(WorkspaceMember.self, from: Data(#"{"id": "u1", "name": "Sam Lee", "email": "sam@example.com", "avatarUrl": null, "type": "user", "role": "admin"}"#.utf8))
        #expect(group.isGroup && group.memberCount == 3 && !person.isGroup)
        #expect(try body(of: Endpoints.Spaces.changeRole(spaceId: "s1", of: group, to: .reader)) == ["spaceId": "s1", "groupId": "g1", "role": "reader"])
        #expect(try body(of: Endpoints.Spaces.remove(person, spaceId: "s1")) == ["spaceId": "s1", "userId": "u1"])
    }

    /// The answer to a change names neither the person's role nor the members: without them the settings turned read-only.
    @Test func anAnswerKeepsTheRole() throws {
        let old = try space(#"{"id": "s1", "name": "Docs", "slug": "docs", "memberCount": 2, "membership": {"role": "admin", "permissions": [{"action": "manage", "subject": "settings"}]}}"#)
        let answer = try space(#"{"id": "s1", "name": "Handbook", "slug": "docs", "settings": {"sharing": {"disabled": true}}}"#).keeping(old)
        #expect(answer.name == "Handbook" && answer.isManaged && answer.memberCount == 2)
        let home = try space(#"{"id": "s1", "name": "Docs", "slug": "docs", "homePage": {"id": "p1", "slugId": "a", "title": "Welcome", "icon": null}}"#)
        #expect(try space(#"{"id": "s1", "name": "Docs", "slug": "docs", "homePageId": "p1"}"#).keeping(home).homePage?.title == "Welcome")
        #expect(try space(#"{"id": "s1", "name": "Docs", "slug": "docs", "homePageId": null, "homePage": null}"#).keeping(home).homePage == nil, "taken back")
        #expect(SpaceSwitch.allCases.filter(answer.isOn) == [.disablePublicSharing])
        #expect(try !space(#"{"id": "s1", "name": "Docs", "slug": "docs", "membership": {"role": "writer", "permissions": [{"action": "read", "subject": "settings"}]}}"#).isManaged)
    }
}
