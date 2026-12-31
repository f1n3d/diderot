import StoreKitTest
import XCTest

/// Home screen: notifications, search tab, space menus, Recently Updated and Favorites. `Tools/run-uitests.sh` seeds
/// two mentions first (test18 opens one, test31 swipes one away).
@MainActor final class HomeUITests: XCTestCase {
    private var slug: String { environment["DOCMOST_UITEST_SPACE_SLUG"] ?? "demo" }
    private var pageTitle: String { environment["DOCMOST_UITEST_PAGE_TITLE"] ?? "Editor-Test" }
    private let stamp = ProcessInfo.processInfo.environment["DOCMOST_STAMP"] ?? String(Int(Date().timeIntervalSince1970) % 100_000)

    override func setUpWithError() throws {
        try requireEnvironment()
    }

    // MARK: - Helpers

    /// Launches on the home screen; `gridLayout` (tiles) and `arguments` apply to this launch only (argument domain).
    private func launchHome(gridLayout: Bool = false, arguments: [String] = []) -> XCUIApplication {
        let app = launchApp(gridLayout: gridLayout, arguments: arguments)
        let space = app.buttons[gridLayout ? "space-tile-\(slug)" : "space-\(slug)"]
        XCTAssertTrue(space.appears(within: 30), "Home screen not loaded")
        return app
    }

    private func openSettings(_ app: XCUIApplication) {
        let menu = app.buttons["workspace-menu"]
        XCTAssertTrue(menu.appears(within: 20), "Workspace menu missing")
        let settings = button(app, labels: ["Settings", "Einstellungen"])
        for _ in 0..<3 where !settings.exists {
            menu.tap()
            _ = settings.appears(within: 3)
        }
        settings.tap()
    }

    /// Opens the settings' row with this identifier, one of those at the bottom.
    private func openSettings(_ app: XCUIApplication, row identifier: String) {
        openSettings(app)
        let row = app.buttons[identifier]
        for _ in 0..<3 where !row.isHittable {
            app.swipeUp()
        }
        row.tap()
    }

    private func waitForPage(_ app: XCUIApplication, _ message: String) {
        let status = element(app, "page-status")
        XCTAssertTrue(status.appears(within: 30), message)
    }

    // MARK: - Tests

    /// The bell opens notifications as a popover; tapping an item closes it and opens the item's page.
    func test18_ActivityPopoverOpensPage() {
        let app = launchHome()
        let bell = app.buttons["home-activity"]
        XCTAssertTrue(bell.appears(within: 10), "Bell missing")
        bell.tap()
        let entry = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'notification-'")).firstMatch
        XCTAssertTrue(entry.appears(within: 15), "No notification in the popover (Tools/seed-notifications.py)")
        snapshot(app, "18-popover")
        entry.tap()
        waitForPage(app, "Page from the notification doesn't open")
        XCTAssertFalse(entry.exists, "Popover still there after opening the page")
        snapshot(app, "18-page")
    }

