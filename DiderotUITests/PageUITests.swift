import XCTest

/// The page around its text: the tree, search, comments, links, history, templates, cover, files and notes.
@MainActor final class PageUITests: EditorTestCase {
    /// Opens a fixture page (Tools/seed-fixtures.py) through the space's search.
    private func openFixture(_ title: String, extraEnvironment: [String: String] = [:]) -> XCUIApplication {
        let app = launch(openPage: false, extraEnvironment: extraEnvironment)
        let slug = environment["DOCMOST_UITEST_SPACE_SLUG"] ?? "demo"
        let space = app.buttons["space-\(slug)"]
        XCTAssertTrue(space.appears(within: 30), "Space card “\(slug)” not on the home screen")
        space.tap()
        let search = app.textFields["space-search"]
        XCTAssertTrue(search.appears(within: 20), "Search field in the space not found")
        search.tap()
        search.typeText(title)
        let result = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'search-result-' AND label CONTAINS %@", title)).firstMatch
        XCTAssertTrue(result.appears(within: 20), "“\(title)” missing (Tools/seed-fixtures.py)")
        result.tap()
        waitForSync(app)
        return app
    }

    /// New page via the space's "+" beside "Hierarchy | Recent": opens in the editor, title focused; then types into
    /// its first block, sets the icon via the emoji keyboard and moves the page to the trash.
    func test6_CreatePageFromSpace() {
        let app = launch(openPage: false)
        let slug = environment["DOCMOST_UITEST_SPACE_SLUG"] ?? "demo"
        let space = app.buttons["space-\(slug)"]
        XCTAssertTrue(space.appears(within: 30), "Space card missing")
        space.tap()
        let plus = app.buttons["space-new-page"]
        XCTAssertTrue(plus.appears(within: 20), "“+” missing")
        plus.tap()
        let title = element(app, "page-title")
        XCTAssertTrue(title.appears(within: 20), "New page doesn't open in the editor")
        snapshot(app, "6-new-page")
        Thread.sleep(forTimeInterval: 0.8)
        let pageTitle = "Neue Seite \(stamp)"
        app.typeText(pageTitle + "\n")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", pageTitle)).firstMatch.appears(within: 10)
            || app.navigationBars[pageTitle].appears(within: 5), "Title wasn't applied")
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
        XCTAssertTrue(icon.appears(within: 10), "Icon button missing")
        icon.tap()
        let emojiField = app.textFields["emoji-field"].firstMatch
        XCTAssertTrue(emojiField.appears(within: 5), "Emoji field missing")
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
        if !trash.appears(within: 4) {
            app.buttons["page-more"].tap()
        }
        XCTAssertTrue(trash.appears(within: 5), "Trash menu item missing")
        trash.tap()
        assertPopover(app, at: moreFrame)
        let confirm = button(app, labels: ["Move to Trash", "In den Papierkorb", "In den Papierkorb verschieben"])
        XCTAssertTrue(confirm.appears(within: 5), "Confirmation missing")
        confirm.tap()
        // The banner's own text: the "Moved to trash" toast would satisfy a looser match.
        let banner = app.staticTexts.matching(NSPredicate(format: "label IN %@", ["This page is in the trash.", "Diese Seite liegt im Papierkorb."])).firstMatch
        XCTAssertTrue(banner.appears(within: 15), "Trash banner missing")

        // Delete it permanently from the space's trash, so runs leave no pages behind; that confirmation shows at the
        // swiped row.
        backButton(app).tap()
        let spaceTrash = app.buttons["space-trash"]
        XCTAssertTrue(spaceTrash.appears(within: 10), "Space trash button missing")
        spaceTrash.tap()
        let row = app.cells.containing(NSPredicate(format: "label == %@", pageTitle)).firstMatch
        XCTAssertTrue(row.appears(within: 15), "Page missing from the space's trash")
        let rowFrame = row.frame
        row.swipeLeft()
        let deleteLabels = ["Delete Permanently", "Endgültig löschen"]
        let delete = button(app, labels: deleteLabels)
        XCTAssertTrue(delete.appears(within: 5), "Swipe shows no “Delete Permanently”")
        delete.tap()
        assertPopover(app, at: rowFrame)
        app.popovers.firstMatch.buttons.matching(NSPredicate(format: "label IN %@", deleteLabels)).firstMatch.tap()
        XCTAssertTrue(row.goes(within: 10), "Page still in the trash after deleting it permanently")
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
        XCTAssertTrue(space.appears(within: 30), "Space card missing")
        space.tap()
        let plus = app.buttons["space-new-page"]
        XCTAssertTrue(plus.appears(within: 20), "“+” missing")
        plus.press(forDuration: 1.2)
        let fromTemplate = button(app, labels: ["New Page from Template", "Neue Seite aus Vorlage"])
        XCTAssertTrue(fromTemplate.appears(within: 5), "Holding “+” offers no template")
        fromTemplate.tap()
        let spaceTemplate = app.staticTexts["Vorlage\(stamp) Bereich"]
        XCTAssertTrue(spaceTemplate.appears(within: 10), "“This Space” doesn't list the space's template")
        XCTAssertFalse(app.staticTexts["Vorlage\(stamp) Global"].exists, "“This Space” lists the global template")
        snapshot(app, "78-picker")
        // Other templates can put this run's below the list's bottom, where a tap misses it.
        XCTAssertTrue(scrollTo(spaceTemplate, in: app), "The space's template doesn't come into view")
        spaceTemplate.tap()
        XCTAssertTrue(app.staticTexts["Agenda\(stamp)"].appears(within: 10), "The preview doesn't show the content")
        app.buttons["template-use"].tap()
        let title = element(app, "page-title")
        XCTAssertTrue(title.appears(within: 20), "The page from the template doesn't open")
        XCTAssertTrue(app.staticTexts["Agenda\(stamp)"].appears(within: 20), "The new page lacks the template's content")
        XCTAssertEqual(title.value as? String, "Vorlage\(stamp) Bereich", "The new page lacks the template's title")
        snapshot(app, "78-from-template")

