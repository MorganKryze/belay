import XCTest

/// « Signaler un problème » in Réglages: GitHub, a mail to the instance's support contact, or
/// « Annuler », in a sheet. The issue carries the version and the platform alone; the mail
/// is offered only when the instance, or in local mode the build, gives somewhere to write. The
/// probe `debug-page` reads the address a choice opened, since Safari and Mail draw out of the app.
@MainActor
final class ReportTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    private func launch(_ mode: String = "fresh", extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(fr)", "-AppleLocale", "fr_FR", "-BelayFixture", mode] + extra
        app.launchFixture()
        return app
    }

    private func page(_ app: XCUIApplication) -> String {
        app.descendants(matching: .any)["debug-page"].firstMatch.value as? String ?? ""
    }

    /// Réglages › « Signaler un problème », its dialog open.
    private func ask(_ app: XCUIApplication) -> XCUIElement {
        app.openReglages()
        return reopen(app)
    }

    /// The sheet opened again from Réglages.
    private func reopen(_ app: XCUIApplication) -> XCUIElement {
        let row = app.buttons["reglages-report"]
        XCTAssertTrue(app.swipeUpUntil(row), "Réglages offers to report a problem")
        XCTAssertGreaterThanOrEqual(row.frame.height, 44)
        row.tap()
        let github = app.buttons["report-github"]
        XCTAssertTrue(github.waitForExistence(timeout: 5), "the choice opens")
        XCTAssertTrue(github.label.contains("Compte GitHub nécessaire"), github.label)
        XCTAssertGreaterThanOrEqual(github.frame.height, 44)
        return app
    }

    private func line(_ app: XCUIElement, _ words: String) -> XCUIElement {
        app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", words)).firstMatch
    }

    /// At the largest text size the row sits screens down the list, and a tap on it still opens
    /// the sheet.
    func testTheSheetOpensAtTheLargestTextSize() {
        let app = XCUIApplication.fixture("fresh", appearance: .light, largest: true)
        app.openReglages()
        let row = app.buttons["reglages-report"]
        XCTAssertTrue(app.swipeUntilClear(row, up: true), "Réglages offers to report a problem")
        row.tap()
        XCTAssertTrue(app.descendants(matching: .any)["sheet-title"].waitForExistence(timeout: 5), "the sheet opens")
    }

    func testTheThreeChoices() {
        let app = launch()
        var alert = ask(app)
        let mail = alert.buttons["report-mail"]
        XCTAssertTrue(mail.waitForExistence(timeout: 5), "the instance gives a support contact")
        XCTAssertTrue(alert.buttons["report-github"].exists)
        alert.buttons["report-cancel"].tap()
        XCTAssertTrue(alert.buttons["report-github"].waitForNonExistence(timeout: 3), "Annuler closes it")
        XCTAssertEqual(page(app), "", "nothing opened")

        alert = reopen(app)
        XCTAssertTrue(alert.buttons["report-mail"].waitForExistence(timeout: 5))
        alert.buttons["report-mail"].tap()
        XCTAssertTrue(app.waitFor(page: "https://belay.example/aide"), "the support page opens: \(page(app))")
        alert.buttons["report-cancel"].tap()

        alert = reopen(app)
        alert.buttons["report-github"].tap()
        XCTAssertTrue(app.waitFor(pagePrefix: "https://github.com/"), "the issue opens")
        let issue = page(app)
        alert.buttons["report-cancel"].tap()
        XCTAssertTrue(issue.hasPrefix("https://github.com/MorganKryze/belay/issues/new?template=bug_report.md&body="), issue)
        XCTAssertTrue(issue.contains("ios"), "the platform is said")
        XCTAssertFalse(issue.contains("belay.example"), "the instance is not")
        XCTAssertFalse(issue.contains("fixture"), "nor the account")
    }

    func testNoContactHidesTheMailBehindALine() {
        let alert = ask(launch(extra: ["-BelayReport", "noMail"]))
        XCTAssertTrue(line(alert, "ne donne pas d’adresse e-mail").waitForExistence(timeout: 5), "a plain line says why")
        XCTAssertFalse(alert.buttons["report-mail"].exists, "no mail is offered")
        XCTAssertTrue(alert.buttons["report-github"].exists)
    }

    func testAnUnreadNoticeSaysToTryAgain() {
        let alert = ask(launch(extra: ["-BelayReport", "failing"]))
        XCTAssertTrue(line(alert, "Réessaie dans un instant").waitForExistence(timeout: 10), "the failure is said")
        XCTAssertFalse(alert.buttons["report-mail"].exists)
    }

    func testWhileReadingNeitherTheLineNorTheMailShows() {
        let alert = ask(launch(extra: ["-BelayReport", "slow"]))
        XCTAssertFalse(alert.buttons["report-mail"].exists, "no mail before the notice is read")
        XCTAssertFalse(line(alert, "adresse e-mail").exists, "no line either")
        XCTAssertTrue(alert.buttons["report-mail"].waitForExistence(timeout: 10), "the mail once it is read")
    }

    func testLocalModeWritesToTheBuildsAddressOnly() {
        var app = launch("local", extra: ["-BelaySupportAddress", "help@belay.example"])
        var alert = ask(app)
        XCTAssertTrue(alert.buttons["report-mail"].waitForExistence(timeout: 5), "the build's address is offered")
        alert.buttons["report-mail"].tap()
        XCTAssertTrue(app.waitFor(pagePrefix: "mailto:help@belay.example?subject="), page(app))
        app.terminate()

        app = launch("local")
        alert = ask(app)
        XCTAssertTrue(line(alert, "ne donne pas d’adresse e-mail").waitForExistence(timeout: 5))
        XCTAssertFalse(alert.buttons["report-mail"].exists, "no build address, no mail")
    }

    /// The captures for a review, only when BELAY_CAPTURE names a folder.
    func testReportCaptures() throws {
        guard let folder = ProcessInfo.processInfo.environment["BELAY_CAPTURE"] else {
            throw XCTSkip("captures only on demand")
        }
        for (name, appearance, largest) in [
            ("i8-report-light", XCUIDevice.Appearance.light, false), ("i8-report-dark", .dark, false),
            ("i8-report-ax3", .light, true),
        ] {
            XCUIDevice.shared.appearance = appearance
            let app = launch(
                "fresh", extra: largest ? ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXL"] : [])
            app.openReglages()
            let row = app.buttons["reglages-report"]
            XCTAssertTrue(app.swipeUntilClear(row, up: true), "the report row is reached")
            row.tap()
            XCTAssertTrue(app.descendants(matching: .any)["sheet-title"].waitForExistence(timeout: 5), "the sheet opens")
            let url = URL(fileURLWithPath: folder).appendingPathComponent("\(name).png")
            try XCUIScreen.main.screenshot().pngRepresentation.write(to: url)
            app.terminate()
        }
        XCUIDevice.shared.appearance = .light
    }
}

extension XCUIApplication {
    /// Waits for the probe `debug-page` to read `page`, or to start with `pagePrefix`.
    func waitFor(page: String? = nil, pagePrefix: String? = nil) -> Bool {
        let probe = descendants(matching: .any)["debug-page"].firstMatch
        let predicate = page.map { NSPredicate(format: "value == %@", $0) }
            ?? NSPredicate(format: "value BEGINSWITH %@", pagePrefix ?? "")
        return probe.waitFor(predicate, timeout: 5)
    }
}
