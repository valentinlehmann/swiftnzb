//
//  SwiftNZBUITests.swift
//  SwiftNZBUITests
//
//  End-to-end user tasks against scripts/fake_nntp.py, run by scripts/ui_tests.py. That script
//  starts the server, resets the simulator (so the free tier starts at ten) and passes
//  FAKE_NNTP_PORT, FIXTURES and ARTIFACTS through TEST_RUNNER_ environment variables.
//
//  Every task records how many taps it took and how long into ARTIFACTS/metrics-<device>.jsonl — the numbers
//  a layout change has to beat — and `snapshot` saves the screens a layout change would alter as
//  ARTIFACTS/<device>/<name>.png, so a run on main and one on a branch give before/after pairs.
//

import XCTest

final class SwiftNZBUITests: UITestCase {
    override func setUp() {
        continueAfterFailure = false
        // One launch for the whole run: relaunching per test cost seconds and tested nothing extra.
        let launching = app.state != .runningForeground
        if launching { app.launch() }
        // The tests build on each other and run in name order; this only makes sure
        // a server exists whichever one runs first.
        // The welcome state, not just any "Add Server": Settings › Servers has one too. Only a
        // fresh launch can still be on its way there; otherwise the screen is settled.
        let welcome = app.staticTexts["Welcome to SwiftNZB"]
        if launching ? welcome.waitForExistence(timeout: 3) : welcome.exists { onboard() }
        closeSettings()
        // On a compact screen the previous test may have left a job pushed over the list.
        let back = app.buttons.matching(identifier: "BackButton").firstMatch
        if !app.buttons["Settings"].firstMatch.exists, back.exists { tap(back) }
        XCTAssertTrue(app.buttons["Settings"].firstMatch.waitForExistence(timeout: 10))
    }

    // MARK: - Tasks

    /// Runs first (alphabetical order), so the onboarding setUp walks through is its own result.
    func test1AddServer() {
        snapshot("queue-empty")
    }

    func test2DownloadCompletes() {
        task("download and open it") {
            importNZB("small")
            tap(finishedRow("small"), timeout: 30)
            XCTAssertTrue(app.staticTexts["Finished"].waitForExistence(timeout: 10))
        }
        snapshot("finished-download")
    }

    func test3PauseResumeCancel() {
        task("pause, resume and cancel a download") {
            importNZB("slow")
            tap(jobRow("slow"))
            XCTAssertTrue(app.buttons["Pause"].waitForExistence(timeout: 10))
            snapshot("running-download")
            tap(app.buttons["Pause"])
            XCTAssertTrue(app.staticTexts["Paused"].waitForExistence(timeout: 10))
            tap(app.buttons["Resume"])
            XCTAssertTrue(app.buttons["Pause"].waitForExistence(timeout: 15))
            cancelOpenJob()
        }
    }