        backButton(app).tap()
        XCTAssertTrue(plus.appears(within: 10), "Back in the space, “+” is missing")
        plus.tap()
        XCTAssertTrue(element(app, "page-title").appears(within: 20), "The new page doesn't open")
        waitForSync(app)
        let chip = app.buttons["get-started-template"]
        XCTAssertTrue(chip.appears(within: 10), "The empty page offers no template")
        XCTAssertTrue(app.buttons["get-started-database"].exists && app.buttons["get-started-kanban"].exists,
                      "The empty page offers no databases")
        snapshot(app, "78-get-started")
        chip.tap()
        let all = button(app, labels: ["All Templates", "Alle Vorlagen"])
        XCTAssertTrue(all.appears(within: 10), "The picker offers no “All Templates”")
        all.tap()
        let use = app.buttons["template-use-Vorlage\(stamp) Global"]
        XCTAssertTrue(use.appears(within: 10), "“All Templates” lacks the global template")
        XCTAssertTrue(scrollTo(use, in: app), "The global template doesn't come into view")
        use.tap()
        XCTAssertTrue(app.staticTexts["Agenda\(stamp)"].appears(within: 20), "The template doesn't fill the page")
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
        XCTAssertTrue(space.appears(within: 30), "Space card missing")
        space.tap()
        let plus = app.buttons["space-new-page"]
        XCTAssertTrue(plus.appears(within: 20), "“+” missing")
        plus.press(forDuration: 1.2)
        let fromTemplate = button(app, labels: ["New Page from Template", "Neue Seite aus Vorlage"])
        XCTAssertTrue(fromTemplate.appears(within: 5), "Holding “+” offers no template")
        fromTemplate.tap()
        let use = app.buttons["template-use-Vorlage\(stamp) Felder"]
        XCTAssertTrue(use.appears(within: 10), "The template with fields isn't listed")
        XCTAssertTrue(scrollTo(use, in: app), "The template with fields doesn't come into view")
        use.tap()

        let customer = element(app, "template-field-Kunde")
        XCTAssertTrue(customer.appears(within: 10), "“Use” doesn't ask for the template's fields")
        customer.tap()
        customer.typeText("ACME\(stamp)")
        element(app, "template-field-Stand").tap()
        let done = button(app, labels: ["fertig"])
        XCTAssertTrue(done.appears(within: 5), "The choice field doesn't offer its options")
        done.tap()
        snapshot(app, "110-fields")
        app.buttons["template-fields-use"].tap()

