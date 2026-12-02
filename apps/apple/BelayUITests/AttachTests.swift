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

    private func launch(_ fixture: String, attach: String? = nil, more: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(fr)", "-AppleLocale", "fr_FR", "-BelayFixture", fixture] + more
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

    /// From the address to the notice's « J'accepte », tapped.
    private func signIn(_ app: XCUIApplication) {
        connect(app)
        address(app)
        let accept = element(app, "consent-accept")
        XCTAssertTrue(app.reachFoot(accept), "the notice comes before the sign-in")
        accept.tap()
    }

    private func address(_ app: XCUIApplication) {
        // At the accessibility sizes the address wraps: a text view, not a field.
        let field = element(app, "attach-address")
        XCTAssertTrue(field.waitForExistence(timeout: 10), "the address comes first")
        field.tap()
        field.typeText("belay.example")
        let submit = element(app, "attach-submit")
        XCTAssertTrue(app.reachFoot(submit, timeout: 2))
        submit.tap()
    }

    /// From the address to « Avant d'envoyer ».
    private func preview(_ app: XCUIApplication) {
        signIn(app)
        XCTAssertTrue(element(app, "attach-question").waitForExistence(timeout: 15), "the preview shows")
    }

    /// The session the sign-in opened is gone, and with it no address was kept.
    private func ended(_ app: XCUIApplication) {
        let ended = NSPredicate(format: "value == 'token·no id·no address·no'")
        expectation(for: ended, evaluatedWith: element(app, "debug-stale"))
        waitForExpectations(timeout: 10)
    }

    func testAnIdentityOfflineBeforeThePreviewSaysNothingWasSent() {
        let app = launch("localAttach", attach: "meOffline")
        signIn(app)
        XCTAssertTrue(element(app, "attach-nothing").waitForExistence(timeout: 15), "nothing left the phone")
        XCTAssertFalse(element(app, "attach-later").exists, "no resume is promised")
        ended(app)
    }

    /// Each stop before the preview: nothing sent, and nothing promised for later.
    private func nothingSent(attach: String?, more: [String] = []) {
        let app = launch("localAttach", attach: attach, more: more)
        signIn(app)
        XCTAssertTrue(element(app, "attach-nothing").waitForExistence(timeout: 15), "nothing left the phone")
        XCTAssertFalse(element(app, "attach-later").exists, "no resume is promised")
        ended(app)
        app.terminate()
    }

    func testAConsentTheServerDoesNotTakeSaysNothingWasSent() {
        nothingSent(attach: nil, more: ["-BelayConsent", "failing"])
    }

    func testAPullThatFailsSaysNothingWasSent() {
        nothingSent(attach: "pullFails")
    }

    func testTheIdentityStopForgetsTheKeptTap() {
        let app = launch("localAttach", attach: "meOffline")
        signIn(app)
        XCTAssertTrue(element(app, "attach-nothing").waitForExistence(timeout: 15))
        let none = NSPredicate(format: "value BEGINSWITH 'kept·none'")
        expectation(for: none, evaluatedWith: element(app, "debug-consent"))
        waitForExpectations(timeout: 10)
    }

    func testTheSignInIsMarkedUntilThePreview() {
        let app = launch("localAttach", attach: "meHangs")
        signIn(app)
        let marked = NSPredicate(format: "value == 'yes'")
        expectation(for: marked, evaluatedWith: element(app, "debug-signing-in"))
        waitForExpectations(timeout: 10)
    }

    func testAStopAfterSomeChangesWentSaysAPartWent() {
        let app = launch("localAttach", attach: "consentMidRun")
        preview(app)
        element(app, "attach-send").tap()
        let partly = element(app, "attach-partly")
        XCTAssertTrue(partly.waitForExistence(timeout: 20), "the stop is said")
        XCTAssertTrue(partly.label.contains("Une partie a été envoyée"), partly.label)
        XCTAssertFalse(element(app, "attach-nothing").exists)
    }

    func testAPhoneHoldingOnlyAProfileStillShowsThePreview() {
        let app = launch("localAttachProfile")
        preview(app)
    }

    func testAPhoneHoldingOnlyARemovedWeighInStillShowsThePreview() {
        let app = launch("localAttachRemoved")
        preview(app)
    }

    func testAResumeAtLaunchSaysWhyTheRowAndTheStartWait() {
        let app = launch("localAttach", attach: "resuming,syncHangs")
        let open = app.buttons["Voir la séance"]
        XCTAssertTrue(open.waitForExistence(timeout: 10))
        open.tap()
        XCTAssertTrue(element(app, "start-attaching").waitForExistence(timeout: 10), "the start says why it waits")
        XCTAssertFalse(app.buttons["Commencer la séance"].isEnabled, "the start waits")
        app.navigationBars.buttons.firstMatch.tap()
        let settings = app.buttons["settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 10))
        settings.tap()
        let row = element(app, "local-connect")
        for _ in 0..<30 where !row.isHittable { app.swipeUp() }
        XCTAssertFalse(row.isEnabled, "the row waits")
        XCTAssertTrue(element(app, "local-attaching").exists, "and says why")
    }

    func testAResumeHeldByAnEarlierInstanceSaysItMustBeUpdated() {
        let app = launch("localAttach", attach: "resuming", more: ["-BelayApi", "behind"])
        let open = app.buttons["Voir la séance"]
        XCTAssertTrue(open.waitForExistence(timeout: 10))
        open.tap()
        let start = element(app, "start-attach-held")
        XCTAssertTrue(start.waitForExistence(timeout: 10), "the start says the instance must be updated")
        XCTAssertTrue((start.label as String).contains("Ton instance doit être mise à jour"))
        XCTAssertTrue(app.buttons["Commencer la séance"].isEnabled, "nothing is sent, so the séance starts")
        app.navigationBars.buttons.firstMatch.tap()
        let settings = app.buttons["settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 10))
        settings.tap()
        let line = element(app, "local-attach-held")
        for _ in 0..<30 where !line.exists { app.swipeUp() }
        XCTAssertTrue(line.exists, "Réglages says it too")
        XCTAssertFalse(element(app, "local-attaching").exists, "and no send is under way")
    }

    func testAStopIsSaidAtOnceWhileTheLogoutNeverAnswers() {
        let app = launch("localAttach", attach: "meOffline,logoutHangs")
        signIn(app)
        XCTAssertTrue(element(app, "attach-nothing").waitForExistence(timeout: 5), "said with no wait on the logout")
    }

    func testTheRefusedChangesAreNamedInPlainWords() {
        let app = launch("localAttach", attach: "refusing")
        preview(app)
        element(app, "attach-send").tap()
        XCTAssertTrue(element(app, "attach-keep").waitForExistence(timeout: 20), "the refusal is said")
        let rows = app.descendants(matching: .any)
        XCTAssertTrue(rows.matching(NSPredicate(format: "label BEGINSWITH 'Pesée'")).firstMatch.exists, "a weigh-in is named")
        let set = rows.matching(NSPredicate(format: "label BEGINSWITH 'Série'")).firstMatch
        XCTAssertTrue(set.exists, "a set is named")
        XCTAssertTrue(set.label.contains("série 1"), "its exercise and number: \(set.label)")
        let year = String(Calendar.current.component(.year, from: .now))
        let seance = rows.matching(NSPredicate(format: "label BEGINSWITH 'Séance, '")).firstMatch
        XCTAssertTrue(seance.exists, "the séance is named")
        XCTAssertTrue(seance.label.contains(" · ") && seance.label.contains(year), "its name and day: \(seance.label)")
        // No id, as a UUID's dashes and hex would read.
        XCTAssertFalse(rows.matching(NSPredicate(format: "label MATCHES '.*[0-9a-f]{8}-[0-9a-f]{4}.*'")).firstMatch.exists,
                       "no raw key")
    }

    func testTheAccountsCountsSayTheyAreOnTheAccount() {
        let app = launch("localAttach", attach: "held")
        preview(app)
        let weighIns = element(app, "attach-count-weighIns")
        XCTAssertTrue(weighIns.label.contains("sur ton compte"), weighIns.label)
        XCTAssertFalse(weighIns.label.contains("déjà ici"), weighIns.label)
    }

    func testTheCloseDuringTheCheckLeavesNoNoticeBehind() {
        let app = launch("localAttach", more: ["-BelayNoticeDelay", "3"])
        connect(app)
        address(app)
        element(app, "attach-close").tap()
        XCTAssertTrue(element(app, "local-connect").waitForExistence(timeout: 5))
        element(app, "local-connect").tap()
        XCTAssertTrue(app.textFields["attach-address"].waitForExistence(timeout: 5), "the address again")
        XCTAssertFalse(element(app, "consent-accept").waitForExistence(timeout: 5), "the late notice is not shown")
    }

    func testTheCloseOnThePreviewStaysLocal() {
        let app = launch("localAttach")
        preview(app)
        element(app, "attach-close").tap()
        XCTAssertTrue(element(app, "local-line").waitForExistence(timeout: 5), "still local")
        ended(app)
        XCTAssertNotEqual(element(app, "debug-local-files").value as? String, "files·0 id·no", "the local store stays")
    }

    func testLesGarderStaysLocal() {
        let app = launch("localAttach", attach: "refusing")
        preview(app)
        element(app, "attach-send").tap()
        let keep = element(app, "attach-keep")
        XCTAssertTrue(keep.waitForExistence(timeout: 20))
        keep.tap()
        XCTAssertTrue(element(app, "local-line").waitForExistence(timeout: 5), "still local")
        ended(app)
        XCTAssertNotEqual(element(app, "debug-local-files").value as? String, "files·0 id·no", "the local store stays")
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

    /// At the largest text size « Avant d'envoyer » ends on its actions, reached by scrolling.
    func testThePreviewActionsScrollAtTheLargestSize() {
        let app = launch("localAttach", more: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
        preview(app)
        let send = element(app, "attach-send")
        app.footScrolls(send)
        send.tap()
        XCTAssertTrue(element(app, "attach-done").waitForExistence(timeout: 20), "the send goes")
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
            let send = element(app, "attach-send")
            XCTAssertTrue(app.reachFoot(send))
            send.tap()
            XCTAssertTrue(element(app, "attach-done").waitForExistence(timeout: 20))
            try XCUIScreen.main.screenshot().pngRepresentation.write(
                to: URL(fileURLWithPath: folder).appendingPathComponent("d5-done-\(name).png"))
            app.terminate()
        }
        XCUIDevice.shared.appearance = .light
    }
}
