import XCTest

/// Tap tests for in-place editing in the page view against the dev instance (`Tools/run-uitests.sh`). Tests type
/// stamped text (`DOCMOST_STAMP`); the script resets the page first, then checks via the API what reached the server.
@MainActor final class EditorUITests: XCTestCase {
    private let stamp = ProcessInfo.processInfo.environment["DOCMOST_STAMP"] ?? String(Int(Date().timeIntervalSince1970) % 100_000)

    override func setUpWithError() throws {
        try requireEnvironment(["DOCMOST_DEBUG_PAGE"])
    }

    // MARK: - Helpers

    private func launch(openPage: Bool, arguments: [String] = [], extraEnvironment: [String: String] = [:]) -> XCUIApplication {
        let keys = openPage ? ["DOCMOST_DEBUG_PAGE", "DOCMOST_DEBUG_SPACE"] : []
        return launchApp(extraEnvironment: environment.filter { keys.contains($0.key) }.merging(extraEnvironment) { $1 }, arguments: arguments)
    }

    /// Opens the test page and waits for the engine sync ("Saved").
    private func launchPage(arguments: [String] = []) -> XCUIApplication {
        let app = launch(openPage: true, arguments: arguments)
        waitForSync(app)
        return app
    }

    /// Opens a fixture page (Tools/seed-fixtures.py) through the space's search.
    private func openFixture(_ title: String, extraEnvironment: [String: String] = [:]) -> XCUIApplication {
        let app = launch(openPage: false, extraEnvironment: extraEnvironment)
        let slug = environment["DOCMOST_UITEST_SPACE_SLUG"] ?? "demo"
        let space = app.buttons["space-\(slug)"]
        XCTAssertTrue(space.waitForExistence(timeout: 30), "Space card “\(slug)” not on the home screen")
        space.tap()
        let search = app.textFields["space-search"]
        XCTAssertTrue(search.waitForExistence(timeout: 20), "Search field in the space not found")
        search.tap()
        search.typeText(title)
        let result = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'search-result-' AND label CONTAINS %@", title)).firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 20), "“\(title)” missing (Tools/seed-fixtures.py)")
        result.tap()
        waitForSync(app)
        return app
    }

    private func waitForSync(_ app: XCUIApplication) {
        let pill = element(app, "page-status")
        XCTAssertTrue(pill.waitForExistence(timeout: 40), "Page didn't load")
        let synced = expectation(for: NSPredicate(format: "label IN %@", ["Saved", "Gespeichert"]), evaluatedWith: pill)
        // The dev server sometimes answers after 25 s and more: right after the script reset the page, or when the test
        // before left changes (its collab server stores and unloads the page with a delay first).
        wait(for: [synced], timeout: 60)
    }

    /// Taps a text block at the right end of its last line, which puts the caret at the end, and waits for the editor.
    private func edit(_ app: XCUIApplication, blockContaining text: String) -> XCUIElement {
        let block = app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@", text)).firstMatch
        let end = CGVector(dx: 1, dy: 0.85)
        XCTAssertTrue(scrollTo(block, in: app, anchor: end), "Block “\(text)” not found")
        block.coordinate(withNormalizedOffset: end).withOffset(CGVector(dx: -2, dy: 0)).tap()
        // A tap while the keyboard folds in or out (`waitForKeyboard`) can miss the block.
        if !app.textViews["active-editor"].firstMatch.waitForExistence(timeout: 3) {
            block.coordinate(withNormalizedOffset: end).withOffset(CGVector(dx: -2, dy: 0)).tap()
        }
        return activeEditor(app, "Editor doesn't appear after tapping “\(text)”")
    }

    private func finishEditing(_ app: XCUIApplication) {
        let editor = app.textViews["active-editor"]
        app.buttons["editor-done"].tap()
        // After hardware key events iOS brings the on-screen keyboard back and the toolbar moves up with it; a tap
        // during that move misses "Done".
        if !editor.waitForNonExistence(timeout: 3) { app.buttons["editor-done"].tap() }
        XCTAssertTrue(editor.waitForNonExistence(timeout: 8), "Editor didn't close")
    }