        let title = element(app, "page-title")
        XCTAssertTrue(title.appears(within: 20), "The page from the template doesn't open")
        let filled = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "ACME\(stamp)")).firstMatch
        XCTAssertTrue(filled.appears(within: 20), "The new page lacks the field's value")
        snapshot(app, "110-page")
    }

    /// Page tree: long-press "Editor-Test" and drag it to the top; the page becomes the first root page.
    func test11_TreeDragToTop() {
        let app = launch(openPage: false)
        let slug = environment["DOCMOST_UITEST_SPACE_SLUG"] ?? "demo"
        let space = app.buttons["space-\(slug)"]
        XCTAssertTrue(space.appears(within: 30), "Space card missing")
        space.tap()
        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "page-"))
        XCTAssertTrue(rows.firstMatch.appears(within: 20), "Page tree empty")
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
        XCTAssertTrue(space.appears(within: 30), "Space card missing")
        space.tap()
        let testPage = element(app, "tree-row-\(environment["DOCMOST_DEBUG_PAGE"]!)")
        XCTAssertTrue(scrollTo(testPage, in: app), "Test page not in the tree")
        let expand = testPage.buttons.matching(NSPredicate(format: "label IN %@", ["Expand", "Ausklappen"])).firstMatch
        if expand.exists { expand.tap() }
        // While its subpages load, the row shows a spinner instead of the chevron.
        let collapse = testPage.buttons.matching(NSPredicate(format: "label IN %@", ["Collapse", "Einklappen"])).firstMatch
        XCTAssertTrue(collapse.appears(within: 20), "The test page's subpages don't load")
        func page(_ name: String) -> XCUIElement {
            app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'page-' AND label CONTAINS %@", name + stamp)).firstMatch
        }
        let target = page("Baum-Ziel"), child = page("Baum-Kind"), source = page("Baum-Quelle")
        // The tree shows only the rows on screen: scroll to them.
        XCTAssertTrue(scrollTo(target, in: app), "“Baum-Ziel” missing below the test page")
        XCTAssertTrue(source.appears(within: 5), "“Baum-Quelle” missing below “Baum-Ziel”")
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
        XCTAssertTrue(child.goes(within: 5), "“Baum-Ziel” doesn't collapse")
        drag(to: 0.9, hold: 1.5)
        expect("Held over the collapsed “Baum-Ziel”, “Baum-Quelle” opens it and goes into it", isSubpageOfTarget)
        snapshot(app, "79-4-opened")
    }

    /// A page opened offline is read-only ("Offline"); once the network is back it becomes editable by itself. The app
    /// pretends to be offline for its first seconds (`DOCMOST_DEBUG_OFFLINE_SECONDS`).
    func test62_PageEditableWhenBackOnline() {
        var environment = environment.filter { ["DOCMOST_DEBUG_PAGE", "DOCMOST_DEBUG_SPACE"].contains($0.key) }
        environment["DOCMOST_DEBUG_OFFLINE_SECONDS"] = "15"
        let app = launchApp(extraEnvironment: environment)
        let pill = element(app, "page-status")
        XCTAssertTrue(pill.appears(within: 30), "Page didn't load")
        XCTAssertEqual(pill.label, "Offline", "The page didn't open read-only while offline")
        waitForSync(app)
        _ = edit(app, blockContaining: "Punkt eins")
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
        XCTAssertTrue(item.appears(within: 5), "“Find on Page” missing from the menu")
        item.tap()
        let field = app.textFields["page-find-field"]
        XCTAssertTrue(field.appears(within: 5), "Find bar doesn't appear")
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
        XCTAssertTrue(cell.appears(within: 5), "Table cell missing")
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
        XCTAssertTrue(field.goes(within: 5), "Find bar stays open after “Done”")
    }

    /// Comments button at the top: write, edit, resolve, reopen and delete a page comment. Then comment on a selected
    /// word via the selection menu (the script checks it and its mark); tapping the marked text opens the comment.
    func test33_Comments() {
        // "Show on Page" keeps the passage in sight for a while; the paragraph tapped below comes while it does.
        let app = launch(openPage: true, extraEnvironment: ["DOCMOST_DEBUG_PASSAGE_SECONDS": "20"])
        waitForSync(app)
        let commentsButton = app.buttons["page-comments"]
        XCTAssertTrue(commentsButton.appears(within: 10), "Comments button missing")
        commentsButton.tap()
        let composer = element(app, "comments-composer")
        XCTAssertTrue(composer.appears(within: 10), "Comments sheet doesn't open")

        // Test-Kollegin's reply (seed-notifications.py): as a space admin the admin may delete it, as on the web, but
        // not edit it. The menu is only looked at, then closed.
        let reply = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'comment-'"))
            .containing(NSPredicate(format: "label == 'Nachtrag der Kollegin'")).firstMatch
        XCTAssertTrue(reply.appears(within: 10), "Test-Kollegin's reply missing")
        let replyMenu = app.buttons["comment-menu-\(reply.identifier.dropFirst("comment-".count))"]
        XCTAssertTrue(replyMenu.appears(within: 5), "A space admin gets no “…” on someone else's reply")
        replyMenu.tap()
        XCTAssertTrue(button(app, labels: ["Delete", "Löschen"]).appears(within: 5), "No “Delete” for a space admin")
        XCTAssertFalse(button(app, labels: ["Edit", "Bearbeiten"]).exists, "Someone else's reply offers “Edit”")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12)).tap()
        XCTAssertTrue(button(app, labels: ["Delete", "Löschen"]).goes(within: 5), "The menu doesn't close")

        let text = "Seitenkommentar\(stamp)"
        composer.tap()
        composer.typeText(text)
        app.buttons["comments-send"].tap()
        let written = app.staticTexts.matching(NSPredicate(format: "label == %@", text)).firstMatch
        XCTAssertTrue(written.appears(within: 10), "New comment doesn't appear")
        let row = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'comment-'"))
            .containing(NSPredicate(format: "label == %@", text)).firstMatch
        let commentId = String(row.identifier.dropFirst("comment-".count))
        let menu = app.buttons["comment-menu-\(commentId)"]
        func choose(_ labels: [String]) {
            XCTAssertTrue(menu.appears(within: 5), "Comment menu missing")
            menu.tap()
            let item = button(app, labels: labels)
            XCTAssertTrue(item.appears(within: 5), "“\(labels.last ?? "")” missing from the comment menu")
            item.tap()
        }

        choose(["Edit", "Bearbeiten"])
        composer.typeText(" geändert")
        app.buttons["comments-send"].tap()
        let edited = app.staticTexts.matching(NSPredicate(format: "label == %@", text + " geändert")).firstMatch
        XCTAssertTrue(edited.appears(within: 10), "Edited comment doesn't appear")
        snapshot(app, "33-comment-edited")

        choose(["Resolve", "Als erledigt markieren"])
        XCTAssertTrue(edited.goes(within: 10), "Resolved comment stays under “Open”")
        let resolvedTab = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Erledigt' OR label BEGINSWITH 'Resolved'")).firstMatch
        resolvedTab.tap()
        XCTAssertTrue(edited.appears(within: 5), "Comment missing under “Resolved”")
        snapshot(app, "33-comment-resolved")
        choose(["Reopen", "Wieder öffnen"])
        let openTab = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Offen' OR label BEGINSWITH 'Open'")).firstMatch
        openTab.tap()
        XCTAssertTrue(edited.appears(within: 10), "Reopened comment missing under “Open”")

        let menuFrame = menu.frame
        choose(["Delete", "Löschen"])
        assertPopover(app, at: menuFrame)
        let confirm = button(app, labels: ["Delete", "Löschen"])
        XCTAssertTrue(confirm.appears(within: 5), "Delete confirmation missing")
        confirm.tap()
        XCTAssertTrue(edited.goes(within: 10), "Deleted comment remains")
        tapSheetBarButton(app.buttons["comments-done"], in: element(app, "comments-sheet"))

        // Inline comment: double-tap the first word on the first line (earlier tests make the paragraph wrap).
        let editor = edit(app, blockContaining: "Erster Absatz")
        editor.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 14, dy: 12)).doubleTap()
        // Not the toolbar's Comment button, which has the same label.
        let commentItem = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier != 'format-comment' AND label IN %@", ["Comment", "Kommentieren"])).firstMatch
        XCTAssertTrue(commentItem.appears(within: 5), "“Comment” missing from the selection menu")
        snapshot(app, "33-selection-menu")
        commentItem.tap()
        let inlineText = element(app, "inline-comment-text")
        XCTAssertTrue(inlineText.appears(within: 5), "Sheet for the inline comment doesn't open")
        let quote = app.staticTexts["inline-comment-quote"].label
        XCTAssertFalse(quote.isEmpty, "Sheet doesn't show the selected passage")
        inlineText.typeText("Inline\(stamp)")
        app.buttons["inline-comment-send"].tap()
        XCTAssertTrue(inlineText.goes(within: 10), "Sheet doesn't close after sending")
        finishEditing(app)

        let marked = app.links.matching(NSPredicate(format: "label == %@", quote)).firstMatch
        XCTAssertTrue(marked.appears(within: 10), "Marked passage isn't tappable")
        marked.tap()
        let inlineComment = app.staticTexts.matching(NSPredicate(format: "label == %@", "Inline\(stamp)")).firstMatch
        XCTAssertTrue(inlineComment.appears(within: 10), "Tapping the passage doesn't open its comment")
        snapshot(app, "33-inline-comment")
        tapSheetBarButton(app.buttons["comments-done"], in: element(app, "comments-sheet"))

        // "Show on Page" scrolls back to the passage once the comments are gone.
        XCTAssertTrue(composer.goes(within: 5), "The comments don't close")
        for _ in 0..<6 where marked.isHittable { app.swipeUp() }
        commentsButton.tap()
        let inlineRow = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'comment-'"))
            .containing(NSPredicate(format: "label == %@", "Inline\(stamp)")).firstMatch
        XCTAssertTrue(inlineRow.appears(within: 10), "The inline comment is missing from the comments")
        let showOnPage = inlineRow.buttons.matching(NSPredicate(format: "label IN %@", ["Show on Page", "Auf der Seite zeigen"])).firstMatch
        XCTAssertTrue(showOnPage.appears(within: 5), "The inline comment has no “Show on Page”")
        showOnPage.tap()
        XCTAssertTrue(composer.goes(within: 5), "“Show on Page” doesn't close the comments")
        let shown = expectation(for: NSPredicate(format: "hittable == true"), evaluatedWith: marked)
        XCTAssertEqual(XCTWaiter().wait(for: [shown], timeout: 5), .completed, "“Show on Page” doesn't scroll to the passage")
        snapshot(app, "33-shown-on-page")

        // A deleted inline comment's passage loses its mark, as on the web: it used to stay marked for everyone.
        let last = edit(app, blockContaining: "Letzter Absatz")
        last.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 14, dy: 12)).doubleTap()
        XCTAssertTrue(commentItem.appears(within: 5), "“Comment” missing from the selection menu")
        commentItem.tap()
        XCTAssertTrue(inlineText.appears(within: 5), "Sheet for the second inline comment doesn't open")
        let secondQuote = app.staticTexts["inline-comment-quote"].label
        inlineText.typeText("Weg\(stamp)")
        app.buttons["inline-comment-send"].tap()
        XCTAssertTrue(inlineText.goes(within: 10), "Sheet doesn't close after sending")
        finishEditing(app)
        let secondMarked = app.links.matching(NSPredicate(format: "label == %@", secondQuote)).firstMatch
        XCTAssertTrue(secondMarked.appears(within: 10), "The second passage isn't marked")
        commentsButton.tap()
        let secondRow = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'comment-'"))
            .containing(NSPredicate(format: "label == %@", "Weg\(stamp)")).firstMatch
        XCTAssertTrue(secondRow.appears(within: 10), "The second inline comment is missing from the comments")
        let secondMenu = app.buttons["comment-menu-\(secondRow.identifier.dropFirst("comment-".count))"]
        XCTAssertTrue(secondMenu.appears(within: 5), "The second inline comment has no menu")
        secondMenu.tap()
        let deleteItem = button(app, labels: ["Delete", "Löschen"])
        XCTAssertTrue(deleteItem.appears(within: 5), "“Delete” missing from the comment menu")
        deleteItem.tap()
        let confirmDelete = button(app, labels: ["Delete", "Löschen"])
        XCTAssertTrue(confirmDelete.appears(within: 5), "Delete confirmation missing")
        confirmDelete.tap()
        XCTAssertTrue(secondRow.goes(within: 10), "The deleted inline comment remains")
        tapSheetBarButton(app.buttons["comments-done"], in: element(app, "comments-sheet"))
        // The first comment's mark stays: the server check reads it in the page content.
        XCTAssertTrue(secondMarked.goes(within: 10), "The deleted comment's passage is still marked")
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
        XCTAssertTrue(openInBrowser.appears(within: 5), "“Open in Browser” missing from the page menu")
        openInBrowser.tap()
        XCTAssertTrue(close.appears(within: 10), "“Open in Browser” doesn't open the in-app browser")
        close.tap()
        XCTAssertTrue(close.goes(within: 5), "The in-app browser doesn't close")

        let web = app.links["Beispielseite"]
        XCTAssertTrue(scrollTo(web, in: app), "Web link missing")
        web.tap()
        XCTAssertTrue(close.appears(within: 10), "The web link doesn't open the in-app browser")
        close.tap()
        XCTAssertTrue(close.goes(within: 5), "The in-app browser doesn't close")

        app.links["Fremde App"].tap()
        let question = app.alerts.firstMatch
        XCTAssertTrue(question.appears(within: 5), "A link to another app opens without asking")
        XCTAssertTrue(question.staticTexts["diderot-uitest://open"].exists, "The question doesn't show the address")
        snapshot(app, "64-other-app")
        question.buttons.matching(NSPredicate(format: "label IN %@", ["Open", "Öffnen"])).firstMatch.tap()
        // The toast is a button: with VoiceOver it stays until a double-tap dismisses it.
        let notice = app.buttons.matching(NSPredicate(format: "label IN %@", ["No app can open this link.", "Keine App kann diesen Link öffnen."])).firstMatch
        XCTAssertTrue(notice.appears(within: 5), "Nothing says that no app could open the link")

        app.links["Skript"].tap()
        // Says so, before the toast leaves (2.5 s).
        let blocked = app.buttons.matching(NSPredicate(format: "label IN %@", ["This link can't be opened.", "Dieser Link lässt sich nicht öffnen."])).firstMatch
        XCTAssertTrue(blocked.appears(within: 2), "Nothing says that a script link can't be opened")
        XCTAssertFalse(app.alerts.firstMatch.appears(within: 2), "A script link offers to open")
        XCTAssertFalse(close.exists, "A script link opens the in-app browser")

        app.buttons["page-comments"].tap()
        let source = app.links["Quelle"]
        XCTAssertTrue(source.appears(within: 10), "Link in Test-Kollegin's reply missing")
        source.tap()
        XCTAssertTrue(close.appears(within: 10), "A web link in a comment doesn't open the in-app browser")
        snapshot(app, "64-comment-link")
        close.tap()
        XCTAssertTrue(element(app, "comments-composer").appears(within: 5), "The comments close with the browser")
        tapSheetBarButton(app.buttons["comments-done"], in: element(app, "comments-sheet"))
    }

    /// The web layout shows the page's HTML and stays on it: a link there opens as on the page (a web page in the
    /// in-app browser), not inside the web view.
    func test66_WebLayoutStaysOnThePage() {
        let app = launchPage()
        func toggleWebLayout() {
            app.buttons["page-more"].tap()
            let toggle = app.descendants(matching: .any).matching(NSPredicate(format: "label IN %@", ["Web Layout", "Web-Layout"])).firstMatch
            XCTAssertTrue(toggle.appears(within: 5), "“Web Layout” missing from the page menu")
            toggle.tap()
        }
        toggleWebLayout()
        let link = app.webViews.links["Beispielseite"]
        XCTAssertTrue(link.appears(within: 20), "The web layout doesn't show the page's links")
        for _ in 0..<6 where !link.isHittable { app.webViews.firstMatch.swipeUp() }
        snapshot(app, "66-web-layout")
        link.tap()
        let close = browserCloseButton(app)
        XCTAssertTrue(close.appears(within: 10), "A link in the web layout doesn't open the in-app browser")
        close.tap()
        XCTAssertTrue(link.appears(within: 5), "The web layout left the page")
        toggleWebLayout()
    }

    /// The web editor loads Docmost's editor from the server and stays there: opening a link from its popover goes
    /// to the in-app browser over the editor, not into it.
    func test67_WebEditorStaysOnTheServer() {
        let app = launchPage()
        app.buttons["page-more"].tap()
        let edit = button(app, labels: ["Edit in Web Editor", "Im Web-Editor bearbeiten"])
        XCTAssertTrue(edit.appears(within: 5), "“Edit in Web Editor” missing from the page menu")
        edit.tap()
        let link = app.webViews.links["Beispielseite"]
        XCTAssertTrue(link.appears(within: 40), "The web editor doesn't show the page")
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
        // On Docmost 0.99 the first tap only shows the line's handle, the second opens the popover.
        if !open.appears(within: 3) { link.tap() }
        XCTAssertTrue(open.appears(within: 5), "The link's popover doesn't open in the web editor")
        // The keyboard the tap brought can move the popover behind the bar all the same: a tap there went to the bar's
        // arrow, into the field before. The bar begins 102 points above the keyboard's frame, which leaves out the suggestions.
        let keyboard = app.keyboards.firstMatch
        if keyboard.exists, open.frame.maxY > keyboard.frame.minY - 110 { scroll(by: -150) }
        snapshot(app, "67-web-editor-link")
        open.tap()
        let close = browserCloseButton(app)
        // A tap while the page moves misses the popover's link.
        if !close.appears(within: 3), open.exists { open.tap() }
        XCTAssertTrue(close.appears(within: 10), "A link opened in the web editor doesn't use the in-app browser")
        close.tap()
        XCTAssertTrue(link.appears(within: 5), "The web editor left the page")
        tapSheetBarButton(button(app, labels: ["Done", "Fertig"]), in: app.webViews.firstMatch)
    }

    /// A version opened from "Page History" loads its media like the page itself: the image of "Fixture: Media"
    /// (Tools/seed-fixtures.py, which leaves a version with the image) appears instead of a spinner.
    func test49_HistoryVersionShowsImage() throws {
        let app = openFixture("Fixture: Media")
        app.buttons["page-more"].tap()
        let history = button(app, labels: ["Page History", "Seitenverlauf"])
        XCTAssertTrue(history.appears(within: 5), "Page menu shows no “Page History”")
        history.tap()
        // The page behind the sheet has no list rows.
        let version = app.cells.firstMatch
        // A fresh dev instance: the server saves the first version about 5 minutes after Tools/seed-fixtures.py.
        guard version.appears(within: 20) else {
            throw XCTSkip("“Fixture: Media” has no version yet; the server saves one about 5 minutes after seeding")
        }
        version.tap()
        // Only inside the version: the page behind the sheet shows the same image.
        let header = NSPredicate(format: "label BEGINSWITH 'Version from' OR label BEGINSWITH 'Version vom'")
        let image = app.scrollViews.containing(header).buttons["Gradient test image"]
        let loaded = image.appears(within: 20)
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
        XCTAssertTrue(field.goes(within: 5), "Cancel doesn't close the sheet")

        field = openAppendNote(app)
        XCTAssertFalse((field.value as? String ?? "").contains(note), "Cancel kept the note: “\(field.value ?? "")”")

        let appended = "Angehängt\(stamp)"
        field.tap()
        field.typeText(appended)
        button(app, labels: ["Append", "Anhängen"]).tap()
        XCTAssertTrue(field.goes(within: 20), "“Append” doesn't close the sheet")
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
        XCTAssertTrue(notice(app).appears(within: 15), "The sheet doesn't say that the page has footnotes")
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
        XCTAssertTrue(notice(app).appears(within: 15), "The sheet doesn't say again that the page has footnotes")
        button(app, labels: ["Cancel", "Abbrechen"]).tap()
        XCTAssertTrue(field.goes(within: 5), "Cancel doesn't close the sheet")
    }

    /// Opens "Append Note" from the page's menu; returns its text field.
    private func openAppendNote(_ app: XCUIApplication) -> XCUIElement {
        app.buttons["page-more"].tap()
        let item = button(app, labels: ["Append Note", "Notiz anhängen"])
        XCTAssertTrue(item.appears(within: 5), "Page menu shows no “Append Note”")
        item.tap()
        let field = app.textViews["append-note-text"]
        XCTAssertTrue(field.appears(within: 10), "“Append Note” doesn't open")
        return field
    }

    /// A version shows its comment marks as text, as the presentation mode: they showed as links that opened nothing
    /// (code review R42). "Fixture: Text & Marks" (Tools/seed-fixtures.py) has an open comment on "comment mark".
    func test82_HistoryVersionShowsNoCommentLinks() throws {
        let app = openFixture("Fixture: Text & Marks")
        app.buttons["page-more"].tap()
        let history = button(app, labels: ["Page History", "Seitenverlauf"])
        XCTAssertTrue(history.appears(within: 5), "Page menu shows no “Page History”")
        history.tap()
        let version = app.cells.firstMatch
        guard version.appears(within: 20) else {
            throw XCTSkip("“Fixture: Text & Marks” has no version yet; the server saves one about 5 minutes after seeding")
        }
        version.tap()
        // Only inside the version: the page behind the sheet shows the mark as a link.
        let header = NSPredicate(format: "label BEGINSWITH 'Version from' OR label BEGINSWITH 'Version vom'")
        let content = app.scrollViews.containing(header).firstMatch
        let text = content.staticTexts.matching(NSPredicate(format: "label CONTAINS 'comment mark'")).firstMatch
        XCTAssertTrue(text.appears(within: 20), "The version doesn't show the commented text")
        XCTAssertFalse(content.links["comment mark"].exists, "The comment mark in the version is a link")
    }

    /// A double tap on an image opens it full screen with the page's other images and diagrams, as the web's lightbox: it
    /// offers sharing once loaded, swipes to the next and closes when pulled down. On a page being edited a tap selects
    /// the image (test118), as on the web.
    func test81_ImageViewer() {
        let app = openFixture("Fixture: Media", extraEnvironment: ["DOCMOST_DEBUG_ENGINE_VISIBILITY": "1"])
        let image = app.buttons["Gradient test image"]
        XCTAssertTrue(image.appears(within: 20), "Image on the page doesn't load")
        // Which engine page the page has: the viewer covers the page without leaving it, so the engine stays.
        let probe = element(app, "engine-visibility")
        let numbered = NSPredicate(format: "value BEGINSWITH 'engine '")
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: numbered, object: probe)], timeout: 20), .completed,
                       "The page's engine doesn't open")
        let engine = probe.value as? String
        image.doubleTap()
        let counter = app.staticTexts["media-viewer-counter"]
        XCTAssertTrue(counter.appears(within: 5), "The image doesn't open full screen")
        // "1 of 6", "1 von 6".
        func shown() -> (number: Int, total: Int) {
            let numbers = counter.label.split(separator: " ").compactMap { Int($0) }
            return numbers.count == 2 ? (numbers[0], numbers[1]) : (0, 0)
        }
        XCTAssertEqual(shown().number, 1, "The viewer doesn't begin with the tapped image: \(counter.label)")
        XCTAssertGreaterThanOrEqual(shown().total, 2, "The viewer doesn't hold the page's other images: \(counter.label)")
        let share = app.buttons["media-viewer-share"]
        XCTAssertTrue(share.appears(within: 20), "The image doesn't load full screen")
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
        XCTAssertTrue(share.appears(within: 20), "The second image doesn't load")
        // Down by nearly half the screen and held: the viewer closes past 80 points of pull, whatever the speed. A plain
        // swipe pulled the image about 60 points and let it spring back once (November 19, 2026, the screen recording).
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)), withVelocity: .default,
                   thenHoldForDuration: 0.1)
        XCTAssertTrue(counter.goes(within: 5), "Pulling down doesn't close the viewer")
        XCTAssertTrue(image.appears(within: 5), "The page doesn't show again")
        // Long enough for an engine closed under the viewer to open again.
        Thread.sleep(forTimeInterval: 3)
        XCTAssertEqual(probe.value as? String, engine, "Viewing the image closed the page's engine, and the page connected again")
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
        XCTAssertTrue(commentItem.appears(within: 5), "“Comment” missing from the selection menu")
        commentItem.tap()
        let inlineText = element(app, "inline-comment-text")
        XCTAssertTrue(inlineText.appears(within: 5), "Sheet for the inline comment doesn't open")
        let quote = app.staticTexts["inline-comment-quote"].label
        XCTAssertEqual(quote, "Ziel\(stamp)", "The comment isn't on the last item's word")
        inlineText.typeText("Gezeigt\(stamp)")
        app.buttons["inline-comment-send"].tap()
        XCTAssertTrue(inlineText.goes(within: 10), "Sheet doesn't close after sending")

        // Editing far above, with the keyboard up: the passage is out of sight.
        _ = edit(app, blockContaining: "Erster Absatz")
        waitForKeyboard(app)
        let marked = app.links.matching(NSPredicate(format: "label == %@", quote)).firstMatch
        XCTAssertFalse(marked.exists && marked.isHittable, "The passage is in sight before “Show on Page”")

        app.buttons["page-comments"].tap()
        let row = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'comment-'"))
            .containing(NSPredicate(format: "label == %@", "Gezeigt\(stamp)")).firstMatch
        XCTAssertTrue(row.appears(within: 10), "The inline comment is missing from the comments")
        let showOnPage = row.buttons.matching(NSPredicate(format: "label IN %@", ["Show on Page", "Auf der Seite zeigen"])).firstMatch
        XCTAssertTrue(showOnPage.appears(within: 5), "The inline comment has no “Show on Page”")
        showOnPage.tap()
        XCTAssertTrue(element(app, "comments-composer").goes(within: 5), "“Show on Page” doesn't close the comments")
        // The editor keeps its block and gets the keyboard back. Once the page stays put, the passage lies between the
        // navigation bar and the keyboard's bar.
        _ = focusedEditor(app)
        waitForKeyboard(app)
        XCTAssertTrue(marked.appears(within: 5), "“Show on Page” doesn't bring the passage into sight")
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
        XCTAssertTrue(row.appears(within: 10), "The inline comment is missing from the comments")
        let menu = app.buttons["comment-menu-\(row.identifier.dropFirst("comment-".count))"]
        XCTAssertTrue(menu.appears(within: 5), "The inline comment has no menu")
        menu.tap()
        let delete = button(app, labels: ["Delete", "Löschen"])
        XCTAssertTrue(delete.appears(within: 5), "“Delete” missing from the comment menu")
        delete.tap()
        let confirm = button(app, labels: ["Delete", "Löschen"])
        XCTAssertTrue(confirm.appears(within: 5), "Delete confirmation missing")
        confirm.tap()
        XCTAssertTrue(row.goes(within: 10), "The inline comment stays")
        tapSheetBarButton(app.buttons["comments-done"], in: element(app, "comments-sheet"))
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
        XCTAssertTrue(item.appears(within: 5), "“Find on Page” missing from the menu")
        item.tap()
        let field = app.textFields["page-find-field"]
        XCTAssertTrue(field.appears(within: 5), "Find bar doesn't appear")
        field.typeText("Qwert")
        let count = app.staticTexts["page-find-count"]
        XCTAssertTrue(waitForLabel(count, matching: "^1 (von|of) 1$"), "“Qwert” isn't found once in the list: \(count.label)")
        let match = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Qwertpunkt")).firstMatch
        XCTAssertTrue(match.appears(within: 5), "The list's last item isn't built: the page didn't go to the list")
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

    /// Presentation mode as on the web (Docmost 0.97, here on every server): a title slide, then the page's blocks; a
    /// table ends its slide, so "Nach der Tabelle." begins the next. The bar, a swipe and the arrow keys move between
    /// slides; ✕ ends it. (Escape too, but XCUITest's Escape key never reaches an iOS app.)
    func test76_PresentationMode() {
        let app = launchPage()
        app.buttons["page-more"].tap()
        let item = button(app, labels: ["Presentation Mode", "Präsentationsmodus"])
        XCTAssertTrue(item.appears(within: 5), "“Presentation Mode” missing from the menu")
        item.tap()
        let counter = app.staticTexts["presentation-counter"]
        XCTAssertTrue(counter.appears(within: 5), "The presentation doesn't open")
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
        XCTAssertTrue(counter.goes(within: 5), "✕ doesn't end the presentation")
        XCTAssertTrue(element(app, "page-title").isHittable, "The page isn't back after the presentation")
    }

    /// "Share…" makes the page public on the web: the switch shows its link, off asks first and takes the link away, and on
    /// again it includes the subpages. The server check expects that share, reads the page signed out and ends the share.
    func test134_SharePublicly() {
        let app = launchPage()
        app.buttons["page-more"].tap()
        let item = button(app, labels: ["Share…", "Teilen …"])
        XCTAssertTrue(item.appears(within: 5), "“Share…” missing from the menu")
        item.tap()
        let isPublic = app.switches["share-public"], subpages = app.switches["share-subpages"], copy = app.buttons["share-copy"]
        XCTAssertTrue(isPublic.appears(within: 15), "The sheet doesn't say whether the page is public")
        XCTAssertTrue(app.buttons["share-members"].exists, "The members' link is missing")
        XCTAssertEqual(isPublic.value as? String, "0", "The new page is public")
        XCTAssertFalse(copy.exists, "A page that isn't public has a public link")

        flip(isPublic)
        XCTAssertTrue(copy.appears(within: 15), "The public page shows no link")
        XCTAssertEqual(subpages.value as? String, "0", "Subpages are public unasked")
        snapshot(app, "134-public")

        flip(isPublic)
        let stop = button(app, labels: ["Stop Sharing", "Nicht mehr teilen"])
        XCTAssertTrue(stop.appears(within: 5), "Turning it off doesn't ask")
        snapshot(app, "134-stop")
        stop.tap()
        XCTAssertTrue(copy.goes(within: 15), "The link stays after sharing stopped")
        XCTAssertEqual(isPublic.value as? String, "0", "The page is still public")

        flip(isPublic)
        XCTAssertTrue(copy.appears(within: 15), "The page can't be shared again")
        flip(subpages)
        wait(for: [expectation(for: NSPredicate(format: "value == '1' AND enabled == true"), evaluatedWith: subpages)], timeout: 15)
        copy.tap()
        // The toast is a button: with VoiceOver it stays until a double-tap dismisses it.
        XCTAssertTrue(button(app, labels: ["Link copied", "Link kopiert"]).appears(within: 5), "“Copy Link” says nothing")
        button(app, labels: ["Done", "Fertig"]).tap()
        XCTAssertTrue(copy.goes(within: 5), "The sheet doesn't close")
    }

    /// The page's files, as the web lists them (Docmost 0.96): the script uploads "Anhang<stamp>.txt" to the test page;
    /// the list finds it by name and opens it in Quick Look. From Docmost 0.97 on a space admin deletes it with a swipe
    /// and the server check expects it gone; 0.96 can't delete files, so the swipe offers nothing.
    func test77_PageAttachments() {
        let app = launchPage()
        app.buttons["page-more"].tap()
        let item = button(app, labels: ["Attachments", "Anhänge"])
        XCTAssertTrue(item.appears(within: 5), "“Attachments” missing from the menu")
        item.tap()
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.appears(within: 10), "The attachments list doesn't open")
        search.tap()
        search.typeText("Anhang\(stamp)")
        let file = app.staticTexts["Anhang\(stamp).txt"]
        XCTAssertTrue(file.appears(within: 10), "The uploaded file isn't listed")
        snapshot(app, "77-attachments")

        file.tap()
        let content = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@",
                                                                             "UI-Test \(stamp)", "UI-Test \(stamp)")).firstMatch
        XCTAssertTrue(content.appears(within: 10), "Quick Look doesn't show the file")
        snapshot(app, "77-quick-look")
        // Quick Look closes with an ✕ ("Close"); it had "Done" only before iOS 26.
        button(app, labels: ["Close", "Schließen"]).tap()
        XCTAssertTrue(content.goes(within: 5), "Quick Look doesn't close")

        file.swipeLeft()
        let deleteLabels = ["Delete", "Löschen"]
        let swipeDelete = app.buttons.matching(NSPredicate(format: "label IN %@", deleteLabels)).firstMatch
        guard serverHasDocmost097 else {
            XCTAssertFalse(swipeDelete.appears(within: 3), "Swiping offers “Delete”, which Docmost 0.96 can't do")
            return
        }
        XCTAssertTrue(swipeDelete.appears(within: 5), "Swiping shows no “Delete”")
        swipeDelete.tap()
        let confirm = app.popovers.firstMatch.buttons.matching(NSPredicate(format: "label IN %@", deleteLabels)).firstMatch
        XCTAssertTrue(confirm.appears(within: 5), "Deleting asks nothing")
        confirm.tap()
        XCTAssertTrue(file.goes(within: 10), "The deleted file stays in the list")
    }

    /// Covers: "Add Cover" above the title puts a gradient on the test page as a band; "Change Cover" picks red from the
    /// gallery, which a color can't be repositioned; the bin removes the cover, and "Add Cover" is back. The test page
    /// ends without a cover, as it began.
    func test111_PageCover() throws {
        try requireDocmost098()
        let app = launchPage()
        let add = element(app, "page-add-cover")
        XCTAssertTrue(add.appears(within: 10), "No “Add Cover” above the title")
        add.tap()
        let band = element(app, "page-cover")
        XCTAssertTrue(band.appears(within: 10), "“Add Cover” shows no cover")
        XCTAssertTrue(add.goes(within: 10), "“Add Cover” stays beside the cover")
        snapshot(app, "111-gradient")

        app.buttons["page-change-cover"].tap()
        let red = app.buttons["cover-preset-color-red"]
        XCTAssertTrue(red.appears(within: 5), "“Change Cover” shows no gallery")
        red.tap()
        XCTAssertTrue(red.wait(for: \.isSelected, toEqual: true, timeout: 10), "Red isn't marked as the cover")
        snapshot(app, "111-gallery")
        app.buttons["cover-picker-done"].tap()
        XCTAssertTrue(red.goes(within: 5), "The gallery stays open")
        XCTAssertFalse(app.buttons["page-reposition-cover"].exists, "A color offers “Reposition”")

        app.buttons["page-remove-cover"].tap()
        XCTAssertTrue(band.goes(within: 10), "The cover stays after removing it")
        XCTAssertTrue(add.appears(within: 10), "“Add Cover” doesn't come back")
    }

    /// A comment's link: "Copy Link" copies the page's web address with `?commentId=`; opened from outside
    /// (`diderot://open?url=…`), it shows the page with the comments at that thread.
    func test71_CommentLink() throws {
        try requireDocmost097()
        let app = launchPage()
        app.buttons["page-comments"].tap()
        let composer = element(app, "comments-composer")
        XCTAssertTrue(composer.appears(within: 10), "Comments sheet doesn't open")
        // Test-Kollegin's reply (seed-notifications.py).
        let reply = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'comment-'"))
            .containing(NSPredicate(format: "label == 'Nachtrag der Kollegin'")).firstMatch
        XCTAssertTrue(reply.appears(within: 10), "Test-Kollegin's reply is missing")
        let replyId = String(reply.identifier.dropFirst("comment-".count))
        app.buttons["comment-menu-\(replyId)"].tap()
        let copy = button(app, labels: ["Copy Link", "Link kopieren"])
        XCTAssertTrue(copy.appears(within: 5), "“Copy Link” is missing from the comment menu")
        copy.tap()

        // The link, pasted into the composer (and not sent).
        composer.tap()
        composer.tap()
        let paste = labeled(app, ["Paste", "Einsetzen"])
        XCTAssertTrue(paste.appears(within: 5), "No “Paste” in the composer")
        paste.tap()
        let copied = NSPredicate { _, _ in (composer.value as? String)?.contains("commentId=\(replyId)") == true }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: copied, object: nil)], timeout: 5), .completed,
                       "The copied link is “\(composer.value ?? "")”")
        let link = (composer.value as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertTrue(link.contains("/p/"), "The copied link isn't a page's web address: \(link)")
        tapSheetBarButton(app.buttons["comments-done"], in: element(app, "comments-sheet"))
        XCTAssertTrue(composer.goes(within: 5), "The comments don't close")
        backButton(app).tap()
        XCTAssertTrue(app.buttons["page-comments"].goes(within: 5), "The page doesn't close")

        var deepLink = URLComponents()
        deepLink.scheme = "diderot"
        deepLink.host = "open"
        deepLink.queryItems = [URLQueryItem(name: "url", value: link)]
        openAsLink(try XCTUnwrap(deepLink.url), in: app)
        XCTAssertTrue(composer.appears(within: 20), "The comment link doesn't open the comments")
        XCTAssertTrue(reply.appears(within: 10), "The comments don't show the linked thread")
        snapshot(app, "71-comment-link")
        tapSheetBarButton(app.buttons["comments-done"], in: element(app, "comments-sheet"))
    }
}
