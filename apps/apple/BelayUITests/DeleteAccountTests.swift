import XCTest

/// « Supprimer mon compte » from Réglages › Compte: the page says what goes and what stays, offers
/// the export first, asks in a centred alert, then the instance deletes the account and this phone
/// erases its copy and opens the first screen. A failure says nothing was erased; a deletion made
/// elsewhere, met on `/api/me` or the sync, erases the same and says so. The watch is told of no
/// session. The probes read the instance's files and what of its session is kept.
@MainActor
final class DeleteAccountTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    private func launch(_ delete: String, mode: String = "fresh", extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = [
            "-AppleLanguages", "(fr)", "-AppleLocale", "fr_FR", "-BelayFixture", mode, "-BelayDelete", delete,
            "-BelayWatch", "installed",
        ] + extra
        app.launchFixture()
        return app
    }

    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    private func comesToRead(_ app: XCUIApplication, _ id: String, _ value: String) -> Bool {
        element(app, id).waitFor(NSPredicate(format: "value == %@", value), timeout: 10)
    }

    private let kept = "store·yes tools·yes address·yes consent·yes"
    private let none = "store·no tools·no address·no consent·no"

    /// Réglages › Compte › « Supprimer mon compte ».
    private func openDeletion(_ app: XCUIApplication) {
        app.openReglages()
        let row = app.buttons["account-delete"]
        XCTAssertTrue(app.swipeUntilClear(row, up: true), "Compte offers to delete the account")
        row.tap()
        XCTAssertTrue(app.navigationBars["Supprimer mon compte"].waitForExistence(timeout: 5), "the page opens")
    }

    func testOffersTheExportThenDeletesAndShowsTheFirstScreen() {
        let app = launch("ok")
        XCTAssertTrue(comesToRead(app, "debug-instance-files", kept), "the account's store, memory, address and consent")
        openDeletion(app)
        XCTAssertTrue(app.staticTexts["Ce que Belay a écrit dans Santé"].exists, "Santé's part is said to stay")
        let export = element(app, "delete-export")
        XCTAssertTrue(export.exists, "the export comes first")
        XCTAssertTrue(export.isEnabled, "and is offered")
        XCTAssertTrue(
            element(app, "delete-export-note").label.contains("tout réimporter"),
            "it says what the file is for")
        export.tap()
        XCTAssertTrue(element(app, "export-share").waitForExistence(timeout: 5), "it opens the export")
        app.navigationBars.buttons.firstMatch.tap()

        let delete = app.buttons["delete-account"]
        XCTAssertTrue(app.swipeUpUntil(delete))
        delete.tap()
        let alert = app.alerts["Supprimer ton compte sur belay.example\u{202F}?"]
        XCTAssertTrue(alert.waitForExistence(timeout: 5), "deleting asks first")
        XCTAssertTrue(
            alert.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Santé y reste")).firstMatch.exists,
            "and says Santé keeps its part")
        alert.buttons["Annuler"].tap()
        XCTAssertEqual(element(app, "debug-instance-files").value as? String, kept, "Annuler erases nothing")

        delete.tap()
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        alert.buttons["Supprimer"].firstMatch.tap()
        XCTAssertTrue(element(app, "welcome-local").waitForExistence(timeout: 10), "the first screen shows")
        XCTAssertFalse(app.alerts.firstMatch.exists, "with no message: the person asked for it")
        XCTAssertTrue(
            comesToRead(app, "debug-instance-files", none),
            "nothing of the account stays: \(element(app, "debug-instance-files").value ?? "")")
        XCTAssertEqual(element(app, "debug-stale").value as? String, "token·no id·no address·no")
        XCTAssertEqual(element(app, "debug-watch-context").value as? String, "signedOut·1", "the watch is told of no session")
        XCTAssertEqual(element(app, "debug-watch-reply").value as? String, "signedOut", "and handed none")
    }

    func testAFailureSaysSo() {
        let app = launch("failing")
        XCTAssertTrue(comesToRead(app, "debug-instance-files", kept))
        openDeletion(app)
        let delete = app.buttons["delete-account"]
        XCTAssertTrue(app.swipeUpUntil(delete))
        delete.tap()
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        alert.buttons["Supprimer"].firstMatch.tap()
        let failed = app.alerts["Ton compte n’a pas pu être supprimé."]
        XCTAssertTrue(failed.waitForExistence(timeout: 10), "the failure is said")
        XCTAssertTrue(failed.staticTexts["Réessaie quand le serveur répond. Rien n’a été effacé sur cet iPhone."].exists)
        failed.buttons["OK"].tap()
        XCTAssertTrue(app.navigationBars["Supprimer mon compte"].exists, "the page stays")
        XCTAssertEqual(element(app, "debug-instance-files").value as? String, kept, "nothing was erased")
        XCTAssertEqual(element(app, "debug-stale").value as? String, "token·yes id·yes address·yes", "nor signed out")
    }

    func testAnOpenSessionComesFirst() {
        let app = launch("ok", mode: "history")
        openDeletion(app)
        let delete = app.buttons["delete-account"]
        XCTAssertTrue(app.swipeUpUntil(delete))
        delete.tap()
        XCTAssertTrue(
            app.alerts["Termine ou supprime ta séance en cours d’abord."].waitForExistence(timeout: 5),
            "an open séance comes first")
        XCTAssertEqual(element(app, "debug-instance-files").value as? String, kept, "nothing was sent nor erased")
    }

    func testADeletionElsewhereErasesAndSaysSo() {
        let app = launch("elsewhere")
        let gone = app.alerts["Compte supprimé"]
        XCTAssertTrue(gone.waitForExistence(timeout: 10), "the 410 is said")
        XCTAssertTrue(gone.staticTexts["Ce compte a été supprimé\u{202F}: ses données ont été effacées de cet appareil."].exists)
        XCTAssertTrue(comesToRead(app, "debug-instance-files", none), "the copy here is erased")
        XCTAssertEqual(element(app, "debug-stale").value as? String, "token·no id·no address·no")
        XCTAssertEqual(element(app, "debug-watch-reply").value as? String, "signedOut", "the watch is handed no session")
        gone.buttons["OK"].tap()
        XCTAssertTrue(element(app, "welcome-local").waitForExistence(timeout: 5), "on the first screen")
    }

    func testALaunchAfterAKillMidEraseOpensNoDeletedSession() {
        let app = launch("killed")
        XCTAssertTrue(element(app, "welcome-local").waitForExistence(timeout: 10), "the first screen, never the deleted account")
        XCTAssertTrue(comesToRead(app, "debug-instance-files", none), "the erase is finished")
        XCTAssertEqual(element(app, "debug-stale").value as? String, "token·no id·no address·no")
        XCTAssertEqual(element(app, "debug-watch-reply").value as? String, "signedOut")
    }

    /// The captures for a review, only when BELAY_CAPTURE names a folder.
    func testDeleteCaptures() throws {
        guard let folder = ProcessInfo.processInfo.environment["BELAY_CAPTURE"] else {
            throw XCTSkip("captures only on demand")
        }
        for (name, appearance, largest) in [
            ("i7-delete-light", XCUIDevice.Appearance.light, false), ("i7-delete-dark", .dark, false),
            ("i7-delete-ax3", .light, true),
        ] {
            XCUIDevice.shared.appearance = appearance
            let app = launch(
                "ok", extra: largest ? ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXL"] : [])
            openDeletion(app)
            try XCUIScreen.main.screenshot().pngRepresentation.write(
                to: URL(fileURLWithPath: folder).appendingPathComponent("\(name).png"))
            let delete = app.buttons["delete-account"]
            XCTAssertTrue(app.swipeUpUntil(delete))
            delete.tap()
            XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 5))
            try XCUIScreen.main.screenshot().pngRepresentation.write(
                to: URL(fileURLWithPath: folder).appendingPathComponent("\(name)-confirm.png"))
            app.terminate()
        }
        let app = launch("elsewhere")
        XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 10))
        try XCUIScreen.main.screenshot().pngRepresentation.write(
            to: URL(fileURLWithPath: folder).appendingPathComponent("i7-deleted-elsewhere-light.png"))
        XCUIDevice.shared.appearance = .light
    }
}
