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
                {"type": "text", "text": "the plan", "marks": [{"type": "link", "attrs": {"href": "https://example.com/plan"}}]}]}]}
            """#
        let content = try JSONDecoder().decode(JSONValue.self, from: Data(json.utf8))
        #expect(AnnouncementStyle.content(of: AnnouncementStyle.text(content, serverURL: nil, underlinesLinks: false)) == content)
    }

    @Test func anAnnouncementIsOneParagraph() {
        let saved = AnnouncementStyle.content(of: AttributedString("One\nTwo"))
        #expect(saved["content"]?.arrayValue?.count == 1 && String(AnnouncementStyle.text(saved, serverURL: nil).characters) == "One Two")
    }
}
