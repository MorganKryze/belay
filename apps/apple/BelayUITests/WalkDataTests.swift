import XCTest

/// A walk through the export, the import and « Connecter à un serveur », one picture per step, at
/// the default size and at the largest one, for a review beside the design. Only when BELAY_CAPTURE
/// names a folder: each step is kept in the result bundle and written there as
/// `<nn>-<step>-<size>.png`.
@MainActor
final class WalkDataTests: XCTestCase {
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

    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    private func launch(_ fixture: String, _ extra: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(fr)", "-AppleLocale", "fr_FR", "-BelayFixture", fixture] + extra
        app.launchFixture()
        return app
    }

    private func step(_ name: String, _ size: String, in folder: URL) throws {
        let shot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = "\(name)-\(size)"
        attachment.lifetime = .keepAlways
        add(attachment)
        try shot.pngRepresentation.write(to: folder.appendingPathComponent("\(name)-\(size).png"))
    }

    private func openExport(_ app: XCUIApplication) {
        app.openReglages()
        let row = app.buttons["data-export"]
        XCTAssertTrue(app.swipeUntilClear(row, up: true) || row.isHittable || row.exists, "Données offers the export")
        row.tap()
        XCTAssertTrue(element(app, "export-share").waitForExistence(timeout: 5))
    }

    private func pickImport(_ app: XCUIApplication) {
        let row = app.buttons["data-import"]
        XCTAssertTrue(app.swipeUntilClear(row, up: true) || row.isHittable || row.exists, "Données offers the import")
        row.tap()
    }

    private func importing(_ fixture: String, _ file: String, _ extra: [String]) -> XCUIApplication {
        let app = launch(fixture, ["-BelayImport", file] + extra)
        app.openReglages()
        pickImport(app)
        return app
    }

    func testExportWalk() throws {
        let folder = try folder()
        for (size, extra) in Self.sizes {
            for (name, fixture) in [("01-export-stale", "pending1"), ("02-export-local", "local")] {
                let app = launch(fixture, extra)
                openExport(app)
                try step(name, size, in: folder)
                app.terminate()
            }
        }
    }

    func testImportWalk() throws {
        let folder = try folder()
        let weights = DataTests.file(weights: DataTests.twoWeights)
        for (size, extra) in Self.sizes {
            // Counts, then the same day held on both sides with another value.
            let both = weights + "," + DataTests.file(weights: DataTests.laterWeight)
            var app = importing("local", both, extra)
            XCTAssertTrue(element(app, "import-confirm").waitForExistence(timeout: 5))
            try step("03-import-preview", size, in: folder)
            element(app, "import-confirm").tap()
            XCTAssertTrue(element(app, "import-result").waitForExistence(timeout: 5))
            pickImport(app)
            let overlap = element(app, "import-overlap")
            XCTAssertTrue(overlap.waitForExistence(timeout: 20) || { app.swipeUp(); return overlap.waitForExistence(timeout: 10) }())
            try step("04-import-overlaps", size, in: folder)
            app.terminate()

            app = importing("pending1", DataTests.file(weights: DataTests.twoWeights, source: DataTests.otherAccount), extra)
            XCTAssertTrue(element(app, "import-other-account").waitForExistence(timeout: 5))
            try step("05-import-other-account", size, in: folder)
            app.terminate()

            app = importing("local", DataTests.file(weights: DataTests.refusedWeight), extra)
            XCTAssertTrue(element(app, "import-refusal").waitForExistence(timeout: 5))
            try step("06-import-refusal", size, in: folder)
            app.terminate()
        }
    }

    private func connect(_ app: XCUIApplication) {
        let settings = app.buttons["settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 10))
        settings.tap()
        let row = element(app, "local-connect")
        for _ in 0..<30 where !row.isHittable { app.swipeUp() }
        row.tap()
    }

    private func attach(_ words: String, _ extra: [String]) -> XCUIApplication {
        launch("localAttach", ["-BelayAttach", words] + extra)
    }

    func testAttachWalk() throws {
        let folder = try folder()
        for (size, extra) in Self.sizes {
            var app = attach("held,slowSend", extra)
            connect(app)
            let field = app.textFields["attach-address"]
            XCTAssertTrue(field.waitForExistence(timeout: 10))
            try step("07-attach-address", size, in: folder)
            field.tap()
            field.typeText("belay.example")
            element(app, "attach-submit").tap()
            let accept = element(app, "consent-accept")
            XCTAssertTrue(accept.waitForExistence(timeout: 10))
            try step("08-attach-notice", size, in: folder)
            accept.tap()
            XCTAssertTrue(element(app, "attach-question").waitForExistence(timeout: 15))
            try step("09-attach-preview", size, in: folder)
            element(app, "attach-send").tap()
            XCTAssertTrue(element(app, "attach-progress").waitForExistence(timeout: 20))
            try step("10-attach-sending", size, in: folder)
            XCTAssertTrue(element(app, "attach-done").waitForExistence(timeout: 30))
            try step("11-attach-done", size, in: folder)
            app.terminate()

            app = attach("refusing", extra)
            connect(app)
            let again = app.textFields["attach-address"]
            XCTAssertTrue(again.waitForExistence(timeout: 10))
            again.tap()
            again.typeText("belay.example")
            element(app, "attach-submit").tap()
            let ok = element(app, "consent-accept")
            XCTAssertTrue(ok.waitForExistence(timeout: 10))
            ok.tap()
            XCTAssertTrue(element(app, "attach-question").waitForExistence(timeout: 15))
            element(app, "attach-send").tap()
            XCTAssertTrue(element(app, "attach-keep").waitForExistence(timeout: 30))
            try step("12-attach-refused", size, in: folder)
            app.terminate()
        }
    }
}
