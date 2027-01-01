#if DEBUG
    import XCTest

    @MainActor
    extension LibraryLifecycleUITests {
        func testManualPasteOnSecondDiscAfterQuit() throws {
            let original = try startDraft()
            enter("title", "delta")
            enter("track.2.1.title", "ebb", after: "manual.addDisc")
            checkDraftDisc(["ebb"])

            checkPasteCancellation()
            checkDraftDisc(["ebb"])
            appendInCompactPreview()
            checkDraftDisc(["ebb", "1979", "bay"])

            fitArtistTiles(width: 900, exact: true)
            openSecondDiscPaste()
            pasteSource.click()
            app.typeKey("a", modifierFlags: .command)
            typeSource("1. sea 1:20\n2. 1979")
            XCTAssertEqual(pasteSource.value as? String, "1. sea 1:20\n2. 1979")
            expectPasteText("row.2", "1979")
            selectReplaceDisc()
            manualButton("manual.paste.apply").click()
            checkDraftDisc(["sea", "1979"], firstDuration: "1:20")
            capture("Paste replaced disc")

            manualButton("manual.save").click()
            checkPastedAlbum()
            try quitAndReopen(original)
            let album = window.buttons["delta"]
            XCTAssertTrue(album.wait(for: \.isHittable, toEqual: true, timeout: 10))
            XCTAssertEqual(album.value as? String, "0/3")
            album.click()
            checkPastedAlbum()
            try quit()
        }

        private var pasteSource: XCUIElement { app.textViews["manual.paste.source"] }

        private func openSecondDiscPaste() {
            // Do not press Paste in a build without the isolated reader.
            let marker = NSPredicate(format: "identifier == 'manual.paste.fixture'")
            let fixture = app.descendants(matching: .any).matching(marker).element
            guard fixture.waitForExistence(timeout: 5) else { return XCTFail("Missing paste fixture") }
            manualButton("manual.paste.2").click()
            XCTAssertTrue(pasteSource.wait(for: \.isHittable, toEqual: true, timeout: 5))
            XCTAssertEqual(pasteSource.value as? String, "1. 1979\n2. bay")
            expectPasteText("disc", "Disc 2")
            expectPasteText("apply", "Append 2 tracks")
            XCTAssertTrue(app.buttons["manual.paste.apply"].isEnabled)
        }

        private func expectPasteText(_ id: String, _ text: String) {
            let match = NSPredicate(
                format: "identifier == %@ AND (label CONTAINS %@ OR title CONTAINS %@ OR value CONTAINS %@)",
                "manual.paste.\(id)", text, text, text
            )
            let element = app.descendants(matching: .any).matching(match).element
            XCTAssertTrue(element.waitForExistence(timeout: 5), "\(id): \(text)")
        }

        private func typeSource(_ text: String) {
            for key in text {
                if key == "\n" {
                    app.typeKey(.return, modifierFlags: [])
                } else {
                    app.typeKey(String(key), modifierFlags: [])
                }
            }
        }

        private func selectReplaceDisc() {
            app.radioButtons["Replace disc"].click()
            expectPasteText("apply", "Replace disc")
        }

        private func checkPasteCancellation() {
            openSecondDiscPaste()
            let apply = app.buttons["manual.paste.apply"]
            capture("Paste initial")
            typeSource(" 1:60")
            XCTAssertEqual(pasteSource.value as? String, "1. 1979\n2. bay 1:60")
            expectPasteText("issue", "Line 2")
            expectPasteText("row.2", "Invalid duration")
            XCTAssertFalse(apply.isEnabled)
            capture("Paste invalid")

            app.typeKey("a", modifierFlags: .command)
            app.typeKey(.delete, modifierFlags: [])
            XCTAssertEqual(pasteSource.value as? String, "")
            let elements = app.descendants(matching: .any)
            XCTAssertTrue(elements["manual.paste.row.1"].waitForNonExistence(timeout: 5))
            XCTAssertFalse(elements["manual.paste.row.2"].exists)
            XCTAssertFalse(elements["manual.paste.issue"].exists)
            XCTAssertFalse(apply.isEnabled)
            capture("Paste cleared")

            typeSource("mist")
            expectPasteText("row.1", "mist")
            XCTAssertTrue(apply.isEnabled)
            app.typeKey(.return, modifierFlags: .command)
            XCTAssertTrue(pasteSource.isHittable)
            selectReplaceDisc()
            manualButton("manual.paste.cancel").click()
        }

        private func appendInCompactPreview() {
            openSecondDiscPaste()
            fitArtistTiles(width: 840, exact: true)
            let pane = app.descendants(matching: .any)["manual.paste.pane"]
            XCTAssertTrue(pane.waitForExistence(timeout: 5))

            // Select the middle digits of 1979 independently of where the click lands.
            pasteSource.click()
            app.typeKey(.upArrow, modifierFlags: .command)
            app.typeKey(.rightArrow, modifierFlags: .command)
            app.typeKey(.leftArrow, modifierFlags: [])
            app.typeKey(.leftArrow, modifierFlags: .shift)
            app.typeKey(.leftArrow, modifierFlags: .shift)

            pane.descendants(matching: .any)["Preview"].click()
            XCTAssertTrue(pasteSource.waitForNonExistence(timeout: 5))
            expectPasteText("row.1", "1979")
            expectPasteText("row.2", "bay")
            capture("Paste compact preview")
            pane.descendants(matching: .any)["Source"].click()
            XCTAssertTrue(pasteSource.wait(for: \.isHittable, toEqual: true, timeout: 5))
            XCTAssertEqual(pasteSource.value as? String, "1. 1979\n2. bay")
            capture("Paste compact selection restored")

            // Typing must replace the restored selection without refocusing the editor.
            typeSource("9")
            XCTAssertEqual(pasteSource.value as? String, "1. 199\n2. bay")
            typeSource("7")
            XCTAssertEqual(pasteSource.value as? String, "1. 1979\n2. bay")
            let apply = manualButton("manual.paste.apply")
            XCTAssertTrue(apply.wait(for: \.isEnabled, toEqual: true, timeout: 5))
            apply.click()
        }

        private func checkDraftDisc(_ titles: [String], firstDuration: String = "") {
            XCTAssertTrue(manualButton("manual.save").isEnabled)
            XCTAssertEqual(draftTitles, ["delta", "low"])
            XCTAssertEqual(app.textFields["manual.track.1.1.duration"].value as? String, "")
            XCTAssertTrue(window.staticTexts["2 discs \u{00B7} \(titles.count + 1) tracks"].exists)
            for (index, title) in titles.enumerated() {
                let row = "manual.track.2.\(index + 1)"
                XCTAssertEqual(app.textFields["\(row).title"].value as? String, title)
                XCTAssertEqual(app.textFields["\(row).duration"].value as? String, index == 0 ? firstDuration : "")
            }
        }

        private func checkPastedAlbum() {
            XCTAssertTrue(window.staticTexts["0/3 rated"].waitForExistence(timeout: 10))
            XCTAssertEqual(manualTrackTitles, ["low", "sea", "1979"])
            let rows = tracks.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'album.track.'"))
            XCTAssertEqual(rows.allElementsBoundByIndex.map(\.identifier),
                           ["album.track.1.1", "album.track.2.1", "album.track.2.2"])
        }
    }
#endif
