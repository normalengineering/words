import XCTest

/// End-to-end flows against a seeded test dictionary (see `UITestSupport`).
@MainActor
final class WordsUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        app = XCUIApplication()
    }

    private func launch(_ arguments: [String] = []) {
        app.launchArguments = ["-uitest"] + arguments
        app.launch()
    }

    private func screenshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// On iOS 26 the other tabs collapse into one button while Search is selected.
    private func openTab(_ name: String) {
        let tab = app.tabBars.buttons[name]
        if !tab.waitForExistence(timeout: 2) {
            app.tabBars.buttons.matching(NSPredicate(format: "value == 'Collapsed'")).firstMatch.tap()
        }
        XCTAssertTrue(tab.waitForExistence(timeout: 5))
        tab.tap()
        // A tap during a push animation can be dropped; make sure the tab actually changed.
        if !tab.isSelected { tab.tap() }
    }

    /// iOS 26 shows a Close (✕) button on sheets; earlier versions show Done.
    private func closeSheet() {
        let close = app.buttons["Close"].firstMatch
        if close.exists { close.tap() } else { app.buttons["Done"].firstMatch.tap() }
    }

    private func definitionText(_ text: String) -> XCUIElement {
        app.webViews.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }

    /// Taps a switch. Some iOS versions only respond to a tap on the switch inside the toggle.
    private func flip(_ toggle: XCUIElement) {
        let before = toggle.value as? String
        toggle.tap()
        if toggle.value as? String == before { toggle.switches.firstMatch.tap() }
    }

    private func search(_ text: String) {
        let field = app.descendants(matching: .any).matching(identifier: "search.field").firstMatch
        if !field.waitForExistence(timeout: 5) {
            app.tabBars.buttons["Search"].tap()
        }
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText(text)
    }

    func testSearchShowsSuggestionsAndOpensEntry() {
        launch()
        screenshot("01-search-empty")

        search("ap")
        let apple = app.buttons["apple"].firstMatch
        XCTAssertTrue(apple.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["apricot"].exists)
        XCTAssertFalse(app.buttons["pear"].exists)
        screenshot("02-search-results")

        apple.tap()
        XCTAssertTrue(definitionText("round fruit").waitForExistence(timeout: 10))
        screenshot("03-entry")
    }

    func testCrossReferenceLinkOpensAnotherEntry() {
        launch()
        search("apple")
        app.buttons["apple"].firstMatch.tap()
        XCTAssertTrue(definitionText("round fruit").waitForExistence(timeout: 10))
        let link = app.webViews.links["pear"].firstMatch
        XCTAssertTrue(link.waitForExistence(timeout: 10))
        link.tap()
        XCTAssertTrue(definitionText("yellowish").waitForExistence(timeout: 10))
        XCTAssertTrue(app.navigationBars["pear"].exists)
    }

    func testSavingAWordAddsItToSaved() {
        launch()
        search("pear")
        app.buttons["pear"].firstMatch.tap()
        let save = app.buttons["entry.save"]
        XCTAssertTrue(save.waitForExistence(timeout: 10))
        save.tap()

        openTab("Saved")
        XCTAssertTrue(app.staticTexts["pear"].waitForExistence(timeout: 5))
        screenshot("04-saved")
    }

    func testNoResultsOffersBaseForm() {
        launch()
        search("running")
        let baseForm = app.buttons["Look Up “run”"]
        XCTAssertTrue(baseForm.waitForExistence(timeout: 5))
        screenshot("05-no-results-base-form")
        baseForm.tap()
        XCTAssertTrue(definitionText("faster than a walk").waitForExistence(timeout: 10))
    }

    func testDeepLinkOpensWord() {
        launch()
        app.open(URL(string: "words://lookup?word=apricot")!)
        XCTAssertTrue(definitionText("small peach").waitForExistence(timeout: 10))
    }

    func testLibraryListsDictionariesWithDetails() {
        launch(["-showsKeyboardOnLaunch", "NO"])
        openTab("Library")
        let details = app.buttons["Details for Test Dictionary"]
        XCTAssertTrue(details.waitForExistence(timeout: 5))
        XCTAssertTrue(app.switches["Use Test Dictionary"].exists)
        screenshot("06-library")
        details.tap()
        XCTAssertTrue(app.switches["Use in Search"].waitForExistence(timeout: 5))
        screenshot("07-dictionary-detail")
    }

    func testTurningEveryDictionaryOffSaysSoInSearch() {
        launch(["-showsKeyboardOnLaunch", "NO"])
        openTab("Library")
        let toggle = app.switches["Use Test Dictionary"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        flip(toggle)

        openTab("Search")
        let openLibrary = app.buttons["Open Library"]
        XCTAssertTrue(openLibrary.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Dictionaries Are Off"].exists)
        XCTAssertFalse(app.descendants(matching: .any).matching(identifier: "search.field").firstMatch.exists)
        screenshot("16-all-dictionaries-off")

        openLibrary.tap()
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        flip(toggle)
        openTab("Search")
        let field = app.descendants(matching: .any).matching(identifier: "search.field").firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5), "Search is back once a dictionary is on")
        XCTAssertFalse(app.staticTexts["Dictionaries Are Off"].exists)
    }

    func testRemovingIsOneSwipeAndCanBeUndone() {
        launch(["-uitest-undo-seconds", "5"])
        // Use the dictionary first so its index is open, as in real use.
        search("apple")
        app.buttons["apple"].firstMatch.tap()
        XCTAssertTrue(definitionText("round fruit").waitForExistence(timeout: 10))

        openTab("Library")
        XCTAssertTrue(app.navigationBars["Library"].waitForExistence(timeout: 5))
        let name = app.cells.containing(.button, identifier: "Details for Test Dictionary").firstMatch
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        // A full swipe removes right away; a partial one reveals Remove.
        let remove = app.buttons["Remove"]
        let undo = app.buttons["library.undoRemove"]
        name.swipeLeft()
        if !undo.waitForExistence(timeout: 1), remove.exists { remove.tap() }
        XCTAssertTrue(undo.waitForExistence(timeout: 3))
        screenshot("11-removed-undo")
        undo.tap()
        XCTAssertTrue(name.waitForExistence(timeout: 5))

        // Remove again and let Undo expire.
        name.swipeLeft()
        if !undo.waitForExistence(timeout: 1), remove.exists { remove.tap() }
        XCTAssertTrue(undo.waitForExistence(timeout: 3))
        XCTAssertTrue(undo.waitForNonExistence(timeout: 10))
        XCTAssertFalse(name.exists)
        XCTAssertEqual(app.state, .runningForeground)
    }

    func testAccidentalGetCanBeRemovedFromTheCatalog() {
        launch()
        openTab("Library")
        for _ in 1 ... 2 {
            app.buttons["library.getDictionaries"].tap()
            let get = app.buttons["Get Test Wiktionary"]
            XCTAssertTrue(get.waitForExistence(timeout: 5))
            get.tap()
            let installed = app.buttons["Installed"]
            XCTAssertTrue(installed.waitForExistence(timeout: 15))
            installed.tap()
            let removeDownload = app.buttons["Remove Download"]
            XCTAssertTrue(removeDownload.waitForExistence(timeout: 3))
            removeDownload.tap()
            XCTAssertTrue(get.waitForExistence(timeout: 5), "Back to Get after removing")
            closeSheet()
        }
        XCTAssertEqual(app.state, .runningForeground)
    }

    func testWordOfTheDayLeadsSearchAndCanBeHiddenForToday() {
        launch(["-showsKeyboardOnLaunch", "NO"])
        let card = app.buttons["wordOfTheDay"]
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["wordOfTheDay.save"].exists, "Actions are on the card, not hidden in a menu")
        screenshot("12-word-of-the-day")

        let more = app.buttons["wordOfTheDay.more"]
        more.tap()
        let hide = app.buttons["Hide for Today"]
        XCTAssertTrue(hide.waitForExistence(timeout: 3))
        screenshot("13-word-of-the-day-menu")
        hide.tap()
        XCTAssertTrue(card.waitForNonExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["Look Up a Word"].waitForExistence(timeout: 3))
    }

    func testWordOfTheDayUsesTheAppLanguage() {
        launch(["-AppleLanguages", "(ar)", "-AppleLocale", "ar_SA"])
        let card = app.buttons["wordOfTheDay"]
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        XCTAssertTrue(card.label.contains("كلمة اليوم"))
        XCTAssertEqual(app.buttons["wordOfTheDay.save"].label, "حفظ")
        screenshot("word-of-the-day-ar")
    }

    func testShufflingTheWordOfTheDayShowsAnotherWord() {
        launch(["-showsKeyboardOnLaunch", "NO"])
        let card = app.buttons["wordOfTheDay"]
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        let before = card.label

        app.buttons["wordOfTheDay.more"].tap()
        let shuffle = app.buttons["wordOfTheDay.shuffle"]
        XCTAssertTrue(shuffle.waitForExistence(timeout: 3))
        shuffle.tap()
        let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label != %@", before), object: card)
        XCTAssertEqual(XCTWaiter().wait(for: [changed], timeout: 5), .completed, "Shuffle shows a different word")
    }

    func testTurningOffWordOfTheDayInSettingsHidesTheCard() {
        launch(["-showsKeyboardOnLaunch", "NO"])
        let card = app.buttons["wordOfTheDay"]
        XCTAssertTrue(card.waitForExistence(timeout: 5))

        app.buttons["nav.settings"].firstMatch.tap()
        let toggle = app.switches["settings.wordOfTheDay"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        flip(toggle)
        closeSheet()
        XCTAssertTrue(card.waitForNonExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["Look Up a Word"].waitForExistence(timeout: 3))
    }

    func testSavingTheWordOfTheDayFromTheCard() {
        launch(["-showsKeyboardOnLaunch", "NO"])
        let save = app.buttons["wordOfTheDay.save"]
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        save.tap()
        XCTAssertTrue(app.buttons["Remove from Saved"].waitForExistence(timeout: 3))
    }

    func testRecentLookupsShowWhileSearchingAndLeadToHistory() {
        launch(["-showsKeyboardOnLaunch", "NO"])
        search("apple")
        app.buttons["apple"].firstMatch.tap()
        XCTAssertTrue(definitionText("round fruit").waitForExistence(timeout: 10))
        app.navigationBars.buttons.element(boundBy: 0).tap()

        let field = app.descendants(matching: .any).matching(identifier: "search.field").firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        app.buttons["Clear Text"].tap()
        let seeAll = app.buttons["See All"]
        XCTAssertTrue(seeAll.waitForExistence(timeout: 5), "Recent lookups replace the card while the field is active")
        XCTAssertTrue(app.buttons["apple"].exists)
        screenshot("17-recent-lookups")

        seeAll.tap()
        let history = app.segmentedControls.buttons["History"]
        XCTAssertTrue(history.waitForExistence(timeout: 5))
        XCTAssertTrue(history.isSelected)
        XCTAssertTrue(app.staticTexts["apple"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Today"].exists || app.staticTexts["TODAY"].exists)
        screenshot("18-history")
    }

    func testSavedTabSwitchesBetweenSavedWordsAndHistory() {
        launch(["-showsKeyboardOnLaunch", "NO"])
        openTab("Saved")
        XCTAssertTrue(app.staticTexts["No Saved Words"].waitForExistence(timeout: 5))
        app.segmentedControls.buttons["History"].tap()
        XCTAssertTrue(app.staticTexts["No History"].waitForExistence(timeout: 5))
        app.segmentedControls.buttons["Saved"].tap()
        XCTAssertTrue(app.staticTexts["No Saved Words"].waitForExistence(timeout: 5))
    }

    func testSearchFieldIsVisibleWithoutPullingDown() {
        launch()
        let field = app.descendants(matching: .any).matching(identifier: "search.field").firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertTrue(field.isHittable)
        XCTAssertGreaterThanOrEqual(field.frame.height, 24)
        screenshot("14-search-field")
        field.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 3))
        screenshot("15-search-focused")
    }

    func testWordOfTheDayOpensItsEntry() {
        launch()
        let card = app.buttons["wordOfTheDay"]
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        card.tap()
        XCTAssertTrue(app.webViews.firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["entry.save"].exists)
    }

    func testFirstLaunchDownloadsStarterDictionary() {
        launch(["-uitest-empty"])
        let getStarter = app.buttons["empty.getStarter"]
        XCTAssertTrue(getStarter.waitForExistence(timeout: 5))
        screenshot("08-onboarding")
        getStarter.tap()

        let field = app.descendants(matching: .any).matching(identifier: "search.field").firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 15), "Search opens once the starter dictionary installs")
        search("pe")
        XCTAssertTrue(app.buttons["pear"].firstMatch.waitForExistence(timeout: 5))
    }

    func testCatalogShowsWiktionaryAndInstallState() {
        launch(["-showsKeyboardOnLaunch", "NO"])
        openTab("Library")
        app.buttons["library.getDictionaries"].tap()
        XCTAssertTrue(app.staticTexts["Suggested for You"].waitForExistence(timeout: 5)
            || app.staticTexts["SUGGESTED FOR YOU"].exists)
        let get = app.buttons["Get Test Wiktionary"]
        XCTAssertTrue(get.waitForExistence(timeout: 5))
        screenshot("09-catalog")
        get.tap()
        XCTAssertTrue(app.buttons["Installed"].waitForExistence(timeout: 15))
        screenshot("10-catalog-installed")
    }
}
