#if DEBUG
    import XCTest

    @MainActor
    extension LibraryLifecycleUITests {
        func testAlbumRenameCancellationReopenAndRestore() throws {
            let library = try createLibrary(seedAlbum: true)
            let original = Album.soundLines.rawValue
            readyForTitleAction(window.buttons[Album.soundLines.identifier]).click()
            XCTAssertTrue(window.staticTexts[original].waitForExistence(timeout: 10))
            readyForTitleAction(window.buttons["album.score.A"]).click()
            XCTAssertTrue(window.buttons["album.score.A"].wait(for: \.isSelected, toEqual: true, timeout: 5))

            try useEnglishKeyboard()
            editAlbumTitle(original)
            capture("Album title initial focus")
            replaceFocusedTitle("draft")
            replaceTitle("", canSave: false)
            capture("Album title cleared")
            replaceTitle(" ", canSave: false)
            replaceTitle("discard")
            app.typeKey(.escape, modifierFlags: [])
            checkAlbumTitle(original)

            editAlbumTitle(original)
            replaceTitle("harbor")
            capture("Album rename ready")
            app.typeKey(.return, modifierFlags: [])
            checkAlbumTitle("harbor")
            backToArtists()
            checkTitleTile("harbor")
            try quitAndReopen(library)
            checkTitleTile("harbor")
            window.buttons[Album.soundLines.identifier].click()
            checkAlbumTitle("harbor")
            capture("Renamed album after reopen")

            editAlbumTitle("harbor")
            restoreTitleDraft(original)
            readyForTitleAction(app.buttons["title.cancel"]).click()
            checkAlbumTitle("harbor")
            editAlbumTitle("harbor")
            try checkRestoreFocus(original: original, current: "harbor")
            readyForTitleAction(app.buttons["title.save"]).click()
            checkAlbumTitle(original)
            backToArtists()
            checkTitleTile(original)
            capture("Original album title restored")
            try quit()
        }

        func testTrackTitleKeepsNamesakeScoresAndOrderAfterReopen() throws {
            let library = try startDraft()
            enter("title", "echo")
            enter("track.1.2.title", "low", after: "manual.addTrack.1", focused: true)
            readyForTitleAction(app.buttons["manual.save"]).click()
            XCTAssertTrue(window.staticTexts["0/2 rated"].waitForExistence(timeout: 10))
            XCTAssertEqual(manualTrackTitles, ["low", "low"])

            // Normal clicks must still open the score picker, even for identical titles.
            scoreTrackS(1)
            XCTAssertTrue(window.staticTexts["1/2 rated"].waitForExistence(timeout: 5))
            scoreTrackS(2)
            XCTAssertLessThan(track(1).frame.midY, track(2).frame.midY)
            app.typeKey(.upArrow, modifierFlags: .option)
            checkOrderedTitles("low")

            editTrackTitle(2, current: "low", original: "low", impact: "1 album")
            capture("Track title initial focus")
            replaceFocusedTitle("draft")
            replaceTitle(" ", canSave: false)
            replaceTitle("discard")
            readyForTitleAction(app.buttons["title.cancel"]).click()
            checkOrderedTitles("low")
            editTrackTitle(2, current: "low", original: "low", impact: "1 album")
            replaceTitle("high")
            capture("Track correction and affected albums")
            readyForTitleAction(app.buttons["title.save"]).click()
            checkOrderedTitles("high")

            try quitAndReopen(library)
            let album = readyForTitleAction(window.buttons["echo"])
            XCTAssertEqual(album.value as? String, "2/2")
            album.click()
            checkOrderedTitles("high")
            capture("Corrected track beside namesake after reopen")
            editTrackTitle(2, current: "high", original: "low", impact: "1 album")
            try checkRestoreFocus(original: "low", current: "high")
            readyForTitleAction(app.buttons["title.save"]).click()
            checkOrderedTitles("low")
            capture("Original track title restored")
            try quit()
        }

        func testSharedTitleReopensAtThreePositionsAndRestoresFromOtherAlbum() throws {
            app.launchEnvironment["SLEEVE_UI_TEST_SHARED_RECORDING"] = "1"
            let library = try createLibrary(seedAlbum: true)
            let original = "Blue Hour"
            checkTile("0/3", "0/2", filter: "", capture: "Shared recording before scoring")
            openAlbum(.soundLines)
            setAlbumScore("A")
            scoreTrackS(1)
            checkSharedTitle(original, on: .soundLines)
            switchToSharedAlbum(.across, expecting: original)
            editTrackTitle(2, current: original, original: original, impact: "1 album")
            readyForTitleAction(app.buttons["title.cancel"]).click()
            XCTAssertTrue(titleField.waitForNonExistence(timeout: 10))
            switchToSharedAlbum(.soundLines, expecting: original)

            try useEnglishKeyboard()
            editTrackTitle(2, current: original, original: original, impact: "2 albums")
            replaceTitle("dusk")
            capture("Two albums for three positions")
            readyForTitleAction(app.buttons["title.save"]).click()
            checkSharedTitle("dusk", on: .soundLines)
            switchToSharedAlbum(.across, expecting: "dusk")

            app.launchEnvironment["SLEEVE_UI_TEST_SHARED_RECORDING"] = nil
            try quitAndReopen(library)
            checkTile("A", "1/2", filter: "", capture: "Shared scores after reopen")
            openAlbum(.soundLines)
            checkSharedTitle("dusk", on: .soundLines)
            capture("Repeated recording after reopen")
            switchToSharedAlbum(.across, expecting: "dusk")
            capture("Shared recording and unrelated namesake after reopen")

            editTrackTitle(1, current: "dusk", original: original, impact: "2 albums")
            restoreTitleDraft(original)
            readyForTitleAction(app.buttons["title.save"]).click()
            checkSharedTitle(original, on: .across)
            switchToSharedAlbum(.soundLines, expecting: original)
            capture("Repeated recording restored from other album")
            try quit()
        }

        private func switchToSharedAlbum(_ album: Album, expecting title: String) {
            backToArtists()
            let row = readyForTitleAction(window.buttons[album.identifier])
            XCTAssertEqual(row.value as? String, album == .soundLines ? "A" : "1/2")
            openAlbum(album)
            checkSharedTitle(title, on: album)
        }

        private func checkSharedTitle(_ title: String, on album: Album) {
            XCTAssertTrue(titleField.waitForNonExistence(timeout: 10))
            XCTAssertTrue(window.staticTexts[album.rawValue].waitForExistence(timeout: 10))
            let repeated = album == .soundLines
            let score = window.buttons[repeated ? "album.score.A" : "album.score.?"]
            XCTAssertTrue(score.wait(for: \.isSelected, toEqual: true, timeout: 5))
            let progress = window.staticTexts[repeated ? "2/3 rated" : "1/2 rated"]
            XCTAssertTrue(progress.waitForExistence(timeout: 5))
            let expected: [(name: String, score: String)] = repeated
                ? [(title, "S"), (title, "S"), ("Low Tide", "Unrated")]
                : [(title, "S"), ("Blue Hour", "Unrated")]
            for (index, trackInfo) in expected.enumerated() {
                let position = index + 1
                let row = track(position)
                waitForRowTitle(trackInfo.name, on: row)
                XCTAssertEqual(row.value as? String, "Disc 1, track \(position), \(trackInfo.score)")
            }
            let rows = tracks.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'album.track.'"))
            XCTAssertEqual(rows.allElementsBoundByIndex.map(\.identifier),
                           expected.indices.map { "album.track.1.\($0 + 1)" })
            XCTAssertEqual(manualTrackTitles, expected.map(\.name))
        }

        private var titleField: XCUIElement { app.textFields["title.field"] }

        private func readyForTitleAction(_ control: XCUIElement) -> XCUIElement {
            XCTAssertTrue(control.wait(for: \.isHittable, toEqual: true, timeout: 10))
            XCTAssertTrue(control.wait(for: \.isEnabled, toEqual: true, timeout: 5))
            return control
        }

        private func editAlbumTitle(_ current: String) {
            readyForTitleAction(window.descendants(matching: .any)["album.actions"]).click()
            openTitleEditor("Rename Album…", current: current, original: Album.soundLines.rawValue)
            checkTitleText("title.heading", "Rename album")
            XCTAssertFalse(app.staticTexts["title.impact"].exists)
        }

        private func editTrackTitle(_ position: Int, current: String, original: String, impact: String) {
            readyForTitleAction(track(position)).rightClick()
            openTitleEditor("Edit Track Title…", current: current, original: original)
            checkTitleText("title.heading", "Edit track title")
            checkTitleText("title.impact", "This recording’s title will change on \(impact).")
        }

        private func openTitleEditor(_ action: String, current: String, original: String) {
            let name = NSPredicate(format: "title == %@ OR label == %@", action, action)
            readyForTitleAction(app.menuItems.matching(name).element).click()
            XCTAssertFalse(app.buttons["track.score.S"].exists)
            XCTAssertTrue(titleField.wait(for: \.isEnabled, toEqual: true, timeout: 5))
            XCTAssertTrue(titleField.wait(for: \.isHittable, toEqual: true, timeout: 5))
            checkTitleText("title.original", original)
            checkTitleDraft(current, canSave: false)
        }

        private func checkTitleText(_ id: String, _ text: String) {
            let match = NSPredicate(
                format: "identifier == %@ AND (label == %@ OR title == %@ OR value == %@)", id, text, text, text
            )
            XCTAssertTrue(app.staticTexts.matching(match).element.waitForExistence(timeout: 5), "\(id): \(text)")
        }

        private func checkTitleDraft(_ text: String, canSave: Bool) {
            let match = NSPredicate(format: "identifier == 'title.field' AND value == %@", text)
            XCTAssertTrue(app.textFields.matching(match).element.waitForExistence(timeout: 5), text)
            let save = app.buttons["title.save"]
            XCTAssertTrue(save.waitForExistence(timeout: 5))
            XCTAssertTrue(save.wait(for: \.isEnabled, toEqual: canSave, timeout: 5))
        }

        private func replaceTitle(_ text: String, canSave: Bool = true) {
            readyForTitleAction(titleField).click()
            replaceFocusedTitle(text, canSave: canSave)
        }

        private func replaceFocusedTitle(_ text: String, canSave: Bool = true) {
            guard app.state == .runningForeground else { return XCTFail("Expected sleeve in the foreground") }
            app.typeKey("a", modifierFlags: .command)
            if text.isEmpty { app.typeKey(.delete, modifierFlags: []) }
            for key in text { app.typeKey(String(key), modifierFlags: []) }
            checkTitleDraft(text, canSave: canSave)
        }

        private func checkRestoreFocus(original: String, current: String) throws {
            try useEnglishKeyboard()
            restoreTitleDraft(original)
            replaceFocusedTitle(current, canSave: false)
            restoreTitleDraft(original)
        }

        private func restoreTitleDraft(_ original: String) {
            readyForTitleAction(app.buttons["title.restore"]).click()
            checkTitleDraft(original, canSave: true)
        }

        private func checkAlbumTitle(_ title: String) {
            XCTAssertTrue(titleField.waitForNonExistence(timeout: 10))
            XCTAssertTrue(window.staticTexts[title].waitForExistence(timeout: 10))
            XCTAssertTrue(window.buttons["album.score.A"].wait(for: \.isSelected, toEqual: true, timeout: 5))
        }

        private func waitForRowTitle(_ title: String, on row: XCUIElement) {
            let name = NSPredicate(format: "label == %@ OR title == %@", title, title)
            wait(for: [XCTNSPredicateExpectation(predicate: name, object: row)], timeout: 5)
        }

        private func checkTitleTile(_ title: String) {
            let row = readyForTitleAction(window.buttons[Album.soundLines.identifier])
            waitForRowTitle("\(title), 2016", on: row)
            XCTAssertEqual(row.label.isEmpty ? row.title : row.label, "\(title), 2016")
            XCTAssertEqual(row.value as? String, "A")
        }

        private func checkOrderedTitles(_ secondTitle: String) {
            XCTAssertTrue(titleField.waitForNonExistence(timeout: 10))
            XCTAssertTrue(window.staticTexts["2/2 rated"].waitForExistence(timeout: 10))
            let rows = tracks.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'album.track.'"))
            let first = rows.element(boundBy: 0)
            XCTAssertTrue(first.wait(for: \.identifier, toEqual: "album.track.1.2", timeout: 5))
            waitForRowTitle(secondTitle, on: track(2))
            XCTAssertEqual(manualTrackTitles, [secondTitle, "low"])
            for position in 1 ... 2 {
                XCTAssertEqual(track(position).value as? String, "Disc 1, track \(position), S")
            }
            XCTAssertLessThan(track(2).frame.midY, track(1).frame.midY)
        }
    }
#endif
