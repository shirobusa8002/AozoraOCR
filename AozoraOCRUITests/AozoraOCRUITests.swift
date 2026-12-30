import XCTest

@MainActor
final class AozoraOCRUITests: XCTestCase {
    private func text(_ element: XCUIElement) -> String { (element.value as? String) ?? element.label }
    func testIllustrationRegistrationEditingPreviewAndRemoval() {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing-review-fixture", "-ui-testing-runtime-isolated", "-ui-testing-illustration-fixture"]
        app.launch()
        let manage = app.buttons["illustration.manage"]
        XCTAssertTrue(manage.waitForExistence(timeout: 10))
        manage.click()
        let register = app.buttons["illustration.add"]
        XCTAssertTrue(register.waitForExistence(timeout: 5))
        register.click()
        XCTAssertTrue(app.images["illustration.image"].waitForExistence(timeout: 5))
        let description = app.textFields["illustration.description"]
        description.click(); description.typeText("Illustration")
        let position = app.popUpButtons["illustration.position"]
        position.click(); app.menuItems["本文ブロック 1 の後"].click()
        app.sliders.firstMatch.adjust(toNormalizedSliderPosition: 0.2)
        let screenshot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        screenshot.name = "挿絵の範囲と掲載位置"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        app.buttons["閉じる"].click()
        XCTAssertEqual(text(app.textViews.firstMatch), "テスト本文")
        app.radioButtons["青空文庫"].click()
        XCTAssertTrue(app.images["illustration.image"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "value CONTAINS %@ OR label CONTAINS %@", "Illustration（fig_", "Illustration（fig_")).firstMatch.exists)
        manage.click()
        app.buttons["illustration.remove"].click()
        XCTAssertFalse(app.textFields["illustration.description"].exists)
        app.buttons["閉じる"].click()
        XCTAssertTrue(app.staticTexts["ocr.preview.text"].waitForExistence(timeout: 5))
        XCTAssertTrue(text(app.staticTexts["ocr.preview.text"]).contains("テスト本文"))
    }
    func testWindowShowsCoreActions() {
        let app = XCUIApplication()
        app.launchArguments.append("-ui-testing-runtime-isolated")
        app.launch()
        XCTAssertTrue(app.buttons["画像を追加"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["OCR開始"].exists)
        XCTAssertTrue(app.buttons["書き出し"].exists)
        let screenshot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        screenshot.name = "起動画面"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }
    func testInferenceSettingsSwitchWithoutLoadingModel() {
        let app = XCUIApplication()
        app.launchArguments.append("-ui-testing-runtime-isolated")
        app.launch()
        XCTAssertTrue(app.buttons["設定"].waitForExistence(timeout: 10))
        app.buttons["設定"].click()
        let backend = app.popUpButtons["inference.backend"]
        XCTAssertTrue(backend.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["モデルを読み込む"].exists)
        XCTAssertTrue(app.buttons["モデルを解放"].exists)
        XCTAssertEqual(text(app.staticTexts["inference.state"]), "停止中")
        backend.click()
        app.menuItems["外部サーバー"].click()
        XCTAssertTrue(app.textFields["inference.endpoint"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["接続確認"].exists)
        backend.click()
        app.menuItems["内蔵推論"].click()
        XCTAssertTrue(app.buttons["モデルを読み込む"].exists)
        app.buttons["閉じる"].click()
    }
    func testRuntimeUpdateAndRecoveryControlsAreAvailableOffline() {
        let app = XCUIApplication()
        app.launchArguments.append("-ui-testing-runtime-isolated")
        app.launch()
        XCTAssertTrue(app.buttons["設定"].waitForExistence(timeout: 10))
        app.buttons["設定"].click()
        XCTAssertTrue(app.staticTexts["runtime.current"].waitForExistence(timeout: 5))
        XCTAssertTrue(text(app.staticTexts["runtime.current"]).contains("b13743"))
        XCTAssertTrue(app.buttons["runtime.check"].exists)
        XCTAssertTrue(app.popUpButtons["runtime.candidate"].exists)
        XCTAssertTrue(app.buttons["runtime.validate"].exists)
        XCTAssertTrue(app.buttons["同梱版へ復旧"].exists)
        XCTAssertTrue(app.staticTexts["runtime.validation"].exists)
        XCTAssertFalse(app.buttons["以前の版に戻す"].isEnabled)
    }
    func testOCRFontShortcutsWorkWhileEditingAndAcrossPreviews() {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing-review-fixture", "-ui-testing-runtime-isolated"]
        app.launch()
        let editor = app.textViews.firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        let original = text(editor)
        let size = app.staticTexts["ocr.font.size"]
        XCTAssertEqual(text(size), "14 pt")
        editor.click()
        editor.typeKey("-", modifierFlags: [.command])
        XCTAssertEqual(text(size), "12 pt")
        editor.typeKey(";", modifierFlags: [.command])
        XCTAssertEqual(text(size), "14 pt")
        editor.typeKey("+", modifierFlags: [.command])
        XCTAssertEqual(text(size), "16 pt")
        XCTAssertEqual(text(editor), original, "表示サイズ変更でOCR本文を編集しない")
        app.buttons["review.next"].click()
        XCTAssertEqual(text(size), "16 pt", "ページを移動しても表示サイズを保持する")
        let aozora = app.descendants(matching: .any).matching(identifier: "青空文庫").firstMatch
        XCTAssertTrue(aozora.exists)
        aozora.click()
        XCTAssertTrue(app.staticTexts["ocr.preview.text"].exists)
        app.buttons["ocr.font.increase"].click()
        XCTAssertEqual(text(size), "18 pt")
        app.descendants(matching: .any).matching(identifier: "Markdown").firstMatch.click()
        XCTAssertTrue(app.staticTexts["ocr.preview.text"].exists)
        app.typeKey("-", modifierFlags: [.command])
        XCTAssertEqual(text(size), "16 pt")
        app.typeKey("0", modifierFlags: [.command])
        XCTAssertEqual(text(size), "14 pt")
        app.menuBars.menuBarItems["View"].click()
        XCTAssertTrue(app.menuItems["OCR文字を拡大"].exists)
        app.menuItems["OCR文字を拡大"].click()
        XCTAssertEqual(text(size), "16 pt")
    }
    func testReviewNavigationShortcutsMenuAndReasons() {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing-review-fixture"]
        app.launchArguments.append("-ui-testing-runtime-isolated")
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
        app.launchArguments.append("-ui-testing-runtime-isolated")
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
