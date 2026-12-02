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

final class SwiftNZBUITests: XCTestCase {
    private let app = XCUIApplication()
    private var taps = 0

    private var env: [String: String] { ProcessInfo.processInfo.environment }

    override func setUp() {
        continueAfterFailure = false
        // One launch for the whole run: relaunching per test cost seconds and tested nothing extra.
        if app.state != .runningForeground { app.launch() }
        // The tests build on each other and run in name order (test1…test6); this only makes sure
        // a server exists whichever one runs first.
        if app.buttons["Add Server"].waitForExistence(timeout: 3) { addServer() }
        XCTAssertTrue(app.buttons["Queue"].firstMatch.waitForExistence(timeout: 10))
    }

    // MARK: - Tasks

    /// Runs first (alphabetical order), so the onboarding setUp walks through is its own result.
    func test1AddServer() {}

    func test2DownloadCompletes() {
        task("download and open it") {
            importNZB("small")
            tap(button(containing: "Finished, now in Downloads"), timeout: 30)
            XCTAssertTrue(app.staticTexts["Completed"].waitForExistence(timeout: 10))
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
        // Pause after importing: XCUIApplication.open(_:) relaunches the app, and the queue's
        // paused state lives in memory, so a pause made before an import would not survive it.
        tap(app.buttons["Pause All"])
        XCTAssertTrue(app.buttons["Resume All"].waitForExistence(timeout: 10))
        let queued = { self.app.buttons.matching(NSPredicate(format: "label CONTAINS ', Queued,'"))
            .allElementsBoundByIndex.map(\.label) }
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
        tap(app.buttons["Downloads"].firstMatch)
        let smalls = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'small, '"))
        let count = smalls.count   // test2 and test4 each finished one
        task("delete a finished download") {
            tap(app.buttons["Select"])
            tap(jobRow("small"))
            tap(app.buttons["Delete"])
        }
        XCTAssertEqual(smalls.count, count - 1)
    }

    func test6MissingArticlesAreReported() {
        task("see why a download is damaged") {
            importNZB("missing")
            tap(app.buttons["Downloads"].firstMatch, timeout: 30)
            tap(jobRow("missing"), timeout: 30)
            let note = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'articles were missing'")).firstMatch
            XCTAssertTrue(note.waitForExistence(timeout: 10))
        }
        snapshot("damaged-download")
    }

    // MARK: - Steps

    private func addServer() {
        task("add a server") {
            tap(app.buttons["Add Server"])
            type("Name", "Fake")
            type("Host", "127.0.0.1")
            tap(app.switches["Use SSL"].switches.firstMatch)
            // Number pads before the last text field: they have no Return key, and on iPhone Duo's
            // outer display an open keyboard leaves no room for Save. Return in Password closes it.
            type("Port", env["FAKE_NNTP_PORT"] ?? "1119", replacing: true)
            type("Max Connections", "4", replacing: true)
            type("Username", "test")
            type("Password", "test\n", secure: true)
            snapshot("add-server")
            tap(app.buttons["Save"])
            XCTAssertTrue(app.buttons["Queue"].waitForExistence(timeout: 20))
        }
    }

    /// Opens a fixture NZB the way Files would and confirms the import sheet.
    private func importNZB(_ name: String) {
        let dir = env["FIXTURES"] ?? "/tmp/swiftnzb-uitest"
        app.open(URL(fileURLWithPath: "\(dir)/\(name).nzb"))
        tap(app.buttons["Add"])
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
        if app.buttons["Resume All"].exists { tap(app.buttons["Resume All"]) }
        tap(jobRow("slow"))
        cancelOpenJob()
    }

    /// Cancel Download on the job screen, then the same-named button in the confirmation dialog
    /// (presented as a sheet, or as a popover holding one).
    private func cancelOpenJob() {
        tap(app.buttons["Cancel Download"])
        tap(app.sheets.buttons["Cancel Download"])
        XCTAssertTrue(app.staticTexts["Cancelled"].waitForExistence(timeout: 10))
    }

    /// Also gives the element a moment to become hittable: a tap that lands while a sheet is still
    /// dismissing or a push is still animating is silently dropped. Not a hard requirement, because a
    /// field under the keyboard is never hittable until tap() scrolls it into view.
    private func tap(_ element: XCUIElement, timeout: TimeInterval = 10) {
        XCTAssertTrue(element.waitForExistence(timeout: timeout), "\(element)")
        let hittable = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isHittable == true"), object: element)
        _ = XCTWaiter.wait(for: [hittable], timeout: 2)
        element.tap()
        taps += 1
    }

    private func type(_ field: String, _ text: String, secure: Bool = false, replacing: Bool = false) {
        let element = secure ? app.secureTextFields[field] : app.textFields[field]
        tap(element)
        // In an iPad form sheet the tap that scrolls a field into view does not focus it.
        if element.value(forKey: "hasKeyboardFocus") as? Bool == false { element.tap() }
        if replacing, let current = element.value as? String, current != field {
            element.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: current.count))
        }
        element.typeText(text)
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
