import XCTest

/// Réglages › Données › « Exporter mes données »: one file of « tes données Belay », built on the
/// phone. Signed in with changes still queued, the page says the file holds what this device knows
/// and offers to sync first; in local mode it says this is the only copy and offers no sync. The
/// share sheet opens on the file; closing it says nothing was exported.
@MainActor
final class DataTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    private func openExport(_ app: XCUIApplication) {
        app.openReglages()
        let row = app.buttons["data-export"]
        // At the largest sizes the row may stay partly under the bars: reached is enough to tap it.
        XCTAssertTrue(app.swipeUntilClear(row, up: true) || row.isHittable, "Données offers the export")
        XCTAssertTrue(row.label.contains("Exporter mes données"))
        XCTAssertFalse(row.label.contains("JSON"), "no format is named")
        row.tap()
        XCTAssertTrue(element(app, "export-share").waitForExistence(timeout: 5), "the export opens")
    }

    func testExportSharesOneFileOfferingASyncFirst() {
        let app = XCUIApplication.fixture("pending1")
        openExport(app)
        XCTAssertTrue(
            element(app, "export-state").label.contains("Ce fichier contient ce que cet appareil connaît au"),
            "a device behind its account says so")
        XCTAssertTrue(element(app, "export-state").label.contains("1 saisie attend d’être envoyée"))
        XCTAssertTrue(element(app, "export-sync-first").exists, "and offers to sync first")
        XCTAssertTrue(app.staticTexts["Tes données Belay"].exists, "one file, its format unnamed")

        element(app, "export-share").tap()
        let sheet = app.otherElements["ActivityListView"]
        XCTAssertTrue(sheet.waitForExistence(timeout: 10), "the share sheet opens on the file")
        // Its close button: the sheet closes with nothing shared.
        app.buttons["header.closeButton"].tap()
        XCTAssertTrue(sheet.waitForNonExistence(timeout: 5), "the share sheet closes")
        XCTAssertTrue(
            element(app, "export-result").waitFor(
                NSPredicate(format: "label CONTAINS %@", "Rien n’a été exporté"), timeout: 5),
            "a closed sheet is no export")
    }

    func testAnUpToDateDeviceNamesTheDayOfItsLastSync() {
        let app = XCUIApplication.fixture("synced3")
        openExport(app)
        let state = element(app, "export-state").label
        let day = Calendar.current.component(.day, from: Date.now.addingTimeInterval(-3 * 86_400))
        XCTAssertTrue(state.contains("À jour"), state)
        XCTAssertTrue(state.contains("Synchronisé le \(day) "), "a sync three days ago names its day: \(state)")
        XCTAssertFalse(element(app, "export-sync-first").exists, "nothing waits to be sent")
    }

    func testLocalModeExportsWithNoInstance() {
        let app = XCUIApplication.fixture("local")
        openExport(app)
        XCTAssertTrue(element(app, "export-state").label.contains("Tout ce qui est sur cet iPhone"))
        XCTAssertFalse(element(app, "export-sync-first").exists, "nothing to sync with")
        element(app, "export-share").tap()
        XCTAssertTrue(app.otherElements["ActivityListView"].waitForExistence(timeout: 10), "the file is built offline")
    }

    func testExportCaptures() throws {
        guard let folder = ProcessInfo.processInfo.environment["BELAY_CAPTURE"] else {
            throw XCTSkip("captures only on demand")
        }
        for (fixture, state) in [("pending1", "stale"), ("local", "local")] {
            for (look, appearance, largest) in [
                ("light", XCUIDevice.Appearance.light, false), ("dark", .dark, false), ("ax3", .light, true),
            ] {
                XCUIDevice.shared.appearance = appearance
                let app = XCUIApplication.fixture(fixture, largestText: largest)
                openExport(app)
                try shot(folder, "d2-export-\(state)-\(look)")
                if state == "stale" {
                    element(app, "export-share").tap()
                    XCTAssertTrue(app.otherElements["ActivityListView"].waitForExistence(timeout: 10))
                    try shot(folder, "d2-export-sheet-\(look)")
                    app.buttons["header.closeButton"].tap()
                    try shot(folder, "d2-export-cancelled-\(look)")
                    // The deletion page, its export first.
                    app.navigationBars.buttons["BackButton"].firstMatch.tap()
                    let delete = app.buttons["account-delete"]
                    // Under the bars at the largest sizes: that picture is left out, said by its absence.
                    if app.swipeUntilClear(delete, up: true) || delete.isHittable {
                        delete.tap()
                        XCTAssertTrue(element(app, "delete-export").waitForExistence(timeout: 5))
                        try shot(folder, "d2-delete-\(look)")
                    }
                } else {
                    app.navigationBars.buttons["BackButton"].firstMatch.tap()
                    let erase = element(app, "local-erase")
                    if app.swipeUntilClear(erase, up: true) || erase.isHittable {
                        erase.tap()
                        XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 5))
                        try shot(folder, "d2-local-erase-\(look)")
                    }
                }
                app.terminate()
            }
        }
        XCUIDevice.shared.appearance = .light
    }

    private func shot(_ folder: String, _ name: String) throws {
        let url = URL(fileURLWithPath: folder).appendingPathComponent("\(name).png")
        try XCUIScreen.main.screenshot().pngRepresentation.write(to: url)
    }
}
