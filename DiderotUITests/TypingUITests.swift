import XCTest

/// Typing in the page: Return, Backspace, the caret, the keyboard and pasted text.
@MainActor final class TypingUITests: EditorTestCase {
    /// Tap a paragraph, type, toggle bold, keep typing, finish: the reader shows the text at once; the server gets
    /// "Tipp<stamp>" and bold "Fett<stamp>" at the end of the paragraph.
    func test1_TapParagraphTypeAndBold() {
        let app = launchPage()
        snapshot(app, "1-page")
        // The page opens at the very top (title visible), without horizontal offset.
        let title = element(app, "page-title")
        XCTAssertTrue(title.appears(within: 5) && title.isHittable, "Page doesn't open at the very top")
        let heading = app.staticTexts["Überschrift"].firstMatch
        XCTAssertTrue(heading.exists, "Heading missing")
        XCTAssertGreaterThanOrEqual(heading.frame.minX, 8, "Content is shifted horizontally")
        let editor = edit(app, blockContaining: "Erster Absatz")
        let bold = app.buttons["format-bold"]
        let toolbarVisible = bold.appears(within: 8)
        snapshot(app, "1-editing")
        XCTAssertTrue(toolbarVisible, "Format toolbar doesn't appear")
        editor.typeText(" Tipp\(stamp)")
        XCTAssertFalse(bold.isSelected, "Bold is marked active before toggling")
        bold.tap()
        XCTAssertTrue(bold.wait(for: \.isSelected, toEqual: true, timeout: 3), "Bold isn't marked active after toggling")
        editor.typeText(" Fett\(stamp)")
        snapshot(app, "1-typed")
        finishEditing(app)
        let shown = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Fett\(stamp)")).firstMatch
        XCTAssertTrue(shown.appears(within: 5), "Reader doesn't show the typed text after editing ends")
        snapshot(app, "1-after")
    }

    /// New paragraph via "+", type, bold: expects "Neu<stamp>", bold "NeuFett<stamp>" and bold "Taste<stamp>" from ⌘B
    /// on the selected word (system formatting sets only the font).
    func test2_AddParagraphTypeAndBold() {
        let app = launchPage()
        let editor = appendBlock(app, editable: "New paragraph doesn't become editable")
        let bold = app.buttons["format-bold"]
        XCTAssertTrue(bold.appears(within: 8), "Format toolbar doesn't appear in the new paragraph")
        editor.typeText("Neu\(stamp)")
        bold.tap()
        editor.typeText(" NeuFett\(stamp)")
        bold.tap()
        editor.typeText(" Taste\(stamp)")
        editor.typeKey(.leftArrow, modifierFlags: [.shift, .option])
        // ⌘B until the Bold button shows it, at most three times. While iOS hides and brings back the on-screen keyboard
        // after a hardware key, a synthesized one can get lost on its way: the editor keeps the keyboard focus but never
        // sees ⌘ or B (logged in the app, 1 of 8 runs under load). So each try waits for the keyboard to settle, after a
        // pause as a person makes (back to back, ⌘B was often lost). Two tries, 0.6 s apart without that wait, still
        // missed in the full runs of November 3 and 10, 2026, whose simulator stays up for an hour; 24 runs of this
        // test alone, each on a simulator booted afresh, lost none (November 12, 2026).
        for _ in 0..<3 where !bold.isSelected {
            Thread.sleep(forTimeInterval: 0.6)
            waitForKeyboard(app)
            editor.typeKey("b", modifierFlags: .command)
            _ = bold.wait(for: \.isSelected, toEqual: true, timeout: 3)
        }
        XCTAssertTrue(bold.isSelected, "The Bold button doesn't show the bold from ⌘B")
        snapshot(app, "2-typed")
        finishEditing(app)
    }

    /// Tap a list item and type: expects "Liste<stamp>" in it.
    func test3_TapListItemAndType() {
        let app = launchPage()
        let editor = edit(app, blockContaining: "Punkt eins")
        XCTAssertTrue(app.buttons["format-bold"].appears(within: 8), "Format toolbar doesn't appear in the list item")
        editor.typeText(" Liste\(stamp)")
        snapshot(app, "3-typed")
        finishEditing(app)
    }

    /// The real path: Home → space → page (via the space search) → tap paragraph → type → done.
    func test4_NavigateAndEdit() {
        let app = launch(openPage: false)
        let slug = environment["DOCMOST_UITEST_SPACE_SLUG"] ?? "demo"
        let space = app.buttons["space-\(slug)"]
        XCTAssertTrue(space.appears(within: 30), "Space card “\(slug)” not on the home screen")
        space.tap()
        // The search runs in the space view; results replace the page tree.
        let search = app.textFields["space-search"]
        XCTAssertTrue(search.appears(within: 20), "Search field in the space not found")
        search.tap()
        let title = environment["DOCMOST_UITEST_PAGE_TITLE"] ?? "Editor-Test"
        search.typeText(title)
        let result = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'search-result-' AND label CONTAINS %@", title)).firstMatch
        XCTAssertTrue(result.appears(within: 20), "Search result “\(title)” missing")
        snapshot(app, "4-search")
        result.tap()
        waitForSync(app)
        snapshot(app, "4-page")
        let editor = edit(app, blockContaining: "Letzter Absatz")
        editor.typeText(" Weg\(stamp)")
        finishEditing(app)
        let shown = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Weg\(stamp)")).firstMatch
        XCTAssertTrue(shown.appears(within: 5), "Reader doesn't show the typed text")
        snapshot(app, "4-after")
    }

    /// Return creates a new paragraph; Backspace at the start of an empty paragraph merges it back.
    func test5_ReturnAndBackspace() {
        let app = launchPage()
        var editor = edit(app, blockContaining: "Letzter Absatz")
        editor.typeText("\n")
        // The new paragraph gets a new editor.
        editor = activeEditor(app, "No editor after Return")
        Thread.sleep(forTimeInterval: 0.6)
        editor.typeText("Return\(stamp)")
        snapshot(app, "5-return")
        finishEditing(app)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label == %@", "Return\(stamp)")).firstMatch.appears(within: 5), "New paragraph missing in the reader")

        editor = edit(app, blockContaining: "Letzter Absatz")
        editor.typeText("\n")
        editor = activeEditor(app, "No editor after the second Return")
        Thread.sleep(forTimeInterval: 0.6)
        editor.typeText(XCUIKeyboardKey.delete.rawValue)
        editor = activeEditor(app, "No editor after Backspace")
        Thread.sleep(forTimeInterval: 0.6)
        editor.typeText(" Merge\(stamp)")
        snapshot(app, "5-merge")
        finishEditing(app)
    }

