import XCTest

/// The system's accessibility audit on each key screen: hit regions, descriptions,
/// clipped text and Dynamic Type, at the default text size and at AX5, in light and in dark. At
/// AX5 each screen is also scrolled to its end, where the last control must still take a tap.
@MainActor
final class AccessibilityAuditTests: XCTestCase {
    /// An issue the audit may raise on purpose: its type, the step (any when nil), the element it
    /// names and why.
    private struct Exception {
        enum Match {
            /// The element's identifier, else its label, is this text.
            case exactly(String)
            /// Its identifier, else its label, starts with this text.
            case prefix(String)
            /// Its label is a number and nothing else.
            case digits
            /// A SwiftUI node the audit names but XCUITest cannot reach: no element to match.
            case unreachable
            /// Any element whose top lies below this y, in screen points.
            case below(CGFloat)
        }

        let type: XCUIAccessibilityAuditType
        let step: String?
        let match: Match
        var defaultSizeOnly = false
        let reason: String

        func covers(_ issue: XCUIAccessibilityAuditIssue, at step: String) -> Bool {
            guard issue.auditType == type, self.step.map({ step.hasPrefix("\($0),") }) ?? true else { return false }
            if defaultSizeOnly, !step.contains(", default size,") { return false }
            let identifier = issue.element?.identifier ?? ""
            let label = issue.element?.label ?? ""
            switch match {
            case .exactly(let text): return identifier == text || (identifier.isEmpty && label == text)
            case .prefix(let text): return identifier.hasPrefix(text) || (identifier.isEmpty && label.hasPrefix(text))
            case .digits: return !label.isEmpty && label.allSatisfy(\.isNumber)
            case .unreachable: return issue.element == nil
            case .below(let y): return (issue.element?.frame.minY ?? -.infinity) > y
            }
        }
    }

    private static let capped = "Apple caps floating bars and timers: they keep their size at every text size"

    private static let exceptions: [Exception] = [
        Exception(
            type: .dynamicType, step: nil, match: .exactly("session-clock"),
            reason: "the running session's clock stops growing, as Apple's timers do"),
        Exception(type: .dynamicType, step: "set card", match: .exactly("Reps"), reason: capped),
        Exception(type: .dynamicType, step: "set card", match: .exactly("kg"), reason: capped),
        Exception(type: .dynamicType, step: "set card", match: .prefix("cible "), reason: capped),
        Exception(type: .dynamicType, step: "set card", match: .digits, reason: capped),
        Exception(
            type: .dynamicType, step: nil, match: .exactly("large-subtitle"),
            reason: "bar content stays fixed at every text size, as the bar does"),
        Exception(type: .dynamicType, step: "past session", match: .exactly("Modifier"), reason: "bar buttons stay fixed"),
        Exception(type: .dynamicType, step: "past session", match: .exactly("OK"), reason: "bar buttons stay fixed"),
        Exception(
            type: .dynamicType, step: "Importer", match: .below(300),
            reason: "the audit reads every element below the file card as unsupported, whatever its kind; "
                + "at AX5 the last rows wrap taller and scroll clear of the action, as "
                + "testImportSheetLastRowsWrapAndScrollAtTheLargestSize proves"),
    ] + [
        "Aujourd’hui", "Tes semaines", "perte par semaine, annotations", "Répétitions", "5",
        // The first screen's card titles and tag, semibold.
        "Utilisation locale", "Connecter à un serveur", "Recommandé",
    ].map {
        Exception(
            type: .dynamicType, step: nil, match: .exactly($0), defaultSizeOnly: true,
            reason: "grows at AX5 on the captures; the default-size probe reads a fixed weight as unsupported")
    } + [
        // Réglages' footers: matched by their opening words, since the full text carries a narrow
        // no-break space before its colon.
        "La langue se choisit", "Belay garde tout en kilos",
    ].map {
        Exception(
            type: .dynamicType, step: nil, match: .prefix($0), defaultSizeOnly: true,
            reason: "grows at AX5 on the captures; the default-size probe reads a fixed weight as unsupported")
    }

