#if DEBUG
    import XCTest

    @MainActor
    extension LibraryLifecycleUITests {
        func testAlbumRemovalCancellationAndReleaseOrderAfterQuit() throws {
            let library = try createLibrary(seedAlbum: true)
            checkTile("0/3", "0/2", filter: "", capture: "Before album removal")
            openAlbum(.across)
            setAlbumScore("A")
            scoreTrackS(1)
            checkAcross(score: "A", titles: ["Shallows", "First Light"])

            for key in [XCUIKeyboardKey.return, .escape] {
                previewAcrossRemoval()
                app.typeKey(key, modifierFlags: [])
                waitForRemovalDismissal()
                checkAcross(score: "A", titles: ["Shallows", "First Light"])
                backToArtists()
                checkTile("0/3", "A", filter: "", capture: key == .return ? "Return cancels" : "Escape cancels")
                openAlbum(.across)
                checkAcross(score: "A", titles: ["Shallows", "First Light"])
            }

            previewAcrossRemoval()
            confirmAlbumRemoval()
            checkRemovalSelection(Album.soundLines.rawValue, score: "?", progress: "0/3")
            XCTAssertEqual(manualTrackTitles, ["Blue Hour", "High Water", "Low Tide"])
            captureRemoval("Previous album selected")

            previewAlbumRemoval(Album.soundLines.rawValue, details: "Paper Coast · 2016 · 3 songs",
                                lost: "1 album and 3 songs", scores: "0 scores", shared: "0 shared songs")
            confirmAlbumRemoval()
            checkRemainingArtist()
            captureRemoval("Last album removed")
            let removedID = removeBetweenNeighbors()
            backToArtists()
            checkRemainingArtist()
            XCTAssertFalse(window.buttons[removedID].exists)
            try reopenRemovalLibrary(library)
            checkRemainingArtist()
            XCTAssertFalse(window.buttons[removedID].exists)
            XCTAssertTrue(window.buttons["Beacon 3, 2013"].exists)
            captureRemoval("Remaining artist after reopen")
            quitRemovalLibrary()
        }

        private func removeBetweenNeighbors() -> String {
            let row = window.buttons["Beacon 2, 2012"]
            XCTAssertTrue(row.wait(for: \.isHittable, toEqual: true, timeout: 5))
            let id = row.identifier
            XCTAssertTrue(id.hasPrefix("library.album."))
            row.click()
            checkRemovalSelection("Beacon 2", score: "?", progress: "0/1")
            previewAlbumRemoval("Beacon 2", details: "Signal Tower · 2012 · 1 song",
                                lost: "1 album and 1 song", scores: "0 scores", shared: "0 shared songs")
            confirmAlbumRemoval()
            checkRemovalSelection("Beacon 3", score: "?", progress: "0/1")
            XCTAssertEqual(manualTrackTitles, ["Relay 3"])
            captureRemoval("Next album preferred over previous")
            return id
        }

        func testAlbumRemovalKeepsSharedScoreOnNextAlbumAfterQuit() throws {
            app.launchEnvironment["SLEEVE_UI_TEST_SHARED_RECORDING"] = "1"
            let library = try createLibrary(seedAlbum: true)
            checkTile("0/3", "0/2", filter: "", capture: "Before scoring the shared recording")
            try filterPaperCoast()
            openAlbum(.soundLines)
            setAlbumScore("A")
            scoreTrackS(1)
            checkRemovalSelection(Album.soundLines.rawValue, score: "A", progress: "2/3")
            XCTAssertEqual(manualTrackTitles, ["Blue Hour", "Blue Hour", "Low Tide"])
            XCTAssertEqual(track(1).value as? String, "Disc 1, track 1, S")
            XCTAssertEqual(track(2).value as? String, "Disc 1, track 2, S")
            XCTAssertEqual(track(3).value as? String, "Disc 1, track 3, Unrated")
            backToArtists()
            // Both tracks on Across are called Blue Hour, but only the first shares the score.
            checkTile("A", "1/2", filter: "coast", capture: "Shared progress before removal")
            openAlbum(.soundLines)
            previewAlbumRemoval(Album.soundLines.rawValue, details: "Paper Coast · 2016 · 2 songs",
                                lost: "1 album and 1 song", scores: "1 score", shared: "1 shared song")
            confirmAlbumRemoval()
            checkAcross(score: "?", titles: ["Blue Hour", "Blue Hour"])
            captureRemoval("Next album with shared score")
            backToArtists()
            checkSurvivingAlbum()
            captureRemoval("Artists after shared album removal")
            XCTAssertEqual(window.textFields["Filter artists"].value as? String, "coast")
            XCTAssertTrue(window.buttons["Clear filter"].exists)
            XCTAssertTrue(window.staticTexts["1 artist"].exists)
            XCTAssertTrue(window.staticTexts["Paper Coast"].exists)
            XCTAssertFalse(window.staticTexts["Signal Tower"].exists)

            try reopenRemovalLibrary(library)
            checkSurvivingAlbum()
            XCTAssertTrue(window.staticTexts["2 artists"].exists)
            openAlbum(.across)
            checkAcross(score: "?", titles: ["Blue Hour", "Blue Hour"])
            captureRemoval("Shared score after reopen")
            quitRemovalLibrary()
        }

        private func checkRemovalSelection(_ title: String, score: String, progress: String) {
            XCTAssertTrue(window.staticTexts[title].waitForExistence(timeout: 10))
            XCTAssertTrue(window.buttons["album.score.\(score)"].wait(for: \.isSelected, toEqual: true, timeout: 5))
            XCTAssertTrue(window.staticTexts["\(progress) rated"].waitForExistence(timeout: 5))
        }

        private func checkAcross(score: String, titles: [String]) {
            checkRemovalSelection(Album.across.rawValue, score: score, progress: "1/2")
            XCTAssertEqual(manualTrackTitles, titles)
            XCTAssertEqual(track(1).value as? String, "Disc 1, track 1, S")
            XCTAssertEqual(track(2).value as? String, "Disc 1, track 2, Unrated")
        }

        private func checkRemainingArtist() {
            XCTAssertTrue(window.staticTexts["1 artist"].waitForExistence(timeout: 10))
            XCTAssertTrue(window.staticTexts["Signal Tower"].exists)
            XCTAssertFalse(window.staticTexts["Paper Coast"].exists)
            XCTAssertFalse(window.buttons[Album.soundLines.identifier].exists)
            XCTAssertFalse(window.buttons[Album.across.identifier].exists)
            XCTAssertEqual(window.buttons[Album.beacon.identifier].value as? String, "0/1")
        }

        private func checkSurvivingAlbum() {
            let row = window.buttons[Album.across.identifier]
            XCTAssertTrue(row.wait(for: \.isHittable, toEqual: true, timeout: 10))
            XCTAssertEqual(row.value as? String, "1/2")
            XCTAssertFalse(window.buttons[Album.soundLines.identifier].exists)
        }

        private var removalSheet: XCUIElement {
            app.descendants(matching: .any)["removal.sheet"]
        }

        private func previewAcrossRemoval() {
            previewAlbumRemoval(Album.across.rawValue, details: "Paper Coast · 2020 · 2 songs",
                                lost: "1 album and 2 songs", scores: "2 scores", shared: "0 shared songs")
        }

        private func previewAlbumRemoval(
            _ title: String, details: String, lost: String, scores: String, shared: String
        ) {
            let actions = window.descendants(matching: .any)["album.actions"]
            XCTAssertTrue(actions.wait(for: \.isEnabled, toEqual: true, timeout: 5))
            XCTAssertTrue(actions.wait(for: \.isHittable, toEqual: true, timeout: 5))
            actions.click()
            let action = app.menuItems.matching(NSPredicate(format: "title == %@", "Remove Album…")).element
            XCTAssertTrue(action.wait(for: \.isEnabled, toEqual: true, timeout: 5))
            action.click()
            XCTAssertTrue(removalSheet.waitForExistence(timeout: 5))
            let confirm = app.buttons["removal.confirm"]
            XCTAssertTrue(confirm.wait(for: \.isEnabled, toEqual: true, timeout: 10))
            XCTAssertTrue(confirm.wait(for: \.isHittable, toEqual: true, timeout: 5))
            XCTAssertEqual(confirm.label.isEmpty ? confirm.title : confirm.label, "Remove Album")
            let cancel = app.buttons["removal.cancel"]
            XCTAssertTrue(cancel.isEnabled && cancel.isHittable)
            XCTAssertEqual(cancel.label.isEmpty ? cancel.title : cancel.label, "Cancel")
            XCTAssertFalse(app.descendants(matching: .any)["removal.error"].exists)
            checkRemovalText("heading", "Remove album?")
            checkRemovalText("title", title)
            checkRemovalText("details", details)
            checkRemovalText("lost", lost)
            checkRemovalText("scores", scores)
            checkRemovalText("shared", shared)
            checkRemovalText("joint", "0 joint albums")
            for text in ["Removed from your library", "Kept in your library", "This can’t be undone."] {
                XCTAssertTrue(app.staticTexts[text].exists, text)
            }
            captureRemoval("Remove \(title)")
        }

        private func checkRemovalText(_ id: String, _ value: String) {
            let match = NSPredicate(
                format: "identifier == %@ AND (title == %@ OR label == %@ OR value == %@)",
                "removal.\(id)", value, value, value
            )
            XCTAssertTrue(app.staticTexts.matching(match).element.exists, "\(id): \(value)")
        }

        private func confirmAlbumRemoval() {
            app.buttons["removal.confirm"].click()
            waitForRemovalDismissal()
        }

        private func waitForRemovalDismissal() {
            XCTAssertTrue(removalSheet.waitForNonExistence(timeout: 10))
            XCTAssertFalse(app.buttons["removal.confirm"].exists)
        }

        private func captureRemoval(_ name: String) {
            guard app.state == .runningForeground, window.exists else { return XCTFail("Missing library window") }
            capture(name)
        }

        private func reopenRemovalLibrary(_ library: UUID) throws {
            quitRemovalLibrary()
            app.launchEnvironment["SLEEVE_UI_TEST_SHARED_RECORDING"] = nil
            app.launchEnvironment["SLEEVE_UI_TEST_SEED_ALBUM"] = nil
            app.launchEnvironment["SLEEVE_UI_TEST"] = "lifecycle-reopen"
            launch()
            XCTAssertEqual(try openedLibraryID(), library)
        }

        private func quitRemovalLibrary() {
            // Use the app menu so quitting never changes the system input source.
            XCTAssertTrue(app.wait(for: .runningForeground, timeout: 5))
            app.menuBars.menuBarItems["sleeve"].click()
            app.menuItems["Quit sleeve"].click()
            XCTAssertTrue(app.wait(for: .notRunning, timeout: 10))
        }
    }
#endif
