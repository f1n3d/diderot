import XCTest

/// Blocks and their menus: moved, turned into others, duplicated and deleted.
@MainActor final class BlockMenuUITests: EditorTestCase {
    /// Long-press a block and drag it onto the heading: "Letzter Absatz" lands before "Überschrift".
    func test7_DragBlock() {
        let app = launchPage()
        let source = app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@", "Letzter Absatz")).firstMatch
        let heading = app.staticTexts["Überschrift"].firstMatch
        XCTAssertTrue(source.appears(within: 10) && heading.exists, "Blocks not found")
        source.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 1.2, thenDragTo: heading.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)))
        snapshot(app, "7-dragged")
        let moved = expectation(for: NSPredicate { _, _ in
            let s = app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@", "Letzter Absatz")).firstMatch
            let h = app.staticTexts["Überschrift"].firstMatch
            return s.exists && h.exists && s.frame.minY < h.frame.minY
        }, evaluatedWith: nil)
        wait(for: [moved], timeout: 10)
    }

    /// Deletes the list, quote or toggle (`kind`) around the cursor through its row of the keyboard bar.
    private func deleteThroughBar(_ app: XCUIApplication, _ kind: String) {
        tapToolbarButton(app, "editor-\(kind)")
        tapToolbarButton(app, "\(kind)-delete")
        confirmDelete(app)
    }

    /// A callout grows with its text while editing. The block's hidden copy of the text hyphenated long German words
    /// and broke lines earlier than the editor, so the typed text hung out of the box.
    func test68_CalloutGrowsWithItsText() {
        let app = launchPage()
        _ = appendParagraph(app)
        slash(app, "hinweis", pick: "block-callout")
        let editor = activeEditor(app)
        Thread.sleep(forTimeInterval: 0.8)
        editor.typeText("Hinweis\(stamp): Donaudampfschifffahrtsgesellschaftskapitän und Rechtsschutzversicherungsgesellschaften "
            + "sind lange Wörter, die anders umbrechen als kurze. Noch ein Satz, damit die Box mehrere Zeilen hoch wird.")
        Thread.sleep(forTimeInterval: 1.0)
        // The page's last callout, this test's: an earlier test's can still be on the screen in a short run.
        let boxes = app.otherElements.matching(NSPredicate(format: "label ENDSWITH[c] 'callout' OR label ENDSWITH 'Hinweis'"))
        XCTAssertTrue(boxes.firstMatch.appears(within: 5), "Callout missing")
        let box = boxes.element(boundBy: boxes.count - 1)
        snapshot(app, "68-callout-long-text")
        XCTAssertLessThanOrEqual(editor.frame.maxY, box.frame.maxY + 1, "Text hangs out of the callout: editor \(editor.frame), box \(box.frame)")
        finishEditing(app)
    }

    /// From text into a code block and back: the page's one editor edits both, and the keyboard stays up.
    func test63_SwitchBetweenTextAndCode() {
        let app = launchPage()
        var editor = edit(app, blockContaining: "Letzter Absatz")
        Thread.sleep(forTimeInterval: 1.0)
        let hides = keyboardHides(app)
        let code = app.staticTexts["let x = 1"].firstMatch
        XCTAssertTrue(scrollTo(code, in: app), "Code block not found")
        code.tap()
        Thread.sleep(forTimeInterval: 1.0)
        editor = activeEditor(app, "No editor in the code block")
        XCTAssertEqual(editor.value as? String, "let x = 1")
        let paragraph = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Letzter Absatz")).firstMatch
        XCTAssertTrue(scrollTo(paragraph, in: app), "Paragraph not found")
        paragraph.tap()
        Thread.sleep(forTimeInterval: 1.0)
        editor = activeEditor(app, "No editor back in the paragraph")
        XCTAssertTrue((editor.value as? String)?.contains("Letzter Absatz") == true, "The editor doesn't show the paragraph")
        XCTAssertEqual(keyboardHides(app), hides, "The keyboard hid between text and code")
        finishEditing(app)
    }

    /// Toggle via "/toggle": type a title, tap into the content below it and keep typing past the sync. The editor
    /// stays open; the script checks that the text is in the toggle's content, not in its title.
    func test41_ToggleContent() {
        let app = launchPage()
        _ = appendParagraph(app)
        slash(app, "toggle", pick: "block-toggle")
        var editor = activeEditor(app)
        Thread.sleep(forTimeInterval: 0.8)
        editor.typeText("Klapp\(stamp)")
        finishEditing(app)
        let title = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Klapp\(stamp)")).firstMatch
        XCTAssertTrue(scrollTo(title, in: app), "Toggle title missing")
        // The empty content paragraph sits right below the title.
        title.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).withOffset(CGVector(dx: 0, dy: 30)).tap()
        editor = activeEditor(app)
        Thread.sleep(forTimeInterval: 0.6)
        editor.typeText("Inhalt\(stamp)")
        // Past the commit (400 ms) and the engine's document update.
        Thread.sleep(forTimeInterval: 2)
        XCTAssertTrue(editor.exists, "Editor closes after the sync")
        editor.typeText(" weiter")
        snapshot(app, "41-toggle-content")
        finishEditing(app)
    }

    /// The toggle title's toolbar offers no block type or Duplicate (both would split the toggle). Return after the
    /// title moves to the content, keeping the keyboard; the script expects one toggle with "Zeile<stamp>" as content.
    func test43_ReturnInToggleTitle() {
        let app = launchPage()
        _ = appendParagraph(app)
        slash(app, "toggle", pick: "block-toggle")
        var editor = activeEditor(app)
        Thread.sleep(forTimeInterval: 0.8)
        editor.typeText("Titel\(stamp)")
        XCTAssertTrue(app.buttons["editor-delete"].exists, "Toolbar missing")
        XCTAssertFalse(app.buttons["editor-block-type"].exists, "Toggle title offers block types")
        XCTAssertFalse(app.buttons["editor-duplicate"].exists, "Toggle title offers Duplicate")
        let hides = keyboardHides(app)
        editor.typeText("\n")
        Thread.sleep(forTimeInterval: 1.2)
        editor = activeEditor(app, "No editor after Return in the toggle title")
        editor.typeText("Zeile\(stamp)")
        snapshot(app, "43-toggle-return")
        XCTAssertEqual(keyboardHides(app), hides, "Keyboard hid after Return in the toggle title")
        finishEditing(app)
    }

    /// A checklist and a code block go as a whole through the keyboard bar: the list through its own row ("List"), the
    /// code block through the main row's trash, which deletes the block with the cursor. The script checks that neither
    /// is on the page.
    func test89_KeyboardBarDeletesListAndCode() {
        let app = launchPage()
        _ = appendParagraph(app)
        slash(app, "todo", pick: "block-taskList")
        var editor = activeEditor(app)
        Thread.sleep(forTimeInterval: 0.8)
        editor.typeText("Ganz\(stamp)\n")
        Thread.sleep(forTimeInterval: 1.2)
        editor = activeEditor(app, "No editor in the second item")
        editor.typeText("Auch\(stamp)")
        finishEditing(app)
        XCTAssertTrue(waitForCount(app, of: "Ganz\(stamp)", equals: 1), "The checklist doesn't show")
        Thread.sleep(forTimeInterval: 1.0)
        snapshot(app, "89-checklist")
        _ = edit(app, blockContaining: "Auch\(stamp)")
        deleteThroughBar(app, "list")
        XCTAssertTrue(waitForCount(app, of: "Ganz\(stamp)", equals: 0), "“List” → Delete leaves the checklist")
        XCTAssertTrue(waitForCount(app, of: "Auch\(stamp)", equals: 0), "“List” → Delete leaves the checklist's second item")

        _ = appendParagraph(app)
        slash(app, "code", pick: "block-codeBlock")
        XCTAssertTrue(app.buttons["editor-language"].appears(within: 8), "No code block")
        Thread.sleep(forTimeInterval: 0.6)
        app.typeText("Code\(stamp)")
        finishEditing(app)
        XCTAssertTrue(waitForCount(app, of: "Code\(stamp)", equals: 1), "The code block doesn't show")
        Thread.sleep(forTimeInterval: 1.0)
        snapshot(app, "89-code")
        let code = app.staticTexts["Code\(stamp)"].firstMatch
        XCTAssertTrue(scrollTo(code, in: app), "Code block not found")
        code.tap()
        _ = activeEditor(app, "No editor in the code block")
        tapToolbarButton(app, "editor-delete")
        confirmDelete(app)
        XCTAssertTrue(waitForCount(app, of: "Code\(stamp)", equals: 0), "The bar's Delete leaves the code block")
        snapshot(app, "89-deleted")
        // A line typed after the deletions: on the server it shows that the page still sent its changes then, the
        // deletions before it among them. That the three texts are missing there was also true when none of this
        // arrived (V55). Synced before the test ends: the app's next launch wouldn't wait for it.
        _ = appendParagraph(app)
        activeEditor(app).typeText("Nach89\(stamp)")
        finishEditing(app)
        waitForSync(app)
    }

    /// A Draw.io block and a divider put into a callout with "/" go on their own, each from its menu, which a tap shows,
    /// as on the web (test119, test121). A PDF inserted into a callout could once only go with the callout. The script
    /// checks that the callout with "Kasten<stamp>" is on the page, without the diagram and the divider.
    func test116_BlocksInACalloutDeleteOnTheirOwn() {
        let app = launchPage()
        _ = appendParagraph(app)
        slash(app, "callout", pick: "block-callout")
        let editor = activeEditor(app, "Callout doesn't become editable")
        Thread.sleep(forTimeInterval: 0.8)
        editor.typeText("Kasten\(stamp)\n")
        Thread.sleep(forTimeInterval: 1.2)
        slash(app, "drawio", pick: "drawio")
        let placeholders = app.buttons.matching(identifier: "diagram-placeholder")
        XCTAssertTrue(placeholders.firstMatch.appears(within: 8), "Draw.io placeholder missing")
        _ = activeEditor(app)
        Thread.sleep(forTimeInterval: 0.8)
        slash(app, "trenn", pick: "block-divider")
        _ = activeEditor(app)
        finishEditing(app)
        Thread.sleep(forTimeInterval: 1.0)
        // The page's last diagram, this test's: test36's can be on the page too. The divider is below it.
        guard let diagram = placeholders.allElementsBoundByIndex.max(by: { $0.frame.minY < $1.frame.minY }) else { return XCTFail("No diagram") }
        // Looked up when needed: the page moves when its end gets shorter.
        func belowDiagram(_ query: XCUIElementQuery) -> [XCUIElement] {
            query.allElementsBoundByIndex.filter { $0.frame.midY > diagram.frame.maxY }
        }
        let rules = app.descendants(matching: .any).matching(identifier: "divider")
        guard let rule = belowDiagram(rules).min(by: { $0.frame.midY < $1.frame.midY }) else { return XCTFail("No divider below the diagram in the callout") }
        snapshot(app, "116-blocks-in-callout")
        rule.tap()
        let removeRule = app.buttons["divider-delete"]
        XCTAssertTrue(removeRule.appears(within: 5), "A tap on the divider shows no menu with Delete")
        XCTAssertFalse(app.buttons["divider-callout"].exists, "The divider's menu has the callout's actions, which the keyboard bar has")
        removeRule.tap()
        let gone = expectation(for: NSPredicate { _, _ in belowDiagram(rules).isEmpty }, evaluatedWith: nil)
        wait(for: [gone], timeout: 5)
        Thread.sleep(forTimeInterval: 1.0)
        diagram.tap()
        let remove = app.buttons["diagram-delete"]
        XCTAssertTrue(remove.appears(within: 5), "A tap on the diagram shows no menu with Delete")
        remove.tap()
        XCTAssertTrue(diagram.goes(within: 5), "“Delete” in its menu leaves the diagram")
        XCTAssertTrue(waitForCount(app, of: "Kasten\(stamp)", equals: 1), "The callout went with the diagram")
        snapshot(app, "116-deleted")
        waitForSync(app)
    }

    /// An image has the web's menu: a tap selects it and ends editing, so the keyboard goes, and the menu
    /// shows over it. It aligns the image, saves alt text as the web cleans it, duplicates the image, shows it full
    /// screen, as a double tap does, and deletes it ("Fixture: Bildmenü", made anew each run by Tools/run-uitests.sh).
    /// The script checks that the page holds the image and its copy, aligned left with the alt text "Erstes<stamp> mit
    /// Licht", and "Unter den Bildern" right after "Mitte".
    func test118_ImageMenu() throws {
        let page = environment["DOCMOST_UITEST_IMAGE_PAGE"] ?? ""
        try XCTSkipIf(page.isEmpty, "No page for the image menu (Tools/run-uitests.sh)")
        let app = launchScriptPage(page)
        let first = app.buttons["Erstes\(stamp)"]
        XCTAssertTrue(first.appears(within: 20), "The first image doesn't load")
        _ = edit(app, blockContaining: "Über den Bildern")
        first.tap()
        let menu = element(app, "image-menu")
        XCTAssertTrue(menu.appears(within: 5), "A tap on the image shows no menu")
        XCTAssertTrue(app.textViews["active-editor"].goes(within: 5), "Editing goes on with the image selected")
        // Above the image, over the line before it: the image's frame as VoiceOver reads it takes in the menu. Once the page
        // stops moving with the keyboard going: each frame is read at its own moment.
        let line = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Über den Bildern")).firstMatch
        let above = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in menu.frame.minY < line.frame.maxY }, object: nil)
        XCTAssertEqual(XCTWaiter().wait(for: [above], timeout: 5), .completed, "The menu isn't above the image: \(menu.frame), \(line.frame)")
        snapshot(app, "118-image-menu")

        let left = app.buttons["image-align-left"]
        left.tap()
        let aligned = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isSelected == true"), object: left)
        XCTAssertEqual(XCTWaiter().wait(for: [aligned], timeout: 10), .completed, "“Align Left” doesn't align the image")
        app.buttons["image-alt"].tap()
        let field = app.alerts.textFields.firstMatch
        XCTAssertTrue(field.appears(within: 5), "“Alt Text” asks for no text")
        if (field.value(forKey: "hasKeyboardFocus") as? Bool) != true { field.tap() }
        // After the alt text it has: brackets and the exclamation mark go, as on the web.
        field.typeText(" mit [Licht]!")
        let save = app.alerts.buttons.matching(NSPredicate(format: "label IN %@", ["Save", "Speichern"])).firstMatch
        save.tap()
        // After the typed keys iOS brings the on-screen keyboard back and the alert moves up with it (test69); a tap
        // during that move misses "Save".
        if !app.alerts.firstMatch.goes(within: 3) { save.tap() }
        let described = app.buttons["Erstes\(stamp) mit Licht"].firstMatch
        XCTAssertTrue(described.appears(within: 10), "The alt text isn't saved as the web saves it")
        XCTAssertTrue(menu.exists, "The menu went when the alt text changed")
        app.buttons["image-duplicate"].tap()
        let copies = app.buttons.matching(NSPredicate(format: "label == %@", "Erstes\(stamp) mit Licht"))
        let copied = XCTNSPredicateExpectation(predicate: NSPredicate(format: "count == 2"), object: copies)
        XCTAssertEqual(XCTWaiter().wait(for: [copied], timeout: 10), .completed, "“Duplicate” doesn't copy the image")

        let close = app.buttons["media-viewer-close"]
        app.buttons["image-enlarge"].tap()
        XCTAssertTrue(close.appears(within: 5), "“Enlarge” doesn't show the image full screen")
        close.tap()
        XCTAssertTrue(close.goes(within: 5), "The full-screen view doesn't close")
        described.doubleTap()
        XCTAssertTrue(close.appears(within: 5), "A double tap doesn't show the image full screen")
        close.tap()
        XCTAssertTrue(close.goes(within: 5), "The full-screen view doesn't close")

        let second = app.buttons["Zweites\(stamp)"]
        XCTAssertTrue(scrollTo(second, in: app), "The second image isn't on the page")
        second.tap()
        let delete = app.buttons["image-delete"]
        XCTAssertTrue(delete.appears(within: 5), "The second image shows no menu")
        delete.tap()
        XCTAssertTrue(second.goes(within: 10), "“Delete” leaves the image")
        XCTAssertFalse(menu.exists, "A menu stays without its image")
        snapshot(app, "118-deleted")
        waitForSync(app)
    }

    /// A video and a diagram have the web's menus, as the image (test118): a tap selects them and ends
    /// editing, and the menu shows over them. The video's aligns it and saves alt text; the diagram's aligns it,
    /// duplicates it, shows it full screen, as a double tap does, and deletes the copy ("Fixture: Medienmenü", made anew
    /// each run by Tools/run-uitests.sh). The script checks that the page holds the video, aligned left with the alt text
    /// "Film<stamp> eins", and one diagram "Diagramm<stamp>", aligned right, in the order seeded.
    func test119_VideoAndDiagramMenus() throws {
        let page = environment["DOCMOST_UITEST_MEDIA_PAGE"] ?? ""
        try XCTSkipIf(page.isEmpty, "No page for the video and diagram menus (Tools/run-uitests.sh)")
        let app = launchScriptPage(page)
        func line(_ text: String) -> XCUIElement { app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch }
        let top = line("Über den Medien"), middle = line("Mitte"), bottom = line("Unter den Medien")
        let diagrams = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Diagramm\(stamp)"))
        XCTAssertTrue(diagrams.firstMatch.appears(within: 20), "The diagram doesn't load")
        // Between the lines around it: the video is no element of its own for the test, a player is in it.
        func tap(between upper: XCUIElement, and lower: XCUIElement) {
            let y = (upper.frame.maxY + lower.frame.minY) / 2
            app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: app.frame.midX, dy: y)).tap()
        }
        let editor = edit(app, blockContaining: "Über den Medien")
        tap(between: editor, and: middle)
        let videoMenu = element(app, "video-menu")
        XCTAssertTrue(videoMenu.appears(within: 5), "A tap on the video shows no menu")
        XCTAssertTrue(app.textViews["active-editor"].goes(within: 5), "Editing goes on with the video selected")
        snapshot(app, "119-video-menu")
        let left = app.buttons["video-align-left"]
        left.tap()
        let aligned = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isSelected == true"), object: left)
        XCTAssertEqual(XCTWaiter().wait(for: [aligned], timeout: 10), .completed, "“Align Left” doesn't align the video")
        let alt = app.buttons["video-alt"]
        alt.tap()
        let field = app.alerts.textFields.firstMatch
        XCTAssertTrue(field.appears(within: 5), "“Alt Text” asks for no text")
        if (field.value(forKey: "hasKeyboardFocus") as? Bool) != true { field.tap() }
        field.typeText("Film\(stamp) [eins]!")
        let save = app.alerts.buttons.matching(NSPredicate(format: "label IN %@", ["Save", "Speichern"])).firstMatch
        save.tap()
        // As in test118: the alert moves up with the keyboard coming back, and a tap during that move misses.
        if !app.alerts.firstMatch.goes(within: 3) { save.tap() }
        let described = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "Film\(stamp) eins"), object: alt)
        XCTAssertEqual(XCTWaiter().wait(for: [described], timeout: 10), .completed, "The alt text isn't saved as the web saves it")
        XCTAssertTrue(videoMenu.exists, "The menu went when the alt text changed")

        tap(between: middle, and: bottom)
        let diagramMenu = element(app, "diagram-menu")
        XCTAssertTrue(diagramMenu.appears(within: 5), "A tap on the diagram shows no menu")
        XCTAssertTrue(videoMenu.goes(within: 5), "The video's menu stays with the diagram selected")
        snapshot(app, "119-diagram-menu")
        let right = app.buttons["diagram-align-right"]
        right.tap()
        let moved = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isSelected == true"), object: right)
        XCTAssertEqual(XCTWaiter().wait(for: [moved], timeout: 10), .completed, "“Align Right” doesn't align the diagram")
        snapshot(app, "119-diagram-right")
        app.buttons["diagram-duplicate"].tap()
        let copied = XCTNSPredicateExpectation(predicate: NSPredicate(format: "count == 2"), object: diagrams)
        XCTAssertEqual(XCTWaiter().wait(for: [copied], timeout: 10), .completed, "“Duplicate” doesn't copy the diagram")

        let close = app.buttons["media-viewer-close"]
        app.buttons["diagram-enlarge"].tap()
        XCTAssertTrue(close.appears(within: 5), "“Enlarge” doesn't show the diagram full screen")
        close.tap()
        XCTAssertTrue(close.goes(within: 5), "The full-screen view doesn't close")
        diagrams.firstMatch.doubleTap()
        XCTAssertTrue(close.appears(within: 5), "A double tap doesn't show the diagram full screen")
        close.tap()
        XCTAssertTrue(close.goes(within: 5), "The full-screen view doesn't close")

        let copy = diagrams.element(boundBy: 1)
        XCTAssertTrue(scrollTo(copy, in: app), "The copy isn't on the page")
        copy.tap()
        let delete = app.buttons["diagram-delete"]
        XCTAssertTrue(delete.appears(within: 5), "The copy shows no menu")
        delete.tap()
        let one = XCTNSPredicateExpectation(predicate: NSPredicate(format: "count == 1"), object: diagrams)
        XCTAssertEqual(XCTWaiter().wait(for: [one], timeout: 10), .completed, "“Delete” leaves the copy")
        XCTAssertFalse(diagramMenu.exists, "A menu stays without its diagram")
        snapshot(app, "119-deleted")
        waitForSync(app)
    }

    /// A PDF, an attachment, an audio and an embed have the web's menus, as images (test118), videos and diagrams
    /// (test119): a tap selects them and ends editing, and the menu shows over them. The PDF's converts it
    /// to an attachment; the attachment's, a PDF file, embeds it as a PDF, whose "Open" shows it full screen; the audio's
    /// duplicates it, and the copy's deletes the copy; the embed's offers its page and copies and changes its link; one
    /// without a link has "Add Link" and goes by "Delete", as a PDF whose upload stalled does ("Fixture: Dateimenü", made
    /// anew each run by Tools/run-uitests.sh). The script checks the blocks' types, files and order.
    func test120_FileAndEmbedMenus() throws {
        let page = environment["DOCMOST_UITEST_FILE_PAGE"] ?? ""
        try XCTSkipIf(page.isEmpty, "No page for the file and embed menus (Tools/run-uitests.sh)")
        let app = launchScriptPage(page)
        let middle = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Mitte'")).firstMatch
        XCTAssertTrue(middle.appears(within: 20), "The page doesn't load")
        let opens = app.buttons.matching(identifier: "pdf-open")
        let cards = app.descendants(matching: .any).matching(identifier: "attachment-card")
        XCTAssertTrue(opens.firstMatch.appears(within: 20), "The PDF doesn't load")
        let editor = edit(app, blockContaining: "Über den Dateien")
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: app.frame.midX, dy: editor.frame.maxY + 80)).tap()
        let pdfMenu = element(app, "pdf-menu")
        XCTAssertTrue(pdfMenu.appears(within: 5), "A tap on the PDF shows no menu")
        XCTAssertTrue(app.textViews["active-editor"].goes(within: 5), "Editing goes on with the PDF selected")
        snapshot(app, "120-pdf-menu")
        app.buttons["pdf-convert"].tap()
        let converted = XCTNSPredicateExpectation(predicate: NSPredicate(format: "count == 2"), object: cards)
        XCTAssertEqual(XCTWaiter().wait(for: [converted], timeout: 10), .completed, "“Convert to Attachment” leaves the PDF")
        XCTAssertEqual(opens.count, 0, "The PDF stays beside its attachment")
        XCTAssertFalse(pdfMenu.exists, "The PDF's menu stays with the attachment")

        let attachment = cards.matching(NSPredicate(format: "label CONTAINS %@", "Anhang\(stamp)")).firstMatch
        XCTAssertTrue(scrollTo(attachment, in: app), "The attachment isn't on the page")
        attachment.tap()
        let attachmentMenu = element(app, "attachment-menu")
        XCTAssertTrue(attachmentMenu.appears(within: 5), "A tap on the attachment shows no menu")
        XCTAssertTrue(app.buttons["attachment-download"].exists, "The attachment's menu has no “Download”")
        XCTAssertFalse(app.buttons["attachment-embed-audio"].exists, "A PDF file is offered as audio")
        snapshot(app, "120-attachment-menu")
        app.buttons["attachment-embed-pdf"].tap()
        XCTAssertTrue(opens.firstMatch.appears(within: 20), "“Embed as PDF” shows no PDF")
        XCTAssertEqual(cards.count, 1, "The attachment stays beside its PDF")
        XCTAssertTrue(scrollTo(opens.firstMatch, in: app), "The PDF isn't on the page")
        let fullScreen = app.navigationBars["Anhang\(stamp).pdf"]
        opens.firstMatch.tap()
        XCTAssertTrue(fullScreen.appears(within: 10), "“Open” doesn't show the PDF full screen")
        fullScreen.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95)), withVelocity: .fast,
                   thenHoldForDuration: 0)
        XCTAssertTrue(fullScreen.goes(within: 5), "The PDF full screen doesn't close")

        // A selected audio's player takes the taps: only an audio not selected is a button of its own.
        let sounds = app.buttons.matching(NSPredicate(format: "label == %@", "Ton\(stamp)"))
        XCTAssertTrue(scrollTo(sounds.firstMatch, in: app), "The audio isn't on the page")
        sounds.firstMatch.tap()
        let audioMenu = element(app, "audio-menu")
        XCTAssertTrue(audioMenu.appears(within: 5), "A tap on the audio shows no menu")
        XCTAssertTrue(app.buttons["audio-download"].exists, "The audio's menu has no “Download”")
        XCTAssertTrue(sounds.firstMatch.goes(within: 5), "The selected audio's player doesn't take the taps")
        app.buttons["audio-duplicate"].tap()
        XCTAssertTrue(sounds.firstMatch.appears(within: 10), "“Duplicate” doesn't copy the audio")
        sounds.firstMatch.tap()
        let deleteSound = app.buttons["audio-delete"]
        XCTAssertTrue(deleteSound.appears(within: 5), "The copy shows no menu")
        deleteSound.tap()
        XCTAssertTrue(audioMenu.goes(within: 5), "“Delete” leaves the copy")

        let embed = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'example.com'")).firstMatch
        XCTAssertTrue(scrollTo(embed, in: app), "The embed isn't on the page")
        embed.tap()
        let embedMenu = element(app, "embed-menu")
        XCTAssertTrue(embedMenu.appears(within: 5), "A tap on the embed shows no menu")
        XCTAssertTrue(app.buttons["embed-open"].exists, "The embed's menu has no “Open”")
        snapshot(app, "120-embed-menu")
        app.buttons["embed-copy"].tap()
        // The toast is a button: with VoiceOver it stays until a double-tap dismisses it.
        let copied = app.buttons.matching(NSPredicate(format: "label IN %@", ["Link copied", "Link kopiert"])).firstMatch
        XCTAssertTrue(copied.appears(within: 5), "“Copy Link” says nothing")
        app.buttons["embed-edit"].tap()
        let link = app.textFields["embed-link"]
        XCTAssertTrue(link.appears(within: 5), "“Change Link” opens no sheet")
        XCTAssertEqual(link.value as? String, "https://example.com/karte\(stamp)", "The sheet doesn't show the embed's link")
        button(app, labels: ["Cancel", "Abbrechen"]).tap()
        XCTAssertTrue(link.goes(within: 5), "The link sheet doesn't close")

        let empty = element(app, "embed-placeholder")
        XCTAssertTrue(scrollTo(empty, in: app), "The embed without a link isn't on the page")
        empty.tap()
        // The other embed's menu goes first.
        XCTAssertTrue(app.buttons["embed-open"].goes(within: 5), "The embed without a link offers to open it")
        XCTAssertTrue(app.buttons["embed-edit"].exists, "The embed without a link has no “Add Link”")
        app.buttons["embed-delete"].tap()
        XCTAssertTrue(empty.goes(within: 5), "“Delete” leaves the embed without a link")

        // A PDF whose upload stalled (its uploader's tab closed) shows uploading for good: its menu deletes it.
        let stalled = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "Haengt\(stamp)")).firstMatch
        XCTAssertTrue(scrollTo(stalled, in: app), "The stalled upload isn't on the page")
        stalled.tap()
        let removeStalled = app.buttons["pdf-delete"]
        XCTAssertTrue(removeStalled.appears(within: 5), "A tap on the stalled upload shows no menu with “Delete”")
        XCTAssertFalse(app.buttons["pdf-convert"].exists, "The stalled upload offers to convert a file it doesn't have")
        removeStalled.tap()
        XCTAssertTrue(stalled.goes(within: 5), "“Delete” leaves the stalled upload")
        XCTAssertTrue(scrollTo(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Unter den Dateien'")).firstMatch, in: app),
                      "The page's last line isn't there")
        snapshot(app, "120-done")
        waitForSync(app)
    }

    /// Lists, quotes, toggles and tables have their actions in the keyboard bar while the cursor is in them: a button for
    /// each around the cursor, the nearest first (a nested list counts as its list), opens a row with Duplicate
    /// and Delete for the whole block, as "Table" has the table's; a bullet list's copy joins it. Back in a line after the
    /// keyboard went, the bar starts with its main row ("Fixture: Blockleiste", made anew each run by Tools/run-uitests.sh).
    /// The script checks the blocks left.
    func test122_ContainerActionsInTheKeyboardBar() throws {
        let page = environment["DOCMOST_UITEST_BAR_PAGE"] ?? ""
        try XCTSkipIf(page.isEmpty, "No page for the keyboard bar's block actions (Tools/run-uitests.sh)")
        let app = launchScriptPage(page)
        let quote = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Zitat\(stamp)")).firstMatch
        XCTAssertTrue(quote.appears(within: 20), "The page doesn't load")

        // In the toggle's list: the list's button, then the toggle's.
        _ = edit(app, blockContaining: "Innen\(stamp)")
        let list = app.buttons["editor-list"], toggle = app.buttons["editor-toggle"]
        XCTAssertTrue(toggle.appears(within: 5), "No “Toggle” in the bar in the toggle's list")
        XCTAssertTrue(list.exists && list.frame.minX < toggle.frame.minX, "“List” doesn't come before “Toggle”")
        snapshot(app, "122-bar")
        tapToolbarButton(app, "editor-toggle")
        tapToolbarButton(app, "toggle-duplicate")
        XCTAssertTrue(waitForCount(app, of: "Aufklappen\(stamp)", equals: 2), "“Duplicate toggle” doesn't copy the toggle")
        XCTAssertTrue(waitForCount(app, of: "Innen\(stamp)", equals: 2), "The toggle's copy lacks its list")
        _ = edit(app, blockContaining: "Innen\(stamp)")
        deleteThroughBar(app, "list")
        XCTAssertTrue(waitForCount(app, of: "Innen\(stamp)", equals: 1), "“Delete list” leaves the list in the toggle")
        XCTAssertTrue(waitForCount(app, of: "Aufklappen\(stamp)", equals: 2), "“Delete list” takes the toggle along")

        // In the nested list: one button for the list and the list it's in.
        _ = edit(app, blockContaining: "Verschachtelt\(stamp)")
        XCTAssertTrue(list.appears(within: 5), "No “List” in the bar in the nested list")
        XCTAssertEqual(app.buttons.matching(identifier: "editor-list").count, 1, "A nested list has a button of its own")
        tapToolbarButton(app, "editor-list")
        snapshot(app, "122-list-row")
        tapToolbarButton(app, "list-duplicate")
        XCTAssertTrue(waitForCount(app, of: "Listenpunkt\(stamp)", equals: 2), "“Duplicate list” doesn't copy the list")
        XCTAssertTrue(waitForCount(app, of: "Verschachtelt\(stamp)", equals: 2), "The list's copy lacks its nested list")

        _ = edit(app, blockContaining: "Zitat\(stamp)")
        deleteThroughBar(app, "quote")
        XCTAssertTrue(waitForCount(app, of: "Zitat\(stamp)", equals: 0), "“Delete quote” leaves the quote")

        _ = edit(app, blockContaining: "Zelle\(stamp)")
        tapToolbarButton(app, "editor-table")
        tapToolbarButton(app, "table-duplicate")
        XCTAssertTrue(waitForCount(app, of: "Zelle\(stamp)", equals: 2), "“Duplicate table” doesn't copy the table")
        snapshot(app, "122-done")
        waitForSync(app)
    }

    /// Callouts, columns and tabs have their actions in the keyboard bar while the cursor is in them, as lists and quotes
    /// (test122): the callout's row sets its type, and each row duplicates
    /// and deletes the whole block. A table in a tab has its button before the tabs'. A tap on a Mermaid diagram opens its
    /// code, whose trash deletes it. Columns without a line for the cursor have their actions in the menu of a block in
    /// them ("Fixture: Kastenleiste", made anew each run by Tools/run-uitests.sh). The script checks the blocks left.
    func test123_BoxActionsInTheKeyboardBar() throws {
        let page = environment["DOCMOST_UITEST_BOX_PAGE"] ?? ""
        try XCTSkipIf(page.isEmpty, "No page for the keyboard bar's box actions (Tools/run-uitests.sh)")
        let app = launchScriptPage(page)
        let callout = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Hinweis\(stamp)")).firstMatch
        XCTAssertTrue(callout.appears(within: 20), "The page doesn't load")

        _ = edit(app, blockContaining: "Hinweis\(stamp)")
        tapToolbarButton(app, "editor-callout")
        let info = app.buttons["callout-info"], warning = app.buttons["callout-warning"]
        XCTAssertTrue(info.appears(within: 5) && info.isSelected, "The callout's row doesn't mark its type")
        tapToolbarButton(app, "callout-warning")
        wait(for: [expectation(for: NSPredicate(format: "isSelected == true"), evaluatedWith: warning)], timeout: 8)
        snapshot(app, "123-callout-row")
        tapToolbarButton(app, "callout-duplicate")
        XCTAssertTrue(waitForCount(app, of: "Hinweis\(stamp)", equals: 2), "“Duplicate callout” doesn't copy the callout")

        _ = edit(app, blockContaining: "Links\(stamp)")
        tapToolbarButton(app, "editor-columns")
        snapshot(app, "123-columns-row")
        tapToolbarButton(app, "columns-duplicate")
        XCTAssertTrue(waitForCount(app, of: "Rechts\(stamp)", equals: 2), "“Duplicate columns” doesn't copy the columns")
        _ = edit(app, blockContaining: "Links\(stamp)")
        deleteThroughBar(app, "columns")
        XCTAssertTrue(waitForCount(app, of: "Rechts\(stamp)", equals: 1), "“Delete columns” doesn't delete the columns")

        _ = edit(app, blockContaining: "Zelle\(stamp)")
        let table = app.buttons["editor-table"], tabs = app.buttons["editor-tabs"]
        XCTAssertTrue(tabs.appears(within: 5), "No “Tabs” in the bar in a tab's table")
        XCTAssertTrue(table.exists && table.frame.minX < tabs.frame.minX, "“Table” doesn't come before “Tabs”")
        snapshot(app, "123-table-in-tabs")
        tapToolbarButton(app, "editor-tabs")
        tapToolbarButton(app, "tabs-duplicate")
        XCTAssertTrue(waitForCount(app, of: "Zelle\(stamp)", equals: 2), "“Duplicate tabs” doesn't copy the tabs")
        _ = edit(app, blockContaining: "Zelle\(stamp)")
        deleteThroughBar(app, "tabs")
        XCTAssertTrue(waitForCount(app, of: "Zelle\(stamp)", equals: 1), "“Delete tabs” doesn't delete the tabs")

        // The code opens by a tap on its shown source, and on the diagram, whose web view kept the tap.
        let shows = button(app, labels: ["Show source", "Quelltext anzeigen"])
        XCTAssertTrue(scrollTo(shows, in: app), "The Mermaid diagram has no “Show source”")
        shows.tap()
        let source = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "A\(stamp) --> B")).firstMatch
        XCTAssertTrue(source.appears(within: 5) && scrollTo(source, in: app), "“Show source” doesn't show the diagram's code")
        source.tap()
        _ = activeEditor(app, "A tap on the Mermaid diagram's source doesn't open its code")
        finishEditing(app)
        let diagram = app.descendants(matching: .any).matching(NSPredicate(format: "label IN %@", ["Mermaid diagram", "Mermaid-Diagramm"])).firstMatch
        XCTAssertTrue(diagram.appears(within: 10) && scrollTo(diagram, in: app), "The Mermaid diagram isn't on the page")
        diagram.tap()
        let code = activeEditor(app, "A tap on the Mermaid diagram doesn't open its code")
        XCTAssertTrue((code.value as? String)?.contains("A\(stamp) --> B") == true, "The editor doesn't show the diagram's code")
        snapshot(app, "123-mermaid")
        tapToolbarButton(app, "editor-delete")
        confirmDelete(app)
        XCTAssertTrue(diagram.goes(within: 8), "The bar's Delete leaves the Mermaid diagram")

        let dividers = app.descendants(matching: .any).matching(identifier: "divider")
        func expect(_ count: Int, _ message: String) {
            let counted = XCTNSPredicateExpectation(predicate: NSPredicate(format: "count == %d", count), object: dividers)
            XCTAssertEqual(XCTWaiter().wait(for: [counted], timeout: 10), .completed, message)
        }
        for (labels, left, message) in [(["Duplicate columns", "Spalten duplizieren"], 4, "“Duplicate columns” doesn't copy the columns with dividers"),
                                        (["Delete columns", "Spalten löschen"], 2, "“Delete columns” leaves the columns with dividers")] {
            if !app.buttons["divider-columns"].exists {
                XCTAssertTrue(scrollTo(dividers.firstMatch, in: app), "The columns with dividers aren't on the page")
                dividers.firstMatch.tap()
            }
            let around = app.buttons["divider-columns"]
            XCTAssertTrue(around.appears(within: 5), "The menu of a divider in columns without text has no “Columns”")
            around.tap()
            let action = button(app, labels: labels)
            XCTAssertTrue(action.appears(within: 5), "“Columns” in the divider's menu lacks \(labels[0])")
            snapshot(app, "123-columns-\(left)")
            action.tap()
            expect(left, message)
        }
        waitForSync(app)
    }

    /// A tap on a formula opens its editor, which also duplicates it, as the page has it (not with something typed first),
    /// and deletes it. A block of the type `youtube`, which the web made before its embeds, has an embed's menu, but for
    /// changing its link. A callout with only a formula and columns with only synced blocks, which have no line for the
    /// cursor, have their actions in the formula's editor and in the synced block's menu ("Fixture: Formelmenü", made anew
    /// each run by Tools/run-uitests.sh). The script checks the blocks left.
    func test124_FormulaEditorAndYouTubeMenu() throws {
        let page = environment["DOCMOST_UITEST_MATH_PAGE"] ?? ""
        try XCTSkipIf(page.isEmpty, "No page for the formula's editor (Tools/run-uitests.sh)")
        let app = launchScriptPage(page)
        let formulas = app.descendants(matching: .any).matching(identifier: "math-block")
        XCTAssertTrue(formulas.firstMatch.appears(within: 20), "The page doesn't load")
        func expect(_ count: Int, _ message: String) {
            let counted = XCTNSPredicateExpectation(predicate: NSPredicate(format: "count == %d", count), object: formulas)
            XCTAssertEqual(XCTWaiter().wait(for: [counted], timeout: 10), .completed, message)
        }
        let latex = element(app, "math-latex"), duplicate = app.buttons["math-duplicate"]
        // The callout's formula is the last one.
        formulas.firstMatch.tap()
        XCTAssertTrue(duplicate.appears(within: 8), "The formula's editor has no “Duplicate Equation”")
        snapshot(app, "124-editor")
        duplicate.tap()
        XCTAssertTrue(latex.goes(within: 5), "“Duplicate Equation” leaves the editor open")
        expect(3, "“Duplicate Equation” doesn't copy the formula")

        formulas.element(boundBy: 1).tap()
        XCTAssertTrue(latex.appears(within: 8), "A tap on the copy doesn't open its editor")
        latex.typeText("+1")
        XCTAssertFalse(duplicate.isEnabled, "“Duplicate Equation” would drop what was typed")
        app.buttons["math-apply"].tap()
        XCTAssertTrue(latex.goes(within: 5), "“Done” leaves the editor open")
        formulas.firstMatch.tap()
        let delete = app.buttons["math-delete"]
        XCTAssertTrue(delete.appears(within: 8), "The formula's editor has no “Delete Equation”")
        delete.tap()
        expect(2, "“Delete Equation” leaves the formula")

        let video = app.buttons.matching(NSPredicate(format: "label == 'YouTube'"))
        XCTAssertTrue(scrollTo(video.firstMatch, in: app), "The YouTube block isn't on the page")
        video.firstMatch.tap()
        XCTAssertTrue(element(app, "embed-menu").appears(within: 5), "A tap on the YouTube block shows no menu")
        XCTAssertTrue(app.buttons["embed-open"].exists && app.buttons["embed-copy"].exists, "The YouTube block's menu lacks its link")
        XCTAssertFalse(app.buttons["embed-edit"].exists, "The YouTube block offers to change its link, which the engine refuses")
        snapshot(app, "124-youtube-menu")
        app.buttons["embed-duplicate"].tap()
        let copied = XCTNSPredicateExpectation(predicate: NSPredicate(format: "count == 2"), object: video)
        XCTAssertEqual(XCTWaiter().wait(for: [copied], timeout: 10), .completed, "“Duplicate” doesn't copy the YouTube block")

        let boxed = formulas.element(boundBy: 1)
        XCTAssertTrue(scrollTo(boxed, in: app), "The formula in the callout isn't on the page")
        boxed.tap()
        let box = button(app, labels: ["Callout", "Hinweis"])
        XCTAssertTrue(box.appears(within: 8), "The formula's editor lacks the callout around it")
        latex.typeText("+1")
        XCTAssertFalse(box.isEnabled, "The callout's actions would drop what was typed")
        // Opened anew: after typed keys the keyboard folds away and comes back, under a tap that is on its way.
        button(app, labels: ["Cancel", "Abbrechen"]).tap()
        XCTAssertTrue(latex.goes(within: 5), "“Cancel” leaves the editor open")
        boxed.tap()
        XCTAssertTrue(box.appears(within: 8), "The formula's editor lacks the callout around it")
        waitForKeyboard(app)
        XCTAssertTrue(box.isEnabled, "The callout's actions are off with the formula as it is")
        box.tap()
        let deleteBox = button(app, labels: ["Delete callout", "Hinweis löschen"])
        XCTAssertTrue(deleteBox.appears(within: 5), "“Callout” in the formula's editor lacks Delete")
        snapshot(app, "124-callout")
        deleteBox.tap()
        XCTAssertTrue(latex.goes(within: 5), "“Delete callout” leaves the editor open")
        expect(1, "“Delete callout” in the formula's editor leaves the callout")
        let menus = app.buttons.matching(identifier: "synced-reference-menu")
        XCTAssertTrue(scrollTo(menus.firstMatch, in: app), "The synced blocks aren't on the page")
        XCTAssertEqual(menus.count, 2)
        menus.firstMatch.tap()
        let columns = button(app, labels: ["Columns", "Spalten"])
        XCTAssertTrue(columns.appears(within: 5), "The synced block's menu lacks the columns around it")
        columns.tap()
        let copyBox = button(app, labels: ["Duplicate columns", "Spalten duplizieren"])
        XCTAssertTrue(copyBox.appears(within: 5), "“Columns” in the synced block's menu lacks Duplicate")
        snapshot(app, "124-synced-menu")
        copyBox.tap()
        let doubled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "count == 4"), object: menus)
        XCTAssertEqual(XCTWaiter().wait(for: [doubled], timeout: 10), .completed, "“Duplicate columns” in the synced block's menu doesn't copy the columns")
        waitForSync(app)
    }

    /// A divider, a page break, page lists, link and integration cards, SharePoint blocks and an embedded database have
    /// the web's menus, as files and embeds (test120): a tap selects one (a page list by a tap beside its
    /// pages, a divider by one in the space above its line too) and ends editing, and the menu shows over it. The
    /// divider's duplicates it and deletes it; the page break's, the link card's (which opens its page), the subpages',
    /// the pages by label's and the SharePoint file's delete them; the integration card's shows it as its link; the
    /// SharePoint folder's opens and duplicates it; the database's opens it and copies its link ("Fixture: Blockmenü",
    /// made anew each run by Tools/run-uitests.sh). The script checks the blocks left and their order.
    func test121_LineListAndCardMenus() throws {
        let page = environment["DOCMOST_UITEST_BLOCK_PAGE"] ?? ""
        try XCTSkipIf(page.isEmpty, "No page for the block menus (Tools/run-uitests.sh)")
        let app = launchScriptPage(page)
        let middle = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Mitte'")).firstMatch
        XCTAssertTrue(middle.appears(within: 20), "The page doesn't load")
        _ = edit(app, blockContaining: "Über den Blöcken")

        let dividers = app.descendants(matching: .any).matching(identifier: "divider")
        XCTAssertEqual(dividers.count, 1, "The divider isn't on the page")
        dividers.firstMatch.tap()
        let dividerMenu = element(app, "divider-menu")
        XCTAssertTrue(dividerMenu.appears(within: 5), "A tap on the divider shows no menu")
        XCTAssertTrue(app.textViews["active-editor"].goes(within: 5), "Editing goes on with the divider selected")
        snapshot(app, "121-divider-menu")
        app.buttons["divider-duplicate"].tap()
        let copied = XCTNSPredicateExpectation(predicate: NSPredicate(format: "count == 2"), object: dividers)
        XCTAssertEqual(XCTWaiter().wait(for: [copied], timeout: 10), .completed, "“Duplicate” doesn't copy the divider")
        // A tap in the space above the line selects the divider too, here 2 points below “Über den Blöcken” and 10
        // above the line: the line alone is hard to hit.
        _ = edit(app, blockContaining: "Mitte")
        XCTAssertTrue(dividerMenu.goes(within: 5), "Editing “Mitte” leaves the divider selected")
        let above = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Über den Blöcken'")).firstMatch
        let gap = CGVector(dx: above.frame.midX, dy: above.frame.maxY + 2)
        app.coordinate(withNormalizedOffset: .zero).withOffset(gap).tap()
        XCTAssertTrue(dividerMenu.appears(within: 5), "A tap just above the divider's line shows no menu")
        app.buttons["divider-delete"].tap()
        let deleted = XCTNSPredicateExpectation(predicate: NSPredicate(format: "count == 1"), object: dividers)
        XCTAssertEqual(XCTWaiter().wait(for: [deleted], timeout: 10), .completed, "“Delete” leaves the divider")

        let pageBreak = element(app, "page-break-line")
        XCTAssertTrue(pageBreak.exists, "The page break isn't on the page")
        pageBreak.tap()
        let removeBreak = app.buttons["page-break-delete"]
        XCTAssertTrue(removeBreak.appears(within: 5), "A tap on the page break shows no menu with “Delete”")
        removeBreak.tap()
        XCTAssertTrue(pageBreak.goes(within: 5), "“Delete” leaves the page break")

        let linkCard = element(app, "link-card")
        XCTAssertTrue(scrollTo(linkCard, in: app), "The link card isn't on the page")
        linkCard.tap()
        XCTAssertTrue(element(app, "link-card-menu").appears(within: 5), "A tap on the link card shows no menu")
        XCTAssertTrue(app.buttons["link-card-open"].exists, "The link card's menu has no “Open Link”")
        snapshot(app, "121-link-card-menu")
        app.buttons["link-card-delete"].tap()
        XCTAssertTrue(linkCard.goes(within: 5), "“Delete” leaves the link card")

        let integration = element(app, "integration-card")
        XCTAssertTrue(scrollTo(integration, in: app), "The integration card isn't on the page")
        integration.tap()
        XCTAssertTrue(element(app, "integration-card-menu").appears(within: 5), "A tap on the integration card shows no menu")
        XCTAssertTrue(app.buttons["integration-card-open"].exists && app.buttons["integration-card-mention"].exists,
                      "The integration card's menu has no “Open Link” or “Show as Mention”")
        app.buttons["integration-card-url"].tap()
        XCTAssertTrue(integration.goes(within: 8), "“Show as URL” leaves the card")
        let url = app.links.matching(NSPredicate(format: "label CONTAINS %@", "issues/\(stamp)")).firstMatch
        XCTAssertTrue(url.appears(within: 8), "The card doesn't turn into its link")

        // A tap beside the pages of a page list, on its heading.
        for (heading, kind) in [("Kinder\(stamp)", "subpages"), ("Etiketten\(stamp)", "pages-by-label")] {
            let list = app.staticTexts[heading]
            XCTAssertTrue(scrollTo(list, in: app), "The page list “\(heading)” isn't on the page")
            list.tap()
            let remove = app.buttons["\(kind)-delete"]
            XCTAssertTrue(remove.appears(within: 5), "A tap on the heading of “\(heading)” shows no menu with “Delete”")
            snapshot(app, "121-\(kind)-menu")
            remove.tap()
            XCTAssertTrue(list.goes(within: 5), "“Delete” leaves the page list “\(heading)”")
        }

        let folders = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Ordner\(stamp)"))
        XCTAssertTrue(scrollTo(folders.firstMatch, in: app), "The SharePoint folder isn't on the page")
        folders.firstMatch.tap()
        XCTAssertTrue(element(app, "microsoft-folder-menu").appears(within: 5), "A tap on the SharePoint folder shows no menu")
        XCTAssertTrue(app.buttons["microsoft-folder-open"].exists, "The SharePoint folder's menu has no “Open”")
        app.buttons["microsoft-folder-duplicate"].tap()
        let twoFolders = XCTNSPredicateExpectation(predicate: NSPredicate(format: "count == 2"), object: folders)
        XCTAssertEqual(XCTWaiter().wait(for: [twoFolders], timeout: 10), .completed, "“Duplicate” doesn't copy the SharePoint folder")
        let file = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Datei\(stamp)")).firstMatch
        XCTAssertTrue(scrollTo(file, in: app), "The SharePoint file isn't on the page")
        file.tap()
        let removeFile = app.buttons["microsoft-file-delete"]
        XCTAssertTrue(removeFile.appears(within: 5), "A tap on the SharePoint file shows no menu with “Delete”")
        removeFile.tap()
        XCTAssertTrue(file.goes(within: 5), "“Delete” leaves the SharePoint file")

        let database = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'base-embed-' AND identifier != 'base-embed-'")).firstMatch
        XCTAssertTrue(scrollTo(database, in: app), "The database isn't on the page")
        database.tap()
        XCTAssertTrue(element(app, "database-menu").appears(within: 5), "A tap on the database shows no menu")
        XCTAssertTrue(app.buttons["database-open"].exists, "The database's menu has no “Open”")
        snapshot(app, "121-database-menu")
        app.buttons["database-copy"].tap()
        // The toast is a button: with VoiceOver it stays until a double-tap dismisses it.
        let toast = app.buttons.matching(NSPredicate(format: "label IN %@", ["Link copied", "Link kopiert"])).firstMatch
        XCTAssertTrue(toast.appears(within: 5), "“Copy Link” says nothing")
        XCTAssertTrue(scrollTo(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Unter den Blöcken'")).firstMatch, in: app),
                      "The page's last line isn't there")
        snapshot(app, "121-done")
        waitForSync(app)
    }

    /// Docmost 0.99's blocks on a page of a 0.99 server, which the app edits: HTML shows as a card whose menu opens the
    /// web editor and has no "Duplicate"; a file from Box and a folder in Dropbox show as links with the menu of the
    /// SharePoint ones. The file is deleted, the folder duplicated, and text typed above. The script checks that every
    /// block left keeps its attributes, those the app doesn't show too.
    func test143_BlocksOfDocmost099() throws {
        let page = environment["DOCMOST_UITEST_DOCMOST099_PAGE"] ?? ""
        try XCTSkipIf(page.isEmpty, "Needs a server with Docmost 0.99 (PORT=3005 Tools/run-uitests.sh)")
        let app = launchScriptPage(page)
        let html = element(app, "html-block")
        XCTAssertTrue(html.appears(within: 20), "The HTML block shows no card")
        snapshot(app, "143-blocks")
        let editor = edit(app, blockContaining: "Über den Blöcken")
        editor.typeText(stamp)

        html.tap()
        XCTAssertTrue(element(app, "html-block-menu").appears(within: 5), "A tap on the HTML block shows no menu")
        XCTAssertTrue(app.buttons["html-block-edit"].exists, "The HTML block's menu has no “Edit in Web Editor”")
        XCTAssertFalse(app.buttons["html-block-duplicate"].exists, "The HTML block's menu has “Duplicate”")
        snapshot(app, "143-html-menu")

        // Before the folder: a block's menu lies over the block above it.
        let file = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Datei\(stamp)")).firstMatch
        XCTAssertTrue(scrollTo(file, in: app), "The Box file isn't on the page")
        file.tap()
        let removeFile = app.buttons["cloud-file-delete"]
        XCTAssertTrue(removeFile.appears(within: 5), "A tap on the Box file shows no menu with “Delete”")
        removeFile.tap()
        XCTAssertTrue(file.goes(within: 5), "“Delete” leaves the Box file")

        let folders = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Ordner\(stamp)"))
        XCTAssertTrue(scrollTo(folders.firstMatch, in: app), "The Dropbox folder isn't on the page")
        folders.firstMatch.tap()
        XCTAssertTrue(element(app, "cloud-folder-menu").appears(within: 5), "A tap on the Dropbox folder shows no menu")
        XCTAssertTrue(app.buttons["cloud-folder-open"].exists, "The Dropbox folder's menu has no “Open”")
        app.buttons["cloud-folder-duplicate"].tap()
        let twoFolders = XCTNSPredicateExpectation(predicate: NSPredicate(format: "count == 2"), object: folders)
        XCTAssertEqual(XCTWaiter().wait(for: [twoFolders], timeout: 10), .completed, "“Duplicate” doesn't copy the Dropbox folder")
        waitForSync(app)
    }

    /// A list's items are elements of their own, as on the web: holding and dragging moves one item, not the list, and
    /// "Duplicate" in an item copies the item (it used to add a second line to it). The script checks that the checklist
    /// holds "Zweiter<stamp>", "Erster<stamp>" and its copy, in that order, and the numbered list "Zwei<stamp>" before
    /// "Eins<stamp>".
    func test91_ListItemsMoveAndDuplicateAlone() {
        let app = launchPage()
        _ = appendParagraph(app)
        slash(app, "todo", pick: "block-taskList")
        var editor = activeEditor(app)
        Thread.sleep(forTimeInterval: 0.8)
        editor.typeText("Erster\(stamp)\n")
        Thread.sleep(forTimeInterval: 1.2)
        editor = activeEditor(app, "No editor in the second item")
        editor.typeText("Zweiter\(stamp)")
        finishEditing(app)
        let first = app.staticTexts["Erster\(stamp)"].firstMatch, second = app.staticTexts["Zweiter\(stamp)"].firstMatch
        XCTAssertTrue(scrollTo(first, in: app) && second.exists, "The checklist doesn't show")
        Thread.sleep(forTimeInterval: 1.0)
        snapshot(app, "91-checklist")
        // Slowly and held a moment: the rows are a line apart, and a quick drag that short is dropped where it began.
        second.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 1.2, thenDragTo: first.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)), withVelocity: .slow, thenHoldForDuration: 1.0)
        let moved = expectation(for: NSPredicate { _, _ in
            first.exists && second.exists && second.frame.minY < first.frame.minY
        }, evaluatedWith: nil)
        wait(for: [moved], timeout: 10)
        snapshot(app, "91-item-dragged")

        _ = edit(app, blockContaining: "Erster\(stamp)")
        tapToolbarButton(app, "editor-duplicate")
        XCTAssertTrue(waitForCount(app, of: "Erster\(stamp)", equals: 2), "Duplicate doesn't copy the item")
        if app.textViews["active-editor"].exists { finishEditing(app) }
        // Each copy has a checkbox of its own: three below the dragged item's top, where the list is the page's last block.
        let boxes = app.buttons.matching(NSPredicate(format: "label IN %@", ["Not completed", "Offen", "Completed", "Erledigt"]))
        XCTAssertEqual(boxes.allElementsBoundByIndex.filter { $0.frame.midY > second.frame.minY }.count, 3, "The copy isn't an item of its own")
        snapshot(app, "91-item-duplicated")

        // A numbered list's items move the same way.
        _ = appendParagraph(app)
        slash(app, "numbered", pick: "block-orderedList")
        editor = activeEditor(app)
        Thread.sleep(forTimeInterval: 0.8)
        editor.typeText("Eins\(stamp)\n")
        Thread.sleep(forTimeInterval: 1.2)
        editor = activeEditor(app, "No editor in the second numbered item")
        editor.typeText("Zwei\(stamp)")
        finishEditing(app)
        let one = app.staticTexts["Eins\(stamp)"].firstMatch, two = app.staticTexts["Zwei\(stamp)"].firstMatch
        XCTAssertTrue(scrollTo(one, in: app) && two.exists, "The numbered list doesn't show")
        Thread.sleep(forTimeInterval: 1.0)
        two.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 1.2, thenDragTo: one.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)), withVelocity: .slow, thenHoldForDuration: 1.0)
        let renumbered = expectation(for: NSPredicate { _, _ in
            one.exists && two.exists && two.frame.minY < one.frame.minY
        }, evaluatedWith: nil)
        wait(for: [renumbered], timeout: 10)
        snapshot(app, "91-numbered-dragged")
    }

    /// A block that holds nothing goes by the bar's trash, which names it, and by Backspace, which leaves an empty line in its
    /// place: a toggle, also from its content, which sends the cursor to its title, and columns, from the line below, which
    /// sends it into the last one. The trash deleted the line with the cursor, which came back at once, and Backspace did
    /// nothing. The script checks that only the lines typed before and after them are on the page.
    func test126_EmptyToggleAndColumnsGo() {
        emptyBlocksGo([
            ("toggle", "block-toggle", ["Delete this toggle?", "Diesen aufklappbaren Block löschen?"]),
            ("columns", "columns-2", ["Delete these columns and their content?", "Diese Spalten samt Inhalt löschen?"]),
        ])
    }

    /// As test126: tabs and a table, which also goes by its own row. Two tests, as one took nearly the 5 minutes a test has.
    func test128_EmptyTabsAndTableGo() throws {
        try requireDocmost097()
        emptyBlocksGo([
            ("tabs", "tabs", ["Delete these tabs and their content?", "Diese Registerkarten samt Inhalt löschen?"]),
            ("table", "block-table", ["Delete this table?", "Diese Tabelle löschen?"]),
        ])
    }

    /// Puts each block on the page twice: the bar's trash takes the first, after `question`, and Backspace the second.
    private func emptyBlocksGo(_ blocks: [(kind: String, id: String, question: [String])]) {
        let app = launchPage()
        var editor = appendParagraph(app)
        for (kind, id, question) in blocks {
            let button = app.buttons["editor-\(kind)"]
            func insert() {
                editor.typeText("\n")
                Thread.sleep(forTimeInterval: 1.2)
                slash(app, kind, pick: id)
                XCTAssertTrue(button.appears(within: 8), "The cursor isn't in the new \(kind)")
                Thread.sleep(forTimeInterval: 0.8)
            }
            func backspace() {
                activeEditor(app).typeText(XCUIKeyboardKey.delete.rawValue)
                Thread.sleep(forTimeInterval: 1.2)
            }
            editor.typeText("Vor\(kind)\(stamp)")
            if kind == "table" {
                // Also by its own row, as the other blocks with text in them (test122, test123).
                insert()
                deleteThroughBar(app, kind)
                XCTAssertTrue(button.goes(within: 8), "“Delete table” leaves the table")
                editor = edit(app, blockContaining: "Vor\(kind)\(stamp)")
            }
            insert()
            tapToolbarButton(app, "editor-delete")
            XCTAssertTrue(labeled(app, question).appears(within: 5), "The trash doesn't say that it deletes the \(kind)")
            snapshot(app, "126-\(kind)-question")
            confirmDelete(app)
            XCTAssertTrue(app.textViews["active-editor"].goes(within: 8), "Editing goes on after the \(kind) is deleted")

            editor = edit(app, blockContaining: "Vor\(kind)\(stamp)")
            insert()
            switch kind {
            case "toggle":
                activeEditor(app).typeText("\n")
                Thread.sleep(forTimeInterval: 1.2)
                backspace()
                XCTAssertFalse(app.buttons["editor-block-type"].exists, "Backspace in the toggle's empty content doesn't go to its title")
            case "columns":
                finishEditing(app)
                _ = appendParagraph(app)
                XCTAssertFalse(button.exists, "The new line isn't below the columns")
                // Another empty line may stand in between: the page ends with one.
                for _ in 0..<2 where !button.exists { backspace() }
                XCTAssertTrue(button.exists, "Backspace below the columns doesn't go into them")
            default: break
            }
            backspace()
            XCTAssertTrue(button.goes(within: 5), "Backspace leaves the empty \(kind)")
            editor = activeEditor(app, "No editor where the \(kind) stood")
            editor.typeText("Statt\(kind)\(stamp)\n")
            Thread.sleep(forTimeInterval: 1.2)
            editor = activeEditor(app, "No editor after Return")
            snapshot(app, "126-\(kind)-gone")
        }
        finishEditing(app)
        waitForSync(app)
    }

    /// The question of the bar's trash shows at the bar each time editing starts. From the third time on it came up at the
    /// top of the screen. Changes nothing on the page.
    func test127_TheBarAsksWhereItIsEachTime() {
        let app = launchPage()
        for _ in 1...4 {
            _ = edit(app, blockContaining: "Erster Absatz")
            let done = app.buttons["editor-done"].frame
            tapToolbarButton(app, "editor-delete")
            assertPopover(app, at: CGRect(x: 0, y: done.minY, width: app.windows.firstMatch.frame.width, height: done.height))
            dismissPopover(app)
            finishEditing(app)
        }
    }

    /// A callout's emoji, as the web's callout menu sets it: the emoji button in the keyboard bar's "Callout" opens the
    /// emoji keyboard, the emoji typed becomes the callout's icon, and the keyboard's delete key takes it away again. The
    /// row stays while the emoji keyboard shows. The script checks that the callout "Symbol<stamp>" keeps the icon and
    /// "OhneSymbol<stamp>" has none.
    func test103_CalloutIcon() {
        let app = launchPage()
        for word in ["Symbol", "OhneSymbol"] {
            _ = appendParagraph(app)
            slash(app, "callout", pick: "block-callout")
            let editor = activeEditor(app, "No editor in the callout")
            Thread.sleep(forTimeInterval: 0.8)
            editor.typeText("\(word)\(stamp)")
            Thread.sleep(forTimeInterval: 0.8)
            tapToolbarButton(app, "editor-callout")
            let button = app.buttons["callout-icon"]
            XCTAssertTrue(button.appears(within: 5), "The callout's row has no emoji button")
            button.tap()
            let field = app.textFields["insert-emoji-field"]
            let focused = NSPredicate(format: "hasKeyboardFocus == true")
            wait(for: [expectation(for: focused, evaluatedWith: field)], timeout: 8)
            field.typeText("🎉")
            wait(for: [expectation(for: NSPredicate(format: "value == %@", "🎉"), evaluatedWith: button)], timeout: 8)
            if word == "OhneSymbol" {
                // Once the editor has its keyboard back (the emoji keyboard goes first).
                wait(for: [expectation(for: focused, evaluatedWith: activeEditor(app))], timeout: 8)
                button.tap()
                wait(for: [expectation(for: focused, evaluatedWith: field)], timeout: 8)
                field.typeText(XCUIKeyboardKey.delete.rawValue)
                wait(for: [expectation(for: NSPredicate(format: "NOT (value CONTAINS %@)", "🎉"), evaluatedWith: button)], timeout: 8)
            }
            snapshot(app, "103-\(word)")
            Thread.sleep(forTimeInterval: 1.0)
            finishEditing(app)
        }
        waitForSync(app)
    }

    /// Toggle via "/toggle" with a line in its content: collapsing it while that line is edited ends editing and hides
    /// the line. Find on the page then shows the hidden line while it's a match, without opening the toggle, as on the
    /// web. The script checks that the toggle is stored closed (`open: false`).
    func test45_CollapseToggle() {
        let app = launchPage()
        _ = appendParagraph(app)
        slash(app, "toggle", pick: "block-toggle")
        var editor = activeEditor(app)
        Thread.sleep(forTimeInterval: 0.8)
        editor.typeText("Zu\(stamp)\n")
        Thread.sleep(forTimeInterval: 1.2)
        editor = activeEditor(app, "No editor in the toggle's content")
        editor.typeText("Versteckt\(stamp)")
        let title = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Zu\(stamp)")).firstMatch
        XCTAssertTrue(title.appears(within: 5), "Toggle title missing")
        // The chevron in the title's row (toggles of other tests may be on the page too).
        let row = title.frame.midY
        guard let chevron = app.buttons.matching(NSPredicate(format: "label IN %@", ["Collapse", "Einklappen"])).allElementsBoundByIndex
            .min(by: { abs($0.frame.midY - row) < abs($1.frame.midY - row) })
        else { return XCTFail("Collapse button missing") }
        chevron.tap()
        XCTAssertTrue(editor.goes(within: 5), "Editor stays after collapsing")
        let line = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Versteckt\(stamp)")).firstMatch
        XCTAssertTrue(line.goes(within: 5), "Content still shown after collapsing")
        XCTAssertTrue(app.buttons["page-add-block"].appears(within: 5), "Line stays active after collapsing")
        snapshot(app, "45-toggle-collapsed")

        app.buttons["page-more"].tap()
        let findItem = button(app, labels: ["Find on Page", "Auf der Seite suchen"])
        XCTAssertTrue(findItem.appears(within: 5), "“Find on Page” missing from the menu")
        findItem.tap()
        let field = app.textFields["page-find-field"]
        XCTAssertTrue(field.appears(within: 5), "Find bar doesn't appear")
        field.typeText("Versteckt\(stamp)")
        XCTAssertTrue(waitForLabel(app.staticTexts["page-find-count"], matching: "^1 (von|of) 1$"), "No match in the collapsed toggle")
        XCTAssertTrue(line.appears(within: 5), "The match in the collapsed toggle doesn't show")
        snapshot(app, "45-found-in-collapsed")
        app.buttons["page-find-done"].tap()
        XCTAssertTrue(line.goes(within: 5), "The toggle's content still shows after the search")
    }

    /// Embed via "/iframe": "Open" in its menu, which a tap shows (test120), opens Safari; after closing Safari, the first
    /// tap on a paragraph starts editing.
    func test46_EditAfterOpeningEmbed() {
        let app = launchPage()
        _ = appendParagraph(app)
        slash(app, "iframe", pick: "embed-iframe")
        let link = app.textFields["embed-link"]
        XCTAssertTrue(link.appears(within: 5), "Embed link sheet doesn't open")
        link.typeText("https://example.com/embed")
        app.buttons["embed-apply"].tap()
        editorAfterSheet(app, closing: link).typeText("NachEinbettung\(stamp)")
        finishEditing(app)
        let card = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'example.com'")).firstMatch
        XCTAssertTrue(scrollTo(card, in: app), "Embed card missing")
        card.tap()
        let open = app.buttons["embed-open"]
        XCTAssertTrue(open.appears(within: 5), "A tap on the embed shows no menu with “Open”")
        open.tap()
        let close = browserCloseButton(app)
        let opened = close.appears(within: 10)
        snapshot(app, "46-safari")
        XCTAssertTrue(opened, "“Open” in the embed's menu doesn't open Safari")
        close.tap()
        XCTAssertTrue(close.goes(within: 5), "Safari doesn't close")
        _ = edit(app, blockContaining: "NachEinbettung\(stamp)")
        snapshot(app, "46-editing")
        finishEditing(app)
    }

    /// Two clients: the PDF read full screen stays open while a collaborator adds a block above it. The editor keys the
    /// rows of blocks without an id by their path; the new block made the PDF's row anew, and the full screen closed
    /// (review V43). The colleague is the script, which sends the change as another client (`DOCMOST_UITEST_COLLEAGUE`).
    func test84_PreviewStaysOpenWhenABlockComesInAbove() throws {
        let page = environment["DOCMOST_UITEST_TWO_CLIENTS_PAGE"] ?? "", colleague = environment["DOCMOST_UITEST_COLLEAGUE"] ?? ""
        try XCTSkipIf(page.isEmpty || colleague.isEmpty, "No page or colleague for two-client tests (Tools/run-uitests.sh)")
        let app = launchApp(extraEnvironment: ["DOCMOST_DEBUG_PAGE": page])
        waitForSync(app)
        let open = app.buttons.matching(NSPredicate(format: "label IN %@", ["Open", "Öffnen"])).firstMatch
        XCTAssertTrue(scrollTo(open, in: app), "No Open button at the PDF")
        open.tap()
        let fullScreen = app.navigationBars["Zwei-Seiten.pdf"]
        XCTAssertTrue(fullScreen.appears(within: 10), "The PDF doesn't open full screen")

        let text = "Kollegin\(stamp)", folder = URL(fileURLWithPath: colleague)
        try JSONSerialization.data(withJSONObject: ["pageId": page, "content": text, "operation": "prepend", "format": "markdown"])
            .write(to: folder.appendingPathComponent("test84.json"), options: .atomic)
        let done = folder.appendingPathComponent("test84.done").path
        let deadline = Date().addingTimeInterval(30)
        while !FileManager.default.fileExists(atPath: done), Date() < deadline { Thread.sleep(forTimeInterval: 0.2) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: done), "The colleague's block didn't go out")
        // The server's sync, then the page's copy in the app.
        Thread.sleep(forTimeInterval: 5)
        snapshot(app, "84-after-their-block")
        XCTAssertTrue(fullScreen.exists, "The PDF full screen closed when a block came in above")

        // Their block reached the page meanwhile. Pulled down from its title, the full screen closes.
        let title = fullScreen.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        title.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95)), withVelocity: .fast,
                    thenHoldForDuration: 0)
        XCTAssertTrue(fullScreen.goes(within: 5), "The PDF full screen doesn't close")
        let theirs = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
        XCTAssertTrue(theirs.appears(within: 10), "The colleague's block isn't on the page")
    }

    /// Tabs: "/reiter" inserts "Tab 1" and "Tab 2" with the cursor in the first; "+" adds a tab and asks for its name;
    /// the tab's menu moves it left; a tab added and deleted again leaves nothing behind. The server check expects the
    /// labels "Tab 1", "Dritter<stamp>", "Tab 2", the text in the first tab and an id of its own on every tab. Tab drag
    /// off (`-tabs.tabDrag NO`): otherwise iOS keeps the drag armed while the menu is open and XCUITest waits a minute
    /// per step.
    func test69_Tabs() throws {
        try requireDocmost097()
        let app = launchPage(arguments: ["-tabs.tabDrag", "NO"])
        _ = appendParagraph(app)
        slash(app, "reiter", pick: "tabs")
        Thread.sleep(forTimeInterval: 0.8)
        activeEditor(app, "No cursor in the first tab").typeText("Reiter\(stamp)")
        finishEditing(app)
        let text = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Reiter\(stamp)")).firstMatch
        XCTAssertTrue(text.appears(within: 5), "The first tab doesn't show its text")

        let add = app.buttons["tabs-add"]
        XCTAssertTrue(scrollTo(add, in: app), "The tabs' “+” is missing")
        add.tap()
        let name = app.alerts.textFields.firstMatch
        XCTAssertTrue(name.appears(within: 8), "Adding a tab doesn't ask for its name")
        if (name.value(forKey: "hasKeyboardFocus") as? Bool) != true { name.tap() }
        // The field holds the web's name "Tab 3".
        name.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 8) + "Dritter\(stamp)")
        let rename = app.alerts.buttons.matching(NSPredicate(format: "label IN %@", ["Rename", "Umbenennen"])).firstMatch
        rename.tap()
        // After the typed keys iOS brings the on-screen keyboard back and the alert moves up with it; a tap during that
        // move misses "Rename".
        if !app.alerts.firstMatch.goes(within: 3) { rename.tap() }
        let third = app.buttons["tab-Dritter\(stamp)"]
        XCTAssertTrue(third.appears(within: 8), "The renamed tab doesn't show")
        XCTAssertTrue(third.isSelected, "The new tab isn't the one shown")
        XCTAssertFalse(text.exists, "The first tab's text shows in the new tab")

        third.press(forDuration: 1.0)
        let moveLeft = button(app, labels: ["Move Left", "Nach links verschieben"])
        XCTAssertTrue(moveLeft.appears(within: 5), "“Move Left” is missing from the tab menu")
        moveLeft.tap()
        let first = app.buttons["tab-Tab 1"], second = app.buttons["tab-Tab 2"]
        let order = NSPredicate { _, _ in first.frame.minX < third.frame.minX && third.frame.minX < second.frame.minX }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: order, object: nil)], timeout: 8), .completed,
                       "“Move Left” doesn't put the tab between “Tab 1” and “Tab 2”")

        add.tap()
        let cancel = app.alerts.buttons.matching(NSPredicate(format: "label IN %@", ["Cancel", "Abbrechen"])).firstMatch
        XCTAssertTrue(cancel.appears(within: 8), "Adding a tab doesn't ask for its name")
        cancel.tap()
        let fourth = app.buttons["tab-Tab 4"]
        XCTAssertTrue(fourth.appears(within: 8), "The added tab “Tab 4” doesn't show")
        fourth.press(forDuration: 1.0)
        let delete = button(app, labels: ["Delete Tab", "Tab löschen"])
        XCTAssertTrue(delete.appears(within: 5), "“Delete Tab” is missing from the tab menu")
        delete.tap()
        XCTAssertTrue(fourth.goes(within: 8), "The deleted tab remains")

        // Undo takes back an added tab. The ids for the new tab came in a transaction kept from the history, which took
        // the insert with it: Undo reverted the change before, here the deletion, and the tab stayed.
        add.tap()
        XCTAssertTrue(cancel.appears(within: 8), "Adding a tab doesn't ask for its name")
        cancel.tap()
        XCTAssertTrue(fourth.appears(within: 8), "The added tab “Tab 4” doesn't show")
        first.tap()
        XCTAssertTrue(text.appears(within: 5), "The first tab doesn't show its text again")
        _ = edit(app, blockContaining: "Reiter\(stamp)")
        tapToolbarButton(app, "editor-undo")
        XCTAssertTrue(fourth.goes(within: 8), "Undo doesn't take back the added tab")
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'tab-'")).count, 3, "Undo brought a tab back")
        finishEditing(app)
        snapshot(app, "69-tabs")
    }

    /// Tabs: "Tab 2" dragged onto the left half of "Tab 1" goes first. The server check expects "Tab 2", "Tab 1" with the
    /// text in "Tab 1". Tab menu off (`-tabs.tabMenu NO`): XCUITest doesn't do the menu-to-drag transition; on a device,
    /// holding shows the menu and moving drags the tab.
    func test73_TabDrag() throws {
        try requireDocmost097()
        let app = launchPage(arguments: ["-tabs.tabMenu", "NO"])
        _ = appendParagraph(app)
        slash(app, "reiter", pick: "tabs")
        Thread.sleep(forTimeInterval: 0.8)
        activeEditor(app, "No cursor in the first tab").typeText("Zieh\(stamp)")
        finishEditing(app)
        // test69's tabs may be on the page too: this test's are the last ones.
        let firsts = app.buttons.matching(identifier: "tab-Tab 1"), seconds = app.buttons.matching(identifier: "tab-Tab 2")
        let first = firsts.element(boundBy: max(0, firsts.count - 1)), second = seconds.element(boundBy: max(0, seconds.count - 1))
        XCTAssertTrue(scrollTo(second, in: app), "“Tab 2” is missing")
        second.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(
            forDuration: 0.8, thenDragTo: first.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5)),
            withVelocity: .slow, thenHoldForDuration: 0.4
        )
        let moved = NSPredicate { _, _ in second.frame.minX < first.frame.minX }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: moved, object: nil)], timeout: 8), .completed,
                       "Dragging doesn't put “Tab 2” before “Tab 1”")
        snapshot(app, "73-tab-dragged")
    }

    /// Sub-pages: the block's order changes as on the web; the test page's children "Sortiert B" and "Sortiert A"
    /// (Tools/run-uitests.sh creates them in that order) swap places. The server check expects `sortBy` "title-asc".
    func test70_SubpagesSort() throws {
        try requireDocmost097()
        let app = launchPage()
        _ = appendParagraph(app)
        slash(app, "unterseit", pick: "subpages")
        _ = activeEditor(app)
        Thread.sleep(forTimeInterval: 0.8)
        finishEditing(app)
        // test36 may have added sub-pages before: this test's block is the last.
        let sorts = app.buttons.matching(identifier: "subpages-sort")
        let sort = sorts.element(boundBy: max(0, sorts.count - 1))
        XCTAssertTrue(scrollTo(sort, in: app), "The sub-pages' sort menu is missing")
        sort.tap()
        let titles = button(app, labels: ["A–Z"])
        XCTAssertTrue(titles.appears(within: 5), "“A–Z” is missing from the sort menu")
        titles.tap()
        XCTAssertTrue(waitForLabel(sort, matching: ".*A–Z.*", timeout: 8), "The menu doesn't show the new order: “\(sort.label)”")
        // This block's rows are the last ones of each page.
        func row(_ title: String) -> XCUIElement? {
            app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title)).allElementsBoundByIndex.last
        }
        let a = try XCTUnwrap(row("Sortiert A"), "Child page “Sortiert A” missing"), b = try XCTUnwrap(row("Sortiert B"), "Child page “Sortiert B” missing")
        XCTAssertLessThan(a.frame.minY, b.frame.minY, "A–Z doesn't put “Sortiert A” before “Sortiert B”")
        snapshot(app, "70-subpages-sorted")
    }
}
