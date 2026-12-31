import XCTest

final class ArtistsUITests: XCTestCase {
    @MainActor
    func testFilterUsingKeyboardOnly() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        let window = app.windows.firstMatch
        XCTAssertTrue(window.staticTexts["No artists yet"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 5))

        app.typeKey(.tab, modifierFlags: [])
        app.typeKey("a", modifierFlags: [])
        XCTAssertTrue(window.staticTexts["No matching artists"].waitForExistence(timeout: 3))
        XCTAssertEqual(window.textFields["Filter artists"].value as? String, "a")
    }

    @MainActor
    func testLaunchFilterAndClear() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()

        let window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 5))
        let empty = window.staticTexts["No artists yet"]
        let count = window.staticTexts["0 artists"]
        let field = window.textFields["Filter artists"]
        let clear = window.buttons["Clear filter"]
        let noMatches = window.staticTexts["No matching artists"]

        XCTAssertTrue(empty.waitForExistence(timeout: 5))
        attach(window, named: "Artists - empty library")

        XCTAssertTrue(window.staticTexts["Artists"].exists)
        XCTAssertTrue(count.exists)
        XCTAssertTrue(field.isHittable)
        XCTAssertFalse(clear.exists)

        field.click()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 5))
        for key in "echo" {
            app.typeKey(String(key), modifierFlags: [])
        }
        XCTAssertTrue(noMatches.waitForExistence(timeout: 3))
        XCTAssertEqual(field.value as? String, "echo")
        XCTAssertFalse(empty.exists)
        XCTAssertTrue(count.exists)
        XCTAssertTrue(clear.isHittable)
        attach(window, named: "Artists - filtered")

        clear.click()
        XCTAssertTrue(empty.waitForExistence(timeout: 3))
        XCTAssertFalse(noMatches.exists)
        XCTAssertFalse(clear.exists)

        let longFilter = "a longer filter than the available field width"
        field.typeText(longFilter)
        XCTAssertTrue(noMatches.waitForExistence(timeout: 3))
        XCTAssertEqual(field.value as? String, longFilter)
        XCTAssertTrue(clear.isHittable)
        field.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(empty.waitForExistence(timeout: 3))
        XCTAssertFalse(clear.exists)
    }

    @MainActor
    private func attach(_ window: XCUIElement, named name: String) {
        let attachment = XCTAttachment(screenshot: window.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
