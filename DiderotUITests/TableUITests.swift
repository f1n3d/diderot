import XCTest

/// Tables and columns of cells.
@MainActor final class TableUITests: EditorTestCase {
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
        XCTAssertTrue(split.appears(within: 5) && !split.isEnabled, "A single cell offers splitting")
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
            XCTAssertTrue(done.appears(within: 5), "Toolbar missing")
            let center = (app.navigationBars.firstMatch.frame.maxY + done.frame.minY) / 2
            let offset = editor.frame.midY - center
            XCTAssertLessThan(abs(offset), 60, "“\(cell)” not centered: editor center is \(Int(offset)) pt off center")
            finishEditing(app)
        }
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
        XCTAssertTrue(second.appears(within: 5) && nextRow.exists, "Cell texts missing")
        snapshot(app, "53-grown")
        XCTAssertLessThanOrEqual(second.frame.maxY, nextRow.frame.minY, "The next row covers the cell's second paragraph")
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
        XCTAssertTrue(latex.appears(within: 5), "The formula's sheet doesn't open")
        latex.typeText("x^2")
        app.buttons["math-apply"].tap()
        _ = editorAfterSheet(app, closing: latex)
        let formula = app.descendants(matching: .any).matching(identifier: "math-block").firstMatch
        XCTAssertTrue(formula.appears(within: 8), "The formula isn't on the page")

        edit(app, blockContaining: "Liste\(stamp)").typeText("\n")
        Thread.sleep(forTimeInterval: 1.2)
        slash(app, "unterseit", pick: "subpages")
        _ = activeEditor(app, "No line after the subpages in the cell")
        Thread.sleep(forTimeInterval: 1.0)
        snapshot(app, "125-cells")
        slash(app, "trenn", pick: "block-divider")
        let divider = app.descendants(matching: .any).matching(identifier: "divider").firstMatch
        XCTAssertTrue(divider.appears(within: 8), "The divider isn't on the page")
        if app.textViews["active-editor"].exists { finishEditing(app) }
        let headings = app.staticTexts.matching(NSPredicate(format: "label IN %@", ["Subpages", "Unterseiten"]))
        XCTAssertTrue(scrollTo(headings.firstMatch, in: app), "The subpages in the cell are out of sight")
        headings.firstMatch.tap()
        let copy = app.buttons["subpages-duplicate"]
        XCTAssertTrue(copy.appears(within: 5), "A tap on the subpages in the cell shows no menu")
        snapshot(app, "125-menu")
        copy.tap()
        let doubled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "count == 2"), object: headings)
        XCTAssertEqual(XCTWaiter().wait(for: [doubled], timeout: 10), .completed, "The menu of the subpages in the first row can't be tapped")
        waitForSync(app)
    }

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
            XCTAssertTrue(header.appears(within: 10), "The table shows no “\(text)”")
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
}
