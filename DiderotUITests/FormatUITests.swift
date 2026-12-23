import XCTest

/// Formats, colors, lists' levels and mentions, through the toolbar, Markdown marks and the format menu.
@MainActor final class FormatUITests: EditorTestCase {
    /// "@Editor" in a list item → suggestion "Editor-Test" → mention. Bold on part of it ("Test") keeps the mention,
    /// as on the web, where a selection covers it whole or not at all.
    func test10_MentionPage() {
        let app = launchPage()
        let editor = edit(app, blockContaining: "Punkt zwei")
        editor.typeText(" @Editor")
        let suggestion = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "mention-page-", "Editor-Test")).firstMatch
        XCTAssertTrue(suggestion.appears(within: 10), "No page suggestion for the mention")
        snapshot(app, "10-mention")
        suggestion.tap()
        Thread.sleep(forTimeInterval: 0.8)
        editor.typeText("danach\(stamp)")
        snapshot(app, "10-inserted")
        // Back over the typed word and the space after the mention, then select the mention's last 4 characters.
        for _ in " danach\(stamp)" { editor.typeKey(.leftArrow, modifierFlags: []) }
        for _ in "Test" { editor.typeKey(.leftArrow, modifierFlags: .shift) }
        let bold = app.buttons["format-bold"]
        bold.tap()
        XCTAssertTrue(bold.wait(for: \.isSelected, toEqual: true, timeout: 3), "Bold isn't marked active on part of the mention")
        snapshot(app, "10-part-bold")
        finishEditing(app)
    }

    /// Keyboard toolbar buttons except bold (test1) and comment, in a separate paragraph at the page end: formats as
    /// typing attributes, line break, link, undo/redo of text and block type, insert, code block, duplicate, delete.
    /// The script checks the server state ("Toolbar: …").
    func test15_ToolbarActions() {
        let app = launchPage()
        var editor = appendBlock(app, editable: "New paragraph doesn't become editable")
        XCTAssertTrue(app.buttons["format-italic"].appears(within: 8), "Toolbar missing")
        editor.typeText("Leiste\(stamp)")
        // Typing attributes: toggle on, type a word, toggle off.
        for (id, word) in [("format-italic", "Kursiv"), ("format-underline", "Unter"), ("format-strike", "Durch"),
                           ("format-highlight", "Mark")] {
            editor.typeText(" ")
            tapToolbarButton(app, id)
            editor.typeText("\(word)\(stamp)")
            tapToolbarButton(app, id)
        }
        // As on the web, inline code ("</>") sits with the formats; the code block has its own button.
        editor.typeText(" ")
        tapToolbarButton(app, "format-code")
        editor.typeText("Kode\(stamp)")
        tapToolbarButton(app, "format-code")
        tapToolbarButton(app, "format-linebreak")
        editor.typeText("Umbruch\(stamp)")
        snapshot(app, "15-formats")

        // Link without a selection: the address is appended as linked text and editing continues.
        tapToolbarButton(app, "format-link")
        let address = app.textFields["link-address"]
        XCTAssertTrue(address.appears(within: 5), "Link sheet missing")
        address.tap()
        address.typeText("https://example.com/\(stamp)")
        snapshot(app, "15-link-sheet")
        app.buttons.matching(NSPredicate(format: "identifier == 'link-apply' OR label IN %@", ["Apply", "Übernehmen"])).firstMatch.tap()
        editor = activeEditor(app, timeout: 5, "Paragraph is no longer being edited after the link")
        XCTAssertTrue(waitForText(editor, contains: "example.com/\(stamp)"), "Link address missing in the paragraph")
        snapshot(app, "15-link")
        // Typing right after the link continues outside it, as on the web. Short, no stamp: if the line wrapped, the
        // block center that "Duplicate" taps below would land on the link.
        editor = editorAfterSheet(app, closing: address)
        editor.typeText(" Danach")

        // Link to a page: as on the web, the whole result row takes the tap, even the empty middle between the short
        // title and the space. Cancel leaves the paragraph unchanged.
        tapToolbarButton(app, "format-link")
        XCTAssertTrue(address.appears(within: 5), "Link sheet missing")
        let pageSearch = app.textFields.matching(NSPredicate(format: "placeholderValue IN %@", ["Search pages", "Seiten suchen"])).firstMatch
        pageSearch.tap()
        // The test page itself: always there with this title, unlike the sample pages a person may rename.
        let target = environment["DOCMOST_UITEST_PAGE_TITLE"] ?? "Editor-Test"
        pageSearch.typeText(target)
        let pageResult = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", target + ",")).firstMatch
        XCTAssertTrue(pageResult.appears(within: 10), "Page search doesn't find “\(target)”")
        // The list moves with the keyboard, which can fold away after the typing.
        waitForKeyboard(app)
        waitUntilStill(pageResult)
        pageResult.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(waitForText(address, contains: "/p/"), "Tap in the middle of the page row doesn't take its link")
        snapshot(app, "15-link-page")
        button(app, labels: ["Cancel", "Abbrechen"]).tap()
        editor = editorAfterSheet(app, closing: pageSearch)

        Thread.sleep(forTimeInterval: 1.2)
        editor.typeText(" Rueck\(stamp)")
        Thread.sleep(forTimeInterval: 1.2)
        tapToolbarButton(app, "editor-undo")
        XCTAssertTrue(waitForText(editor, contains: "Rueck\(stamp)", expected: false), "Undo doesn't remove the typed word")
        tapToolbarButton(app, "editor-redo")
        XCTAssertTrue(waitForText(editor, contains: "Rueck\(stamp)"), "Redo doesn't restore the word")
        tapToolbarButton(app, "editor-undo")
        XCTAssertTrue(waitForText(editor, contains: "Rueck\(stamp)", expected: false), "Second undo doesn't remove the word")

        // Block type: heading 2, undo, redo (result: heading 2).
        tapToolbarButton(app, "editor-block-type")
        app.buttons["type-heading2"].tap()
        activeEditor(app, "No editor after the conversion")
        Thread.sleep(forTimeInterval: 1.2)
        tapToolbarButton(app, "editor-undo")
        Thread.sleep(forTimeInterval: 1.0)
        snapshot(app, "15-heading-undone")
        tapToolbarButton(app, "editor-redo")
        Thread.sleep(forTimeInterval: 1.0)
        snapshot(app, "15-heading")

        // Insert via "+": insert menu below the block, new paragraph after it.
        tapToolbarButton(app, "editor-insert")
        let insertParagraph = app.buttons["slash-block-paragraph"]
        XCTAssertTrue(insertParagraph.appears(within: 5), "“+” doesn't show the insert list")
        insertParagraph.tap()
        editor = activeEditor(app, "Inserted paragraph doesn't become editable")
        Thread.sleep(forTimeInterval: 0.6)
        editor.typeText("Eingefuegt\(stamp)")
        snapshot(app, "15-inserted")
        // The toolbar's code block button (main row) turns the paragraph into a code block, like "/code".
        Thread.sleep(forTimeInterval: 0.6)
        tapToolbarButton(app, "editor-code-block")
        Thread.sleep(forTimeInterval: 1.5)
        snapshot(app, "15-codeblock")

        let marker = "Leiste\(stamp)"
        _ = edit(app, blockContaining: marker)
        tapToolbarButton(app, "editor-duplicate")
        XCTAssertTrue(waitForCount(app, of: marker, equals: 2), "Duplicate doesn't create a copy")
        snapshot(app, "15-duplicated")
        app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", marker)).element(boundBy: 1).tap()
        activeEditor(app, "Copy doesn't become editable")
        tapToolbarButton(app, "editor-delete")
        let confirm = button(app, labels: ["Delete", "Löschen"])
        XCTAssertTrue(confirm.appears(within: 5), "Delete confirmation missing")
        confirm.tap()
        XCTAssertTrue(waitForCount(app, of: marker, equals: 1), "Delete doesn't remove the copy")
        snapshot(app, "15-deleted")
    }

    /// A list item goes a level in and out with the toolbar's two buttons, as Tab and Shift-Tab do on the web: the line
    /// stays the one being edited, with the keyboard up, and a nested list's first item can't go further in. The script
    /// checks that "EbeneC<stamp>!" is nested under "EbeneB<stamp>".
    func test92_IndentAndOutdentListItems() {
        let app = launchPage()
        _ = appendParagraph(app)
        slash(app, "bullet", pick: "block-bulletList")
        var editor = activeEditor(app)
        Thread.sleep(forTimeInterval: 0.8)
        for word in ["EbeneA", "EbeneB"] {
            editor.typeText("\(word)\(stamp)\n")
            Thread.sleep(forTimeInterval: 1.2)
            editor = activeEditor(app, "No editor in the next item")
        }
        editor.typeText("EbeneC\(stamp)")
        Thread.sleep(forTimeInterval: 1.2)
        let hides = keyboardHides(app)
        tapToolbarButton(app, "editor-indent")
        Thread.sleep(forTimeInterval: 1.5)
        editor = activeEditor(app, "No editor after indenting")
        XCTAssertEqual(editor.value as? String, "EbeneC\(stamp)", "The line lost its text when its item went in")
        XCTAssertFalse(app.buttons["editor-indent"].isEnabled, "A nested list's first item is offered to go further in")
        editor.typeText("!")
        snapshot(app, "92-indented")
        // Out again and back in: both ways keep the line.
        tapToolbarButton(app, "editor-outdent")
        Thread.sleep(forTimeInterval: 1.5)
        XCTAssertTrue(app.buttons["editor-indent"].isEnabled, "The item can't go in again after going out")
        tapToolbarButton(app, "editor-indent")
        Thread.sleep(forTimeInterval: 1.5)
        editor = activeEditor(app, "No editor after going out and in")
        XCTAssertEqual(editor.value as? String, "EbeneC\(stamp)!", "The line lost its text going out and in")
        XCTAssertEqual(keyboardHides(app), hides, "The keyboard hid when an item changed its level")
        finishEditing(app)
    }

    /// Markdown marks typed at a paragraph's start turn the line into its block, as the web's input rules do: "- ",
    /// "# ", "1. ", "[] ", "> ", "---" and "``` ". The first and the last are typed in one go with their text: the line
    /// stays the one being edited, so no letter is lost. The script checks each block.
    func test94_MarkdownMarksTurnLines() {
        let app = launchPage()
        _ = appendParagraph(app)
        var editor = activeEditor(app)
        let hides = keyboardHides(app)
        editor.typeText("- Mdliste\(stamp)")
        Thread.sleep(forTimeInterval: 1.5)
        editor = activeEditor(app, "No editor in the list a mark made")
        XCTAssertEqual(editor.value as? String, "Mdliste\(stamp)", "Letters typed right after the mark were lost, or the mark stayed")
        XCTAssertTrue(app.buttons["editor-indent"].exists, "“- ” didn't make a list item of the line")
        XCTAssertEqual(keyboardHides(app), hides, "The keyboard hid when a mark turned the line")
        snapshot(app, "94-list")
        /// Leaves the list or quote with two Returns, then types the mark and, a moment later, the text.
        func line(_ mark: String, _ word: String, returns: Int) {
            for _ in 0..<returns {
                editor.typeText("\n")
                Thread.sleep(forTimeInterval: 1.2)
                editor = activeEditor(app, "No editor after Return")
            }
            editor.typeText(mark)
            Thread.sleep(forTimeInterval: 1.5)
            editor = activeEditor(app, "No editor after the mark “\(mark)”")
            editor.typeText("\(word)\(stamp)")
            Thread.sleep(forTimeInterval: 0.8)
        }
        line("# ", "Mdkopf", returns: 2)
        XCTAssertEqual(editor.value as? String, "Mdkopf\(stamp)", "“# ” left its mark in the line")
        line("1. ", "Mdzahl", returns: 1)
        line("[] ", "Mdhaken", returns: 2)
        line("> ", "Mdzitat", returns: 2)
        XCTAssertEqual(keyboardHides(app), hides, "The keyboard hid when a mark turned a line into a heading, list or quote")
        snapshot(app, "94-blocks")
        // The divider takes the line's place, as "/divider" does: the cursor goes on in a new line below it.
        line("---", "Mdnach", returns: 2)
        snapshot(app, "94-divider")
        // A code block, in one go too: it has no id, and the line is followed to where the engine puts it.
        editor.typeText("\n")
        Thread.sleep(forTimeInterval: 1.2)
        editor = activeEditor(app, "No editor after Return")
        let hidesBeforeCode = keyboardHides(app)
        editor.typeText("``` Mdcode\(stamp)")
        Thread.sleep(forTimeInterval: 1.5)
        editor = activeEditor(app, "No editor in the code block a mark made")
        XCTAssertEqual(editor.value as? String, "Mdcode\(stamp)", "Letters typed right after “``` ” were lost, or the mark stayed")
        XCTAssertTrue(app.buttons["editor-language"].appears(within: 5), "“``` ” didn't make a code block of the line")
        XCTAssertEqual(keyboardHides(app), hidesBeforeCode, "The keyboard hid when a mark turned a line into a code block")
        snapshot(app, "94-code")
        finishEditing(app)
    }

    /// "Format" in the selection menu offers bold, italic and underline, but not "More…": the system's formatting panel
    /// set fonts, sizes, colors, line height and alignment, which the editor showed and saving dropped without a word.
    /// Changes nothing on the page.
    func test95_FormatMenuOffersOnlyKeptFormats() {
        let app = launchPage()
        let editor = edit(app, blockContaining: "Erster Absatz")
        editor.doubleTap()
        // On a narrow screen the menu shows Cut, Copy and Paste first; its arrow opens all of its entries.
        let next = app.buttons.matching(NSPredicate(format: "label IN %@", ["Nächste Seite", "Next Page", "Next page"])).firstMatch
        XCTAssertTrue(next.appears(within: 5), "No selection menu after a double tap on a word")
        next.tap()
        let format = app.buttons["Format"]
        XCTAssertTrue(format.appears(within: 5), "No “Format” in the selection menu")
        format.tap()
        // The system's entries have no identifier; the toolbar's Bold and the page's "…" ("More") have one.
        let bold = app.buttons.matching(NSPredicate(format: "identifier == '' AND label IN %@", ["Fett", "Bold"])).firstMatch
        XCTAssertTrue(bold.appears(within: 5), "“Format” doesn't offer bold")
        snapshot(app, "95-format")
        let more = app.buttons.matching(NSPredicate(format: "identifier == '' AND (label BEGINSWITH 'Mehr' OR label BEGINSWITH 'More')"))
        XCTAssertEqual(more.count, 0, "“Format” offers the system's formatting panel, whose fonts, sizes and colors aren't saved")
        // Closes the menu, and the editor with it.
        editor.tap()
        finishEditing(app)
    }

    /// The selection over several blocks, whose value is the selected text.
    private func pageSelection(_ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: "page-selection").firstMatch
    }

    private func waitForSelection(_ app: XCUIApplication, _ text: String, timeout: TimeInterval = 5, line: UInt = #line) {
        let selection = pageSelection(app)
        XCTAssertTrue(selection.appears(within: timeout), "Nothing is selected across blocks", line: line)
        let deadline = Date().addingTimeInterval(timeout)
        while selection.value as? String != text, Date() < deadline { Thread.sleep(forTimeInterval: 0.1) }
        XCTAssertEqual(selection.value as? String, text, "Another text is selected", line: line)
    }

    /// Selects from the end of the active line's first word back to `x` points into the text block `label`, by the handle
    /// at the word's start: its place is known, right above the first line in the text view's insets, and the line goes on
    /// lying that far below the finger.
    private func selectBack(_ app: XCUIApplication, to label: String, x: CGFloat = 0) {
        let editor = activeEditor(app)
        waitForKeyboard(app)
        waitUntilStill(editor)
        let start = editor.coordinate(withNormalizedOffset: .zero)
        start.withOffset(CGVector(dx: 14, dy: 12)).doubleTap()
        XCTAssertTrue(labeled(app, ["Cut", "Ausschneiden"]).appears(within: 5), "No selection menu after a double tap on a word")
        start.withOffset(CGVector(dx: 5, dy: 2)).press(
            forDuration: 0.1, thenDragTo: textBlock(app, label).coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5)).withOffset(CGVector(dx: x, dy: -16)),
            withVelocity: .slow, thenHoldForDuration: 0.3)
        XCTAssertFalse(app.textViews["active-editor"].appears(within: 0.5), "The line is still being edited")
    }

    private func textBlock(_ app: XCUIApplication, _ label: String) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label == %@", label)).firstMatch
    }

    /// Taps an entry of the menu at the selection. Code blocks have a "Copy" too: the menu's is in the row of `neighbor`.
    private func tapMenu(_ app: XCUIApplication, _ labels: [String], beside neighbor: [String], line: UInt = #line) {
        let other = labeled(app, neighbor)
        XCTAssertTrue(other.appears(within: 5), "No menu at the selection", line: line)
        waitUntilStill(other)
        let entry = app.descendants(matching: .any).matching(NSPredicate(format: "label IN %@", labels)).allElementsBoundByIndex.first { abs($0.frame.midY - other.frame.midY) < 5 }
        XCTAssertNotNil(entry, "\(labels[0]) isn't on the menu's first page", line: line)
        entry?.tap()
    }

    /// A selection's handle dragged out of its list item selects on over the items above. "Copy" at the selection takes
    /// them: pasted into an empty item they take its place, and in an empty paragraph they are a list again (the script
    /// checks that each is there three times).
    func test130_SelectAndCopySeveralItems() {
        let app = launchPage()
        appendParagraph(app).typeText("- Kopie1\(stamp)\nKopie2\(stamp)\nKopie3\(stamp)")
        let editor = activeEditor(app)
        XCTAssertTrue(waitForText(editor, contains: "Kopie3\(stamp)"), "The list's third item isn't being edited")
        waitForKeyboard(app)
        waitUntilStill(editor)
        let start = editor.coordinate(withNormalizedOffset: .zero)
        let menu = labeled(app, ["Cut", "Ausschneiden"])
        start.withOffset(CGVector(dx: 14, dy: 12)).doubleTap()
        XCTAssertTrue(menu.appears(within: 5), "No selection menu after a double tap on a word")
        // A swipe that begins right below the word's end, a finger's width from its handle, scrolls the page.
        start.withOffset(CGVector(dx: 110, dy: 55)).press(forDuration: 0, thenDragTo: start.withOffset(CGVector(dx: 110, dy: -55)), withVelocity: .fast, thenHoldForDuration: 0)
        XCTAssertFalse(pageSelection(app).appears(within: 1), "A swipe beside a handle selects blocks")
        activeEditor(app).coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        selectBack(app, to: "Kopie1\(stamp)")
        waitForSelection(app, "Kopie1\(stamp)\nKopie2\(stamp)\nKopie3\(stamp)")
        snapshot(app, "130-selected")
        tapMenu(app, ["Copy", "Kopieren"], beside: ["Cut", "Ausschneiden"])
        waitForSelection(app, "Kopie1\(stamp)\nKopie2\(stamp)\nKopie3\(stamp)")

        let copies = app.staticTexts.matching(NSPredicate(format: "label == %@", "Kopie2\(stamp)"))
        func waitForCopies(_ number: Int, _ message: String) {
            let deadline = Date().addingTimeInterval(10)
            while copies.count < number, Date() < deadline { Thread.sleep(forTimeInterval: 0.2) }
            XCTAssertEqual(copies.count, number, message)
        }
        // A tap ends the selection and puts the cursor there.
        textBlock(app, "Kopie3\(stamp)").coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5)).withOffset(CGVector(dx: -2, dy: 0)).tap()
        activeEditor(app).typeText("\n")
        XCTAssertFalse(pageSelection(app).exists, "The selection stays after a tap into the text")
        XCTAssertTrue(waitForText(activeEditor(app), contains: "Kopie", expected: false), "Return makes no new item")
        paste(into: activeEditor(app), in: app)
        waitForCopies(2, "The copied items aren't pasted into the empty item")
        finishEditing(app)
        paste(into: appendParagraph(app), in: app)
        waitForCopies(3, "The copied items aren't pasted into the empty paragraph")
        snapshot(app, "130-pasted")
        finishEditing(app)
    }

    /// A selection that begins and ends within lines goes as on the web: what is typed takes its place and joins the two
    /// lines, undo brings it back, "Cut" takes it to be pasted again (the script checks the lines).
    func test131_SelectionAcrossLinesIsTypedOverAndCut() throws {
        let app = launchPage()
        appendParagraph(app).typeText("Anfang bleibt\(stamp)\nMitte\(stamp)\nRest Ende\(stamp)")
        XCTAssertTrue(waitForText(activeEditor(app), contains: "Ende\(stamp)"), "The third line isn't being edited")
        let hides = keyboardHides(app), first = "Anfang bleibt\(stamp)"
        selectBack(app, to: first, x: 60)
        XCTAssertTrue(pageSelection(app).appears(within: 5), "Nothing is selected across blocks")
        let selected = try XCTUnwrap(pageSelection(app).value as? String), head = selected.components(separatedBy: "\n")[0]
        XCTAssertTrue(selected.hasSuffix("\nMitte\(stamp)\nRest"), "Not up to the end of the first word: \(selected)")
        XCTAssertTrue(first.hasSuffix(head) && !head.isEmpty && head.count < first.count, "Doesn't begin within the first line: \(selected)")
        snapshot(app, "131-selected")
        app.typeText("Neu")
        let joined = "\(first.dropLast(head.count))Neu Ende\(stamp)"
        XCTAssertTrue(waitForText(activeEditor(app), contains: joined), "Typing doesn't replace the selection: \(String(describing: activeEditor(app).value))")
        XCTAssertFalse(textBlock(app, "Mitte\(stamp)").exists, "The line between stays")
        XCTAssertEqual(keyboardHides(app), hides, "The keyboard hid meanwhile")
        for _ in 0..<4 where !textBlock(app, "Mitte\(stamp)").exists {
            tapToolbarButton(app, "editor-undo")
            _ = textBlock(app, "Mitte\(stamp)").appears(within: 2)
        }
        XCTAssertTrue(textBlock(app, first).appears(within: 5) || activeEditor(app).value as? String == first, "Undo doesn't bring the lines back")

        _ = edit(app, blockContaining: "Rest Ende\(stamp)")
        selectBack(app, to: first)
        waitForSelection(app, "\(first)\nMitte\(stamp)\nRest")
        labeled(app, ["Cut", "Ausschneiden"]).tap()
        XCTAssertTrue(waitForText(activeEditor(app), contains: " Ende\(stamp)"), "The cursor isn't where the text was cut")
        XCTAssertFalse(textBlock(app, "Mitte\(stamp)").exists, "The line stays after cutting")
        finishEditing(app)
        paste(into: appendParagraph(app), in: app)
        XCTAssertTrue(textBlock(app, "Mitte\(stamp)").appears(within: 10), "What was cut can't be pasted")
        snapshot(app, "131-pasted")
        finishEditing(app)
        waitForSync(app)
    }

    /// The bar at a selection over several lines formats them all, links and comments on them, and turns them into a list,
    /// with the selection staying (the script checks the items, their marks and the comment).
    func test132_FormatsAcrossLines() {
        let app = launchPage()
        appendParagraph(app).typeText("Fett1\(stamp)\nFett2\(stamp)\nFett3\(stamp)")
        XCTAssertTrue(waitForText(activeEditor(app), contains: "Fett3\(stamp)"), "The third line isn't being edited")
        selectBack(app, to: "Fett1\(stamp)")
        let all = "Fett1\(stamp)\nFett2\(stamp)\nFett3\(stamp)"
        waitForSelection(app, all)
        for id in ["format-bold", "format-italic"] {
            let button = app.buttons[id]
            tapToolbarButton(app, id)
            XCTAssertTrue(button.wait(for: \.isSelected, toEqual: true, timeout: 5), "\(id) doesn't show as set")
        }
        tapToolbarButton(app, "format-italic")
        XCTAssertTrue(app.buttons["format-italic"].wait(for: \.isSelected, toEqual: false, timeout: 5), "Italic doesn't go again")
        waitForSelection(app, all)

        tapToolbarButton(app, "editor-block-type")
        let list = app.buttons["type-bulletList"]
        XCTAssertTrue(list.appears(within: 5), "No list to turn the lines into")
        snapshot(app, "132-kinds")
        list.tap()
        waitForSelection(app, all)

        tapToolbarButton(app, "format-color")
        let red = app.buttons["text-color-red"]
        XCTAssertTrue(red.appears(within: 5), "No text colors")
        tapToolbarButton(app, "text-color-red")

        tapToolbarButton(app, "format-link")
        let address = app.textFields["link-address"]
        XCTAssertTrue(address.appears(within: 5), "No sheet for the link")
        address.tap()
        address.typeText("https://example.com/auswahl\(stamp)")
        app.buttons["link-apply"].tap()
        XCTAssertTrue(address.goes(within: 5), "The link's sheet stays")
        waitForSelection(app, all)
        XCTAssertTrue(app.buttons["format-link"].wait(for: \.isSelected, toEqual: true, timeout: 5), "The lines aren't linked")

        tapToolbarButton(app, "format-comment")
        let comment = element(app, "inline-comment-text")
        XCTAssertTrue(comment.appears(within: 5), "No sheet for the comment")
        comment.tap()
        comment.typeText("Auswahl\(stamp)")
        app.buttons["inline-comment-send"].tap()
        XCTAssertTrue(comment.goes(within: 10), "The comment's sheet stays")
        snapshot(app, "132-formatted")
        tapToolbarButton(app, "editor-done")
        XCTAssertTrue(pageSelection(app).goes(within: 5), "“Done” doesn't end the selection")
        waitForSync(app)
    }

    /// On a page that can't be edited a long press selects a word, and its handle on into the next blocks, to copy them.
    func test133_SelectAcrossBlocksOnReadOnlyPage() {
        let app = launch(openPage: true, extraEnvironment: ["DOCMOST_DEBUG_SERVER_VERSION": "0.99.0"])
        let pill = element(app, "page-status")
        XCTAssertTrue(pill.appears(within: 40), "The page didn't open")
        XCTAssertTrue(["Read only", "Nur lesen"].contains(pill.label), "Status is “\(pill.label)”")
        let first = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Erster Absatz'")).firstMatch
        first.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 14, dy: 10)).press(forDuration: 0.8)
        waitForSelection(app, "Erster")
        XCTAssertFalse(app.keyboards.firstMatch.exists, "A keyboard on a page that can't be edited")
        snapshot(app, "133-word")
        // The handle at the word's end, right below the line. iOS keeps the selected line above the finger, by up
        // to three lines: it goes farther than the item.
        let item = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Punkt eins'")).firstMatch
        let below = textBlock(app, "Aufgabe offen")
        first.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 48, dy: 27)).press(
            forDuration: 0.1, thenDragTo: below.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)), withVelocity: .slow, thenHoldForDuration: 0.3)
        let selected = pageSelection(app).value as? String ?? ""
        XCTAssertTrue(selected.hasPrefix("\(first.label)\n\(item.label)"), "The handle doesn't select on into the list: \(selected)")
        snapshot(app, "133-selected")
        tapMenu(app, ["Copy", "Kopieren"], beside: ["Select All", "Alles auswählen"])
        textBlock(app, "Nach der Tabelle.").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(pageSelection(app).goes(within: 5), "A tap doesn't end the selection")
    }

    /// The toolbar aligns and indents a paragraph as the web's alignment menu and Tab do: the script checks that
    /// "Zentriert<stamp>" is centered and indented two steps.
    func test97_AlignAndIndentParagraph() {
        let app = launchPage()
        let editor = appendParagraph(app)
        editor.typeText("Zentriert\(stamp)")
        let alignment = app.buttons["editor-alignment"]
        XCTAssertTrue(alignment.appears(within: 5), "No “Alignment” in a paragraph's toolbar")
        // The formats come first: on an iPhone bold, italic and underline show without scrolling the toolbar.
        let bold = app.buttons["format-bold"], done = app.buttons["editor-done"]
        XCTAssertLessThan(app.buttons["format-underline"].frame.maxX, done.frame.minX, "Underline isn't on the toolbar's first screen")
        XCTAssertLessThan(bold.frame.minX, app.buttons["format-underline"].frame.minX)
        tapToolbarButton(app, "editor-alignment")
        let center = app.buttons["align-center"]
        XCTAssertTrue(center.appears(within: 5), "No “Align center” in the alignment row")
        center.tap()
        // The row goes back to the toolbar's main row once the paragraph has its new alignment.
        let indent = app.buttons["editor-block-indent"]
        XCTAssertTrue(indent.appears(within: 5), "No “Indent” in a paragraph's toolbar")
        let outdent = app.buttons["editor-block-outdent"]
        XCTAssertFalse(outdent.isEnabled, "“Outdent” enabled in a paragraph that isn't indented")
        tapToolbarButton(app, "editor-block-indent")
        XCTAssertTrue(outdent.wait(for: \.isEnabled, toEqual: true, timeout: 5), "“Outdent” stays disabled after a step in")
        tapToolbarButton(app, "editor-block-indent")
        let said = alignment.value as? String ?? ""
        XCTAssertTrue(["Zentriert", "Center"].contains(said), "“Alignment” doesn't say the paragraph is centered: “\(said)”")
        snapshot(app, "97-aligned")
        XCTAssertEqual(activeEditor(app).value as? String, "Zentriert\(stamp)", "Aligning or indenting changed the text")
        finishEditing(app)
        // Both steps and the alignment reach the server before the next test starts the app anew.
        waitForSync(app)
    }

    /// "Color" in the toolbar sets the web's text colors and highlights, for what is typed next as the format buttons do:
    /// the script checks that "Blau<stamp>" is in the web's blue and "Gruen<stamp>" has its green highlight.
    func test98_TextAndHighlightColors() {
        let app = launchPage()
        let editor = appendParagraph(app)
        editor.typeText("Farben\(stamp) ")
        /// Opens "Color" and picks the swatch `id`; the row goes back to the format buttons.
        func pick(_ id: String) {
            tapToolbarButton(app, "format-color")
            let swatch = app.buttons[id]
            XCTAssertTrue(swatch.appears(within: 5), "No “\(id)” in the color row")
            swatch.tap()
            XCTAssertTrue(app.buttons["format-bold"].appears(within: 5), "The color row stays after a pick")
        }
        pick("text-color-blue")
        editor.typeText("Blau\(stamp)")
        pick("text-color-default")
        editor.typeText(" ")
        pick("highlight-color-green")
        editor.typeText("Gruen\(stamp)")
        pick("highlight-color-default")
        editor.typeText(" Ende")
        snapshot(app, "98-colors")
        finishEditing(app)
    }

    /// ⌘⌥D, as the web's toggle shortcut: the line goes into a new open toggle and the cursor into its empty title; in the
    /// title, the key dissolves the toggle again. The script checks that the open toggle "Faltkopf<stamp>" holds
    /// "Gefaltet<stamp>", and that "Aufgeklappt<stamp>" and "Entfaltet<stamp>" are paragraphs again, one after the other.
    func test104_ToggleKeyWrapsTheLine() {
        let app = launchPage()
        for (line, title) in [("Gefaltet", "Faltkopf"), ("Entfaltet", "Aufgeklappt")] {
            var editor = appendParagraph(app)
            editor.typeText("\(line)\(stamp)")
            waitForKeyboard(app)
            editor.typeKey("d", modifierFlags: [.command, .option])
            // The new toggle's empty title takes the page's one text editor.
            wait(for: [expectation(for: NSPredicate(format: "value == %@", ""), evaluatedWith: editor)], timeout: 8)
            editor = activeEditor(app, "No editor in the toggle's title after ⌘⌥D")
            editor.typeText("\(title)\(stamp)")
            if line == "Entfaltet" {
                waitForKeyboard(app)
                editor.typeKey("d", modifierFlags: [.command, .option])
            }
            snapshot(app, "104-\(line)")
            finishEditing(app)
        }
        waitForSync(app)
    }
}
