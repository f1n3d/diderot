import Foundation
import Testing
import DocmostKit
@testable import Diderot

/// The title field's text (`PageTitleEdit`): Return ends the title, and a title being typed stays when the page loads
/// again. Saving it is tested with the session (`AppSessionRaceTests`).
struct PageTitleEditTests {
    @Test func returnEndsTheTitle() {
        let edit = PageTitleEdit()
        edit.text = "Neue Seite"
        #expect(!edit.takeReturn(after: "Neue Seit") && edit.text == "Neue Seite")
        edit.text = "Neue Seite\n"
        #expect(edit.takeReturn(after: "Neue Seite") && edit.text == "Neue Seite")
        // Typing beside a line break the title has stays: only the user's own line break counts.
        edit.text = "Eins\nZweiX"
        #expect(!edit.takeReturn(after: "Eins\nZwei") && edit.text == "Eins\nZweiX")
    }

    @Test func aTitleBeingTypedStays() throws {
        let page = try JSONDecoder().decode(Page.self, from: Data(#"{"id": "p1", "title": "Vom Server"}"#.utf8))
        let edit = PageTitleEdit()
        edit.show(page, typing: false)
        #expect(edit.text == "Vom Server")
        edit.text = "Getippt"
        edit.show(page, typing: true)
        #expect(edit.text == "Getippt")
    }

    /// With the cursor in it but nothing typed, the field takes a newer title: left again, it sent the older one over it.
    @Test func aTitleOnlyFocusedTakesTheNewerOne() throws {
        func page(_ title: String) throws -> Page { try JSONDecoder().decode(Page.self, from: Data(#"{"id": "p1", "title": "\#(title)"}"#.utf8)) }
        let edit = PageTitleEdit()
        edit.show(try page("Alt"), typing: false)
        edit.show(try page("Neu"), typing: true)
        #expect(edit.text == "Neu" && !edit.isTyped)
    }

    /// A title saved in the middle of typing (the app went to the background) comes back trimmed: the space just typed
    /// stays, or the next word joins the one before.
    @Test func aSpaceJustTypedStays() throws {
        let page = try JSONDecoder().decode(Page.self, from: Data(#"{"id": "p1", "title": "Neu"}"#.utf8))
        let edit = PageTitleEdit()
        edit.show(page, typing: false)
        edit.text = "Neu "
        edit.show(page, typing: true)
        #expect(edit.text == "Neu ")
    }
}