    /// Waits until the on-screen keyboard is on the screen, or gone. After keys that XCUITest types, iOS can fold it below
    /// the screen and bring it back a moment later: the simulator's keyboard daemon turns on automatic minimization once
    /// it sees a hardware keyboard attach while the keyboard is up (the Simulator app connects the Mac's; XCUITest's typing
    /// counts too). Meanwhile its keys can't be tapped, and the page's free area isn't what it will be.
    private func waitForKeyboard(_ app: XCUIApplication, timeout: TimeInterval = 4) {
        let keyboard = app.keyboards.firstMatch
        let bottom = app.windows.firstMatch.frame.maxY
        let settled = NSPredicate { _, _ in !keyboard.exists || keyboard.frame.minY < bottom }
        _ = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: settled, object: nil)], timeout: timeout)
    }

    /// Scrolls until the point at `anchor` (unit coordinates of the element) lies in the page's free area: below the
    /// navigation bar, above the keyboard and the floating "+". A block that only peeks in at an edge counts as
    /// hittable for XCUITest, but a tap at a given point of it can miss.
    private func scrollTo(_ element: XCUIElement, in app: XCUIApplication, anchor: CGVector = CGVector(dx: 0.5, dy: 0.5)) -> Bool {
        waitForKeyboard(app)
        func freeArea() -> ClosedRange<CGFloat> {
            let top = app.navigationBars.firstMatch.frame.maxY + 8
            var bottom = app.windows.firstMatch.frame.maxY - 8
            for blocker in [app.keyboards.firstMatch, app.buttons["page-add-block"]] where blocker.exists {
                bottom = min(bottom, blocker.frame.minY - 8)
            }
            return top...max(top, bottom)
        }
        for _ in 0..<10 {
            guard element.exists else {
                app.swipeUp()
                continue
            }
            let area = freeArea(), frame = element.frame, y = frame.minY + frame.height * anchor.dy
            if area.contains(y) {
                // Caught between two layouts, `isHittable` fails the test (“Activation point invalid”): asked once the
                // element stays put. It also tells whether something lies over the element (a row under the tab bar).
                Thread.sleep(forTimeInterval: 0.1)
                guard element.frame == frame else { continue }
                if element.isHittable { return true }
            }
            // Move that point to the middle of the free area, without momentum.
            let shift = max(-300, min(300, (area.lowerBound + area.upperBound) / 2 - y))
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: shift)), withVelocity: .slow, thenHoldForDuration: 0.1)
        }
        return false
    }

    // MARK: - Tests

    /// Tap a paragraph, type, toggle bold, keep typing, finish: the reader shows the text at once; the server gets
    /// "Tipp<stamp>" and bold "Fett<stamp>" at the end of the paragraph.
    func test1_TapParagraphTypeAndBold() {
        let app = launchPage()
        snapshot(app, "1-page")
        // The page opens at the very top (title visible), without horizontal offset.
        let title = element(app, "page-title")
        XCTAssertTrue(title.waitForExistence(timeout: 5) && title.isHittable, "Page doesn't open at the very top")
        let heading = app.staticTexts["Überschrift"].firstMatch
        XCTAssertTrue(heading.exists, "Heading missing")
        XCTAssertGreaterThanOrEqual(heading.frame.minX, 8, "Content is shifted horizontally")
        let editor = edit(app, blockContaining: "Erster Absatz")
        let bold = app.buttons["format-bold"]
        let toolbarVisible = bold.waitForExistence(timeout: 8)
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
        XCTAssertTrue(shown.waitForExistence(timeout: 5), "Reader doesn't show the typed text after editing ends")
        snapshot(app, "1-after")
    }

    /// New paragraph via "+", type, bold: expects "Neu<stamp>", bold "NeuFett<stamp>" and bold "Taste<stamp>" from ⌘B
    /// on the selected word (system formatting sets only the font).
    func test2_AddParagraphTypeAndBold() {
        let app = launchPage()
        let editor = appendBlock(app, editable: "New paragraph doesn't become editable")
        let bold = app.buttons["format-bold"]
        XCTAssertTrue(bold.waitForExistence(timeout: 8), "Format toolbar doesn't appear in the new paragraph")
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
        XCTAssertTrue(app.buttons["format-bold"].waitForExistence(timeout: 8), "Format toolbar doesn't appear in the list item")
        editor.typeText(" Liste\(stamp)")
        snapshot(app, "3-typed")
        finishEditing(app)
    }

    /// The real path: Home → space → page (via the space search) → tap paragraph → type → done.
    func test4_NavigateAndEdit() {
        let app = launch(openPage: false)
        let slug = environment["DOCMOST_UITEST_SPACE_SLUG"] ?? "demo"
        let space = app.buttons["space-\(slug)"]
        XCTAssertTrue(space.waitForExistence(timeout: 30), "Space card “\(slug)” not on the home screen")
        space.tap()
        // The search runs in the space view; results replace the page tree.
        let search = app.textFields["space-search"]
        XCTAssertTrue(search.waitForExistence(timeout: 20), "Search field in the space not found")
        search.tap()
        let title = environment["DOCMOST_UITEST_PAGE_TITLE"] ?? "Editor-Test"
        search.typeText(title)
        let result = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'search-result-' AND label CONTAINS %@", title)).firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 20), "Search result “\(title)” missing")
        snapshot(app, "4-search")
        result.tap()
        waitForSync(app)
        snapshot(app, "4-page")
        let editor = edit(app, blockContaining: "Letzter Absatz")
        editor.typeText(" Weg\(stamp)")
        finishEditing(app)
        let shown = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Weg\(stamp)")).firstMatch
        XCTAssertTrue(shown.waitForExistence(timeout: 5), "Reader doesn't show the typed text")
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
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label == %@", "Return\(stamp)")).firstMatch.waitForExistence(timeout: 5), "New paragraph missing in the reader")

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
        XCTAssertTrue(shown.waitForExistence(timeout: 3), "The line's text vanished after the tap above")
        finishEditing(app)
        XCTAssertTrue(shown.waitForExistence(timeout: 3), "The line's text vanished after editing ended")
    }

    /// New page via the space's "+" beside "Hierarchy | Recent": opens in the editor, title focused; then types into
    /// its first block, sets the icon via the emoji keyboard and moves the page to the trash.
    func test6_CreatePageFromSpace() {
        let app = launch(openPage: false)
        let slug = environment["DOCMOST_UITEST_SPACE_SLUG"] ?? "demo"
        let space = app.buttons["space-\(slug)"]
        XCTAssertTrue(space.waitForExistence(timeout: 30), "Space card missing")
        space.tap()
        let plus = app.buttons["space-new-page"]
        XCTAssertTrue(plus.waitForExistence(timeout: 20), "“+” missing")
        plus.tap()
        let title = element(app, "page-title")
        XCTAssertTrue(title.waitForExistence(timeout: 20), "New page doesn't open in the editor")
        snapshot(app, "6-new-page")
        Thread.sleep(forTimeInterval: 0.8)
        let pageTitle = "Neue Seite \(stamp)"
        app.typeText(pageTitle + "\n")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", pageTitle)).firstMatch.waitForExistence(timeout: 10)
            || app.navigationBars[pageTitle].waitForExistence(timeout: 5), "Title wasn't applied")
        snapshot(app, "6-titled")
        // Type into the empty page's first block (its id comes from the engine) and keep typing past the sync.
        waitForSync(app)
        app.buttons["page-space"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).withOffset(CGVector(dx: 0, dy: 50)).tap()
        let editor = activeEditor(app)
        Thread.sleep(forTimeInterval: 0.6)
        editor.typeText("Text\(stamp)")
        // Past the commit (400 ms) and the engine's document update.
        Thread.sleep(forTimeInterval: 2)
        XCTAssertTrue(editor.exists, "Editor closes after the sync")
        editor.typeText(" weiter")
        snapshot(app, "6-body")
        finishEditing(app)
        Thread.sleep(forTimeInterval: 1.5)
        let icon = app.buttons["page-icon"]
        XCTAssertTrue(icon.waitForExistence(timeout: 10), "Icon button missing")
        icon.tap()
        let emojiField = app.textFields["emoji-field"].firstMatch
        XCTAssertTrue(emojiField.waitForExistence(timeout: 5), "Emoji field missing")
        Thread.sleep(forTimeInterval: 1.0)
        emojiField.typeText("🚀")
        let iconSet = expectation(for: NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", "🚀", "🚀"), evaluatedWith: app.buttons["page-icon"])
        wait(for: [iconSet], timeout: 15)
        snapshot(app, "6-icon")
        // Saving reloads the page: open the menu only afterwards, retrying once if needed.
        Thread.sleep(forTimeInterval: 1.5)
        let trash = button(app, labels: ["Move to Trash", "In den Papierkorb", "In den Papierkorb verschieben"])
        let moreFrame = app.buttons["page-more"].frame
        app.buttons["page-more"].tap()
        if !trash.waitForExistence(timeout: 4) {
            app.buttons["page-more"].tap()
        }
        XCTAssertTrue(trash.waitForExistence(timeout: 5), "Trash menu item missing")
        trash.tap()
        assertPopover(app, at: moreFrame)
        let confirm = button(app, labels: ["Move to Trash", "In den Papierkorb", "In den Papierkorb verschieben"])
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "Confirmation missing")
        confirm.tap()
        // The banner's own text: the "Moved to trash" toast would satisfy a looser match.
        let banner = app.staticTexts.matching(NSPredicate(format: "label IN %@", ["This page is in the trash.", "Diese Seite liegt im Papierkorb."])).firstMatch
        XCTAssertTrue(banner.waitForExistence(timeout: 15), "Trash banner missing")

        // Delete it permanently from the space's trash, so runs leave no pages behind; that confirmation shows at the
        // swiped row.
        backButton(app).tap()
        let spaceTrash = app.buttons["space-trash"]
        XCTAssertTrue(spaceTrash.waitForExistence(timeout: 10), "Space trash button missing")
        spaceTrash.tap()
        let row = app.cells.containing(NSPredicate(format: "label == %@", pageTitle)).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 15), "Page missing from the space's trash")
        let rowFrame = row.frame
        row.swipeLeft()
        let deleteLabels = ["Delete Permanently", "Endgültig löschen"]
        let delete = button(app, labels: deleteLabels)
        XCTAssertTrue(delete.waitForExistence(timeout: 5), "Swipe shows no “Delete Permanently”")
        delete.tap()
        assertPopover(app, at: rowFrame)
        app.popovers.firstMatch.buttons.matching(NSPredicate(format: "label IN %@", deleteLabels)).firstMatch.tap()
        XCTAssertTrue(row.waitForNonExistence(timeout: 10), "Page still in the trash after deleting it permanently")
    }

    /// Templates (Enterprise feature `templates`), as on the web; the script makes "Vorlage<stamp> Bereich" for the
    /// test space and "Vorlage<stamp> Global". Holding the space's "+" offers a template: "This Space" lists the space's
    /// own, its preview shows the content, "Use Template" makes the page. A new, empty page offers "Get started with"
    /// databases and a template: "Use" on the global one fills the page and gives it the template's title. The server
    /// check expects both pages with the template's content, then deletes them and the templates.
    func test78_Templates() throws {
        try XCTSkipIf((environment["DOCMOST_UITEST_TEMPLATES"] ?? "").isEmpty, "No templates on this server (license)")
        let app = launch(openPage: false)
        let space = app.buttons["space-\(environment["DOCMOST_UITEST_SPACE_SLUG"] ?? "demo")"]
        XCTAssertTrue(space.waitForExistence(timeout: 30), "Space card missing")
        space.tap()
        let plus = app.buttons["space-new-page"]
        XCTAssertTrue(plus.waitForExistence(timeout: 20), "“+” missing")
        plus.press(forDuration: 1.2)
        let fromTemplate = button(app, labels: ["New Page from Template", "Neue Seite aus Vorlage"])
        XCTAssertTrue(fromTemplate.waitForExistence(timeout: 5), "Holding “+” offers no template")
        fromTemplate.tap()
        let spaceTemplate = app.staticTexts["Vorlage\(stamp) Bereich"]
        XCTAssertTrue(spaceTemplate.waitForExistence(timeout: 10), "“This Space” doesn't list the space's template")
        XCTAssertFalse(app.staticTexts["Vorlage\(stamp) Global"].exists, "“This Space” lists the global template")
        snapshot(app, "78-picker")
        // Other templates can put this run's below the list's bottom, where a tap misses it.
        XCTAssertTrue(scrollTo(spaceTemplate, in: app), "The space's template doesn't come into view")
        spaceTemplate.tap()
        XCTAssertTrue(app.staticTexts["Agenda\(stamp)"].waitForExistence(timeout: 10), "The preview doesn't show the content")
        app.buttons["template-use"].tap()
        let title = element(app, "page-title")
        XCTAssertTrue(title.waitForExistence(timeout: 20), "The page from the template doesn't open")
        XCTAssertTrue(app.staticTexts["Agenda\(stamp)"].waitForExistence(timeout: 20), "The new page lacks the template's content")
        XCTAssertEqual(title.value as? String, "Vorlage\(stamp) Bereich", "The new page lacks the template's title")
        snapshot(app, "78-from-template")

        backButton(app).tap()
        XCTAssertTrue(plus.waitForExistence(timeout: 10), "Back in the space, “+” is missing")
        plus.tap()
        XCTAssertTrue(element(app, "page-title").waitForExistence(timeout: 20), "The new page doesn't open")
        waitForSync(app)
        let chip = app.buttons["get-started-template"]
        XCTAssertTrue(chip.waitForExistence(timeout: 10), "The empty page offers no template")
        XCTAssertTrue(app.buttons["get-started-database"].exists && app.buttons["get-started-kanban"].exists,
                      "The empty page offers no databases")
        snapshot(app, "78-get-started")
        chip.tap()
        let all = button(app, labels: ["All Templates", "Alle Vorlagen"])
        XCTAssertTrue(all.waitForExistence(timeout: 10), "The picker offers no “All Templates”")
        all.tap()
        let use = app.buttons["template-use-Vorlage\(stamp) Global"]
        XCTAssertTrue(use.waitForExistence(timeout: 10), "“All Templates” lacks the global template")
        XCTAssertTrue(scrollTo(use, in: app), "The global template doesn't come into view")
        use.tap()
        XCTAssertTrue(app.staticTexts["Agenda\(stamp)"].waitForExistence(timeout: 20), "The template doesn't fill the page")
        let filledTitle = element(app, "page-title"), globalTitle = "Vorlage\(stamp) Global"
        let titled = NSPredicate { _, _ in filledTitle.value as? String == globalTitle }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: titled, object: nil)], timeout: 10), .completed,
                       "The filled page doesn't take the template's title: “\(filledTitle.value ?? "")”")
        snapshot(app, "78-filled")
    }

    /// A template with fields (Docmost 0.98): the script makes "Vorlage<stamp> Felder" with a text field "Kunde" and a
    /// choice "Stand" (offen, fertig). "Use" asks for their values, and "Create Page" makes the page with them as text.
    /// The server check expects "Kunde: ACME<stamp>" and "Stand: fertig" on the page.
    func test110_TemplateFields() throws {
        try requireDocmost098()
        try XCTSkipIf((environment["DOCMOST_UITEST_TEMPLATES"] ?? "").split(separator: ",").count < 3, "No template with fields")
        let app = launch(openPage: false)
        let space = app.buttons["space-\(environment["DOCMOST_UITEST_SPACE_SLUG"] ?? "demo")"]
        XCTAssertTrue(space.waitForExistence(timeout: 30), "Space card missing")
        space.tap()
        let plus = app.buttons["space-new-page"]
        XCTAssertTrue(plus.waitForExistence(timeout: 20), "“+” missing")
        plus.press(forDuration: 1.2)
        let fromTemplate = button(app, labels: ["New Page from Template", "Neue Seite aus Vorlage"])
        XCTAssertTrue(fromTemplate.waitForExistence(timeout: 5), "Holding “+” offers no template")
        fromTemplate.tap()
        let use = app.buttons["template-use-Vorlage\(stamp) Felder"]
        XCTAssertTrue(use.waitForExistence(timeout: 10), "The template with fields isn't listed")
        XCTAssertTrue(scrollTo(use, in: app), "The template with fields doesn't come into view")
        use.tap()

        let customer = element(app, "template-field-Kunde")
        XCTAssertTrue(customer.waitForExistence(timeout: 10), "“Use” doesn't ask for the template's fields")
        customer.tap()
        customer.typeText("ACME\(stamp)")
        element(app, "template-field-Stand").tap()
        let done = button(app, labels: ["fertig"])
        XCTAssertTrue(done.waitForExistence(timeout: 5), "The choice field doesn't offer its options")
        done.tap()
        snapshot(app, "110-fields")
        app.buttons["template-fields-use"].tap()

        let title = element(app, "page-title")
        XCTAssertTrue(title.waitForExistence(timeout: 20), "The page from the template doesn't open")
        let filled = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "ACME\(stamp)")).firstMatch
        XCTAssertTrue(filled.waitForExistence(timeout: 20), "The new page lacks the field's value")
        snapshot(app, "110-page")
    }

    /// Long-press a block and drag it onto the heading: "Letzter Absatz" lands before "Überschrift".
    func test7_DragBlock() {
        let app = launchPage()
        let source = app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@", "Letzter Absatz")).firstMatch
        let heading = app.staticTexts["Überschrift"].firstMatch
        XCTAssertTrue(source.waitForExistence(timeout: 10) && heading.exists, "Blocks not found")
        source.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 1.2, thenDragTo: heading.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)))
        snapshot(app, "7-dragged")
        let moved = expectation(for: NSPredicate { _, _ in
            let s = app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@", "Letzter Absatz")).firstMatch
            let h = app.staticTexts["Überschrift"].firstMatch
            return s.exists && h.exists && s.frame.minY < h.frame.minY
        }, evaluatedWith: nil)
        wait(for: [moved], timeout: 10)
    }

    /// "/zit" in a new paragraph → quote; the text lands in the quote.
    func test9_SlashCommandQuote() {
        let app = launchPage()
        var editor = edit(app, blockContaining: "Letzter Absatz")
        editor.typeText("\n")
        editor = activeEditor(app, "No editor after Return")
        Thread.sleep(forTimeInterval: 0.6)
        editor.typeText("/zit")
        let quote = app.buttons["slash-block-quote"]
        XCTAssertTrue(quote.waitForExistence(timeout: 8), "Slash menu shows no quote")
        snapshot(app, "9-slash")
        quote.tap()
        editor = activeEditor(app, "Quote doesn't become editable")
        Thread.sleep(forTimeInterval: 0.6)
        editor.typeText("Zitat\(stamp)")
        snapshot(app, "9-quote")
        finishEditing(app)
    }

    /// "@Editor" in a list item → suggestion "Editor-Test" → mention. Bold on part of it ("Test") keeps the mention,
    /// as on the web, where a selection covers it whole or not at all.
    func test10_MentionPage() {
        let app = launchPage()
        let editor = edit(app, blockContaining: "Punkt zwei")
        editor.typeText(" @Editor")
        let suggestion = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "mention-page-", "Editor-Test")).firstMatch
        XCTAssertTrue(suggestion.waitForExistence(timeout: 10), "No page suggestion for the mention")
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

    /// Page tree: long-press "Editor-Test" and drag it to the top; the page becomes the first root page.
    func test11_TreeDragToTop() {
        let app = launch(openPage: false)
        let slug = environment["DOCMOST_UITEST_SPACE_SLUG"] ?? "demo"
        let space = app.buttons["space-\(slug)"]
        XCTAssertTrue(space.waitForExistence(timeout: 30), "Space card missing")
        space.tap()
        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "page-"))
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 20), "Page tree empty")
        let first = rows.element(boundBy: 0)
        let firstId = first.identifier
        let pageId = environment["DOCMOST_DEBUG_PAGE"]!
        let source = app.buttons["page-\(pageId)"]
        XCTAssertTrue(scrollTo(source, in: app), "Test page not in the tree")
        XCTAssertNotEqual(firstId, "page-\(pageId)", "Test page is already at the top – reset the test data")
        // Scrolling may have hidden the first row: scroll back up until it is hittable.
        for _ in 0..<8 where !first.isHittable { app.swipeDown() }
        // A drag that reaches the top edge scrolls the view up under the finger: the page then lands on the "Hierarchy |
        // Recent" switcher above the tree and stays put. So the switcher comes into view first, a little at a time. A root
        // page more than usual pushes the test page down far enough for `scrollTo` to hide it (test110's page from a
        // template, which the script deletes only after the run, or pages a run that didn't end left).
        let switcher = app.segmentedControls.firstMatch
        XCTAssertTrue(switcher.exists, "No “Hierarchy | Recent” switcher")
        for _ in 0..<6 where switcher.frame.minY < app.navigationBars.firstMatch.frame.maxY {
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: 40)), withVelocity: .slow, thenHoldForDuration: 0.1)
        }
        XCTAssertTrue(first.isHittable && source.isHittable, "Rows not visible at the same time")
        snapshot(app, "11-before")
        // The row's top quarter (the title's top would be its middle half already).
        let firstRow = element(app, "tree-row-" + firstId.dropFirst("page-".count))
        source.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5))
            .press(forDuration: 1.2, thenDragTo: firstRow.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.1)))
        let moved = expectation(for: NSPredicate { _, _ in
            let s = app.buttons["page-\(pageId)"]
            let f = app.buttons[firstId]
            return s.exists && f.exists && s.frame.minY < f.frame.minY
        }, evaluatedWith: nil)
        wait(for: [moved], timeout: 15)
        snapshot(app, "11-after")
    }

    /// Page tree drop zones, as on the web (`TreeDropZone`). Below the test page the script makes "Baum-Ziel<stamp>"
    /// with the subpage "Baum-Kind<stamp>", then "Baum-Quelle<stamp>", which is dragged:
    /// 1. onto the middle of the collapsed "Baum-Ziel": into it, which opens it;
    /// 2. onto its top quarter: before it, at its level;
    /// 3. onto the bottom quarter of the open "Baum-Ziel": into it, below "Baum-Kind" (thirds put it after the subpages);
    /// 4. before it again, then held over the bottom quarter of the collapsed "Baum-Ziel": that opens it, so the page
    ///    goes into it rather than after it.
    func test79_TreeDropZones() {
        let app = launch(openPage: false)
        let slug = environment["DOCMOST_UITEST_SPACE_SLUG"] ?? "demo"
        let space = app.buttons["space-\(slug)"]
        XCTAssertTrue(space.waitForExistence(timeout: 30), "Space card missing")
        space.tap()
        let testPage = element(app, "tree-row-\(environment["DOCMOST_DEBUG_PAGE"]!)")
        XCTAssertTrue(scrollTo(testPage, in: app), "Test page not in the tree")
        let expand = testPage.buttons.matching(NSPredicate(format: "label IN %@", ["Expand", "Ausklappen"])).firstMatch
        if expand.exists { expand.tap() }
        // While its subpages load, the row shows a spinner instead of the chevron.
        let collapse = testPage.buttons.matching(NSPredicate(format: "label IN %@", ["Collapse", "Einklappen"])).firstMatch
        XCTAssertTrue(collapse.waitForExistence(timeout: 20), "The test page's subpages don't load")
        func page(_ name: String) -> XCUIElement {
            app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'page-' AND label CONTAINS %@", name + stamp)).firstMatch
        }
        let target = page("Baum-Ziel"), child = page("Baum-Kind"), source = page("Baum-Quelle")
        // The tree shows only the rows on screen: scroll to them.
        XCTAssertTrue(scrollTo(target, in: app), "“Baum-Ziel” missing below the test page")
        XCTAssertTrue(source.waitForExistence(timeout: 5), "“Baum-Quelle” missing below “Baum-Ziel”")
        let targetRow = element(app, "tree-row-" + target.identifier.dropFirst("page-".count))

        /// Drags "Baum-Quelle" to `dy` of the "Baum-Ziel" row (0 its top, 1 its bottom), held there for `hold` seconds.
        /// Let go at once, a busy simulator could end the touch before the drag took over: the row lifted and dropped
        /// back in its place.
        func drag(to dy: CGFloat, hold: TimeInterval = 0.5) {
            // Both rows clear of the list's bottom: a row cut off there still counts as hittable, and the drag began
            // on nothing.
            XCTAssertTrue(scrollTo(source, in: app), "“Baum-Quelle” not visible next to “Baum-Ziel”")
            XCTAssertTrue(scrollTo(targetRow, in: app), "“Baum-Ziel” not in the tree")
            let start = source.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5))
            let end = targetRow.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: dy))
            start.press(forDuration: 1.2, thenDragTo: end, withVelocity: .default, thenHoldForDuration: hold)
        }
        /// Waits until the tree shows the move (it reloads once the server has it).
        func expect(_ description: String, _ shown: @escaping () -> Bool) {
            let moved = expectation(for: NSPredicate { _, _ in shown() }, evaluatedWith: nil)
            moved.expectationDescription = description
            wait(for: [moved], timeout: 15)
        }
        // A subpage's title starts one level (24 points) further right.
        func isSubpageOfTarget() -> Bool {
            source.exists && child.exists && abs(source.frame.minX - child.frame.minX) < 2
                && child.frame.minX > target.frame.minX + 10 && source.frame.minY > child.frame.minY
        }
        func isBeforeTarget() -> Bool {
            source.exists && abs(source.frame.minX - target.frame.minX) < 2 && source.frame.maxY <= target.frame.minY + 1
        }

        drag(to: 0.5)
        expect("“Baum-Quelle” goes into the collapsed “Baum-Ziel”, below “Baum-Kind”", isSubpageOfTarget)
        snapshot(app, "79-1-into")
        drag(to: 0.1)
        expect("“Baum-Quelle” goes before “Baum-Ziel”", isBeforeTarget)
        drag(to: 0.9)
        expect("“Baum-Quelle” goes into the open “Baum-Ziel”, not after its subpages", isSubpageOfTarget)
        snapshot(app, "79-3-into-open")
        drag(to: 0.1)
        expect("“Baum-Quelle” goes before “Baum-Ziel” again", isBeforeTarget)
        targetRow.buttons.matching(NSPredicate(format: "label IN %@", ["Collapse", "Einklappen"])).firstMatch.tap()
        XCTAssertTrue(child.waitForNonExistence(timeout: 5), "“Baum-Ziel” doesn't collapse")
        drag(to: 0.9, hold: 1.5)
        expect("Held over the collapsed “Baum-Ziel”, “Baum-Quelle” opens it and goes into it", isSubpageOfTarget)
        snapshot(app, "79-4-opened")
    }

    /// Insert a table and add a row below with "Table" in the keyboard toolbar.
    func test8_TableInsertRow() {
        let app = launchPage()
        appendBlock(app, labels: ["Table", "Tabelle"], missing: "Table menu item missing", editable: "First cell doesn't become editable")
        app.typeText("Zelle\(stamp)")
        Thread.sleep(forTimeInterval: 0.6)
        tapToolbarButton(app, "editor-table")
        tapToolbarButton(app, "table-insert-row-below")
        activeEditor(app, timeout: 10, "New row doesn't become editable")
        snapshot(app, "8-table")
        finishEditing(app)
    }

    /// The table's actions in the keyboard toolbar stay while the cursor moves with them: merge the first header cell
    /// with the next one, color it, add a row below and type there. The script checks the server state ("Table toolbar").
    func test80_TableToolbar() {
        let app = launchPage()
        appendBlock(app, labels: ["Table", "Tabelle"], missing: "Table menu item missing", editable: "First cell doesn't become editable")
        app.typeText("Kopf\(stamp)")
        Thread.sleep(forTimeInterval: 0.6)
        tapToolbarButton(app, "editor-table")
        let split = app.buttons["table-split"]
        XCTAssertTrue(split.waitForExistence(timeout: 5) && !split.isEnabled, "A single cell offers splitting")
        tapToolbarButton(app, "table-merge-right")
        let splits = expectation(for: NSPredicate(format: "isEnabled == true"), evaluatedWith: split)
        wait(for: [splits], timeout: 8)
        snapshot(app, "80-1-merged")
        tapToolbarButton(app, "table-format")
        tapToolbarButton(app, "table-color-blue")
        snapshot(app, "80-2-format")
        tapToolbarButton(app, "editor-back")
        tapToolbarButton(app, "table-insert-row-below")
        Thread.sleep(forTimeInterval: 0.6)
        activeEditor(app, timeout: 10, "New row doesn't become editable").typeText("Neu\(stamp)")
        XCTAssertTrue(app.buttons["table-insert-row-below"].exists, "The table row left the toolbar when the cursor moved to the new row")
        snapshot(app, "80-3-new-row")
        finishEditing(app)
    }

    /// Tap cells in different table rows: each time the editor is centered between navigation bar and keyboard
    /// (measurable only while the software keyboard is visible).
    func test13_TableRowsCentered() {
        let app = launchPage()
        for (index, cell) in ["ZeileEins", "ZeileDrei", "ZeileVier"].enumerated() {
            let editor = edit(app, blockContaining: cell)
            Thread.sleep(forTimeInterval: 1.5)
            snapshot(app, "13-row-\(index)")
            // Visible area: navigation bar bottom to keyboard toolbar top.
            let done = app.buttons["editor-done"]
            XCTAssertTrue(done.waitForExistence(timeout: 5), "Toolbar missing")
            let center = (app.navigationBars.firstMatch.frame.maxY + done.frame.minY) / 2
            let offset = editor.frame.midY - center
            XCTAssertLessThan(abs(offset), 60, "“\(cell)” not centered: editor center is \(Int(offset)) pt off center")
            finishEditing(app)
        }
    }

    /// Keyboard toolbar buttons except bold (test1) and comment, in a separate paragraph at the page end: formats as
    /// typing attributes, line break, link, undo/redo of text and block type, insert, code block, duplicate, delete.
    /// The script checks the server state ("Toolbar: …").
    func test15_ToolbarActions() {
        let app = launchPage()
        var editor = appendBlock(app, editable: "New paragraph doesn't become editable")
        XCTAssertTrue(app.buttons["format-italic"].waitForExistence(timeout: 8), "Toolbar missing")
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
        XCTAssertTrue(address.waitForExistence(timeout: 5), "Link sheet missing")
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
        XCTAssertTrue(address.waitForExistence(timeout: 5), "Link sheet missing")
        let pageSearch = app.textFields.matching(NSPredicate(format: "placeholderValue IN %@", ["Search pages", "Seiten suchen"])).firstMatch
        pageSearch.tap()
        // The test page itself: always there with this title, unlike the sample pages a person may rename.
        let target = environment["DOCMOST_UITEST_PAGE_TITLE"] ?? "Editor-Test"
        pageSearch.typeText(target)
        let pageResult = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", target + ",")).firstMatch
        XCTAssertTrue(pageResult.waitForExistence(timeout: 10), "Page search doesn't find “\(target)”")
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
        XCTAssertTrue(insertParagraph.waitForExistence(timeout: 5), "“+” doesn't show the insert list")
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
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "Delete confirmation missing")
        confirm.tap()
        XCTAssertTrue(waitForCount(app, of: marker, equals: 1), "Delete doesn't remove the copy")
        snapshot(app, "15-deleted")
    }

    /// Taps a toolbar button left of "Done". On a wide iPhone a button can stick out of its scrolling row, and a tap on
    /// its center then lands on "Done" and closes the editor; a button hidden further right is left to XCUITest.
    private func tapToolbarButton(_ app: XCUIApplication, _ id: String) {
        let button = app.buttons[id], done = app.buttons["editor-done"]
        XCTAssertTrue(button.waitForExistence(timeout: 5), "Toolbar button “\(id)” missing")
        let edge = done.exists ? done.frame.minX - 6 : .infinity
        // Scrolled out of sight, behind "Done" or off the left edge: drag the toolbar's row until it shows. A tap on a
        // button behind "Done" lands on "Done" and ends editing.
        for _ in 0..<6 {
            let frame = button.frame
            let shift: CGFloat = frame.minX > edge - 12 ? -120 : frame.minX < 20 ? 120 : 0
            guard shift != 0, edge.isFinite else { break }
            let start = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: edge / 2, dy: frame.midY))
            start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: shift, dy: 0)), withVelocity: .slow, thenHoldForDuration: 0.1)
        }
        let frame = button.frame
        guard frame.maxX > edge, edge - frame.minX >= 12 else { return button.tap() }
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: (frame.minX + edge) / 2, dy: frame.midY)).tap()
    }

    /// Deletes the list, quote or toggle (`kind`) around the cursor through its row of the keyboard bar.
    private func deleteThroughBar(_ app: XCUIApplication, _ kind: String) {
        tapToolbarButton(app, "editor-\(kind)")
        tapToolbarButton(app, "\(kind)-delete")
        confirmDelete(app)
    }

    /// Picks Delete in the confirmation that a delete button of the keyboard bar shows.
    private func confirmDelete(_ app: XCUIApplication) {
        let delete = button(app, labels: ["Delete", "Löschen"])
        XCTAssertTrue(delete.waitForExistence(timeout: 5), "The bar's delete asks for no confirmation")
        delete.tap()
    }

    /// Waits until exactly `count` text blocks contain the fragment.
    private func waitForCount(_ app: XCUIApplication, of fragment: String, equals count: Int, timeout: TimeInterval = 10) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", fragment)).count == count { return true }
            Thread.sleep(forTimeInterval: 0.3)
        }
        return false
    }

    /// Waits until the editor's text contains the fragment, or with `expected: false` no longer does.
    private func waitForText(_ editor: XCUIElement, contains fragment: String, expected: Bool = true, timeout: TimeInterval = 5) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if ((editor.value as? String) ?? "").contains(fragment) == expected { return true }
            Thread.sleep(forTimeInterval: 0.2)
        }
        return ((editor.value as? String) ?? "").contains(fragment) == expected
    }

    /// A server newer than the app's editor (Docmost 0.99 via the debug override): the page opens read-only with a
    /// notice, and tapping its text starts no editing. Until the app knew 0.98 (November 21, 2026) the test faked 0.98.
    func test58_NewerServerOpensPagesReadOnly() {
        var extra = environment.filter { ["DOCMOST_DEBUG_PAGE", "DOCMOST_DEBUG_SPACE"].contains($0.key) }
        extra["DOCMOST_DEBUG_SERVER_VERSION"] = "0.99.0"
        let app = launchApp(extraEnvironment: extra)
        let pill = element(app, "page-status")
        XCTAssertTrue(pill.waitForExistence(timeout: 40), "Page didn't load")
        XCTAssertTrue(["Read only", "Nur lesen"].contains(pill.label), "Status is “\(pill.label)”")
        let notice = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Docmost 0.99.0")).firstMatch
        XCTAssertTrue(notice.exists, "No notice about the server version")
        app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Erster Absatz")).firstMatch.tap()
        XCTAssertFalse(app.buttons["format-bold"].waitForExistence(timeout: 3), "Editing started on a newer server")
        snapshot(app, "58-newer-server")
    }

    /// A page opened offline is read-only ("Offline"); once the network is back it becomes editable by itself. The app
    /// pretends to be offline for its first seconds (`DOCMOST_DEBUG_OFFLINE_SECONDS`).
    func test62_PageEditableWhenBackOnline() {
        var environment = environment.filter { ["DOCMOST_DEBUG_PAGE", "DOCMOST_DEBUG_SPACE"].contains($0.key) }
        environment["DOCMOST_DEBUG_OFFLINE_SECONDS"] = "15"
        let app = launchApp(extraEnvironment: environment)
        let pill = element(app, "page-status")
        XCTAssertTrue(pill.waitForExistence(timeout: 30), "Page didn't load")
        XCTAssertEqual(pill.label, "Offline", "The page didn't open read-only while offline")
        waitForSync(app)
        _ = edit(app, blockContaining: "Punkt eins")
        finishEditing(app)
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

    /// A table cell grows with its content: Return in a cell adds a paragraph there, and the next row starts below it
    /// instead of covering it (rows used to share one height). The script checks both paragraphs in the cell.
    func test53_TableCellGrows() {
        let app = launchPage()
        var editor = edit(app, blockContaining: "b1")
        editor.typeText("\n")
        editor = activeEditor(app, "No editor in the cell's new paragraph")
        Thread.sleep(forTimeInterval: 0.6)
        editor.typeText("Zweite\(stamp)")
        snapshot(app, "53-editing")
        finishEditing(app)
        let second = app.staticTexts["Zweite\(stamp)"]
        let nextRow = app.staticTexts["ZeileZwei"]
        XCTAssertTrue(second.waitForExistence(timeout: 5) && nextRow.exists, "Cell texts missing")
        snapshot(app, "53-grown")
        XCTAssertLessThanOrEqual(second.frame.maxY, nextRow.frame.minY, "The next row covers the cell's second paragraph")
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
        XCTAssertTrue(done.waitForExistence(timeout: 5), "Toolbar missing")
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

    /// The on-screen keyboard is up. After hardware key events (`typeKey`) earlier in the same run the simulator
    /// treats a hardware keyboard as connected and hides it; the keyboard checks would then check nothing.
    private func assertOnScreenKeyboard(_ app: XCUIApplication) {
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5),
                      "No on-screen keyboard: an earlier test in this run sent hardware key events (typeKey)")
    }

    /// How often the keyboard has fully hidden so far (debug counter of the page view).
    private func keyboardHides(_ app: XCUIApplication) -> Int {
        assertOnScreenKeyboard(app)
        let counter = app.staticTexts["debug-keyboard-hides"]
        XCTAssertTrue(counter.waitForExistence(timeout: 5), "Keyboard counter missing")
        return Int(counter.label) ?? -1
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
        XCTAssertTrue(paragraph.waitForExistence(timeout: 5), "“Insert paragraph” missing")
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

    /// Find on page via the "…" menu: bottom bar with "n of m", up/down, "Aa" for match case, matches in table cells
    /// and code too. On iPhone the page hides the app's tab bar.
    func test32_FindOnPage() {
        let app = launchPage()
        if UIDevice.current.userInterfaceIdiom == .phone {
            let spacesTab = app.buttons.matching(NSPredicate(format: "label == 'Spaces'")).firstMatch
            XCTAssertFalse(spacesTab.exists && spacesTab.isHittable, "Bottom bar is still visible on the page")
        }
        app.buttons["page-more"].tap()
        let item = button(app, labels: ["Find on Page", "Auf der Seite suchen"])
        XCTAssertTrue(item.waitForExistence(timeout: 5), "“Find on Page” missing from the menu")
        item.tap()
        let field = app.textFields["page-find-field"]
        XCTAssertTrue(field.waitForExistence(timeout: 5), "Find bar doesn't appear")
        let matchCase = app.buttons["page-find-case"]
        if matchCase.isSelected { matchCase.tap() }
        let count = app.staticTexts["page-find-count"]

        // Lowercase "absatz" finds "Absatz", at least in "Erster Absatz" and "Letzter Absatz".
        field.typeText("absatz")
        XCTAssertTrue(waitForLabel(count, matching: "^1 (von|of) \\d+$"), "No first match for “absatz”: \(count.label)")
        let total = Int(count.label.split(separator: " ").last ?? "") ?? 0
        XCTAssertGreaterThanOrEqual(total, 2, "Too few matches for “absatz”")
        snapshot(app, "32-find-first")
        app.buttons["page-find-next"].tap()
        XCTAssertTrue(waitForLabel(count, matching: "^2 (von|of) \(total)$"), "“Next” doesn't go to the second match: \(count.label)")
        app.buttons["page-find-previous"].tap()
        XCTAssertTrue(waitForLabel(count, matching: "^1 (von|of) \(total)$"), "“Previous” doesn't go to the first match: \(count.label)")

        matchCase.tap()
        XCTAssertTrue(waitForLabel(count, matching: "^(Keine Treffer|No matches)$"), "“Aa” doesn't match case: \(count.label)")
        matchCase.tap()
        XCTAssertTrue(waitForLabel(count, matching: "^1 (von|of) \(total)$"), "Matches don't come back without “Aa”")

        // A table cell match scrolls into view between the navigation bar and the find bar.
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 10) + "ZeileVier")
        XCTAssertTrue(waitForLabel(count, matching: "^1 (von|of) 1$"), "“ZeileVier” not found in the table: \(count.label)")
        let cell = app.staticTexts.matching(NSPredicate(format: "label == 'ZeileVier'")).firstMatch
        XCTAssertTrue(cell.waitForExistence(timeout: 5), "Table cell missing")
        let keyboard = app.keyboards.firstMatch
        /// Whether the match comes to lie between the navigation bar and the find bar, once the page and the bar stay put.
        func matchSettlesInSight() -> Bool {
            let deadline = Date().addingTimeInterval(6)
            while Date() < deadline {
                waitForKeyboard(app)
                let match = cell.frame, bar = field.frame
                Thread.sleep(forTimeInterval: 0.3)
                if cell.frame == match, field.frame == bar,
                   match.minY >= app.navigationBars.firstMatch.frame.maxY - 1, match.maxY <= bar.minY { return true }
            }
            return false
        }
        /// Fails with the edge the match lies behind, or that the page didn't stay put; `shot` names the screenshot.
        func assertMatchInSight(_ when: String, shot: String) {
            let inSight = matchSettlesInSight()
            snapshot(app, shot)
            guard !inSight else { return }
            XCTAssertGreaterThanOrEqual(cell.frame.minY, app.navigationBars.firstMatch.frame.maxY - 1, "Match is under the navigation bar \(when)")
            XCTAssertLessThanOrEqual(cell.frame.maxY, field.frame.minY, "Match \(cell.frame) is behind the find bar \(field.frame) \(when)")
            XCTFail("The page or the find bar doesn't stay put \(when)")
        }
        assertMatchInSight("after typing", shot: "32-find-table")

        // Scrolling the page takes the keyboard away, and the find bar goes down with it. With the match low on the
        // page, where the keyboard comes up once the field is tapped, the match stays in sight above the bar then.
        // An iPad with a hardware keyboard shows no keyboard, and a floating one leaves the bar down: nothing rises there.
        let window = app.windows.firstMatch.frame
        let keyboardIsUp = NSPredicate { _, _ in
            keyboard.exists && keyboard.frame.minY < window.maxY - 100 && field.frame.minY < window.maxY - 120
        }
        let hasKeyboard = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: keyboardIsUp, object: nil)], timeout: 3) == .completed
        if UIDevice.current.userInterfaceIdiom == .phone {
            XCTAssertTrue(hasKeyboard, "No keyboard under the find bar (Tools/run-uitests.sh keeps the simulator from folding it away)")
        }
        if hasKeyboard {
            let raised = field.frame.minY
            /// A slow drag down the page's middle, from `from` to `to` (window coordinates), let go at rest.
            func dragDown(from: CGFloat, to: CGFloat) {
                let top = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: window.width * 0.5, dy: 0))
                top.withOffset(CGVector(dx: 0, dy: from))
                    .press(forDuration: 0.05, thenDragTo: top.withOffset(CGVector(dx: 0, dy: to)), withVelocity: .slow, thenHoldForDuration: 0.1)
            }
            dragDown(from: raised - 50, to: window.maxY - 60)
            let barIsDown = NSPredicate { _, _ in field.frame.minY > window.maxY - 120 }
            let away = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: barIsDown, object: nil)], timeout: 5) == .completed
            XCTAssertTrue(away, "Scrolling the page doesn't take the keyboard away: the find bar stays at \(field.frame)")
            // How far the page went with the finger differs. On the fresh test page it followed all the way, and the
            // match lies low enough. After the tests that come before this one in a whole run it stopped where the
            // finger reached the keyboard (November 19, 2026; what makes the difference isn't known): a second drag,
            // with the keyboard away, takes the match down then.
            _ = matchSettlesInSight()
            if cell.frame.maxY < raised + 20 {
                let from = app.navigationBars.firstMatch.frame.maxY + 40
                dragDown(from: from, to: from + raised + 60 - cell.frame.maxY)
            }
            assertMatchInSight("after scrolling", shot: "32-find-scrolled")
            let low = cell.frame
            field.tap()
            let back = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: keyboardIsUp, object: nil)], timeout: 5) == .completed
            XCTAssertTrue(back, "A tap on the find field brings no keyboard under the find bar")
            assertMatchInSight("once the keyboard is back", shot: "32-find-keyboard-back")
            XCTAssertGreaterThan(low.maxY, field.frame.minY, "The drag left the match \(low) above the keyboard's place: nothing was checked")
        }

        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 12) + "let x")
        XCTAssertTrue(waitForLabel(count, matching: "^1 (von|of) 1$"), "“let x” not found in the code: \(count.label)")

        app.buttons["page-find-done"].tap()
        XCTAssertTrue(field.waitForNonExistence(timeout: 5), "Find bar stays open after “Done”")
    }

    /// Comments button at the top: write, edit, resolve, reopen and delete a page comment. Then comment on a selected
    /// word via the selection menu (the script checks it and its mark); tapping the marked text opens the comment.
    func test33_Comments() {
        let app = launchPage()
        let commentsButton = app.buttons["page-comments"]
        XCTAssertTrue(commentsButton.waitForExistence(timeout: 10), "Comments button missing")
        commentsButton.tap()
        let composer = element(app, "comments-composer")
        XCTAssertTrue(composer.waitForExistence(timeout: 10), "Comments sheet doesn't open")

        // Test-Kollegin's reply (seed-notifications.py): as a space admin the admin may delete it, as on the web, but
        // not edit it. The menu is only looked at, then closed.
        let reply = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'comment-'"))
            .containing(NSPredicate(format: "label == 'Nachtrag der Kollegin'")).firstMatch
        XCTAssertTrue(reply.waitForExistence(timeout: 10), "Test-Kollegin's reply missing")
        let replyMenu = app.buttons["comment-menu-\(reply.identifier.dropFirst("comment-".count))"]
        XCTAssertTrue(replyMenu.waitForExistence(timeout: 5), "A space admin gets no “…” on someone else's reply")
        replyMenu.tap()
        XCTAssertTrue(button(app, labels: ["Delete", "Löschen"]).waitForExistence(timeout: 5), "No “Delete” for a space admin")
        XCTAssertFalse(button(app, labels: ["Edit", "Bearbeiten"]).exists, "Someone else's reply offers “Edit”")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12)).tap()
        XCTAssertTrue(button(app, labels: ["Delete", "Löschen"]).waitForNonExistence(timeout: 5), "The menu doesn't close")

        let text = "Seitenkommentar\(stamp)"
        composer.tap()
        composer.typeText(text)
        app.buttons["comments-send"].tap()
        let written = app.staticTexts.matching(NSPredicate(format: "label == %@", text)).firstMatch
        XCTAssertTrue(written.waitForExistence(timeout: 10), "New comment doesn't appear")
        let row = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'comment-'"))
            .containing(NSPredicate(format: "label == %@", text)).firstMatch
        let commentId = String(row.identifier.dropFirst("comment-".count))
        let menu = app.buttons["comment-menu-\(commentId)"]
        func choose(_ labels: [String]) {
            XCTAssertTrue(menu.waitForExistence(timeout: 5), "Comment menu missing")
            menu.tap()
            let item = button(app, labels: labels)
            XCTAssertTrue(item.waitForExistence(timeout: 5), "“\(labels.last ?? "")” missing from the comment menu")
            item.tap()
        }

        choose(["Edit", "Bearbeiten"])
        composer.typeText(" geändert")
        app.buttons["comments-send"].tap()
        let edited = app.staticTexts.matching(NSPredicate(format: "label == %@", text + " geändert")).firstMatch
        XCTAssertTrue(edited.waitForExistence(timeout: 10), "Edited comment doesn't appear")
        snapshot(app, "33-comment-edited")

        choose(["Resolve", "Als erledigt markieren"])
        XCTAssertTrue(edited.waitForNonExistence(timeout: 10), "Resolved comment stays under “Open”")
        let resolvedTab = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Erledigt' OR label BEGINSWITH 'Resolved'")).firstMatch
        resolvedTab.tap()
        XCTAssertTrue(edited.waitForExistence(timeout: 5), "Comment missing under “Resolved”")
        snapshot(app, "33-comment-resolved")
        choose(["Reopen", "Wieder öffnen"])
        let openTab = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Offen' OR label BEGINSWITH 'Open'")).firstMatch
        openTab.tap()
        XCTAssertTrue(edited.waitForExistence(timeout: 10), "Reopened comment missing under “Open”")

        let menuFrame = menu.frame
        choose(["Delete", "Löschen"])
        assertPopover(app, at: menuFrame)
        let confirm = button(app, labels: ["Delete", "Löschen"])
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "Delete confirmation missing")
        confirm.tap()
        XCTAssertTrue(edited.waitForNonExistence(timeout: 10), "Deleted comment remains")
        tapSheetBarButton(app.buttons["comments-done"], in: element(app, "comments-sheet"))

        // Inline comment: double-tap the first word on the first line (earlier tests make the paragraph wrap).
        let editor = edit(app, blockContaining: "Erster Absatz")
        editor.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 14, dy: 12)).doubleTap()
        // Not the toolbar's Comment button, which has the same label.
        let commentItem = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier != 'format-comment' AND label IN %@", ["Comment", "Kommentieren"])).firstMatch
        XCTAssertTrue(commentItem.waitForExistence(timeout: 5), "“Comment” missing from the selection menu")
        snapshot(app, "33-selection-menu")
        commentItem.tap()
        let inlineText = element(app, "inline-comment-text")
        XCTAssertTrue(inlineText.waitForExistence(timeout: 5), "Sheet for the inline comment doesn't open")
        let quote = app.staticTexts["inline-comment-quote"].label
        XCTAssertFalse(quote.isEmpty, "Sheet doesn't show the selected passage")
        inlineText.typeText("Inline\(stamp)")
        app.buttons["inline-comment-send"].tap()
        XCTAssertTrue(inlineText.waitForNonExistence(timeout: 10), "Sheet doesn't close after sending")
        finishEditing(app)

        let marked = app.links.matching(NSPredicate(format: "label == %@", quote)).firstMatch
        XCTAssertTrue(marked.waitForExistence(timeout: 10), "Marked passage isn't tappable")
        marked.tap()
        let inlineComment = app.staticTexts.matching(NSPredicate(format: "label == %@", "Inline\(stamp)")).firstMatch
        XCTAssertTrue(inlineComment.waitForExistence(timeout: 10), "Tapping the passage doesn't open its comment")
        snapshot(app, "33-inline-comment")
        tapSheetBarButton(app.buttons["comments-done"], in: element(app, "comments-sheet"))

        // "Show on Page" scrolls back to the passage once the comments are gone.
        XCTAssertTrue(composer.waitForNonExistence(timeout: 5), "The comments don't close")
        for _ in 0..<6 where marked.isHittable { app.swipeUp() }
        commentsButton.tap()
        let inlineRow = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'comment-'"))
            .containing(NSPredicate(format: "label == %@", "Inline\(stamp)")).firstMatch
        XCTAssertTrue(inlineRow.waitForExistence(timeout: 10), "The inline comment is missing from the comments")
        let showOnPage = inlineRow.buttons.matching(NSPredicate(format: "label IN %@", ["Show on Page", "Auf der Seite zeigen"])).firstMatch
        XCTAssertTrue(showOnPage.waitForExistence(timeout: 5), "The inline comment has no “Show on Page”")
        showOnPage.tap()
        XCTAssertTrue(composer.waitForNonExistence(timeout: 5), "“Show on Page” doesn't close the comments")
        let shown = expectation(for: NSPredicate(format: "hittable == true"), evaluatedWith: marked)
        XCTAssertEqual(XCTWaiter().wait(for: [shown], timeout: 5), .completed, "“Show on Page” doesn't scroll to the passage")
        snapshot(app, "33-shown-on-page")

        // A deleted inline comment's passage loses its mark, as on the web: it used to stay marked for everyone.
        let last = edit(app, blockContaining: "Letzter Absatz")
        last.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 14, dy: 12)).doubleTap()
        XCTAssertTrue(commentItem.waitForExistence(timeout: 5), "“Comment” missing from the selection menu")
        commentItem.tap()
        XCTAssertTrue(inlineText.waitForExistence(timeout: 5), "Sheet for the second inline comment doesn't open")
        let secondQuote = app.staticTexts["inline-comment-quote"].label
        inlineText.typeText("Weg\(stamp)")
        app.buttons["inline-comment-send"].tap()
        XCTAssertTrue(inlineText.waitForNonExistence(timeout: 10), "Sheet doesn't close after sending")
        finishEditing(app)
        let secondMarked = app.links.matching(NSPredicate(format: "label == %@", secondQuote)).firstMatch
        XCTAssertTrue(secondMarked.waitForExistence(timeout: 10), "The second passage isn't marked")
        commentsButton.tap()
        let secondRow = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'comment-'"))
            .containing(NSPredicate(format: "label == %@", "Weg\(stamp)")).firstMatch
        XCTAssertTrue(secondRow.waitForExistence(timeout: 10), "The second inline comment is missing from the comments")
        let secondMenu = app.buttons["comment-menu-\(secondRow.identifier.dropFirst("comment-".count))"]
        XCTAssertTrue(secondMenu.waitForExistence(timeout: 5), "The second inline comment has no menu")
        secondMenu.tap()
        let deleteItem = button(app, labels: ["Delete", "Löschen"])
        XCTAssertTrue(deleteItem.waitForExistence(timeout: 5), "“Delete” missing from the comment menu")
        deleteItem.tap()
        let confirmDelete = button(app, labels: ["Delete", "Löschen"])
        XCTAssertTrue(confirmDelete.waitForExistence(timeout: 5), "Delete confirmation missing")
        confirmDelete.tap()
        XCTAssertTrue(secondRow.waitForNonExistence(timeout: 10), "The deleted inline comment remains")
        tapSheetBarButton(app.buttons["comments-done"], in: element(app, "comments-sheet"))
        // The first comment's mark stays: the server check reads it in the page content.
        XCTAssertTrue(secondMarked.waitForNonExistence(timeout: 10), "The deleted comment's passage is still marked")
        snapshot(app, "33-deleted-inline-comment")
    }

    /// Links leave the app as from the web client in a browser (the last paragraph of Tools/editor-test-page.json): a
    /// web page in the in-app browser, another app only after asking (none opens this one, which the app says), a
    /// script never. "Open in Browser" from the page menu and a link in Test-Kollegin's reply (seed-notifications.py)
    /// open in the in-app browser too, the latter over the comments.
    func test64_LinksLeaveTheAppAsInABrowser() {
        let app = launchPage()
        let close = browserCloseButton(app)
        app.buttons["page-more"].tap()
        let openInBrowser = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label IN %@", ["Open in Browser", "Im Browser öffnen"])).firstMatch
        XCTAssertTrue(openInBrowser.waitForExistence(timeout: 5), "“Open in Browser” missing from the page menu")
        openInBrowser.tap()
        XCTAssertTrue(close.waitForExistence(timeout: 10), "“Open in Browser” doesn't open the in-app browser")
        close.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 5), "The in-app browser doesn't close")

        let web = app.links["Beispielseite"]
        XCTAssertTrue(scrollTo(web, in: app), "Web link missing")
        web.tap()
        XCTAssertTrue(close.waitForExistence(timeout: 10), "The web link doesn't open the in-app browser")
        close.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 5), "The in-app browser doesn't close")

        app.links["Fremde App"].tap()
        let question = app.alerts.firstMatch
        XCTAssertTrue(question.waitForExistence(timeout: 5), "A link to another app opens without asking")
        XCTAssertTrue(question.staticTexts["diderot-uitest://open"].exists, "The question doesn't show the address")
        snapshot(app, "64-other-app")
        question.buttons.matching(NSPredicate(format: "label IN %@", ["Open", "Öffnen"])).firstMatch.tap()
        // The toast is a button: with VoiceOver it stays until a double-tap dismisses it.
        let notice = app.buttons.matching(NSPredicate(format: "label IN %@", ["No app can open this link.", "Keine App kann diesen Link öffnen."])).firstMatch
        XCTAssertTrue(notice.waitForExistence(timeout: 5), "Nothing says that no app could open the link")

        app.links["Skript"].tap()
        // Says so, before the toast leaves (2.5 s).
        let blocked = app.buttons.matching(NSPredicate(format: "label IN %@", ["This link can't be opened.", "Dieser Link lässt sich nicht öffnen."])).firstMatch
        XCTAssertTrue(blocked.waitForExistence(timeout: 2), "Nothing says that a script link can't be opened")
        XCTAssertFalse(app.alerts.firstMatch.waitForExistence(timeout: 2), "A script link offers to open")
        XCTAssertFalse(close.exists, "A script link opens the in-app browser")

        app.buttons["page-comments"].tap()
        let source = app.links["Quelle"]
        XCTAssertTrue(source.waitForExistence(timeout: 10), "Link in Test-Kollegin's reply missing")
        source.tap()
        XCTAssertTrue(close.waitForExistence(timeout: 10), "A web link in a comment doesn't open the in-app browser")
        snapshot(app, "64-comment-link")
        close.tap()
        XCTAssertTrue(element(app, "comments-composer").waitForExistence(timeout: 5), "The comments close with the browser")
        tapSheetBarButton(app.buttons["comments-done"], in: element(app, "comments-sheet"))
    }

    /// The web layout shows the page's HTML and stays on it: a link there opens as on the page (a web page in the
    /// in-app browser), not inside the web view.
    func test66_WebLayoutStaysOnThePage() {
        let app = launchPage()
        func toggleWebLayout() {
            app.buttons["page-more"].tap()
            let toggle = app.descendants(matching: .any).matching(NSPredicate(format: "label IN %@", ["Web Layout", "Web-Layout"])).firstMatch
            XCTAssertTrue(toggle.waitForExistence(timeout: 5), "“Web Layout” missing from the page menu")
            toggle.tap()
        }
        toggleWebLayout()
        let link = app.webViews.links["Beispielseite"]
        XCTAssertTrue(link.waitForExistence(timeout: 20), "The web layout doesn't show the page's links")
        for _ in 0..<6 where !link.isHittable { app.webViews.firstMatch.swipeUp() }
        snapshot(app, "66-web-layout")
        link.tap()
        let close = browserCloseButton(app)
        XCTAssertTrue(close.waitForExistence(timeout: 10), "A link in the web layout doesn't open the in-app browser")
        close.tap()
        XCTAssertTrue(link.waitForExistence(timeout: 5), "The web layout left the page")
        toggleWebLayout()
    }

    /// The web editor loads Docmost's editor from the server and stays there: opening a link from its popover goes
    /// to the in-app browser over the editor, not into it.
    func test67_WebEditorStaysOnTheServer() {
        let app = launchPage()
        app.buttons["page-more"].tap()
        let edit = button(app, labels: ["Edit in Web Editor", "Im Web-Editor bearbeiten"])
        XCTAssertTrue(edit.waitForExistence(timeout: 5), "“Edit in Web Editor” missing from the page menu")
        edit.tap()
        let link = app.webViews.links["Beispielseite"]
        XCTAssertTrue(link.waitForExistence(timeout: 40), "The web editor doesn't show the page")
        // By its frame: for a link below the screen, `isHittable` can fail the test instead of answering (“Activation
        // point invalid”).
        func onScreen() -> Bool {
            let frame = link.frame
            return !frame.isEmpty && app.windows.firstMatch.frame.contains(CGPoint(x: frame.midX, y: frame.midY))
        }
        for _ in 0..<8 where !onScreen() { app.webViews.firstMatch.swipeUp() }
        // Its popover opens below it: lift it into the upper half, clear of WebKit's bar above the keyboard. The keyboard
        // folding in or out (`waitForKeyboard`) moves the page again, so until it stays there.
        let middle = app.windows.firstMatch.frame.midY
        func scroll(by shift: CGFloat) {
            let start = app.webViews.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: shift)), withVelocity: .slow, thenHoldForDuration: 0.1)
        }
        for _ in 0..<4 {
            let frame = link.frame
            Thread.sleep(forTimeInterval: 0.3)
            if link.frame == frame, frame.midY <= middle { break }
            guard link.frame.midY > middle else { continue }
            scroll(by: max(-300, middle * 0.6 - link.frame.midY))
        }
        link.tap()
        // The popover's link shows its address (twice in the tree: the link and its text).
        let open = app.webViews.links["https://example.com/diderot-uitest"].firstMatch
        XCTAssertTrue(open.waitForExistence(timeout: 5), "The link's popover doesn't open in the web editor")
        // The keyboard the tap brought can move the popover behind the bar all the same: a tap there went to the bar's
        // arrow, into the field before. The bar begins 102 points above the keyboard's frame, which leaves out the suggestions.
        let keyboard = app.keyboards.firstMatch
        if keyboard.exists, open.frame.maxY > keyboard.frame.minY - 110 { scroll(by: -150) }
        snapshot(app, "67-web-editor-link")
        open.tap()
        let close = browserCloseButton(app)
        // A tap while the page moves misses the popover's link.
        if !close.waitForExistence(timeout: 3), open.exists { open.tap() }
        XCTAssertTrue(close.waitForExistence(timeout: 10), "A link opened in the web editor doesn't use the in-app browser")
        close.tap()
        XCTAssertTrue(link.waitForExistence(timeout: 5), "The web editor left the page")
        tapSheetBarButton(button(app, labels: ["Done", "Fertig"]), in: app.webViews.firstMatch)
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
        XCTAssertTrue(boxes.firstMatch.waitForExistence(timeout: 5), "Callout missing")
        let box = boxes.element(boundBy: boxes.count - 1)
        snapshot(app, "68-callout-long-text")
        XCTAssertLessThanOrEqual(editor.frame.maxY, box.frame.maxY + 1, "Text hangs out of the callout: editor \(editor.frame), box \(box.frame)")
        finishEditing(app)
    }

    /// A version opened from "Page History" loads its media like the page itself: the image of "Fixture: Media"
    /// (Tools/seed-fixtures.py, which leaves a version with the image) appears instead of a spinner.
    func test49_HistoryVersionShowsImage() throws {
        let app = openFixture("Fixture: Media")
        app.buttons["page-more"].tap()
        let history = button(app, labels: ["Page History", "Seitenverlauf"])
        XCTAssertTrue(history.waitForExistence(timeout: 5), "Page menu shows no “Page History”")
        history.tap()
        // The page behind the sheet has no list rows.
        let version = app.cells.firstMatch
        // A fresh dev instance: the server saves the first version about 5 minutes after Tools/seed-fixtures.py.
        guard version.waitForExistence(timeout: 20) else {
            throw XCTSkip("“Fixture: Media” has no version yet; the server saves one about 5 minutes after seeding")
        }
        version.tap()
        // Only inside the version: the page behind the sheet shows the same image.
        let header = NSPredicate(format: "label BEGINSWITH 'Version from' OR label BEGINSWITH 'Version vom'")
        let image = app.scrollViews.containing(header).buttons["Gradient test image"]
        let loaded = image.waitForExistence(timeout: 20)
        snapshot(app, "49-version")
        XCTAssertTrue(loaded, "Image in the version doesn't load")
    }

    /// A note being written in "Append Note" stays on the device: after the app ends, as in a crash, the sheet opens
    /// with it again, and Cancel drops it (code review V49: it lived only in the sheet). Appended, it shows at the page's
    /// end and is no longer kept. On a page of its own without footnotes, made anew each run (Tools/run-uitests.sh): the
    /// test page has footnotes after test35, and a note doesn't go to such a page (test86).
    func test85_AppendNoteKeptAcrossLaunches() throws {
        let page = environment["DOCMOST_UITEST_APPEND_PAGE"] ?? ""
        try XCTSkipIf(page.isEmpty, "No page for Append Note (Tools/run-uitests.sh)")
        let note = "Notiz\(stamp)"
        var app = launchScriptPage(page)
        var field = openAppendNote(app)
        field.tap()
        field.typeText(note)
        // The sheet keeps what is typed once typing pauses for half a second.
        Thread.sleep(forTimeInterval: 2)
        app.terminate()

        app = launchScriptPage(page)
        field = openAppendNote(app)
        let restored = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value CONTAINS %@", note), object: field)
        XCTAssertEqual(XCTWaiter.wait(for: [restored], timeout: 10), .completed, "The note typed before the app ended is gone: “\(field.value ?? "")”")
        snapshot(app, "85-note-kept")
        let cancel = button(app, labels: ["Cancel", "Abbrechen"])
        cancel.tap()
        XCTAssertTrue(field.waitForNonExistence(timeout: 5), "Cancel doesn't close the sheet")

        field = openAppendNote(app)
        XCTAssertFalse((field.value as? String ?? "").contains(note), "Cancel kept the note: “\(field.value ?? "")”")

        let appended = "Angehängt\(stamp)"
        field.tap()
        field.typeText(appended)
        button(app, labels: ["Append", "Anhängen"]).tap()
        XCTAssertTrue(field.waitForNonExistence(timeout: 20), "“Append” doesn't close the sheet")
        let block = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", appended)).firstMatch
        XCTAssertTrue(scrollTo(block, in: app, anchor: CGVector(dx: 0.5, dy: 0.5)), "The appended note doesn't show on the page")
        field = openAppendNote(app)
        XCTAssertFalse((field.value as? String ?? "").contains(appended), "The appended note is still kept: “\(field.value ?? "")”")
        cancel.tap()
    }

    /// "Append Note" doesn't go to a page with footnotes: Docmost's append puts the note after them, where the page can't
    /// hold it, and the app opened the page read-only from then on (the full suite of November 9, 2026: test85 appended
    /// to the test page after test35 added footnotes). The sheet says why, and the note stays kept; the script checks
    /// that nothing reached the page. Its page has a footnote, made anew each run (Tools/run-uitests.sh).
    func test86_AppendNoteRefusedOnAPageWithFootnotes() throws {
        let page = environment["DOCMOST_UITEST_FOOTNOTES_PAGE"] ?? ""
        try XCTSkipIf(page.isEmpty, "No page with footnotes (Tools/run-uitests.sh)")
        let note = "Abgewiesen\(stamp)"
        func notice(_ app: XCUIApplication) -> XCUIElement {
            app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ OR label CONTAINS %@", "has footnotes", "hat Fußnoten")).firstMatch
        }
        var app = launchScriptPage(page)
        var field = openAppendNote(app)
        XCTAssertTrue(notice(app).waitForExistence(timeout: 15), "The sheet doesn't say that the page has footnotes")
        field.tap()
        field.typeText(note)
        XCTAssertFalse(button(app, labels: ["Append", "Anhängen"]).isEnabled, "“Append” is enabled on a page with footnotes")
        snapshot(app, "86-refused")
        // Kept like any note, once typing pauses for half a second.
        Thread.sleep(forTimeInterval: 2)
        app.terminate()

        app = launchScriptPage(page)
        field = openAppendNote(app)
        let restored = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value CONTAINS %@", note), object: field)
        XCTAssertEqual(XCTWaiter.wait(for: [restored], timeout: 10), .completed, "The note isn't kept: “\(field.value ?? "")”")
        XCTAssertTrue(notice(app).waitForExistence(timeout: 15), "The sheet doesn't say again that the page has footnotes")
        button(app, labels: ["Cancel", "Abbrechen"]).tap()
        XCTAssertTrue(field.waitForNonExistence(timeout: 5), "Cancel doesn't close the sheet")
    }

    /// Opens a page the script makes anew each run, by its id, and waits for the engine sync ("Saved").
    private func launchScriptPage(_ page: String) -> XCUIApplication {
        let app = launchApp(extraEnvironment: ["DOCMOST_DEBUG_PAGE": page])
        waitForSync(app)
        return app
    }

    /// Opens "Append Note" from the page's menu; returns its text field.
    private func openAppendNote(_ app: XCUIApplication) -> XCUIElement {
        app.buttons["page-more"].tap()
        let item = button(app, labels: ["Append Note", "Notiz anhängen"])
        XCTAssertTrue(item.waitForExistence(timeout: 5), "Page menu shows no “Append Note”")
        item.tap()
        let field = app.textViews["append-note-text"]
        XCTAssertTrue(field.waitForExistence(timeout: 10), "“Append Note” doesn't open")
        return field
    }

    /// A version shows its comment marks as text, as the presentation mode: they showed as links that opened nothing
    /// (code review R42). "Fixture: Text & Marks" (Tools/seed-fixtures.py) has an open comment on "comment mark".
    func test82_HistoryVersionShowsNoCommentLinks() throws {
        let app = openFixture("Fixture: Text & Marks")
        app.buttons["page-more"].tap()
        let history = button(app, labels: ["Page History", "Seitenverlauf"])
        XCTAssertTrue(history.waitForExistence(timeout: 5), "Page menu shows no “Page History”")
        history.tap()
        let version = app.cells.firstMatch
        guard version.waitForExistence(timeout: 20) else {
            throw XCTSkip("“Fixture: Text & Marks” has no version yet; the server saves one about 5 minutes after seeding")
        }
        version.tap()
        // Only inside the version: the page behind the sheet shows the mark as a link.
        let header = NSPredicate(format: "label BEGINSWITH 'Version from' OR label BEGINSWITH 'Version vom'")
        let content = app.scrollViews.containing(header).firstMatch
        let text = content.staticTexts.matching(NSPredicate(format: "label CONTAINS 'comment mark'")).firstMatch
        XCTAssertTrue(text.waitForExistence(timeout: 20), "The version doesn't show the commented text")
        XCTAssertFalse(content.links["comment mark"].exists, "The comment mark in the version is a link")
    }

    /// A double tap on an image opens it full screen with the page's other images and diagrams, as the web's lightbox: it
    /// offers sharing once loaded, swipes to the next and closes when pulled down. On a page being edited a tap selects
    /// the image (test118), as on the web.
    func test81_ImageViewer() {
        let app = openFixture("Fixture: Media", extraEnvironment: ["DOCMOST_DEBUG_ENGINE_VISIBILITY": "1"])
        let image = app.buttons["Gradient test image"]
        XCTAssertTrue(image.waitForExistence(timeout: 20), "Image on the page doesn't load")
        // Which engine page the page has: the viewer covers the page without leaving it, so the engine stays.
        let probe = element(app, "engine-visibility")
        let numbered = NSPredicate(format: "value BEGINSWITH 'engine '")
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: numbered, object: probe)], timeout: 20), .completed,
                       "The page's engine doesn't open")
        let engine = probe.value as? String
        image.doubleTap()
        let counter = app.staticTexts["media-viewer-counter"]
        XCTAssertTrue(counter.waitForExistence(timeout: 5), "The image doesn't open full screen")
        // "1 of 6", "1 von 6".
        func shown() -> (number: Int, total: Int) {
            let numbers = counter.label.split(separator: " ").compactMap { Int($0) }
            return numbers.count == 2 ? (numbers[0], numbers[1]) : (0, 0)
        }
        XCTAssertEqual(shown().number, 1, "The viewer doesn't begin with the tapped image: \(counter.label)")
        XCTAssertGreaterThanOrEqual(shown().total, 2, "The viewer doesn't hold the page's other images: \(counter.label)")
        let share = app.buttons["media-viewer-share"]
        XCTAssertTrue(share.waitForExistence(timeout: 20), "The image doesn't load full screen")
        snapshot(app, "81-viewer")

        // Across four fifths of the screen, so that where the finger ends turns the page. A plain swipe began to turn it
        // and let it fall back once (November 19, 2026, the test's screen recording): the counter stayed at 1.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5)), withVelocity: .fast,
                   thenHoldForDuration: 0)
        let second = NSPredicate { _, _ in shown().number == 2 }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: second, object: nil)], timeout: 5), .completed,
                       "Swiping doesn't show the next image: \(counter.label)")
        // The fixture's second image is the same file: it shows once loaded, then a pull closes the viewer.
        XCTAssertTrue(share.waitForExistence(timeout: 20), "The second image doesn't load")
        // Down by nearly half the screen and held: the viewer closes past 80 points of pull, whatever the speed. A plain
        // swipe pulled the image about 60 points and let it spring back once (November 19, 2026, the screen recording).
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)), withVelocity: .default,
                   thenHoldForDuration: 0.1)
        XCTAssertTrue(counter.waitForNonExistence(timeout: 5), "Pulling down doesn't close the viewer")
        XCTAssertTrue(image.waitForExistence(timeout: 5), "The page doesn't show again")
        // Long enough for an engine closed under the viewer to open again.
        Thread.sleep(forTimeInterval: 3)
        XCTAssertEqual(probe.value as? String, engine, "Viewing the image closed the page's engine, and the page connected again")
    }

    // MARK: - Insert ("/" and "+")

    /// New block at the page end via the floating "+", where it doesn't disturb the other tests.
    @discardableResult
    private func appendBlock(_ app: XCUIApplication, labels: [String] = ["Paragraph", "Absatz"],
                             missing: String = "Menu item “Paragraph” missing", editable: String = "No active editor") -> XCUIElement {
        let add = app.buttons["page-add-block"]
        XCTAssertTrue(add.waitForExistence(timeout: 10), "“+” button missing")
        add.tap()
        let item = button(app, labels: labels)
        XCTAssertTrue(item.waitForExistence(timeout: 5), missing)
        item.tap()
        return activeEditor(app, timeout: 10, editable)
    }

    /// Empty paragraph at the page end via the floating "+".
    private func appendParagraph(_ app: XCUIApplication) -> XCUIElement {
        let editor = appendBlock(app)
        Thread.sleep(forTimeInterval: 0.6)
        return editor
    }

    @discardableResult
    private func activeEditor(_ app: XCUIApplication, timeout: TimeInterval = 8, _ message: String = "No active editor") -> XCUIElement {
        let editor = app.textViews["active-editor"].firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: timeout), message)
        return editor
    }

    /// Types "/<query>" in the active paragraph and picks the entry.
    private func slash(_ app: XCUIApplication, _ query: String, pick id: String) {
        activeEditor(app).typeText("/" + query)
        let item = app.buttons["slash-\(id)"]
        XCTAssertTrue(item.waitForExistence(timeout: 8), "Slash menu doesn't show “\(id)” for “/\(query)”")
        item.tap()
    }

    /// Waits until the sheet closes and the editor has the keyboard again (slow on a real device).
    private func editorAfterSheet(_ app: XCUIApplication, closing field: XCUIElement) -> XCUIElement {
        XCTAssertTrue(field.waitForNonExistence(timeout: 8), "Sheet doesn't close")
        return focusedEditor(app)
    }

    /// The active editor, once it has keyboard focus.
    private func focusedEditor(_ app: XCUIApplication) -> XCUIElement {
        let editor = activeEditor(app)
        let focused = NSPredicate { _, _ in (editor.value(forKey: "hasKeyboardFocus") as? Bool) == true }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: focused, object: nil)], timeout: 5), .completed,
                       "Editor doesn't get the keyboard back")
        return editor
    }

    /// Element with one of the labels (German or English UI).
    private func labeled(_ app: XCUIApplication, _ labels: [String]) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label IN %@", labels)).firstMatch
    }

    /// "/" lists every web editor entry (scrollable, including diagrams and embeds) and filters while typing; Return
    /// picks the first match: "/trenn" + Return inserts a divider, then typing continues in a new paragraph.
    func test34_InsertMenuListsWebCommands() {
        let app = launchPage()
        let editor = appendParagraph(app)
        editor.typeText("/")
        let first = app.buttons["slash-block-paragraph"]
        XCTAssertTrue(first.waitForExistence(timeout: 8), "Slash menu doesn't appear")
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
        XCTAssertTrue(app.buttons["slash-block-divider"].waitForExistence(timeout: 5), "“/trenn” doesn't find the divider")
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
        XCTAssertTrue(statusText.waitForExistence(timeout: 5), "Status sheet doesn't open")
        statusText.typeText("Offen\(stamp)")
        app.buttons["status-color-green"].tap()
        snapshot(app, "35-status-sheet")
        app.buttons["status-apply"].tap()
        editor = editorAfterSheet(app, closing: statusText)
        editor.typeText(" ")

        slash(app, "mathi", pick: "math-inline")
        let latex = element(app, "math-latex")
        XCTAssertTrue(latex.waitForExistence(timeout: 5), "Math sheet doesn't open")
        latex.typeText("x^2")
        app.buttons["math-apply"].tap()
        editor = editorAfterSheet(app, closing: latex)
        editor.typeText(" ")

        slash(app, "emoji", pick: "emoji")
        let emojiField = app.textFields["insert-emoji-field"]
        XCTAssertTrue(emojiField.waitForExistence(timeout: 5), "Emoji keyboard doesn't open")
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
        XCTAssertTrue(reference.waitForExistence(timeout: 10), "Footnote reference missing")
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
        XCTAssertTrue(app.textFields["status-text"].waitForExistence(timeout: 5), "Tapping the status doesn't open a sheet")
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
        XCTAssertTrue(latex.waitForExistence(timeout: 5), "Math sheet doesn't open")
        latex.typeText("a^2+b^2=c^2")
        app.buttons["math-apply"].tap()
        _ = editorAfterSheet(app, closing: latex)

        slash(app, "drawio", pick: "drawio")
        XCTAssertTrue(app.buttons["diagram-placeholder"].waitForExistence(timeout: 8), "Draw.io placeholder missing")
        _ = activeEditor(app)
        Thread.sleep(forTimeInterval: 0.8)

        slash(app, "youtube", pick: "embed-youtube")
        let link = app.textFields["embed-link"]
        XCTAssertTrue(link.waitForExistence(timeout: 5), "Embed link sheet doesn't open")
        link.typeText("https://example.com/video")
        app.buttons["embed-apply"].tap()
        let invalid = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'YouTube' AND (label CONTAINS 'Ungültig' OR label CONTAINS 'Invalid')")).firstMatch
        XCTAssertTrue(invalid.waitForExistence(timeout: 5), "Invalid YouTube link isn't rejected")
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
        XCTAssertTrue(legend.waitForExistence(timeout: 8), "Third column isn't added")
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
        XCTAssertTrue(copy.waitForExistence(timeout: 5), "“Copy” missing from the menu")
        copy.tap()
        Thread.sleep(forTimeInterval: 1.0)

        editor = appendParagraph(app)
        // Tapping the cursor shows the edit menu; otherwise ⌘V (both trigger the same paste).
        editor.tap()
        let paste = labeled(app, ["Paste", "Einsetzen"])
        if paste.waitForExistence(timeout: 3) {
            paste.tap()
        } else {
            editor.typeKey("v", modifierFlags: .command)
        }
        let reference = app.buttons["synced-reference-menu"].firstMatch
        XCTAssertTrue(reference.waitForExistence(timeout: 10), "Pasted synced block doesn't appear")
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
        second.tap()
        let unsync = button(app, labels: ["Unsync", "Synchronisierung aufheben"])
        XCTAssertTrue(unsync.waitForExistence(timeout: 5), "“Unsync” missing from the embed's menu")
        unsync.tap()
        let one = expectation(for: NSPredicate(format: "count == 1"), evaluatedWith: references)
        wait(for: [one], timeout: 15)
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
        XCTAssertTrue(wrap.waitForExistence(timeout: 5), "“Synced block” missing under “Text”")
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
        XCTAssertTrue(heading.waitForExistence(timeout: 5), "“+” doesn't show the insert list")
        snapshot(app, "39-plus-list")
        heading.tap()
        editor = activeEditor(app)
        Thread.sleep(forTimeInterval: 0.8)
        editor.typeText("PlusH2\(stamp)")
        finishEditing(app)

        // Floating "+" → In the Text → Date: a new paragraph with the date at the page end.
        app.buttons["page-add-block"].tap()
        let inText = labeled(app, ["In the Text", "Im Text"])
        XCTAssertTrue(inText.waitForExistence(timeout: 5), "Group “In the Text” missing")
        inText.tap()
        let date = labeled(app, ["Date", "Datum"])
        XCTAssertTrue(date.waitForExistence(timeout: 5), "“Date” missing")
        date.tap()
        editor = activeEditor(app)
        Thread.sleep(forTimeInterval: 0.8)
        editor.typeText(" FabDatum\(stamp)")
        finishEditing(app)

        app.buttons["page-add-block"].tap()
        let more = labeled(app, ["More Blocks", "Weitere Blöcke"])
        XCTAssertTrue(more.waitForExistence(timeout: 5), "Group “More Blocks” missing")
        more.tap()
        let database = labeled(app, ["Database (inline)", "Datenbank (inline)"])
        XCTAssertTrue(database.waitForExistence(timeout: 5), "“Database (inline)” missing")
        database.tap()
        let card = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'base-embed-' AND identifier != 'base-embed-'")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 20), "Embedded database doesn't appear")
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

    /// Leave the page without closing it (the space chip pushes the space on top), go back and type: the page
    /// reconnects ("Saved") and the script finds "Erneut<stamp>" on the server.
    func test42_EditAfterReturningToPage() {
        let app = launchPage()
        let space = app.buttons["page-space"]
        XCTAssertTrue(space.waitForExistence(timeout: 10), "Space chip missing")
        space.tap()
        XCTAssertTrue(app.textFields["space-search"].waitForExistence(timeout: 20), "Space doesn't open from the page")
        backButton(app).tap()
        waitForSync(app)
        let editor = edit(app, blockContaining: "Punkt eins")
        editor.typeText(" Erneut\(stamp)")
        snapshot(app, "42-typed")
        finishEditing(app)
        let shown = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Erneut\(stamp)")).firstMatch
        XCTAssertTrue(shown.waitForExistence(timeout: 5), "Reader doesn't show the typed text after going back")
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
        XCTAssertTrue(app.staticTexts["Oben\(stamp)\(second)"].waitForExistence(timeout: 5), "Items aren't joined")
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
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "Delete confirmation missing")
        confirm.tap()
        XCTAssertTrue(editor.waitForNonExistence(timeout: 8), "Editing goes on after the item is deleted")
        let kept = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Bleibt\(stamp)")).firstMatch
        XCTAssertTrue(scrollTo(kept, in: app), "The first item is gone too")
        Thread.sleep(forTimeInterval: 1.0)
        snapshot(app, "88-item-deleted")
        // The list is the page's last block: a checkbox below its first item is the deleted one's.
        let boxes = app.buttons.matching(NSPredicate(format: "label IN %@", ["Not completed", "Offen", "Completed", "Erledigt"]))
        XCTAssertFalse(boxes.allElementsBoundByIndex.contains { $0.frame.minY > kept.frame.maxY }, "The deleted item's checkbox stayed")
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
        XCTAssertTrue(app.buttons["editor-language"].waitForExistence(timeout: 8), "No code block")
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
        XCTAssertTrue(placeholders.firstMatch.waitForExistence(timeout: 8), "Draw.io placeholder missing")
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
        XCTAssertTrue(removeRule.waitForExistence(timeout: 5), "A tap on the divider shows no menu with Delete")
        XCTAssertFalse(app.buttons["divider-callout"].exists, "The divider's menu has the callout's actions, which the keyboard bar has")
        removeRule.tap()
        let gone = expectation(for: NSPredicate { _, _ in belowDiagram(rules).isEmpty }, evaluatedWith: nil)
        wait(for: [gone], timeout: 5)
        Thread.sleep(forTimeInterval: 1.0)
        diagram.tap()
        let remove = app.buttons["diagram-delete"]
        XCTAssertTrue(remove.waitForExistence(timeout: 5), "A tap on the diagram shows no menu with Delete")
        remove.tap()
        XCTAssertTrue(diagram.waitForNonExistence(timeout: 5), "“Delete” in its menu leaves the diagram")
        XCTAssertTrue(waitForCount(app, of: "Kasten\(stamp)", equals: 1), "The callout went with the diagram")
        snapshot(app, "116-deleted")
        waitForSync(app)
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
        XCTAssertTrue(first.waitForExistence(timeout: 20), "The first image doesn't load")
        _ = edit(app, blockContaining: "Über den Bildern")
        first.tap()
        let menu = element(app, "image-menu")
        XCTAssertTrue(menu.waitForExistence(timeout: 5), "A tap on the image shows no menu")
        XCTAssertTrue(app.textViews["active-editor"].waitForNonExistence(timeout: 5), "Editing goes on with the image selected")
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
        XCTAssertTrue(field.waitForExistence(timeout: 5), "“Alt Text” asks for no text")
        if (field.value(forKey: "hasKeyboardFocus") as? Bool) != true { field.tap() }
        // After the alt text it has: brackets and the exclamation mark go, as on the web.
        field.typeText(" mit [Licht]!")
        let save = app.alerts.buttons.matching(NSPredicate(format: "label IN %@", ["Save", "Speichern"])).firstMatch
        save.tap()
        // After the typed keys iOS brings the on-screen keyboard back and the alert moves up with it (test69); a tap
        // during that move misses "Save".
        if !app.alerts.firstMatch.waitForNonExistence(timeout: 3) { save.tap() }
        let described = app.buttons["Erstes\(stamp) mit Licht"].firstMatch
        XCTAssertTrue(described.waitForExistence(timeout: 10), "The alt text isn't saved as the web saves it")
        XCTAssertTrue(menu.exists, "The menu went when the alt text changed")
        app.buttons["image-duplicate"].tap()
        let copies = app.buttons.matching(NSPredicate(format: "label == %@", "Erstes\(stamp) mit Licht"))
        let copied = XCTNSPredicateExpectation(predicate: NSPredicate(format: "count == 2"), object: copies)
        XCTAssertEqual(XCTWaiter().wait(for: [copied], timeout: 10), .completed, "“Duplicate” doesn't copy the image")

        let close = app.buttons["media-viewer-close"]
        app.buttons["image-enlarge"].tap()
        XCTAssertTrue(close.waitForExistence(timeout: 5), "“Enlarge” doesn't show the image full screen")
        close.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 5), "The full-screen view doesn't close")
        described.doubleTap()
        XCTAssertTrue(close.waitForExistence(timeout: 5), "A double tap doesn't show the image full screen")
        close.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 5), "The full-screen view doesn't close")

        let second = app.buttons["Zweites\(stamp)"]
        XCTAssertTrue(scrollTo(second, in: app), "The second image isn't on the page")
        second.tap()
        let delete = app.buttons["image-delete"]
        XCTAssertTrue(delete.waitForExistence(timeout: 5), "The second image shows no menu")
        delete.tap()
        XCTAssertTrue(second.waitForNonExistence(timeout: 10), "“Delete” leaves the image")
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
        XCTAssertTrue(diagrams.firstMatch.waitForExistence(timeout: 20), "The diagram doesn't load")
        // Between the lines around it: the video is no element of its own for the test, a player is in it.
        func tap(between upper: XCUIElement, and lower: XCUIElement) {
            let y = (upper.frame.maxY + lower.frame.minY) / 2
            app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: app.frame.midX, dy: y)).tap()
        }
        let editor = edit(app, blockContaining: "Über den Medien")
        tap(between: editor, and: middle)
        let videoMenu = element(app, "video-menu")
        XCTAssertTrue(videoMenu.waitForExistence(timeout: 5), "A tap on the video shows no menu")
        XCTAssertTrue(app.textViews["active-editor"].waitForNonExistence(timeout: 5), "Editing goes on with the video selected")
        snapshot(app, "119-video-menu")
        let left = app.buttons["video-align-left"]
        left.tap()
        let aligned = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isSelected == true"), object: left)
        XCTAssertEqual(XCTWaiter().wait(for: [aligned], timeout: 10), .completed, "“Align Left” doesn't align the video")
        let alt = app.buttons["video-alt"]
        alt.tap()
        let field = app.alerts.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5), "“Alt Text” asks for no text")
        if (field.value(forKey: "hasKeyboardFocus") as? Bool) != true { field.tap() }
        field.typeText("Film\(stamp) [eins]!")
        let save = app.alerts.buttons.matching(NSPredicate(format: "label IN %@", ["Save", "Speichern"])).firstMatch
        save.tap()
        // As in test118: the alert moves up with the keyboard coming back, and a tap during that move misses.
        if !app.alerts.firstMatch.waitForNonExistence(timeout: 3) { save.tap() }
        let described = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "Film\(stamp) eins"), object: alt)
        XCTAssertEqual(XCTWaiter().wait(for: [described], timeout: 10), .completed, "The alt text isn't saved as the web saves it")
        XCTAssertTrue(videoMenu.exists, "The menu went when the alt text changed")

        tap(between: middle, and: bottom)
        let diagramMenu = element(app, "diagram-menu")
        XCTAssertTrue(diagramMenu.waitForExistence(timeout: 5), "A tap on the diagram shows no menu")
        XCTAssertTrue(videoMenu.waitForNonExistence(timeout: 5), "The video's menu stays with the diagram selected")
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
        XCTAssertTrue(close.waitForExistence(timeout: 5), "“Enlarge” doesn't show the diagram full screen")
        close.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 5), "The full-screen view doesn't close")
        diagrams.firstMatch.doubleTap()
        XCTAssertTrue(close.waitForExistence(timeout: 5), "A double tap doesn't show the diagram full screen")
        close.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 5), "The full-screen view doesn't close")

        let copy = diagrams.element(boundBy: 1)
        XCTAssertTrue(scrollTo(copy, in: app), "The copy isn't on the page")
        copy.tap()
        let delete = app.buttons["diagram-delete"]
        XCTAssertTrue(delete.waitForExistence(timeout: 5), "The copy shows no menu")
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
        XCTAssertTrue(middle.waitForExistence(timeout: 20), "The page doesn't load")
        let opens = app.buttons.matching(identifier: "pdf-open")
        let cards = app.descendants(matching: .any).matching(identifier: "attachment-card")
        XCTAssertTrue(opens.firstMatch.waitForExistence(timeout: 20), "The PDF doesn't load")
        let editor = edit(app, blockContaining: "Über den Dateien")
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: app.frame.midX, dy: editor.frame.maxY + 80)).tap()
        let pdfMenu = element(app, "pdf-menu")
        XCTAssertTrue(pdfMenu.waitForExistence(timeout: 5), "A tap on the PDF shows no menu")
        XCTAssertTrue(app.textViews["active-editor"].waitForNonExistence(timeout: 5), "Editing goes on with the PDF selected")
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
        XCTAssertTrue(attachmentMenu.waitForExistence(timeout: 5), "A tap on the attachment shows no menu")
        XCTAssertTrue(app.buttons["attachment-download"].exists, "The attachment's menu has no “Download”")
        XCTAssertFalse(app.buttons["attachment-embed-audio"].exists, "A PDF file is offered as audio")
        snapshot(app, "120-attachment-menu")
        app.buttons["attachment-embed-pdf"].tap()
        XCTAssertTrue(opens.firstMatch.waitForExistence(timeout: 20), "“Embed as PDF” shows no PDF")
        XCTAssertEqual(cards.count, 1, "The attachment stays beside its PDF")
        XCTAssertTrue(scrollTo(opens.firstMatch, in: app), "The PDF isn't on the page")
        let fullScreen = app.navigationBars["Anhang\(stamp).pdf"]
        opens.firstMatch.tap()
        XCTAssertTrue(fullScreen.waitForExistence(timeout: 10), "“Open” doesn't show the PDF full screen")
        fullScreen.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95)), withVelocity: .fast,
                   thenHoldForDuration: 0)
        XCTAssertTrue(fullScreen.waitForNonExistence(timeout: 5), "The PDF full screen doesn't close")

        // A selected audio's player takes the taps: only an audio not selected is a button of its own.
        let sounds = app.buttons.matching(NSPredicate(format: "label == %@", "Ton\(stamp)"))
        XCTAssertTrue(scrollTo(sounds.firstMatch, in: app), "The audio isn't on the page")
        sounds.firstMatch.tap()
        let audioMenu = element(app, "audio-menu")
        XCTAssertTrue(audioMenu.waitForExistence(timeout: 5), "A tap on the audio shows no menu")
        XCTAssertTrue(app.buttons["audio-download"].exists, "The audio's menu has no “Download”")
        XCTAssertTrue(sounds.firstMatch.waitForNonExistence(timeout: 5), "The selected audio's player doesn't take the taps")
        app.buttons["audio-duplicate"].tap()
        XCTAssertTrue(sounds.firstMatch.waitForExistence(timeout: 10), "“Duplicate” doesn't copy the audio")
        sounds.firstMatch.tap()
        let deleteSound = app.buttons["audio-delete"]
        XCTAssertTrue(deleteSound.waitForExistence(timeout: 5), "The copy shows no menu")
        deleteSound.tap()
        XCTAssertTrue(audioMenu.waitForNonExistence(timeout: 5), "“Delete” leaves the copy")

        let embed = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'example.com'")).firstMatch
        XCTAssertTrue(scrollTo(embed, in: app), "The embed isn't on the page")
        embed.tap()
        let embedMenu = element(app, "embed-menu")
        XCTAssertTrue(embedMenu.waitForExistence(timeout: 5), "A tap on the embed shows no menu")
        XCTAssertTrue(app.buttons["embed-open"].exists, "The embed's menu has no “Open”")
        snapshot(app, "120-embed-menu")
        app.buttons["embed-copy"].tap()
        // The toast is a button: with VoiceOver it stays until a double-tap dismisses it.
        let copied = app.buttons.matching(NSPredicate(format: "label IN %@", ["Link copied", "Link kopiert"])).firstMatch
        XCTAssertTrue(copied.waitForExistence(timeout: 5), "“Copy Link” says nothing")
        app.buttons["embed-edit"].tap()
        let link = app.textFields["embed-link"]
        XCTAssertTrue(link.waitForExistence(timeout: 5), "“Change Link” opens no sheet")
        XCTAssertEqual(link.value as? String, "https://example.com/karte\(stamp)", "The sheet doesn't show the embed's link")
        button(app, labels: ["Cancel", "Abbrechen"]).tap()
        XCTAssertTrue(link.waitForNonExistence(timeout: 5), "The link sheet doesn't close")

        let empty = element(app, "embed-placeholder")
        XCTAssertTrue(scrollTo(empty, in: app), "The embed without a link isn't on the page")
        empty.tap()
        // The other embed's menu goes first.
        XCTAssertTrue(app.buttons["embed-open"].waitForNonExistence(timeout: 5), "The embed without a link offers to open it")
        XCTAssertTrue(app.buttons["embed-edit"].exists, "The embed without a link has no “Add Link”")
        app.buttons["embed-delete"].tap()
        XCTAssertTrue(empty.waitForNonExistence(timeout: 5), "“Delete” leaves the embed without a link")

        // A PDF whose upload stalled (its uploader's tab closed) shows uploading for good: its menu deletes it.
        let stalled = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "Haengt\(stamp)")).firstMatch
        XCTAssertTrue(scrollTo(stalled, in: app), "The stalled upload isn't on the page")
        stalled.tap()
        let removeStalled = app.buttons["pdf-delete"]
        XCTAssertTrue(removeStalled.waitForExistence(timeout: 5), "A tap on the stalled upload shows no menu with “Delete”")
        XCTAssertFalse(app.buttons["pdf-convert"].exists, "The stalled upload offers to convert a file it doesn't have")
        removeStalled.tap()
        XCTAssertTrue(stalled.waitForNonExistence(timeout: 5), "“Delete” leaves the stalled upload")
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
        XCTAssertTrue(quote.waitForExistence(timeout: 20), "The page doesn't load")

        // In the toggle's list: the list's button, then the toggle's.
        _ = edit(app, blockContaining: "Innen\(stamp)")
        let list = app.buttons["editor-list"], toggle = app.buttons["editor-toggle"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5), "No “Toggle” in the bar in the toggle's list")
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
        XCTAssertTrue(list.waitForExistence(timeout: 5), "No “List” in the bar in the nested list")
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
        XCTAssertTrue(callout.waitForExistence(timeout: 20), "The page doesn't load")

        _ = edit(app, blockContaining: "Hinweis\(stamp)")
        tapToolbarButton(app, "editor-callout")
        let info = app.buttons["callout-info"], warning = app.buttons["callout-warning"]
        XCTAssertTrue(info.waitForExistence(timeout: 5) && info.isSelected, "The callout's row doesn't mark its type")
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
        XCTAssertTrue(tabs.waitForExistence(timeout: 5), "No “Tabs” in the bar in a tab's table")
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
        XCTAssertTrue(source.waitForExistence(timeout: 5) && scrollTo(source, in: app), "“Show source” doesn't show the diagram's code")
        source.tap()
        _ = activeEditor(app, "A tap on the Mermaid diagram's source doesn't open its code")
        finishEditing(app)
        let diagram = app.descendants(matching: .any).matching(NSPredicate(format: "label IN %@", ["Mermaid diagram", "Mermaid-Diagramm"])).firstMatch
        XCTAssertTrue(diagram.waitForExistence(timeout: 10) && scrollTo(diagram, in: app), "The Mermaid diagram isn't on the page")
        diagram.tap()
        let code = activeEditor(app, "A tap on the Mermaid diagram doesn't open its code")
        XCTAssertTrue((code.value as? String)?.contains("A\(stamp) --> B") == true, "The editor doesn't show the diagram's code")
        snapshot(app, "123-mermaid")
        tapToolbarButton(app, "editor-delete")
        confirmDelete(app)
        XCTAssertTrue(diagram.waitForNonExistence(timeout: 8), "The bar's Delete leaves the Mermaid diagram")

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
            XCTAssertTrue(around.waitForExistence(timeout: 5), "The menu of a divider in columns without text has no “Columns”")
            around.tap()
            let action = button(app, labels: labels)
            XCTAssertTrue(action.waitForExistence(timeout: 5), "“Columns” in the divider's menu lacks \(labels[0])")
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
        XCTAssertTrue(formulas.firstMatch.waitForExistence(timeout: 20), "The page doesn't load")
        func expect(_ count: Int, _ message: String) {
            let counted = XCTNSPredicateExpectation(predicate: NSPredicate(format: "count == %d", count), object: formulas)
            XCTAssertEqual(XCTWaiter().wait(for: [counted], timeout: 10), .completed, message)
        }
        let latex = element(app, "math-latex"), duplicate = app.buttons["math-duplicate"]
        // The callout's formula is the last one.
        formulas.firstMatch.tap()
        XCTAssertTrue(duplicate.waitForExistence(timeout: 8), "The formula's editor has no “Duplicate Equation”")
        snapshot(app, "124-editor")
        duplicate.tap()
        XCTAssertTrue(latex.waitForNonExistence(timeout: 5), "“Duplicate Equation” leaves the editor open")
        expect(3, "“Duplicate Equation” doesn't copy the formula")

        formulas.element(boundBy: 1).tap()
        XCTAssertTrue(latex.waitForExistence(timeout: 8), "A tap on the copy doesn't open its editor")
        latex.typeText("+1")
        XCTAssertFalse(duplicate.isEnabled, "“Duplicate Equation” would drop what was typed")
        app.buttons["math-apply"].tap()
        XCTAssertTrue(latex.waitForNonExistence(timeout: 5), "“Done” leaves the editor open")
        formulas.firstMatch.tap()
        let delete = app.buttons["math-delete"]
        XCTAssertTrue(delete.waitForExistence(timeout: 8), "The formula's editor has no “Delete Equation”")
        delete.tap()
        expect(2, "“Delete Equation” leaves the formula")

        let video = app.buttons.matching(NSPredicate(format: "label == 'YouTube'"))
        XCTAssertTrue(scrollTo(video.firstMatch, in: app), "The YouTube block isn't on the page")
        video.firstMatch.tap()
        XCTAssertTrue(element(app, "embed-menu").waitForExistence(timeout: 5), "A tap on the YouTube block shows no menu")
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
        XCTAssertTrue(box.waitForExistence(timeout: 8), "The formula's editor lacks the callout around it")
        latex.typeText("+1")
        XCTAssertFalse(box.isEnabled, "The callout's actions would drop what was typed")
        // Opened anew: after typed keys the keyboard folds away and comes back, under a tap that is on its way.
        button(app, labels: ["Cancel", "Abbrechen"]).tap()
        XCTAssertTrue(latex.waitForNonExistence(timeout: 5), "“Cancel” leaves the editor open")
        boxed.tap()
        XCTAssertTrue(box.waitForExistence(timeout: 8), "The formula's editor lacks the callout around it")
        waitForKeyboard(app)
        XCTAssertTrue(box.isEnabled, "The callout's actions are off with the formula as it is")
        box.tap()
        let deleteBox = button(app, labels: ["Delete callout", "Hinweis löschen"])
        XCTAssertTrue(deleteBox.waitForExistence(timeout: 5), "“Callout” in the formula's editor lacks Delete")
        snapshot(app, "124-callout")
        deleteBox.tap()
        XCTAssertTrue(latex.waitForNonExistence(timeout: 5), "“Delete callout” leaves the editor open")
        expect(1, "“Delete callout” in the formula's editor leaves the callout")
        let menus = app.buttons.matching(identifier: "synced-reference-menu")
        XCTAssertTrue(scrollTo(menus.firstMatch, in: app), "The synced blocks aren't on the page")
        XCTAssertEqual(menus.count, 2)
        menus.firstMatch.tap()
        let columns = button(app, labels: ["Columns", "Spalten"])
        XCTAssertTrue(columns.waitForExistence(timeout: 5), "The synced block's menu lacks the columns around it")
        columns.tap()
        let copyBox = button(app, labels: ["Duplicate columns", "Spalten duplizieren"])
        XCTAssertTrue(copyBox.waitForExistence(timeout: 5), "“Columns” in the synced block's menu lacks Duplicate")
        snapshot(app, "124-synced-menu")
        copyBox.tap()
        let doubled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "count == 4"), object: menus)
        XCTAssertEqual(XCTWaiter().wait(for: [doubled], timeout: 10), .completed, "“Duplicate columns” in the synced block's menu doesn't copy the columns")
        waitForSync(app)
    }

    /// "/" in a table cell puts the blocks a cell holds into it, as on the web: a formula after the line with text, the
    /// subpages in place of an empty line. A divider, which no cell holds, goes below the table. A block selected in the
    /// table's first row has its menu above the table's edge, which cuts off its cells. The script checks the cells and
    /// what follows the table ("Fixture: Zellenmenü", made anew each run by Tools/run-uitests.sh).
    func test125_SlashInATableCell() throws {
        let page = environment["DOCMOST_UITEST_CELL_PAGE"] ?? ""
        try XCTSkipIf(page.isEmpty, "No page for the slash menu in a table cell (Tools/run-uitests.sh)")
        let app = launchScriptPage(page)
        edit(app, blockContaining: "Zelle\(stamp)").typeText(" ")
        slash(app, "matheb", pick: "math-block")
        let latex = element(app, "math-latex")
        XCTAssertTrue(latex.waitForExistence(timeout: 5), "The formula's sheet doesn't open")
        latex.typeText("x^2")
        app.buttons["math-apply"].tap()
        _ = editorAfterSheet(app, closing: latex)
        let formula = app.descendants(matching: .any).matching(identifier: "math-block").firstMatch
        XCTAssertTrue(formula.waitForExistence(timeout: 8), "The formula isn't on the page")

        edit(app, blockContaining: "Liste\(stamp)").typeText("\n")
        Thread.sleep(forTimeInterval: 1.2)
        slash(app, "unterseit", pick: "subpages")
        _ = activeEditor(app, "No line after the subpages in the cell")
        Thread.sleep(forTimeInterval: 1.0)
        snapshot(app, "125-cells")
        slash(app, "trenn", pick: "block-divider")
        let divider = app.descendants(matching: .any).matching(identifier: "divider").firstMatch
        XCTAssertTrue(divider.waitForExistence(timeout: 8), "The divider isn't on the page")
        if app.textViews["active-editor"].exists { finishEditing(app) }
        let headings = app.staticTexts.matching(NSPredicate(format: "label IN %@", ["Subpages", "Unterseiten"]))
        XCTAssertTrue(scrollTo(headings.firstMatch, in: app), "The subpages in the cell are out of sight")
        headings.firstMatch.tap()
        let copy = app.buttons["subpages-duplicate"]
        XCTAssertTrue(copy.waitForExistence(timeout: 5), "A tap on the subpages in the cell shows no menu")
        snapshot(app, "125-menu")
        copy.tap()
        let doubled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "count == 2"), object: headings)
        XCTAssertEqual(XCTWaiter().wait(for: [doubled], timeout: 10), .completed, "The menu of the subpages in the first row can't be tapped")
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
        XCTAssertTrue(middle.waitForExistence(timeout: 20), "The page doesn't load")
        _ = edit(app, blockContaining: "Über den Blöcken")

        let dividers = app.descendants(matching: .any).matching(identifier: "divider")
        XCTAssertEqual(dividers.count, 1, "The divider isn't on the page")
        dividers.firstMatch.tap()
        let dividerMenu = element(app, "divider-menu")
        XCTAssertTrue(dividerMenu.waitForExistence(timeout: 5), "A tap on the divider shows no menu")
        XCTAssertTrue(app.textViews["active-editor"].waitForNonExistence(timeout: 5), "Editing goes on with the divider selected")
        snapshot(app, "121-divider-menu")
        app.buttons["divider-duplicate"].tap()
        let copied = XCTNSPredicateExpectation(predicate: NSPredicate(format: "count == 2"), object: dividers)
        XCTAssertEqual(XCTWaiter().wait(for: [copied], timeout: 10), .completed, "“Duplicate” doesn't copy the divider")
        // A tap in the space above the line selects the divider too, here 2 points below “Über den Blöcken” and 10
        // above the line: the line alone is hard to hit.
        _ = edit(app, blockContaining: "Mitte")
        XCTAssertTrue(dividerMenu.waitForNonExistence(timeout: 5), "Editing “Mitte” leaves the divider selected")
        let above = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Über den Blöcken'")).firstMatch
        let gap = CGVector(dx: above.frame.midX, dy: above.frame.maxY + 2)
        app.coordinate(withNormalizedOffset: .zero).withOffset(gap).tap()
        XCTAssertTrue(dividerMenu.waitForExistence(timeout: 5), "A tap just above the divider's line shows no menu")
        app.buttons["divider-delete"].tap()
        let deleted = XCTNSPredicateExpectation(predicate: NSPredicate(format: "count == 1"), object: dividers)
        XCTAssertEqual(XCTWaiter().wait(for: [deleted], timeout: 10), .completed, "“Delete” leaves the divider")

        let pageBreak = element(app, "page-break-line")
        XCTAssertTrue(pageBreak.exists, "The page break isn't on the page")
        pageBreak.tap()
        let removeBreak = app.buttons["page-break-delete"]
        XCTAssertTrue(removeBreak.waitForExistence(timeout: 5), "A tap on the page break shows no menu with “Delete”")
        removeBreak.tap()
        XCTAssertTrue(pageBreak.waitForNonExistence(timeout: 5), "“Delete” leaves the page break")

        let linkCard = element(app, "link-card")
        XCTAssertTrue(scrollTo(linkCard, in: app), "The link card isn't on the page")
        linkCard.tap()
        XCTAssertTrue(element(app, "link-card-menu").waitForExistence(timeout: 5), "A tap on the link card shows no menu")
        XCTAssertTrue(app.buttons["link-card-open"].exists, "The link card's menu has no “Open Link”")
        snapshot(app, "121-link-card-menu")
        app.buttons["link-card-delete"].tap()
        XCTAssertTrue(linkCard.waitForNonExistence(timeout: 5), "“Delete” leaves the link card")

        let integration = element(app, "integration-card")
        XCTAssertTrue(scrollTo(integration, in: app), "The integration card isn't on the page")
        integration.tap()
        XCTAssertTrue(element(app, "integration-card-menu").waitForExistence(timeout: 5), "A tap on the integration card shows no menu")
        XCTAssertTrue(app.buttons["integration-card-open"].exists && app.buttons["integration-card-mention"].exists,
                      "The integration card's menu has no “Open Link” or “Show as Mention”")
        app.buttons["integration-card-url"].tap()
        XCTAssertTrue(integration.waitForNonExistence(timeout: 8), "“Show as URL” leaves the card")
        let url = app.links.matching(NSPredicate(format: "label CONTAINS %@", "issues/\(stamp)")).firstMatch
        XCTAssertTrue(url.waitForExistence(timeout: 8), "The card doesn't turn into its link")

        // A tap beside the pages of a page list, on its heading.
        for (heading, kind) in [("Kinder\(stamp)", "subpages"), ("Etiketten\(stamp)", "pages-by-label")] {
            let list = app.staticTexts[heading]
            XCTAssertTrue(scrollTo(list, in: app), "The page list “\(heading)” isn't on the page")
            list.tap()
            let remove = app.buttons["\(kind)-delete"]
            XCTAssertTrue(remove.waitForExistence(timeout: 5), "A tap on the heading of “\(heading)” shows no menu with “Delete”")
            snapshot(app, "121-\(kind)-menu")
            remove.tap()
            XCTAssertTrue(list.waitForNonExistence(timeout: 5), "“Delete” leaves the page list “\(heading)”")
        }

        let folders = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Ordner\(stamp)"))
        XCTAssertTrue(scrollTo(folders.firstMatch, in: app), "The SharePoint folder isn't on the page")
        folders.firstMatch.tap()
        XCTAssertTrue(element(app, "microsoft-folder-menu").waitForExistence(timeout: 5), "A tap on the SharePoint folder shows no menu")
        XCTAssertTrue(app.buttons["microsoft-folder-open"].exists, "The SharePoint folder's menu has no “Open”")
        app.buttons["microsoft-folder-duplicate"].tap()
        let twoFolders = XCTNSPredicateExpectation(predicate: NSPredicate(format: "count == 2"), object: folders)
        XCTAssertEqual(XCTWaiter().wait(for: [twoFolders], timeout: 10), .completed, "“Duplicate” doesn't copy the SharePoint folder")
        let file = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Datei\(stamp)")).firstMatch
        XCTAssertTrue(scrollTo(file, in: app), "The SharePoint file isn't on the page")
        file.tap()
        let removeFile = app.buttons["microsoft-file-delete"]
        XCTAssertTrue(removeFile.waitForExistence(timeout: 5), "A tap on the SharePoint file shows no menu with “Delete”")
        removeFile.tap()
        XCTAssertTrue(file.waitForNonExistence(timeout: 5), "“Delete” leaves the SharePoint file")

        let database = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'base-embed-' AND identifier != 'base-embed-'")).firstMatch
        XCTAssertTrue(scrollTo(database, in: app), "The database isn't on the page")
        database.tap()
        XCTAssertTrue(element(app, "database-menu").waitForExistence(timeout: 5), "A tap on the database shows no menu")
        XCTAssertTrue(app.buttons["database-open"].exists, "The database's menu has no “Open”")
        snapshot(app, "121-database-menu")
        app.buttons["database-copy"].tap()
        // The toast is a button: with VoiceOver it stays until a double-tap dismisses it.
        let toast = app.buttons.matching(NSPredicate(format: "label IN %@", ["Link copied", "Link kopiert"])).firstMatch
        XCTAssertTrue(toast.waitForExistence(timeout: 5), "“Copy Link” says nothing")
        XCTAssertTrue(scrollTo(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Unter den Blöcken'")).firstMatch, in: app),
                      "The page's last line isn't there")
        snapshot(app, "121-done")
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
                XCTAssertTrue(button.waitForExistence(timeout: 8), "The cursor isn't in the new \(kind)")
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
                XCTAssertTrue(button.waitForNonExistence(timeout: 8), "“Delete table” leaves the table")
                editor = edit(app, blockContaining: "Vor\(kind)\(stamp)")
            }
            insert()
            tapToolbarButton(app, "editor-delete")
            XCTAssertTrue(labeled(app, question).waitForExistence(timeout: 5), "The trash doesn't say that it deletes the \(kind)")
            snapshot(app, "126-\(kind)-question")
            confirmDelete(app)
            XCTAssertTrue(app.textViews["active-editor"].waitForNonExistence(timeout: 8), "Editing goes on after the \(kind) is deleted")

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
            XCTAssertTrue(button.waitForNonExistence(timeout: 5), "Backspace leaves the empty \(kind)")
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
        XCTAssertTrue(app.buttons["editor-language"].waitForExistence(timeout: 5), "“``` ” didn't make a code block of the line")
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
        XCTAssertTrue(next.waitForExistence(timeout: 5), "No selection menu after a double tap on a word")
        next.tap()
        let format = app.buttons["Format"]
        XCTAssertTrue(format.waitForExistence(timeout: 5), "No “Format” in the selection menu")
        format.tap()
        // The system's entries have no identifier; the toolbar's Bold and the page's "…" ("More") have one.
        let bold = app.buttons.matching(NSPredicate(format: "identifier == '' AND label IN %@", ["Fett", "Bold"])).firstMatch
        XCTAssertTrue(bold.waitForExistence(timeout: 5), "“Format” doesn't offer bold")
        snapshot(app, "95-format")
        let more = app.buttons.matching(NSPredicate(format: "identifier == '' AND (label BEGINSWITH 'Mehr' OR label BEGINSWITH 'More')"))
        XCTAssertEqual(more.count, 0, "“Format” offers the system's formatting panel, whose fonts, sizes and colors aren't saved")
        // Closes the menu, and the editor with it.
        editor.tap()
        finishEditing(app)
    }

    /// An empty line shows the web's placeholder: the hint at "/" in a paragraph, "Heading 1" once "# " made a heading of
    /// it; the first letter takes it away.
    func test96_EmptyLineShowsPlaceholder() {
        let app = launchPage()
        var editor = appendParagraph(app)
        let placeholder = app.staticTexts["editor-placeholder"]
        XCTAssertTrue(placeholder.waitForExistence(timeout: 5), "No placeholder on the new empty line")
        XCTAssertTrue(placeholder.label.contains("/"), "The placeholder doesn't point at “/”: \(placeholder.label)")
        snapshot(app, "96-paragraph")
        editor.typeText("# ")
        Thread.sleep(forTimeInterval: 1.5)
        editor = activeEditor(app, "No editor in the heading “# ” made")
        XCTAssertTrue(placeholder.waitForExistence(timeout: 5), "No placeholder in the empty heading")
        XCTAssertTrue(["Überschrift 1", "Heading 1"].contains(placeholder.label), "Wrong placeholder in a heading: \(placeholder.label)")
        editor.typeText("Platzhalter\(stamp)")
        XCTAssertTrue(placeholder.waitForNonExistence(timeout: 3), "The placeholder stays over typed text")
        snapshot(app, "96-typed")
        finishEditing(app)
    }

    /// The toolbar aligns and indents a paragraph as the web's alignment menu and Tab do: the script checks that
    /// "Zentriert<stamp>" is centered and indented two steps.
    func test97_AlignAndIndentParagraph() {
        let app = launchPage()
        let editor = appendParagraph(app)
        editor.typeText("Zentriert\(stamp)")
        let alignment = app.buttons["editor-alignment"]
        XCTAssertTrue(alignment.waitForExistence(timeout: 5), "No “Alignment” in a paragraph's toolbar")
        // The formats come first: on an iPhone bold, italic and underline show without scrolling the toolbar.
        let bold = app.buttons["format-bold"], done = app.buttons["editor-done"]
        XCTAssertLessThan(app.buttons["format-underline"].frame.maxX, done.frame.minX, "Underline isn't on the toolbar's first screen")
        XCTAssertLessThan(bold.frame.minX, app.buttons["format-underline"].frame.minX)
        tapToolbarButton(app, "editor-alignment")
        let center = app.buttons["align-center"]
        XCTAssertTrue(center.waitForExistence(timeout: 5), "No “Align center” in the alignment row")
        center.tap()
        // The row goes back to the toolbar's main row once the paragraph has its new alignment.
        let indent = app.buttons["editor-block-indent"]
        XCTAssertTrue(indent.waitForExistence(timeout: 5), "No “Indent” in a paragraph's toolbar")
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
            XCTAssertTrue(swatch.waitForExistence(timeout: 5), "No “\(id)” in the color row")
            swatch.tap()
            XCTAssertTrue(app.buttons["format-bold"].waitForExistence(timeout: 5), "The color row stays after a pick")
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
        XCTAssertTrue(app.buttons["editor-indent"].waitForExistence(timeout: 5), "⌘⇧8 didn't make a list item of the line")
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
        XCTAssertTrue(indent.waitForExistence(timeout: 5), "Return in the empty nested item left the list")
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
            XCTAssertTrue(button.waitForExistence(timeout: 5), "The callout's row has no emoji button")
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

    /// "Show on Page" puts a comment's passage above the keyboard while a block is edited, as find puts its match: it
    /// went to the middle of the screen, behind the keyboard (November 16, 2026, on an iPhone). The passage is the last
    /// item of a long list, which lay below the screen's middle once the list was centered there.
    func test105_ShowOnPageAboveTheKeyboard() {
        let app = launchPage()
        _ = appendParagraph(app)
        slash(app, "bullet", pick: "block-bulletList")
        let editor = activeEditor(app, "No editor in the list")
        // Item by item: typed in one go, the Returns outran the text, which landed in the wrong items.
        for number in 1...8 {
            editor.typeText("Punkt\(number)\n")
            Thread.sleep(forTimeInterval: 0.5)
        }
        editor.typeText("Ziel\(stamp)")
        Thread.sleep(forTimeInterval: 1.0)
        // An inline comment on the last item's word, from the selection menu.
        editor.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 14, dy: 12)).doubleTap()
        let commentItem = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier != 'format-comment' AND label IN %@", ["Comment", "Kommentieren"])).firstMatch
        XCTAssertTrue(commentItem.waitForExistence(timeout: 5), "“Comment” missing from the selection menu")
        commentItem.tap()
        let inlineText = element(app, "inline-comment-text")
        XCTAssertTrue(inlineText.waitForExistence(timeout: 5), "Sheet for the inline comment doesn't open")
        let quote = app.staticTexts["inline-comment-quote"].label
        XCTAssertEqual(quote, "Ziel\(stamp)", "The comment isn't on the last item's word")
        inlineText.typeText("Gezeigt\(stamp)")
        app.buttons["inline-comment-send"].tap()
        XCTAssertTrue(inlineText.waitForNonExistence(timeout: 10), "Sheet doesn't close after sending")

        // Editing far above, with the keyboard up: the passage is out of sight.
        _ = edit(app, blockContaining: "Erster Absatz")
        waitForKeyboard(app)
        let marked = app.links.matching(NSPredicate(format: "label == %@", quote)).firstMatch
        XCTAssertFalse(marked.exists && marked.isHittable, "The passage is in sight before “Show on Page”")

        app.buttons["page-comments"].tap()
        let row = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'comment-'"))
            .containing(NSPredicate(format: "label == %@", "Gezeigt\(stamp)")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10), "The inline comment is missing from the comments")
        let showOnPage = row.buttons.matching(NSPredicate(format: "label IN %@", ["Show on Page", "Auf der Seite zeigen"])).firstMatch
        XCTAssertTrue(showOnPage.waitForExistence(timeout: 5), "The inline comment has no “Show on Page”")
        showOnPage.tap()
        XCTAssertTrue(element(app, "comments-composer").waitForNonExistence(timeout: 5), "“Show on Page” doesn't close the comments")
        // The editor keeps its block and gets the keyboard back. Once the page stays put, the passage lies between the
        // navigation bar and the keyboard's bar.
        _ = focusedEditor(app)
        waitForKeyboard(app)
        XCTAssertTrue(marked.waitForExistence(timeout: 5), "“Show on Page” doesn't bring the passage into sight")
        func inFreeArea(_ frame: CGRect) -> Bool {
            var bottom = app.windows.firstMatch.frame.maxY
            for blocker in [app.keyboards.firstMatch, app.buttons["editor-done"]] where blocker.exists {
                bottom = min(bottom, blocker.frame.minY)
            }
            return frame.minY >= app.navigationBars.firstMatch.frame.maxY && frame.maxY <= bottom
        }
        var settled = false
        let deadline = Date().addingTimeInterval(6)
        while !settled, Date() < deadline {
            let frame = marked.frame
            Thread.sleep(forTimeInterval: 0.3)
            settled = marked.frame == frame && app.keyboards.firstMatch.exists && inFreeArea(frame)
        }
        snapshot(app, "105-shown")
        XCTAssertTrue(settled, "“Show on Page” left the passage \(marked.frame) outside the free area")
        finishEditing(app)

        // The comment goes again: test33, after this one, finds its own comments where it expects them.
        app.buttons["page-comments"].tap()
        XCTAssertTrue(row.waitForExistence(timeout: 10), "The inline comment is missing from the comments")
        let menu = app.buttons["comment-menu-\(row.identifier.dropFirst("comment-".count))"]
        XCTAssertTrue(menu.waitForExistence(timeout: 5), "The inline comment has no menu")
        menu.tap()
        let delete = button(app, labels: ["Delete", "Löschen"])
        XCTAssertTrue(delete.waitForExistence(timeout: 5), "“Delete” missing from the comment menu")
        delete.tap()
        let confirm = button(app, labels: ["Delete", "Löschen"])
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "Delete confirmation missing")
        confirm.tap()
        XCTAssertTrue(row.waitForNonExistence(timeout: 10), "The inline comment stays")
        tapSheetBarButton(app.buttons["comments-done"], in: element(app, "comments-sheet"))
    }

    /// The page shows its engine as a web page WebKit counts as visible (`EngineHost`): the engine's page answers
    /// "visible" to `document.visibilityState`. Hidden, the engine still syncs in the simulator, which doesn't stop the
    /// processes WebKit suspends; on a device the page then said "Connecting" until the next edit. Read once the page
    /// has synced: not again after a sheet or the camera covered it. Changes nothing on the page.
    func test106_PageShowsTheEngineAsAVisiblePage() {
        let app = launch(openPage: true, extraEnvironment: ["DOCMOST_DEBUG_ENGINE_VISIBILITY": "1"])
        waitForSync(app)
        let probe = element(app, "engine-visibility")
        XCTAssertTrue(probe.waitForExistence(timeout: 10), "The page doesn't say how visible its engine is")
        let visible = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "visible"), object: probe)
        if XCTWaiter().wait(for: [visible], timeout: 10) != .completed {
            XCTFail("WebKit counts the engine's page as “\(probe.label)”, not as visible: the page view doesn't show it")
        }
    }

    /// Find goes to a match in a block that isn't built yet: the page jumps to the match's top-level block, which
    /// builds it, and then centers the match itself. Here the top-level block is a list of 40 items, far longer than
    /// the screen, and the match its last item: where only the jump arrives, the page shows the list's middle and the
    /// match lies below the keyboard. "Fixture: Tiefer Treffer" (`Tools/run-uitests.sh`) has one "Q", so every key of
    /// the query has the same match, and no scroll to another is on its way when the page jumps (test45 has that).
    /// Changes nothing on the page.
    func test107_FindCentersAMatchDeepInALongList() {
        findTheLongListsLastItem(openFixture("Fixture: Tiefer Treffer"), shot: "107-find-deep-in-a-list")
    }

    /// The same search with the page's first jump to the list not made (`DOCMOST_DEBUG_LOSE_FIND_JUMP`), as when the
    /// page loses it: a jump asked for while an animated scroll was on its way left the page at its top in about one
    /// search in 16 typed at a key per frame, with "1 of 1" in the bar (test45, November 19, 2026). The page asks
    /// again half a second later. Changes nothing on the page.
    func test108_FindAsksAgainForABlockThatWasntBuilt() {
        findTheLongListsLastItem(openFixture("Fixture: Tiefer Treffer", extraEnvironment: ["DOCMOST_DEBUG_LOSE_FIND_JUMP": "1"]),
                                 shot: "108-find-after-a-lost-jump")
    }

    private func findTheLongListsLastItem(_ app: XCUIApplication, shot: String) {
        app.buttons["page-more"].tap()
        let item = button(app, labels: ["Find on Page", "Auf der Seite suchen"])
        XCTAssertTrue(item.waitForExistence(timeout: 5), "“Find on Page” missing from the menu")
        item.tap()
        let field = app.textFields["page-find-field"]
        XCTAssertTrue(field.waitForExistence(timeout: 5), "Find bar doesn't appear")
        field.typeText("Qwert")
        let count = app.staticTexts["page-find-count"]
        XCTAssertTrue(waitForLabel(count, matching: "^1 (von|of) 1$"), "“Qwert” isn't found once in the list: \(count.label)")
        let match = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Qwertpunkt")).firstMatch
        XCTAssertTrue(match.waitForExistence(timeout: 5), "The list's last item isn't built: the page didn't go to the list")
        // Once the page and the bar stay put: between the navigation bar and the find bar.
        let top = app.navigationBars.firstMatch.frame.maxY - 1
        var inSight = false
        let deadline = Date().addingTimeInterval(6)
        while Date() < deadline, !inSight {
            waitForKeyboard(app)
            let before = match.frame, bar = field.frame
            Thread.sleep(forTimeInterval: 0.3)
            inSight = match.frame == before && field.frame == bar && before.minY >= top && before.maxY <= bar.minY
        }
        snapshot(app, shot)
        XCTAssertTrue(inSight, "The match \(match.frame) isn't between the navigation bar (\(top)) and the find bar \(field.frame): the page went to the list, not to the match")
        app.buttons["page-find-done"].tap()
    }

    /// Backspace as on the web, with the keyboard staying up: in an empty code block it makes a paragraph of it, and at
    /// the start of a list's first item it takes the line out of the list, with its text. Both used to do nothing. The
    /// script checks that "Text<stamp>" and "Raus<stamp>" are paragraphs of the page.
    func test90_BackspaceLeavesCodeAndList() {
        let app = launchPage()
        _ = appendParagraph(app)
        slash(app, "code", pick: "block-codeBlock")
        XCTAssertTrue(app.buttons["editor-language"].waitForExistence(timeout: 8), "No code block")
        var editor = activeEditor(app, "No editor in the code block")
        Thread.sleep(forTimeInterval: 1.2)
        var hides = keyboardHides(app)
        editor.typeText(XCUIKeyboardKey.delete.rawValue)
        XCTAssertTrue(app.buttons["editor-language"].waitForNonExistence(timeout: 5), "Backspace leaves the empty code block a code block")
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
        XCTAssertTrue(title.waitForExistence(timeout: 5), "Toggle title missing")
        // The chevron in the title's row (toggles of other tests may be on the page too).
        let row = title.frame.midY
        guard let chevron = app.buttons.matching(NSPredicate(format: "label IN %@", ["Collapse", "Einklappen"])).allElementsBoundByIndex
            .min(by: { abs($0.frame.midY - row) < abs($1.frame.midY - row) })
        else { return XCTFail("Collapse button missing") }
        chevron.tap()
        XCTAssertTrue(editor.waitForNonExistence(timeout: 5), "Editor stays after collapsing")
        let line = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Versteckt\(stamp)")).firstMatch
        XCTAssertTrue(line.waitForNonExistence(timeout: 5), "Content still shown after collapsing")
        XCTAssertTrue(app.buttons["page-add-block"].waitForExistence(timeout: 5), "Line stays active after collapsing")
        snapshot(app, "45-toggle-collapsed")

        app.buttons["page-more"].tap()
        let findItem = button(app, labels: ["Find on Page", "Auf der Seite suchen"])
        XCTAssertTrue(findItem.waitForExistence(timeout: 5), "“Find on Page” missing from the menu")
        findItem.tap()
        let field = app.textFields["page-find-field"]
        XCTAssertTrue(field.waitForExistence(timeout: 5), "Find bar doesn't appear")
        field.typeText("Versteckt\(stamp)")
        XCTAssertTrue(waitForLabel(app.staticTexts["page-find-count"], matching: "^1 (von|of) 1$"), "No match in the collapsed toggle")
        XCTAssertTrue(line.waitForExistence(timeout: 5), "The match in the collapsed toggle doesn't show")
        snapshot(app, "45-found-in-collapsed")
        app.buttons["page-find-done"].tap()
        XCTAssertTrue(line.waitForNonExistence(timeout: 5), "The toggle's content still shows after the search")
    }

    /// Embed via "/iframe": "Open" in its menu, which a tap shows (test120), opens Safari; after closing Safari, the first
    /// tap on a paragraph starts editing.
    func test46_EditAfterOpeningEmbed() {
        let app = launchPage()
        _ = appendParagraph(app)
        slash(app, "iframe", pick: "embed-iframe")
        let link = app.textFields["embed-link"]
        XCTAssertTrue(link.waitForExistence(timeout: 5), "Embed link sheet doesn't open")
        link.typeText("https://example.com/embed")
        app.buttons["embed-apply"].tap()
        editorAfterSheet(app, closing: link).typeText("NachEinbettung\(stamp)")
        finishEditing(app)
        let card = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'example.com'")).firstMatch
        XCTAssertTrue(scrollTo(card, in: app), "Embed card missing")
        card.tap()
        let open = app.buttons["embed-open"]
        XCTAssertTrue(open.waitForExistence(timeout: 5), "A tap on the embed shows no menu with “Open”")
        open.tap()
        let close = browserCloseButton(app)
        let opened = close.waitForExistence(timeout: 10)
        snapshot(app, "46-safari")
        XCTAssertTrue(opened, "“Open” in the embed's menu doesn't open Safari")
        close.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 5), "Safari doesn't close")
        _ = edit(app, blockContaining: "NachEinbettung\(stamp)")
        snapshot(app, "46-editing")
        finishEditing(app)
    }

    /// Presentation mode as on the web (Docmost 0.97, here on every server): a title slide, then the page's blocks; a
    /// table ends its slide, so "Nach der Tabelle." begins the next. The bar, a swipe and the arrow keys move between
    /// slides; ✕ ends it. (Escape too, but XCUITest's Escape key never reaches an iOS app.)
    func test76_PresentationMode() {
        let app = launchPage()
        app.buttons["page-more"].tap()
        let item = button(app, labels: ["Presentation Mode", "Präsentationsmodus"])
        XCTAssertTrue(item.waitForExistence(timeout: 5), "“Presentation Mode” missing from the menu")
        item.tap()
        let counter = app.staticTexts["presentation-counter"]
        XCTAssertTrue(counter.waitForExistence(timeout: 5), "The presentation doesn't open")
        snapshot(app, "76-title")
        let titleSlide = app.staticTexts["presentation-title"]
        XCTAssertTrue(titleSlide.isHittable && titleSlide.label == "Editor-Test", "The first slide doesn't show the page title: “\(titleSlide.label)”")
        // "Slide 2 of 5", "Folie 2 von 5".
        func slide() -> (number: Int, total: Int) {
            let numbers = counter.label.split(separator: " ").compactMap { Int($0) }
            return numbers.count == 2 ? (numbers[0], numbers[1]) : (0, 0)
        }
        func showsSlide(_ number: Int) -> Bool {
            let shown = NSPredicate { _, _ in slide().number == number }
            return XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: shown, object: nil)], timeout: 5) == .completed
        }
        XCTAssertEqual(slide().number, 1, "The presentation doesn't begin with the title: \(counter.label)")
        let total = slide().total
        XCTAssertGreaterThanOrEqual(total, 3, "The page doesn't make at least two slides: \(counter.label)")

        app.buttons["presentation-next"].tap()
        XCTAssertTrue(showsSlide(2), "“Next Slide” doesn't move on: \(counter.label)")
        snapshot(app, "76-slide-2")
        app.swipeLeft()
        XCTAssertTrue(showsSlide(3), "Swiping doesn't move on: \(counter.label)")
        snapshot(app, "76-slide-3")
        app.swipeRight()
        XCTAssertTrue(showsSlide(2), "Swiping back doesn't go back: \(counter.label)")
        app.typeKey(.rightArrow, modifierFlags: [])
        XCTAssertTrue(showsSlide(3), "The right arrow key doesn't move on: \(counter.label)")
        app.typeKey(.leftArrow, modifierFlags: [])
        XCTAssertTrue(showsSlide(2), "The left arrow key doesn't go back: \(counter.label)")

        // On an iPad the laser pointer's layer, which hides the system's pointer, takes only the pointer's hovering: the
        // bar and swiping still work while it is on.
        let laser = app.descendants(matching: .any)["presentation-laser-pointer"].firstMatch
        if laser.exists {
            laser.tap()
            app.buttons["presentation-next"].tap()
            XCTAssertTrue(showsSlide(3), "With the laser pointer on, “Next Slide” doesn't move on: \(counter.label)")
            app.swipeRight()
            XCTAssertTrue(showsSlide(2), "With the laser pointer on, swiping doesn't go back: \(counter.label)")
            laser.tap()
        }

        // The table's slide ends with it: the paragraph after it begins the next one, without the table. (test52 types
        // at the paragraph's start.)
        let after = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Nach der Tabelle.")).firstMatch
        for _ in 0..<total where !after.isHittable {
            app.buttons["presentation-next"].tap()
            Thread.sleep(forTimeInterval: 0.5)
        }
        XCTAssertTrue(after.isHittable, "No slide shows “Nach der Tabelle.”")
        snapshot(app, "76-after-table")
        XCTAssertFalse(app.staticTexts["Kopf A"].firstMatch.isHittable, "The table and the paragraph after it share a slide")

        app.buttons["presentation-close"].tap()
        XCTAssertTrue(counter.waitForNonExistence(timeout: 5), "✕ doesn't end the presentation")
        XCTAssertTrue(element(app, "page-title").isHittable, "The page isn't back after the presentation")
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
        XCTAssertTrue(space.waitForExistence(timeout: 5), "No space key on the keyboard")
        waitForKeyboard(app)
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
        XCTAssertTrue(space.waitForExistence(timeout: 5), "No space key on the keyboard")
        waitForKeyboard(app)
        space.tap()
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

    /// The page's files, as the web lists them (Docmost 0.96): the script uploads "Anhang<stamp>.txt" to the test page;
    /// the list finds it by name and opens it in Quick Look. From Docmost 0.97 on a space admin deletes it with a swipe
    /// and the server check expects it gone; 0.96 can't delete files, so the swipe offers nothing.
    func test77_PageAttachments() {
        let app = launchPage()
        app.buttons["page-more"].tap()
        let item = button(app, labels: ["Attachments", "Anhänge"])
        XCTAssertTrue(item.waitForExistence(timeout: 5), "“Attachments” missing from the menu")
        item.tap()
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 10), "The attachments list doesn't open")
        search.tap()
        search.typeText("Anhang\(stamp)")
        let file = app.staticTexts["Anhang\(stamp).txt"]
        XCTAssertTrue(file.waitForExistence(timeout: 10), "The uploaded file isn't listed")
        snapshot(app, "77-attachments")

        file.tap()
        let content = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@",
                                                                             "UI-Test \(stamp)", "UI-Test \(stamp)")).firstMatch
        XCTAssertTrue(content.waitForExistence(timeout: 10), "Quick Look doesn't show the file")
        snapshot(app, "77-quick-look")
        // Quick Look closes with an ✕ ("Close"); it had "Done" only before iOS 26.
        button(app, labels: ["Close", "Schließen"]).tap()
        XCTAssertTrue(content.waitForNonExistence(timeout: 5), "Quick Look doesn't close")

        file.swipeLeft()
        let deleteLabels = ["Delete", "Löschen"]
        let swipeDelete = app.buttons.matching(NSPredicate(format: "label IN %@", deleteLabels)).firstMatch
        guard serverHasDocmost097 else {
            XCTAssertFalse(swipeDelete.waitForExistence(timeout: 3), "Swiping offers “Delete”, which Docmost 0.96 can't do")
            return
        }
        XCTAssertTrue(swipeDelete.waitForExistence(timeout: 5), "Swiping shows no “Delete”")
        swipeDelete.tap()
        let confirm = app.popovers.firstMatch.buttons.matching(NSPredicate(format: "label IN %@", deleteLabels)).firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "Deleting asks nothing")
        confirm.tap()
        XCTAssertTrue(file.waitForNonExistence(timeout: 10), "The deleted file stays in the list")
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
        XCTAssertTrue(fullScreen.waitForExistence(timeout: 10), "The PDF doesn't open full screen")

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
        XCTAssertTrue(fullScreen.waitForNonExistence(timeout: 5), "The PDF full screen doesn't close")
        let theirs = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
        XCTAssertTrue(theirs.waitForExistence(timeout: 10), "The colleague's block isn't on the page")
    }

    // MARK: - Docmost 0.98 (`PORT=3002 Tools/run-uitests.sh`; skipped on older servers)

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
        XCTAssertTrue(element(app, "date-picker").waitForExistence(timeout: 5), "Tapping the date doesn't open its sheet")
        snapshot(app, "109-date-sheet")
        button(app, labels: ["Remove Date", "Datum entfernen"]).tap()
        XCTAssertTrue(element(app, "date-picker").waitForNonExistence(timeout: 5), "The sheet stays open")
        Thread.sleep(forTimeInterval: 1.0)
    }

    /// Covers: "Add Cover" above the title puts a gradient on the test page as a band; "Change Cover" picks red from the
    /// gallery, which a color can't be repositioned; the bin removes the cover, and "Add Cover" is back. The test page
    /// ends without a cover, as it began.
    func test111_PageCover() throws {
        try requireDocmost098()
        let app = launchPage()
        let add = element(app, "page-add-cover")
        XCTAssertTrue(add.waitForExistence(timeout: 10), "No “Add Cover” above the title")
        add.tap()
        let band = element(app, "page-cover")
        XCTAssertTrue(band.waitForExistence(timeout: 10), "“Add Cover” shows no cover")
        XCTAssertTrue(add.waitForNonExistence(timeout: 10), "“Add Cover” stays beside the cover")
        snapshot(app, "111-gradient")

        app.buttons["page-change-cover"].tap()
        let red = app.buttons["cover-preset-color-red"]
        XCTAssertTrue(red.waitForExistence(timeout: 5), "“Change Cover” shows no gallery")
        red.tap()
        XCTAssertTrue(red.wait(for: \.isSelected, toEqual: true, timeout: 10), "Red isn't marked as the cover")
        snapshot(app, "111-gallery")
        app.buttons["cover-picker-done"].tap()
        XCTAssertTrue(red.waitForNonExistence(timeout: 5), "The gallery stays open")
        XCTAssertFalse(app.buttons["page-reposition-cover"].exists, "A color offers “Reposition”")

        app.buttons["page-remove-cover"].tap()
        XCTAssertTrue(band.waitForNonExistence(timeout: 10), "The cover stays after removing it")
        XCTAssertTrue(add.waitForExistence(timeout: 10), "“Add Cover” doesn't come back")
    }

    // MARK: - Docmost 0.98.1 (`PORT=3003 Tools/run-uitests.sh`; skipped on older servers)

    /// A table that shows its columns in another order than its rows hold their cells, and footnotes shown in another
    /// order than the section holds them, as Docmost 0.98.1's block edits leave a page ("Fixture: Spaltenreihenfolge",
    /// made anew each run by Tools/run-uitests.sh). The app shows the columns as the web does, 3, 1, 2, and the footnotes
    /// in the order of their references, B before A, and edits the page: text at the end of "Zelle eins", and a row
    /// below it, typed into under "Spalte 1". The script checks that the server reads both there, the order kept.
    func test113_ColumnOrderOfDocmost0981() throws {
        let page = environment["DOCMOST_UITEST_ORDER_PAGE"] ?? ""
        try XCTSkipIf(page.isEmpty, "No page with a column order (Docmost 0.98.1, Tools/run-uitests.sh)")
        let app = launchScriptPage(page)
        func label(_ text: String) -> XCUIElement {
            app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
        }
        let headers = ["Spalte 3", "Spalte 1", "Spalte 2"].map(label)
        for (header, text) in zip(headers, ["Spalte 3", "Spalte 1", "Spalte 2"]) {
            XCTAssertTrue(header.waitForExistence(timeout: 10), "The table shows no “\(text)”")
        }
        let lefts = headers.map(\.frame.minX)
        XCTAssertTrue(zip(lefts, lefts.dropFirst()).allSatisfy { $0 < $1 }, "The columns don't show in the order 3, 1, 2: \(lefts)")
        let notes = [label("Fußnote B"), label("Fußnote A")]
        XCTAssertTrue(scrollTo(notes[1], in: app), "The footnotes don't show")
        XCTAssertLessThan(notes[0].frame.minY, notes[1].frame.minY, "Footnote B doesn't show before footnote A")
        snapshot(app, "113-order")

        // Read-only, as before the engine read the order, the cell wouldn't take the tap.
        let editor = edit(app, blockContaining: "Zelle eins")
        editor.typeText(" neu\(stamp)")
        Thread.sleep(forTimeInterval: 0.6)
        tapToolbarButton(app, "editor-table")
        tapToolbarButton(app, "table-insert-row-below")
        Thread.sleep(forTimeInterval: 0.6)
        activeEditor(app, timeout: 10, "The new row doesn't become editable").typeText("Neu\(stamp)")
        snapshot(app, "113-new-row")
        finishEditing(app)
    }

    // MARK: - Docmost 0.97 (`PORT=3001 Tools/run-uitests.sh`; skipped on older servers)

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
        XCTAssertTrue(text.waitForExistence(timeout: 5), "The first tab doesn't show its text")

        let add = app.buttons["tabs-add"]
        XCTAssertTrue(scrollTo(add, in: app), "The tabs' “+” is missing")
        add.tap()
        let name = app.alerts.textFields.firstMatch
        XCTAssertTrue(name.waitForExistence(timeout: 8), "Adding a tab doesn't ask for its name")
        if (name.value(forKey: "hasKeyboardFocus") as? Bool) != true { name.tap() }
        // The field holds the web's name "Tab 3".
        name.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 8) + "Dritter\(stamp)")
        let rename = app.alerts.buttons.matching(NSPredicate(format: "label IN %@", ["Rename", "Umbenennen"])).firstMatch
        rename.tap()
        // After the typed keys iOS brings the on-screen keyboard back and the alert moves up with it; a tap during that
        // move misses "Rename".
        if !app.alerts.firstMatch.waitForNonExistence(timeout: 3) { rename.tap() }
        let third = app.buttons["tab-Dritter\(stamp)"]
        XCTAssertTrue(third.waitForExistence(timeout: 8), "The renamed tab doesn't show")
        XCTAssertTrue(third.isSelected, "The new tab isn't the one shown")
        XCTAssertFalse(text.exists, "The first tab's text shows in the new tab")

        third.press(forDuration: 1.0)
        let moveLeft = button(app, labels: ["Move Left", "Nach links verschieben"])
        XCTAssertTrue(moveLeft.waitForExistence(timeout: 5), "“Move Left” is missing from the tab menu")
        moveLeft.tap()
        let first = app.buttons["tab-Tab 1"], second = app.buttons["tab-Tab 2"]
        let order = NSPredicate { _, _ in first.frame.minX < third.frame.minX && third.frame.minX < second.frame.minX }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: order, object: nil)], timeout: 8), .completed,
                       "“Move Left” doesn't put the tab between “Tab 1” and “Tab 2”")

        add.tap()
        let cancel = app.alerts.buttons.matching(NSPredicate(format: "label IN %@", ["Cancel", "Abbrechen"])).firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 8), "Adding a tab doesn't ask for its name")
        cancel.tap()
        let fourth = app.buttons["tab-Tab 4"]
        XCTAssertTrue(fourth.waitForExistence(timeout: 8), "The added tab “Tab 4” doesn't show")
        fourth.press(forDuration: 1.0)
        let delete = button(app, labels: ["Delete Tab", "Tab löschen"])
        XCTAssertTrue(delete.waitForExistence(timeout: 5), "“Delete Tab” is missing from the tab menu")
        delete.tap()
        XCTAssertTrue(fourth.waitForNonExistence(timeout: 8), "The deleted tab remains")

        // Undo takes back an added tab. The ids for the new tab came in a transaction kept from the history, which took
        // the insert with it: Undo reverted the change before, here the deletion, and the tab stayed.
        add.tap()
        XCTAssertTrue(cancel.waitForExistence(timeout: 8), "Adding a tab doesn't ask for its name")
        cancel.tap()
        XCTAssertTrue(fourth.waitForExistence(timeout: 8), "The added tab “Tab 4” doesn't show")
        first.tap()
        XCTAssertTrue(text.waitForExistence(timeout: 5), "The first tab doesn't show its text again")
        _ = edit(app, blockContaining: "Reiter\(stamp)")
        tapToolbarButton(app, "editor-undo")
        XCTAssertTrue(fourth.waitForNonExistence(timeout: 8), "Undo doesn't take back the added tab")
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
        XCTAssertTrue(titles.waitForExistence(timeout: 5), "“A–Z” is missing from the sort menu")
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

    /// A comment's link: "Copy Link" copies the page's web address with `?commentId=`; opened from outside
    /// (`diderot://open?url=…`), it shows the page with the comments at that thread.
    func test71_CommentLink() throws {
        try requireDocmost097()
        let app = launchPage()
        app.buttons["page-comments"].tap()
        let composer = element(app, "comments-composer")
        XCTAssertTrue(composer.waitForExistence(timeout: 10), "Comments sheet doesn't open")
        // Test-Kollegin's reply (seed-notifications.py).
        let reply = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'comment-'"))
            .containing(NSPredicate(format: "label == 'Nachtrag der Kollegin'")).firstMatch
        XCTAssertTrue(reply.waitForExistence(timeout: 10), "Test-Kollegin's reply is missing")
        let replyId = String(reply.identifier.dropFirst("comment-".count))
        app.buttons["comment-menu-\(replyId)"].tap()
        let copy = button(app, labels: ["Copy Link", "Link kopieren"])
        XCTAssertTrue(copy.waitForExistence(timeout: 5), "“Copy Link” is missing from the comment menu")
        copy.tap()

        // The link, pasted into the composer (and not sent).
        composer.tap()
        composer.tap()
        let paste = labeled(app, ["Paste", "Einsetzen"])
        XCTAssertTrue(paste.waitForExistence(timeout: 5), "No “Paste” in the composer")
        paste.tap()
        let copied = NSPredicate { _, _ in (composer.value as? String)?.contains("commentId=\(replyId)") == true }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: copied, object: nil)], timeout: 5), .completed,
                       "The copied link is “\(composer.value ?? "")”")
        let link = (composer.value as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertTrue(link.contains("/p/"), "The copied link isn't a page's web address: \(link)")
        tapSheetBarButton(app.buttons["comments-done"], in: element(app, "comments-sheet"))
        XCTAssertTrue(composer.waitForNonExistence(timeout: 5), "The comments don't close")
        backButton(app).tap()
        XCTAssertTrue(app.buttons["page-comments"].waitForNonExistence(timeout: 5), "The page doesn't close")

        var deepLink = URLComponents()
        deepLink.scheme = "diderot"
        deepLink.host = "open"
        deepLink.queryItems = [URLQueryItem(name: "url", value: link)]
        openAsLink(try XCTUnwrap(deepLink.url), in: app)
        XCTAssertTrue(composer.waitForExistence(timeout: 20), "The comment link doesn't open the comments")
        XCTAssertTrue(reply.waitForExistence(timeout: 10), "The comments don't show the linked thread")
        snapshot(app, "71-comment-link")
        tapSheetBarButton(app.buttons["comments-done"], in: element(app, "comments-sheet"))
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
        XCTAssertTrue(card.waitForExistence(timeout: 8), "Pasting a GitHub link doesn't ask how to show it")
        XCTAssertTrue(button(app, labels: ["Mention", "Erwähnung"]).exists, "“Mention” is missing from “Paste As”")
        XCTAssertTrue(button(app, labels: ["URL"]).exists, "“URL” is missing from “Paste As”")
        snapshot(app, "72-paste-as")
        card.tap()
        let connect = app.buttons["integration-connect"]
        XCTAssertTrue(connect.waitForExistence(timeout: 15), "The card doesn't offer to connect a GitHub account")
        if app.textViews["active-editor"].exists { finishEditing(app) }
        XCTAssertTrue(scrollTo(connect, in: app), "The card's “Connect” is out of reach")
        snapshot(app, "72-card")
        connect.tap()
        let done = app.buttons["integration-connect-done"]
        XCTAssertTrue(done.waitForExistence(timeout: 10), "“Connect” doesn't open the web's settings")
        // The web's dialog "Connect GitHub to Docmost" (its language may differ) hides the page behind it from VoiceOver.
        let settings = app.webViews.staticTexts.matching(NSPredicate(format: "label CONTAINS 'GitHub' AND label CONTAINS 'Docmost'")).firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 20), "The web's connection settings don't load")
        snapshot(app, "72-connect")
        done.tap()
        XCTAssertTrue(done.waitForNonExistence(timeout: 5), "The settings don't close")

        paste(into: appendParagraph(app), in: app)
        let mention = button(app, labels: ["Mention", "Erwähnung"])
        XCTAssertTrue(mention.waitForExistence(timeout: 8), "The second paste doesn't ask how to show the link")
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
        XCTAssertTrue(asLink.waitForExistence(timeout: 5), "Tapping the mention doesn't offer “Show as URL”")
        asLink.tap()
        let plain = app.links.matching(NSPredicate(format: "label == %@", link)).firstMatch
        XCTAssertTrue(plain.waitForExistence(timeout: 8), "The mention doesn't turn into the link")
        snapshot(app, "72-link")
    }

    /// Pastes the clipboard at the cursor: tapping the cursor shows the edit menu; otherwise ⌘V.
    private func paste(into editor: XCUIElement, in app: XCUIApplication) {
        editor.tap()
        let paste = labeled(app, ["Paste", "Einsetzen"])
        if paste.waitForExistence(timeout: 3) {
            paste.tap()
        } else {
            editor.typeKey("v", modifierFlags: .command)
        }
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

    /// Waits until the label matches the regular expression.
    private func waitForLabel(_ element: XCUIElement, matching pattern: String, timeout: TimeInterval = 5) -> Bool {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label MATCHES %@", pattern), object: element)
        return XCTWaiter.wait(for: [expectation], timeout: timeout) == .completed
    }
}
