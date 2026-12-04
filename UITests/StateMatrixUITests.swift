//
//  StateMatrixUITests.swift
//  SwiftNZBUITests
//
//  Queue state combinations nobody had tried: pause/resume/cancel one job from its screen or a row
//  swipe, mixed with Pause All / Resume All, reorder, import and relaunch. Each test starts from an
//  empty queue, so they run in any order.
//

import XCTest

final class StateMatrixUITests: UITestCase {
    override func setUp() {
        continueAfterFailure = false
        let launching = app.state != .runningForeground
        if launching { app.launch() }
        // This class sorts before SwiftNZBUITests, so it may be first to meet the welcome state.
        // Only a fresh launch can still be on its way there; otherwise the screen is settled.
        let welcome = app.staticTexts["Welcome to SwiftNZB"]
        if launching ? welcome.waitForExistence(timeout: 3) : welcome.exists { addServer() }
        closeSettings()
        backToDownloads()
        drainQueue()   // the next import lifts a Pause All the drain leaves on an empty queue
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
        let order = queueRows.allElementsBoundByIndex.map { $0.label.components(separatedBy: ", ")[0] }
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

    /// Under Pause All, resume a job while another (resumed by hand) runs: it starts once the
    /// running one ends. It used to stay Queued, because only the tap itself could start it.
    func testLResumeWhileAnotherRunsUnderHold() {
        importNZB("slow"); importNZB("small")
        tap(app.buttons["Pause All"])
        XCTAssertTrue(row("slow", "Paused").waitForExistence(timeout: 15))
        swipe("slow", "Resume")
        XCTAssertTrue(row("slow", "Downloading").waitForExistence(timeout: 15))
        swipe("small", "Pause")
        XCTAssertTrue(row("small", "Paused").waitForExistence(timeout: 5))
        swipe("small", "Resume")
        XCTAssertTrue(row("small", "Queued").waitForExistence(timeout: 5))
        tap(queueRow("slow"))
        cancelOpenJob()
        backToDownloads()
        XCTAssertTrue(finishedRow("small").waitForExistence(timeout: 30), "resumed small never ran")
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

    private func row(_ name: String, _ status: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "\(name), \(status),")).firstMatch
    }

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
        if app.buttons["Pause All"].exists {
            tap(app.buttons["Pause All"])
            // Pause All holds downloads; post-processing is not held and finishes on its own.
            let busy = app.buttons.matching(NSPredicate(format: "label MATCHES %@",
                "^[^,]+, (Downloading|Verifying|Repairing|Extracting),.*")).firstMatch
            XCTAssertTrue(busy.waitForNonExistence(timeout: 30), "the queue never settled")
        }
        // From the row's swipe action, not the job screen: no push and pop per job.
        for _ in 0..<8 {
            let row = queueRows.firstMatch
            guard row.exists else { break }
            let name = row.label.components(separatedBy: ", ")[0]
            swipe(name, "Cancel")
            tap(app.sheets.buttons["Cancel Download"])
            XCTAssertTrue(queueRow(name).waitForNonExistence(timeout: 10), "\(name) stayed in the queue")
        }
        XCTAssertFalse(queueRows.firstMatch.exists, "the queue was not drained")
    }
}
