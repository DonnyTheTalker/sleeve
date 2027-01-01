#if DEBUG
    import XCTest

    @MainActor
    extension LibraryLifecycleUITests {
        func testManualCoverSurvivesInvalidInputAndReopen() throws {
            app.launchEnvironment["SLEEVE_UI_TEST_ARTWORK"] = "green,invalid,red"
            let original = try createLibrary()
            XCTAssertTrue(window.staticTexts["No artists yet"].waitForExistence(timeout: 10))
            fitArtistTiles(width: 840, exact: true)
            manualButton("manual.add").click()
            try useEnglishKeyboard()
            enter("artistName", "iris", after: "manual.newArtist")
            enter("track.1.1.title", "low", after: "manual.createArtist")
            enter("title", "echo")
            expectArtwork("manual.cover", .empty)
            captureArtwork("Manual cover placeholder")

            pickArtwork()
            expectArtwork("manual.cover", .green)
            pickArtwork()
            let error = app.descendants(matching: .any)["manual.artworkError"]
            XCTAssertTrue(error.waitForExistence(timeout: 5))
            expectArtwork("manual.cover", .green)
            XCTAssertEqual(draftTitles, ["echo", "low"])
            captureArtwork("Invalid file preserves manual cover")

            manualButton("manual.clearCover").click()
            expectArtwork("manual.cover", .empty)
            pickArtwork()
            expectArtwork("manual.cover", .red)
            XCTAssertTrue(error.waitForNonExistence(timeout: 5))
            checkPickerUnavailable()
            captureArtwork("Manual cover ready")
            XCTAssertTrue(manualButton("manual.save").isEnabled)
            app.typeKey(.return, modifierFlags: .command)
            checkEcho(track: "low")
            expectArtwork("artwork.cover", .red)

            try reopenArtworkLibrary(original)
            let row = window.buttons["echo"]
            XCTAssertTrue(row.wait(for: \.isHittable, toEqual: true, timeout: 10))
            XCTAssertEqual(row.value as? String, "0/1")
            row.click()
            checkEcho(track: "low")
            expectArtwork("artwork.cover", .red)
            captureArtwork("Reopened manual cover")
            quitArtworkLibrary()
        }

        func testSavedCoverCancellationReplacementAndReopen() throws {
            app.launchEnvironment["SLEEVE_UI_TEST_ARTWORK"] = "red,invalid,blue,green,blue"
            let original = try createLibrary(seedAlbum: true)
            openArtworkAlbum(.soundLines)
            editArtwork("album.actions", "Change Cover…", expecting: .empty)
            pickArtwork()
            expectArtwork("artwork.preview", .red)
            finishArtwork("artwork.apply")
            expectArtwork("artwork.cover", .red)

            editArtwork("album.actions", "Change Cover…", expecting: .red)
            stageClear()
            pickArtwork()
            let error = app.descendants(matching: .any)["artwork.error"]
            XCTAssertTrue(error.waitForExistence(timeout: 5))
            expectArtwork("artwork.preview", .red)
            XCTAssertFalse(app.buttons["artwork.apply"].isEnabled)
            captureArtwork("Invalid replacement disarms clear")
            pickArtwork()
            expectArtwork("artwork.preview", .blue)
            XCTAssertTrue(error.waitForNonExistence(timeout: 5))
            finishArtwork("artwork.cancel")
            expectArtwork("artwork.cover", .red)

            editArtwork("album.actions", "Change Cover…", expecting: .red)
            pickArtwork()
            expectArtwork("artwork.preview", .green)
            finishArtwork("artwork.apply")
            expectArtwork("artwork.cover", .green)
            clearSecondAlbumCover()
            try reopenArtworkLibrary(original)
            openArtworkAlbum(.soundLines)
            expectArtwork("artwork.cover", .green)
            captureArtwork("Reopened replacement cover")
            backToArtists()
            openArtworkAlbum(.across)
            expectArtwork("artwork.cover", .empty)
            captureArtwork("Reopened cleared cover")
            editArtwork("album.actions", "Change Cover…", expecting: .empty)
            XCTAssertTrue(app.buttons["artwork.clear"].exists)
            XCTAssertFalse(app.buttons["artwork.clear"].isEnabled)
            checkPickerUnavailable()
            finishArtwork("artwork.cancel")
            quitArtworkLibrary()
        }

        func testArtistPhotoFromTileAndClearFromAlbum() throws {
            app.launchEnvironment["SLEEVE_UI_TEST_ARTWORK"] = "blue"
            let original = try createLibrary(seedAlbum: true)
            let tile = artistTile(containing: .soundLines)
            expectArtwork("artwork.portrait", .empty, in: tile)
            editArtwork("artist.actions", "Change Artist Photo…", expecting: .empty, in: tile)
            pickArtwork()
            expectArtwork("artwork.preview", .blue)
            XCTAssertTrue(manualButton("artwork.apply").isEnabled)
            captureArtwork("Artist photo ready to apply")
            finishArtwork("artwork.apply")
            expectArtwork("artwork.portrait", .blue, in: tile)
            expectArtwork("artwork.portrait", .empty, in: artistTile(containing: .beacon))
            captureArtwork("Portrait on one artist")

            openArtworkAlbum(.soundLines)
            expectArtwork("artwork.portrait", .blue)
            editArtwork("artist.actions", "Change Artist Photo…", expecting: .blue)
            stageClear()
            finishArtwork("artwork.cancel")
            expectArtwork("artwork.portrait", .blue)

            try reopenArtworkLibrary(original)
            expectArtwork("artwork.portrait", .blue, in: artistTile(containing: .across))
            openArtworkAlbum(.across)
            expectArtwork("artwork.portrait", .blue)
            captureArtwork("Shared portrait after reopen")
            editArtwork("artist.actions", "Change Artist Photo…", expecting: .blue)
            stageClear()
            finishArtwork("artwork.apply")
            expectArtwork("artwork.portrait", .empty)
            backToArtists()
            let refreshed = artistTile(containing: .soundLines)
            expectArtwork("artwork.portrait", .empty, in: refreshed)
            editArtwork("artist.actions", "Change Artist Photo…", expecting: .empty, in: refreshed)
            finishArtwork("artwork.cancel")
            captureArtwork("Artist photo cleared")
            quitArtworkLibrary()
        }

        private enum ArtworkValue: String {
            case empty = "Placeholder"
            case red = "7 × 3 px"
            case green = "3 × 7 px"
            case blue = "9 × 9 px"
        }

        private func openArtworkAlbum(_ album: Album) {
            let row = window.buttons[album.identifier]
            XCTAssertTrue(row.wait(for: \.isHittable, toEqual: true, timeout: 10))
            openAlbum(album)
        }

        private func artistTile(containing album: Album) -> XCUIElement {
            let artist = NSPredicate(format: "identifier BEGINSWITH 'library.artist.'")
            return window.descendants(matching: .any).matching(artist)
                .containing(.button, identifier: album.identifier).element
        }

        private func expectArtwork(_ id: String, _ expected: ArtworkValue, in owner: XCUIElement? = nil) {
            let match = NSPredicate(format: "identifier == %@ AND value == %@", id, expected.rawValue)
            let image = (owner ?? app).descendants(matching: .any).matching(match).element
            XCTAssertTrue(image.waitForExistence(timeout: 10), "\(id): \(expected.rawValue)")
        }

        private func pickArtwork() {
            // An uninstrumented build must fail before any real file panel can open.
            let marker = NSPredicate(format: "identifier == 'artwork.fromFile.fixture'")
            let picker = app.buttons.matching(marker).element
            guard picker.wait(for: \.isHittable, toEqual: true, timeout: 5), picker.isEnabled else {
                return XCTFail("Missing isolated artwork picker")
            }
            picker.click()
        }

        private func checkPickerUnavailable() {
            let disabled = app.buttons["artwork.fromFile.unavailable"]
            XCTAssertTrue(disabled.waitForExistence(timeout: 5))
            XCTAssertFalse(disabled.isEnabled)
            XCTAssertFalse(app.buttons["artwork.fromFile"].exists)
            XCTAssertFalse(app.buttons["artwork.fromFile.fixture"].exists)
        }

        private func editArtwork(
            _ menuID: String, _ action: String, expecting value: ArtworkValue, in owner: XCUIElement? = nil
        ) {
            let menu = (owner ?? window).descendants(matching: .any)[menuID]
            XCTAssertTrue(menu.wait(for: \.isHittable, toEqual: true, timeout: 10))
            XCTAssertTrue(menu.wait(for: \.isEnabled, toEqual: true, timeout: 5))
            menu.click()
            let item = app.menuItems[action]
            XCTAssertTrue(item.wait(for: \.isEnabled, toEqual: true, timeout: 5))
            item.click()
            XCTAssertTrue(app.descendants(matching: .any)["artwork.editor"].waitForExistence(timeout: 5))
            expectArtwork("artwork.preview", value)
        }

        private func clearSecondAlbumCover() {
            backToArtists()
            openArtworkAlbum(.across)
            expectArtwork("artwork.cover", .empty)
            editArtwork("album.actions", "Change Cover…", expecting: .empty)
            pickArtwork()
            expectArtwork("artwork.preview", .blue)
            finishArtwork("artwork.apply")
            expectArtwork("artwork.cover", .blue)

            editArtwork("album.actions", "Change Cover…", expecting: .blue)
            stageClear()
            XCTAssertTrue(manualButton("artwork.cancel").isEnabled)
            captureArtwork("Staged cover clear before Return")
            app.typeKey(.return, modifierFlags: [])
            XCTAssertTrue(app.descendants(matching: .any)["artwork.editor"].waitForNonExistence(timeout: 5))
            expectArtwork("artwork.cover", .blue)

            editArtwork("album.actions", "Change Cover…", expecting: .blue)
            stageClear()
            let apply = manualButton("artwork.apply")
            XCTAssertEqual(apply.label.isEmpty ? apply.title : apply.label, "Clear Cover")
            finishArtwork("artwork.apply")
            expectArtwork("artwork.cover", .empty)
        }

        private func stageClear() {
            manualButton("artwork.clear").click()
            expectArtwork("artwork.preview", .empty)
            XCTAssertTrue(manualButton("artwork.apply").isEnabled)
        }

        private func finishArtwork(_ action: String) {
            let button = manualButton(action)
            XCTAssertTrue(button.wait(for: \.isEnabled, toEqual: true, timeout: 5))
            button.click()
            XCTAssertTrue(app.descendants(matching: .any)["artwork.editor"].waitForNonExistence(timeout: 10))
        }

        private func captureArtwork(_ name: String) {
            guard app.state == .runningForeground, window.exists else { return XCTFail("Missing artwork window") }
            capture(name)
        }

        private func reopenArtworkLibrary(_ original: UUID) throws {
            quitArtworkLibrary()
            app.launchEnvironment["SLEEVE_UI_TEST_ARTWORK"] = nil
            app.launchEnvironment["SLEEVE_UI_TEST_SEED_ALBUM"] = nil
            app.launchEnvironment["SLEEVE_UI_TEST"] = "lifecycle-reopen"
            launch()
            XCTAssertEqual(try openedLibraryID(), original)
        }

        private func quitArtworkLibrary() {
            // Quit normally without selecting a system keyboard layout.
            XCTAssertTrue(app.wait(for: .runningForeground, timeout: 5))
            app.menuBars.menuBarItems["sleeve"].click()
            app.menuItems["Quit sleeve"].click()
            XCTAssertTrue(app.wait(for: .notRunning, timeout: 10))
        }
    }
#endif
