import XCTest

/// Blocks and inline content inserted through "/", "+" and a pasted link.
@MainActor final class SlashMenuUITests: EditorTestCase {
    /// "/zit" in a new paragraph → quote; the text lands in the quote.
    func test9_SlashCommandQuote() {
        let app = launchPage()
        var editor = edit(app, blockContaining: "Letzter Absatz")
        editor.typeText("\n")
        editor = activeEditor(app, "No editor after Return")
        Thread.sleep(forTimeInterval: 0.6)
        editor.typeText("/zit")
        let quote = app.buttons["slash-block-quote"]
        XCTAssertTrue(quote.appears(within: 8), "Slash menu shows no quote")
        snapshot(app, "9-slash")
        quote.tap()
        editor = activeEditor(app, "Quote doesn't become editable")
        Thread.sleep(forTimeInterval: 0.6)
        editor.typeText("Zitat\(stamp)")
        snapshot(app, "9-quote")
        finishEditing(app)
    }

    /// "/" lists every web editor entry (scrollable, including diagrams and embeds) and filters while typing; Return
    /// picks the first match: "/trenn" + Return inserts a divider, then typing continues in a new paragraph.
    func test34_InsertMenuListsWebCommands() {
        let app = launchPage()
        let editor = appendParagraph(app)
        editor.typeText("/")
        let first = app.buttons["slash-block-paragraph"]
        XCTAssertTrue(first.appears(within: 8), "Slash menu doesn't appear")
        for id in ["block-divider", "page-break", "subpages", "footnote", "synced-block", "columns-5", "math-block", "mermaid",
                   "drawio", "excalidraw", "status", "emoji", "date", "embed-youtube", "embed-gsheets"] {
            XCTAssertTrue(app.buttons["slash-\(id)"].exists, "Slash menu doesn't contain “\(id)”")
        }
        snapshot(app, "34-menu")
        // The list scrolls to its last entry (Google Sheets).
        let last = app.buttons["slash-embed-gsheets"]
        // Drag up inside the list along a fixed path just below where the first row started.
        let origin = app.coordinate(withNormalizedOffset: .zero)
        let start = origin.withOffset(CGVector(dx: first.frame.midX, dy: first.frame.maxY + 120))
        let end = origin.withOffset(CGVector(dx: first.frame.midX, dy: first.frame.maxY + 10))
        for _ in 0..<15 where !last.isHittable {
            start.press(forDuration: 0.05, thenDragTo: end)
        }
        XCTAssertTrue(last.isHittable, "End of the list isn't reachable")
        snapshot(app, "34-menu-end")

        editor.typeText("trenn")
        XCTAssertTrue(app.buttons["slash-block-divider"].appears(within: 5), "“/trenn” doesn't find the divider")
        XCTAssertFalse(app.buttons["slash-block-paragraph"].exists, "Filter keeps “Paragraph”")
        editor.typeText("\n")
        let next = activeEditor(app)
        Thread.sleep(forTimeInterval: 0.8)
        next.typeText("NachTrenn\(stamp)")
        snapshot(app, "34-divider")
        finishEditing(app)
    }

