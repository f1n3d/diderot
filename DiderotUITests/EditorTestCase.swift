import XCTest

/// What the tap tests for in-place editing share (`TypingUITests` and its siblings), run in the page view against the dev
/// instance (`Tools/run-uitests.sh`). Tests type stamped text (`DOCMOST_STAMP`); the script resets the page first, then
/// checks via the API what reached the server.
@MainActor class EditorTestCase: XCTestCase {
    let stamp = ProcessInfo.processInfo.environment["DOCMOST_STAMP"] ?? String(Int(Date().timeIntervalSince1970) % 100_000)

    override func setUpWithError() throws {
        try requireEnvironment(["DOCMOST_DEBUG_PAGE"])
    }

    func launch(openPage: Bool, arguments: [String] = [], extraEnvironment: [String: String] = [:]) -> XCUIApplication {
        let keys = openPage ? ["DOCMOST_DEBUG_PAGE", "DOCMOST_DEBUG_SPACE"] : []
        return launchApp(extraEnvironment: environment.filter { keys.contains($0.key) }.merging(extraEnvironment) { $1 }, arguments: arguments)
    }

    /// Opens the test page and waits for the engine sync ("Saved").
    func launchPage(arguments: [String] = []) -> XCUIApplication {
        let app = launch(openPage: true, arguments: arguments)
        waitForSync(app)
        return app
    }

    func waitForSync(_ app: XCUIApplication) {
        let pill = element(app, "page-status")
        XCTAssertTrue(pill.appears(within: 40), "Page didn't load")
        let synced = expectation(for: NSPredicate(format: "label IN %@", ["Saved", "Gespeichert"]), evaluatedWith: pill)
        // The dev server sometimes answers after 25 s and more: right after the script reset the page, or when the test
        // before left changes (its collab server stores and unloads the page with a delay first).
        wait(for: [synced], timeout: 60)
    }

    /// Taps a text block at the right end of its last line, which puts the caret at the end, and waits for the editor.
    func edit(_ app: XCUIApplication, blockContaining text: String) -> XCUIElement {
        let block = app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@", text)).firstMatch
        let end = CGVector(dx: 1, dy: 0.85)
        XCTAssertTrue(scrollTo(block, in: app, anchor: end), "Block “\(text)” not found")
        block.coordinate(withNormalizedOffset: end).withOffset(CGVector(dx: -2, dy: 0)).tap()
        // A tap while the keyboard folds in or out (`waitForKeyboard`) can miss the block.
        if !app.textViews["active-editor"].firstMatch.appears(within: 3) {
            block.coordinate(withNormalizedOffset: end).withOffset(CGVector(dx: -2, dy: 0)).tap()
        }
        return activeEditor(app, "Editor doesn't appear after tapping “\(text)”")
    }

    func finishEditing(_ app: XCUIApplication) {
        let editor = app.textViews["active-editor"]
        app.buttons["editor-done"].tap()
        // After hardware key events iOS brings the on-screen keyboard back and the toolbar moves up with it; a tap
        // during that move misses "Done".
        if !editor.goes(within: 3) { app.buttons["editor-done"].tap() }
        XCTAssertTrue(editor.goes(within: 8), "Editor didn't close")
    }

    /// Waits until the on-screen keyboard is on the screen, or gone. After keys that XCUITest types, iOS can fold it below
    /// the screen and bring it back a moment later: the simulator's keyboard daemon turns on automatic minimization once
    /// it sees a hardware keyboard attach while the keyboard is up (the Simulator app connects the Mac's; XCUITest's typing
    /// counts too). Meanwhile its keys can't be tapped, and the page's free area isn't what it will be.
    func waitForKeyboard(_ app: XCUIApplication, timeout: TimeInterval = 4) {
        let keyboard = app.keyboards.firstMatch
        let bottom = app.windows.firstMatch.frame.maxY
        let deadline = Date().addingTimeInterval(timeout)
        while keyboard.exists, keyboard.frame.minY >= bottom, Date() < deadline { Thread.sleep(forTimeInterval: 0.1) }
    }

    /// Waits until the element stays in its place for a fifth of a second.
    func waitUntilStill(_ element: XCUIElement, timeout: TimeInterval = 3) {
        let deadline = Date().addingTimeInterval(timeout)
        var last = element.frame
        while Date() < deadline {
            Thread.sleep(forTimeInterval: 0.2)
            let frame = element.frame
            if frame == last { return }
            last = frame
        }
    }

    /// Scrolls until the point at `anchor` (unit coordinates of the element) lies in the page's free area: below the
    /// navigation bar, above the keyboard and the floating "+". A block that only peeks in at an edge counts as
    /// hittable for XCUITest, but a tap at a given point of it can miss.
    func scrollTo(_ element: XCUIElement, in app: XCUIApplication, anchor: CGVector = CGVector(dx: 0.5, dy: 0.5)) -> Bool {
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

    /// Taps a toolbar button left of "Done". On a wide iPhone a button can stick out of its scrolling row, and a tap on
    /// its center then lands on "Done" and closes the editor; a button hidden further right is left to XCUITest.
    func tapToolbarButton(_ app: XCUIApplication, _ id: String) {
        let button = app.buttons[id], done = app.buttons["editor-done"]
        XCTAssertTrue(button.appears(within: 5), "Toolbar button “\(id)” missing")
        // The keyboard can fold away while a test types, and the bar moves with it: a button that moves under the tap
        // doesn't get it (test15).
        waitForKeyboard(app)
        waitUntilStill(button)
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

    /// Picks Delete in the confirmation that a delete button of the keyboard bar shows.
    func confirmDelete(_ app: XCUIApplication) {
        let delete = button(app, labels: ["Delete", "Löschen"])
        XCTAssertTrue(delete.appears(within: 5), "The bar's delete asks for no confirmation")
        delete.tap()
    }

    /// Waits until exactly `count` text blocks contain the fragment.
    func waitForCount(_ app: XCUIApplication, of fragment: String, equals count: Int, timeout: TimeInterval = 10) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", fragment)).count == count { return true }
            Thread.sleep(forTimeInterval: 0.3)
        }
        return false
    }

