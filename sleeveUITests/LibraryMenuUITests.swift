#if DEBUG
    import XCTest

    @MainActor
    extension LibraryLifecycleUITests {
        func testArtistsLibraryMenuAtMinimumWidth() throws {
            app.launchEnvironment["SLEEVE_UI_TEST_MENU_LIBRARY"] = "1"
            let original = try createLibrary(seedAlbum: true)
            try filterPaperCoast()
            let menu = window.descendants(matching: .any)["library.actions"]
            XCTAssertTrue(menu.isHittable)
            fitArtistTiles(width: 360, exact: true)
            let field = window.textFields["Filter artists"]
            XCTAssertTrue(menu.isHittable)
            XCTAssertTrue(window.buttons["manual.add"].isHittable)
            XCTAssertTrue(window.staticTexts["1 artist"].isHittable)
            XCTAssertTrue(field.isHittable)
            capture("Library menu at minimum width")

            menu.click()
            let create = app.menuItems["New Library…"]
            XCTAssertTrue(create.waitForExistence(timeout: 5))
            XCTAssertTrue(create.isEnabled)
            XCTAssertTrue(app.menuItems["Open Library…"].isEnabled)
            XCTAssertTrue(app.menuItems["Show in Finder"].isEnabled)
            create.click()
            XCTAssertTrue(create.waitForNonExistence(timeout: 5))
            XCTAssertTrue(window.staticTexts["No artists yet"].waitForExistence(timeout: 10))
            XCTAssertNotEqual(try openedLibraryID(), original)
            XCTAssertEqual(field.value as? String, "")
            capture("New empty library at minimum width")

            menu.click()
            app.menuItems["Open Library…"].click()
            XCTAssertTrue(window.staticTexts["2 artists"].waitForExistence(timeout: 10))
            XCTAssertEqual(try openedLibraryID(), original)
            XCTAssertEqual(field.value as? String, "")
            capture("Library reopened from menu")
            try quitAndReopen(original)
            checkTile("0/3", "0/2", filter: "", capture: "Artists after menu and relaunch")
            try quit()
        }

        func testChooserShortcutsAndManualEntryGuard() throws {
            continueAfterFailure = false
            app.launchArguments = ["-ApplePersistenceIgnoreState", "YES"]
            app.launchEnvironment["SLEEVE_UI_TEST"] = "lifecycle"
            app.launchEnvironment["SLEEVE_UI_TEST_SESSION"] = UUID().uuidString
            launch()
            let chooser = window.staticTexts["Choose Library"]
            XCTAssertTrue(chooser.waitForExistence(timeout: 10))
            try useEnglishKeyboard()
            app.typeKey("n", modifierFlags: .command)
            let original = try openedLibraryID()
            manualButton("manual.add").click()
            let title = window.textFields["manual.title"]
            XCTAssertTrue(title.waitForExistence(timeout: 5))
            app.menuBars.menuBarItems["File"].click()
            let change = app.menuBars.menuItems["Change Library…"]
            XCTAssertTrue(change.waitForExistence(timeout: 5))
            XCTAssertFalse(change.isEnabled)
            app.typeKey(.escape, modifierFlags: [])
            app.typeKey("o", modifierFlags: .command)
            XCTAssertTrue(title.isHittable)
            XCTAssertFalse(chooser.exists)
            manualButton("manual.cancel").click()
            XCTAssertTrue(window.buttons["manual.add"].waitForExistence(timeout: 5))
            app.typeKey("o", modifierFlags: .command)
            XCTAssertTrue(chooser.waitForExistence(timeout: 5))
            app.typeKey("o", modifierFlags: .command)
            XCTAssertEqual(try openedLibraryID(), original)
            try quitAndReopen(original)
            try quit()
        }
    }
#endif
