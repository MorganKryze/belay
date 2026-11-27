import XCTest

/// The first screen of a phone that keeps no account and no local store: « Utilisation locale »,
/// recommended, or « Connecter à un serveur »; and local mode, which keeps everything on the phone
/// and sends nothing. `welcome` keeps nothing, `local` keeps a local account from an earlier launch.
@MainActor
final class WelcomeTests: XCTestCase {
    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    /// How many requests the app sent since the launch, as the fixture's client counts them.
    private func requests(_ app: XCUIApplication) -> String? {
        element(app, "debug-network").value as? String
    }

    /// From the first screen into local mode, on Accueil.
    private func startLocal(_ app: XCUIApplication) {
        let local = element(app, "welcome-local")
        XCTAssertTrue(local.waitForExistence(timeout: 10), "the first screen shows")
        local.tap()
        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 10), "local mode opens the app")
    }

    func testNothingKeptShowsBothCardsWithLocalRecommended() {
        let words = [
            ("fr", "Recommandé", "Tu pourras connecter un serveur plus tard sans rien perdre.", "Connecter à un serveur"),
            ("en", "Recommended", "You can connect a server later without losing anything.", "Connect to a server"),
        ]
        for (language, tag, why, server) in words {
            let app = XCUIApplication.fixture("welcome", english: language == "en")
            let local = element(app, "welcome-local")
            XCTAssertTrue(local.waitForExistence(timeout: 10), language)
            XCTAssertTrue(local.label.contains(tag), "the local card is marked recommended: \(local.label)")
            XCTAssertTrue(local.label.contains(why), "it says why: \(local.label)")
            let remote = element(app, "welcome-server")
            XCTAssertTrue(remote.label.contains(server), remote.label)
            XCTAssertFalse(remote.label.contains(tag), "only the local card is recommended")
            XCTAssertLessThan(local.frame.minY, remote.frame.minY, "the recommended card comes first")
            XCTAssertFalse(app.tabBars.firstMatch.exists, "nothing opens before a choice")
            remote.tap()
            XCTAssertTrue(app.textFields["signin-address"].waitForExistence(timeout: 5), "the server card leads to the sign-in")
            app.terminate()
        }
    }

    func testLocalModeKeepsASetAndAWeighInAcrossARelaunch() {
        var app = XCUIApplication.fixture("welcome")
        startLocal(app)
        XCTAssertFalse(app.navigationBars.staticTexts["Bonjour Ada"].exists, "Accueil greets with no name")
        app.tab("Corps")
        element(app, "corps-add").tap()
        XCTAssertTrue(app.sheetTitle("Pesée").waitForExistence(timeout: 5))
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "the keypad is open")
        element(app, "weighin-kg").typeText("79,4")
        let save = element(app, "weighin-save")
        XCTAssertTrue(save.waitFor(NSPredicate(format: "isEnabled == true"), timeout: 5), "79,4 turns ✓ on")
        save.tap()
        XCTAssertTrue(element(app, "weighin-kg").waitForNonExistence(timeout: 5), "the sheet closes")
        app.terminate()

        app = XCUIApplication.fixture("keep")
        XCTAssertFalse(element(app, "welcome-local").waitForExistence(timeout: 3), "a kept local store opens as it is")
        app.tab("Corps")
        XCTAssertTrue(app.swipeUpUntil(element(app, "today.weighIn")))
        XCTAssertEqual(element(app, "today.weighIn").label, "Pesée, 79,4 kilos", "the weigh-in is kept")
        app.tab("Accueil")
        app.openPreview()
        app.buttons["Commencer la séance"].tap()
        XCTAssertTrue(element(app, "log-set").waitForExistence(timeout: 5), "the session opens")
        element(app, "log-set").tap()
        // The store's own count of the open session's set writes: nothing drains it in local mode.
        let sets = element(app, "fixture-queue")
        XCTAssertTrue(sets.waitFor(NSPredicate(format: "value == '1'"), timeout: 5), "the first set is logged")
        app.terminate()

        app = XCUIApplication.fixture("keep")
        XCTAssertTrue(app.buttons["resume-accessory"].waitForExistence(timeout: 10), "the session is still open")
        XCTAssertEqual(element(app, "fixture-queue").value as? String, "1", "the logged set is kept")
    }

    func testLocalModeSendsNothing() {
        let app = XCUIApplication.fixture("welcome")
        startLocal(app)
        app.tab("Corps")
        element(app, "corps-add").tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "the keypad is open")
        element(app, "weighin-kg").typeText("79,4")
        element(app, "weighin-save").tap()
        // Back from the background: a signed-in phone would check its instance and sync here.
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 5))
        sleep(3)
        XCTAssertEqual(requests(app), "0", "no request left the phone")
        app.tab("Accueil")
        app.openReglages()
        XCTAssertFalse(element(app, "signout").exists, "nothing waits to be sent, so no sign-out counts it")
    }

    func testAKeptAccountOpensAsToday() {
        var app = XCUIApplication.fixture("fresh")
        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 10), "a kept session opens the app")
        XCTAssertFalse(element(app, "welcome-local").exists)
        XCTAssertTrue(
            element(app, "debug-network").waitFor(NSPredicate(format: "value != '0'"), timeout: 10),
            "a signed-in launch asks its instance, so the count can tell")
        app.terminate()
        app = XCUIApplication.fixture("local")
        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 10), "a kept local store opens the app")
        XCTAssertFalse(element(app, "welcome-local").exists)
        XCTAssertEqual(requests(app), "0", "local mode asks no instance")
        app.terminate()
        app = XCUIApplication.fixture("signedOut")
        XCTAssertTrue(app.textFields["signin-address"].waitForExistence(timeout: 10), "a kept address opens the sign-in")
    }

    func testTheLargestTextKeepsBothCardsReachable() {
        let app = XCUIApplication.fixture("welcome", appearance: .light, largest: true)
        let width = app.windows.firstMatch.frame.width
        for id in ["welcome-local", "welcome-server"] {
            let card = element(app, id)
            XCTAssertTrue(card.waitForExistence(timeout: 10), id)
            XCTAssertTrue(app.swipeUpUntil(card), "\(id) is reached")
            XCTAssertLessThanOrEqual(card.frame.maxX, width, "\(id) fits the width")
            XCTAssertGreaterThanOrEqual(card.frame.height, 44, "\(id) is a 44 pt target")
        }
        element(app, "welcome-server").tap()
        XCTAssertTrue(app.textFields["signin-address"].waitForExistence(timeout: 5), "the server card still leads on")
    }

    /// Whether the store holds a session in progress, and how many times Santé was read for the
    /// weigh-in import, as the fixture's probes say.
    private func openSession(_ app: XCUIApplication) -> String? { element(app, "debug-active-session").value as? String }
    private func healthReads(_ app: XCUIApplication) -> Int {
        Int(element(app, "debug-health-reads").value as? String ?? "") ?? 0
    }

    func testLocalModeClosesAForgottenSessionAndImportsAtLaunch() {
        let app = XCUIApplication.fixture("localForgotten", health: "allowed")
        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(
            element(app, "debug-active-session").waitFor(NSPredicate(format: "value == 'none'"), timeout: 10),
            "the session left open past the limit is closed: \(openSession(app) ?? "nil")")
        XCTAssertTrue(
            element(app, "debug-health-reads").waitFor(NSPredicate(format: "value != '0'"), timeout: 10),
            "Santé's weigh-ins were read for the import")
    }

    func testLocalModeClosesAForgottenSessionAndImportsOnReturn() {
        let app = XCUIApplication.fixture("localForgetting", health: "allowed")
        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(
            element(app, "debug-active-session").waitFor(NSPredicate(format: "value == 'open'"), timeout: 10),
            "the session is still within the limit at launch")
        // The session passes the limit 40 s after the launch; nothing but a return closes it.
        sleep(45)
        XCTAssertEqual(openSession(app), "open", "nothing closes it while the app stays in front")
        let before = healthReads(app)
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(
            element(app, "debug-active-session").waitFor(NSPredicate(format: "value == 'none'"), timeout: 10),
            "the return closes the forgotten session")
        XCTAssertTrue(
            element(app, "debug-health-reads").waitFor(NSPredicate(format: "value != %@", String(before)), timeout: 10),
            "the return runs the import again")
    }

    func testLocalModeTellsTheWatchNoSessionOverAStaleOne() {
        let app = XCUIApplication()
        app.launchArguments = [
            "-AppleLanguages", "(fr)", "-AppleLocale", "fr_FR", "-BelayFixture", "localStaleSession",
            "-BelayWatch", "installed",
        ]
        app.launchFixture()
        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 10), "local mode opens")
        let told = element(app, "debug-watch-context")
        XCTAssertTrue(told.waitForExistence(timeout: 5))
        XCTAssertEqual(told.value as? String, "signedOut·0", "the watch is told of no session")
        XCTAssertEqual(element(app, "debug-watch-reply").value as? String, "signedOut", "and handed none")
    }
}
