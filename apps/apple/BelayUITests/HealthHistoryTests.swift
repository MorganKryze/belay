import XCTest

/// « Envoyer l’historique à Santé » in Réglages' Santé section, on the fixture's `healthHistory`
/// modes: Santé on since the launch, with 0, 1 or 2 sessions kept before it, or 2 sessions and 2
/// weigh-ins. Health is the fixture's, which takes every write.
@MainActor
final class HealthHistoryTests: XCTestCase {
    private func reglages(_ fixture: String) -> XCUIApplication {
        let app = XCUIApplication.fixture(fixture, health: "allowed")
        app.openReglages()
        XCTAssertTrue(app.swipeUpUntil(app.switches["health-switch"], swipes: 24), "« Sur cet iPhone » is reached")
        return app
    }

    private func row(_ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)["health-history"].firstMatch
    }

    /// The row says what would go, in the web's sentences; with nothing, no second line.
    func testTheRowSaysWhatWouldGo() {
        let cases = [
            ("healthHistory0", "Envoyer l’historique à Santé"),
            ("healthHistory1", "Envoyer l’historique à Santé, 1 séance d’avant l’activation. Rien n’est envoyé en double."),
            ("healthHistory2", "Envoyer l’historique à Santé, Tes 2 séances d’avant l’activation. Rien n’est envoyé en double."),
            (
                "healthHistoryBoth",
                "Envoyer l’historique à Santé, 2 séances et 2 pesées d’avant l’activation. Rien n’est envoyé en double."
            ),
        ]
        for (fixture, label) in cases {
            let app = reglages(fixture)
            let offer = row(app)
            XCTAssertTrue(app.swipeUpUntil(offer), "\(fixture): the row shows")
            XCTAssertEqual(offer.label, label, fixture)
            app.terminate()
        }
    }

    /// A tap sends what came before: the row leaves for « Historique envoyé », which stays.
    func testATapSendsThenSaysTheHistoryIsSent() {
        let app = reglages("healthHistoryBoth")
        let offer = row(app)
        XCTAssertTrue(app.swipeUpUntil(offer))
        offer.tap()
        let sent = app.staticTexts["Historique envoyé"]
        XCTAssertTrue(sent.waitForExistence(timeout: 10), "the section says the history is sent")
        XCTAssertFalse(row(app).exists, "the row is gone")
        app.terminate()
        let again = reglages("keep")
        XCTAssertTrue(again.swipeUpUntil(again.staticTexts["Historique envoyé"]), "it stays sent")
        XCTAssertFalse(row(again).exists)
    }

    /// No row while Santé is off, nor once it is turned off.
    func testTheRowIsGoneWhileSanteIsOff() {
        let app = reglages("healthHistory2")
        XCTAssertTrue(app.swipeUpUntil(row(app)))
        app.switches["health-switch"].switches.firstMatch.tap()
        XCTAssertTrue(row(app).waitForNonExistence(timeout: 5), "turned off, the row leaves")
        app.terminate()
        let off = reglages("fresh")
        XCTAssertFalse(row(off).exists, "Santé off offers nothing")
    }

    /// One picture per step, written to BELAY_CAPTURE, at the default size and at AX5: the offer
    /// with what would go, then the history sent.
    func testHealthHistoryWalk() throws {
        guard let folder = ProcessInfo.processInfo.environment["BELAY_CAPTURE"] else {
            throw XCTSkip("captures only on demand")
        }
        for (size, largest) in [("default", false), ("ax5", true)] {
            func shoot(_ step: String) throws {
                let name = "health-history-\(step)-\(size)"
                let picture = XCUIScreen.main.screenshot()
                let attachment = XCTAttachment(screenshot: picture)
                attachment.name = name
                attachment.lifetime = .keepAlways
                add(attachment)
                try picture.pngRepresentation.write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(name).png"))
            }
            let app = XCUIApplication.fixture(
                "healthHistoryBoth", appearance: .light, largest: largest, more: ["-BelayHealth", "allowed"])
            app.openReglages()
            let offer = row(app)
            XCTAssertTrue(app.swipeUpUntil(offer, swipes: 24))
            try shoot("1-offer")
            offer.tap()
            let sent = app.staticTexts["Historique envoyé"]
            XCTAssertTrue(sent.waitForExistence(timeout: 10))
            try shoot("2-sent")
            app.terminate()
        }
    }
}
