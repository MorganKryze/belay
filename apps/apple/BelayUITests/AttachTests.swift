import XCTest

/// Réglages › Compte in local mode, « Connecter à un serveur »: the address, the notice, the
/// sign-in, then « Avant d'envoyer » with this iPhone's counts. « Envoyer » moves the data to the
/// account and opens it; « Pas maintenant » leaves everything local.
@MainActor
final class AttachTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    private func launch(_ fixture: String, attach: String? = nil) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(fr)", "-AppleLocale", "fr_FR", "-BelayFixture", fixture]
        if let attach { app.launchArguments += ["-BelayAttach", attach] }
        app.launchFixture()
        return app
    }

    /// Réglages › Compte, then « Connecter à un serveur ».
    private func connect(_ app: XCUIApplication) {
        let settings = app.buttons["settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 10), "Accueil leads to Réglages")
        settings.tap()
        let row = element(app, "local-connect")
        // At the largest sizes Compte sits far down, its rows built only once near.
        for _ in 0..<30 where !row.isHittable { app.swipeUp() }
        XCTAssertTrue(row.isEnabled, "the row is on")
        row.tap()
    }

    /// From the address to « Avant d'envoyer ».
    private func preview(_ app: XCUIApplication) {
        connect(app)
        let field = app.textFields["attach-address"]
        XCTAssertTrue(field.waitForExistence(timeout: 10), "the address comes first")
        field.tap()
        field.typeText("belay.example")
        element(app, "attach-submit").tap()
        let accept = element(app, "consent-accept")
        XCTAssertTrue(accept.waitForExistence(timeout: 10), "the notice comes before the sign-in")
        accept.tap()
        XCTAssertTrue(element(app, "attach-question").waitForExistence(timeout: 15), "the preview shows")
    }

    func testAttachCountsThenSends() {
        let app = launch("localAttach")
        preview(app)
        XCTAssertTrue(element(app, "attach-question").label.contains("belay.example"), "the instance is named")
        let weighIns = element(app, "attach-count-weighIns")
        XCTAssertTrue(weighIns.label.contains("3"), "the three weigh-ins are counted: \(weighIns.label)")
        XCTAssertTrue(element(app, "attach-not-now").exists)
        element(app, "attach-send").tap()
        let done = element(app, "attach-done")
        XCTAssertTrue(done.waitForExistence(timeout: 20), "the attach ends")
        XCTAssertTrue(done.label.contains("Tes données sont sur belay.example"), done.label)
        element(app, "attach-ok").tap()
        XCTAssertFalse(done.waitForExistence(timeout: 2), "said once, then gone")
        XCTAssertEqual(element(app, "debug-local-files").value as? String, "files·0 id·no", "the local store went")
        let settings = app.buttons["settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 10))
        settings.tap()
        let line = element(app, "account-line")
        for _ in 0..<8 where !line.exists { app.swipeUp() }
        XCTAssertTrue(line.exists, "the account opens")
    }

    func testPasMaintenantStaysLocal() {
        let app = launch("localAttach")
        preview(app)
        element(app, "attach-not-now").tap()
        XCTAssertFalse(element(app, "attach-question").waitForExistence(timeout: 2), "the screen goes")
        XCTAssertTrue(element(app, "local-line").waitForExistence(timeout: 5), "still local")
        let stale = element(app, "debug-stale")
        let ended = NSPredicate(format: "value == 'token·no id·no address·no'")
        expectation(for: ended, evaluatedWith: stale)
        waitForExpectations(timeout: 10)
        XCTAssertNotEqual(element(app, "debug-local-files").value as? String, "files·0 id·no", "the local store stays")
    }

    func testAnOpenSeanceIsSaidBeforeTheAddress() {
        let app = launch("localAttachBusy")
        connect(app)
        XCTAssertTrue(element(app, "attach-busy").waitForExistence(timeout: 5), "said at once")
        XCTAssertTrue(element(app, "attach-busy").label.contains("Termine ta séance d’abord"))
        XCTAssertFalse(app.textFields["attach-address"].exists, "no address asked")
    }

    func testAStopOfflineSaysTheSendResumes() {
        let app = launch("localAttach", attach: "offline")
        preview(app)
        element(app, "attach-send").tap()
        let later = element(app, "attach-later")
        XCTAssertTrue(later.waitForExistence(timeout: 20), "the stop is said")
        XCTAssertTrue(later.label.contains("L’envoi reprendra à la prochaine ouverture"), later.label)
        XCTAssertTrue(element(app, "attach-retry").exists)
        element(app, "attach-plus-tard").tap()
        XCTAssertTrue(element(app, "local-line").waitForExistence(timeout: 5), "still local")
    }

    /// The captures for a review, only when BELAY_CAPTURE names a folder.
    func testAttachCaptures() throws {
        guard let folder = ProcessInfo.processInfo.environment["BELAY_CAPTURE"] else {
            throw XCTSkip("captures only on demand")
        }
        for (name, appearance, largest) in [
            ("light", XCUIDevice.Appearance.light, false), ("dark", .dark, false), ("ax3", .light, true),
        ] {
            XCUIDevice.shared.appearance = appearance
            let app = XCUIApplication()
            app.launchArguments = ["-AppleLanguages", "(fr)", "-AppleLocale", "fr_FR", "-BelayFixture", "localAttach"]
                + (largest ? ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] : [])
            app.launchFixture()
            preview(app)
            try XCUIScreen.main.screenshot().pngRepresentation.write(
                to: URL(fileURLWithPath: folder).appendingPathComponent("d5-preview-\(name).png"))
            element(app, "attach-send").tap()
            XCTAssertTrue(element(app, "attach-done").waitForExistence(timeout: 20))
            try XCUIScreen.main.screenshot().pngRepresentation.write(
                to: URL(fileURLWithPath: folder).appendingPathComponent("d5-done-\(name).png"))
            app.terminate()
        }
        XCUIDevice.shared.appearance = .light
    }
}
