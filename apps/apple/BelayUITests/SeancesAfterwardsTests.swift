import XCTest

/// A session logged afterwards from Séances' Historique: its sets entered in the editor, kept in
/// memory until « Enregistrer », then the session on its day.
@MainActor
final class SeancesAfterwardsTests: XCTestCase {
    /// A Wednesday evening: session A was kept on Tuesday 6 October.
    private static let wednesday = "2026-10-07T20:00:00"

    override func setUp() {
        continueAfterFailure = false
    }

    private func launch(_ fixture: String, extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments =
            ["-AppleLanguages", "(fr)", "-AppleLocale", "fr_FR", "-BelayFixture", fixture, "-BelayNow", Self.wednesday]
            + extra
        app.launchFixture()
        return app
    }

    /// The editor of session A on Monday 5 October, for an hour, opened from Séances.
    private func editor() -> XCUIApplication {
        let app = launch("pastSession", extra: ["-BelayAfterwards", "A 2026-10-05 60"])
        app.tab("Séances")
        XCTAssertTrue(element(app, "afterwards-save").waitForExistence(timeout: 10), "the editor opens")
        return app
    }

    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    private func rows(_ app: XCUIApplication) -> XCUIElementQuery {
        app.descendants(matching: .any).matching(identifier: "history.row")
    }

    private func drafts(_ app: XCUIApplication) -> XCUIElementQuery {
        app.descendants(matching: .any).matching(identifier: "afterwards.set")
    }

    private func type(_ value: String, into field: XCUIElement) {
        field.tap()
        field.doubleTap()
        field.typeText(value)
    }

    /// « Ajouter une série » under the first exercise, the load typed when given, then ✓.
    private func addSet(_ app: XCUIApplication, kg: String?) {
        let add = element(app, "afterwards-add-0")
        // At the largest sizes a refused save leaves the scroll at its foot, below the first exercise.
        // The button must sit clear of the bars and the list must have stopped: a tap on a list
        // still gliding after a swipe only stops it, and no sheet opens.
        XCTAssertTrue(app.swipeUntilClear(add, up: false) || app.swipeUntilClear(add, up: true))
        add.tap()
        let field = element(app, "correct-kg")
        XCTAssertTrue(field.waitForExistence(timeout: 5), "the set's sheet opens")
        XCTAssertFalse(element(app, "correct-remove").exists, "a new set has nothing to remove")
        if let kg { type(kg, into: field) }
        element(app, "correct-save").tap()
        XCTAssertTrue(field.waitForNonExistence(timeout: 5), "✓ closes the sheet")
    }

