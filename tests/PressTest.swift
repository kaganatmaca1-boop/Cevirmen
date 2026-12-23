import XCTest
final class PressTest: XCTestCase {
    @MainActor func testTouch() {
        let app = XCUIApplication()
        app.launchArguments = ["empty"]
        app.launch()
        XCTAssertTrue(app.buttons["Canlı"].waitForExistence(timeout:10))
        let area = app.coordinate(withNormalizedOffset: CGVector(dx:0.45,dy:0.83))
        area.tap()
        area.press(forDuration:0.10)
        XCTAssertFalse(app.staticTexts["SUBMITTED"].exists)
        XCTAssertFalse(app.staticTexts["HELD"].exists)
        area.press(forDuration:0.68)
        XCTAssertTrue(app.staticTexts["SUBMITTED"].waitForExistence(timeout:3))
        let above = app.coordinate(withNormalizedOffset:CGVector(dx:0.45,dy:0.60))
        area.press(forDuration:0.65,thenDragTo:above)
        XCTAssertTrue(app.staticTexts["CANCELLED"].waitForExistence(timeout:3))
    }

    // Every control asks for a haptic exactly once and still does its job.
    @MainActor func testControls() {
        let app = XCUIApplication()
        app.launchArguments = ["controls"]
        app.launch()
        func taps(_ n:Int,_ what:String) {
            XCTAssertTrue(app.staticTexts["TAPS \(n)"].waitForExistence(timeout:4),"\(what): \(app.staticTexts.matching(NSPredicate(format:"label BEGINSWITH 'TAPS'")).firstMatch.label)")
        }
        XCTAssertTrue(app.buttons["Ayarlar"].waitForExistence(timeout:10))
        app.buttons["Dilleri değiştir"].tap()
        XCTAssertTrue(app.buttons["Birinci dil: Çince"].waitForExistence(timeout:3))
        taps(1,"swap")
        app.buttons["Kopyala"].tap()
        taps(2,"copy")
        app.buttons["Ayarlar"].tap()
        XCTAssertTrue(app.staticTexts["Ayarlar"].waitForExistence(timeout:4))
        app.staticTexts["Ayarlar"].coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.5))
            .press(forDuration:0.05,thenDragTo:app.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.08)))
        sleep(1)
        let pinyin = app.descendants(matching:.any).matching(NSPredicate(format:"label CONTAINS 'Pinyin' AND value != nil AND value != ''")).firstMatch
        guard pinyin.waitForExistence(timeout:4) else { return XCTFail(app.debugDescription) }
        shot("settings")
        let before = pinyin.value as? String
        pinyin.tap()
        XCTAssertNotEqual(pinyin.value as? String,before)
        pinyin.tap()
        XCTAssertEqual(pinyin.value as? String,before)
        let old = app.buttons["Eski modeli sil"]
        XCTAssertTrue(old.waitForExistence(timeout:3))
        old.tap()
        XCTAssertTrue(old.waitForNonExistence(timeout:3))
        app.buttons["Bitti"].tap()
        taps(7,"settings, two toggles, delete, done")
        app.buttons["Diğer işlemler"].tap()
        XCTAssertTrue(app.buttons["Yeniden çevir"].waitForExistence(timeout:3))
        app.buttons["Yeniden çevir"].tap()
        taps(8,"menu entry")
        app.buttons["Klavye"].tap()
        taps(9,"keyboard")
        app.buttons["Kamerayla çevir"].tap()
        let close = app.buttons["Kapat"]
        XCTAssertTrue(close.waitForExistence(timeout:5))
        XCTAssertTrue(app.buttons["Galeriden seç"].exists)
        close.tap()
        XCTAssertTrue(app.buttons["Kamerayla çevir"].waitForExistence(timeout:5))
        taps(11,"camera open and close")
    }

    @MainActor private func shot(_ name:String) {
        let a = XCTAttachment(screenshot:XCUIScreen.main.screenshot())
        a.name = name; a.lifetime = .keepAlways
        add(a)
    }

    @MainActor func testThread() {
        let app = XCUIApplication()
        app.launchArguments = ["thread"]
        app.launch()
        let live = app.buttons["Canlı"]
        XCTAssertTrue(live.waitForExistence(timeout:10))
        let back = app.buttons["En sona dön"]
        let bottom = app.frame.height * 0.72
        func line(_ n:Int) -> XCUIElement {
            app.buttons.matching(NSPredicate(format:"label CONTAINS %@","saat \(n)'te")).firstMatch
        }
        func tail(_ n:Int) -> XCUIElement {
            app.staticTexts.matching(NSPredicate(format:"label CONTAINS %@","上午\(n)点吗？我们可以把会议改到明天上午\(n)点吗？我们可以把会议改到明天上午\(n)点吗？我们可以把")).firstMatch
        }
        func visible(_ e:XCUIElement) -> Bool { e.exists && e.frame.maxY > 150 && e.frame.maxY <= bottom }

        // Opens on the newest line and follows growing translations.
        XCTAssertTrue(line(12).waitForExistence(timeout:5))
        XCTAssertTrue(visible(line(12)))
        XCTAssertFalse(back.exists)
        live.tap()
        XCTAssertTrue(tail(13).waitForExistence(timeout:5))
        sleep(1)
        XCTAssertTrue(visible(tail(13)),"\(tail(13).frame)")
        XCTAssertFalse(back.exists)
        shot("follow")

        // Reading older lines is never interrupted by a new one.
        let from = app.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.30))
        let to = app.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.66))
        for _ in 0..<3 { from.press(forDuration:0.02,thenDragTo:to) }
        XCTAssertTrue(back.waitForExistence(timeout:3))
        sleep(2)
        guard let n = (1...11).first(where:{ visible(line($0)) }) else { return XCTFail("No older line on screen") }
        let y = line(n).frame.minY
        live.tap()
        sleep(3)
        XCTAssertEqual(line(n).frame.minY,y,accuracy:1)
        XCTAssertTrue(back.exists)
        shot("reading")

        back.tap()
        XCTAssertTrue(tail(14).waitForExistence(timeout:5))
        sleep(1)
        XCTAssertTrue(visible(tail(14)),"\(tail(14).frame)")
        XCTAssertFalse(back.exists)

        // Starting a recording returns to the end so its transcript is visible.
        for _ in 0..<3 { from.press(forDuration:0.02,thenDragTo:to) }
        XCTAssertTrue(back.waitForExistence(timeout:3))
        app.coordinate(withNormalizedOffset:CGVector(dx:0.45,dy:0.83)).press(forDuration:0.8)
        sleep(1)
        XCTAssertFalse(back.exists)
        XCTAssertTrue(visible(tail(14)),"\(tail(14).frame)")
    }
}
