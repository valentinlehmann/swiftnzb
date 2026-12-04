//
//  StateMatrixUITests.swift
//  SwiftNZBUITests
//
//  Queue state combinations nobody had tried: pause/resume/cancel one job from its screen or a row
//  swipe, mixed with Pause All / Resume All, reorder, import and relaunch. Each test starts from an
//  empty queue and a fresh launch (the Pause All hold lives in memory), so they run in any order.
//

import XCTest

final class StateMatrixUITests: XCTestCase {
    private let app = XCUIApplication()
    private var env: [String: String] { ProcessInfo.processInfo.environment }

    override func setUp() {
        continueAfterFailure = false
        if app.state != .runningForeground { app.launch() }
        // This class sorts before SwiftNZBUITests, so it may be first to meet the welcome state.
        if app.staticTexts["Welcome to SwiftNZB"].waitForExistence(timeout: 3) { addServer() }
        closeSettings()
        backToDownloads()
        drainQueue()
        relaunch()   // clears an in-memory Pause All left by the drain or the last test
    }

    // MARK: - Scenarios

    /// Pause All, pause then Resume one queued row: that job runs, and the rest stay held. (Under
    /// Pause All a queued row offers only Pause, so it has to be paused before it can be resumed.)
    func testAPauseAllThenResumeOneStartsThatOne() {
        importNZB("slow"); importNZB("multi"); importNZB("small")
        tap(app.buttons["Pause All"])
        XCTAssertTrue(row("slow", "Paused").waitForExistence(timeout: 15))
        XCTAssertTrue(row("small", "Queued").exists)
        swipe("small", "Pause")
        XCTAssertTrue(row("small", "Paused").waitForExistence(timeout: 5))
        swipe("small", "Resume")
        // small is the one that runs: its queue row goes, multi's stays Queued behind the hold.
        XCTAssertTrue(queueRow("small").waitForNonExistence(timeout: 30), "resumed small never ran")
        XCTAssertTrue(row("multi", "Queued").exists, "resuming small lifted the hold on multi")
        XCTAssertTrue(app.buttons["Resume All"].waitForExistence(timeout: 10))
    }

    /// Pause All, resume the paused job from its screen, Pause All again, pause a queued job by
    /// swipe, then Resume All: everything runs again and the toolbar follows each step.
    func testBMixSinglePauseWithPauseAll() {
        importNZB("slow"); importNZB("multi"); importNZB("small")
        tap(app.buttons["Pause All"])
        XCTAssertTrue(row("slow", "Paused").waitForExistence(timeout: 15))
        tap(queueRow("slow"))
        tap(app.buttons["Resume"])
        XCTAssertTrue(app.buttons["Pause"].waitForExistence(timeout: 15))
        backToDownloads()
        XCTAssertTrue(row("slow", "Downloading").waitForExistence(timeout: 15))
        XCTAssertTrue(app.buttons["Pause All"].waitForExistence(timeout: 5), "one job runs: toolbar should offer Pause All")
        tap(app.buttons["Pause All"])
        XCTAssertTrue(app.buttons["Resume All"].waitForExistence(timeout: 10))
        XCTAssertTrue(row("slow", "Paused").waitForExistence(timeout: 15))
        swipe("multi", "Pause")
        XCTAssertTrue(row("multi", "Paused").waitForExistence(timeout: 5))
        tap(app.buttons["Resume All"])
        XCTAssertTrue(row("slow", "Downloading").waitForExistence(timeout: 15))
        XCTAssertTrue(row("multi", "Queued").waitForExistence(timeout: 5), "Resume All should requeue multi")
        XCTAssertTrue(app.buttons["Pause All"].exists)
    }

