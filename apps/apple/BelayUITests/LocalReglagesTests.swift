import XCTest

/// Réglages › Compte in local mode: « Utilisation locale », the notice that the data stays on this
/// iPhone and rides its backup, « Connecter à un serveur » and « Effacer les données de cet
/// appareil ». Erasing asks first, then leaves no file of the local account and opens the first
/// screen. The probe `debug-local-files` counts the local account's files and its kept id.
@MainActor
final class LocalReglagesTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    /// Réglages, from Accueil's avatar, scrolled to Compte.
    private func compte(_ app: XCUIApplication) {
        let settings = app.buttons["settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 10), "Accueil leads to Réglages")
        settings.tap()
        let erase = element(app, "local-erase")
        for _ in 0..<8 where !erase.isHittable { app.swipeUp() }
        XCTAssertTrue(erase.isHittable, "Compte shows the erase")
    }

    func testLocalModeShowsTheNoticeAndBothActions() {
        let words = [
            ("fr", "Utilisation locale", "Connecter à un serveur", "Effacer les données de cet appareil",
             "Tes données restent sur cet iPhone\u{202F}: rien n’est envoyé. Elles suivent la sauvegarde de ton iPhone (iCloud ou ordinateur).",
             "Confidentialité"),
            ("en", "Use locally", "Connect to a server", "Erase this device’s data",
             "Your data stays on this iPhone: nothing is sent. It follows your iPhone’s backup (iCloud or computer).",
             "Privacy"),
        ]
        for (language, line, connect, erase, notice, privacy) in words {
            let app = XCUIApplication.fixture("local", english: language == "en")
            compte(app)
            XCTAssertTrue(element(app, "local-line").label.contains(line), language)
            XCTAssertEqual(element(app, "local-connect").label, connect)
            XCTAssertEqual(element(app, "local-erase").label, erase)
            XCTAssertEqual(element(app, "local-notice").label, notice)
            XCTAssertTrue(element(app, "local-privacy").label.contains(privacy), language)
            XCTAssertFalse(element(app, "signout").exists, "local mode has no sign-out")
            for id in ["local-connect", "local-erase", "local-privacy"] {
                XCTAssertGreaterThanOrEqual(element(app, id).frame.height, 44, id)
            }
            app.terminate()
        }
    }

    func testErasingAsksThenLeavesNoStoreAndShowsTheFirstScreen() {
        let app = XCUIApplication.fixture("local")
        let files = element(app, "debug-local-files")
        XCTAssertTrue(files.waitForExistence(timeout: 10))
        XCTAssertNotEqual(files.value as? String, "files·0 id·no", "the local account has its store, memory and id")
        compte(app)

        // Annuler keeps everything.
        element(app, "local-erase").tap()
        let alert = app.alerts["Effacer toutes les données de cet appareil\u{202F}?"]
        XCTAssertTrue(alert.waitForExistence(timeout: 5), "erasing asks first")
        XCTAssertTrue(
            alert.staticTexts[
                "Rien ne pourra être récupéré. Exporte-les d’abord pour les garder. Ce que Belay a écrit dans Santé y reste."
            ].exists, "it says nothing comes back and Santé keeps its part")
        alert.buttons["Annuler"].tap()
        XCTAssertTrue(element(app, "local-erase").waitForExistence(timeout: 5), "Annuler stays in Réglages")
        XCTAssertNotEqual(files.value as? String, "files·0 id·no")

        element(app, "local-erase").tap()
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        alert.buttons["Effacer"].firstMatch.tap()
        XCTAssertTrue(element(app, "welcome-local").waitForExistence(timeout: 10), "the first screen shows")
        let gone = NSPredicate(format: "value == %@", "files·0 id·no")
        XCTAssertEqual(XCTWaiter.wait(for: [expectation(for: gone, evaluatedWith: files)], timeout: 5), .completed,
                       "no file of the local account and no id stay: \(files.value ?? "")")
        XCTAssertEqual(element(app, "debug-network").value as? String, "0", "erasing asks no instance")

    }
}
