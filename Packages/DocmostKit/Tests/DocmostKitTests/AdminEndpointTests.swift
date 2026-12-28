import Foundation
import Testing
@testable import DocmostKit

/// Announcements, API keys, the log and verified pages as Docmost took and answered them on a dev instance (0.98.2,
/// December 28, 2026).
struct AdminEndpointTests {
    /// A time that isn't set goes out as null, else a changed announcement would keep the one it had.
    @Test func anAnnouncementsTimesGoOutEvenWhenNotSet() throws {
        var draft = AnnouncementDraft()
        draft.title = "Maintenance"
        draft.startsAt = try #require(Date(docmostISO: "2031-01-01T10:00:00.000Z"))
        let sent = try body(of: Endpoints.Announcements.update(id: "a1", to: draft))
        #expect(sent["announcementId"] == "a1" && sent["title"] == "Maintenance" && sent["startsAt"] == "2031-01-01T10:00:00.000Z")
        #expect(sent["endsAt"] == .null && sent["replace"] == nil)
        draft.replace = true
        #expect(try body(of: Endpoints.Announcements.create(draft))["replace"] == true)
    }

    @Test func anAnnouncementEditsAsItIs() throws {
        let announcement = try decode(Announcement.self, #"""
            {"id": "a1", "type": "warning", "color": "purple", "content": {"type": "doc"}, "isDismissible": false, "startsAt": "2031-01-01T10:00:00.000Z",
             "endsAt": null, "title": "Maintenance", "audience": "everyone", "archivedAt": null, "status": "scheduled"}
            """#)
        let draft = AnnouncementDraft(announcement)
        #expect(draft.type == "warning" && draft.color == "purple" && draft.audience == "everyone" && !draft.isDismissible)
        #expect(draft.startsAt == announcement.startsAt && draft.endsAt == nil && draft.content == announcement.content)
    }

    @Test func keysNameTheirAccess() throws {
        let expiry = try #require(Date(docmostISO: "2027-01-10T10:00:00.000Z"))
        #expect(try body(of: Endpoints.APIKeys.create(name: "Backup", expiresAt: expiry, readOnly: true))
            == ["name": "Backup", "expiresAt": "2027-01-10T10:00:00.000Z", "scopes": ["read"]])
        #expect(try body(of: Endpoints.APIKeys.list(ofEveryone: true)) == ["limit": 100, "adminView": true])
        #expect(try body(of: Endpoints.APIKeys.list(ofEveryone: false)) == ["limit": 100])
        #expect(try decode(APIKey.self, #"{"id": "k1", "name": "Backup", "scopes": ["read"], "creator": {"id": "u1", "name": "Sam"}}"#).isReadOnly)
        // Before Docmost 0.98 a key has no scopes and may do both.
        #expect(try !decode(APIKey.self, #"{"id": "k1", "name": "Backup", "expiresAt": null}"#).isReadOnly)
    }

    /// What is gone, or has no name of its own in the log, goes by the name it had.
    @Test func theLogNamesWhatItHappenedTo() throws {
        #expect(try decode(AuditEntry.self, #"{"id": "e1", "event": "space.created", "resource": {"id": "s1", "name": "Docs"}}"#).subject == "Docs")
        #expect(try decode(AuditEntry.self, #"{"id": "e1", "event": "api_key.deleted", "changes": {"before": {"name": "Backup"}}, "metadata": null}"#).subject == "Backup")
        #expect(try decode(AuditEntry.self, #"{"id": "e1", "event": "user.login", "actor": {"id": "u1", "name": "Sam"}}"#).subject == nil)
    }

    @Test func switchesOfTheWorkspaceItselfAndItsAI() throws {
        let workspace = try decode(Workspace.self, #"""
            {"id": "w1", "name": "Docs", "enforceMfa": true, "trashRetentionDays": 60, "settings": {"ai": {"chat": true, "mcp": false}, "api": {"restrictToAdmins": true}}}
            """#)
        #expect(WorkspaceSwitch.allCases.filter(workspace.isOn) == [.enforceMfa, .restrictApiToAdmins, .aiChat] && workspace.trashRetentionDays == 60)
        #expect(try body(of: Endpoints.Workspace.update(.enforceMfa, isOn: true)) == ["enforceMfa": true])
        #expect(try body(of: Endpoints.Workspace.update(.mcpEnabled, isOn: false)) == ["mcpEnabled": false])
        #expect(try body(of: Endpoints.Workspace.update(trashRetentionDays: 60)) == ["trashRetentionDays": 60])
    }

    private func decode<Value: Decodable>(_ type: Value.Type, _ json: String) throws -> Value {
        try JSONDecoding.makeDecoder().decode(type, from: Data(json.utf8))
    }
}