    /// Cancel the running job while the others were paused one by one: nothing else starts, and
    /// the toolbar offers Resume All, which runs them.
    func testCCancelRunningWhileOthersPaused() {
        importNZB("slow"); importNZB("multi"); importNZB("small")
        XCTAssertTrue(row("slow", "Downloading").waitForExistence(timeout: 15))
        swipe("multi", "Pause")
        swipe("small", "Pause")
        XCTAssertTrue(row("multi", "Paused").waitForExistence(timeout: 5))
        XCTAssertTrue(row("small", "Paused").waitForExistence(timeout: 5))
        tap(queueRow("slow"))
        cancelOpenJob()
        backToDownloads()
        sleep(3)
        XCTAssertTrue(row("multi", "Paused").exists)
        XCTAssertTrue(row("small", "Paused").exists)
        XCTAssertTrue(app.buttons["Resume All"].exists, "only paused jobs left: toolbar should offer Resume All")
        tap(app.buttons["Resume All"])
        XCTAssertTrue(finishedRow("multi").waitForExistence(timeout: 30))
        XCTAssertTrue(finishedRow("small").waitForExistence(timeout: 30))
    }

    /// Reorder while the queue is paused, then Resume All: the job moved to the top runs first.
    func testDReorderWhilePausedRunsTopFirst() {
        importNZB("slow"); importNZB("multi"); importNZB("small")
        tap(app.buttons["Pause All"])
        XCTAssertTrue(row("slow", "Paused").waitForExistence(timeout: 15))
        tap(app.buttons["Reorder"])
        let handles = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Reorder'"))
        XCTAssertTrue(handles.firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(handles.count, 3)
        let last = handles.allElementsBoundByIndex.last!
        let target = handles.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: -0.3))
        last.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 1, thenDragTo: target, withVelocity: .slow, thenHoldForDuration: 0.5)
        tap(app.buttons["Done"])
        let order = app.buttons.matching(queuePredicate).allElementsBoundByIndex.map { $0.label.components(separatedBy: ", ")[0] }
        XCTAssertEqual(order, ["small", "slow", "multi"])
        tap(app.buttons["Resume All"])
        XCTAssertTrue(finishedRow("small").waitForExistence(timeout: 30))
        XCTAssertTrue(row("slow", "Downloading").waitForExistence(timeout: 15))
        XCTAssertTrue(row("multi", "Queued").exists)
    }

    /// A job paused on its own screen stays paused across a relaunch, and Resume All runs it.
    func testGRelaunchWithPausedJob() {
        importNZB("slow")
        tap(queueRow("slow"))
        tap(app.buttons["Pause"])
        XCTAssertTrue(app.staticTexts["Paused"].waitForExistence(timeout: 15))
        backToDownloads()
        relaunch()
        XCTAssertTrue(row("slow", "Paused").waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Resume All"].exists)
        tap(app.buttons["Resume All"])
        XCTAssertTrue(row("slow", "Downloading").waitForExistence(timeout: 15))
    }

    /// A queue held by Pause All is still held after a relaunch.
    func testHRelaunchWithPausedQueue() {
        importNZB("slow"); importNZB("multi")
        tap(app.buttons["Pause All"])
        XCTAssertTrue(row("slow", "Paused").waitForExistence(timeout: 15))
        XCTAssertTrue(row("multi", "Queued").exists)
        relaunch()
        XCTAssertTrue(app.buttons["Settings"].firstMatch.waitForExistence(timeout: 10))
        sleep(5)
        // Its own queue row, not any finished "multi" an earlier test left behind.
        XCTAssertTrue(row("multi", "Queued").exists, "Pause All was lifted by the relaunch: multi started")
        XCTAssertTrue(app.buttons["Resume All"].exists)
    }

    /// Pause All and Resume All in quick succession, while the running job is still winding down:
    /// it ends up downloading.
    func testIResumeAllWhileWindingDown() {
        importNZB("slow")
        XCTAssertTrue(row("slow", "Downloading").waitForExistence(timeout: 15))
        app.buttons["Pause All"].tap()
        XCTAssertTrue(app.buttons["Resume All"].waitForExistence(timeout: 2))
        app.buttons["Resume All"].tap()
        sleep(4)
        XCTAssertTrue(row("slow", "Downloading").waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Pause All"].exists)
    }

    /// Pause the running job by swiping its row: the next job runs, then Resume on the same swipe.
    func testJSwipePauseRunningThenSwipeResume() {
        importNZB("slow"); importNZB("multi")
        XCTAssertTrue(row("slow", "Downloading").waitForExistence(timeout: 15))
        swipe("slow", "Pause")
        XCTAssertTrue(row("slow", "Paused").waitForExistence(timeout: 15))
        XCTAssertTrue(finishedRow("multi").waitForExistence(timeout: 30), "the next job should run")
        XCTAssertTrue(app.buttons["Resume All"].waitForExistence(timeout: 5))
        swipe("slow", "Resume")
        XCTAssertTrue(row("slow", "Downloading").waitForExistence(timeout: 15))
        XCTAssertTrue(app.buttons["Pause All"].exists)
    }

    /// Delete a finished job while another downloads, and open Settings mid-download: the running
    /// job and the toolbar are untouched.
    func testKDeleteFinishedAndSettingsWhileRunning() {
        // A name no other test here imports: Finished previews the five newest, so deleting one
        // "small" could pull an older "small" into view and leave the count unchanged.
        importNZB("album")
        XCTAssertTrue(finishedRow("album").waitForExistence(timeout: 30))
        let albums = app.buttons.matching(finishedPredicate("album"))
        let count = albums.count
        importNZB("slow")
        XCTAssertTrue(row("slow", "Downloading").waitForExistence(timeout: 15))
        finishedRow("album").swipeLeft()
        tap(app.buttons["Delete"])
        // The row animates out; count once it has gone.
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "count == %d", count - 1), object: albums)
        XCTAssertEqual(XCTWaiter.wait(for: [gone], timeout: 5), .completed, "\(albums.count) finished rows, expected \(count - 1)")
        XCTAssertTrue(row("slow", "Downloading").exists)
        tap(app.buttons["Settings"].firstMatch)
        closeSettings()
        tap(app.buttons["Pause All"])
        XCTAssertTrue(row("slow", "Paused").waitForExistence(timeout: 15))
        XCTAssertTrue(app.buttons["Resume All"].exists)
    }

    // MARK: - Helpers

    private let queuePredicate = NSPredicate(format: "label MATCHES %@",
        "^[^,]+, (Queued|Paused|Downloading|Verifying|Repairing|Extracting),.*")

    private func queueRow(_ name: String) -> XCUIElement {
        app.buttons.matching(queuePredicate).matching(NSPredicate(format: "label BEGINSWITH %@", "\(name), ")).firstMatch
    }

    private func row(_ name: String, _ status: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "\(name), \(status),")).firstMatch
    }

    private func finishedPredicate(_ name: String) -> NSPredicate {
        NSPredicate(format: "label BEGINSWITH %@ AND label CONTAINS ' file'", "\(name), ")
    }

    private func finishedRow(_ name: String) -> XCUIElement { app.buttons.matching(finishedPredicate(name)).firstMatch }

    /// A row's trailing swipe action: Pause, Resume or Cancel.
    private func swipe(_ name: String, _ action: String) {
        let element = queueRow(name)
        XCTAssertTrue(element.waitForExistence(timeout: 10), "no queue row \(name)")
        // A row at the bottom edge does not swipe open: bring it up first.
        if element.frame.maxY > app.windows.firstMatch.frame.maxY - 100 { app.swipeUp() }
        element.swipeLeft()
        tap(app.buttons[action], timeout: 5)
    }

    private func relaunch() {
        app.terminate()
        app.launch()
        XCTAssertTrue(app.buttons["Settings"].firstMatch.waitForExistence(timeout: 15))
    }

    /// Cancels every job still in the queue (after holding it, so no row changes under a tap).
    private func drainQueue() {
        let rows = app.buttons.matching(queuePredicate)
        for _ in 0..<8 {
            guard rows.firstMatch.waitForExistence(timeout: 2) else { return }
            if app.buttons["Pause All"].exists { app.buttons["Pause All"].tap(); sleep(3) }
            rows.firstMatch.tap()
            if app.buttons["Cancel Download"].waitForExistence(timeout: 5) {
                app.buttons["Cancel Download"].tap()
                let confirm = app.sheets.buttons["Cancel Download"]
                if confirm.waitForExistence(timeout: 5) { confirm.tap() }
                _ = app.staticTexts["Cancelled"].waitForExistence(timeout: 10)
            }
            backToDownloads()
        }
    }

    private func addServer() {
        tap(app.buttons["Add Server"])
        type("Name", "Fake")
        type("Host", "127.0.0.1")
        tap(app.switches["Use SSL"].switches.firstMatch)
        type("Port", env["FAKE_NNTP_PORT"] ?? "1119", replacing: true)
        type("Max Connections", "4", replacing: true)
        type("Username", "test")
        type("Password", "test\n", secure: true)
        tap(app.buttons["Save"])
        XCTAssertTrue(app.buttons["Save"].waitForNonExistence(timeout: 20))
    }

    private func backToDownloads() {
        let back = app.buttons.matching(identifier: "BackButton").firstMatch
        for _ in 0..<4 where !app.buttons["Settings"].firstMatch.waitForExistence(timeout: 1) && back.exists { tap(back) }
        XCTAssertTrue(app.buttons["Settings"].firstMatch.waitForExistence(timeout: 5))
    }

    private func closeSettings() {
        let close = app.buttons["Close"]
        guard close.waitForExistence(timeout: 1) else { return }
        tap(close)
        XCTAssertTrue(close.waitForNonExistence(timeout: 5))
    }

    /// Opens a fixture NZB the way Files would and confirms the add sheet. A long run spends the free
    /// tier's 10 downloads; when the import meets the paywall instead, the free count is reset from
    /// the DEBUG Entitlement screen and the import tried again.
    private func importNZB(_ name: String) {
        let dir = env["FIXTURES"] ?? "/tmp/swiftnzb-uitest"
        let url = URL(fileURLWithPath: "\(dir)/\(name).nzb")
        app.open(url)
        if !app.buttons["Add"].waitForExistence(timeout: 5) {
            if app.buttons["Close"].exists { app.buttons["Close"].tap() }   // the limit-reached paywall
            app.buttons["Settings"].firstMatch.tap()
            app.buttons.matching(NSPredicate(format: "label CONTAINS 'Entitlement'")).firstMatch.tap()
            XCTAssertTrue(app.buttons["Reset Free Downloads"].waitForExistence(timeout: 5))
            app.buttons["Reset Free Downloads"].tap()
            app.buttons.matching(identifier: "BackButton").firstMatch.tap()   // Close sits on the Settings list
            XCTAssertTrue(app.buttons["Close"].waitForExistence(timeout: 5))
            app.buttons["Close"].tap()
            app.open(url)
        }
        tap(app.buttons["Add"])
        XCTAssertTrue(app.buttons["Add"].waitForNonExistence(timeout: 5))
    }

    private func cancelOpenJob() {
        tap(app.buttons["Cancel Download"])
        tap(app.sheets.buttons["Cancel Download"])
        XCTAssertTrue(app.staticTexts["Cancelled"].waitForExistence(timeout: 10))
    }

    private func tap(_ element: XCUIElement, timeout: TimeInterval = 10) {
        XCTAssertTrue(element.waitForExistence(timeout: timeout), "\(element)")
        let hittable = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isHittable == true"), object: element)
        _ = XCTWaiter.wait(for: [hittable], timeout: 2)
        element.tap()
    }

    private func type(_ field: String, _ text: String, secure: Bool = false, replacing: Bool = false) {
        let element = secure ? app.secureTextFields[field] : app.textFields[field]
        tap(element)
        if element.value(forKey: "hasKeyboardFocus") as? Bool == false { element.tap() }
        if replacing { element.typeKey("a", modifierFlags: .command) }
        element.typeText(text)
    }
}