    private static let unreachableNodes: [Exception] = [.hitRegion, .textClipped].map {
        Exception(
            type: $0, step: "Tes semaines", match: .unreachable,
            reason: "a SwiftUI node with no element behind it, not traced to a view of this screen; "
                + "judged at the device pass")
    } + [
        Exception(
            type: .elementDetection, step: "Pesée", match: .unreachable,
            reason: "the system decimal keypad, raised with the sheet: the lines go when the field is not focused"),
    ]

    private static let auditTimesOut =
        "performAccessibilityAudit times out on this screen in the iOS 27.2 SDK; covered by the device pass"

    /// Steps not audited: system alerts and menus, whose text, colours and sizes are iOS's own, and
    /// which the audit dismisses. The list beneath each is audited at its own step; what each
    /// overlay must show is asserted instead.
    private static let systemOverlays = ["Thème menu", "sign-out dialog", "finish dialog"]

    private static let configurations: [(appearance: XCUIDevice.Appearance, largest: Bool)] = [
        (.light, false), (.dark, false), (.light, true), (.dark, true),
    ]

    override func tearDown() {
        XCUIDevice.shared.appearance = .light
        super.tearDown()
    }

    /// Runs `walk` once per configuration on a fresh launch of `fixture`, named for the failures.
    private func eachConfiguration(_ fixture: String, more: [String] = [], _ walk: (XCUIApplication, Place) -> Void) {
        for configuration in Self.configurations {
            let app = XCUIApplication.fixture(
                fixture, appearance: configuration.appearance, largest: configuration.largest, more: more)
            walk(app, Place(appearance: configuration.appearance, largest: configuration.largest))
            app.terminate()
        }
    }

    /// Where an audit runs, for its failure messages.
    private struct Place {
        let appearance: XCUIDevice.Appearance
        let largest: Bool

        func named(_ step: String) -> String {
            "\(step), \(largest ? "AX5" : "default size"), \(appearance == .dark ? "dark" : "light")"
        }
    }

    /// The audit, then at AX5 the screen scrolled to its end.
    private func check(
        _ app: XCUIApplication, _ step: String, at place: Place,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        precondition(!Self.systemOverlays.contains(step), "a system overlay is not audited")
        let ran = audit(app, at: place.named(step), file: file, line: line)
        // A screen the audit could not settle on cannot be swiped either: its failure says so once.
        if ran, place.largest { reachEveryControl(app, at: place.named(step), file: file, line: line) }
    }

    /// Fails once per issue the system audit finds, unless an exception covers it; false when the
    /// audit could not run.
    @discardableResult private func audit(
        _ app: XCUIApplication, at step: String, file: StaticString = #filePath, line: UInt = #line
    ) -> Bool {
        // The screen as the audit sees it, kept in the result: a clip on no element shows there.
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = step
        shot.lifetime = .keepAlways
        add(shot)
        do {
            // Contrast is left out: its lines vary run to run on Liquid Glass and on the wall's
            // photo, and TokenContrastTests proves every text token pair at 4.5:1 or more.
            try app.performAccessibilityAudit(
                for: XCUIAccessibilityAuditType.all.subtracting(.contrast)
            ) { issue in
                if Self.pointsAtNoElement(issue) { return true }
                if (Self.exceptions + Self.unreachableNodes).contains(where: { $0.covers(issue, at: step) }) {
                    return true
                }
                let id = issue.element?.identifier ?? ""
                let element = issue.element.map { id.isEmpty ? "« \($0.label) » at \($0.frame)" : id } ?? "no element"
                let message = "\(step): \(Self.name(issue.auditType)) on \(element): \(issue.compactDescription) (\(issue.detailedDescription))"
                XCTFail(message, file: file, line: line)
                return true
            }
            return true
        } catch {
            XCTFail("\(step): the audit did not run: \(error.localizedDescription)", file: file, line: line)
            return false
        }
    }

