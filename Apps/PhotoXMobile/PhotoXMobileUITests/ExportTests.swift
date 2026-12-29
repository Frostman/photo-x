import XCTest

/// The Export page: what it exports (the grid's photos), which files, the
/// target folder (chosen by `-PhotoXExportTarget`, no picker) and the copy.
/// The fixture: 6 synthetic ARW + HIF photos, the first 2 with sidecars.
final class ExportTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
        MainActor.assumeIsolated { XCUIDevice.shared.orientation = .portrait }
    }

    private struct Snapshot: Decodable {
        var shown: Int?
        var exportPhotos: Int?
        var exportFiles: Int?
        var exportKind: String?
        var exportTarget: String?
        var exportScanning: Bool?
        var exportReading: String?
        var exportSameFolder: Bool?
        var exportExisting: Int?
        var exportIdentical: Int?
        var exportDiffering: Int?
        var exportClashes: Int?
        var exportRenamed: [String]?
        var exportSameNamed: Int?
        var exportBlocked: String?
        var exportWaiting: Bool?
        var exportReconfirm: Int?
        var exportAlertUp: Bool?
        var exportAlertsShown: Int?
        var exportState: String?
        var exportCopied: Int?
        var exportReplaced: Int?
        var exportKept: Int?
        var exportLeftOut: Int?
        var exportRemoved: Int?
        var exportUnconfirmed: Int?
        var exportSecondQuestion: String?
        var exportChecked: Int?
        var exportCheckProblems: Int?
        var exportAllThere: Bool?
        var exportRatings: [String]?
        var exportFailure: String?
        var exportDestination: String?
        var exportAlbum: String?
        var exportAlreadyInPhotos: Int?
        var exportPhotosToAdd: Int?
        var exportSentBefore: Int?
        var exportAddAgain: Bool?
        var exportAdded: Int?
        var photosFakeAdded: Int?
    }

    private func fixture(target: String) -> [String] {
        ["-PhotoXUITest", "YES", "-PhotoXFixture", "synthetic:6", "-PhotoXFixtureSidecars", "2", "-PhotoXExportTarget", target]
    }

    @MainActor
    private func snapshot(_ app: XCUIApplication) throws -> Snapshot {
        let element = app.descendants(matching: .any)["test.snapshot"].firstMatch
        XCTAssertTrue(element.waitForExistence(timeout: 5))
        return try JSONDecoder().decode(Snapshot.self, from: Data(try XCTUnwrap(element.value as? String).utf8))
    }

    @MainActor
    private func waitFor(_ app: XCUIApplication, _ what: String, timeout: TimeInterval = 10,
                         _ check: (Snapshot) -> Bool) throws -> Snapshot {
        let end = Date().addingTimeInterval(timeout)
        var s = try snapshot(app)
        while !check(s), Date() < end {
            Thread.sleep(forTimeInterval: 0.1)
            s = try snapshot(app)
        }
        XCTAssertTrue(check(s), "\(what): \(s)")
        return s
    }

    @MainActor
    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    @MainActor
    private func screenshot(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "\(name)-\(ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] ?? "")"
        shot.lifetime = .keepAlways
        add(shot)
    }

    /// Opens the shoot, then the Export page from the grid's Share button.
    @MainActor
    private func openExport(_ arguments: [String]) throws -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = arguments
        app.launch()
        _ = try waitFor(app, "shoot open") { $0.shown != nil }
        let button = element(app, "grid.export")
        XCTAssertTrue(button.waitForExistence(timeout: 5))
        button.tap()
        _ = try waitFor(app, "export page open") { $0.exportPhotos != nil }
        return app
    }

    /// Every file is in the folder already: a clear message, nothing to
    /// export, and Check Again reads it once more. It follows the kind.
    @MainActor
    func testAFolderThatHasEverythingSaysSo() throws {
        let app = try openExport(fixture(target: "complete"))
        _ = try waitFor(app, "all there") { $0.exportAllThere == true && $0.exportIdentical == 14 }
        let card = element(app, "export.allThere")
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'Everything is already here'")).firstMatch.exists)
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'All 14 files of these 6 photos'")).firstMatch.exists)
        let start = element(app, "export.start")
        XCTAssertTrue(start.label.contains("Nothing to export") && !start.isEnabled, start.label)
        XCTAssertFalse(element(app, "export.targetSummary").exists, "nothing else in the folder")
        screenshot(app, "export-all-there")
        app.buttons["HIF/JPG"].firstMatch.tap()
        _ = try waitFor(app, "HIF/JPG only: 8 there, 6 others") { $0.exportKind == "compressed" && $0.exportAllThere == true && $0.exportIdentical == 8 }
        XCTAssertTrue(element(app, "export.targetSummary").label.contains("6 other files"))
        element(app, "export.checkAgain").tap()
        _ = try waitFor(app, "read again") { $0.exportScanning == false && $0.exportAllThere == true }
    }

    /// A folder that takes a while to read says how far it is, with a bar,
    /// the time left and Cancel; then the page is as always.
    @MainActor
    func testReadingABigFolderShowsProgress() throws {
        let app = try openExport(["-PhotoXUITest", "YES", "-PhotoXFixture", "synthetic:48", "-PhotoXFixtureDated", "YES", "-PhotoXSlowReads", "700",
                                  "-PhotoXExportTarget", "complete"])
        let s = try waitFor(app, "how far it is", timeout: 20) { $0.exportReading?.hasSuffix("/48") == true }
        XCTAssertEqual(s.exportScanning, true)
        let count = element(app, "export.reading.count")
        XCTAssertTrue(count.waitForExistence(timeout: 5))
        XCTAssertTrue(count.label.contains("/ 48 files"), count.label)
        XCTAssertTrue(element(app, "export.reading.cancel").exists)
        screenshot(app, "export-reading")
        _ = try waitFor(app, "read", timeout: 40) { $0.exportScanning == false && $0.exportReading == nil && $0.exportAllThere == true }
        XCTAssertFalse(count.exists)
        // Cancel: back to choosing a folder.
        element(app, "export.checkAgain").tap()
        _ = try waitFor(app, "reading again", timeout: 20) { $0.exportReading != nil }
        element(app, "export.reading.cancel").tap()
        _ = try waitFor(app, "let go") { $0.exportTarget == nil && $0.exportScanning == false }
        XCTAssertTrue(element(app, "export.choose").waitForExistence(timeout: 5))
    }

    /// Every photo is there and one rating changed: the page, both
    /// questions and the result are about the rating, not about a photo
    /// that differs.
    @MainActor
    func testAChangedRatingIsSaidAsOne() throws {
        let app = try openExport(fixture(target: "ratings"))
        let line = "DSC00001: ★★★★★, red → ★★, no label"
        _ = try waitFor(app, "compared") { $0.exportRatings == [line] && $0.exportIdentical == 13 && $0.exportBlocked == nil }
        XCTAssertTrue(element(app, "export.ratingsDiffer").waitForExistence(timeout: 5))
        for said in ["All 6 photos are already here", "1 rating is different"] {
            XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", said)).firstMatch.exists, said)
        }
        let start = element(app, "export.start")
        XCTAssertTrue(start.label.contains("Update 1 rating") && start.isEnabled, start.label)
        let summary = element(app, "export.targetSummary")
        XCTAssertTrue(summary.label.contains("13 of 14 already there · 1 rating differs"), summary.label)
        screenshot(app, "export-ratings")
        start.tap()
        let update = app.alerts.buttons["Update 1 rating"]
        XCTAssertTrue(update.waitForExistence(timeout: 5))
        XCTAssertFalse(app.alerts.buttons["Keep the one there"].exists, "nothing else to export: that's Cancel")
        XCTAssertTrue(app.alerts.staticTexts.containing(NSPredicate(format: "label CONTAINS 'All 6 photos are already there. 1 has a different rating or label.'")).firstMatch.exists)
        screenshot(app, "export-ratings-first")
        update.tap()
        _ = try waitFor(app, "asked again") { $0.exportSecondQuestion != nil }
        screenshot(app, "export-ratings-second")
        let asked = try answerSecondQuestion(app, "Update")
        XCTAssertTrue(asked.contains(line) && asked.contains("The photos aren’t touched."), asked)
        let s = try waitFor(app, "export done") { $0.exportState == "done" }
        XCTAssertEqual(s.exportCopied, 1)
        XCTAssertEqual(s.exportReplaced, 1)
        XCTAssertEqual(s.exportCheckProblems, 0)
        let result = element(app, "export.result")
        XCTAssertTrue(result.waitForExistence(timeout: 5))
        XCTAssertTrue(result.label.contains("1 rating updated") && result.label.contains("Checked: all 14 files are there."), result.label)
        screenshot(app, "export-ratings-done")
    }

    /// Something goes wrong in the folder right after the copy: a missing
    /// file is named, a folder that's gone says it wasn't checked.
    @MainActor
    func testTheCheckAfterAnExportSaysWhatsWrong() throws {
        for (fault, title, detail) in [("missing", "1 of 14 files isn’t right", "Missing: DSC00004.HIF"),
                                       ("gone", "14 files exported, not checked", "couldn’t be read again")] {
            let app = try openExport(fixture(target: "empty") + ["-PhotoXExportCheck", fault])
            _ = try waitFor(app, "folder read") { $0.exportFiles == 14 && $0.exportExisting == 0 && $0.exportBlocked == nil }
            element(app, "export.start").tap()
            let s = try waitFor(app, "export done") { $0.exportState == "done" }
            XCTAssertEqual(s.exportCopied, 14)
            XCTAssertEqual(s.exportCheckProblems, fault == "missing" ? 1 : nil)
            let result = element(app, "export.result")
            XCTAssertTrue(result.waitForExistence(timeout: 5))
            XCTAssertTrue(result.label.contains(title) && result.label.contains(detail), result.label)
            screenshot(app, "export-check-\(fault)")
            if fault == "missing" {
                element(app, "export.review").tap()
                _ = try waitFor(app, "back on the page: only that file to copy") { $0.exportState == "idle" && $0.exportIdentical == 13 && $0.exportBlocked == nil }
                XCTAssertTrue(element(app, "export.start").label.contains("Export 1 file "), element(app, "export.start").label)
            }
        }
    }

    /// Skip or Replace always asks once more, with names; nothing is copied
    /// until then. Returns what it said.
    @MainActor @discardableResult
    private func answerSecondQuestion(_ app: XCUIApplication, _ button: String) throws -> String {
        let s = try waitFor(app, "asked a second time") { $0.exportSecondQuestion != nil }
        XCTAssertEqual(s.exportState, "idle", "nothing copied before the second yes")
        let answer = app.alerts.buttons[button]
        XCTAssertTrue(answer.waitForExistence(timeout: 5))
        XCTAssertTrue(app.alerts.buttons["Cancel"].exists)
        answer.tap()
        return try XCTUnwrap(s.exportSecondQuestion)
    }

    @MainActor
    func testExportsWhatTheGridShowsIntoAnEmptyFolder() throws {
        let app = try openExport(fixture(target: "empty"))
        var s = try waitFor(app, "sidecars looked up, folder read") {
            $0.exportFiles == 14 && $0.exportTarget == "PhotoXExport-target" && $0.exportScanning == false && $0.exportExisting == 0
        }
        XCTAssertEqual(s.exportPhotos, 6)
        XCTAssertNil(s.exportBlocked)
        XCTAssertTrue(element(app, "export.photos").label.contains("6"))
        XCTAssertTrue(element(app, "export.targetEmpty").exists)
        // Both folders' paths: where the photos come from and where they go.
        let target = element(app, "export.target.path")
        XCTAssertTrue(target.waitForExistence(timeout: 5))
        XCTAssertTrue(target.label.hasSuffix("PhotoXExport-target"), target.label)
        XCTAssertTrue(element(app, "export.target.space").label.contains("free of"), element(app, "export.target.space").label)
        let source = element(app, "export.source.path")
        XCTAssertTrue(source.waitForExistence(timeout: 5))
        XCTAssertFalse(source.label.isEmpty)
        XCTAssertFalse(element(app, "export.source.space").exists, "the source card is short")
        let start = element(app, "export.start")
        XCTAssertTrue(start.isEnabled)
        XCTAssertTrue(start.label.contains("Export 14 files"), start.label)
        screenshot(app, "export-ready")

        // HIF/JPG only: 6 HIF + 2 sidecars.
        app.buttons["HIF/JPG"].firstMatch.tap()
        s = try waitFor(app, "HIF/JPG only") { $0.exportKind == "compressed" && $0.exportFiles == 8 }
        XCTAssertTrue(start.label.contains("Export 8 files"), start.label)

        start.tap()
        s = try waitFor(app, "export done") { $0.exportState == "done" }
        XCTAssertEqual(s.exportCopied, 8)
        XCTAssertNil(s.exportFailure)
        let result = element(app, "export.result")
        XCTAssertTrue(result.waitForExistence(timeout: 5))
        XCTAssertTrue(result.label.contains("8 files exported") && result.label.contains("Checked: all 8 files are there."), result.label)
        XCTAssertEqual(s.exportChecked, 8)
        XCTAssertEqual(s.exportCheckProblems, 0)
        XCTAssertFalse(element(app, "export.review").exists)
        screenshot(app, "export-done")

        element(app, "export.done").tap()
        _ = try waitFor(app, "back to the grid") { $0.exportPhotos == nil }
        XCTAssertTrue(element(app, "grid.export").waitForExistence(timeout: 5))
    }

    @MainActor
    func testAFolderWithFilesShowsWhatsThereAndAsksFirst() throws {
        let app = try openExport(fixture(target: "existing"))
        _ = try waitFor(app, "folder read") {
            $0.exportExisting == 3 && $0.exportIdentical == 1 && $0.exportDiffering == 1 && $0.exportFiles == 14
        }
        let summary = element(app, "export.targetSummary")
        XCTAssertTrue(summary.waitForExistence(timeout: 5))
        XCTAssertTrue(summary.label.contains("1 of 14 already there · 1 .xmp file differs · 1 other file"), summary.label)
        summary.tap()
        XCTAssertTrue(element(app, "export.targetSummary.details").waitForExistence(timeout: 5))
        screenshot(app, "export-existing-details")

        element(app, "export.start").tap()
        let skip = app.alerts.buttons["Keep the one there"]
        XCTAssertTrue(skip.waitForExistence(timeout: 5), "asks first: a different DSC00001.xmp is there")
        XCTAssertTrue(app.alerts.buttons["Update 1 .xmp file"].exists)
        screenshot(app, "export-confirm")
        skip.tap()
        try answerSecondQuestion(app, "Export the Rest")
        let s = try waitFor(app, "export done") { $0.exportState == "done" }
        XCTAssertEqual(s.exportCopied, 12, "14 less the identical DSC00001.HIF and the kept DSC00001.xmp")
        XCTAssertEqual(s.exportKept, 1)
        XCTAssertEqual(s.exportReplaced, 0)
        XCTAssertNil(s.exportFailure)
    }

    /// Another photo's DSC00002.ARW is there. Skip: nothing of ours goes
    /// beside it. Cancel on the second question: nothing at all happens.
    @MainActor
    func testAPhotoWhoseNameAnotherHasIsSkipped() throws {
        let app = try openExport(fixture(target: "clash"))
        _ = try waitFor(app, "folder read") {
            $0.exportExisting == 3 && $0.exportIdentical == 1 && $0.exportDiffering == 0 && $0.exportClashes == 1 && $0.exportFiles == 14
        }
        let note = element(app, "export.clashes")
        XCTAssertTrue(note.waitForExistence(timeout: 5))
        XCTAssertTrue(note.label.contains("1 name is used by another photo"), note.label)
        note.tap()
        XCTAssertTrue(element(app, "export.clashes.details").waitForExistence(timeout: 5))
        screenshot(app, "export-clash-details")
        let start = element(app, "export.start")
        XCTAssertTrue(start.label.contains("Export 10 files"), start.label)
        start.tap()
        XCTAssertTrue(app.alerts.buttons["Skip it"].waitForExistence(timeout: 5))
        screenshot(app, "export-clash-first")
        app.alerts.buttons["Skip it"].tap()
        try answerSecondQuestion(app, "Cancel")
        Thread.sleep(forTimeInterval: 1)
        XCTAssertEqual(try snapshot(app).exportState, "idle", "cancelled: nothing happened")

        start.tap()
        XCTAssertTrue(app.alerts.buttons["Skip it"].waitForExistence(timeout: 5))
        app.alerts.buttons["Skip it"].tap()
        let asked = try answerSecondQuestion(app, "Export the Rest")
        XCTAssertTrue(asked.contains("Not exported: DSC00002"), asked)
        let s = try waitFor(app, "export done") { $0.exportState == "done" }
        XCTAssertEqual(s.exportCopied, 10, "14 less the identical DSC00001.HIF and the 3 files of DSC00002")
        XCTAssertEqual(s.exportLeftOut, 1)
        XCTAssertNil(s.exportFailure)
        let result = element(app, "export.result")
        XCTAssertTrue(result.waitForExistence(timeout: 5))
        XCTAssertTrue(result.label.contains("DSC00002"), result.label)
        screenshot(app, "export-clash-skipped")
    }

    /// Keep Both: ours goes beside it with its capture time in the name,
    /// after one question; the page then finds it there.
    @MainActor
    func testKeepBothAddsTheCaptureTime() throws {
        let app = try openExport(fixture(target: "clash") + ["-PhotoXFixtureDated", "YES"])
        _ = try waitFor(app, "folder read") { $0.exportExisting == 2 && $0.exportClashes == 1 && $0.exportFiles == 8 && $0.exportRenamed == [] }
        element(app, "export.start").tap()
        let keep = app.alerts.buttons["Keep Both"]
        XCTAssertTrue(keep.waitForExistence(timeout: 5))
        XCTAssertTrue(app.alerts.staticTexts.containing(NSPredicate(format: "label CONTAINS 'DSC00002-100002'")).firstMatch.exists)
        screenshot(app, "export-keep-both")
        keep.tap()
        let s = try waitFor(app, "export done, nothing more asked") { $0.exportState == "done" }
        XCTAssertEqual(s.exportCopied, 8)
        XCTAssertEqual(s.exportReplaced, 0)
        XCTAssertEqual(s.exportLeftOut, 0)
        XCTAssertEqual(s.exportRenamed, ["DSC00002-100002"])
        XCTAssertEqual(s.exportCheckProblems, 0)
        XCTAssertNil(s.exportFailure)
        screenshot(app, "export-kept-both")
    }

    /// The same, with Replace: the whole photo is swapped.
    @MainActor
    func testReplaceSwapsAnotherPhoto() throws {
        let app = try openExport(fixture(target: "clash"))
        _ = try waitFor(app, "folder read") { $0.exportClashes == 1 && $0.exportFiles == 14 }
        element(app, "export.start").tap()
        XCTAssertTrue(app.alerts.buttons["Replace it"].waitForExistence(timeout: 5))
        app.alerts.buttons["Replace it"].tap()
        _ = try waitFor(app, "asked again") { $0.exportSecondQuestion != nil }
        screenshot(app, "export-clash-second")
        let asked = try answerSecondQuestion(app, "Replace")
        XCTAssertTrue(asked.contains("A different photo is replaced: DSC00002") && asked.contains("can’t be undone"), asked)
        let s = try waitFor(app, "export done") { $0.exportState == "done" }
        XCTAssertEqual(s.exportCopied, 13)
        XCTAssertEqual(s.exportReplaced, 1)
        XCTAssertEqual(s.exportLeftOut, 0)
        XCTAssertNil(s.exportFailure)
    }

    /// Another photo's file lands in the folder after the question was
    /// asked: its namesake isn't touched, the result is orange, and Review
    /// leads back to the page, which asks about it.
    @MainActor
    func testAConflictThatTurnsUpLaterIsReviewed() throws {
        let app = try openExport(fixture(target: "existing") + ["-PhotoXExportScoreLands", "conflict"])
        _ = try waitFor(app, "folder read") { $0.exportDiffering == 1 && $0.exportFiles == 14 }
        element(app, "export.start").tap()
        XCTAssertTrue(app.alerts.buttons["Keep the one there"].waitForExistence(timeout: 5))
        app.alerts.buttons["Keep the one there"].tap()
        try answerSecondQuestion(app, "Export the Rest")
        var s = try waitFor(app, "export done") { $0.exportState == "done" }
        XCTAssertEqual(s.exportUnconfirmed, 1)
        XCTAssertEqual(s.exportCopied, 10, "14 less DSC00001's identical HIF and kept .xmp, and the 2 files of DSC00003")
        let result = element(app, "export.result")
        XCTAssertTrue(result.waitForExistence(timeout: 5))
        XCTAssertTrue(result.label.contains("Not touched") && result.label.contains("DSC00003"), result.label)
        screenshot(app, "export-review")
        element(app, "export.review").tap()
        s = try waitFor(app, "back on the page, read again") {
            $0.exportState == "idle" && $0.exportScanning == false && $0.exportClashes == 1 && $0.exportBlocked == nil
        }
        XCTAssertNil(s.exportSecondQuestion)
        XCTAssertTrue(element(app, "export.start").isEnabled)
    }

    /// A score change lands while the confirm alert is up and is still
    /// being saved: the choice waits, the page is locked but for the
    /// waiting note's Cancel, and Cancel unlocks it without exporting.
    @MainActor
    func testAChoiceWaitsWithThePageLockedUntilCancelled() throws {
        let app = try openExport(fixture(target: "existing") + ["-PhotoXExportScoreLands", "saving"])
        _ = try waitFor(app, "folder read") { $0.exportDiffering == 1 && $0.exportFiles == 14 }
        element(app, "export.start").tap()
        let skip = app.alerts.buttons["Keep the one there"]
        XCTAssertTrue(skip.waitForExistence(timeout: 5))
        skip.tap()
        try answerSecondQuestion(app, "Export the Rest")
        var s = try waitFor(app, "the choice waits") { $0.exportWaiting == true }
        XCTAssertEqual(s.exportState, "idle")
        let note = element(app, "export.waiting")
        XCTAssertTrue(note.waitForExistence(timeout: 5))
        XCTAssertTrue(note.label.contains("Exports once"), note.label)
        let cancel = element(app, "export.waitingCancel")
        XCTAssertTrue(cancel.exists && cancel.isEnabled)
        let kind = app.buttons["HIF/JPG"].firstMatch
        XCTAssertTrue(kind.exists)
        XCTAssertFalse(kind.isEnabled, "the page is locked")
        XCTAssertFalse(element(app, "export.start").isEnabled)
        screenshot(app, "export-waiting")

        cancel.tap()
        s = try waitFor(app, "cancelled") { $0.exportWaiting == false }
        XCTAssertEqual(s.exportState, "idle")
        XCTAssertFalse(element(app, "export.waiting").exists)
        XCTAssertTrue(kind.isEnabled, "unlocked")
    }

    /// Leaving the app drops a waiting choice: it never starts a copy long
    /// after the user left.
    @MainActor
    func testLeavingTheAppDropsAWaitingChoice() throws {
        // The iPhone Duo simulator (unfolded) keeps the app in front on Home.
        if ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"]?.contains("Duo") == true {
            throw XCTSkip("Home doesn't send the app to the background on the iPhone Duo simulator")
        }
        let app = try openExport(fixture(target: "existing") + ["-PhotoXExportScoreLands", "saving"])
        _ = try waitFor(app, "folder read") { $0.exportDiffering == 1 && $0.exportFiles == 14 }
        element(app, "export.start").tap()
        let skip = app.alerts.buttons["Keep the one there"]
        XCTAssertTrue(skip.waitForExistence(timeout: 5))
        skip.tap()
        try answerSecondQuestion(app, "Export the Rest")
        _ = try waitFor(app, "the choice waits") { $0.exportWaiting == true }
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10) || app.state == .runningBackgroundSuspended)
        Thread.sleep(forTimeInterval: 1)
        app.activate()
        let s = try waitFor(app, "dropped") { $0.exportWaiting == false }
        XCTAssertEqual(s.exportState, "idle")
        XCTAssertFalse(element(app, "export.waiting").exists)
    }

    /// The alert asked for again while the user leaves the app is dropped:
    /// it isn't shown when they come back.
    @MainActor
    func testNoAlertAgainAfterLeavingTheApp() throws {
        // The iPhone Duo simulator (unfolded) keeps the app in front on Home.
        if ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"]?.contains("Duo") == true {
            throw XCTSkip("Home doesn't send the app to the background on the iPhone Duo simulator")
        }
        let app = try openExport(fixture(target: "existing") + ["-PhotoXExportScoreLands", "unsaved", "-PhotoXExportReaskDelay", "4000"])
        _ = try waitFor(app, "folder read") { $0.exportDiffering == 1 && $0.exportFiles == 14 }
        element(app, "export.start").tap()
        let skip = app.alerts.buttons["Keep the one there"]
        XCTAssertTrue(skip.waitForExistence(timeout: 5))
        _ = try waitFor(app, "looked up again, alert up") { $0.exportBlocked == nil && $0.exportAlertsShown == 1 }
        skip.tap()
        try answerSecondQuestion(app, "Export the Rest")
        _ = try waitFor(app, "asked again") { $0.exportReconfirm == 1 }
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10) || app.state == .runningBackgroundSuspended)
        Thread.sleep(forTimeInterval: 5)
        app.activate()
        Thread.sleep(forTimeInterval: 2)
        let s = try snapshot(app)
        XCTAssertEqual(s.exportAlertsShown, 1, "not shown again")
        XCTAssertFalse(app.alerts.firstMatch.exists)
        XCTAssertEqual(s.exportState, "idle")
        // Export still works: it asks again when tapped.
        element(app, "export.start").tap()
        XCTAssertTrue(app.alerts.buttons["Keep the one there"].waitForExistence(timeout: 5))
        _ = try waitFor(app, "asked on Export") { $0.exportAlertsShown == 2 }
    }

    /// A score change that couldn't be saved lands while the confirm alert
    /// is up: its choice doesn't start, the alert comes back with the
    /// warning, and a choice there then exports.
    @MainActor
    func testTheAlertAsksAgainAfterScoresThatCouldntBeSaved() throws {
        let app = try openExport(fixture(target: "existing") + ["-PhotoXExportScoreLands", "unsaved"])
        _ = try waitFor(app, "folder read") { $0.exportDiffering == 1 && $0.exportFiles == 14 }
        element(app, "export.start").tap()
        var skip = app.alerts.buttons["Keep the one there"]
        XCTAssertTrue(skip.waitForExistence(timeout: 5))
        // The sidecars are looked up again meanwhile: done before the tap.
        _ = try waitFor(app, "looked up again, alert up") {
            $0.exportBlocked == nil && $0.exportAlertUp == true && $0.exportAlertsShown == 1
        }
        skip.tap()
        try answerSecondQuestion(app, "Export the Rest")
        // The alert shown a second time (not the first one still closing).
        _ = try waitFor(app, "asked again") { $0.exportReconfirm == 1 && $0.exportAlertsShown == 2 && $0.exportAlertUp == true }
        skip = app.alerts.buttons["Keep the one there"]
        XCTAssertTrue(skip.waitForExistence(timeout: 5), "the second alert is on screen")
        XCTAssertTrue(app.alerts.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "score changes not saved")).firstMatch.exists)
        screenshot(app, "export-asked-again")
        skip.tap()
        try answerSecondQuestion(app, "Export the Rest")
        let s = try waitFor(app, "export done") { $0.exportState == "done" }
        XCTAssertEqual(s.exportReconfirm, 1)
        XCTAssertEqual(s.exportCopied, 12)
        XCTAssertNil(s.exportFailure)
    }

    @MainActor
    func testReplaceGoesOverTheDifferentFile() throws {
        let app = try openExport(fixture(target: "existing"))
        _ = try waitFor(app, "folder read") { $0.exportDiffering == 1 && $0.exportFiles == 14 }
        element(app, "export.start").tap()
        let replace = app.alerts.buttons["Update 1 .xmp file"]
        XCTAssertTrue(replace.waitForExistence(timeout: 5))
        replace.tap()
        let asked = try answerSecondQuestion(app, "Update")
        XCTAssertTrue(asked.contains("12 new files are copied too.") && asked.contains("DSC00001: couldn’t be compared"), asked)
        let s = try waitFor(app, "export done") { $0.exportState == "done" }
        XCTAssertEqual(s.exportCopied, 13, "14 less the identical DSC00001.HIF")
        XCTAssertEqual(s.exportReplaced, 1)
        XCTAssertEqual(s.exportKept, 0)
        XCTAssertNil(s.exportFailure)
    }

    @MainActor
    func testAddsToPhotosSkipsThemNextTimeUnlessAskedAgain() throws {
        let app = try openExport(fixture(target: "none") + ["-PhotoXPhotosFake", "YES"])
        app.buttons["Photos"].firstMatch.tap()
        var s = try waitFor(app, "to Photos") { $0.exportDestination == "photos" && $0.exportPhotosToAdd == 6 }
        XCTAssertNil(s.exportBlocked)
        let start = element(app, "export.start")
        XCTAssertTrue(start.label.contains("Add 6 photos to Photos"), start.label)
        XCTAssertEqual(element(app, "export.libraryOnly").value as? String, "chosen")
        screenshot(app, "export-photos")
        start.tap()
        s = try waitFor(app, "added") { $0.exportState == "done" }
        XCTAssertEqual(s.exportAdded, 6)
        XCTAssertEqual(s.photosFakeAdded, 6)
        XCTAssertNil(s.exportFailure)
        XCTAssertTrue(element(app, "export.result").label.contains("6 photos added"))
        element(app, "export.done").tap()
        _ = try waitFor(app, "back to the grid") { $0.exportPhotos == nil }

        // Again: PhotoX's record says they're all there.
        element(app, "grid.export").tap()
        app.buttons["Photos"].firstMatch.tap()
        s = try waitFor(app, "all there") { $0.exportDestination == "photos" && $0.exportAlreadyInPhotos == 6 }
        XCTAssertEqual(s.exportPhotosToAdd, 0)
        XCTAssertEqual(s.exportBlocked, "They’re all in Photos already.")
        XCTAssertTrue(element(app, "export.alreadyInPhotos").waitForExistence(timeout: 5))
        XCTAssertEqual(s.exportSentBefore, 6)

        // Deleted in Photos since: the user adds them again.
        let again = app.switches["export.addAgain"].firstMatch
        XCTAssertTrue(again.waitForExistence(timeout: 5))
        XCTAssertTrue(again.label.contains("Add the 6 sent before again"), again.label)
        again.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        s = try waitFor(app, "add again on") { $0.exportAddAgain == true && $0.exportPhotosToAdd == 6 }
        XCTAssertNil(s.exportBlocked)
        XCTAssertEqual(s.exportAlreadyInPhotos, 0)
        screenshot(app, "export-photos-add-again")
        element(app, "export.start").tap()
        s = try waitFor(app, "added again") { $0.exportState == "done" }
        XCTAssertEqual(s.exportAdded, 6)
        XCTAssertEqual(s.photosFakeAdded, 12)
        XCTAssertNil(s.exportFailure)
    }

    @MainActor
    func testAddsIntoAChosenAlbum() throws {
        let app = try openExport(fixture(target: "none") + ["-PhotoXPhotosFake", "YES"])
        app.buttons["Photos"].firstMatch.tap()
        _ = try waitFor(app, "to Photos") { $0.exportDestination == "photos" }
        element(app, "export.album").tap()
        let birds = element(app, "album.row.Birds")
        XCTAssertTrue(birds.waitForExistence(timeout: 5))
        XCTAssertTrue(element(app, "album.new").exists)
        screenshot(app, "export-album-list")
        birds.tap()
        var s = try waitFor(app, "album chosen") { $0.exportAlbum == "Birds" && $0.exportBlocked == nil }
        XCTAssertTrue(element(app, "export.start").label.contains("to Birds"), element(app, "export.start").label)
        element(app, "export.start").tap()
        s = try waitFor(app, "added") { $0.exportState == "done" }
        XCTAssertEqual(s.exportAdded, 6)
        XCTAssertTrue(element(app, "export.result").label.contains("Nature › Birds"), element(app, "export.result").label)
    }

    @MainActor
    func testRefusesTheShootsOwnFolder() throws {
        let app = try openExport(fixture(target: "source"))
        let s = try waitFor(app, "same folder found") { $0.exportSameFolder == true && $0.exportScanning == false }
        XCTAssertEqual(s.exportBlocked, "Choose another folder.")
        XCTAssertTrue(element(app, "export.sameFolder").waitForExistence(timeout: 5))
        XCTAssertFalse(element(app, "export.start").isEnabled)
        screenshot(app, "export-same-folder")
    }

    @MainActor
    func testExportsOnlyWhatTheFilterShowsAndSaysWhatsMissing() throws {
        // 24 dated JPGs (no ARW), mixed scores; only 5★ shown: 1, 7, 13, 19.
        let app = try openExport(["-PhotoXUITest", "YES", "-PhotoXFixture", "synthetic:24", "-PhotoXFixtureDated", "YES",
                                  "-PhotoXFixtureScores", "mixed", "-PhotoXFilter", "5"])
        let s = try waitFor(app, "four photos") { $0.exportPhotos == 4 && $0.exportFiles != nil }
        XCTAssertEqual(s.exportFiles, 8, "4 JPG + 4 sidecars")
        XCTAssertTrue(element(app, "export.filter").label.contains("5"), element(app, "export.filter").label)
        let missing = element(app, "export.missing")
        XCTAssertTrue(missing.waitForExistence(timeout: 5))
        XCTAssertTrue(missing.label.contains("4 missing RAW"), missing.label)
        missing.tap()
        XCTAssertTrue(element(app, "export.missing.details").waitForExistence(timeout: 5))
        XCTAssertEqual(try snapshot(app).exportBlocked, "Choose a folder first.")
        XCTAssertFalse(element(app, "export.start").isEnabled)
        screenshot(app, "export-filtered")
    }
}