    /// Return at a line's start puts an empty line above it, and a tap there keeps the text below. The line kept its text
    /// only until the tap: a late save of the empty line emptied the block with the text, which UniqueID gives the
    /// line's id.
    func test87_ReturnAtLineStartKeepsText() {
        let app = launchPage()
        var editor = edit(app, blockContaining: "Letzter Absatz")
        editor.typeText("\n")
        editor = activeEditor(app, "No editor after Return")
        Thread.sleep(forTimeInterval: 0.6)
        editor.typeText("Vorn\(stamp)")
        Thread.sleep(forTimeInterval: 1)
        // The caret to the line's start, then Return there.
        editor.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5)).withOffset(CGVector(dx: 2, dy: 0)).tap()
        Thread.sleep(forTimeInterval: 1)
        editor.typeText("\n")
        editor = activeEditor(app, "No editor after Return at the line's start")
        Thread.sleep(forTimeInterval: 1)
        XCTAssertEqual(editor.value as? String, "Vorn\(stamp)", "Return at the start didn't keep the text in the line below")
        // Past the 400 ms a save waits for, then a tap into the middle of the empty line above, as tall as this one.
        let line = editor.frame
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: line.midX, dy: line.minY - line.height / 2)).tap()
        Thread.sleep(forTimeInterval: 1.5)
        snapshot(app, "87-tapped-above")
        XCTAssertNotEqual(activeEditor(app).value as? String, "Vorn\(stamp)", "The tap didn't reach the empty line above")
        let shown = app.staticTexts.matching(NSPredicate(format: "label == %@", "Vorn\(stamp)")).firstMatch
        XCTAssertTrue(shown.appears(within: 3), "The line's text vanished after the tap above")
        finishEditing(app)
        XCTAssertTrue(shown.appears(within: 3), "The line's text vanished after editing ended")
    }

    /// A server newer than the app's editor (Docmost 0.99 via the debug override): the page opens read-only with a
    /// notice, and tapping its text starts no editing. Until the app knew 0.98 (November 21, 2026) the test faked 0.98.
    func test58_NewerServerOpensPagesReadOnly() {
        var extra = environment.filter { ["DOCMOST_DEBUG_PAGE", "DOCMOST_DEBUG_SPACE"].contains($0.key) }
        extra["DOCMOST_DEBUG_SERVER_VERSION"] = "0.99.0"
        let app = launchApp(extraEnvironment: extra)
        let pill = element(app, "page-status")
        XCTAssertTrue(pill.appears(within: 40), "Page didn't load")
        XCTAssertTrue(["Read only", "Nur lesen"].contains(pill.label), "Status is “\(pill.label)”")
        let notice = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Docmost 0.99.0")).firstMatch
        XCTAssertTrue(notice.exists, "No notice about the server version")
        XCTAssertTrue(notice.label.contains("0.98.2"), "The notice doesn't say up to which version the app supports: “\(notice.label)”")
        app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Erster Absatz")).firstMatch.tap()
        XCTAssertFalse(app.buttons["format-bold"].appears(within: 3), "Editing started on a newer server")
        snapshot(app, "58-newer-server")
    }

    /// A tap at the start of a paragraph puts the caret there, as on the web; it used to go to the end. The script
    /// checks that "Anfang<stamp>" starts the paragraph after the table.
    func test52_TapPlacesCaret() {
        let app = launchPage()
        let block = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Nach der Tabelle")).firstMatch
        XCTAssertTrue(scrollTo(block, in: app, anchor: CGVector(dx: 0, dy: 0)), "Paragraph after the table not found")
        // Left end of the first line, before the middle of the first letter.
        block.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 1, dy: 10)).tap()
        let editor = activeEditor(app, "Tap doesn't open the editor")
        Thread.sleep(forTimeInterval: 0.6)
        editor.typeText("Anfang\(stamp)")
        snapshot(app, "52-typed")
        finishEditing(app)
    }

    /// Return on an empty item in the middle of a list splits the list, as on the web: the new paragraph sits between
    /// "Punkt eins" and "Punkt zwei". The script checks the order on the server.
    func test54_EmptyItemSplitsList() {
        let app = launchPage()
        var editor = edit(app, blockContaining: "Punkt eins")
        editor.typeText("\n")
        editor = activeEditor(app, "No editor in the new item")
        Thread.sleep(forTimeInterval: 0.6)
        editor.typeText("\n")
        editor = activeEditor(app, "No editor after leaving the empty item")
        Thread.sleep(forTimeInterval: 0.6)
        editor.typeText("Mitte\(stamp)")
        snapshot(app, "54-split")
        finishEditing(app)
    }

    /// "/Überschrift" in a list item's only line takes the line out of the list as the heading, as on the web. Its own
    /// list at the page end, so the other tests' lists stay. The script checks the heading and that no list holds it.
    func test55_HeadingLeavesList() {
        let app = launchPage()
        _ = appendBlock(app, editable: "New paragraph doesn't become editable")
        slash(app, "aufz", pick: "block-bulletList")
        let editor = activeEditor(app, "No editor in the new list")
        Thread.sleep(forTimeInterval: 0.6)
        // "/" opens the menu only after a space, as on the web.
        editor.typeText("Kopf\(stamp) ")
        slash(app, "über", pick: "block-heading2")
        activeEditor(app, "No editor in the heading")
        snapshot(app, "55-heading")
        finishEditing(app)
    }

    /// Return on an empty line in a quote leaves the quote, as on the web; it used to add lines to it forever. The
    /// script checks that the quote holds only its line and "Draussen<stamp>" follows it.
    func test56_EmptyLineLeavesQuote() {
        let app = launchPage()
        _ = appendBlock(app, editable: "New paragraph doesn't become editable")
        slash(app, "zit", pick: "block-quote")
        var editor = activeEditor(app, "No editor in the quote")
        Thread.sleep(forTimeInterval: 0.6)
        editor.typeText("Innen\(stamp)\n")
        editor = activeEditor(app, "No editor on the quote's second line")
        Thread.sleep(forTimeInterval: 0.6)
        editor.typeText("\n")
        editor = activeEditor(app, "No editor after leaving the quote")
        Thread.sleep(forTimeInterval: 0.6)
        editor.typeText("Draussen\(stamp)")
        snapshot(app, "56-left-quote")
        finishEditing(app)
    }

    /// Long text in the last paragraph: while typing, the caret line stays visible above the keyboard.
    func test14_LongTypingKeepsCaretVisible() {
        let app = launchPage()
        let editor = edit(app, blockContaining: "Nach der Tabelle")
        let done = app.buttons["editor-done"]
        XCTAssertTrue(done.appears(within: 5), "Toolbar missing")
        assertOnScreenKeyboard(app)
        Thread.sleep(forTimeInterval: 1.0)
        editor.typeText(String(repeating: " Lange Zeile zum Testen des Cursors.", count: 14))
        Thread.sleep(forTimeInterval: 1.0)
        snapshot(app, "14-long")
        // The caret is at the editor's end, so the editor's bottom edge must lie between navigation bar and toolbar.
        XCTAssertLessThanOrEqual(editor.frame.maxY, done.frame.minY + 4, "Caret line disappears behind the keyboard")
        XCTAssertGreaterThan(editor.frame.maxY, app.navigationBars.firstMatch.frame.maxY + 20, "Caret line is hidden under the navigation bar")
        finishEditing(app)
    }

    /// Return on an empty task item leaves the list: the item disappears and a paragraph after the list takes the
    /// cursor, without the keyboard hiding.
    func test16_ExitListKeepsKeyboard() {
        let app = launchPage()
        var editor = edit(app, blockContaining: "Aufgabe erledigt")
        Thread.sleep(forTimeInterval: 1.0)
        let hides = keyboardHides(app)
        editor.typeText("\n")
        editor = activeEditor(app, "No editor in the new task item")
        Thread.sleep(forTimeInterval: 0.8)
        editor.typeText("\n")
        Thread.sleep(forTimeInterval: 1.2)
        editor = activeEditor(app, "No editor after leaving the list")
        editor.typeText("Ausstieg\(stamp)")
        snapshot(app, "16-exit-list")
        XCTAssertEqual(keyboardHides(app), hides, "Keyboard hid when leaving the list")
        finishEditing(app)
    }

    /// Return and Backspace in a list item well above the keyboard don't move the page: only a tap centers its block.
    /// Backspace merges the new item back, so the page keeps its content.
    func test59_ReturnKeepsPagePosition() {
        let app = launchPage()
        var editor = edit(app, blockContaining: "Punkt eins")
        Thread.sleep(forTimeInterval: 1.5)
        let heading = app.staticTexts["Überschrift"].firstMatch
        let before = heading.frame.minY
        editor.typeText("\n")
        editor = activeEditor(app, "No editor in the new item")
        Thread.sleep(forTimeInterval: 1.0)
        XCTAssertEqual(heading.frame.minY, before, accuracy: 1, "Return moved the page")
        editor.typeText(XCUIKeyboardKey.delete.rawValue)
        editor = activeEditor(app, "No editor after Backspace")
        Thread.sleep(forTimeInterval: 1.0)
        XCTAssertEqual(heading.frame.minY, before, accuracy: 1, "Backspace moved the page")
        finishEditing(app)
    }

    /// A new item starts with a capital, and the keyboard drops the shift after the first letter: typed by tapping
    /// keys, as a person does (`typeText` bypasses the keyboard's own state). Backspace twice leaves the page as it was.
    func test60_NewItemStartsWithCapital() {
        let app = launchPage()
        var editor = edit(app, blockContaining: "Punkt eins")
        Thread.sleep(forTimeInterval: 1.0)
        editor.typeText("\n")
        editor = activeEditor(app, "No editor in the new item")
        Thread.sleep(forTimeInterval: 1.0)
        waitForKeyboard(app)
        XCTAssertTrue(app.keyboards.keys["A"].exists, "The new item doesn't start with a capital")
        app.keyboards.keys["A"].tap()
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertTrue(app.keyboards.keys["l"].exists, "The keyboard kept the shift after the first letter")
        editor.typeText(XCUIKeyboardKey.delete.rawValue + XCUIKeyboardKey.delete.rawValue)
        Thread.sleep(forTimeInterval: 1.0)
        finishEditing(app)
    }

    /// With VoiceOver the text is edited in its block, so VoiceOver meets the editor in reading order: after the heading,
    /// before the next block (`DOCMOST_DEBUG_IN_BLOCK` stands in, VoiceOver doesn't run in the simulator). Return and
    /// Backspace work there too; Backspace joins the new item back, so the page keeps its content.
    func test61_VoiceOverEditsInTheBlock() {
        var environment = environment.filter { ["DOCMOST_DEBUG_PAGE", "DOCMOST_DEBUG_SPACE"].contains($0.key) }
        environment["DOCMOST_DEBUG_IN_BLOCK"] = "1"
        let app = launchApp(extraEnvironment: environment)
        waitForSync(app)
        var editor = edit(app, blockContaining: "Punkt eins")
        Thread.sleep(forTimeInterval: 1.0)
        // Earlier tests in the run add to this item. Its editor in the block can still be empty a moment after the tap.
        XCTAssertTrue(waitForText(editor, contains: "Punkt eins"), "The editor doesn't show the item's text")
        let original = editor.value as? String
        let tree = app.debugDescription
        let editorAt = tree.range(of: "'active-editor'")?.lowerBound
        let headingAt = tree.range(of: "label: 'Überschrift'")?.lowerBound
        // The checklist's first item; a checklist has no header of its own.
        let nextAt = tree.range(of: "label: 'Aufgabe offen")?.lowerBound
        XCTAssertTrue(editorAt != nil && headingAt != nil && nextAt != nil, "Editor, heading or checklist missing")
        if let editorAt, let headingAt, let nextAt {
            XCTAssertTrue(headingAt < editorAt && editorAt < nextAt, "The editor isn't in reading order")
        }

        editor.typeText("\n")
        editor = activeEditor(app, "No editor in the new item")
        Thread.sleep(forTimeInterval: 0.8)
        let word = "Block\(stamp)"
        editor.typeText(word)
        XCTAssertEqual(editor.value as? String, word)
        editor.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: word.count + 1))
        Thread.sleep(forTimeInterval: 1.0)
        editor = activeEditor(app, "No editor after joining the item back")
        XCTAssertEqual(editor.value as? String, original)
        // A code block has its own editor in the block then, too.
        let code = app.staticTexts["let x = 1"].firstMatch
        XCTAssertTrue(scrollTo(code, in: app), "Code block not found")
        code.tap()
        Thread.sleep(forTimeInterval: 1.0)
        editor = activeEditor(app, "No editor in the code block")
        XCTAssertEqual(editor.value as? String, "let x = 1")
        finishEditing(app)
    }

    /// Backspace in an empty paragraph right after a table: the paragraph disappears and the cursor jumps to the end
    /// of the last cell, without the keyboard hiding.
    func test17_BackspaceAfterTableKeepsKeyboard() {
        let app = launchPage()
        _ = edit(app, blockContaining: "b4")
        app.buttons["editor-insert"].tap()
        let paragraph = app.buttons["slash-block-paragraph"]
        XCTAssertTrue(paragraph.appears(within: 5), "“Insert paragraph” missing")
        paragraph.tap()
        var editor = activeEditor(app, "No editor in the new paragraph after the table")
        Thread.sleep(forTimeInterval: 1.2)
        let hides = keyboardHides(app)
        editor.typeText(XCUIKeyboardKey.delete.rawValue)
        Thread.sleep(forTimeInterval: 1.2)
        editor = activeEditor(app, "No editor in the last cell")
        editor.typeText("Zellende\(stamp)")
        snapshot(app, "17-backspace-table")
        XCTAssertEqual(keyboardHides(app), hides, "Keyboard hid on Backspace after the table")
        finishEditing(app)
    }

    /// Leave the page without closing it (the space chip pushes the space on top), go back and type: the page
    /// reconnects ("Saved") and the script finds "Erneut<stamp>" on the server.
    func test42_EditAfterReturningToPage() {
        let app = launchPage()
        let space = app.buttons["page-space"]
        XCTAssertTrue(space.appears(within: 10), "Space chip missing")
        space.tap()
        XCTAssertTrue(app.textFields["space-search"].appears(within: 20), "Space doesn't open from the page")
        backButton(app).tap()
        waitForSync(app)
        let editor = edit(app, blockContaining: "Punkt eins")
        editor.typeText(" Erneut\(stamp)")
        snapshot(app, "42-typed")
        finishEditing(app)
        let shown = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Erneut\(stamp)")).firstMatch
        XCTAssertTrue(shown.appears(within: 5), "Reader doesn't show the typed text after going back")
    }

    /// Bullet list via "/bullet" with two items: Backspace at the start of the second joins it into the first; the
    /// script checks that the list holds only "Oben<stamp>Unten<stamp>".
    func test44_BackspaceJoinsListItems() {
        let app = launchPage()
        _ = appendParagraph(app)
        slash(app, "bullet", pick: "block-bulletList")
        var editor = activeEditor(app)
        Thread.sleep(forTimeInterval: 0.8)
        editor.typeText("Oben\(stamp)\n")
        Thread.sleep(forTimeInterval: 1.2)
        editor = activeEditor(app, "No editor in the second item")
        let second = "Unten\(stamp)"
        editor.typeText(second)
        // To the item's start with a tap left of its text, as on a phone: of eleven ← keys, one sometimes got lost
        // while iOS hid and brought back the on-screen keyboard after the first (⌘← never reaches the editor).
        editor.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5)).withOffset(CGVector(dx: 2, dy: 0)).tap()
        Thread.sleep(forTimeInterval: 0.6)
        editor.typeText(XCUIKeyboardKey.delete.rawValue)
        Thread.sleep(forTimeInterval: 1.2)
        snapshot(app, "44-list-join")
        finishEditing(app)
        XCTAssertTrue(app.staticTexts["Oben\(stamp)\(second)"].appears(within: 5), "Items aren't joined")
    }

    /// Checklist via "/todo" with two items: the toolbar's trash in the second removes the item with its checkbox, where
    /// it used to empty the line and leave the box. The script checks that the list holds only "Bleibt<stamp>".
    func test88_TrashDeletesListItem() {
        let app = launchPage()
        _ = appendParagraph(app)
        slash(app, "todo", pick: "block-taskList")
        var editor = activeEditor(app)
        Thread.sleep(forTimeInterval: 0.8)
        editor.typeText("Bleibt\(stamp)\n")
        Thread.sleep(forTimeInterval: 1.2)
        editor = activeEditor(app, "No editor in the second item")
        editor.typeText("Weg\(stamp)")
        Thread.sleep(forTimeInterval: 1.0)
        tapToolbarButton(app, "editor-delete")
        let confirm = button(app, labels: ["Delete", "Löschen"])
        XCTAssertTrue(confirm.appears(within: 5), "Delete confirmation missing")
        confirm.tap()
        XCTAssertTrue(editor.goes(within: 8), "Editing goes on after the item is deleted")
        let kept = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Bleibt\(stamp)")).firstMatch
        XCTAssertTrue(scrollTo(kept, in: app), "The first item is gone too")
        Thread.sleep(forTimeInterval: 1.0)
        snapshot(app, "88-item-deleted")
        // The list is the page's last block: a checkbox below its first item is the deleted one's.
        let boxes = app.buttons.matching(NSPredicate(format: "label IN %@", ["Not completed", "Offen", "Completed", "Erledigt"]))
        XCTAssertFalse(boxes.allElementsBoundByIndex.contains { $0.frame.minY > kept.frame.maxY }, "The deleted item's checkbox stayed")
    }

    /// Backspace at the start of a line right after a divider removes the divider, as on the web, and the line keeps its
    /// text. In an empty line the first Backspace marks the divider (the web selects it) and the line keeps the keyboard;
    /// the second removes it. The script checks that Linie<stamp> follows Vor<stamp> right after it.
    func test117_BackspaceRemovesTheBlockBefore() {
        let app = launchPage()
        var editor = appendParagraph(app)
        editor.typeText("Vor\(stamp)\n")
        Thread.sleep(forTimeInterval: 1.2)
        slash(app, "trenn", pick: "block-divider")
        editor = activeEditor(app, "No line after the divider")
        Thread.sleep(forTimeInterval: 1.0)
        // What lies between Vor<stamp> and the line being edited, in part: a marked divider's frame takes in its menu,
        // which floats over Vor<stamp>.
        func between(_ query: XCUIElementQuery) -> [XCUIElement] {
            let above = app.staticTexts["Vor\(stamp)"].firstMatch.frame, below = activeEditor(app).frame
            return query.allElementsBoundByIndex.filter { $0.frame.maxY > above.maxY && $0.frame.minY < below.minY }
        }
        func dividers() -> Int { between(app.descendants(matching: .any).matching(identifier: "divider")).count }
        XCTAssertEqual(dividers(), 1, "No divider between Vor\(stamp) and the new line")
        editor.typeText(XCUIKeyboardKey.delete.rawValue)
        Thread.sleep(forTimeInterval: 1.0)
        snapshot(app, "117-marked")
        editor = activeEditor(app, "No editor after the first Backspace")
        // Without the mark, the empty line went and the cursor jumped to the end of Vor<stamp>.
        guard !((editor.value as? String) ?? "").contains("Vor\(stamp)") else {
            return XCTFail("The first Backspace in the empty line took the line away instead of marking the divider")
        }
        XCTAssertEqual(dividers(), 1, "The first Backspace in the empty line took the divider away at once")
        editor.typeText(XCUIKeyboardKey.delete.rawValue)
        Thread.sleep(forTimeInterval: 1.0)
        XCTAssertEqual(dividers(), 0, "The second Backspace leaves the divider")
        // With text, one Backspace at the line's start.
        slash(app, "trenn", pick: "block-divider")
        editor = activeEditor(app, "No line after the second divider")
        Thread.sleep(forTimeInterval: 1.0)
        editor.typeText("Linie\(stamp)")
        Thread.sleep(forTimeInterval: 0.8)
        for _ in "Linie\(stamp)" { editor.typeKey(.leftArrow, modifierFlags: []) }
        editor.typeText(XCUIKeyboardKey.delete.rawValue)
        Thread.sleep(forTimeInterval: 1.0)
        XCTAssertEqual(dividers(), 0, "Backspace at the start of Linie\(stamp) leaves the divider before it")
        XCTAssertTrue(waitForText(activeEditor(app), contains: "Linie\(stamp)"), "The line lost its text")
        snapshot(app, "117-removed")
        finishEditing(app)
        waitForSync(app)
    }

    /// Backspace at a block's start as on the web: a quote's first line leaves the quote, an empty callout goes whole
    /// (the cursor lands in the text before it), and a toggle's title dissolves the toggle. All three did nothing. The
    /// script checks that "Gehoben<stamp>!" and "Aufgeloest<stamp>" are paragraphs of the page.
    func test93_BackspaceLeavesQuoteCalloutAndToggle() {
        let app = launchPage()
        _ = appendParagraph(app)
        slash(app, "zit", pick: "block-quote")
        var editor = activeEditor(app, "Quote doesn't become editable")
        Thread.sleep(forTimeInterval: 0.8)
        editor.typeText("Gehoben\(stamp)")
        Thread.sleep(forTimeInterval: 0.6)
        editor.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5)).withOffset(CGVector(dx: 2, dy: 0)).tap()
        Thread.sleep(forTimeInterval: 1.2)
        var hides = keyboardHides(app)
        editor.typeText(XCUIKeyboardKey.delete.rawValue)
        Thread.sleep(forTimeInterval: 1.5)
        editor = activeEditor(app, "No editor after Backspace at the quote's start")
        XCTAssertEqual(editor.value as? String, "Gehoben\(stamp)", "The line lost its text leaving the quote")
        XCTAssertEqual(keyboardHides(app), hides, "The keyboard hid on Backspace at the quote's start")

        // An empty callout below it: Backspace removes it, and the cursor is at the end of the line before.
        editor.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5)).withOffset(CGVector(dx: -2, dy: 0)).tap()
        Thread.sleep(forTimeInterval: 0.8)
        editor.typeText("\n")
        Thread.sleep(forTimeInterval: 1.2)
        slash(app, "callout", pick: "block-callout")
        editor = activeEditor(app, "Callout doesn't become editable")
        Thread.sleep(forTimeInterval: 1.2)
        hides = keyboardHides(app)
        editor.typeText(XCUIKeyboardKey.delete.rawValue)
        Thread.sleep(forTimeInterval: 1.5)
        editor = activeEditor(app, "No editor after Backspace in the empty callout")
        XCTAssertEqual(editor.value as? String, "Gehoben\(stamp)", "The cursor isn't in the line before the callout")
        editor.typeText("!")
        XCTAssertEqual(keyboardHides(app), hides, "The keyboard hid on Backspace in the empty callout")
        snapshot(app, "93-callout-gone")

        // A toggle below it: Backspace at its title's start dissolves it.
        editor.typeText("\n")
        Thread.sleep(forTimeInterval: 1.2)
        slash(app, "toggle", pick: "block-toggle")
        editor = activeEditor(app, "Toggle doesn't become editable")
        Thread.sleep(forTimeInterval: 0.8)
        editor.typeText("Aufgeloest\(stamp)")
        Thread.sleep(forTimeInterval: 0.6)
        editor.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5)).withOffset(CGVector(dx: 2, dy: 0)).tap()
        Thread.sleep(forTimeInterval: 1.2)
        hides = keyboardHides(app)
        editor.typeText(XCUIKeyboardKey.delete.rawValue)
        Thread.sleep(forTimeInterval: 1.5)
        editor = activeEditor(app, "No editor after Backspace at the toggle title's start")
        XCTAssertEqual(editor.value as? String, "Aufgeloest\(stamp)", "The title lost its text when its toggle dissolved")
        XCTAssertEqual(keyboardHides(app), hides, "The keyboard hid on Backspace at the toggle title's start")
        snapshot(app, "93-toggle-dissolved")
        finishEditing(app)
    }

    /// Text typed through Return in one go, at XCUITest's pace: each line keeps what was typed for it, in paragraphs, a list
    /// a mark makes and a toggle, and so does the line Backspace goes on in. The new line began with the text of the one
    /// before ("EinsZwei"), or lost its first letters. The script checks the lines.
    func test129_TypingGoesOnThroughReturn() {
        let app = launchPage()
        func expect(_ text: String, _ message: String) {
            Thread.sleep(forTimeInterval: 1.2)
            XCTAssertEqual(activeEditor(app, "No editor in the last line").value as? String, text, message)
        }
        _ = appendParagraph(app)
        activeEditor(app).typeText("Eins\(stamp)\nZwei\(stamp)\nDrei\(stamp)\nVie")
        expect("Vie", "The last of four paragraphs isn't what was typed")
        // The keyboard went on with the letters held for it: it isn't at a sentence's start any more.
        XCTAssertTrue(app.keyboards.keys["e"].exists, "The keyboard still shows capital letters after a letter")
        activeEditor(app).typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 5) + "x")
        expect("Drei\(stamp.dropLast())x", "Backspaces don't go on in the line before")
        finishEditing(app)

        _ = appendParagraph(app)
        activeEditor(app).typeText("- Punkt\(stamp)\nNoch\(stamp)")
        expect("Noch\(stamp)", "The second item isn't what was typed")
        finishEditing(app)

        _ = appendParagraph(app)
        slash(app, "toggle", pick: "block-toggle")
        Thread.sleep(forTimeInterval: 1.2)
        activeEditor(app).typeText("Kopf\(stamp)\nBauch\(stamp)")
        expect("Bauch\(stamp)", "The toggle's content isn't what was typed")
        snapshot(app, "129-typed")
        finishEditing(app)
        waitForSync(app)
    }

    /// An empty line shows the web's placeholder: the hint at "/" in a paragraph, "Heading 1" once "# " made a heading of
    /// it; the first letter takes it away.
    func test96_EmptyLineShowsPlaceholder() {
        let app = launchPage()
        var editor = appendParagraph(app)
        let placeholder = app.staticTexts["editor-placeholder"]
        XCTAssertTrue(placeholder.appears(within: 5), "No placeholder on the new empty line")
        XCTAssertTrue(placeholder.label.contains("/"), "The placeholder doesn't point at “/”: \(placeholder.label)")
        snapshot(app, "96-paragraph")
        editor.typeText("# ")
        Thread.sleep(forTimeInterval: 1.5)
        editor = activeEditor(app, "No editor in the heading “# ” made")
        XCTAssertTrue(placeholder.appears(within: 5), "No placeholder in the empty heading")
        XCTAssertTrue(["Überschrift 1", "Heading 1"].contains(placeholder.label), "Wrong placeholder in a heading: \(placeholder.label)")
        editor.typeText("Platzhalter\(stamp)")
        XCTAssertTrue(placeholder.goes(within: 3), "The placeholder stays over typed text")
        snapshot(app, "96-typed")
        finishEditing(app)
    }

    /// Hardware keys as the web editor's shortcuts: ⌘⌥2 makes a heading 2 of the line, ⌘⇧8 a bullet item of the next one,
    /// and Tab moves the item after it a level in, without a tab character. The script checks the heading
    /// "Taste<stamp>" and "Unter<stamp>" nested under "Liste<stamp>". Return with Shift or ⌘ (a line break) isn't
    /// tested here: XCUITest doesn't send Return with a modifier as a hardware key in the simulator (probe of November
    /// 15, 2026); the unit tests cover it.
    func test99_HardwareKeysAsOnTheWeb() {
        let app = launchPage()
        var editor = appendParagraph(app)
        editor.typeText("Taste\(stamp)")
        waitForKeyboard(app)
        editor.typeKey("2", modifierFlags: [.command, .option])
        Thread.sleep(forTimeInterval: 1.5)
        editor = activeEditor(app, "No editor in the heading ⌘⌥2 made")
        editor.typeText("\n")
        Thread.sleep(forTimeInterval: 1.2)
        editor = activeEditor(app, "No editor after Return in the heading")
        editor.typeText("Liste\(stamp)")
        waitForKeyboard(app)
        editor.typeKey("8", modifierFlags: [.command, .shift])
        XCTAssertTrue(app.buttons["editor-indent"].appears(within: 5), "⌘⇧8 didn't make a list item of the line")
        editor = activeEditor(app)
        editor.typeText("\n")
        Thread.sleep(forTimeInterval: 1.2)
        editor = activeEditor(app, "No editor in the new list item")
        editor.typeText("Unter\(stamp)")
        waitForKeyboard(app)
        editor.typeKey(.tab, modifierFlags: [])
        Thread.sleep(forTimeInterval: 1.5)
        XCTAssertEqual(activeEditor(app).value as? String, "Unter\(stamp)", "Tab put a character into the item, or it lost its text")
        snapshot(app, "99-keys")
        finishEditing(app)
        waitForSync(app)
    }

    /// ↓ in a block's last line goes to the block below, ↑ in its first line back, as the web's arrows go through the
    /// page; three Returns at a code block's end leave it for a paragraph after it. The script checks that "let x = 1"
    /// is still the code and "Nach<stamp>" the paragraph right after it.
    func test100_ArrowsMoveBetweenBlocks() {
        let app = launchPage()
        var editor = edit(app, blockContaining: "Erster Absatz")
        waitForKeyboard(app)
        editor.typeKey(.downArrow, modifierFlags: [])
        Thread.sleep(forTimeInterval: 1)
        editor = activeEditor(app)
        XCTAssertTrue((editor.value as? String)?.hasPrefix("Punkt eins") == true, "↓ didn't go to the list item below: \(editor.value ?? "nil")")
        editor.typeKey(.upArrow, modifierFlags: [])
        Thread.sleep(forTimeInterval: 1)
        editor = activeEditor(app)
        XCTAssertTrue((editor.value as? String)?.contains("Erster Absatz") == true, "↑ didn't go back to the paragraph: \(editor.value ?? "nil")")
        finishEditing(app)

        editor = edit(app, blockContaining: "let x = 1")
        editor.typeText("\n\n\n")
        Thread.sleep(forTimeInterval: 1.5)
        editor = activeEditor(app, "No editor after three Returns in code")
        XCTAssertEqual(editor.value as? String, "", "Three Returns didn't leave the code for an empty paragraph")
        editor.typeText("Nach\(stamp)")
        snapshot(app, "100-after-code")
        finishEditing(app)
        waitForSync(app)
    }

    /// ⌘Z goes through the engine's history, as the toolbar's Undo: it takes back a conversion, which the text view's own
    /// undo never saw. "Zurueck<stamp>" is a paragraph again after ⌘⌥2 made a heading of it; the script checks it on the
    /// server too, with the "!" typed after the undo.
    func test101_SystemUndoThroughTheHistory() {
        let app = launchPage()
        var editor = appendParagraph(app)
        editor.typeText("Zurueck\(stamp)")
        Thread.sleep(forTimeInterval: 1.5)
        waitForKeyboard(app)
        editor.typeKey("2", modifierFlags: [.command, .option])
        XCTAssertTrue(waitForBlockType("H2", in: app), "⌘⌥2 didn't make a heading 2 of the line: \(blockType(app))")
        editor = activeEditor(app, "No editor in the heading ⌘⌥2 made")
        // ⌘Z until the line is text again, at most three times. The text view handles ⌘Z itself, and iOS passes such
        // a key on only in its hardware keyboard mode: for the first ⌘Z after a launch the app wasn't asked anything,
        // the second arrived (the app's log in four probe runs, November 19, 2026). `Tools/run-uitests.sh` keeps the
        // on-screen keyboard up, so every launch starts out of that mode; the editor's own key commands, as ⌘⌥2,
        // arrive in either. An arrow key first, a second before ⌘Z, got it through in three of four runs.
        for _ in 0..<3 where blockType(app) != "Text" {
            waitForKeyboard(app)
            editor.typeKey("z", modifierFlags: .command)
            _ = waitForBlockType("Text", in: app, timeout: 3)
        }
        XCTAssertEqual(blockType(app), "Text", "⌘Z didn't take ⌘⌥2 back")
        editor = activeEditor(app, "No editor after ⌘Z")
        // Waited for: the editor starts again in the paragraph.
        XCTAssertTrue(waitForText(editor, contains: "Zurueck\(stamp)", expected: true), "⌘Z changed the text instead of the block's type")
        XCTAssertEqual(editor.value as? String, "Zurueck\(stamp)", "⌘Z changed the text instead of the block's type")
        // A letter typed after the undo: on the server it shows that the page still sent its changes then. The
        // paragraph without it was also there when the page had stopped sending before ⌘⌥2 (V55). That the heading
        // itself was on the server in between, no check after the run can show.
        editor.typeText("!")
        XCTAssertTrue(waitForText(editor, contains: "Zurueck\(stamp)!", expected: true), "A letter typed after ⌘Z didn't arrive")
        snapshot(app, "101-undone")
        finishEditing(app)
        waitForSync(app)
    }

    /// Return in an empty last item of a nested list makes it an item of the list around it, and Backspace at the start of
    /// the line right after the list joins it with the list's last line, as on the web. They made a line without a bullet
    /// in the item above and did nothing. The script checks that "Hoch<stamp>Dran<stamp>" is the item after "Aussen<stamp>",
    /// whose nested list holds "Tiefer<stamp>".
    func test102_NestedReturnAndBackspaceAfterList() {
        let app = launchPage()
        _ = appendParagraph(app)
        slash(app, "bullet", pick: "block-bulletList")
        var editor = activeEditor(app, "No editor in the list")
        Thread.sleep(forTimeInterval: 0.8)
        editor.typeText("Aussen\(stamp)\n")
        Thread.sleep(forTimeInterval: 1.2)
        editor = activeEditor(app, "No editor in the second item")
        editor.typeText("Tiefer\(stamp)")
        Thread.sleep(forTimeInterval: 1.2)
        tapToolbarButton(app, "editor-indent")
        Thread.sleep(forTimeInterval: 1.5)
        editor = activeEditor(app, "No editor after indenting")
        editor.typeText("\n")
        Thread.sleep(forTimeInterval: 1.2)
        editor = activeEditor(app, "No editor in the new nested item")
        // Empty, the nested list's last item: Return takes it a level up, where it's the outer list's second item, which
        // can go in again. As a line of the item above, it would sit in that list's first item, which can't.
        editor.typeText("\n")
        Thread.sleep(forTimeInterval: 1.5)
        editor = activeEditor(app, "No editor after Return in the empty nested item")
        let indent = app.buttons["editor-indent"]
        XCTAssertTrue(indent.appears(within: 5), "Return in the empty nested item left the list")
        wait(for: [expectation(for: NSPredicate(format: "isEnabled == true"), evaluatedWith: indent)], timeout: 8)
        editor.typeText("Hoch\(stamp)\n")
        Thread.sleep(forTimeInterval: 1.2)
        editor = activeEditor(app, "No editor in the item after Hoch")
        editor.typeText("\n")
        Thread.sleep(forTimeInterval: 1.5)
        editor = activeEditor(app, "No editor in the line after the list")
        editor.typeText("Dran\(stamp)")
        Thread.sleep(forTimeInterval: 0.6)
        // To the line's start with a tap left of its text (see test44).
        editor.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5)).withOffset(CGVector(dx: 2, dy: 0)).tap()
        Thread.sleep(forTimeInterval: 1.2)
        editor.typeText(XCUIKeyboardKey.delete.rawValue)
        Thread.sleep(forTimeInterval: 1.5)
        editor = activeEditor(app, "No editor after Backspace at the start of the line after the list")
        XCTAssertEqual(editor.value as? String, "Hoch\(stamp)Dran\(stamp)", "Backspace didn't join the line with the list's last item")
        snapshot(app, "102-joined")
        finishEditing(app)
        waitForSync(app)
    }

    /// The page shows its engine as a web page WebKit counts as visible (`EngineHost`): the engine's page answers
    /// "visible" to `document.visibilityState`. Hidden, the engine still syncs in the simulator, which doesn't stop the
    /// processes WebKit suspends; on a device the page then said "Connecting" until the next edit. Read once the page
    /// has synced: not again after a sheet or the camera covered it. Changes nothing on the page.
    func test106_PageShowsTheEngineAsAVisiblePage() {
        let app = launch(openPage: true, extraEnvironment: ["DOCMOST_DEBUG_ENGINE_VISIBILITY": "1"])
        waitForSync(app)
        let probe = element(app, "engine-visibility")
        XCTAssertTrue(probe.appears(within: 10), "The page doesn't say how visible its engine is")
        let visible = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "visible"), object: probe)
        if XCTWaiter().wait(for: [visible], timeout: 10) != .completed {
            XCTFail("WebKit counts the engine's page as “\(probe.label)”, not as visible: the page view doesn't show it")
        }
    }

    /// Backspace as on the web, with the keyboard staying up: in an empty code block it makes a paragraph of it, and at
    /// the start of a list's first item it takes the line out of the list, with its text. Both used to do nothing. The
    /// script checks that "Text<stamp>" and "Raus<stamp>" are paragraphs of the page.
    func test90_BackspaceLeavesCodeAndList() {
        let app = launchPage()
        _ = appendParagraph(app)
        slash(app, "code", pick: "block-codeBlock")
        XCTAssertTrue(app.buttons["editor-language"].appears(within: 8), "No code block")
        var editor = activeEditor(app, "No editor in the code block")
        Thread.sleep(forTimeInterval: 1.2)
        var hides = keyboardHides(app)
        editor.typeText(XCUIKeyboardKey.delete.rawValue)
        XCTAssertTrue(app.buttons["editor-language"].goes(within: 5), "Backspace leaves the empty code block a code block")
        editor = activeEditor(app, "No editor after Backspace in the empty code block")
        Thread.sleep(forTimeInterval: 1.2)
        XCTAssertEqual(keyboardHides(app), hides, "The keyboard hid on Backspace in the empty code block")
        editor.typeText("Text\(stamp)\n")
        Thread.sleep(forTimeInterval: 1.2)
        editor = activeEditor(app, "No editor after Return")
        slash(app, "bullet", pick: "block-bulletList")
        editor = activeEditor(app, "No editor in the list")
        Thread.sleep(forTimeInterval: 0.8)
        editor.typeText("Raus\(stamp)")
        Thread.sleep(forTimeInterval: 0.6)
        // To the item's start with a tap left of its text (see test44).
        editor.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5)).withOffset(CGVector(dx: 2, dy: 0)).tap()
        Thread.sleep(forTimeInterval: 1.2)
        hides = keyboardHides(app)
        editor.typeText(XCUIKeyboardKey.delete.rawValue)
        Thread.sleep(forTimeInterval: 1.5)
        editor = activeEditor(app, "No editor after Backspace at the first item's start")
        XCTAssertEqual(editor.value as? String, "Raus\(stamp)", "The line lost its text leaving the list")
        snapshot(app, "90-left-list")
        XCTAssertEqual(keyboardHides(app), hides, "The keyboard hid on Backspace at the first item's start")
        finishEditing(app)
    }

    /// A pasted link to a page of this server becomes a mention of the page, as on the web (since Docmost 0.10). The
    /// server check expects the test page's mention in the paragraph with "Verweis<stamp>".
    func test74_PastePageLink() throws {
        let server = try XCTUnwrap(environment["DOCMOST_DEBUG_SERVER"]), pageId = try XCTUnwrap(environment["DOCMOST_DEBUG_PAGE"])
        let title = environment["DOCMOST_UITEST_PAGE_TITLE"] ?? "Editor-Test"
        UIPasteboard.general.string = "\(server)/p/\(pageId)"
        let app = launchPage()
        // Into the empty paragraph: there, tapping the cursor shows "Paste" (in text, a tap only moves the cursor).
        let editor = appendParagraph(app)
        paste(into: editor, in: app)
        XCTAssertTrue(waitForText(editor, contains: title, timeout: 10), "The pasted page link doesn't become a mention: “\(editor.value ?? "")”")
        XCTAssertFalse((editor.value as? String ?? "").contains("http"), "The page link stays as text")
        // The space as a tap on the on-screen keyboard, as a person types: after a paste into the editor, key events
        // such as `typeText` sends (a hardware keyboard's too) can go nowhere until something is typed on the on-screen
        // keyboard or the cursor moves (BACKLOG).
        let space = app.keyboards.keys.matching(NSPredicate(format: "label IN %@", ["space", "Leerzeichen"])).firstMatch
        XCTAssertTrue(space.appears(within: 5), "No space key on the keyboard")
        waitForKeyboard(app)
        // Tapped within a second of the paste, the space arrives, but the keys after it still go nowhere.
        Thread.sleep(forTimeInterval: 2)
        space.tap()
        let typed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in ((editor.value as? String) ?? "").count > title.count }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [typed], timeout: 5), .completed, "The space typed after the mention is lost: “\(editor.value ?? "")”")
        editor.typeText("Verweis\(stamp)")
        XCTAssertTrue(waitForText(editor, contains: "Verweis\(stamp)"), "Text typed after the mention is lost: “\(editor.value ?? "")”")
        snapshot(app, "74-page-mention")
        finishEditing(app)
    }

    /// Text pasted with line breaks goes in in one step, each line its own paragraph (Tools/run-uitests.sh checks them),
    /// and typing goes on where the paste ends. One Return per line took seconds for many lines, jumping from line to line.
    func test83_PasteLines() {
        UIPasteboard.general.string = "Zeile1\(stamp)\nZeile2\(stamp)\nZeile3\(stamp)"
        let app = launchPage()
        let editor = appendParagraph(app)
        paste(into: editor, in: app)
        XCTAssertTrue(waitForText(editor, contains: "Zeile3\(stamp)", timeout: 10), "The editor isn't in the last pasted line: “\(editor.value ?? "")”")
        XCTAssertFalse((editor.value as? String ?? "").contains("Zeile2\(stamp)"), "The pasted lines stay in one line: “\(editor.value ?? "")”")
        // The space as a tap on the on-screen keyboard: key events after a paste can go nowhere until then (test74).
        let space = app.keyboards.keys.matching(NSPredicate(format: "label IN %@", ["space", "Leerzeichen"])).firstMatch
        XCTAssertTrue(space.appears(within: 5), "No space key on the keyboard")
        waitForKeyboard(app)
        // Tapped within a second of the paste, the space arrives, but the keys after it still go nowhere.
        Thread.sleep(forTimeInterval: 2)
        space.tap()
        XCTAssertTrue(waitForText(editor, contains: "Zeile3\(stamp) "), "The space key does nothing after the paste")
        editor.typeText("Ende\(stamp)")
        XCTAssertTrue(waitForText(editor, contains: "Zeile3\(stamp) Ende\(stamp)"), "Typing doesn't go on where the paste ends: “\(editor.value ?? "")”")
        snapshot(app, "83-pasted-lines")
        finishEditing(app)
    }

    /// While a block is edited, a long press belongs to the text, not to moving blocks: in the edited text the text
    /// view's magnifier moves the caret ("Lupe<stamp>" at the start of "Erster Absatz"), on another paragraph the caret
    /// goes where the finger was ("Halten<stamp>" at the start of "Letzter Absatz"), and holding and moving the list
    /// onto the heading neither moves it nor ends editing. Without editing, blocks move as before (test7). The server
    /// check expects both texts and the list after the heading.
    func test75_LongPressWhileEditingBelongsToTheText() {
        let app = launchPage()
        var editor = edit(app, blockContaining: "Erster Absatz")
        Thread.sleep(forTimeInterval: 0.6)
        // Left of the first letter: the editor's frame reaches a little beyond its text.
        editor.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 2, dy: 12)).press(forDuration: 1)
        Thread.sleep(forTimeInterval: 0.6)
        editor.typeText("Lupe\(stamp)")
        XCTAssertTrue(waitForText(editor, contains: "Lupe\(stamp)Erster"), "Holding the edited text doesn't move the caret: “\(editor.value ?? "")”")

        // Other tests add to the items (a mention, typed text): by their start.
        func listItem(_ text: String) -> XCUIElement { app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", text)).firstMatch }
        let item = listItem("Punkt zwei")
        let heading = app.staticTexts["Überschrift"].firstMatch
        XCTAssertTrue(scrollTo(item, in: app) && heading.exists, "List or heading not found")
        item.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5))
            .press(forDuration: 1.2, thenDragTo: heading.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)))
        Thread.sleep(forTimeInterval: 1)
        snapshot(app, "75-held-and-moved")
        // The long press put the caret into "Punkt zwei": the editor lies on it, still below the heading.
        let held = activeEditor(app, timeout: 2, "Holding and moving a block ends editing")
        XCTAssertTrue((held.value as? String)?.hasPrefix("Punkt zwei") == true, "Holding “Punkt zwei” doesn't edit it: “\(held.value ?? "")”")
        XCTAssertGreaterThan(held.frame.minY, app.staticTexts["Überschrift"].firstMatch.frame.minY, "Holding and moving a block while editing moves it")

        let paragraph = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Letzter Absatz")).firstMatch
        XCTAssertTrue(scrollTo(paragraph, in: app, anchor: CGVector(dx: 0, dy: 0.5)), "“Letzter Absatz” not found")
        paragraph.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5)).withOffset(CGVector(dx: 1, dy: 0)).press(forDuration: 1)
        editor = activeEditor(app, "Holding another paragraph doesn't edit it")
        XCTAssertTrue(waitForText(editor, contains: "Letzter Absatz"), "Holding another paragraph edits a different one: “\(editor.value ?? "")”")
        Thread.sleep(forTimeInterval: 0.6)
        editor.typeText("Halten\(stamp)")
        snapshot(app, "75-typed")
        XCTAssertTrue(waitForText(editor, contains: "Halten\(stamp)Letzter"), "Holding another paragraph doesn't put the caret where the finger was: “\(editor.value ?? "")”")
        finishEditing(app)
    }

    /// What the toolbar's Block type button shows: "Text", "H2", "List", "Code".
    private func blockType(_ app: XCUIApplication) -> String {
        let button = app.buttons["editor-block-type"]
        // Asked of a button that isn't there, XCUITest fails the test instead of answering.
        return button.exists ? button.value as? String ?? "nothing" : "no button"
    }

    /// Waits until the toolbar's Block type button shows `title`.
    private func waitForBlockType(_ title: String, in app: XCUIApplication, timeout: TimeInterval = 5) -> Bool {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", title), object: app.buttons["editor-block-type"])
        return XCTWaiter.wait(for: [expectation], timeout: timeout) == .completed
    }
}