    /// Inline entries mid-text: date, time, status (sheet), inline math (sheet), emoji (emoji keyboard) and footnote;
    /// then edit the footnote text via its number and the status color by tapping the status.
    func test35_InlineCommands() {
        let app = launchPage()
        var editor = appendParagraph(app)
        editor.typeText("Inline\(stamp) ")
        slash(app, "datum", pick: "date")
        activeEditor(app).typeText(" ")
        slash(app, "uhrzeit", pick: "time")
        activeEditor(app).typeText(" ")

        slash(app, "status", pick: "status")
        let statusText = app.textFields["status-text"]
        XCTAssertTrue(statusText.appears(within: 5), "Status sheet doesn't open")
        statusText.typeText("Offen\(stamp)")
        app.buttons["status-color-green"].tap()
        snapshot(app, "35-status-sheet")
        app.buttons["status-apply"].tap()
        editor = editorAfterSheet(app, closing: statusText)
        editor.typeText(" ")

        slash(app, "mathi", pick: "math-inline")
        let latex = element(app, "math-latex")
        XCTAssertTrue(latex.appears(within: 5), "Math sheet doesn't open")
        latex.typeText("x^2")
        app.buttons["math-apply"].tap()
        editor = editorAfterSheet(app, closing: latex)
        editor.typeText(" ")

        slash(app, "emoji", pick: "emoji")
        let emojiField = app.textFields["insert-emoji-field"]
        XCTAssertTrue(emojiField.appears(within: 5), "Emoji keyboard doesn't open")
        Thread.sleep(forTimeInterval: 1.0)
        emojiField.typeText("🎉")
        editor = focusedEditor(app)
        editor.typeText("Fest\(stamp) ")

        slash(app, "fussn", pick: "footnote")
        Thread.sleep(forTimeInterval: 0.6)
        activeEditor(app).typeText(" Ende\(stamp)")
        snapshot(app, "35-inline")
        finishEditing(app)

        // Tapping the footnote number jumps to its text at the page end.
        let reference = app.links.matching(NSPredicate(format: "label CONTAINS '[1]'")).firstMatch
        XCTAssertTrue(reference.appears(within: 10), "Footnote reference missing")
        reference.tap()
        editor = activeEditor(app)
        Thread.sleep(forTimeInterval: 0.8)
        editor.typeText("Quelle\(stamp)")
        XCTAssertTrue(app.buttons["editor-delete"].exists, "Toolbar missing")
        XCTAssertFalse(app.buttons["editor-code-block"].exists, "Footnote text offers a code block")
        snapshot(app, "35-footnote")
        finishEditing(app)

        let status = app.links.matching(NSPredicate(format: "label CONTAINS %@", "Offen\(stamp)")).firstMatch
        XCTAssertTrue(scrollTo(status, in: app), "Status isn't tappable")
        status.tap()
        XCTAssertTrue(app.textFields["status-text"].appears(within: 5), "Tapping the status doesn't open a sheet")
        app.buttons["status-color-red"].tap()
        app.buttons["status-apply"].tap()
        Thread.sleep(forTimeInterval: 1.0)
    }