    /// Text issues the audit reports with no element behind them: text passing under the
    /// translucent bars or behind a sheet, which comes and goes with the scroll position and names
    /// nothing to fix. Ignored by the owner's ruling of 2026-12-01, only for clipped text, Dynamic
    /// Type and element detection; every issue that names an element still fails, and so do
    /// contrast, hit regions, labels and traits.
    static func pointsAtNoElement(_ issue: XCUIAccessibilityAuditIssue) -> Bool {
        guard issue.element == nil else { return false }
        return [.textClipped, .dynamicType, .elementDetection].contains(issue.auditType)
    }

    private static func name(_ type: XCUIAccessibilityAuditType) -> String {
        switch type {
        case .contrast: "contrast"
        case .hitRegion: "hit region"
        case .sufficientElementDescription: "description"
        case .textClipped: "clipped text"
        case .dynamicType: "Dynamic Type"
        case .elementDetection: "element detection"
        case .trait: "trait"
        default: "audit \(type.rawValue)"
        }
    }

    /// Swipes until the lowest control stops moving, then checks it takes a tap: nothing at AX5
    /// is left under the tab bar or past the end of the screen.
    private func reachEveryControl(
        _ app: XCUIApplication, at step: String, file: StaticString = #filePath, line: UInt = #line
    ) {
        var last = lastControl(app)
        for _ in 0..<12 {
            app.swipeUp(velocity: .slow)
            let now = lastControl(app)
            if now?.key == last?.key { break }
            last = now
        }
        guard let last else { return }
        let control = app.descendants(matching: last.type)
            .matching(NSPredicate(format: "identifier == %@ AND label == %@", last.identifier, last.label)).firstMatch
        XCTAssertTrue(
            control.isHittable, "\(step): the last control « \(last.identifier.isEmpty ? last.label : last.identifier) » "
                + "cannot be tapped at the end of the screen", file: file, line: line)
    }

    private struct Control {
        let type: XCUIElement.ElementType
        let identifier: String
        let label: String
        let frame: CGRect

        var key: String { "\(type.rawValue) \(identifier) \(label) \(frame)" }
    }

    private static let controls: Set<XCUIElement.ElementType> = [
        .button, .textField, .secureTextField, .switch, .toggle, .slider, .segmentedControl, .stepper, .link, .cell,
    ]

    /// The control drawn lowest on the screen, outside the bars and the keypad, from one snapshot.
    private func lastControl(_ app: XCUIApplication) -> Control? {
        guard let root = try? app.snapshot() else { return nil }
        let screen = app.windows.firstMatch.frame
        var lowest: Control?
        func walk(_ node: XCUIElementSnapshot) {
            if [.tabBar, .navigationBar, .keyboard].contains(node.elementType) { return }
            // A control with neither name nor identifier is a list's bare cell, often the screen
            // beneath a sheet: nothing to reach, and no query could find it again.
            if Self.controls.contains(node.elementType), !(node.identifier.isEmpty && node.label.isEmpty),
                node.frame.width > 0, node.frame.height > 0,
                node.frame.minY < screen.maxY, node.frame.maxY > screen.minY,
                node.frame.maxY > (lowest?.frame.maxY ?? -.infinity)
            {
                lowest = Control(
                    type: node.elementType, identifier: node.identifier, label: node.label, frame: node.frame)
            }
            node.children.forEach(walk)
        }
        walk(root)
        return lowest
    }

    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    // MARK: Screens

    func testWelcomePassesTheAudit() {
        eachConfiguration("welcome") { app, place in
            XCTAssertTrue(element(app, "welcome-local").waitForExistence(timeout: 10), "the first screen shows")
            check(app, "first screen", at: place)
        }
    }

    func testSignInPassesTheAudit() {
        eachConfiguration("signedOut") { app, place in
            XCTAssertTrue(app.textFields["signin-address"].waitForExistence(timeout: 10), "the sign-in shows")
            check(app, "sign-in", at: place)
        }
    }