    /// Waits until the editor's text contains the fragment, or with `expected: false` no longer does.
    func waitForText(_ editor: XCUIElement, contains fragment: String, expected: Bool = true, timeout: TimeInterval = 5) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if ((editor.value as? String) ?? "").contains(fragment) == expected { return true }
            Thread.sleep(forTimeInterval: 0.2)
        }
        return ((editor.value as? String) ?? "").contains(fragment) == expected
    }

    /// The on-screen keyboard is up. After hardware key events (`typeKey`) earlier in the same run the simulator
    /// treats a hardware keyboard as connected and hides it; the keyboard checks would then check nothing.
    func assertOnScreenKeyboard(_ app: XCUIApplication) {
        XCTAssertTrue(app.keyboards.firstMatch.appears(within: 5),
                      "No on-screen keyboard: an earlier test in this run sent hardware key events (typeKey)")
    }

    /// How often the keyboard has fully hidden so far (debug counter of the page view).
    func keyboardHides(_ app: XCUIApplication) -> Int {
        assertOnScreenKeyboard(app)
        let counter = app.staticTexts["debug-keyboard-hides"]
        XCTAssertTrue(counter.appears(within: 5), "Keyboard counter missing")
        return Int(counter.label) ?? -1
    }

    /// Opens a page the script makes anew each run, by its id, and waits for the engine sync ("Saved").
    func launchScriptPage(_ page: String) -> XCUIApplication {
        let app = launchApp(extraEnvironment: ["DOCMOST_DEBUG_PAGE": page])
        waitForSync(app)
        return app
    }

    /// New block at the page end via the floating "+", where it doesn't disturb the other tests.
    @discardableResult
    func appendBlock(_ app: XCUIApplication, labels: [String] = ["Paragraph", "Absatz"],
                             missing: String = "Menu item “Paragraph” missing", editable: String = "No active editor") -> XCUIElement {
        let add = app.buttons["page-add-block"]
        XCTAssertTrue(add.appears(within: 10), "“+” button missing")
        add.tap()
        let item = button(app, labels: labels)
        XCTAssertTrue(item.appears(within: 5), missing)
        item.tap()
        return activeEditor(app, timeout: 10, editable)
    }

    /// Empty paragraph at the page end via the floating "+".
    func appendParagraph(_ app: XCUIApplication) -> XCUIElement {
        let editor = appendBlock(app)
        Thread.sleep(forTimeInterval: 0.6)
        return editor
    }

    @discardableResult
    func activeEditor(_ app: XCUIApplication, timeout: TimeInterval = 8, _ message: String = "No active editor") -> XCUIElement {
        let editor = app.textViews["active-editor"].firstMatch
        XCTAssertTrue(editor.appears(within: timeout), message)
        return editor
    }

    /// Types "/<query>" in the active paragraph and picks the entry.
    func slash(_ app: XCUIApplication, _ query: String, pick id: String) {
        activeEditor(app).typeText("/" + query)
        let item = app.buttons["slash-\(id)"]
        XCTAssertTrue(item.appears(within: 8), "Slash menu doesn't show “\(id)” for “/\(query)”")
        item.tap()
    }

    /// Waits until the sheet closes and the editor has the keyboard again (slow on a real device).
    func editorAfterSheet(_ app: XCUIApplication, closing field: XCUIElement) -> XCUIElement {
        XCTAssertTrue(field.goes(within: 8), "Sheet doesn't close")
        return focusedEditor(app)
    }

    /// The active editor, once it has keyboard focus.
    func focusedEditor(_ app: XCUIApplication) -> XCUIElement {
        let editor = activeEditor(app)
        let focused = NSPredicate { _, _ in (editor.value(forKey: "hasKeyboardFocus") as? Bool) == true }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: focused, object: nil)], timeout: 5), .completed,
                       "Editor doesn't get the keyboard back")
        return editor
    }

    /// Element with one of the labels (German or English UI).
    func labeled(_ app: XCUIApplication, _ labels: [String]) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label IN %@", labels)).firstMatch
    }

    /// Pastes the clipboard at the cursor: tapping the cursor shows the edit menu; otherwise ⌘V.
    func paste(into editor: XCUIElement, in app: XCUIApplication) {
        editor.tap()
        let paste = labeled(app, ["Paste", "Einsetzen"])
        if paste.appears(within: 3) {
            paste.tap()
        } else {
            editor.typeKey("v", modifierFlags: .command)
        }
    }

    /// Waits until the label matches the regular expression.
    func waitForLabel(_ element: XCUIElement, matching pattern: String, timeout: TimeInterval = 5) -> Bool {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label MATCHES %@", pattern), object: element)
        return XCTWaiter.wait(for: [expectation], timeout: timeout) == .completed
    }
}
