import XCTest

/// The README's iPhone pictures, not a test: each screen of the `demo` fixture account (made-up
/// figures, the name « Demo ») saved as a kept attachment named `iphone-<screen>-<appearance>`,
/// which `scripts/demo-capture-ios.sh` exports into docs/media/. It runs only with
/// `BELAY_DEMO_CAPTURE=1` in the runner's environment (`TEST_RUNNER_BELAY_DEMO_CAPTURE=1` through
/// xcodebuild); anywhere else every method skips, so a full run of the suite takes no pictures.
/// The capture script sets the simulator's appearance before each run: `XCUIDevice` alone leaves
/// the app light. The app runs in English, and the walk finds each element by its accessibility
/// identifier, or by its place where the system draws it (the tab bar, the segments), never by
/// its words.
@MainActor
final class DemoCaptureTests: XCTestCase {
    /// Wednesday 7 October 2026, 17:30, the clock the web pictures stand on too.
    private static let now = "2026-10-07T17:30:00"
    private static let largeText = ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"]

    private func gate() throws {
        guard ProcessInfo.processInfo.environment["BELAY_DEMO_CAPTURE"] == "1" else {
            throw XCTSkip("the README's pictures: set BELAY_DEMO_CAPTURE=1 to take them")
        }
    }

    /// The demo account stands on the clock above; the session fixtures keep the phone's, so the
    /// rest counts down as it does in a hand.
    private func launch(_ fixture: String, _ appearance: XCUIDevice.Appearance, extra: [String] = []) -> XCUIApplication {
        XCUIDevice.shared.appearance = appearance
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-BelayFixture", fixture] + extra
        if fixture == "demo" { app.launchArguments += ["-BelayNow", Self.now] }
        app.launchFixture()
        return app
    }

    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    /// Saves the screen as `iphone-<screen>-<suffix>` once the page has settled.
    private func snap(_ screen: String, _ suffix: String) {
        Thread.sleep(forTimeInterval: 1.5)
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = "iphone-\(screen)-\(suffix)"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func name(_ appearance: XCUIDevice.Appearance) -> String {
        appearance == .dark ? "dark" : "light"
    }

    /// The tab at `index` in the bar, Home 0 to Tools 3: its title is the system's to draw.
    private func tab(_ app: XCUIApplication, _ index: Int) {
        let bar = app.tabBars.firstMatch
        XCTAssertTrue(bar.waitForExistence(timeout: 10), "the tab bar shows")
        bar.buttons.element(boundBy: index).tap()
    }

    /// Waits for the element `id`, the sign a page has opened.
    private func expect(_ app: XCUIApplication, _ id: String, _ what: String, timeout: TimeInterval = 10) {
        XCTAssertTrue(element(app, id).waitForExistence(timeout: timeout), what)
    }

    /// Home's Resume opens the cover, tapped again only while the cover has not come.
    private func openCover(_ app: XCUIApplication) {
        let resume = element(app, "day-card-action")
        let clock = element(app, "session-clock")
        XCTAssertTrue(resume.waitForExistence(timeout: 10), "the session is open")
        let deadline = Date.now.addingTimeInterval(10)
        while !clock.exists, Date.now < deadline {
            if resume.exists, resume.isHittable { resume.tap() }
            _ = clock.waitForExistence(timeout: 2)
        }
        XCTAssertTrue(clock.exists, "the cover shows")
    }

    /// Home, the program, the history, Body, Tools and Settings of the demo account.
    private func pages(_ appearance: XCUIDevice.Appearance) {
        let suffix = name(appearance)
        let app = launch("demo", appearance)
        expect(app, "day-card-action", "Home shows the day's session", timeout: 15)
        snap("home", suffix)

        tab(app, 1)
        let segments = app.segmentedControls.firstMatch
        XCTAssertTrue(segments.waitForExistence(timeout: 5), "Sessions shows its segments")
        // Program, History, Exercises, in that order.
        segments.buttons.element(boundBy: 0).tap()
        snap("program", suffix)
        segments.buttons.element(boundBy: 1).tap()
        snap("history", suffix)

        tab(app, 2)
        expect(app, "corps-add", "Body opens")
        snap("body", suffix)

        tab(app, 3)
        expect(app, "tool-row-one-rep-max", "Tools opens")
        snap("tools", suffix)

        tab(app, 0)
        let settings = element(app, "settings")
        XCTAssertTrue(settings.waitForExistence(timeout: 10), "Home leads to Settings")
        settings.tap()
        expect(app, "reglages-profile", "Settings opens")
        snap("settings", suffix)
    }

    /// A session under way: the warm-ups behind, the first work set logged, its rest running.
    private func session(_ appearance: XCUIDevice.Appearance, suffix: String, extra: [String] = []) {
        let app = launch("workSet", appearance, extra: extra)
        openCover(app)
        let log = element(app, "log-set")
        XCTAssertTrue(log.waitForExistence(timeout: 5), "a work set is due")
        log.tapFootButton()
        XCTAssertTrue(element(app, "rest-clock").waitForExistence(timeout: 5), "the rest starts")
        snap("session", suffix)
    }

    /// The summary of a session done: started 55 minutes back, every set logged, a record over
    /// yesterday's.
    private func summary(_ appearance: XCUIDevice.Appearance) {
        let app = launch("demoFinished", appearance)
        openCover(app)
        app.finishSession()
        snap("summary", name(appearance))
    }

    func testLight() throws {
        try gate()
        pages(.light)
        session(.light, suffix: "light")
        summary(.light)
    }

    func testDark() throws {
        try gate()
        pages(.dark)
        session(.dark, suffix: "dark")
        summary(.dark)
    }

    /// Home and the session at a large accessibility text size, in light.
    func testLargeText() throws {
        try gate()
        let app = launch("demo", .light, extra: Self.largeText)
        expect(app, "day-card-action", "Home shows the day's session", timeout: 15)
        snap("home", "large")
        session(.light, suffix: "large", extra: Self.largeText)
    }

    /// The clip's script, recorded from outside by the capture script: the cover opens, the first
    /// work set is logged with one tap, its rest runs, the next set is logged.
    func testClip() throws {
        try gate()
        let app = launch("workSet", .light)
        openCover(app)
        mark("start")
        Thread.sleep(forTimeInterval: 1.5)
        let log = element(app, "log-set")
        XCTAssertTrue(log.waitForExistence(timeout: 5), "a work set is due")
        log.tapFootButton()
        XCTAssertTrue(element(app, "rest-clock").waitForExistence(timeout: 5), "the rest starts")
        Thread.sleep(forTimeInterval: 5)
        let skip = element(app, "skip-rest")
        if skip.exists { skip.tapFootButton() }
        Thread.sleep(forTimeInterval: 2)
        mark("end")
    }

    /// Appends `<label> <seconds since 1970>` to the file `BELAY_DEMO_MARKS` names, so the script
    /// cuts its recording to the moments between the cover opening and the clip's end.
    private func mark(_ label: String) {
        guard let path = ProcessInfo.processInfo.environment["BELAY_DEMO_MARKS"] else { return }
        let line = "\(label) \(Date.now.timeIntervalSince1970)\n"
        if let handle = FileHandle(forWritingAtPath: path) {
            handle.seekToEndOfFile()
            handle.write(Data(line.utf8))
            try? handle.close()
        } else {
            FileManager.default.createFile(atPath: path, contents: Data(line.utf8))
        }
    }
}
