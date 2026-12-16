import XCTest

final class StoreLandscapeTests: XCTestCase {
    @MainActor
    func testStore() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let path = environment["STORE_OUT"] else {
            throw XCTSkip("Run through the store screenshot workflow")
        }
        let device = XCUIDevice.shared
        if environment["STORE_DEVICE"] == "duo" {
            let hinge = try XCTUnwrap(device.hinge)
            hinge.angle = .pi
        }
        let app = XCUIApplication()
        device.orientation = .landscapeRight
        for scene in ["01-downloads", "02-import", "03-settings"] {
            app.launchArguments = ["-startSection", "wide-" + scene.dropFirst(3), "-demoJobs", "YES",
                                   "-AppleLocale", "en_US", "-AppleLanguages", "(en)"]
            app.launch()
            device.orientation = .landscapeRight
            sleep(4)
            let shot = XCUIScreen.main.screenshot()
            try shot.pngRepresentation.write(to: URL(fileURLWithPath: path + "/" + scene + ".png"))
            app.terminate()
        }
    }
}
