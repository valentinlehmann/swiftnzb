//
//  UITestCase.swift
//  SwiftNZBUITests
//
//  Steps both test classes share. It declares no tests, so XCTest runs none for it.
//

import XCTest

class UITestCase: XCTestCase {
    let app = XCUIApplication()
    /// Taps since the current measured task began (SwiftNZBUITests' `task`).
    var taps = 0

    var env: [String: String] { ProcessInfo.processInfo.environment }

    /// Fills the Add Server form for scripts/fake_nntp.py and saves it.
    func addServer(beforeSave: () -> Void = {}) {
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
        beforeSave()
        tap(app.buttons["Save"])
        // Downloads is there behind the sheet too; the sheet closing is what says it saved.
        XCTAssertTrue(app.buttons["Save"].waitForNonExistence(timeout: 20))
    }

    /// Back to the Downloads list. A tap that lands while the toolbar is still changing (after Done,
    /// or a push) is dropped, so it retries until the Settings gear is there.
    func backToDownloads() {
        let settings = app.buttons["Settings"].firstMatch
        let back = app.buttons.matching(identifier: "BackButton").firstMatch
        for _ in 0..<4 {
            if settings.exists { break }
            if back.exists { tap(back) }
            _ = settings.waitForExistence(timeout: 1)
        }
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
    }

    /// Back to Downloads: closes the Settings sheet if it is up.
    func closeSettings() {
        let close = app.buttons["Close"]
        guard close.waitForExistence(timeout: 1) else { return }
        tap(close)
        XCTAssertTrue(close.waitForNonExistence(timeout: 5))
    }

    /// Opens a fixture NZB the way Files would and confirms the add sheet. A long run spends the free
    /// tier's 10 downloads; when the import meets the paywall instead, the free count is reset from
    /// the DEBUG Entitlement screen and the import tried again.
    func importNZB(_ name: String) {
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

    /// SwiftUI folds a row's texts into one button label ("small, Queued, …"). A queue row is found
    /// by its leading name — exactly, so "small" does not also match "small-2" — and a status.
    private let queuePredicate = NSPredicate(format: "label MATCHES %@",
        "^[^,]+, (Queued|Paused|Downloading|Verifying|Repairing|Extracting),.*")

    func queueRow(_ name: String) -> XCUIElement {
        app.buttons.matching(queuePredicate).matching(NSPredicate(format: "label BEGINSWITH %@", "\(name), ")).firstMatch
    }

    var queueRows: XCUIElementQuery { app.buttons.matching(queuePredicate) }

    /// A finished or failed row reads "small, 1 file, · …"; a queue row has no file count.
    func finishedPredicate(_ name: String) -> NSPredicate {
        NSPredicate(format: "label BEGINSWITH %@ AND label CONTAINS ' file'", "\(name), ")
    }

    func finishedRow(_ name: String) -> XCUIElement { app.buttons.matching(finishedPredicate(name)).firstMatch }

    /// Cancel Download on the job screen, then the same-named button in the confirmation dialog
    /// (presented as a sheet, or as a popover holding one).
    func cancelOpenJob() {
        tap(app.buttons["Cancel Download"])
        tap(app.sheets.buttons["Cancel Download"])
        XCTAssertTrue(app.staticTexts["Cancelled"].waitForExistence(timeout: 10))
    }

    /// Also gives an element that is not hittable yet a moment: a tap that lands while a sheet is
    /// still dismissing or a push is still animating is silently dropped. Not a hard requirement,
    /// because a field under the keyboard is never hittable until tap() scrolls it into view. Asked
    /// first, because the expectation never fulfils early: it cost every tap its full 2 s. Existence
    /// likewise: `waitForExistence` first looks after a second, even for an element already there.
    func tap(_ element: XCUIElement, timeout: TimeInterval = 10) {
        XCTAssertTrue(element.exists || element.waitForExistence(timeout: timeout), "\(element)")
        if !element.isHittable {
            let hittable = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isHittable == true"), object: element)
            _ = XCTWaiter.wait(for: [hittable], timeout: 2)
        }
        element.tap()
        taps += 1
    }

    func type(_ field: String, _ text: String, secure: Bool = false, replacing: Bool = false) {
        let element = secure ? app.secureTextFields[field] : app.textFields[field]
        tap(element)
        // In an iPad form sheet the tap that scrolls a field into view does not focus it.
        if element.value(forKey: "hasKeyboardFocus") as? Bool == false { element.tap() }
        // Select All, so the text replaces the value wherever the tap left the caret: in a right-aligned
        // field that is often before the value, where deleting backwards removes nothing ("420").
        if replacing { element.typeKey("a", modifierFlags: .command) }
        element.typeText(text)
    }
}
