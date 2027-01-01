import DocmostKit
import Foundation
import Testing
@testable import Diderot

@MainActor
struct AdminSettingsTests {
    /// An announcement opened and saved again keeps its formats and links, without the underline links show with.
    @Test func anEditedAnnouncementKeepsItsFormats() throws {
        let json = #"""
            {"type": "doc", "content": [{"type": "paragraph", "content": [
                {"type": "text", "text": "On "}, {"type": "text", "text": "Friday", "marks": [{"type": "bold"}, {"type": "underline"}]}, {"type": "text", "text": " see "},
                {"type": "text", "text": "the plan", "marks": [{"type": "link", "attrs": {"href": "https://example.com/plan"}}]},
                {"type": "text", "text": " here", "marks": [{"type": "link", "attrs": {"href": "/s/docs/p/plan"}}]}]}]}
            """#
        let content = try JSONDecoder().decode(JSONValue.self, from: Data(json.utf8))
        let server = try #require(URL(string: "https://docs.example.com"))
        #expect(AnnouncementStyle.content(of: AnnouncementStyle.text(content, serverURL: server, underlinesLinks: false), serverURL: server) == content)
    }

    /// A picture or Genmoji in it leaves no invisible character.
    @Test func anAnnouncementIsOneParagraph() {
        let saved = AnnouncementStyle.content(of: AttributedString("One\u{FFFC}\nTwo"), serverURL: nil)
        #expect(saved["content"]?.arrayValue?.count == 1 && String(AnnouncementStyle.text(saved, serverURL: nil).characters) == "One Two")
    }

    /// An end switched on for an announcement that has run for a week must not lie in the past.
    @Test func aNewEndLiesAhead() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var draft = AnnouncementDraft()
        draft.startsAt = now.addingTimeInterval(-7 * 86_400)
        #expect(draft.hasValidEnd(before: nil, now: now))
        draft.endsAt = now.addingTimeInterval(-6 * 86_400)
        #expect(!draft.hasValidEnd(before: nil, now: now) && draft.hasValidEnd(before: draft.endsAt, now: now))
        draft.endsAt = now.addingTimeInterval(60)
        #expect(draft.hasValidEnd(before: nil, now: now))
        draft.startsAt = now.addingTimeInterval(120)
        #expect(!draft.hasValidEnd(before: nil, now: now), "before its start")
    }
}
