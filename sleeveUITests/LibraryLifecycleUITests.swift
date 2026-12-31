#if DEBUG
    import XCTest

    final class LibraryLifecycleUITests: XCTestCase {
        @MainActor
        func testReopensCreatedLibraryAfterQuit() throws {
            continueAfterFailure = false
            let app = XCUIApplication()
            app.launchArguments = ["-ApplePersistenceIgnoreState", "YES"]
            app.launchEnvironment["SLEEVE_UI_TEST"] = "lifecycle"
            app.launchEnvironment["SLEEVE_UI_TEST_SESSION"] = UUID().uuidString

            func launch() {
                app.launch()
                XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
            }

            func quit() {
                app.typeKey("q", modifierFlags: .command)
                XCTAssertTrue(app.wait(for: .notRunning, timeout: 10))
            }

            func openedLibraryID() throws -> UUID {
                let window = app.windows.firstMatch
                XCTAssertTrue(window.staticTexts["No artists yet"].waitForExistence(timeout: 10))
                let prefix = "library."
                let match = NSPredicate(format: "identifier BEGINSWITH %@", prefix)
                let library = window.descendants(matching: .any).matching(match).firstMatch
                XCTAssertTrue(library.waitForExistence(timeout: 5))
                return try XCTUnwrap(UUID(uuidString: String(library.identifier.dropFirst(prefix.count))))
            }

            launch()
            let window = app.windows.firstMatch
            XCTAssertTrue(window.staticTexts["Choose Library"].waitForExistence(timeout: 10))
            window.buttons["New Library…"].click()
            let original = try openedLibraryID()
            try useEnglishKeyboard()
            quit()

            app.launchEnvironment["SLEEVE_UI_TEST"] = "lifecycle-reopen"
            launch()
            XCTAssertEqual(try openedLibraryID(), original)
            quit()
        }
    }
#endif
