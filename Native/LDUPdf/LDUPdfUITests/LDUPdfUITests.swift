import XCTest

final class LDUPdfUITests: XCTestCase {
    @MainActor
    func testQualificationStatusIsHonest() {
        let app = XCUIApplication()
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        defer { app.terminate() }

        XCTAssertTrue(app.staticTexts["reader.title"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.staticTexts["reader.title"].value as? String, "LDUPdf Reader")
        XCTAssertTrue(app.staticTexts["reader.availability"].exists)
        XCTAssertFalse(app.buttons["Apply Redactions"].exists)
        XCTAssertFalse(app.buttons["Edit PDF"].exists)
    }
}