    /// Blocks via "/": subpages, page break, math block (sheet), Draw.io placeholder, YouTube embed (an invalid link is
    /// rejected as on the web) and Mermaid as a code block.
    func test36_BlockCommands() {
        let app = launchPage()
        _ = appendParagraph(app)
        slash(app, "unterseit", pick: "subpages")
        _ = activeEditor(app)
        Thread.sleep(forTimeInterval: 0.8)
        slash(app, "seitenum", pick: "page-break")
        _ = activeEditor(app)
        Thread.sleep(forTimeInterval: 0.8)

        slash(app, "matheb", pick: "math-block")
        let latex = element(app, "math-latex")
        XCTAssertTrue(latex.appears(within: 5), "Math sheet doesn't open")
        latex.typeText("a^2+b^2=c^2")
        app.buttons["math-apply"].tap()
        _ = editorAfterSheet(app, closing: latex)

        slash(app, "drawio", pick: "drawio")
        XCTAssertTrue(app.buttons["diagram-placeholder"].appears(within: 8), "Draw.io placeholder missing")
        _ = activeEditor(app)
        Thread.sleep(forTimeInterval: 0.8)

        slash(app, "youtube", pick: "embed-youtube")
        let link = app.textFields["embed-link"]
        XCTAssertTrue(link.appears(within: 5), "Embed link sheet doesn't open")
        link.typeText("https://example.com/video")
        app.buttons["embed-apply"].tap()
        let invalid = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'YouTube' AND (label CONTAINS 'Ungültig' OR label CONTAINS 'Invalid')")).firstMatch
        XCTAssertTrue(invalid.appears(within: 5), "Invalid YouTube link isn't rejected")
        snapshot(app, "36-embed-invalid")
        link.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 30) + "https://www.youtube.com/watch?v=dQw4w9WgXcQ")
        app.buttons["embed-apply"].tap()
        _ = editorAfterSheet(app, closing: link)

        slash(app, "mermaid", pick: "mermaid")
        Thread.sleep(forTimeInterval: 1.0)
        snapshot(app, "36-mermaid")
        app.buttons["editor-done"].tap()
        Thread.sleep(forTimeInterval: 1.0)

        let editor = appendParagraph(app)
        editor.typeText("NachBloecken\(stamp)")
        snapshot(app, "36-blocks")
        finishEditing(app)
    }

    /// "/spalten": two columns, cursor in the first; "Columns" in the keyboard bar switches to three; tap and type in the
    /// second.
    func test37_Columns() {
        let app = launchPage()
        _ = appendParagraph(app)
        slash(app, "spalten", pick: "columns-2")
        var editor = activeEditor(app)
        Thread.sleep(forTimeInterval: 0.8)
        editor.typeText("Links\(stamp)")
        tapToolbarButton(app, "editor-columns")
        snapshot(app, "37-two-columns")
        tapToolbarButton(app, "columns-count-3")
        let legend = labeled(app, ["Spalte 2 von 3", "Column 2 of 3"])
        XCTAssertTrue(legend.appears(within: 8), "Third column isn't added")
        snapshot(app, "37-three-columns")
        legend.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).withOffset(CGVector(dx: 0, dy: 24)).tap()
        editor = activeEditor(app)
        Thread.sleep(forTimeInterval: 0.8)
        editor.typeText("Mitte\(stamp)")
        snapshot(app, "37-second-column")
        finishEditing(app)
    }

    /// Synced block: create and fill it, copy it, embed it in another paragraph via "Paste" and via "/"; also turn a
    /// paragraph into a synced block via "Text ▾".
    func test38_SyncedBlocks() {
        let app = launchPage()
        _ = appendParagraph(app)
        slash(app, "synchron", pick: "synced-block")
        var editor = activeEditor(app)
        Thread.sleep(forTimeInterval: 0.8)
        editor.typeText("Sync\(stamp)")
        finishEditing(app)
        Thread.sleep(forTimeInterval: 1.0)

        let menu = app.buttons["synced-block-menu"].firstMatch
        XCTAssertTrue(scrollTo(menu, in: app), "Synced block menu missing")
        menu.tap()
        let copy = labeled(app, ["Copy Synced Block", "Synchronisierten Block kopieren"])
        XCTAssertTrue(copy.appears(within: 5), "“Copy” missing from the menu")
        copy.tap()
        Thread.sleep(forTimeInterval: 1.0)

        editor = appendParagraph(app)
        // Tapping the cursor shows the edit menu; otherwise ⌘V (both trigger the same paste).
        editor.tap()
        let paste = labeled(app, ["Paste", "Einsetzen"])
        if paste.appears(within: 3) {
            paste.tap()
        } else {
            editor.typeKey("v", modifierFlags: .command)
        }
        let reference = app.buttons["synced-reference-menu"].firstMatch
        XCTAssertTrue(reference.appears(within: 10), "Pasted synced block doesn't appear")
        snapshot(app, "38-pasted")
        Thread.sleep(forTimeInterval: 0.8)
        if app.textViews["active-editor"].exists { finishEditing(app) }

        _ = appendParagraph(app)
        slash(app, "einsetz", pick: "paste-synced-block")
        let references = app.buttons.matching(identifier: "synced-reference-menu")
        let two = expectation(for: NSPredicate(format: "count >= 2"), evaluatedWith: references)
        wait(for: [two], timeout: 10)
        if app.textViews["active-editor"].exists { finishEditing(app) }

        // Unsynced, the embed is the page's own copy: an edit of it stays there, and the original keeps its text. The copy
        // used to keep the original's block ids, and the edit landed in the original.
        let second = references.element(boundBy: references.count - 1)
        XCTAssertTrue(scrollTo(second, in: app), "The second embed's menu is missing")
        let unsync = button(app, labels: ["Unsync", "Synchronisierung aufheben"])
        // The server knows a new source only once it has stored the page, about 10 s after the last change: it refuses
        // until then ("Sync block not found").
        for _ in 0..<12 where references.count > 1 {
            second.tap()
            XCTAssertTrue(unsync.appears(within: 5), "“Unsync” missing from the embed's menu")
            unsync.tap()
            let one = XCTNSPredicateExpectation(predicate: NSPredicate(format: "count == 1"), object: references)
            _ = XCTWaiter.wait(for: [one], timeout: 4)
        }
        XCTAssertEqual(references.count, 1, "“Unsync” leaves the embed")
        // The copy is the last text with the original's words: the original and the first embed come before it.
        let copies = app.staticTexts.matching(NSPredicate(format: "label == %@", "Sync\(stamp)"))
        let unsynced = copies.element(boundBy: copies.count - 1)
        let end = CGVector(dx: 1, dy: 0.85)
        XCTAssertTrue(scrollTo(unsynced, in: app, anchor: end), "The unsynced copy doesn't show")
        unsynced.coordinate(withNormalizedOffset: end).withOffset(CGVector(dx: -2, dy: 0)).tap()
        editor = activeEditor(app, "The unsynced copy doesn't open in the editor")
        Thread.sleep(forTimeInterval: 0.6)
        editor.typeText(" Kopie")
        snapshot(app, "38-unsynced-copy")
        finishEditing(app)

        editor = appendParagraph(app)
        editor.typeText("Wrap\(stamp)")
        app.buttons["editor-block-type"].tap()
        let wrap = app.buttons["type-synced-block"]
        XCTAssertTrue(wrap.appears(within: 5), "“Synced block” missing under “Text”")
        wrap.tap()
        editor = activeEditor(app)
        Thread.sleep(forTimeInterval: 0.6)
        editor.typeText(" weiter")
        snapshot(app, "38-wrapped")
        finishEditing(app)
    }

    /// "+" in the keyboard toolbar opens the insert menu below the block (heading after it); the floating "+" groups
    /// all entries (date under "In the Text", database).
    func test39_PlusMenusAndDatabase() {
        let app = launchPage()
        var editor = appendParagraph(app)
        editor.typeText("Plus\(stamp)")
        app.buttons["editor-insert"].tap()
        let heading = app.buttons["slash-block-heading2"]
        XCTAssertTrue(heading.appears(within: 5), "“+” doesn't show the insert list")
        snapshot(app, "39-plus-list")
        heading.tap()
        editor = activeEditor(app)
        Thread.sleep(forTimeInterval: 0.8)
        editor.typeText("PlusH2\(stamp)")
        finishEditing(app)

        // Floating "+" → In the Text → Date: a new paragraph with the date at the page end.
        app.buttons["page-add-block"].tap()
        let inText = labeled(app, ["In the Text", "Im Text"])
        XCTAssertTrue(inText.appears(within: 5), "Group “In the Text” missing")
        inText.tap()
        let date = labeled(app, ["Date", "Datum"])
        XCTAssertTrue(date.appears(within: 5), "“Date” missing")
        date.tap()
        editor = activeEditor(app)
        Thread.sleep(forTimeInterval: 0.8)
        editor.typeText(" FabDatum\(stamp)")
        finishEditing(app)

        app.buttons["page-add-block"].tap()
        let more = labeled(app, ["More Blocks", "Weitere Blöcke"])
        XCTAssertTrue(more.appears(within: 5), "Group “More Blocks” missing")
        more.tap()
        let database = labeled(app, ["Database (inline)", "Datenbank (inline)"])
        XCTAssertTrue(database.appears(within: 5), "“Database (inline)” missing")
        database.tap()
        let card = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'base-embed-' AND identifier != 'base-embed-'")).firstMatch
        XCTAssertTrue(card.appears(within: 20), "Embedded database doesn't appear")
        snapshot(app, "39-database")
        if app.textViews["active-editor"].exists { finishEditing(app) }
    }

    /// "/code", pick "swift" in the keyboard bar's "Language", type: the script checks that committing the text keeps the
    /// language.
    func test40_CodeBlockLanguage() {
        let app = launchPage()
        _ = appendParagraph(app)
        slash(app, "code", pick: "block-codeBlock")
        tapToolbarButton(app, "editor-language")
        snapshot(app, "40-languages")
        tapToolbarButton(app, "language-swift")
        let language = app.buttons["editor-language"]
        wait(for: [expectation(for: NSPredicate(format: "value == 'swift'"), evaluatedWith: language)], timeout: 8)
        app.typeText("Sprache\(stamp)")
        Thread.sleep(forTimeInterval: 1.2)
        snapshot(app, "40-code-language")
        finishEditing(app)
    }

    /// Dates: "/datum" inserts today as a date the server keeps as a node, shown in the reader's language; a tap opens
    /// the date's sheet, and "Remove Date" takes the second of two away. The server check expects one date, today's, in
    /// the paragraph "Termin<stamp>".
    func test109_Dates() throws {
        try requireDocmost098()
        let app = launchPage()
        _ = appendParagraph(app)
        activeEditor(app).typeText("Termin\(stamp) ")
        slash(app, "datum", pick: "date")
        activeEditor(app).typeText(" bis ")
        slash(app, "datum", pick: "date")
        Thread.sleep(forTimeInterval: 0.8)
        finishEditing(app)

        // The app's language may not be the test runner's: the chip is a link with the year in it. test35 and test39
        // put dates on the page too, so the second date is the rightmost one on this paragraph's line.
        let year = String(Calendar.current.component(.year, from: .now))
        let paragraph = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Termin\(stamp)")).firstMatch
        XCTAssertTrue(scrollTo(paragraph, in: app), "The paragraph with the dates is missing")
        let dates = app.links.matching(NSPredicate(format: "label CONTAINS %@", year)).allElementsBoundByIndex
            .filter { $0.frame.midY >= paragraph.frame.minY && $0.frame.midY <= paragraph.frame.maxY }
        XCTAssertEqual(dates.count, 2, "The paragraph doesn't show two date chips with \(year)")
        let second = try XCTUnwrap(dates.max { $0.frame.minX < $1.frame.minX }, "No date to tap")
        second.tap()
        XCTAssertTrue(element(app, "date-picker").appears(within: 5), "Tapping the date doesn't open its sheet")
        snapshot(app, "109-date-sheet")
        button(app, labels: ["Remove Date", "Datum entfernen"]).tap()
        XCTAssertTrue(element(app, "date-picker").goes(within: 5), "The sheet stays open")
        Thread.sleep(forTimeInterval: 1.0)
    }

    /// A pasted link of an installed integration (Tools/run-uitests.sh installs a stand-in GitHub integration on the 0.97
    /// dev instance): "Paste As" offers card, mention and link; the card offers to connect one's GitHub account in the
    /// web's settings; a mention shows as a link after a tap. The server check expects the card and the link, both
    /// with provider "github".
    func test72_PasteIntegrationLink() throws {
        try requireDocmost097()
        try XCTSkipUnless((environment["DOCMOST_INTEGRATIONS"] ?? "").split(separator: ",").contains("github"),
                          "No GitHub integration installed on the dev server")
        let link = "https://github.com/docmost/docmost/pull/\(stamp)"
        UIPasteboard.general.string = link
        let app = launchPage()
        paste(into: appendParagraph(app), in: app)
        let card = button(app, labels: ["Card", "Karte"])
        XCTAssertTrue(card.appears(within: 8), "Pasting a GitHub link doesn't ask how to show it")
        XCTAssertTrue(button(app, labels: ["Mention", "Erwähnung"]).exists, "“Mention” is missing from “Paste As”")
        XCTAssertTrue(button(app, labels: ["URL"]).exists, "“URL” is missing from “Paste As”")
        snapshot(app, "72-paste-as")
        card.tap()
        let connect = app.buttons["integration-connect"]
        XCTAssertTrue(connect.appears(within: 15), "The card doesn't offer to connect a GitHub account")
        if app.textViews["active-editor"].exists { finishEditing(app) }
        XCTAssertTrue(scrollTo(connect, in: app), "The card's “Connect” is out of reach")
        snapshot(app, "72-card")
        connect.tap()
        let done = app.buttons["integration-connect-done"]
        XCTAssertTrue(done.appears(within: 10), "“Connect” doesn't open the web's settings")
        // The web's dialog "Connect GitHub to Docmost" (its language may differ) hides the page behind it from VoiceOver.
        let settings = app.webViews.staticTexts.matching(NSPredicate(format: "label CONTAINS 'GitHub' AND label CONTAINS 'Docmost'")).firstMatch
        XCTAssertTrue(settings.appears(within: 20), "The web's connection settings don't load")
        snapshot(app, "72-connect")
        done.tap()
        XCTAssertTrue(done.goes(within: 5), "The settings don't close")

        paste(into: appendParagraph(app), in: app)
        let mention = button(app, labels: ["Mention", "Erwähnung"])
        XCTAssertTrue(mention.appears(within: 8), "The second paste doesn't ask how to show the link")
        mention.tap()
        Thread.sleep(forTimeInterval: 1.0)
        let afterMention = activeEditor(app)
        afterMention.typeText(" danach")
        XCTAssertTrue(waitForText(afterMention, contains: "danach"), "Text typed after the mention is lost: “\(afterMention.value ?? "")”")
        finishEditing(app)
        let shown = app.links.matching(NSPredicate(format: "label CONTAINS %@", "docmost/docmost#\(stamp)")).firstMatch
        XCTAssertTrue(scrollTo(shown, in: app), "The mention doesn't show")
        shown.tap()
        let asLink = button(app, labels: ["Show as URL", "Als URL anzeigen"])
        XCTAssertTrue(asLink.appears(within: 5), "Tapping the mention doesn't offer “Show as URL”")
        asLink.tap()
        let plain = app.links.matching(NSPredicate(format: "label == %@", link)).firstMatch
        XCTAssertTrue(plain.appears(within: 8), "The mention doesn't turn into the link")
        snapshot(app, "72-link")
    }
}
