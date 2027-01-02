#if DEBUG
    import XCTest

    @MainActor
    extension LibraryLifecycleUITests {
        func testRemoveArtistFromTileDefaultsToCancelAndPersistsAfterQuit() throws {
            let library = try createLibrary(seedAlbum: true)
            checkTile("0/3", "0/2", filter: "", capture: "Before artist removal")
            try filterPaperCoast()
            let coast = tileIdentifier(containing: .soundLines)
            openAlbum(.soundLines)
            setAlbumScore("A")
            scoreTrackS(1)
            backToArtists()
            checkTile("A", "0/2", filter: "coast", capture: "Solo albums before removal")

            func checkCancellation(_ action: String, dismiss: () -> Void) {
                previewArtistRemoval(in: removalTile(coast), joint: false)
                dismiss()
                waitForArtistDismissal()
                checkTile("A", "0/2", filter: "coast", capture: "\(action) kept both solo albums")
                openAlbum(.soundLines)
                XCTAssertTrue(window.buttons["album.score.A"].isSelected)
                XCTAssertEqual(track(1).value as? String, "Disc 1, track 1, S")
                backToArtists()
            }

            checkCancellation("Return") { app.typeKey(.return, modifierFlags: []) }
            checkCancellation("Cancel click") { artistRemovalSheet.buttons["removal.cancel"].click() }
            checkCancellation("Escape") { app.typeKey(.escape, modifierFlags: []) }

            previewArtistRemoval(in: removalTile(coast), joint: false)
            artistRemovalSheet.buttons["removal.confirm"].click()
            waitForArtistDismissal()
            XCTAssertTrue(window.staticTexts["No matching artists"].waitForExistence(timeout: 10))
            XCTAssertEqual(window.textFields["Filter artists"].value as? String, "coast")
            XCTAssertTrue(window.staticTexts["0 artists"].exists)
            XCTAssertTrue(window.buttons["Clear filter"].isHittable)
            captureArtistRemoval("No matching artists after removal")
            window.buttons["Clear filter"].click()
            checkSoloArtistGone(coast)
            captureArtistRemoval("Only Signal Tower remains")
            try reopenArtistLibrary(library)
            checkSoloArtistGone(coast)
            captureArtistRemoval("Solo artist absent after reopen")
            quitArtistLibrary()
        }

        func testRemoveSoloAlbumsFromSecondCreditKeepsJointAlbumAndSharedScoreAfterQuit() throws {
            app.launchEnvironment["SLEEVE_UI_TEST_SHARED_RECORDING"] = "1"
            app.launchEnvironment["SLEEVE_UI_TEST_JOINT_ALBUM"] = "1"
            let library = try createLibrary(seedAlbum: true)
            fitArtistTiles()
            let coast = tileIdentifier(containing: .soundLines)
            let east = tileIdentifier(containing: .across, excluding: coast)
            checkJointTiles(coast, east, progress: "0/2", solo: "0/3")
            checkNoArtistRemoval(in: removalTile(east))

            openAlbum(.soundLines)
            setAlbumScore("A")
            scoreTrackS(1)
            XCTAssertTrue(window.staticTexts["2/3 rated"].waitForExistence(timeout: 5))
            backToArtists()
            checkJointTiles(coast, east, progress: "1/2", solo: "A")
            // The same album ID is on both tiles. Open it from the second credit, not the first.
            removalTile(coast).buttons[Album.across.identifier].click()
            checkJointAlbum()
            checkNoArtistRemoval(in: window, menu: "album.actions", anchor: "Remove Album…")
            previewArtistRemoval(in: window, joint: true)
            app.typeKey(.escape, modifierFlags: [])
            waitForArtistDismissal()
            checkJointAlbum()
            captureArtistRemoval("Escape kept the joint album open")

            previewArtistRemoval(in: window, joint: true)
            artistRemovalSheet.buttons["removal.confirm"].click()
            waitForArtistDismissal()
            checkJointAlbum()
            checkNoArtistRemoval(in: window, anchor: "Change Artist Photo for Paper Coast…")
            captureArtistRemoval("Joint album still open after solo removal")
            backToArtists()
            checkJointTiles(coast, east, progress: "1/2", solo: nil)
            captureArtistRemoval("Both credits retained")

            try reopenArtistLibrary(library)
            checkJointTiles(coast, east, progress: "1/2", solo: nil)
            checkNoArtistRemoval(in: removalTile(coast))
            removalTile(east).buttons[Album.across.identifier].click()
            checkJointAlbum()
            captureArtistRemoval("Shared score from the other credit after reopen")
            quitArtistLibrary()
        }

        private func tileIdentifier(containing album: Album, excluding other: String = "") -> String {
            let match = NSPredicate(format: "identifier BEGINSWITH 'library.artist.' AND identifier != %@", other)
            let tile = window.descendants(matching: .any).matching(match)
                .containing(.button, identifier: album.identifier).element
            XCTAssertTrue(tile.waitForExistence(timeout: 10))
            return tile.identifier
        }

        private func removalTile(_ id: String) -> XCUIElement {
            window.descendants(matching: .any)[id]
        }

        private func checkSoloArtistGone(_ coast: String) {
            XCTAssertTrue(window.staticTexts["1 artist"].waitForExistence(timeout: 10))
            XCTAssertEqual(window.textFields["Filter artists"].value as? String, "")
            XCTAssertFalse(window.buttons["Clear filter"].exists)
            XCTAssertTrue(window.staticTexts["Signal Tower"].exists)
            XCTAssertEqual(window.buttons[Album.beacon.identifier].value as? String, "0/1")
            XCTAssertFalse(removalTile(coast).exists)
            XCTAssertFalse(window.staticTexts["Paper Coast"].exists)
            XCTAssertFalse(window.buttons[Album.soundLines.identifier].exists)
            XCTAssertFalse(window.buttons[Album.across.identifier].exists)
        }

        private func checkJointTiles(_ coast: String, _ east: String, progress: String, solo: String?) {
            XCTAssertTrue(window.staticTexts["3 artists"].waitForExistence(timeout: 10))
            for (id, name) in [(coast, "Paper Coast"), (east, "East Bay")] {
                let tile = removalTile(id)
                let row = tile.buttons[Album.across.identifier]
                XCTAssertTrue(row.wait(for: \.isHittable, toEqual: true, timeout: 10))
                XCTAssertTrue(tile.staticTexts[name].exists)
                XCTAssertEqual(row.value as? String, progress)
                XCTAssertEqual(row.label.isEmpty ? row.title : row.label, "\(Album.across.rawValue), 2020")
            }
            if let solo {
                XCTAssertEqual(removalTile(coast).buttons[Album.soundLines.identifier].value as? String, solo)
                XCTAssertFalse(removalTile(east).buttons[Album.soundLines.identifier].exists)
            } else {
                XCTAssertFalse(window.buttons[Album.soundLines.identifier].exists)
            }
        }

        private func checkJointAlbum() {
            XCTAssertTrue(window.staticTexts[Album.across.rawValue].waitForExistence(timeout: 10))
            XCTAssertTrue(window.staticTexts["East Bay, Paper Coast"].exists)
            XCTAssertTrue(window.buttons["album.score.?"].wait(for: \.isSelected, toEqual: true, timeout: 5))
            XCTAssertTrue(window.staticTexts["1/2 rated"].exists)
            XCTAssertEqual(manualTrackTitles, ["Blue Hour", "Blue Hour"])
            XCTAssertEqual(track(1).value as? String, "Disc 1, track 1, S")
            XCTAssertEqual(track(2).value as? String, "Disc 1, track 2, Unrated")
        }

        private func removalItem(_ title: String) -> XCUIElement {
            app.menuItems.matching(NSPredicate(format: "title == %@", title)).element
        }

        private func openRemovalMenu(_ id: String, in owner: XCUIElement) {
            let menu = owner.descendants(matching: .any)[id]
            XCTAssertTrue(menu.wait(for: \.isHittable, toEqual: true, timeout: 10))
            XCTAssertTrue(menu.wait(for: \.isEnabled, toEqual: true, timeout: 5))
            menu.click()
        }

        private func checkNoArtistRemoval(
            in owner: XCUIElement, menu: String = "artist.actions", anchor title: String = "Change Artist Photo…"
        ) {
            openRemovalMenu(menu, in: owner)
            let anchor = removalItem(title)
            XCTAssertTrue(anchor.wait(for: \.isEnabled, toEqual: true, timeout: 5))
            XCTAssertFalse(removalItem("Remove Artist…").exists)
            XCTAssertFalse(removalItem("Remove Solo Albums…").exists)
            app.typeKey(.escape, modifierFlags: [])
            XCTAssertTrue(anchor.waitForNonExistence(timeout: 5))
        }

        private var artistRemovalSheet: XCUIElement {
            app.descendants(matching: .any)["removal.sheet"]
        }

        private func previewArtistRemoval(in owner: XCUIElement, joint: Bool) {
            openRemovalMenu("artist.actions", in: owner)
            let action = joint ? "Remove Solo Albums" : "Remove Artist"
            let item = removalItem("\(action)…")
            XCTAssertTrue(item.wait(for: \.isEnabled, toEqual: true, timeout: 5))
            XCTAssertFalse(removalItem(joint ? "Remove Artist…" : "Remove Solo Albums…").exists)
            item.click()
            let sheet = artistRemovalSheet
            XCTAssertTrue(sheet.waitForExistence(timeout: 5))
            let confirm = sheet.buttons["removal.confirm"]
            XCTAssertTrue(confirm.wait(for: \.isEnabled, toEqual: true, timeout: 10))
            XCTAssertTrue(confirm.wait(for: \.isHittable, toEqual: true, timeout: 5))
            XCTAssertEqual(confirm.label.isEmpty ? confirm.title : confirm.label, action)
            XCTAssertEqual(sheet.buttons.count, 2)
            let cancel = sheet.buttons["removal.cancel"]
            XCTAssertTrue(cancel.isEnabled && cancel.isHittable)
            XCTAssertEqual(cancel.label.isEmpty ? cancel.title : cancel.label, "Cancel")
            XCTAssertFalse(app.descendants(matching: .any)["removal.error"].exists)
            checkArtistText("heading", joint ? "Remove solo albums?" : "Remove artist?")
            checkArtistText("title", "Paper Coast")
            checkArtistText("details", joint ? "1 solo album · 2 songs" : "2 albums · 5 songs")
            checkArtistText("lost", joint ? "1 solo album and 1 song" : "2 albums and 5 songs")
            checkArtistText("scores", joint ? "1 score" : "2 scores")
            checkArtistText("shared", joint ? "1 shared song" : "0 shared songs")
            checkArtistText("joint", joint ? "1 joint album" : "0 joint albums")
            let albums = sheet.staticTexts.matching(NSPredicate(format: "identifier BEGINSWITH 'removal.album.'"))
            XCTAssertEqual(albums.count, joint ? 1 : 2)
            checkArtistText("album.1", "\(Album.soundLines.rawValue) (2016)")
            if joint {
                checkArtistText("retained", "Paper Coast stays in your library.")
            } else {
                checkArtistText("album.2", "\(Album.across.rawValue) (2020)")
                XCTAssertFalse(sheet.staticTexts["removal.retained"].exists)
            }
            XCTAssertTrue(sheet.staticTexts["This can’t be undone."].exists)
            captureArtistRemoval(action)
        }

        private func checkArtistText(_ id: String, _ text: String) {
            let match = NSPredicate(
                format: "identifier == %@ AND (title == %@ OR label == %@ OR value == %@)",
                "removal.\(id)", text, text, text
            )
            XCTAssertTrue(artistRemovalSheet.staticTexts.matching(match).element.exists, "\(id): \(text)")
        }

        private func waitForArtistDismissal() {
            XCTAssertTrue(artistRemovalSheet.waitForNonExistence(timeout: 10))
            XCTAssertFalse(app.buttons["removal.confirm"].exists)
        }

        private func captureArtistRemoval(_ name: String) {
            guard app.state == .runningForeground, window.exists else { return XCTFail("Missing library window") }
            capture(name)
        }

        private func reopenArtistLibrary(_ library: UUID) throws {
            quitArtistLibrary()
            app.launchEnvironment["SLEEVE_UI_TEST_JOINT_ALBUM"] = nil
            app.launchEnvironment["SLEEVE_UI_TEST_SHARED_RECORDING"] = nil
            app.launchEnvironment["SLEEVE_UI_TEST_SEED_ALBUM"] = nil
            app.launchEnvironment["SLEEVE_UI_TEST"] = "lifecycle-reopen"
            launch()
            XCTAssertEqual(try openedLibraryID(), library)
        }

        private func quitArtistLibrary() {
            XCTAssertTrue(app.wait(for: .runningForeground, timeout: 5))
            app.menuBars.menuBarItems["sleeve"].click()
            app.menuItems["Quit sleeve"].click()
            XCTAssertTrue(app.wait(for: .notRunning, timeout: 10))
        }
    }
#endif
