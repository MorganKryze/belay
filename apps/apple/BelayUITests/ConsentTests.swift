import XCTest

/// The instance's notice, asked after the address and before any sign-in, and again for an account
/// whose instance holds no consent yet.
@MainActor
final class ConsentTests: XCTestCase {
    private func launch(
        _ fixture: String, consent: String? = nil, api: String? = nil, extra: [String] = []
    ) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(fr)", "-AppleLocale", "fr_FR", "-BelayFixture", fixture]
            + (consent.map { ["-BelayConsent", $0] } ?? []) + (api.map { ["-BelayApi", $0] } ?? []) + extra
        app.launchFixture()
        return app
    }

    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    private func value(_ app: XCUIApplication, _ id: String) -> String {
        element(app, id).value as? String ?? ""
    }

    /// From the first screen to the notice: « Connecter à un serveur », the address, Se connecter.
    private func reachTheNotice(_ app: XCUIApplication) {
        let server = element(app, "welcome-server")
        XCTAssertTrue(server.waitForExistence(timeout: 10), "the first screen offers a server")
        server.tap()
        let field = app.textFields["signin-address"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("belay.example")
        app.buttons["signin-submit"].tap()
        XCTAssertTrue(app.navigationBars["Ton accord"].waitForExistence(timeout: 10), "the notice shows")
    }

    func testTheNoticeComesAfterTheAddressAndBeforeSignIn() {
        let app = launch("welcome", consent: "none")
        reachTheNotice(app)
        XCTAssertEqual(value(app, "debug-sheet"), "0", "the sign-in sheet opened before the tap")
        XCTAssertFalse(app.tabBars.firstMatch.exists, "signed in before the tap")
        XCTAssertTrue(element(app, "consent-instance").label.contains("belay.example"))
        XCTAssertTrue(element(app, "consent-instance").label.contains("Club du Rocher"), "the operator is named")
        XCTAssertTrue(
            element(app, "consent-instance").label.contains("contact@belay.example"),
            "the contact reads as an address, without mailto")
        element(app, "consent-accept").tap()
        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 10), "signed in after the tap")
        XCTAssertEqual(value(app, "debug-sheet"), "1")
        let recorded = NSPredicate(format: "value CONTAINS %@", "server·yes")
        XCTAssertEqual(
            XCTWaiter.wait(for: [expectation(for: recorded, evaluatedWith: element(app, "debug-consent"))], timeout: 10),
            .completed, "the instance records the consent: \(value(app, "debug-consent"))")
    }

    func testRefuserGoesBackToTheAddressAndSignsNothingIn() {
        // An older tap kept from before, to a notice the instance no longer serves.
        let app = launch("welcome", consent: "outdated")
        reachTheNotice(app)
        element(app, "consent-refuse").tap()
        XCTAssertTrue(app.textFields["signin-address"].waitForExistence(timeout: 5), "back to the address")
        XCTAssertEqual(value(app, "debug-sheet"), "0", "nothing signed in")
        XCTAssertFalse(app.tabBars.firstMatch.exists)
        XCTAssertEqual(value(app, "debug-consent"), "kept·none server·no", "the older tap is forgotten")
    }

    func testAnOldAccountMeeting403SeesTheNotice() {
        let app = launch("fresh", consent: "none", api: "same")
        // Over the app, wherever it stands: Réglages is pushed under it here.
        XCTAssertTrue(app.navigationBars["Ton accord"].waitForExistence(timeout: 15), "the notice shows over the app")
        XCTAssertEqual(value(app, "debug-sheet"), "0", "no new sign-in for an account already signed in")
        element(app, "consent-accept").tap()
        let gone = NSPredicate(format: "exists == false")
        XCTAssertEqual(
            XCTWaiter.wait(for: [expectation(for: gone, evaluatedWith: app.navigationBars["Ton accord"])], timeout: 10),
            .completed, "the notice goes once accepted")
        XCTAssertTrue(app.tabBars.firstMatch.exists)
        XCTAssertTrue(value(app, "debug-consent").hasSuffix("server·yes"), value(app, "debug-consent"))
    }

    func testAnOldAccountRefusingIsSignedOutHere() {
        let app = launch("fresh", consent: "none", api: "same")
        XCTAssertTrue(app.navigationBars["Ton accord"].waitForExistence(timeout: 15))
        element(app, "consent-refuse").tap()
        XCTAssertTrue(app.textFields["signin-address"].waitForExistence(timeout: 10), "signed out on this phone")
        XCTAssertEqual(value(app, "debug-consent"), "kept·none server·no")
    }

    func testAKeptTapIsSentWithoutAskingAgain() {
        let app = launch("fresh", consent: "kept", api: "same")
        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 10))
        let recorded = NSPredicate(format: "value == %@", "kept·none server·yes")
        XCTAssertEqual(
            XCTWaiter.wait(for: [expectation(for: recorded, evaluatedWith: element(app, "debug-consent"))], timeout: 10),
            .completed, value(app, "debug-consent"))
        XCTAssertFalse(app.navigationBars["Ton accord"].exists)
    }

    func testConfidentialiteOpensTheInstancePage() {
        let app = launch("welcome")
        reachTheNotice(app)
        let privacy = element(app, "consent-privacy")
        XCTAssertEqual(privacy.value as? String, "https://belay.example/privacy", "the instance's own page")
        // The row sits under the foot's buttons until the list is scrolled.
        app.swipeUp()
        privacy.tap()
        let opened = NSPredicate(format: "value == %@", "https://belay.example/privacy")
        XCTAssertEqual(
            XCTWaiter.wait(for: [expectation(for: opened, evaluatedWith: element(app, "debug-page"))], timeout: 10),
            .completed, "Safari's sheet opens on the instance's page")
    }

    func testVoiceOverReadsTheNoticeInOrder() {
        let app = launch("welcome")
        reachTheNotice(app)
        let order = [
            "consent-instance", "consent-what", "consent-who", "consent-where", "consent-howlong", "consent-rights",
            "consent-privacy",
        ]
        for id in order { XCTAssertTrue(element(app, id).waitForExistence(timeout: 3), id) }
        // The read order is the tree's order, which the query keeps.
        let ids = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", "consent-")).allElementsBoundByIndex
            .map(\.identifier).filter(order.contains)
        XCTAssertEqual(ids.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }, order)
        // VoiceOver reads by place on the screen: the decision comes after the notice it answers.
        XCTAssertGreaterThan(element(app, "consent-accept").frame.minY, element(app, "consent-instance").frame.maxY)
        XCTAssertGreaterThan(element(app, "consent-refuse").frame.minY, element(app, "consent-accept").frame.minY)
        XCTAssertTrue(app.navigationBars["Ton accord"].staticTexts["Ton accord"].exists, "the title is the bar's")
        app.swipeUp()
        XCTAssertTrue(element(app, "consent-withdraw").waitForExistence(timeout: 3))
        XCTAssertTrue(element(app, "consent-withdraw").label.contains("supprimer ton compte"), "withdrawing is said")
    }

    func testLocalModeDropsAStaleServerSession() {
        // A token kept with no owner named, its instance unreachable: the phone stays signed out.
        let app = launch("staleUnreachable")
        XCTAssertTrue(app.textFields["signin-address"].waitForExistence(timeout: 10))
        XCTAssertEqual(value(app, "debug-stale"), "token·yes address·yes")
        app.navigationBars.buttons.firstMatch.tap()
        let local = element(app, "welcome-local")
        XCTAssertTrue(local.waitForExistence(timeout: 5))
        local.tap()
        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 10))
        XCTAssertEqual(value(app, "debug-stale"), "token·no address·no", "a later launch could sign back in")
    }

    /// The captures for a review, only when BELAY_CAPTURE names a folder.
    func testConsentCaptures() throws {
        guard let folder = ProcessInfo.processInfo.environment["BELAY_CAPTURE"] else {
            throw XCTSkip("captures only on demand")
        }
        for (name, appearance, largest) in [
            ("i6-consent-light", XCUIDevice.Appearance.light, false), ("i6-consent-dark", .dark, false),
            ("i6-consent-ax3", .light, true),
        ] {
            XCUIDevice.shared.appearance = appearance
            let app = launch(
                "welcome",
                extra: largest ? ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXL"] : [])
            reachTheNotice(app)
            let url = URL(fileURLWithPath: folder).appendingPathComponent("\(name).png")
            try XCUIScreen.main.screenshot().pngRepresentation.write(to: url)
            app.terminate()
        }
        XCUIDevice.shared.appearance = .light
    }
}
