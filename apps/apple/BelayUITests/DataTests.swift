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
        XCTAssertTrue(app.swipeUntilClear(row, up: true) || row.isHittable || row.exists, "Données offers the export")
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

    /// A file of « tes données Belay », as the web writes one, with `weights` and `source`.
    static func file(
        weights: String, source: String = #"{"kind":"local","id":"0199c3a2-7b1e-7cc0-8f3e-2d4b5a6c7d10"}"#,
        workouts: String = "[]", efforts: String? = nil
    ) -> String {
        let rows = #""measures":[],"intake":[],"supplements":[],"supplementLogs":[],"annotations":[],"steps":[],"activities":[],"workouts":"#
            + workouts + #","sets":[],"programs":[],"programSessions":[],"programSlots":[],"activeProgram":null,"target":null,"profile":null"#
            + (efforts.map { #","efforts":"# + $0 } ?? "")
        let text = #"{"format":"belay-export","version":1,"exportedAt":"2026-11-20T07:50:00.000Z","app":{"platform":"web","version":"1.4.0"},"source":"#
            + source + #","lastSync":null,"rows":{"weights":"# + weights + "," + rows + "}}"
        return Data(text.utf8).base64EncodedString()
    }

    static let twoWeights =
        #"[{"date":"2026-11-18","weightKg":80.2,"at":"2026-11-18T07:01:00.000Z"},{"date":"2026-11-19","weightKg":80.4,"at":"2026-11-19T07:01:00.000Z"}]"#

    /// Another value on 2026-11-18, written later than `twoWeights`'.
    static let laterWeight = #"[{"date":"2026-11-18","weightKg":81.0,"at":"2026-11-19T20:00:00.000Z"}]"#

    /// One ended séance, and its effort.
    private static let oneSession =
        #"[{"id":"0199c3a2-7b1e-7cc0-8f3e-2d4b5a6c7d05","sessionCode":"A","sessionId":null,"sessionName":"Poussée","plan":[{"exerciseId":"ds:0025","sets":3,"repRange":[6,8],"rirTarget":[1,2],"restSec":150,"warmupSets":0,"isMain":true,"groupKey":null}],"planAt":null,"startedAt":"2026-11-19T07:12:00.000Z","startedAtAt":null,"endedAt":"2026-11-19T07:40:00.000Z","endedAtAt":"2026-11-19T07:40:00.000Z","note":null,"noteAt":null,"exerciseNotes":{},"exerciseNotesAt":null,"removed":false,"removedAt":null}]"#
    private static let oneEffort = #"[{"workoutId":"0199c3a2-7b1e-7cc0-8f3e-2d4b5a6c7d05","floor":4}]"#

    static let refusedWeight = #"[{"date":"2026-11-19","weightKg":0,"at":"2026-11-20T07:01:00.000Z"}]"#

    static let otherAccount =
        #"{"kind":"instance","origin":"https://belay.example","account":"0199c3a2-7b1e-7cc0-8f3e-2d4b5a6c7d11"}"#

    static func text(_ text: String) -> String { Data(text.utf8).base64EncodedString() }

    /// The app with `file` standing for what the document picker gives, then « Importer tes données ».
    /// Several files, comma-separated, stand for one pick each, in order.
    private func openImport(_ fixture: String, file: String, largest: Bool = false, zone: String? = nil) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(fr)", "-AppleLocale", "fr_FR", "-BelayFixture", fixture, "-BelayImport", file]
        if let zone { app.launchEnvironment["TZ"] = zone }
        if largest {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        }
        app.launchFixture()
        app.openReglages()
        let row = app.buttons["data-import"]
        XCTAssertTrue(app.swipeUntilClear(row, up: true) || row.isHittable || row.exists, "Données offers the import")
        row.tap()
        return app
    }

    func testImportPreviewsCountsThenImportsOnce() {
        let app = openImport("local", file: Self.file(weights: Self.twoWeights))
        XCTAssertTrue(element(app, "import-confirm").waitForExistence(timeout: 5), "a preview comes before any write")
        XCTAssertTrue(element(app, "import-from").label.contains("Exportées le 20 novembre 2026"))
        XCTAssertTrue(element(app, "import-count-weighIns").label.contains("Pesées"))
        XCTAssertTrue(element(app, "import-count-weighIns").label.contains("2"))
        XCTAssertFalse(element(app, "import-count-sessions").exists, "a kind the file lacks is not listed")
        element(app, "import-confirm").tap()
        XCTAssertTrue(
            element(app, "import-result").waitFor(NSPredicate(format: "label CONTAINS %@", "2 saisies importées"), timeout: 5),
            "the import says what it wrote")
        // The same file again: all of it is here already, nothing to write.
        let row = app.buttons["data-import"]
        XCTAssertTrue(app.swipeUntilClear(row, up: true) || row.isHittable)
        row.tap()
        XCTAssertTrue(element(app, "import-nothing-new").waitForExistence(timeout: 5), "a second import brings nothing")
        XCTAssertTrue(element(app, "import-count-weighIns").label.contains("2 déjà ici"))
        XCTAssertFalse(element(app, "import-confirm").exists, "nothing left to import")
    }

    func testARefusedRowIsNamedAndNothingWritten() {
        let app = openImport("local", file: Self.file(weights: Self.refusedWeight))
        let refusal = element(app, "import-refusal")
        XCTAssertTrue(refusal.waitForExistence(timeout: 5), "a refused file says why")
        XCTAssertTrue(refusal.label.contains("une pesée du 19 novembre 2026"), refusal.label)
        XCTAssertTrue(app.staticTexts["Rien n’a été importé\u{202F}: cet iPhone est tel qu’avant."].exists)
        XCTAssertFalse(element(app, "import-confirm").exists, "nothing to confirm")
        XCTAssertTrue(element(app, "import-choose-another").exists)
    }

    /// « Choisir un autre fichier » brings the picker back, and the next file previews.
    func testChooseAnotherFileReopensThePicker() {
        let app = openImport("local", file: Self.file(weights: Self.refusedWeight) + "," + Self.file(weights: Self.twoWeights))
        let another = element(app, "import-choose-another")
        XCTAssertTrue(another.waitForExistence(timeout: 5), "a refused file offers another pick")
        another.tap()
        XCTAssertTrue(element(app, "import-confirm").waitForExistence(timeout: 5), "the next file is previewed")
    }

    /// Two quick taps on « Importer » write the file once.
    func testADoubleTapOnImporterWritesOnce() {
        let app = openImport("local", file: Self.file(weights: Self.twoWeights))
        let confirm = element(app, "import-confirm")
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.doubleTap()
        // The result sits under « Importer tes données »: a row the list may not have built yet.
        let result = element(app, "import-result")
        if !result.waitForExistence(timeout: 5) { app.swipeUp() }
        XCTAssertTrue(
            result.waitFor(NSPredicate(format: "label CONTAINS %@", "2 saisies importées"), timeout: 5),
            "the first write is the one reported: \(result.exists ? result.label : "no result")")
    }

    /// The day a refused row names is the file's day, whatever this phone's zone.
    func testARefusedRowNamesItsDayFarEastOfGreenwich() {
        let app = openImport("local", file: Self.file(weights: Self.refusedWeight), zone: "Pacific/Auckland")
        let refusal = element(app, "import-refusal")
        XCTAssertTrue(refusal.waitForExistence(timeout: 5))
        XCTAssertTrue(refusal.label.contains("du 19 novembre 2026"), refusal.label)
    }

    /// Pick the next file: the row again.
    private func pickAgain(_ app: XCUIApplication) {
        let row = app.buttons["data-import"]
        XCTAssertTrue(app.swipeUntilClear(row, up: true) || row.isHittable)
        row.tap()
    }

    func testTheValuesOnBothSidesShowOnDemand() {
        let app = openImport(
            "local", file: Self.file(weights: Self.twoWeights) + "," + Self.file(weights: Self.laterWeight))
        XCTAssertTrue(element(app, "import-confirm").waitForExistence(timeout: 5))
        element(app, "import-confirm").tap()
        XCTAssertTrue(element(app, "import-result").waitForExistence(timeout: 5))
        pickAgain(app)
        let overlap = element(app, "import-overlap")
        XCTAssertTrue(overlap.waitForExistence(timeout: 5), "a value held on both sides is said")
        XCTAssertFalse(app.staticTexts["Pesée du 18 novembre 2026"].exists, "the list waits to be asked for")
        overlap.tap()
        let item = element(app, "overlap-weights-2026-11-18-weightKg")
        XCTAssertTrue(item.waitForExistence(timeout: 5), "tapping shows the list")
        XCTAssertTrue(item.label.contains("Pesée du 18 novembre 2026"), item.label)
        XCTAssertTrue(item.label.contains("celle du fichier"), "the later, the file's, is kept: \(item.label)")
    }

    func testAFileOfOnlyEffortsSaysSoAndCountsThem() {
        let app = openImport(
            "local",
            file: Self.file(weights: "[]", workouts: Self.oneSession) + ","
                + Self.file(weights: "[]", workouts: Self.oneSession, efforts: Self.oneEffort))
        XCTAssertTrue(element(app, "import-confirm").waitForExistence(timeout: 5))
        element(app, "import-confirm").tap()
        XCTAssertTrue(element(app, "import-result").waitForExistence(timeout: 5))
        pickAgain(app)
        let efforts = element(app, "import-efforts")
        XCTAssertTrue(efforts.waitForExistence(timeout: 5), "an effort the file brings is said")
        XCTAssertTrue(efforts.label.contains("L’effort de 1 séance"), efforts.label)
        XCTAssertFalse(element(app, "import-nothing-new").exists)
        element(app, "import-confirm").tap()
        XCTAssertTrue(
            element(app, "import-result").waitFor(NSPredicate(format: "label CONTAINS %@", "1 effort importé"), timeout: 5),
            "the result counts the effort: \(element(app, "import-result").label)")
    }

    func testAFileOfNoBelayOrALaterVersionSaysSo() {
        for (text, said) in [
            (#"{"hello":1}"#, "pas de données Belay"),
            (#"{"format":"belay-export","version":2}"#, "mets l’app à jour"),
            (#"{"format":"belay-export","version":1,"rows":"#, "abîmé"),
        ] {
            let app = openImport("local", file: Self.text(text))
            XCTAssertTrue(element(app, "import-refusal").waitForExistence(timeout: 5))
            XCTAssertTrue(element(app, "import-refusal").label.contains(said), element(app, "import-refusal").label)
            app.terminate()
        }
    }

    func testAnotherAccountOfThisInstanceIsSaidFirst() {
        let app = openImport("pending1", file: Self.file(weights: Self.twoWeights, source: Self.otherAccount))
        let warning = element(app, "import-other-account")
        XCTAssertTrue(warning.waitForExistence(timeout: 5), "another account's file is said")
        XCTAssertTrue(warning.label.contains("Ce fichier vient d’un autre compte de cette instance"))
        XCTAssertTrue(element(app, "import-from").label.contains("belay.example"))
        XCTAssertTrue(element(app, "import-confirm").exists, "and stays importable")
    }

    func testAnOpenSeanceComesFirst() {
        let app = openImport("history", file: Self.file(weights: Self.twoWeights))
        XCTAssertTrue(
            app.alerts["Termine ou supprime ta séance en cours d’abord."].waitForExistence(timeout: 5),
            "an open séance comes first")
        XCTAssertFalse(element(app, "import-confirm").exists, "nothing is read")
    }

    func testImportCaptures() throws {
        guard let folder = ProcessInfo.processInfo.environment["BELAY_CAPTURE"] else {
            throw XCTSkip("captures only on demand")
        }
        let cases: [(String, String, String)] = [
            ("preview", "local", Self.file(weights: Self.twoWeights)),
            ("other", "pending1", Self.file(weights: Self.twoWeights, source: Self.otherAccount)),
            ("row", "local", Self.file(weights: Self.refusedWeight)),
            ("newer", "local", Self.text(#"{"format":"belay-export","version":2}"#)),
            ("notbelay", "local", Self.text(#"{"hello":1}"#)),
        ]
        for (state, fixture, file) in cases {
            for (look, appearance, largest) in [
                ("light", XCUIDevice.Appearance.light, false), ("dark", .dark, false), ("ax3", .light, true),
            ] {
                XCUIDevice.shared.appearance = appearance
                let app = openImport(fixture, file: file, largest: largest)
                _ = element(app, "import-from").waitForExistence(timeout: 5)
                try shot(folder, "d4-import-\(state)-\(look)")
                app.terminate()
            }
        }
        XCUIDevice.shared.appearance = .light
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
                        // At the largest sizes the list builds its rows as they come in view.
                        let offered = element(app, "delete-export")
                        XCTAssertTrue(offered.waitForExistence(timeout: 5) || app.swipeUntilClear(offered, up: true) || offered.exists)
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
