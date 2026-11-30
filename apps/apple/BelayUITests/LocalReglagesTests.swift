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
             "Confidentialité", "Bientôt sur l’iPhone\u{202F}: en attendant, tes données restent ici."),
            ("en", "Use locally", "Connect to a server", "Erase this device’s data",
             "Your data stays on this iPhone: nothing is sent. It follows your iPhone’s backup (iCloud or computer).",
             "Privacy", "Coming to iPhone soon: until then, your data stays here."),
        ]
        for (language, line, connect, erase, notice, privacy, soon) in words {
            let app = XCUIApplication.fixture("local", english: language == "en")
            compte(app)
            XCTAssertTrue(element(app, "local-line").label.contains(line), language)
            XCTAssertEqual(element(app, "local-connect").label, "\(connect), \(soon)", "the reason is said and shown")
            XCTAssertTrue(app.staticTexts[soon].exists, "the reason is a visible line, not a hint")
            XCTAssertFalse(element(app, "local-connect").isEnabled, "the row stays off")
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
        // « Exporter d’abord » opens the export and erases nothing.
        alert.buttons["Exporter d’abord"].firstMatch.tap()
        XCTAssertTrue(element(app, "export-share").waitForExistence(timeout: 5), "the export opens")
        app.swipeDown(velocity: .fast)
        XCTAssertNotEqual(files.value as? String, "files·0 id·no")
        element(app, "local-erase").tap()
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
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

        // A relaunch finds nothing of the local account either.
        app.terminate()
        let again = XCUIApplication.fixture("keep")
        let left = element(again, "debug-local-files")
        XCTAssertTrue(left.waitForExistence(timeout: 10))
        XCTAssertEqual(left.value as? String, "files·0 id·no")

    }

    private func launch(_ fixture: String, watch: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(fr)", "-AppleLocale", "fr_FR", "-BelayFixture", fixture]
            + (watch ? ["-BelayWatch", "installed"] : [])
        app.launchFixture()
        return app
    }

    private func erase(_ app: XCUIApplication) {
        compte(app)
        element(app, "local-erase").tap()
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        alert.buttons["Effacer"].firstMatch.tap()
        // The first screen, which opens on sign-in when an instance's address is kept.
        let closed = NSPredicate(format: "exists == false")
        XCTAssertEqual(
            XCTWaiter.wait(for: [expectation(for: closed, evaluatedWith: app.tabBars.firstMatch)], timeout: 10), .completed,
            "the app closes on the first screen")
    }

    func testErasingKeepsWhatBelongsToAnInstanceAndHandsTheWatchNoSession() {
        let app = launch("localStaleSession", watch: true)
        let instance = element(app, "debug-instance-files")
        XCTAssertTrue(instance.waitForExistence(timeout: 10))
        let kept = "store·yes tools·yes address·yes consent·yes"
        XCTAssertEqual(instance.value as? String, kept, "the fixture keeps an instance's files beside the local account")
        erase(app)
        let gone = NSPredicate(format: "value == %@", "files·0 id·no")
        XCTAssertEqual(
            XCTWaiter.wait(for: [expectation(for: gone, evaluatedWith: element(app, "debug-local-files"))], timeout: 5),
            .completed)
        XCTAssertEqual(instance.value as? String, kept, "an instance's store, memory, address and consent stay")
        XCTAssertEqual(element(app, "debug-watch-context").value as? String, "signedOut·0", "the watch is told of no session")
        XCTAssertEqual(element(app, "debug-watch-reply").value as? String, "signedOut", "and handed none")
    }

    func testALaunchEndsAnEraseCutShortAndKeepsUnmarkedFiles() {
        let app = launch("localOrphans")
        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 10), "local mode opens")
        let orphans = element(app, "debug-local-orphans")
        XCTAssertTrue(orphans.waitForExistence(timeout: 5))
        XCTAssertEqual(orphans.value as? String, "marked·0 other·1", "what an erase marked is gone; another account's file stays")
        let files = element(app, "debug-local-files").value as? String ?? ""
        XCTAssertTrue(files.hasSuffix("id·yes") && !files.hasPrefix("files·0 "), "the current local account's files stay: \(files)")
    }

    /// The captures for a review, only when BELAY_CAPTURE names a folder.
    func testLocalReglagesCaptures() throws {
        guard let folder = ProcessInfo.processInfo.environment["BELAY_CAPTURE"] else {
            throw XCTSkip("captures only on demand")
        }
        for (name, largest) in [("q-local-reglages-light", false), ("q-local-reglages-ax3", true)] {
            let app = XCUIApplication()
            app.launchArguments = ["-AppleLanguages", "(fr)", "-AppleLocale", "fr_FR", "-BelayFixture", "local"]
                + (largest ? ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXL"] : [])
            app.launchFixture()
            compte(app)
            let connect = element(app, "local-connect")
            for _ in 0..<4 where !connect.isHittable { app.swipeDown() }
            let url = URL(fileURLWithPath: folder).appendingPathComponent("\(name).png")
            try XCUIScreen.main.screenshot().pngRepresentation.write(to: url)
            app.terminate()
        }
    }
}
