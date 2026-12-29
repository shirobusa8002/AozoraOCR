import XCTest

@MainActor
final class AozoraOCRUITests: XCTestCase {
    private func text(_ element: XCUIElement) -> String { (element.value as? String) ?? element.label }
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
    func testReviewNavigationShortcutsMenuAndReasons() {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing-review-fixture"]
        app.launch()
        let selected = app.staticTexts["selected.page.name"]
        XCTAssertTrue(selected.waitForExistence(timeout: 10))
        XCTAssertEqual(text(selected), "ui-test-01.png")
        XCTAssertTrue(text(app.staticTexts["review.count"]).contains("2"))
        let editor = app.textViews.firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        editor.click()
        editor.typeKey(.rightArrow, modifierFlags: [])
        XCTAssertEqual(text(selected), "ui-test-01.png", "通常の矢印キーはページ移動に使わない")
        editor.typeKey(.rightArrow, modifierFlags: [.option, .command])
        let moved = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@ OR label == %@", "ui-test-22.png", "ui-test-22.png"), object: selected)
        XCTAssertEqual(XCTWaiter.wait(for: [moved], timeout: 5), .completed)
        XCTAssertTrue(text(app.staticTexts["review.reason.0"]).contains("柱"))
        XCTAssertTrue(text(app.staticTexts["review.reason.1"]).contains("認識"))
        let screenshot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        screenshot.name = "要確認の理由"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        app.buttons["review.previous"].click()
        XCTAssertEqual(text(selected), "ui-test-01.png")
        editor.typeKey(.leftArrow, modifierFlags: [.option, .command])
        XCTAssertEqual(text(selected), "ui-test-22.png", "先頭から末尾へ折り返す")
        app.menuBars.menuBarItems["校正"].click()
        app.menuItems["次の要確認ページ"].click()
        XCTAssertEqual(text(selected), "ui-test-01.png", "末尾から先頭へ折り返す")
        app.buttons["review.confirm"].click()
        XCTAssertTrue(text(app.staticTexts["review.count"]).contains("1"))
        XCTAssertEqual(text(selected), "ui-test-01.png", "全ページ表示では現在位置に留まる")
    }
    func testConfirmInReviewFilterMovesToNextTarget() {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing-review-fixture"]
        app.launch()
        let selected = app.staticTexts["selected.page.name"]
        XCTAssertTrue(selected.waitForExistence(timeout: 10))
        let filter = app.popUpButtons["page.filter"]
        XCTAssertTrue(filter.waitForExistence(timeout: 5))
        filter.click()
        app.menuItems["要確認"].click()
        app.buttons["review.confirm"].click()
        XCTAssertEqual(text(selected), "ui-test-22.png")
        XCTAssertTrue(text(app.staticTexts["review.count"]).contains("1"))
        XCTAssertFalse(app.buttons["review.next"].isEnabled)
    }

}
