import XCTest

@MainActor
final class AozoraOCRUITests: XCTestCase {
    func testWindowShowsCoreActions() {
        let app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.buttons["画像を追加"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["OCR開始"].exists)
        XCTAssertTrue(app.buttons["書き出し"].exists)
        let screenshot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        screenshot.name = "起動画面"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }
}