    func testAddsTwoSetsAndSavesHistoriqueShowsTheSessionOnItsDay() {
        let app = editor()
        addSet(app, kg: "60")
        addSet(app, kg: nil)
        XCTAssertEqual(drafts(app).count, 2, "both sets are listed")
        XCTAssertTrue(drafts(app).element(boundBy: 1).label.contains("60"), "the second takes the first's load")
        element(app, "afterwards-save").tap()
        let row = rows(app).matching(NSPredicate(format: "label CONTAINS %@", "Lundi 5 octobre")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5), "Historique shows the session on Monday")
        XCTAssertEqual(rows(app).count, 2)
        row.tap()
        XCTAssertTrue(app.navigationBars["Séance A"].waitForExistence(timeout: 5), "it opens as a past session")
        XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "past.set").count, 2)
    }

    func testADoubleTapOnEnregistrerLogsTheSessionOnce() {
        let app = editor()
        addSet(app, kg: "60")
        element(app, "afterwards-save").doubleTap()
        let monday = rows(app).matching(NSPredicate(format: "label CONTAINS %@", "Lundi 5 octobre"))
        XCTAssertTrue(monday.firstMatch.waitForExistence(timeout: 5), "Historique shows the session on Monday")
        XCTAssertEqual(monday.count, 1, "one session written, not two")
        XCTAssertEqual(rows(app).count, 2)
    }

    func testAnnulerWritesNothing() {
        let app = editor()
        addSet(app, kg: "60")
        element(app, "afterwards-cancel").tap()
        XCTAssertTrue(rows(app).firstMatch.waitForExistence(timeout: 5), "back on Historique")
        XCTAssertEqual(rows(app).count, 1, "only the session kept before")
        XCTAssertEqual(element(app, "fixture-history").value as? String, "removed=0 sets=0")
    }

    func testASaveWithNoSetSaysSo() {
        let app = editor()
        element(app, "afterwards-save").tap()
        XCTAssertTrue(app.alerts["Ajoute au moins une série"].waitForExistence(timeout: 5), "the save says why")
        app.alerts.buttons["OK"].tap()
        XCTAssertTrue(element(app, "afterwards-save").exists, "the editor stays")
        element(app, "afterwards-cancel").tap()
        XCTAssertTrue(rows(app).firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(rows(app).count, 1, "nothing was written")
    }

    func testASetAddedCanBeCorrectedAndRemovedBeforeTheSave() {
        let app = editor()
        addSet(app, kg: "60")
        let draft = drafts(app).firstMatch
        draft.tap()
        let field = element(app, "correct-kg")
        XCTAssertTrue(field.waitForExistence(timeout: 5), "the set's sheet opens")
        type("62,5", into: field)
        element(app, "correct-save").tap()
        XCTAssertTrue(field.waitForNonExistence(timeout: 5))
        XCTAssertTrue(drafts(app).firstMatch.label.contains("62,5"), drafts(app).firstMatch.label)
        drafts(app).firstMatch.tap()
        let remove = element(app, "correct-remove")
        XCTAssertTrue(remove.waitForExistence(timeout: 5), "a set entered can be removed")
        remove.tap()
        let confirm = app.buttons["Supprimer"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()
        XCTAssertTrue(drafts(app).firstMatch.waitForNonExistence(timeout: 5), "the set is gone")
    }

    // MARK: « Saisir une séance »

    /// « Saisir une séance » tapped on Historique, once its sheet shows.
    private func logSheet(_ fixture: String) -> XCUIApplication {
        let app = launch(fixture)
        app.openHistory()
        let entry = element(app, "history-log")
        XCTAssertTrue(entry.waitForExistence(timeout: 5), "Historique offers « Saisir une séance »")
        entry.tap()
        XCTAssertTrue(element(app, "log-open").waitForExistence(timeout: 5), "the sheet opens")
        return app
    }

    func testTheEntryOpensTheSheetWithThePlannedSessionAndItsEstimate() {
        let app = logSheet("pastSession")
        // A was kept yesterday: B comes next.
        let letters = element(app, "log-session")
        XCTAssertTrue(letters.buttons["B"].isSelected, "the planned session is chosen")
        XCTAssertTrue(element(app, "log-session-name").label.hasPrefix("Séance B"), element(app, "log-session-name").label)
        let estimate = element(app, "log-duration").label
        XCTAssertTrue(estimate.contains("min") || estimate.contains("h"), estimate)
        XCTAssertFalse(estimate.hasSuffix(" 5\u{202F}min"), "the plan's estimate, not the lowest bound: \(estimate)")
        letters.buttons["A"].tap()
        XCTAssertTrue(element(app, "log-session-name").label.hasPrefix("Séance A"))
        let before = element(app, "log-duration").label
        app.buttons["Ajouter 5 minutes"].firstMatch.tap()
        XCTAssertNotEqual(element(app, "log-duration").label, before, "a tap moves the duration")
        element(app, "log-open").tap()
        XCTAssertTrue(app.navigationBars["Séance A"].waitForExistence(timeout: 5), "the editor opens on A")
        XCTAssertTrue(element(app, "afterwards-add-0").exists, "with the plan's exercises")
    }

    func testNoEntryWithAnEmptyRotation() {
        let app = launch("rotation0")
        app.openHistory()
        XCTAssertTrue(app.segmentedControls.firstMatch.buttons["Historique"].isSelected)
        XCTAssertFalse(element(app, "history-log").waitForExistence(timeout: 3), "nothing to log")
    }

    func testFiveSessionsShowAsAMenuFourAsLetters() {
        let five = logSheet("rotation5")
        XCTAssertTrue(element(five, "log-session-menu").exists, "five sessions: a menu")
        XCTAssertFalse(element(five, "log-session").exists)
        five.terminate()
        let four = logSheet("rotation4")
        XCTAssertFalse(element(four, "log-session-menu").exists)
        XCTAssertEqual(element(four, "log-session").buttons.count, 4, "four sessions: their letters")
        XCTAssertTrue(element(four, "log-session").buttons["A"].isSelected, "none kept: A comes first")
    }

    func testASessionLoggedForYesterdayShowsUnderYesterday() {
        let app = launch("pastSession")
        app.openHistory()
        let yesterday = NSPredicate(format: "label CONTAINS %@", "Mardi 6 octobre")
        XCTAssertTrue(rows(app).firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(rows(app).matching(yesterday).count, 1, "A kept yesterday")
        element(app, "history-log").tap()
        XCTAssertTrue(element(app, "log-open").waitForExistence(timeout: 5), "the sheet opens")
        element(app, "log-date").buttons.firstMatch.tap()
        let day = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "6 octobre")).firstMatch
        XCTAssertTrue(day.waitForExistence(timeout: 5), "the calendar shows")
        day.tap()
        app.staticTexts["Saisir une séance"].firstMatch.tap()
        element(app, "log-open").tap()
        XCTAssertTrue(element(app, "afterwards-save").waitForExistence(timeout: 5), "the editor opens")
        XCTAssertTrue(app.staticTexts.matching(yesterday).firstMatch.exists, "on Tuesday")
        addSet(app, kg: "60")
        element(app, "afterwards-save").tap()
        XCTAssertTrue(rows(app).firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(rows(app).matching(yesterday).count, 2, "the session sits under Tuesday")
    }

    // MARK: Walk

    /// One picture per step, kept in the result and written to BELAY_CAPTURE, at the default size
    /// and at AX5: the entry, the sheet, the editor empty, its refusal, its sets, the session saved.
    func testLoggingAPastSessionWalk() throws {
        guard let folder = ProcessInfo.processInfo.environment["BELAY_CAPTURE"] else {
            throw XCTSkip("captures only on demand")
        }
        for (size, more) in [
            ("default", [String]()), ("ax5", ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]),
        ] {
            func shoot(_ step: String) throws {
                let name = "\(step)-\(size)"
                let picture = XCUIScreen.main.screenshot()
                let attachment = XCTAttachment(screenshot: picture)
                attachment.name = name
                attachment.lifetime = .keepAlways
                add(attachment)
                try picture.pngRepresentation.write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(name).png"))
            }
            let app = launch("pastSession", extra: more)
            app.openHistory()
            let entry = element(app, "history-log")
            XCTAssertTrue(app.swipeUpUntil(entry), "Historique offers « Saisir une séance »")
            try shoot("1-entry")
            entry.tap()
            XCTAssertTrue(element(app, "log-date").waitForExistence(timeout: 5), "the sheet opens")
            try shoot("2-sheet")
            let open = element(app, "log-open")
            XCTAssertTrue(app.swipeUpUntil(open))
            open.tap()
            XCTAssertTrue(app.navigationBars["Séance B"].waitForExistence(timeout: 5), "the editor opens on B")
            let save = element(app, "afterwards-save")
            try shoot("3-editor-empty")
            XCTAssertTrue(app.swipeUpUntil(save, swipes: 20))
            save.tap()
            XCTAssertTrue(app.alerts["Ajoute au moins une série"].waitForExistence(timeout: 5), "the save says why")
            try shoot("4-refusal")
            app.alerts.buttons["OK"].tap()
            addSet(app, kg: "60")
            addSet(app, kg: nil)
            try shoot("5-editor-sets")
            XCTAssertTrue(app.swipeUpUntil(save, swipes: 20))
            save.tap()
            XCTAssertTrue(rows(app).firstMatch.waitForExistence(timeout: 5), "back on Historique")
            try shoot("6-saved")
            app.terminate()
        }
    }
}