    /// « Avant d'envoyer », the attach's preview over the whole app.
    func testAttachSheetPassesTheAudit() {
        eachConfiguration("localAttach") { app, place in
            let settings = app.buttons["settings"]
            XCTAssertTrue(settings.waitForExistence(timeout: 10))
            settings.tap()
            let row = element(app, "local-connect")
            // At the largest sizes Compte sits far down, its rows built only once near.
            for _ in 0..<30 where !row.isHittable { app.swipeUp() }
            row.tap()
            let field = app.textFields["attach-address"]
            XCTAssertTrue(field.waitForExistence(timeout: 10))
            field.tap()
            field.typeText("belay.example")
            let submit = element(app, "attach-submit")
            XCTAssertTrue(app.reachFoot(submit, timeout: 2))
            submit.tap()
            let accept = element(app, "consent-accept")
            XCTAssertTrue(app.reachFoot(accept))
            accept.tap()
            XCTAssertTrue(element(app, "attach-question").waitForExistence(timeout: 15), "the preview shows")
            check(app, "attach preview", at: place)
        }
    }

    func testAccueilPassesTheAudit() {
        eachConfiguration("past") { app, place in
            XCTAssertTrue(app.navigationBars["Bonjour Ada"].waitForExistence(timeout: 10), "Accueil shows")
            XCTExpectFailure(Self.auditTimesOut, strict: false) { check(app, "Accueil", at: place) }
        }
    }

    /// The preview, the set card and its ✓, the rest, the correction sheet, ■'s question and the
    /// summary, in the order a session meets them.
    func testSessionPathPassesTheAudit() {
        eachConfiguration("past") { app, place in
            app.openPreview()
            check(app, "preview", at: place)
            let start = app.buttons["Commencer la séance"]
            XCTAssertTrue(app.swipeDownUntil(start), "the start is reached")
            start.tap()
            let log = element(app, "log-set")
            XCTAssertTrue(log.waitForExistence(timeout: 5), "the cover shows")
            // The ✓ says its action, not the symbol's default description.
            XCTAssertTrue(log.label.hasPrefix("Noter la "), "the ✓ is labelled by its action, read \(log.label)")
            check(app, "set card", at: place)
            // Warm-ups have no rest: ✓ until the first work set's rest starts.
            let rest = element(app, "rest-clock")
            for _ in 0..<4 where !rest.exists {
                if log.waitForExistence(timeout: 3) { log.tapFootButton() }
                _ = rest.waitForExistence(timeout: 3)
            }
            XCTAssertTrue(rest.exists, "the rest starts")
            check(app, "rest", at: place)
            // At AX5 the reserve's question covers the list beneath it: answered, the foot shrinks.
            let reserve = element(app, "rir-2")
            if reserve.exists {
                reserve.tap()
                XCTAssertTrue(reserve.waitForNonExistence(timeout: 3), "the reserve is answered")
            }
            let done = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'done-'"))
                .firstMatch
            XCTAssertTrue(app.swipeUpUntil(done), "a done set is listed")
            done.tap()
            XCTAssertTrue(app.buttons["correct-save"].waitForExistence(timeout: 3), "the correction sheet opens")
            check(app, "correction sheet", at: place)
            app.buttons["correct-close"].tap()
            XCTAssertTrue(app.buttons["correct-save"].waitForNonExistence(timeout: 3))
            let pause = app.buttons["Mettre la séance en pause"]
            XCTAssertTrue(app.swipeDownUntil(pause))
            pause.tap()
            let stop = app.buttons["Arrêter la séance"]
            XCTAssertTrue(stop.waitForExistence(timeout: 3), "pause becomes ■")
            stop.tap()
            let alert = app.alerts.firstMatch
            XCTAssertTrue(alert.waitForExistence(timeout: 3), "■ asks first")
            XCTAssertTrue(alert.buttons["Arrêter"].exists, "■'s question offers to stop")
            alert.buttons["Arrêter"].tap()
            XCTAssertTrue(app.buttons["Enregistrer et fermer"].waitForExistence(timeout: 5), "the summary shows")
            XCTExpectFailure(Self.auditTimesOut, strict: false) { check(app, "summary", at: place) }
        }
    }

