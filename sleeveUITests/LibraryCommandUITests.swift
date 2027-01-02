#if DEBUG
    import XCTest

    @MainActor
    extension LibraryLifecycleUITests {
        func testChangeLibraryAfterAutomaticReopen() throws {
            let original = try createLibrary(seedAlbum: true)
            XCTAssertTrue(window.textFields["Filter artists"].waitForExistence(timeout: 10))
            try quitAndReopen(original)
            try filterPaperCoast()

            app.typeKey("o", modifierFlags: .command)
            let chooser = window.staticTexts["Choose Library"]
            XCTAssertTrue(chooser.waitForExistence(timeout: 5))
            XCTAssertTrue(window.buttons["Open Library…"].isHittable)
            app.typeKey(.escape, modifierFlags: [])
            XCTAssertEqual(try openedLibraryID(), original)
            XCTAssertTrue(window.textFields["Filter artists"].waitForExistence(timeout: 5))

            app.menuBars.menuBarItems["File"].click()
            let change = app.menuBars.menuItems["Change Library…"]
            XCTAssertTrue(change.waitForExistence(timeout: 5))
            XCTAssertTrue(change.isEnabled)
            change.click()
            XCTAssertTrue(chooser.waitForExistence(timeout: 5))
            window.buttons["Cancel"].click()
            XCTAssertEqual(try openedLibraryID(), original)
            checkTile("0/3", "0/2", filter: "coast", capture: "Artists after cancelling both changes")
            try quit()
        }
    }
#endif
