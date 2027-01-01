#if DEBUG
    import XCTest

    final class LibraryLifecycleUITests: XCTestCase {
        @MainActor private lazy var app = XCUIApplication()

        @MainActor
        func testReopensCreatedLibraryAfterQuit() throws {
            createLibrary()
            XCTAssertTrue(window.staticTexts["No artists yet"].waitForExistence(timeout: 10))
            let original = try openedLibraryID()
            try quit()

            reopenLibrary()
            XCTAssertTrue(window.staticTexts["No artists yet"].waitForExistence(timeout: 10))
            XCTAssertEqual(try openedLibraryID(), original)
            try quit()
        }

        @MainActor
        func testReopensAlbumGradesAndManualOrderAfterQuit() throws {
            createLibrary(seedAlbum: true)
            let original = try openedLibraryID()
            openAlbum(from: "Artists before rating")
            XCTAssertTrue(window.buttons["album.grade.?"].isSelected)
            XCTAssertTrue(window.staticTexts["0/3 rated"].exists)
            capture("Unrated album")

            try useEnglishKeyboard()
            let grade = window.buttons["album.grade.A"]
            grade.click()
            XCTAssertTrue(grade.wait(for: \.isSelected, toEqual: true, timeout: 5))
            gradeTrackS(1)
            gradeTrackS(2)
            XCTAssertLessThan(track(1).frame.midY, track(2).frame.midY)
            app.typeKey(.upArrow, modifierFlags: .option)
            checkSavedRatings()
            capture("Reordered before quit")
            try quit()

            reopenLibrary()
            XCTAssertEqual(try openedLibraryID(), original)
            openAlbum(from: "Artists after reopen")
            checkSavedRatings()
            capture("Reordered after reopen")
            try quit()
        }
    }

    @MainActor
    private extension LibraryLifecycleUITests {
        var window: XCUIElement { app.windows.firstMatch }
        var tracks: XCUIElement { window.scrollViews["album.tracks"] }

        func createLibrary(seedAlbum: Bool = false) {
            continueAfterFailure = false
            app.launchArguments = ["-ApplePersistenceIgnoreState", "YES"]
            app.launchEnvironment["SLEEVE_UI_TEST"] = "lifecycle"
            app.launchEnvironment["SLEEVE_UI_TEST_SESSION"] = UUID().uuidString
            app.launchEnvironment["SLEEVE_UI_TEST_SEED_ALBUM"] = seedAlbum ? "1" : nil
            launch()
            XCTAssertTrue(window.staticTexts["Choose Library"].waitForExistence(timeout: 10))
            window.buttons["New Library…"].click()
        }

        func reopenLibrary() {
            app.launchEnvironment["SLEEVE_UI_TEST_SEED_ALBUM"] = nil
            app.launchEnvironment["SLEEVE_UI_TEST"] = "lifecycle-reopen"
            launch()
        }

        func launch() {
            app.launch()
            XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
        }

        func quit() throws {
            try useEnglishKeyboard()
            app.typeKey("q", modifierFlags: .command)
            XCTAssertTrue(app.wait(for: .notRunning, timeout: 10))
        }

        func openedLibraryID() throws -> UUID {
            let match = NSPredicate(format: "identifier MATCHES %@", "library\\.[0-9A-Fa-f-]{36}")
            let library = window.descendants(matching: .any).matching(match).firstMatch
            XCTAssertTrue(library.waitForExistence(timeout: 10))
            return try XCTUnwrap(UUID(uuidString: String(library.identifier.dropFirst("library.".count))))
        }

        func openAlbum(from screen: String) {
            let album = window.buttons["library.album.0"]
            XCTAssertTrue(album.wait(for: \.isHittable, toEqual: true, timeout: 10))
            capture(screen)
            album.click()
            XCTAssertTrue(window.buttons["album.grade.A"].wait(for: \.isHittable, toEqual: true, timeout: 10))
            XCTAssertTrue(window.staticTexts["Sound Lines"].exists)
        }

        func track(_ position: Int) -> XCUIElement {
            tracks.buttons["album.track.1.\(position)"]
        }

        func gradeTrackS(_ position: Int) {
            let row = track(position)
            if !row.isHittable {
                tracks.scroll(byDeltaX: 0, deltaY: tracks.frame.midY - row.frame.midY)
            }
            XCTAssertTrue(row.wait(for: \.isHittable, toEqual: true, timeout: 5))
            row.click()
            let choice = app.buttons["track.grade.S"]
            XCTAssertTrue(choice.wait(for: \.isHittable, toEqual: true, timeout: 5))
            choice.click()
            XCTAssertTrue(choice.waitForNonExistence(timeout: 5))
            let graded = NSPredicate(format: "value == %@", "Disc 1, track \(position), S")
            wait(for: [XCTNSPredicateExpectation(predicate: graded, object: row)], timeout: 5)
        }

        func checkSavedRatings() {
            let top = tracks.buttons.element(boundBy: 0)
            XCTAssertTrue(top.wait(for: \.identifier, toEqual: track(2).identifier, timeout: 5))
            XCTAssertTrue(window.buttons["album.grade.A"].isSelected)
            XCTAssertTrue(window.staticTexts["2/3 rated"].exists)
            for (position, title) in [(1, "Blue Hour"), (2, "High Water")] {
                let row = track(position)
                XCTAssertEqual(row.label.isEmpty ? row.title : row.label, title)
                XCTAssertEqual(row.value as? String, "Disc 1, track \(position), S")
            }
            XCTAssertLessThan(tracks.staticTexts["S"].frame.midY, track(2).frame.midY)
            XCTAssertLessThan(track(2).frame.midY, track(1).frame.midY)
            XCTAssertLessThan(track(1).frame.midY, tracks.staticTexts["A"].frame.midY)
        }

        func capture(_ name: String) {
            let attachment = XCTAttachment(screenshot: window.screenshot(), quality: .original)
            attachment.name = "Library - \(name)"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }
#endif