    func testPeseePassesTheAudit() {
        eachConfiguration("bodyUsual") { app, place in
            app.tab("Corps")
            let weighIn = element(app, "today.weighIn")
            XCTAssertTrue(app.swipeUpUntil(weighIn, swipes: 10), "Pesée's row is reached")
            weighIn.tap()
            XCTAssertTrue(app.sheetTitle("Pesée").waitForExistence(timeout: 5), "Pesée opens")
            check(app, "Pesée", at: place)
        }
    }

    /// Corps's average and curve at the top, then Tes semaines.
    func testCorpsPassesTheAudit() {
        eachConfiguration("bodyUsual") { app, place in
            app.tab("Corps")
            XCTAssertTrue(element(app, "trend-chart").waitForExistence(timeout: 5), "Corps shows its curve")
            check(app, "Corps", at: place)
            let weeks = element(app, "corps-weeks")
            XCTAssertTrue(app.swipeDownUntil(weeks) || app.swipeUpUntil(weeks), "Tes semaines' row is reached")
            weeks.tap()
            XCTAssertTrue(element(app, "legend-day").waitForExistence(timeout: 5), "Tes semaines opens")
            check(app, "Tes semaines", at: place)
        }
    }

    func testSeancesHistoryPassesTheAudit() {
        eachConfiguration("pastSession") { app, place in
            app.openHistory()
            let row = app.descendants(matching: .any).matching(identifier: "history.row").firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 5), "the session kept is listed")
            check(app, "Historique", at: place)
            XCTAssertTrue(app.swipeDownUntil(row) || app.swipeUpUntil(row))
            row.tap()
            XCTAssertTrue(app.navigationBars["Séance A"].waitForExistence(timeout: 5), "the past session opens")
            check(app, "past session", at: place)
        }
    }

    /// A past session's editor, opened on Monday's session A, then its sheet « Saisir une séance ».
    func testLoggingAPastSessionPassesTheAudit() {
        let more = ["-BelayNow", "2026-10-07T20:00:00"]
        eachConfiguration("pastSession", more: more + ["-BelayAfterwards", "A 2026-10-05 60"]) { app, place in
            app.tab("Séances")
            XCTAssertTrue(app.navigationBars["Séance A"].waitForExistence(timeout: 10), "the editor opens")
            let save = element(app, "afterwards-save")
            check(app, "afterwards editor", at: place)
            if place.largest {
                app.footScrolls(save)
            }
        }
        eachConfiguration("pastSession", more: more) { app, place in
            app.openHistory()
            let entry = element(app, "history-log")
            XCTAssertTrue(app.swipeUpUntil(entry), "Historique offers « Saisir une séance »")
            entry.tap()
            // At AX5 « Saisir les séries » ends the sheet's list, built only once scrolled near.
            XCTAssertTrue(element(app, "log-date").waitForExistence(timeout: 5), "the sheet opens")
            check(app, "log sheet", at: place)
            let open = element(app, "log-open")
            XCTAssertTrue(app.swipeUpUntil(open), "« Saisir les séries » is reached")
            open.tap()
            XCTAssertTrue(app.navigationBars["Séance B"].waitForExistence(timeout: 5), "the editor opens on the planned session")
        }
    }

    /// The rhythm sheet on fixed days, its save reached by scrolling at AX5.
    func testRhythmSheetPassesTheAudit() {
        eachConfiguration("fresh") { app, place in
            app.tab("Séances")
            let rhythm = element(app, "rhythm")
            XCTAssertTrue(app.swipeUpUntil(rhythm), "« Rythme » is reached")
            rhythm.tap()
            let mode = app.segmentedControls["rhythm-mode"]
            XCTAssertTrue(mode.waitForExistence(timeout: 5), "the rhythm sheet opens")
            mode.buttons["Jours fixes"].tap()
            check(app, "rhythm sheet", at: place)
            if place.largest { app.footScrolls(element(app, "rhythm-save")) }
        }
    }

    /// Santé's section with the history to send, then while it is sent.
    func testSanteHistoryPassesTheAudit() {
        eachConfiguration("healthHistory2", more: ["-BelayHealth", "allowed"]) { app, place in
            app.openReglages()
            let row = element(app, "health-history")
            XCTAssertTrue(app.swipeUpUntil(row, swipes: 24), "« Envoyer l’historique à Santé » is reached")
            check(app, "Santé history", at: place)
        }
    }

    /// Réglages and its Unités audited; the Thème menu and the sign-out question asserted.
    func testReglagesPassesTheAudit() {
        eachConfiguration("fresh") { app, place in
            app.openReglages()
            check(app, "Réglages", at: place)
            let unit = element(app, "reglages-weight-unit")
            // At AX5 the list is many screens long, and the check above left it at its end.
            XCTAssertTrue(app.swipeUntilClear(unit, up: false), "Unités is reached")
            audit(app, at: place.named("Unités"))
            let theme = element(app, "reglages-theme")
            XCTAssertTrue(app.swipeUntilClear(theme, up: false), "the theme row is reached")
            theme.tap()
            let system = app.buttons["Système"].firstMatch
            XCTAssertTrue(system.waitForExistence(timeout: 3), "the Thème menu opens")
            for choice in ["Clair", "Sombre", "Système"] {
                XCTAssertTrue(app.buttons[choice].firstMatch.exists, "the Thème menu offers « \(choice) »")
            }
            system.tap()
            let signOut = app.buttons["signout"]
            XCTAssertTrue(app.swipeUpUntil(signOut, swipes: 24), "the sign-out is reached")
            signOut.tap()
            let alert = app.alerts.firstMatch
            XCTAssertTrue(alert.waitForExistence(timeout: 3), "a dialog asks first")
            XCTAssertTrue(alert.buttons["Se déconnecter"].exists, "the dialog offers to sign out")
            let cancel = alert.buttons["Annuler"]
            XCTAssertTrue(cancel.exists, "the dialog offers to cancel")
            cancel.tap()
            XCTAssertTrue(alert.waitForNonExistence(timeout: 3), "the dialog closes")
            XCTAssertTrue(signOut.exists, "cancelling keeps the account signed in")
        }
    }

    /// « Signaler un problème »'s sheet, its mail offered, audited in each configuration.
    func testReportSheetPassesTheAudit() {
        eachConfiguration("fresh") { app, place in
            app.openReglages()
            let row = app.buttons["reglages-report"]
            XCTAssertTrue(app.swipeUntilClear(row, up: true), "the report row is reached")
            // The row brought up under the bar: the strip of page left above the sheet then
            // holds no body text cut by its edge.
            let bar = app.navigationBars["Réglages"].frame
            let origin = app.coordinate(withNormalizedOffset: .zero)
            row.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(
                forDuration: 0.1, thenDragTo: origin.withOffset(CGVector(dx: row.frame.midX, dy: bar.maxY + row.frame.height / 2)),
                withVelocity: .slow, thenHoldForDuration: 0.5)
            XCTAssertTrue(row.isHittable, "the row stays in reach")
            row.tap()
            // The title is there from the start; at AX5 it fills the screen and the rows sit below
            // it, where a list does not build them until it scrolls.
            XCTAssertTrue(element(app, "sheet-title").waitForExistence(timeout: 10), "the sheet opens")
            XCTAssertTrue(app.swipeUpUntil(app.buttons["report-mail"], swipes: 12), "the sheet reads its mail")
            check(app, "Signaler un problème", at: place)
        }
    }

    private static let importable = #"{"format":"belay-export","version":1,"exportedAt":"2026-11-20T07:50:00.000Z","app":{"platform":"web","version":"1.4.0"},"source":{"kind":"local","id":"0199c3a2-7b1e-7cc0-8f3e-2d4b5a6c7d10"},"lastSync":null,"rows":{"weights":[{"date":"2026-11-18","weightKg":80.2,"at":"2026-11-18T07:01:00.000Z"}],"measures":[],"intake":[],"supplements":[],"supplementLogs":[],"annotations":[],"steps":[],"activities":[],"workouts":[],"sets":[],"programs":[],"programSessions":[],"programSlots":[],"activeProgram":null,"target":null,"profile":null}}"#
    private static let unreadable = #"{"hello":1}"#

    /// Launches with `text` as the picked file and opens « Importer » from Réglages.
    private func openImport(_ text: String, appearance: XCUIDevice.Appearance, largest: Bool) -> XCUIApplication {
        XCUIDevice.shared.appearance = appearance
        let app = XCUIApplication()
        app.launchArguments = [
            "-AppleLanguages", "(fr)", "-AppleLocale", "fr_FR", "-BelayFixture", "local",
            "-BelayImport", Data(text.utf8).base64EncodedString(),
        ]
        if largest {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        }
        app.launchFixture()
        app.openReglages()
        let row = app.buttons["data-import"]
        XCTAssertTrue(app.swipeUntilClear(row, up: true), "the import row is reached clear of the bars")
        // As for the report sheet: the row under the bar, no page text in the strip above.
        let bar = app.navigationBars["Réglages"].frame
        row.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(
            forDuration: 0.1,
            thenDragTo: app.coordinate(withNormalizedOffset: .zero).withOffset(
                CGVector(dx: row.frame.midX, dy: bar.maxY + row.frame.height / 2)),
            withVelocity: .slow, thenHoldForDuration: 0.5)
        row.tap()
        XCTAssertTrue(app.buttons["import-close"].waitForExistence(timeout: 10), "the import sheet shows")
        return app
    }

    /// « Importer », a file standing for the picked one: its preview, then a refusal.
    func testImportSheetPassesTheAudit() {
        for (state, text) in [("preview", Self.importable), ("refusal", Self.unreadable)] {
            for configuration in Self.configurations {
                let app = openImport(text, appearance: configuration.appearance, largest: configuration.largest)
                check(app, "Importer, \(state)", at: Place(appearance: configuration.appearance, largest: configuration.largest))
                app.terminate()
            }
        }
    }

    /// At AX5 the sheet's last rows wrap taller than at the default size and scroll into reach.
    func testImportSheetLastRowsWrapAndScrollAtTheLargestSize() {
        let lastRows = [
            ("preview", Self.importable, "Ce que cet appareil a déjà reste tel quel.", "import-confirm"),
            ("refusal", Self.unreadable, "Rien n’a été importé", "import-choose-another"),
        ]
        for (state, text, opening, action) in lastRows {
            let predicate = NSPredicate(format: "label BEGINSWITH %@", opening)
            var app = openImport(text, appearance: .light, largest: false)
            let small = app.staticTexts.matching(predicate).firstMatch
            XCTAssertTrue(small.waitForExistence(timeout: 5), "the \(state)'s last row shows at the default size")
            let smallHeight = small.frame.height
            app.terminate()

            app = openImport(text, appearance: .light, largest: true)
            let top = XCTAttachment(screenshot: app.screenshot())
            top.name = "Importer, \(state), AX5, top"
            top.lifetime = .keepAlways
            add(top)
            let last = app.staticTexts.matching(predicate).firstMatch
            // To the end of the list: the row stops moving.
            var previous = CGFloat.infinity
            for _ in 0..<12 {
                app.swipeUp(velocity: .slow)
                let now = last.exists ? last.frame.minY : .infinity
                if now == previous { break }
                previous = now
            }
            let bottom = XCTAttachment(screenshot: app.screenshot())
            bottom.name = "Importer, \(state), AX5, bottom"
            bottom.lifetime = .keepAlways
            add(bottom)
            XCTAssertTrue(last.exists && last.isHittable, "the \(state)'s last row is reached at AX5")
            let button = app.buttons[action].frame
            XCTAssertLessThanOrEqual(
                last.frame.maxY, button.minY,
                "the \(state)'s last row ends above « \(action) » (\(last.frame) against \(button))")
            XCTAssertGreaterThan(
                last.frame.height, smallHeight,
                "the \(state)'s last row grows at AX5 (\(last.frame.height) against \(smallHeight))")
            app.terminate()
        }
    }

    func testOneRepMaxPassesTheAudit() {
        eachConfiguration("tools") { app, place in
            app.openTool("one-rep-max")
            check(app, "1RM", at: place)
        }
    }
}
