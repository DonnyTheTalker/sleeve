import XCTest

final class LibraryChooserUITests: XCTestCase {
    @MainActor private lazy var app = XCUIApplication()

    @MainActor
    func testFirstLaunchOffersNewAndOpen() {
        let window = launch("chooser")
        checkChooser(in: window)
        attach(window, named: "Choose Library")
    }

    @MainActor
    func testUnavailableLibraryRequiresAnExplicitChoice() {
        let window = launch("locate")
        checkLocate(in: window)
        attach(window, named: "Locate Library")

        window.buttons["Choose Another Library"].click()
        checkChooser(in: window)

        app.terminate()
        let reopened = launch("locate")
        checkLocate(in: reopened)
        app.typeKey(.escape, modifierFlags: [])
        checkLocate(in: reopened)
        reopened.buttons["Choose Another Library"].click()
        checkChooser(in: reopened)
    }

    @MainActor
    func testCancelChangingLibraryRestoresArtists() {
        let window = launch("artists")
        let empty = window.staticTexts["No artists yet"]

        func changeLibrary() {
            XCTAssertTrue(empty.waitForExistence(timeout: 5))
            app.menuBars.menuBarItems["File"].click()
            app.menuBars.menuItems["Change Library…"].click()
            checkChooser(in: window, canCancel: true)
            XCTAssertTrue(window.buttons["Cancel"].isHittable)
        }

        changeLibrary()
        attach(window, named: "Change Library")
        window.buttons["Cancel"].click()

        changeLibrary()
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(empty.waitForExistence(timeout: 5))
        XCTAssertTrue(window.textFields["Filter artists"].isHittable)
        XCTAssertFalse(window.buttons["Cancel"].exists)
    }

    @MainActor
    private func launch(_ mode: String) -> XCUIElement {
        continueAfterFailure = false
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES"]
        app.launchEnvironment["SLEEVE_UI_TEST"] = mode
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 5))
        return app.windows.firstMatch
    }

    @MainActor
    private func checkChooser(in window: XCUIElement, canCancel: Bool = false) {
        XCTAssertTrue(window.staticTexts["Choose Library"].waitForExistence(timeout: 5))
        XCTAssertTrue(window.buttons["New Library…"].isHittable)
        XCTAssertTrue(window.buttons["Open Library…"].isHittable)
        XCTAssertEqual(window.buttons["Cancel"].exists, canCancel)
        XCTAssertFalse(window.buttons["Locate Library…"].exists)
        XCTAssertFalse(window.textFields["Filter artists"].exists)
    }

    @MainActor
    private func checkLocate(in window: XCUIElement) {
        XCTAssertTrue(window.staticTexts["Locate Library"].waitForExistence(timeout: 5))
        XCTAssertTrue(window.buttons["Locate Library…"].isHittable)
        XCTAssertTrue(window.buttons["Choose Another Library"].isHittable)
        XCTAssertFalse(window.buttons["New Library…"].exists)
        XCTAssertFalse(window.buttons["Open Library…"].exists)
        XCTAssertFalse(window.textFields["Filter artists"].exists)
    }

    @MainActor
    private func attach(_ window: XCUIElement, named name: String) {
        let attachment = XCTAttachment(screenshot: window.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
