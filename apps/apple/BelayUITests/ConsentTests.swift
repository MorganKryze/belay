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
        XCTAssertEqual(element(app, "consent-contact").label, "Opérateur, contact@belay.example", "the contact reads with its heading")
        XCTAssertGreaterThanOrEqual(element(app, "consent-contact").frame.height, 44)
        XCTAssertEqual(element(app, "consent-privacy-contact").label, "Confidentialité, privacy@belay.example", "the privacy contact has its own line and heading")
        let mailto = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "mailto:"))
        XCTAssertEqual(mailto.count, 0, "no mailto: is shown")
        XCTAssertTrue(element(app, "consent-what").label.contains("programmes"), "programs are listed as stored")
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

    /// The banner after a 403, then its notice.
    private func openTheNoticeFromTheBanner(_ app: XCUIApplication) {
        let banner = app.buttons["sync-consent"]
        XCTAssertTrue(banner.waitForExistence(timeout: 15), "a banner says consent is needed")
        XCTAssertFalse(app.navigationBars["Ton accord"].exists, "nothing covers the app on its own")
        banner.tap()
        XCTAssertTrue(app.navigationBars["Ton accord"].waitForExistence(timeout: 10), "the banner opens the notice")
    }

    func testAnOldAccountMeeting403SeesTheNotice() {
        let app = launch("fresh", consent: "none", api: "same")
        openTheNoticeFromTheBanner(app)
        XCTAssertEqual(value(app, "debug-sheet"), "0", "no new sign-in for an account already signed in")
        element(app, "consent-accept").tap()
        let gone = NSPredicate(format: "exists == false")
        XCTAssertEqual(
            XCTWaiter.wait(for: [expectation(for: gone, evaluatedWith: app.navigationBars["Ton accord"])], timeout: 10),
            .completed, "the notice goes once accepted")
        XCTAssertEqual(
            XCTWaiter.wait(for: [expectation(for: gone, evaluatedWith: app.buttons["sync-consent"])], timeout: 10),
            .completed, "the banner goes once the consent is recorded")
        XCTAssertTrue(value(app, "debug-consent").hasSuffix("server·yes"), value(app, "debug-consent"))
    }

    func testAnOpenSeanceGoesOnUnderTheBanner() {
        let app = launch("running", consent: "none", api: "same")
        XCTAssertTrue(app.buttons["sync-consent"].waitForExistence(timeout: 15), "a banner, not a cover")
        XCTAssertTrue(app.buttons["Reprendre"].exists, "the séance goes on")
        app.buttons["sync-consent"].tap()
        XCTAssertTrue(element(app, "consent-refuse").waitForExistence(timeout: 10))
        element(app, "consent-refuse").tap()
        XCTAssertTrue(
            app.alerts["Termine ta séance avant de te déconnecter."].waitForExistence(timeout: 5),
            "refusing with a séance open asks to finish it first")
        app.alerts.buttons["OK"].tap()
        XCTAssertFalse(app.textFields["signin-address"].exists, "still signed in")
    }

    func testTheBannerShowsOnEveryTabAndOverAnOpenSeance() {
        let app = launch("running", consent: "none", api: "same")
        let banner = app.buttons["sync-consent"]
        XCTAssertTrue(banner.waitForExistence(timeout: 15), "on Accueil")
        XCTAssertEqual(banner.label, "Voir la notice de l’instance")
        for tab in ["Séances", "Corps", "Outils"] {
            app.tab(tab)
            XCTAssertTrue(banner.waitForExistence(timeout: 5), "on \(tab)")
        }
        app.tab("Accueil")
        app.buttons["Reprendre"].tap()
        let logSet = app.buttons["log-set"]
        XCTAssertTrue(logSet.waitForExistence(timeout: 5), "the séance's cover")
        // The tabs' bar stays beneath the cover: the cover's own is the one in reach.
        let onCover = app.buttons.matching(identifier: "sync-consent")
            .allElementsBoundByIndex.first { $0.isHittable }
        XCTAssertNotNil(onCover, "over the open séance")
        XCTAssertTrue(logSet.isHittable, "the ✓ stays within reach")
        XCTAssertLessThan(onCover?.frame.maxY ?? .infinity, logSet.frame.minY, "the bar never covers the foot")
    }

    func testTheBannerPushesAccueilDownAtTheLargestTextSizes() {
        let app = launch(
            "fresh", consent: "none", api: "same",
            extra: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXL"])
        let banner = app.buttons["sync-consent"]
        XCTAssertTrue(banner.waitForExistence(timeout: 15))
        let sentence = app.staticTexts["Ton accord est nécessaire pour synchroniser"]
        let settings = app.buttons["settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        let bottom = max(sentence.frame.maxY, banner.frame.maxY)
        XCTAssertLessThanOrEqual(bottom, settings.frame.minY, "the bar sits above Accueil's header, never over it")
        let card = app.buttons["day-card-action"]
        if card.exists { XCTAssertLessThan(bottom, card.frame.minY, "nor over the day's card") }
    }

    func testTheCoversToolbarStaysBelowTheBarAtEverySize() {
        for largest in [false, true] {
            let app = launch(
                "running", consent: "none", api: "same",
                extra: largest ? ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXL"] : [])
            XCTAssertTrue(app.buttons["sync-consent"].waitForExistence(timeout: 15))
            app.buttons["Reprendre"].tap()
            let lower = app.buttons["Réduire la séance"]
            let pause = app.buttons["Mettre la séance en pause"]
            XCTAssertTrue(lower.waitForExistence(timeout: 5), "the séance's cover")
            let bar = app.buttons.matching(identifier: "sync-consent").allElementsBoundByIndex.first { $0.isHittable }
            let bottom = bar?.frame.maxY ?? .infinity
            for button in [lower, pause] {
                XCTAssertTrue(button.isHittable, "\(button.label), largest \(largest)")
                XCTAssertGreaterThanOrEqual(button.frame.minY, bottom, "\(button.label) under the bar, largest \(largest)")
            }
            app.terminate()
        }
    }

    func testTheCoversBarOpensTheNoticeOverTheSeance() {
        let app = launch("running", consent: "none", api: "same")
        XCTAssertTrue(app.buttons["sync-consent"].waitForExistence(timeout: 15))
        app.buttons["Reprendre"].tap()
        XCTAssertTrue(app.buttons["Réduire la séance"].waitForExistence(timeout: 5))
        let bar = app.buttons.matching(identifier: "sync-consent").allElementsBoundByIndex.first { $0.isHittable }
        bar?.tap()
        XCTAssertTrue(element(app, "consent-refuse").waitForExistence(timeout: 10), "the notice shows over the cover")
    }

    func testAnOldAccountRefusingIsSignedOutHere() {
        let app = launch("fresh", consent: "none", api: "same")
        openTheNoticeFromTheBanner(app)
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
        XCTAssertFalse(app.buttons["sync-consent"].exists)
    }

    func testAFailedPostAfterAcceptingShowsTheBannerAgain() {
        let app = launch("fresh", consent: "failing", api: "same")
        openTheNoticeFromTheBanner(app)
        element(app, "consent-accept").tap()
        let gone = NSPredicate(format: "exists == false")
        XCTAssertEqual(
            XCTWaiter.wait(for: [expectation(for: gone, evaluatedWith: app.navigationBars["Ton accord"])], timeout: 10),
            .completed)
        XCTAssertTrue(app.buttons["sync-consent"].waitForExistence(timeout: 10), "the banner says it again")
        XCTAssertEqual(value(app, "debug-consent"), "kept·1 server·no", "the tap stays for the next try")
    }

    func testAnnulerAfterAnUnreadableNoticeSignsNoOneOut() {
        let app = launch("fresh", consent: "unreadable", api: "same")
        let banner = app.buttons["sync-consent"]
        XCTAssertTrue(banner.waitForExistence(timeout: 15))
        banner.tap()
        XCTAssertTrue(element(app, "consent-retry").waitForExistence(timeout: 10), "a retry is offered")
        element(app, "consent-refuse").tap()
        XCTAssertTrue(banner.waitForExistence(timeout: 10), "back in the app, the banner still there")
        XCTAssertFalse(app.textFields["signin-address"].exists, "still signed in")
    }

    func testEachSignInAsksAgainAfterACancelledSheet() {
        let app = launch("welcome", consent: "none", extra: ["-BelaySheet", "cancelOnce"])
        reachTheNotice(app)
        element(app, "consent-accept").tap()
        XCTAssertTrue(app.staticTexts["signin-problem"].waitForExistence(timeout: 10), "the cancel is said")
        XCTAssertEqual(value(app, "debug-consent"), "kept·none server·no", "the tap went with the cancel")
        app.buttons["signin-submit"].tap()
        XCTAssertTrue(app.navigationBars["Ton accord"].waitForExistence(timeout: 10), "the notice shows again")
    }

    func testANoticeReadLateDoesNotFollowIntoLocalMode() {
        let app = launch("welcome", extra: ["-BelayNoticeDelay", "8"])
        let server = element(app, "welcome-server")
        XCTAssertTrue(server.waitForExistence(timeout: 10))
        server.tap()
        let field = app.textFields["signin-address"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("belay.example")
        app.buttons["signin-submit"].tap()
        app.navigationBars.buttons.firstMatch.tap()
        element(app, "welcome-local").tap()
        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 10), "local mode opens")
        XCTAssertFalse(app.navigationBars["Ton accord"].waitForExistence(timeout: 10), "the late notice shows nowhere")
        XCTAssertTrue(app.tabBars.firstMatch.exists)
    }

    func testTheTitleIsShownLarge() {
        let app = launch("welcome")
        reachTheNotice(app)
        let title = app.navigationBars["Ton accord"].staticTexts["Ton accord"]
        XCTAssertTrue(title.isHittable, "the title is on screen")
        XCTAssertGreaterThan(title.frame.height, 30, "a large title")
        XCTAssertTrue(app.windows.firstMatch.frame.contains(title.frame))
    }

    func testValuesFromTheInstanceReadVerbatim() {
        let odd = "**France** [x](https://evil.example)"
        let app = launch("welcome", extra: ["-BelayNoticeLocation", odd])
        reachTheNotice(app)
        XCTAssertTrue(element(app, "consent-where").label.contains(odd), element(app, "consent-where").label)
    }

    func testReglagesSaysWithdrawingIsDeleting() {
        let app = launch("fresh")
        let settings = app.buttons["settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 10))
        settings.tap()
        let line = element(app, "account-withdraw")
        for _ in 0..<4 where !line.exists { app.swipeUp() }
        XCTAssertEqual(line.label, "Retirer ton accord, c’est supprimer ton compte.")
    }

    func testConfidentialiteOpensTheInstancePage() {
        let app = launch("welcome")
        reachTheNotice(app)
        let privacy = element(app, "consent-privacy")
        for _ in 0..<4 where !privacy.exists { app.swipeUp() }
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
        // The read order is the tree's order, which the query keeps; the list is read as it scrolls.
        var ids: [String] = []
        for _ in 0..<4 {
            ids += app.descendants(matching: .any)
                .matching(NSPredicate(format: "identifier BEGINSWITH %@", "consent-")).allElementsBoundByIndex
                .map(\.identifier).filter(order.contains)
            if ids.contains("consent-privacy") { break }
            app.swipeUp()
        }
        XCTAssertEqual(ids.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }, order)
        // VoiceOver reads by place on the screen: the decision comes after the notice it answers.
        XCTAssertGreaterThan(element(app, "consent-refuse").frame.minY, element(app, "consent-accept").frame.minY)
        XCTAssertGreaterThan(element(app, "consent-accept").frame.minY, element(app, "consent-privacy").frame.minY)
        XCTAssertTrue(element(app, "consent-withdraw").waitForExistence(timeout: 3))
        XCTAssertTrue(element(app, "consent-withdraw").label.contains("supprimer ton compte"), "withdrawing is said")
    }

    func testLocalModeDropsAStaleServerSession() {
        // A token kept with no owner named, its instance unreachable: the phone stays signed out.
        let app = launch("staleUnreachable")
        XCTAssertTrue(app.textFields["signin-address"].waitForExistence(timeout: 10))
        XCTAssertEqual(value(app, "debug-stale"), "token·yes id·no address·yes")
        app.navigationBars.buttons.firstMatch.tap()
        let local = element(app, "welcome-local")
        XCTAssertTrue(local.waitForExistence(timeout: 5))
        local.tap()
        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 10))
        XCTAssertEqual(value(app, "debug-stale"), "token·no id·no address·no", "a later launch could sign back in")
    }

    func testLocalModeDropsAStaleUserId() {
        let app = launch("staleId")
        XCTAssertEqual(value(app, "debug-stale"), "token·yes id·yes address·no")
        let local = element(app, "welcome-local")
        XCTAssertTrue(local.waitForExistence(timeout: 10))
        local.tap()
        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 10))
        XCTAssertEqual(value(app, "debug-stale"), "token·no id·no address·no")
    }

    /// The captures for a review, only when BELAY_CAPTURE names a folder.
    func testConsentCaptures() throws {
        guard let folder = ProcessInfo.processInfo.environment["BELAY_CAPTURE"] else {
            throw XCTSkip("captures only on demand")
        }
        for (name, appearance, largest) in [
            ("i6-consent-light", XCUIDevice.Appearance.light, false), ("i6-consent-dark", .dark, false),
            ("i6-consent-ax3", .light, true), ("i8-consent-two-contacts-light", .light, false),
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
        for (name, appearance) in [("q-banner-ax3", XCUIDevice.Appearance.light), ("q-banner-ax3-dark", .dark)] {
            XCUIDevice.shared.appearance = appearance
            let app = launch(
                "fresh", consent: "none", api: "same",
                extra: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXL"])
            XCTAssertTrue(app.buttons["sync-consent"].waitForExistence(timeout: 15))
            let url = URL(fileURLWithPath: folder).appendingPathComponent("\(name).png")
            try XCUIScreen.main.screenshot().pngRepresentation.write(to: url)
            app.terminate()
        }
        XCUIDevice.shared.appearance = .light
    }
}