    func test4ReorderQueue() {
        importNZB("slow")
        importNZB("multi")
        importNZB("small")   // a different name, so a reorder is visible in the row labels
        tap(app.buttons["Pause All"])
        XCTAssertTrue(app.buttons["Resume All"].waitForExistence(timeout: 10))
        let queued = { self.app.buttons.matching(NSPredicate(format: "label CONTAINS ', Queued,'"))
            .allElementsBoundByIndex.map(\.label) }
        // The toolbar flips before the running job has wound down; until it has, its download
        // card pushes the last queued row off iPhone Duo's outer display.
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS ', Paused,'")).firstMatch
            .waitForExistence(timeout: 10))
        let before = queued()
        XCTAssertEqual(before.count, 2)
        task("move a queued download up") {
            tap(app.buttons["Reorder"])
            let handles = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Reorder'"))
            XCTAssertTrue(handles.firstMatch.waitForExistence(timeout: 5))
            snapshot("queue-reorder")
            let last = handles.allElementsBoundByIndex.last!
            // On iPhone Duo's short outer display the last row sits below the fold.
            if !last.isHittable { app.swipeUp() }
            // Just above the first queued row's handle (the paused job above it has one too), so the
            // drop lands before that row rather than on its ambiguous middle.
            let target = app.buttons["Reorder \(before.first!)"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: -0.3))
            // Slow, with a hold before release, so the list has settled on the new slot.
            last.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                .press(forDuration: 1, thenDragTo: target, withVelocity: .slow, thenHoldForDuration: 0.5)
            taps += 1
            tap(app.buttons["Done"])
        }
        XCTAssertEqual(queued(), [before.last!] + before.dropLast())
        cancelQueue()
    }

    func test5DeleteFromHistory() {
        closeSettings()
        sleep(1)   // let the row the last test opened finish fading its highlight
        snapshot("downloads")
        let smalls = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'small, '"))
        let count = smalls.count   // test2 and test4 each finished one
        task("delete a finished download") {
            finishedRow("small").swipeLeft()
            taps += 1
            tap(app.buttons["Delete"])
        }
        // The deleted row stays in the tree while it animates out.
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "count == %d", count - 1), object: smalls)
        XCTAssertEqual(XCTWaiter.wait(for: [gone], timeout: 5), .completed)
    }

    func test6MissingArticlesAreReported() {
        task("see why a download is damaged") {
            importNZB("missing")
            tap(finishedRow("missing"), timeout: 30)
            let note = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'articles were missing'")).firstMatch
            XCTAssertTrue(note.waitForExistence(timeout: 10))
        }
        snapshot("damaged-download")
    }

    /// An archive that extracts into a folder lists the folder's files, not the folder as one
    /// "Zero kB" file.
    func test7ExtractedFolderShowsItsFiles() {
        importNZB("album")
        tap(finishedRow("album"), timeout: 30)
        XCTAssertTrue(app.staticTexts["Finished"].waitForExistence(timeout: 10))
        snapshot("extracted-folder")   // before the checks, so a regression is on screen too
        XCTAssertTrue(app.staticTexts["01-track.bin"].exists)
        XCTAssertTrue(app.staticTexts["02-track.bin"].exists)
    }

    /// An NZB titled ".." used to make its folder "complete/..", which is Documents itself: the
    /// files landed among the app's own folders and the job listed all of Documents.
    func test7ZDotDotTitleStaysInItsOwnFolder() {
        importNZB("dotdot")
        tap(finishedRow(".."), timeout: 30)
        XCTAssertTrue(app.staticTexts["dotdot.bin"].waitForExistence(timeout: 10))
        let foreign = app.staticTexts.matching(NSPredicate(format: "label ENDSWITH '.nzb' OR label ENDSWITH '.json'"))
        XCTAssertEqual(foreign.count, 0, "the job lists files from outside its own folder")
    }

    /// Deleting the job the detail column shows clears the selection, so the column returns to its
    /// placeholder. Wide screens only: on a compact one the detail is not on screen with the list.
    func test8DeletingTheShownJobClearsTheDetail() throws {
        try XCTSkipUnless(app.windows.firstMatch.frame.width >= 700, "list and detail share the screen only when wide")
        closeSettings()
        tap(jobRow("album"))
        XCTAssertTrue(app.staticTexts["01-track.bin"].waitForExistence(timeout: 10))
        jobRow("album").swipeLeft()
        tap(app.buttons["Delete"])
        sleep(1)
        snapshot("deleted-shown-job")
        XCTAssertTrue(app.staticTexts["No Download Selected"].waitForExistence(timeout: 5))
    }

    /// In the single-folder layout every job's output shares one folder; Extract Again is still
    /// offered there, because it works on the job's own archives only.
    func test9ExtractAgainInTheSharedFolder() {
        setLayout("Single Folder")
        // On a compact screen test8 is skipped, so test7's album is still listed: wait for a second one.
        let albums = app.buttons.matching(finishedPredicate("album"))
        let count = albums.count
        importNZB("album")
        let added = XCTNSPredicateExpectation(predicate: NSPredicate(format: "count > %d", count), object: albums)
        XCTAssertEqual(XCTWaiter.wait(for: [added], timeout: 30), .completed)
        tap(albums.firstMatch)   // newest first
        XCTAssertTrue(app.staticTexts["Finished"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Extract Again"].exists)
        backToDownloads()
        setLayout("Subfolder per Download")   // the tests after this one expect the default layout
        closeSettings()
    }

    /// Not a task: the settings screens a layout change would alter, one snapshot each.
    func testASettingsScreens() {
        tap(app.buttons["Settings"].firstMatch)
        snapshot("settings")
        for (row, name) in [("Servers", "servers"), ("Network", "network"),
                            ("Post-Processing", "post-processing"), ("Files & Storage", "storage"),
                            ("Background & Notifications", "background"), ("SwiftNZB Pro", "pro"), ("About", "about")] {
            tap(button(containing: row))
            sleep(1)
            snapshot("settings-\(name)")
            backToSettingsList()
        }
    }

    func testBFindRestorePurchases() {
        closeSettings()
        task("find Restore Purchases") {
            tap(app.buttons["Settings"].firstMatch)
            tap(button(containing: "SwiftNZB Pro"))
            let restore = app.buttons["Restore Purchases"]
            if !restore.waitForExistence(timeout: 5) || !restore.isHittable { app.swipeUp() }
            XCTAssertTrue(restore.waitForExistence(timeout: 5))
        }
        backToSettingsList()
    }

    func testCLimitSpeed() {
        closeSettings()
        task("limit the download speed") {
            tap(app.buttons["Settings"].firstMatch)
            tap(button(containing: "Network"))
            tap(app.switches["Limit Download Speed"].switches.firstMatch)
            XCTAssertEqual(app.switches["Limit Download Speed"].value as? String, "1")
        }
        tap(app.switches["Limit Download Speed"].switches.firstMatch)
        backToSettingsList()
    }

    /// A tap puts the caret after the value, a typed speed limit survives going back, and leaving a
    /// server with unsaved edits asks first.
    func testCBTypedSettingsStay() {
        tap(app.buttons["Settings"].firstMatch)
        tap(button(containing: "Network"))
        tap(app.switches["Limit Download Speed"].switches.firstMatch)
        let limit = app.textFields["Speed Limit"]
        // The field's leading edge, before the "5": the caret still goes after it.
        XCTAssertTrue(limit.waitForExistence(timeout: 5))
        limit.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.5)).tap()
        limit.typeText("7")
        // On iPad the number pad is a popover, and the first tap outside it only closes it.
        backToSettingsList()
        backToSettingsList()
        tap(button(containing: "Network"))
        XCTAssertEqual(app.textFields["Speed Limit"].value as? String, "57")
        tap(app.switches["Limit Download Speed"].switches.firstMatch)
        backToSettingsList()

        tap(button(containing: "Servers"))
        tap(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Fake'")).firstMatch)
        let port = app.textFields["Port"]
        let saved = port.value as? String ?? ""
        // Left of the right-aligned value, past the row's label.
        port.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.5)).tap()
        port.typeText("9")
        XCTAssertEqual(port.value as? String, saved + "9")
        tap(app.buttons["Cancel"])
        // Again on iPad, where the first tap only closed the number pad's popover.
        if !app.buttons["Discard Changes"].waitForExistence(timeout: 2) { tap(app.buttons["Cancel"]) }
        tap(app.buttons["Discard Changes"])
        tap(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Fake'")).firstMatch)
        XCTAssertEqual(app.textFields["Port"].value as? String, saved)
        backToSettingsList()
        backToSettingsList()
    }

    /// A job paused on its own screen leaves nothing for Pause All to pause, so the toolbar offers
    /// Resume All, and that resumes it (it used to start only queued jobs, so both did nothing).
    func testDBPauseOneThenResumeAll() {
        importNZB("slow")
        let row = queueRow("slow")
        tap(row)
        tap(app.buttons["Pause"])
        XCTAssertTrue(app.staticTexts["Paused"].waitForExistence(timeout: 15))
        backToDownloads()
        XCTAssertTrue(app.buttons["Resume All"].waitForExistence(timeout: 5))
        tap(app.buttons["Resume All"])
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'slow, Downloading'")).firstMatch
            .waitForExistence(timeout: 15))
        tap(app.buttons["Pause All"])
        XCTAssertTrue(app.buttons["Resume All"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS ', Paused,'")).firstMatch
            .waitForExistence(timeout: 15))
        cancelQueue()
    }

    func testDPauseFromSettings() {
        importNZB("slow")
        tap(app.buttons["Settings"].firstMatch)
        task("pause the running download from Settings") {
            closeSettings()
            tap(app.buttons["Pause All"])
            XCTAssertTrue(app.buttons["Resume All"].waitForExistence(timeout: 10))
        }
        cancelQueue()
    }

    /// Search covers the queue too, now that it shares one list with finished jobs.
    func testESearchFiltersTheQueue() {
        importNZB("slow")
        tap(app.buttons["Pause All"])
        let queued = queueRow("slow")
        XCTAssertTrue(queued.waitForExistence(timeout: 10))
        let field = app.searchFields.firstMatch
        // iPhone Duo's outer display folds search into a side-bar button; elsewhere the field may
        // hide until the list is pulled down.
        if !field.waitForExistence(timeout: 2) {
            if app.buttons["Search"].exists { tap(app.buttons["Search"]) } else { app.swipeDown() }
        }
        tap(field)
        field.typeText("nothing-matches")
        let noResults = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'No Results'")).firstMatch
        XCTAssertTrue(noResults.waitForExistence(timeout: 5))
        XCTAssertFalse(queued.exists)
        // An active search can hide the toolbar, Pause All and Settings included: close it. The system
        // labels that button "close", lower case, unlike the Settings sheet's "Close"; where there is
        // none (iPad), clearing the query is enough.
        field.buttons["Clear text"].tap()
        if app.buttons["close"].exists { tap(app.buttons["close"]) }
        cancelQueue()
    }

    /// An NZB opened from Files while Settings is up closes the sheet, or its confirm sheet would
    /// have nowhere to show and the import would silently not happen.
    func testFAnImportClosesSettings() {
        tap(app.buttons["Settings"].firstMatch)
        XCTAssertTrue(app.buttons["Close"].waitForExistence(timeout: 5))
        importNZB("small")   // taps Add on the confirm sheet
        XCTAssertTrue(finishedRow("small").waitForExistence(timeout: 30))
    }

    /// A long Finished section shows its newest rows and a Show All row that opens the rest.
    func testFBShowAllOpensALongSection() {
        for _ in 0..<6 where !app.buttons.matching(NSPredicate(format: "label == 'Show All Finished'")).firstMatch.exists {
            importNZB("small")
            // Pause All shows while the queue holds a job: wait for this one to finish before the next.
            _ = app.buttons["Pause All"].waitForExistence(timeout: 3)
            XCTAssertTrue(app.buttons["Pause All"].waitForNonExistence(timeout: 30))
        }
        snapshot("downloads-long")
        task("see every finished download") {
            openFinished()
        }
        snapshot("finished-all")
        // A row on the page opens its job: pushed over the page on a compact screen, beside it on a
        // wide one.
        tap(finishedRow("small"))
        XCTAssertTrue(app.staticTexts["Finished"].waitForExistence(timeout: 10))
        backToDownloads()
    }

    /// ⌘, pressed while another sheet is up must not leave Settings unable to open afterwards.
    func testFCSettingsShortcutUnderASheet() {
        let dir = env["FIXTURES"] ?? "/tmp/swiftnzb-uitest"
        app.open(URL(fileURLWithPath: "\(dir)/small.nzb"))
        XCTAssertTrue(app.buttons["Add"].waitForExistence(timeout: 10))
        // With the gear off under a sheet, iPadOS hands ⌘, to the system Settings app; come back.
        app.typeKey(",", modifierFlags: .command)
        app.activate()
        tap(app.buttons["Cancel"])
        // A tap while the sheet is still sliding away is dropped.
        XCTAssertTrue(app.buttons["Add"].waitForNonExistence(timeout: 5))
        tap(app.buttons["Settings"].firstMatch)
        XCTAssertTrue(app.buttons["Close"].waitForExistence(timeout: 5))
        closeSettings()
    }

    /// Deleting the last finished job in select mode keeps Done on screen: without it, select mode
    /// could not be left, and Reorder stays hidden while it lasts.
    func testFDeletingEverythingKeepsDone() {
        closeSettings()
        openFinished()
        tap(app.buttons["Select"])
        // In Select mode a row is a selectable cell, no longer a button. Only the Finished rows: on a
        // wide screen the job testFB opened lists its files beside them as cells too.
        let rows = app.cells.containing(NSPredicate(format: "label CONTAINS ' file'"))
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 5), "no rows to select")
        // swiftlint:disable:next empty_count - XCUIElementQuery has no isEmpty
        for _ in 0..<5 where rows.count > 0 {   // a short screen shows only some rows at a time
            rows.allElementsBoundByIndex.filter(\.isHittable).forEach { tap($0) }
            tap(app.buttons["Delete"])
        }
        XCTAssertEqual(rows.count, 0)
        tap(app.buttons["Done"])
        XCTAssertTrue(app.staticTexts["No Finished Downloads"].waitForExistence(timeout: 5))
        backToDownloads()
    }

    /// With the last server gone, Downloads is first run again even with jobs listed: nothing there
    /// works without a server. Runs last; it leaves no server behind.
    func testGDeletingTheServerShowsWelcome() {
        importNZB("small")
        XCTAssertTrue(finishedRow("small").waitForExistence(timeout: 30))
        tap(app.buttons["Settings"].firstMatch)
        tap(button(containing: "Servers"))
        let server = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Fake'")).firstMatch
        XCTAssertTrue(server.waitForExistence(timeout: 5))
        server.swipeLeft()
        tap(app.buttons["Delete"])
        backToSettingsList()
        closeSettings()
        XCTAssertTrue(app.staticTexts["Welcome to SwiftNZB"].waitForExistence(timeout: 5))
        XCTAssertFalse(finishedRow("small").exists)
        app.terminate()
        app.launch()
        XCTAssertTrue(app.staticTexts["Welcome to SwiftNZB"].waitForExistence(timeout: 10), "the deleted server came back after a relaunch")
    }

    // MARK: - Steps

    private func onboard() {
        snapshot("onboarding")
        task("add a server") { addServer { snapshot("add-server") } }
    }

    /// Leaves the Settings sheet on its list, so the next test starts there (on iPhone Duo's outer
    /// display the back button sits in the side bar, not a navigation bar).
    private func backToSettingsList() {
        let list = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Servers, '")).firstMatch
        if !list.isHittable {
            let back = app.buttons.matching(identifier: "BackButton").allElementsBoundByIndex
            // An assertion, not back[0]: an out-of-range index crashes the runner and every later test.
            guard let button = back.first(where: \.isHittable) ?? back.first else { return XCTFail("no back button") }
            tap(button)
        }
    }

    /// Picks an output layout in Settings and leaves the sheet up.
    private func setLayout(_ layout: String) {
        tap(app.buttons["Settings"].firstMatch)
        tap(button(containing: "Files & Storage"))
        tap(button(containing: "Folder Layout"))
        tap(app.buttons[layout])
    }

    /// Pushes every finished download, from the Show All row under Finished.
    private func openFinished() {
        let showAll = app.buttons.matching(NSPredicate(format: "label == 'Show All Finished'")).firstMatch
        XCTAssertTrue(showAll.waitForExistence(timeout: 5))
        if !showAll.isHittable { app.swipeUp() }
        tap(showAll)
        XCTAssertTrue(app.navigationBars["Finished"].waitForExistence(timeout: 5))
    }

    /// SwiftUI folds a row's texts into one button label ("small, Queued, …"), so a row is found by
    /// its leading name — exactly, so "small" does not also match "small-2".
    private func jobRow(_ name: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "\(name), ")).firstMatch
    }

    private func button(containing text: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }

    /// Leaves an empty queue for the next test: the fast jobs finish, the slow one is cancelled.
    private func cancelQueue() {
        // Cancel while still paused: a running row's label changes with every progress tick, and
        // XCTest loses an element whose label changed between finding and tapping it.
        let row = queueRow("slow")   // not a cancelled one
        tap(row)
        if !app.buttons["Cancel Download"].waitForExistence(timeout: 5) { tap(row) }
        cancelOpenJob()
        // Then let the fast jobs behind it finish.
        let back = app.buttons.matching(identifier: "BackButton").firstMatch
        if !app.buttons["Settings"].firstMatch.exists, back.exists { tap(back) }
        if app.buttons["Resume All"].exists { tap(app.buttons["Resume All"]) }
    }

    private var device: String {
        (env["SIMULATOR_DEVICE_NAME"] ?? "device").replacingOccurrences(of: " (UI Tests)", with: "")
    }

    /// Saves the current screen as ARTIFACTS/<device>/<name>.png.
    private func snapshot(_ name: String) {
        guard let dir = env["ARTIFACTS"].map({ "\($0)/\(device)" }) else { return }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "\(dir)/\(name).png"))
    }

    /// Measures one user task: taps and wall-clock seconds.
    private func task(_ name: String, _ body: () -> Void) {
        taps = 0
        let start = Date()
        body()
        let seconds = Date().timeIntervalSince(start)
        guard let dir = env["ARTIFACTS"] else { return }
        let line = #"{"device":"\#(device)","task":"\#(name)","taps":\#(taps),"seconds":\#(String(format: "%.1f", seconds))}"# + "\n"
        // One file per device: parallel runners appending to a shared file could interleave.
        let path = "\(dir)/metrics-\(device).jsonl"
        if !FileManager.default.fileExists(atPath: path) { FileManager.default.createFile(atPath: path, contents: nil) }
        if let handle = FileHandle(forWritingAtPath: path) {
            handle.seekToEndOfFile()
            handle.write(Data(line.utf8))
            try? handle.close()
        }
    }
}
