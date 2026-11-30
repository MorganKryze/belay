import XCTest

/// A walk through local mode and a withheld consent, one picture per step, at the default size and
/// at the largest one, for a review beside the design. Only when BELAY_CAPTURE names a folder: each
/// step is kept in the result bundle and written there as `<step>-<size>.png`.
@MainActor
final class WalkTests: XCTestCase {
    private static let sizes = [("default", [String]()), ("ax5", ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])]

    override func setUp() {
        continueAfterFailure = false
    }

    private func folder() throws -> URL {
        guard let path = ProcessInfo.processInfo.environment["BELAY_CAPTURE"] else {
            throw XCTSkip("captures only on demand")
        }
        return URL(fileURLWithPath: path)
    }

    private func launch(_ fixture: String, _ extra: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(fr)", "-AppleLocale", "fr_FR", "-BelayFixture", fixture] + extra
        app.launchFixture()
        return app
    }

    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    private func step(_ name: String, _ size: String, in folder: URL) throws {
        let shot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = "\(name)-\(size)"
        attachment.lifetime = .keepAlways
        add(attachment)
        try shot.pngRepresentation.write(to: folder.appendingPathComponent("\(name)-\(size).png"))
    }

    func testLocalModeWalk() throws {
        let folder = try folder()
        for (size, extra) in Self.sizes {
            let app = launch("welcome", extra)
            let local = element(app, "welcome-local")
            XCTAssertTrue(local.waitForExistence(timeout: 10))
            try step("01-first-screen", size, in: folder)
            local.tap()
            XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 10))
            try step("02-local-accueil", size, in: folder)
            app.buttons["settings"].tap()
            let erase = element(app, "local-erase")
            for _ in 0..<12 where !erase.isHittable { app.swipeUp() }
            XCTAssertTrue(erase.isHittable)
            try step("03-local-reglages", size, in: folder)
            erase.tap()
            XCTAssertTrue(element(app, "local-erase-confirm").waitForExistence(timeout: 5))
            try step("04-local-erase-confirm", size, in: folder)
            app.terminate()
        }
    }

    func testWithheldConsentWalk() throws {
        let folder = try folder()
        for (size, extra) in Self.sizes {
            let app = launch("running", ["-BelayConsent", "none", "-BelayApi", "same"] + extra)
            XCTAssertTrue(app.buttons["sync-consent"].waitForExistence(timeout: 15))
            try step("05-bar-on-accueil", size, in: folder)
            let resume = app.buttons["Reprendre"]
            for _ in 0..<6 where !resume.isHittable { app.swipeUp() }
            resume.tap()
            XCTAssertTrue(app.buttons["Réduire la séance"].waitForExistence(timeout: 5))
            try step("06-bar-on-cover", size, in: folder)
            let bar = app.buttons.matching(identifier: "sync-consent").allElementsBoundByIndex.first { $0.isHittable }
            try XCTUnwrap(bar, "the cover's bar").tap()
            let refuse = element(app, "consent-refuse")
            XCTAssertTrue(refuse.waitForExistence(timeout: 10))
            try step("07-notice", size, in: folder)
            for _ in 0..<12 where !refuse.isHittable { app.swipeUp() }
            refuse.tap()
            XCTAssertTrue(app.alerts["Termine ta séance avant de te déconnecter."].waitForExistence(timeout: 5))
            try step("08-finish-first", size, in: folder)
            app.terminate()
        }
    }

    /// A 45-character page as the privacy contact, and Réglages' « Confidentialité », at the largest
    /// size: both wrap whole, nothing ends in « … ».
    func testLongContactAndPrivacyAtTheLargestSize() throws {
        let folder = try folder()
        let contact = "https://belay.example/confidentialite/contact"
        XCTAssertEqual(contact.count, 45)
        let app = launch("welcome", ["-BelayNoticeContact", contact] + Self.sizes[1].1)
        let server = element(app, "welcome-server")
        XCTAssertTrue(server.waitForExistence(timeout: 10))
        server.tap()
        let field = app.textFields["signin-address"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("belay.example")
        app.buttons["signin-submit"].tap()
        let row = element(app, "consent-privacy-contact")
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        for _ in 0..<8 where !row.isHittable { app.swipeUp() }
        app.swipeUp()
        XCTAssertEqual(row.label, "Confidentialité, \(contact)", "read as served, with no break mark")
        try step("09-long-contact", "ax5", in: folder)
        app.terminate()
        let local = launch("local", Self.sizes[1].1)
        local.buttons["settings"].tap()
        let privacy = element(local, "local-privacy")
        for _ in 0..<12 where !privacy.isHittable { local.swipeUp() }
        XCTAssertTrue(privacy.isHittable)
        try step("10-confidentialite", "ax5", in: folder)
    }
}
