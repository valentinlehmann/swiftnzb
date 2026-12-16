import XCTest

final class StoreLandscapeTests: XCTestCase {
    @MainActor
    func testStore() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let path = environment["STORE_OUT"] else {
            throw XCTSkip("Run through the store screenshot workflow")
        }
        let locale = try XCTUnwrap(environment["STORE_LOCALE"])
        let language = String(locale.prefix(2))
        let device = XCUIDevice.shared
        // Xcode 27.2 boots the Duo with its default display. Newer SDKs can set the angle.
        #if HAS_XCUI_HINGE
        if environment["STORE_DEVICE"] == "duo" {
            let hinge = try XCTUnwrap(device.hinge)
            hinge.angle = .pi
        }
        #endif
        let app = XCUIApplication()
        device.orientation = .landscapeRight
        for scene in ["01-downloads", "02-import", "03-settings"] {
            app.launchArguments = ["-startSection", "wide-" + scene.dropFirst(3), "-demoJobs", "YES",
                                   "-AppleLocale", locale.replacingOccurrences(of: "-", with: "_"),
                                   "-AppleLanguages", "(\(language))"]
            app.launch()
            device.orientation = .landscapeRight
            sleep(4)
            var shot = XCUIScreen.main.screenshot()
            if shot.image.size.width < shot.image.size.height {
                device.orientation = .portrait
                sleep(3)
                shot = XCUIScreen.main.screenshot()
            }
            try shot.pngRepresentation.write(to: URL(fileURLWithPath: path + "/" + scene + ".png"))
            app.terminate()
        }
    }
}
