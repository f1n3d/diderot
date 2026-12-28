import XCTest

/// App Store screenshots (Tools/screenshots.sh): the demo space as its member Alex sees it (Tools/seed-demo.py), in
/// the language the script picks, each with the app icon theme whose color its picture has (Tools/store-pictures.py).
/// Skipped in the normal runs.
@MainActor final class ScreenshotUITests: XCTestCase {
    private var language: String { environment["DOCMOST_UITEST_SCREENSHOTS"] ?? "" }
    /// The demo pages' slug IDs by name (welcome, roadmap, sync, engineering, brand, tasks).
    private var pages: [String: String] = [:]

    override func setUpWithError() throws {
        try XCTSkipIf(language.isEmpty, "Only for Tools/screenshots.sh")
        try requireEnvironment(["DOCMOST_UITEST_SCREENSHOT_PAGES"])
        pages = try JSONDecoder().decode([String: String].self, from: Data(environment["DOCMOST_UITEST_SCREENSHOT_PAGES", default: ""].utf8))
    }

    private func launch(page: String? = nil, theme: String, _ extra: [String: String] = [:]) -> XCUIApplication {
        var launchEnvironment = extra
        if let page { launchEnvironment["DOCMOST_DEBUG_PAGE"] = pages[page] }
        return launchApp(extraEnvironment: launchEnvironment,
                         arguments: ["-appTheme", theme, "-AppleLanguages", "(\(language))", "-AppleLocale", language == "de" ? "de_DE" : "en_US"])
    }

    private func text(_ app: XCUIApplication, _ english: String, _ german: String) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", language == "de" ? german : english)).firstMatch
    }

    /// Waits until the page's engine has synced and its status says so.
    private func waitForSaved(_ app: XCUIApplication) {
        let pill = element(app, "page-status")
        XCTAssertTrue(pill.appears(within: 40), "Page didn't load")
        wait(for: [expectation(for: NSPredicate(format: "label IN %@", ["Saved", "Gespeichert"]), evaluatedWith: pill)], timeout: 30)
    }

    /// The whole screen, status bar included, as `<name>.png` in the script's folder.
    private func shoot(_ name: String, settle: TimeInterval = 1.5) {
        Thread.sleep(forTimeInterval: settle)
        let screenshot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let directory = environment["DOCMOST_SHOTS_DIR"], !directory.isEmpty {
            try? screenshot.pngRepresentation.write(to: URL(fileURLWithPath: directory).appendingPathComponent("\(name).png"))
        }
    }

    func test1_Page() {
        let app = launch(page: "welcome", theme: "sage")
        XCTAssertTrue(text(app, "Try it", "Ausprobieren").appears(within: 30), "Welcome page missing")
        waitForSaved(app)
        shoot("1-page", settle: 3)
    }

    func test2_TableAndDiagram() {
        let app = launch(page: "roadmap", theme: "stone")
        XCTAssertTrue(text(app, "Offline editing", "Offline bearbeiten").appears(within: 30), "Roadmap missing")
        waitForSaved(app)
        shoot("4-roadmap", settle: 4)
    }

    func test3_Selection() {
        let app = launch(page: "sync", theme: "slate")
        // From the last list item's first word back into the middle of the first item.
        let last = text(app, "Release notes stay short", "Release-Notes bleiben kurz")
        XCTAssertTrue(last.appears(within: 30), "Weekly Sync missing")
        // Editable once the engine has synced, as the editor tests wait for it.
        waitForSaved(app)
        last.tap()
        XCTAssertTrue(app.keyboards.firstMatch.appears(within: 10), "Editing doesn't start (on-screen keyboard off?)")
        // A fresh simulator's keyboard first explains swiping across the letters.
        let introduction = app.buttons.matching(NSPredicate(format: "label IN %@", ["Continue", "Fortfahren", "Weiter"])).firstMatch
        if introduction.appears(within: 2) { introduction.tap() }
        Thread.sleep(forTimeInterval: 1)
        // The handle at the word's start lies in the text view's insets, right above the line.
        let start = app.textViews["active-editor"].coordinate(withNormalizedOffset: .zero)
        start.withOffset(CGVector(dx: 14, dy: 12)).doubleTap()
        Thread.sleep(forTimeInterval: 1)
        let first = text(app, "The beta starts", "Die Beta startet").coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5))
        start.withOffset(CGVector(dx: 5, dy: 2)).press(forDuration: 0.1, thenDragTo: first.withOffset(CGVector(dx: 70, dy: -16)),
                                                       withVelocity: .slow, thenHoldForDuration: 0.3)
        XCTAssertTrue(element(app, "page-selection").appears(within: 5), "Nothing is selected across blocks")
        shoot("2-selection")
    }

    func test4_Comments() {
        let app = launch(page: "sync", theme: "plum", ["DOCMOST_DEBUG_ROUTE": "comments"])
        XCTAssertTrue(text(app, "Tuesday it is", "dann Dienstag").appears(within: 30), "Comments missing")
        // On the iPad the page shows behind the comments, its status too.
        waitForSaved(app)
        shoot("5-comments")
    }

    func test5_Board() {
        let app = launch(page: "tasks", theme: "moss", ["DOCMOST_DEBUG_BASE_VIEW": "Board"])
        XCTAssertTrue(element(app, "base-kanban").appears(within: 30), "Board missing")
        shoot("6-board", settle: 3)
    }

    func test7_Share() {
        let app = launch(page: "brand", theme: "slate")
        XCTAssertTrue(text(app, "Forest green", "Waldgrün").appears(within: 30), "Brand guide missing")
        waitForSaved(app)
        app.buttons["page-more"].tap()
        button(app, labels: ["Share…", "Teilen …"]).tap()
        let isPublic = app.switches["share-public"], copy = app.buttons["share-copy"]
        XCTAssertTrue(isPublic.appears(within: 15), "The sheet doesn't say whether the page is public")
        // A run that broke off leaves the page public.
        if !copy.exists { flip(isPublic) }
        XCTAssertTrue(copy.appears(within: 15), "The public page shows no link")
        shoot("3-share")
        flip(isPublic)
        button(app, labels: ["Stop Sharing", "Nicht mehr teilen"]).tap()
        XCTAssertTrue(copy.goes(within: 15), "The demo page stays public")
    }

    /// Under the row of icons (`Tools/store-pictures.py`): the demo space, where the theme's colors show most.
    func test6_Icons() {
        let app = launch(theme: "sage", ["DOCMOST_DEBUG_SPACE": language == "de" ? "produkt" : "product"])
        XCTAssertTrue(text(app, "Product Roadmap", "Produkt-Roadmap").appears(within: 30), "Demo space missing")
        shoot("7-icons", settle: 3)
    }
}