    /// The Search tab opens the home screen with the search field at the top, ready to type; results replace the home
    /// screen. A result opens its page, "Back" returns to the results.
    func test19_SearchTabShowsHomeThenResults() {
        let app = launchHome()
        let searchTab = button(app, labels: ["Search", "Suche"])
        XCTAssertTrue(searchTab.appears(within: 10), "Search button missing")
        searchTab.tap()
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.appears(within: 10), "Search field doesn't appear")
        XCTAssertLessThan(field.frame.midY, app.windows.firstMatch.frame.midY, "The search field isn't at the top")
        XCTAssertTrue(app.buttons["space-\(slug)"].appears(within: 15), "Home screen missing from the Search tab")
        snapshot(app, "19-search-idle")
        field.typeText(pageTitle)
        let result = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'search-result-' AND label CONTAINS %@", pageTitle)).firstMatch
        XCTAssertTrue(result.appears(within: 20), "Result “\(pageTitle)” missing")
        let space = app.buttons["space-\(slug)"]
        if space.exists { XCTAssertFalse(space.isHittable, "Results don't replace the home screen") }
        snapshot(app, "19-search-results")
        result.tap()
        waitForPage(app, "Page from the result doesn't open")
        backButton(app).tap()
        XCTAssertTrue(result.appears(within: 10), "Results missing after “Back”")
    }

    /// Search is a tab among the others, between Spaces and Favorites. A space keeps its bottom corner free: "+" sits
    /// beside "Hierarchy | Recent", and on iPhone the Search tab hides, as the space's own search field is at the top
    /// (the iPad's tab bar keeps it). Home shows it again.
    func test114_TabsTogetherAndSpaceActionsAtTheTop() {
        let app = launchHome()
        let searchTab = button(app, labels: ["Search", "Suche"])
        XCTAssertTrue(searchTab.appears(within: 10), "Search button missing on Home")
        let spacesTab = button(app, labels: ["Spaces"]), favoritesTab = button(app, labels: ["Favorites", "Favoriten"])
        XCTAssertEqual(searchTab.frame.midY, spacesTab.frame.midY, accuracy: 4, "Search isn't in the tab bar with the others")
        XCTAssertTrue(spacesTab.frame.midX < searchTab.frame.midX && searchTab.frame.midX < favoritesTab.frame.midX,
                      "Search isn't between Spaces and Favorites")
        snapshot(app, "114-home")
        app.buttons["space-\(slug)"].tap()
        XCTAssertTrue(app.textFields["space-search"].appears(within: 20), "The space doesn't open")
        let plus = app.buttons["space-new-page"]
        XCTAssertTrue(plus.appears(within: 10), "“+” missing")
        let switcher = app.segmentedControls.firstMatch
        // Once the space has slid in and its rows have their place.
        let beside = NSPredicate { _, _ in abs(plus.frame.midY - switcher.frame.midY) <= 4 }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: beside, object: nil)], timeout: 5), .completed,
                       "“+” isn't beside “Hierarchy | Recent”: \(plus.frame), \(switcher.frame)")
        if UIDevice.current.userInterfaceIdiom == .phone {
            XCTAssertTrue(searchTab.goes(within: 5), "The Search tab still shows in the space")
        } else {
            XCTAssertTrue(searchTab.exists, "The Search tab left the iPad's tab bar in the space")
        }
        snapshot(app, "114-space")
        backButton(app).tap()
        XCTAssertTrue(searchTab.appears(within: 10), "The Search tab doesn't come back on Home")
    }

    /// ⌘N makes a page in a space also while its search results hide the "+". The untitled page then goes to the
    /// trash: left in the space, it would sit above the test page in Recent, where test50 looks for it.
    func test115_CommandNWhileSearchingASpace() {
        let app = launchHome()
        app.buttons["space-\(slug)"].tap()
        let search = app.textFields["space-search"]
        XCTAssertTrue(search.appears(within: 20), "The space doesn't open")
        search.tap()
        search.typeText(pageTitle)
        let result = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'search-result-' AND label CONTAINS %@", pageTitle)).firstMatch
        XCTAssertTrue(result.appears(within: 20), "Result “\(pageTitle)” missing in the space")
        XCTAssertFalse(app.buttons["space-new-page"].exists, "The “+” shows beside the results")
        // Out of iOS's hardware keyboard mode a first ⌘ key may only switch the mode on: again while the space shows.
        for _ in 0..<3 where search.exists {
            app.typeKey("n", modifierFlags: .command)
            _ = search.goes(within: 10)
        }
        XCTAssertTrue(element(app, "page-title").appears(within: 20), "⌘N makes no page while the results show")

        let more = app.buttons["page-more"], trashLabels = ["Move to Trash", "In den Papierkorb", "In den Papierkorb verschieben"]
        let trash = button(app, labels: trashLabels)
        XCTAssertTrue(more.appears(within: 10), "Page menu missing")
        let moreFrame = more.frame
        more.tap()
        if !trash.appears(within: 4) { more.tap() }
        XCTAssertTrue(trash.appears(within: 5), "“Move to Trash” missing from the page menu")
        trash.tap()
        assertPopover(app, at: moreFrame)
        let confirm = button(app, labels: trashLabels)
        XCTAssertTrue(confirm.appears(within: 5), "Trash confirmation missing")
        confirm.tap()
        let banner = app.staticTexts.matching(NSPredicate(format: "label IN %@", ["This page is in the trash.", "Diese Seite liegt im Papierkorb."])).firstMatch
        XCTAssertTrue(banner.appears(within: 15), "The new page didn't go to the trash")
    }

    /// Bell: swiping left marks a notification as read. With "Unread Only" (the default) it disappears and stays gone
    /// after a relaunch because the server stores it as read.
    func test31_ActivitySwipeMarksRead() {
        let unreadOnly = ["-notifications.unreadOnly", "YES"]
        var app = launchHome(arguments: unreadOnly)
        app.buttons["home-activity"].tap()
        let entries = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'notification-'"))
        XCTAssertTrue(entries.firstMatch.appears(within: 15), "No unread notification (Tools/seed-notifications.py --count 2)")
        let id = entries.firstMatch.identifier
        app.buttons[id].swipeLeft()
        let markRead = button(app, labels: ["Mark as Read", "Gelesen"])
        if markRead.appears(within: 2) { markRead.tap() }
        XCTAssertTrue(app.buttons[id].goes(within: 5), "Swiped notification stays in “Unread Only”")
        snapshot(app, "31-swiped")

        app.terminate()
        app = launchHome(arguments: unreadOnly)
        app.buttons["home-activity"].tap()
        // The popover has loaded once an item or the empty state shows.
        let empty = app.staticTexts.matching(NSPredicate(format: "label IN %@", ["No unread notifications", "Keine ungelesenen Benachrichtigungen"])).firstMatch
        for _ in 0..<30 where !(entries.firstMatch.exists || empty.exists) { Thread.sleep(forTimeInterval: 0.5) }
        XCTAssertTrue(entries.firstMatch.exists || empty.exists, "Notifications don't load after relaunch")
        XCTAssertFalse(app.buttons[id].exists, "Notification is unread again after relaunch")
        snapshot(app, "31-reopened")
    }

    /// A long press on a space tile opens the same menu as "…" in the list view.
    func test20_SpaceTileContextMenu() {
        let app = launchHome(gridLayout: true)
        app.buttons["space-tile-\(slug)"].press(forDuration: 1.2)
        let copy = button(app, labels: ["Copy Link", "Link kopieren"])
        XCTAssertTrue(copy.appears(within: 5), "Long press on the tile shows no menu")
        snapshot(app, "20-tile-menu")
        copy.tap()
        XCTAssertTrue(copy.goes(within: 5), "Menu doesn't close")
    }

    /// The list card also shows the menu on long press.
    func test21_SpaceCardContextMenu() {
        let app = launchHome()
        app.buttons["space-\(slug)"].press(forDuration: 1.2)
        let copy = button(app, labels: ["Copy Link", "Link kopieren"])
        XCTAssertTrue(copy.appears(within: 5), "Long press on the card shows no menu")
        snapshot(app, "21-card-menu")
        copy.tap()
        XCTAssertTrue(copy.goes(within: 5), "Menu doesn't close")
    }

    /// The first row whose label begins with `title` in the list on the screen, once it stays put where it can be
    /// tapped; nil if it doesn't by `timeout`. Till then the list moves down, or `upward`, by less than a screen and
    /// without momentum, so no row passes unseen: a List keeps only the rows near the visible ones in the accessibility
    /// tree. Never at the list's top, where pulling would refresh it: test51 checks that the list reloads by itself.
    /// In a whole run the rename tests' pages sit far down Recently Updated, below the pages the tests before them
    /// updated; after "Back" a renamed page leads the list, which stays where it was scrolled to for opening the page
    /// (November 16, 2026: test47 and test51 found nothing there).
    private func listRow(_ app: XCUIApplication, beginningWith title: String, upward: Bool = false, timeout: TimeInterval) -> XCUIElement? {
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
        let list = app.collectionViews.firstMatch
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if row.appears(within: 1) {
                // Asked once the row stays put: caught between two layouts, `isHittable` fails the test.
                let frame = row.frame
                Thread.sleep(forTimeInterval: 0.1)
                if row.frame == frame, row.isHittable { return row }
            }
            guard list.exists else { continue }
            // At the top the first row lies below the navigation bar; scrolled, the rows above reach under it.
            let top = list.buttons.element(boundBy: 0)
            if upward, top.exists, top.frame.minY >= app.navigationBars.firstMatch.frame.maxY { continue }
            let start = list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: upward ? 300 : -300)),
                        withVelocity: .slow, thenHoldForDuration: 0.1)
        }
        return nil
    }

    /// Opens the page whose title begins with `title` from the list on the screen (Recently Updated, Favorites),
    /// scrolling to its row, and waits until its title field shows `title`.
    @discardableResult
    private func openPage(_ app: XCUIApplication, _ title: String, from list: String = "Recently Updated") -> XCUIElement {
        let row = listRow(app, beginningWith: title, timeout: 30)
        XCTAssertNotNil(row, "“\(title)” missing from \(list)")
        row?.tap()
        let field = app.textFields["page-title"]
        XCTAssertTrue(field.appears(within: 30), "“\(title)” doesn't open")
        wait(for: [expectation(for: NSPredicate(format: "value == %@", title), evaluatedWith: field)], timeout: 15)
        return field
    }

    /// A tab's button in the tab bar. A list scrolled down folds the bar to the tab in use (`tabBarMinimizeBehavior`),
    /// and the other tabs leave the accessibility tree until a tap on that tab unfolds the bar (eight slow drags back
    /// to the list's top didn't, on iOS 27.0). A bar without the tab is a folded one: its first button is tapped, again
    /// if the tap came while the bar was moving. In a whole run test48 scrolls Recently Updated to its page's row
    /// (`listRow`), and found no "Favorites" after "Back" (November 16, 2026).
    private func tab(_ app: XCUIApplication, labels: [String]) -> XCUIElement {
        let tab = button(app, labels: labels)
        let bar = app.tabBars.firstMatch
        XCTAssertTrue(bar.appears(within: 10), "No tab bar")
        for _ in 0..<3 where !tab.exists {
            bar.buttons.firstMatch.tap()
            _ = tab.appears(within: 3)
        }
        XCTAssertTrue(tab.exists, "The tab bar shows no “\(labels[0])”")
        return tab
    }

    /// Puts `title` in place of the page's title, all of it: a double tap selects the title, a single word, and the
    /// typed text replaces it. Return (`save`) saves it; without, the field keeps its focus. A tap at the field's end
    /// and a fixed pause used to place the caret for appending; on November 12, 2026 test51's title came out unsaved
    /// that way, cause unknown.
    private func retitle(_ field: XCUIElement, to title: String, save: Bool) {
        field.tap()
        let focused = NSPredicate { _, _ in (field.value(forKey: "hasKeyboardFocus") as? Bool) == true }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: focused, object: nil)], timeout: 5), .completed,
                       "The title field takes no focus")
        field.doubleTap()
        field.typeText(title + (save ? "\n" : ""))
        XCTAssertEqual(field.value as? String, title, "The title field shows another title than the one typed")
    }

    // The rename tests below each have a page of their own under "Fixtures", which `Tools/run-uitests.sh` names back
    // every run: a test that fails halfway leaves only its own page renamed.

    /// Recently Updated reloads when shown again, like the web: a page renamed after opening it from the list shows
    /// its new title after "Back".
    func test51_RecentlyUpdatedShowsRename() {
        let app = launchHome()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'All'")).firstMatch.tap()
        let renamed = "Umbenennen51x\(stamp)"
        retitle(openPage(app, "Umbenennen51"), to: renamed, save: true)
        XCTAssertTrue(app.navigationBars[renamed].appears(within: 15), "Title “\(renamed)” wasn't saved")
        backButton(app).tap()
        let shown = listRow(app, beginningWith: renamed, upward: true, timeout: 20) != nil
        snapshot(app, "51-after-back")
        XCTAssertTrue(shown, "Recently Updated doesn't show “\(renamed)” after “Back”")
    }

    /// "Back" while the title is still being edited saves it, like the web's save on navigation.
    func test47_BackSavesTitle() {
        let app = launchHome()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'All'")).firstMatch.tap()
        let renamed = "Umbenennen47x\(stamp)"
        // No Return: the field keeps its focus.
        retitle(openPage(app, "Umbenennen47"), to: renamed, save: false)
        backButton(app).tap()
        // By its new title: the old one stays at its place until the list has reloaded and moved the page to the top.
        let row = listRow(app, beginningWith: renamed, upward: true, timeout: 20)
        XCTAssertNotNil(row, "Recently Updated doesn't show “\(renamed)” after “Back”: the title typed before wasn't saved")
        row?.tap()
        let saved = app.navigationBars[renamed].appears(within: 15)
        snapshot(app, "47-reopened")
        XCTAssertTrue(saved, "Title typed before “Back” wasn't saved")
    }

    /// Favorites reload when shown again, like Recently Updated (test51). Adds its page through the page menu, renames
    /// it, and removes the favorite again before asserting (the script removes it at each run's start too).
    func test48_FavoritesShowRename() {
        let app = launchHome()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'All'")).firstMatch.tap()
        let original = "Umbenennen48", renamed = "Umbenennen48x\(stamp)"
        func pageMenu(_ labels: [String]) {
            app.buttons["page-more"].tap()
            let item = button(app, labels: labels)
            XCTAssertTrue(item.appears(within: 5), "Page menu shows no “\(labels[0])”")
            item.tap()
        }
        openPage(app, original)
        pageMenu(["Add to Favorites", "Zu Favoriten hinzufügen"])
        backButton(app).tap()
        tab(app, labels: ["Favorites", "Favoriten"]).tap()
        retitle(openPage(app, original, from: "Favorites"), to: renamed, save: true)
        XCTAssertTrue(app.navigationBars[renamed].appears(within: 15), "Title “\(renamed)” wasn't saved")
        backButton(app).tap()
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", original)).firstMatch
        let shown = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", renamed)).firstMatch.appears(within: 10)
        snapshot(app, "48-after-back")
        openPage(app, renamed, from: "Favorites")
        pageMenu(["Remove from Favorites", "Aus Favoriten entfernen"])
        backButton(app).tap()
        // Also waits for the removal to reach the server before the app ends.
        let removed = row.goes(within: 10)
        XCTAssertTrue(shown, "Favorites still show the old title after “Back”")
        XCTAssertTrue(removed, "“\(renamed)” is still a favorite")
    }

    /// The trash confirmation shows at the tree row's "…" and at the long-pressed row in "Recent", not at a fixed spot
    /// at the top (regression). Closed without choosing, so nothing is deleted.
    func test50_TrashConfirmationAtRow() {
        let app = launchHome()
        let space = app.buttons["space-\(slug)"]
        space.tap()
        // Home's rows have a "…" too, and the tree's can't be tapped while it slides in.
        XCTAssertTrue(space.goes(within: 20), "Home screen still there")
        let menus = app.buttons.matching(NSPredicate(format: "label IN %@", ["More", "Mehr"]))
        XCTAssertTrue(menus.firstMatch.appears(within: 20), "Page tree missing")
        guard let menu = menus.allElementsBoundByIndex.first(where: \.isHittable) else { return XCTFail("No “…” in the page tree") }
        let menuFrame = menu.frame
        menu.tap()
        let trash = button(app, labels: ["Move to Trash", "In den Papierkorb"])
        XCTAssertTrue(trash.appears(within: 5), "“Move to Trash” missing from the row menu")
        trash.tap()
        assertPopover(app, at: menuFrame)
        snapshot(app, "50-tree")
        dismissPopover(app)

        button(app, labels: ["Recent", "Zuletzt"]).tap()
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", pageTitle)).firstMatch
        XCTAssertTrue(row.appears(within: 20), "“\(pageTitle)” missing from Recent")
        // Pages other tests changed since can have pushed it below the screen.
        for _ in 0..<3 where !row.isHittable { app.swipeUp(velocity: .slow) }
        let rowFrame = row.frame
        row.press(forDuration: 1.2)
        XCTAssertTrue(trash.appears(within: 5), "Long press on the row shows no “Move to Trash”")
        trash.tap()
        assertPopover(app, at: rowFrame)
        snapshot(app, "50-recent")
        dismissPopover(app)
    }

    /// The settings name the server's Docmost version and those the app supports, here on a newer server (debug override),
    /// where pages are read-only.
    func test142_SettingsNameSupportedVersions() {
        let app = launchApp(extraEnvironment: ["DOCMOST_DEBUG_SERVER_VERSION": "99.0.0"])
        openSettings(app)
        // `LabeledContent` merges label and value into one element.
        let version = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "99.0.0")).firstMatch
        XCTAssertTrue(version.appears(within: 10), "The settings don't show the server's version")
        let supported = element(app, "settings-supported-versions")
        XCTAssertTrue(supported.appears(within: 5), "The settings don't say which versions the app supports")
        XCTAssertTrue(supported.label.contains("0.96") && supported.label.contains("0.99.0"), "They say “\(supported.label)”")
        snapshot(app, "142-supported-versions")
    }

    /// Settings › Licenses lists the app's license and those of the bundled libraries, each with its text.
    func test59_Licenses() {
        let app = launchHome()
        openSettings(app, row: "settings-licenses")
        XCTAssertTrue(app.staticTexts["Diderot"].appears(within: 10), "The app's own license missing")
        let tiptap = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "@tiptap/core")).firstMatch
        XCTAssertTrue(tiptap.appears(within: 5), "TipTap missing from the licenses")
        snapshot(app, "59-licenses")
        tiptap.tap()
        let text = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Permission is hereby granted")).firstMatch
        XCTAssertTrue(text.appears(within: 5), "TipTap's license text missing")
    }

    /// Settings › Support Diderot: three tips with their prices, from StoreKit's test store (Tips.storekit). One is
    /// bought, twice, as a tip can be; with "Ask to Buy" on, the page says that it waits.
    func test134_Tip() throws {
        // The test store is the app's, which has to be installed for it: a fresh simulator gets it with its first launch.
        _ = launchHome()
        let store = try SKTestSession(configurationFileNamed: "Tips")
        store.resetToDefaultState()
        store.clearTransactions()
        store.disableDialogs = true
        let app = launchHome()
        openSettings(app, row: "settings-tips")
        for price in ["5,99", "10,99"] {
            XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", price)).firstMatch.appears(within: 20), "\(price) missing")
        }
        snapshot(app, "134-tips")
        let tip = { (price: String) in app.buttons.matching(NSPredicate(format: "label CONTAINS %@", price)).firstMatch }
        // The toast is a button: with VoiceOver it stays until a double-tap dismisses it.
        let thanks = app.buttons.matching(NSPredicate(format: "label IN %@", ["Thank you for your support!", "Danke für deine Unterstützung!"])).firstMatch
        // The second thanks come as the first ones still slide out, and used to stay.
        for price in ["2,99", "5,99"] {
            tip(price).tap()
            XCTAssertTrue(thanks.appears(within: 10), "No thanks for \(price)")
            XCTAssertTrue(thanks.goes(within: 10), "The thanks for \(price) stay")
        }
        XCTAssertEqual(Set(store.allTransactions().map(\.productIdentifier)), ["io.github.f1n3d.diderot.tip.small", "io.github.f1n3d.diderot.tip.medium"])
        // Approved later, on the page or away from it: the thanks come as well. The test store sometimes still takes a
        // finished tip for unfinished and gives it out again instead of a new one, so it forgets them first.
        store.clearTransactions()
        store.askToBuyEnabled = true
        let waits = app.buttons.matching(NSPredicate(format: "label IN %@", ["Your tip is waiting for approval.", "Dein Trinkgeld wartet noch auf die Genehmigung."])).firstMatch
        for (price, leaves) in [("10,99", false), ("5,99", true)] {
            tip(price).tap()
            XCTAssertTrue(waits.appears(within: 10), "Nothing says that \(price) waits")
            if leaves { app.buttons["BackButton"].firstMatch.tap() }
            let asked = try XCTUnwrap(store.allTransactions().first(where: \.pendingAskToBuyConfirmation))
            try store.approveAskToBuyTransaction(identifier: asked.identifier)
            if leaves { app.buttons["settings-tips"].tap() }
            XCTAssertTrue(thanks.appears(within: 10), "No thanks for \(price) once approved")
            XCTAssertTrue(thanks.goes(within: 10), "The thanks for \(price) stay")
        }
        store.resetToDefaultState()
    }

    // MARK: - Docmost 0.98 (`PORT=3002 Tools/run-uitests.sh`; skipped on older servers)

    /// A user mention in a comment opens the person's profile on the page's stack, and the comments make way; a space
    /// on the profile opens. Test-Kollegin's comments on the test page mention the admin (`Tools/seed-notifications.py`),
    /// who made the test page this run, in the test space.
    func test111_MentionOpensProfile() throws {
        try requireDocmost098()
        let app = launchApp(extraEnvironment: environment.filter { ["DOCMOST_DEBUG_PAGE", "DOCMOST_DEBUG_SPACE"].contains($0.key) })
        waitForPage(app, "The test page doesn't open")
        let comments = app.buttons["page-comments"]
        XCTAssertTrue(comments.appears(within: 10), "Comments button missing")
        comments.tap()
        // The one in the sheet: the page below it stays in the tree.
        let mentions = app.links.matching(NSPredicate(format: "label BEGINSWITH '@'"))
        XCTAssertTrue(mentions.firstMatch.appears(within: 10), "No mention in Test-Kollegin's comments (Tools/seed-notifications.py)")
        (mentions.allElementsBoundByIndex.first(where: \.isHittable) ?? mentions.firstMatch).tap()
        let header = element(app, "profile-header")
        XCTAssertTrue(header.appears(within: 15), "The mention doesn't open the profile")
        XCTAssertTrue(element(app, "comments-sheet").goes(within: 5), "The comments stay over the profile")
        let email = environment["DOCMOST_DEBUG_EMAIL"] ?? ""
        XCTAssertTrue(header.label.contains(email), "The profile isn't the admin's: “\(header.label)”")
        let page = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'profile-page-' AND label CONTAINS %@", pageTitle)).firstMatch
        XCTAssertTrue(page.appears(within: 15), "“\(pageTitle)” missing from the admin's recent pages")
        snapshot(app, "111-profile")
        let space = app.buttons["profile-space-\(slug)"]
        for _ in 0..<5 where !space.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(space.isHittable, "“\(slug)” missing from the spaces on the profile")
        space.tap()
        XCTAssertTrue(app.textFields["space-search"].appears(within: 20), "A space on the profile doesn't open")
    }

    /// Every public page in one list, as in the web's settings: "Geteilt<stamp>", which the script shares, opens from
    /// there with its "Public" badge, and its share ends from there.
    func test135_SharedPages() {
        let app = launchHome()
        let menu = app.buttons["workspace-menu"]
        XCTAssertTrue(menu.appears(within: 20), "Workspace menu missing")
        let item = button(app, labels: ["Shared Pages", "Geteilte Seiten"])
        for _ in 0..<3 where !item.exists {
            menu.tap()
            _ = item.appears(within: 3)
        }
        item.tap()
        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'shared-' AND label CONTAINS %@", "Geteilt\(stamp)")).firstMatch
        XCTAssertTrue(row.appears(within: 15), "The shared page is missing from the list")
        let more = app.buttons["shared-more-" + row.identifier.dropFirst("shared-".count)]
        snapshot(app, "135-list")
        row.tap()
        XCTAssertTrue(app.buttons["page-public-badge"].appears(within: 20), "The public page has no “Public” badge")
        snapshot(app, "135-badge")
        backButton(app).tap()
        XCTAssertTrue(more.appears(within: 10), "“Back” from the page doesn't return to the list")
        more.tap()
        let stop = button(app, labels: ["Stop Sharing", "Nicht mehr teilen"])
        XCTAssertTrue(stop.appears(within: 5), "The list can't end a share")
        stop.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label IN %@", ["Stop sharing this page publicly?", "Diese Seite nicht mehr öffentlich teilen?"])).firstMatch.appears(within: 5),
                      "Ending a share doesn't ask")
        stop.tap()
        XCTAssertTrue(row.goes(within: 15), "The page stays in the list after its share ended")
    }

    /// My Profile leads to the account: an email turned off there is off on the server (the script turns it on again), the
    /// name asks for a new one, and the second sign-in step shows its key without turning anything on.
    func test136_EditAccount() {
        let app = launchHome()
        openFromWorkspaceMenu(app, ["My Profile", "Mein Profil"])
        let edit = app.buttons["profile-edit"]
        XCTAssertTrue(edit.appears(within: 10), "My Profile has no “Edit Account”")
        edit.tap()
        let name = app.buttons["account-name"]
        XCTAssertTrue(name.appears(within: 10), "The account doesn't open")
        XCTAssertTrue(app.buttons["change-picture"].exists, "The account has no picture to change")
        snapshot(app, "136-account")
        name.tap()
        XCTAssertTrue(app.alerts.textFields.firstMatch.appears(within: 5), "The name asks for no new one")
        button(app, labels: ["Cancel", "Abbrechen"]).tap()

        // The server without the license feature has no such row.
        let twoFactor = app.buttons["account-mfa"]
        if twoFactor.exists {
            twoFactor.tap()
            let setUp = app.buttons["mfa-set-up"]
            XCTAssertTrue(setUp.appears(within: 10), "The second step can't be set up")
            setUp.tap()
            XCTAssertTrue(app.buttons["mfa-key"].appears(within: 10), "The key for the authenticator app is missing")
            XCTAssertFalse(app.buttons["mfa-turn-on"].isEnabled, "The second step turns on without a code")
            snapshot(app, "136-two-factor")
            button(app, labels: ["Cancel", "Abbrechen"]).tap()
            backButton(app).tap()
        }

        let email = app.switches["email-comment.resolved"]
        for _ in 0..<4 where !email.isHittable { app.swipeUp() }
        XCTAssertEqual(email.value as? String, "1", "The email isn't on at first")
        flip(email)
        let off = expectation(for: NSPredicate(format: "value == '0' AND isEnabled == true"), evaluatedWith: email)
        wait(for: [off], timeout: 10)
        snapshot(app, "136-emails")
        app.buttons["account-done"].tap()
        XCTAssertTrue(edit.appears(within: 5), "“Done” doesn't close the account")
    }

    /// An admin makes a group, adds a member and invites someone; the invitation is taken back. The script then looks for the
    /// group with its member and deletes it.
    func test137_GroupsAndInvitations() throws {
        let stamp = try XCTUnwrap(environment["DOCMOST_STAMP"])
        let app = launchHome()
        openFromWorkspaceMenu(app, ["Groups", "Gruppen"])
        let new = app.buttons["group-new"]
        XCTAssertTrue(new.appears(within: 10), "An admin can't make a group")
        new.tap()
        let name = app.textFields["group-name"]
        XCTAssertTrue(name.appears(within: 5), "The new group asks for no name")
        name.tap()
        name.typeText("Gruppe\(stamp)")
        app.buttons["change-save"].tap()
        let group = app.buttons["group-Gruppe\(stamp)"]
        for _ in 0..<4 where !group.appears(within: 5) { app.swipeUp() }
        group.tap()
        let add = app.buttons["group-add"]
        XCTAssertTrue(add.appears(within: 10), "The group doesn't open")
        add.tap()
        let person = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'choose-'")).firstMatch
        XCTAssertTrue(person.appears(within: 10), "Nobody to add")
        person.tap()
        snapshot(app, "137-add-members")
        app.buttons["change-save"].tap()
        let member = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'group-member-more-'")).firstMatch
        XCTAssertTrue(member.appears(within: 10), "The added member isn't in the group")
        snapshot(app, "137-group")
        backButton(app).tap()
        XCTAssertTrue(new.appears(within: 5))
        backButton(app).tap()

        openFromWorkspaceMenu(app, ["Members", "Mitglieder"])
        let invite = app.buttons["members-invite"]
        XCTAssertTrue(invite.appears(within: 10), "An admin can't invite")
        invite.tap()
        let emails = app.descendants(matching: .any).matching(identifier: "invite-emails").firstMatch
        XCTAssertTrue(emails.appears(within: 5), "The invitation asks for no address")
        emails.tap()
        emails.typeText("gast\(stamp)@example.com")
        snapshot(app, "137-invite")
        app.buttons["change-save"].tap()
        let invitation = app.buttons["invitation-more-gast\(stamp)@example.com"]
        XCTAssertTrue(invitation.appears(within: 10), "The invitation isn't listed")
        snapshot(app, "137-members")
        invitation.tap()
        let revoke = button(app, labels: ["Revoke Invitation", "Einladung zurückziehen"])
        XCTAssertTrue(revoke.appears(within: 5))
        revoke.tap()
        XCTAssertTrue(invitation.goes(within: 10), "The invitation stays")
    }

    /// The workspace's settings for an admin: turning public sharing off asks first, as it ends every public link.
    func test138_WorkspaceSettings() {
        let app = launchHome()
        openFromWorkspaceMenu(app, ["Workspace Settings", "Workspace-Einstellungen"])
        XCTAssertTrue(app.buttons["workspace-name"].appears(within: 10), "The workspace's settings don't open")
        snapshot(app, "138-workspace")
        // A server without the license feature has no such switch.
        let sharing = app.switches["workspace-disablePublicSharing"]
        guard sharing.exists, sharing.value as? String == "1" else { return }
        flip(sharing)
        XCTAssertTrue(button(app, labels: ["Turn Off", "Ausschalten"]).appears(within: 5), "Public sharing goes off without a question")
        snapshot(app, "138-question")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12)).tap()
        XCTAssertTrue(button(app, labels: ["Turn Off", "Ausschalten"]).goes(within: 5))
        XCTAssertEqual(sharing.value as? String, "1", "Public sharing went off unasked")
    }

    /// An admin writes an announcement for later, takes it back and deletes it. It never shows to anyone meanwhile.
    func test140_AnnouncementFromStartToEnd() throws {
        let stamp = try XCTUnwrap(environment["DOCMOST_STAMP"])
        let app = launchHome()
        // A server without the license feature has no announcements.
        guard openWorkspaceSetting(app, "workspace-announcements") else { return }
        let new = app.buttons["announcement-new"]
        XCTAssertTrue(new.appears(within: 10), "The announcements don't open")
        new.tap()
        let title = app.textFields["announcement-title"]
        XCTAssertTrue(title.appears(within: 5), "The new announcement asks for no title")
        title.tap()
        title.typeText("Wartung\(stamp)")
        let message = app.textViews["announcement-message"]
        message.tap()
        message.typeText("Am Freitag ")
        let bold = button(app, labels: ["Bold", "Fett"])
        bold.tap()
        XCTAssertTrue(bold.wait(for: \.isSelected, toEqual: true, timeout: 3), "Bold isn't marked active after toggling")
        message.typeText("Ruhe")
        app.swipeUp()
        let later = app.switches.matching(NSPredicate(format: "label IN {'Starts Later', 'Beginnt später'}")).firstMatch
        for _ in 0..<3 where !(later.appears(within: 2) && later.isHittable) { app.swipeUp() }
        flip(later)
        app.buttons["change-save"].tap()
        let more = app.buttons["announcement-more-Wartung\(stamp)"]
        XCTAssertTrue(more.appears(within: 10), "The announcement isn't listed")
        snapshot(app, "140-list")
        more.tap()
        button(app, labels: ["Archive", "Archivieren"]).tap()
        let archived = app.staticTexts.matching(NSPredicate(format: "label IN {'Archived', 'Archiviert'}")).firstMatch
        XCTAssertTrue(archived.appears(within: 10), "The announcement isn't archived")
        more.tap()
        button(app, labels: ["Delete…", "Löschen …"]).tap()
        let delete = button(app, labels: ["Delete", "Löschen"])
        XCTAssertTrue(delete.appears(within: 5), "The announcement goes without a question")
        delete.tap()
        XCTAssertTrue(more.goes(within: 10), "The announcement stays")
    }

    /// An API key shows once, can't be selected (the system's "Copy" would hand it to the person's other devices), is
    /// listed and revoked, and the log says so.
    func test141_APIKeyAndActivityLog() throws {
        let stamp = try XCTUnwrap(environment["DOCMOST_STAMP"])
        let app = launchHome()
        // A server without the license feature has no keys.
        guard openWorkspaceSetting(app, "workspace-api-keys") else { return }
        let new = app.buttons["api-key-new"]
        XCTAssertTrue(new.appears(within: 10), "The API keys don't open")
        new.tap()
        let name = app.textFields["api-key-name"]
        XCTAssertTrue(name.appears(within: 5), "The new key asks for no name")
        name.tap()
        name.typeText("Test\(stamp)")
        app.buttons["change-save"].tap()
        let done = app.buttons["api-key-done"]
        XCTAssertTrue(done.appears(within: 10), "The new key doesn't show")
        app.staticTexts["api-key-token"].press(forDuration: 1.2)
        XCTAssertFalse(app.menuItems.firstMatch.appears(within: 2), "The key can be selected")
        done.tap()
        let more = app.buttons["api-key-more-Test\(stamp)"]
        XCTAssertTrue(more.appears(within: 10), "The new key isn't listed")
        more.tap()
        button(app, labels: ["Revoke…", "Widerrufen …"]).tap()
        let revoke = button(app, labels: ["Revoke", "Widerrufen"])
        XCTAssertTrue(revoke.appears(within: 5), "The key goes without a question")
        revoke.tap()
        XCTAssertTrue(more.goes(within: 10), "The key stays")
        backButton(app).tap()
        guard openWorkspaceSetting(app, "workspace-audit", opens: false) else { return }
        let entry = app.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'audit-api_key.deleted' AND label CONTAINS %@", "Test\(stamp)")).firstMatch
        XCTAssertTrue(entry.appears(within: 10), "The log doesn't name the revoked key")
        snapshot(app, "141-log")
    }

    /// Opens a row of the workspace's settings; false where the server's license doesn't have it.
    private func openWorkspaceSetting(_ app: XCUIApplication, _ identifier: String, opens: Bool = true) -> Bool {
        if opens { openFromWorkspaceMenu(app, ["Workspace Settings", "Workspace-Einstellungen"]) }
        XCTAssertTrue(button(app, labels: ["More Settings on the Web", "Weitere Einstellungen im Web"]).exists
            || app.buttons["workspace-name"].appears(within: 10), "The workspace's settings don't open")
        let row = app.buttons[identifier]
        for _ in 0..<4 where !(row.appears(within: 2) && row.isHittable) { app.swipeUp() }
        guard row.exists else { return false }
        row.tap()
        return true
    }

    /// An admin makes a space, gives someone access and turns its export off, then deletes it: first to the deleted spaces,
    /// then for good, which asks for its name.
    func test139_SpaceFromStartToEnd() throws {
        let stamp = try XCTUnwrap(environment["DOCMOST_STAMP"])
        let app = launchHome()
        let create = app.buttons["space-create"]
        XCTAssertTrue(create.appears(within: 20), "An admin can't make a space")
        create.tap()
        let name = app.textFields["space-name-field"]
        XCTAssertTrue(name.appears(within: 5), "The new space asks for no name")
        name.tap()
        name.typeText("Bereich \(stamp)")
        XCTAssertEqual(app.textFields["space-slug"].value as? String, "bereich-\(stamp)", "The address doesn't follow the name")
        app.buttons["change-save"].tap()
        let settings = app.buttons["space-settings"]
        XCTAssertTrue(settings.appears(within: 15), "The new space doesn't open")
        settings.tap()

        let members = app.buttons["space-members"]
        XCTAssertTrue(members.appears(within: 10), "The settings don't open")
        members.tap()
        let add = app.buttons["space-members-add"]
        XCTAssertTrue(add.appears(within: 10), "The space's admin can't add anyone")
        add.tap()
        let person = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'choose-' AND NOT identifier BEGINSWITH 'choose-group-'")).firstMatch
        XCTAssertTrue(person.appears(within: 10), "Nobody to add")
        person.tap()
        snapshot(app, "139-add")
        app.buttons["change-save"].tap()
        let more = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'space-member-more-'"))
        XCTAssertTrue(more.element(boundBy: 1).appears(within: 10), "The added person isn't listed")
        snapshot(app, "139-members")
        backButton(app).tap()

        // A server without the license feature has no such switch.
        let export = app.switches["space-disableExport"]
        XCTAssertTrue(app.buttons["space-home"].appears(within: 5))
        if export.exists {
            flip(export)
            XCTAssertTrue(app.buttons["space-export"].goes(within: 10), "Export stays although it is off")
        }
        snapshot(app, "139-settings")
        app.swipeUp()
        app.buttons["space-delete"].tap()
        let delete = button(app, labels: ["Delete", "Löschen"])
        XCTAssertTrue(delete.appears(within: 5), "The space goes without a question")
        snapshot(app, "139-question")
        delete.tap()
        XCTAssertTrue(create.appears(within: 10), "Deleting doesn't lead back to the spaces")

        openFromWorkspaceMenu(app, ["Workspace Settings", "Workspace-Einstellungen"])
        let deleted = button(app, labels: ["Deleted Spaces", "Gelöschte Bereiche"])
        for _ in 0..<3 where !(deleted.appears(within: 3) && deleted.isHittable) { app.swipeUp() }
        deleted.tap()
        let entry = app.buttons["deleted-space-more-bereich-\(stamp)"]
        XCTAssertTrue(entry.appears(within: 10), "The space isn't among the deleted ones")
        entry.tap()
        button(app, labels: ["Delete Permanently…", "Endgültig löschen …"]).tap()
        let typed = app.alerts.textFields.firstMatch
        XCTAssertTrue(typed.appears(within: 5), "Deleting for good doesn't ask for the name")
        let forGood = button(app, labels: ["Delete Permanently", "Endgültig löschen"])
        XCTAssertFalse(forGood.isEnabled, "It goes for good without its name")
        typed.tap()
        typed.typeText("Bereich \(stamp)")
        snapshot(app, "139-for-good")
        forGood.tap()
        // The alert moves up as the keyboard comes; a tap during that move misses the button.
        if !typed.goes(within: 3) { forGood.tap() }
        XCTAssertTrue(entry.goes(within: 10), "The space stays")
    }

    /// The workspace menu's item; the menu may still be animating at the first tap.
    private func openFromWorkspaceMenu(_ app: XCUIApplication, _ labels: [String]) {
        let menu = app.buttons["workspace-menu"]
        XCTAssertTrue(menu.appears(within: 20), "Workspace menu missing")
        let item = button(app, labels: labels)
        for _ in 0..<3 where !item.exists {
            menu.tap()
            _ = item.appears(within: 3)
        }
        item.tap()
    }

    /// Members open their profile: the admin's own lists the test page, which opens from there and leads back to the
    /// profile; Test-Kollegin's shows her email and the test space, which both share (the script adds her to it).
    func test112_MemberOpensProfile() throws {
        try requireDocmost098()
        let app = launchHome()
        let menu = app.buttons["workspace-menu"]
        XCTAssertTrue(menu.appears(within: 20), "Workspace menu missing")
        let members = button(app, labels: ["Members", "Mitglieder"])
        for _ in 0..<3 where !members.exists {
            menu.tap()
            _ = members.appears(within: 3)
        }
        members.tap()
        func member(_ email: String) -> XCUIElement {
            app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'member-' AND label CONTAINS %@", email)).firstMatch
        }
        let admin = member(environment["DOCMOST_DEBUG_EMAIL"] ?? "")
        XCTAssertTrue(admin.appears(within: 15), "The admin's row missing from the members, or it opens nothing")
        admin.tap()
        let header = element(app, "profile-header")
        XCTAssertTrue(header.appears(within: 15), "A member doesn't open their profile")
        let page = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'profile-page-' AND label CONTAINS %@", pageTitle)).firstMatch
        XCTAssertTrue(page.appears(within: 15), "“\(pageTitle)” missing from the admin's recent pages")
        page.tap()
        waitForPage(app, "A recent page doesn't open")
        backButton(app).tap()
        XCTAssertTrue(header.appears(within: 10), "“Back” from the page doesn't return to the profile")
        backButton(app).tap()

        let colleague = member("kollegin@docmost.local")
        XCTAssertTrue(colleague.appears(within: 10), "Test-Kollegin missing from the members (Tools/seed-notifications.py)")
        colleague.tap()
        XCTAssertTrue(header.appears(within: 15), "Test-Kollegin's row doesn't open her profile")
        XCTAssertTrue(header.label.contains("kollegin@docmost.local"), "The profile isn't Test-Kollegin's: “\(header.label)”")
        let shared = app.buttons["profile-space-\(slug)"]
        for _ in 0..<5 where !shared.isHittable {
            app.swipeUp()
        }
        snapshot(app, "112-member-profile")
        XCTAssertTrue(shared.isHittable, "“\(slug)” missing from the spaces both share")
    }
}
