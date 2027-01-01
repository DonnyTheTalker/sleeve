#if DEBUG
    import XCTest

    @MainActor
    extension LibraryLifecycleUITests {
        func startDraft() throws -> UUID {
            let original = try createLibrary()
            fitArtistTiles()
            manualButton("manual.add").click()
            XCTAssertTrue(app.textFields["manual.title"].wait(for: \.isHittable, toEqual: true, timeout: 5))
            capture("Manual blank")
            try useEnglishKeyboard()
            enter("artistName", "iris", after: "manual.newArtist")
            enter("track.1.1.title", "low", after: "manual.createArtist")
            return original
        }

        func manualButton(_ name: String) -> XCUIElement {
            let button = app.buttons[name]
            XCTAssertTrue(button.wait(for: \.isHittable, toEqual: true, timeout: 5), name)
            return button
        }

        private func alertButtons(_ name: String) -> XCUIElementQuery {
            // Native alerts reuse action identifiers. Exclude the form's Cancel behind the alert.
            let action = NSPredicate(
                format: "identifier != 'manual.cancel' AND (title == %@ OR label == %@)", name, name
            )
            return app.buttons.matching(action)
        }

        private func alertButton(_ name: String) -> XCUIElement? {
            let matches = alertButtons(name)
            // A hittable wrapper must not end the wait while its native action is still appearing.
            let nativeMatches = matches.matching(NSPredicate(format: "identifier BEGINSWITH 'action-button-'"))
            let ready = NSPredicate(format: """
            SUBQUERY(native.allElementsBoundByIndex, $b, $b.enabled == YES AND $b.hittable == YES).@count > 0
            OR (native.count == 0 AND
                SUBQUERY(named.allElementsBoundByIndex, $b, $b.enabled == YES AND $b.hittable == YES).@count > 0)
            """)
            let queries = ["native": nativeMatches, "named": matches]
            let expectation = XCTNSPredicateExpectation(predicate: ready, object: queries)
            let result = XCTWaiter.wait(for: [expectation], timeout: 5)
            let native = nativeMatches.allElementsBoundByIndex
            let buttons = native.isEmpty ? matches.allElementsBoundByIndex : native
            let enabled = buttons.filter { $0.exists && $0.isEnabled }
            let hits = enabled.filter(\.isHittable)
            let frames = hits.map(\.frame)
            guard result == .completed, hits.count == 1, let button = hits.first,
                  let frame = frames.first, !frame.isEmpty, !frame.isInfinite
            else {
                let counts = "named=\(matches.count), native=\(native.count), enabled=\(enabled.count)"
                XCTFail("Alert \(name): \(counts), hit frames=\(frames)")
                return nil
            }
            return button
        }

        private func checkAlertDismissed(_ name: String) {
            let empty = NSPredicate(format: "count == 0")
            let gone = XCTNSPredicateExpectation(predicate: empty, object: alertButtons(name))
            XCTAssertEqual(XCTWaiter.wait(for: [gone], timeout: 5), .completed, name)
        }

        func enter(_ id: String, _ text: String, after buttons: String..., focused: Bool = false) {
            for name in buttons { manualButton(name).click() }
            let field = app.textFields["manual.\(id)"]
            XCTAssertTrue(field.wait(for: \.isHittable, toEqual: true, timeout: 5), id)
            if !focused { field.click() }
            for key in text { app.typeKey(String(key), modifierFlags: []) }
            XCTAssertEqual(field.value as? String, text, id)
        }

        var draftTitles: [String?] {
            ["manual.title", "manual.track.1.1.title"].map { app.textFields[$0].value as? String }
        }

        func checkDirtyCancellation() {
            enter("title", " ")
            XCTAssertFalse(app.buttons["manual.save"].isEnabled)
            app.typeKey("a", modifierFlags: .command)
            let title = String(repeating: "w", count: 35)
            enter("title", title, focused: true)
            fitArtistTiles(width: 360, exact: true)
            XCTAssertTrue(app.buttons["manual.save"].isEnabled)
            capture("Manual narrow overflow")

            enter("artistName", "ash", after: "manual.newArtist")
            app.typeKey(.return, modifierFlags: .command)
            XCTAssertTrue(app.textFields["manual.artistName"].isHittable)
            app.typeKey(.escape, modifierFlags: [])
            XCTAssertTrue(app.textFields["manual.artistName"].waitForNonExistence(timeout: 5))
            XCTAssertEqual(draftTitles, [title, "low"])

            app.typeKey(.escape, modifierFlags: [])
            guard alertButton("Keep Editing") != nil else { return }
            capture("Manual discard warning")
            app.typeKey(.return, modifierFlags: [])
            checkAlertDismissed("Keep Editing")
            XCTAssertEqual(draftTitles, [title, "low"])
            XCTAssertTrue(app.buttons["manual.save"].isEnabled)
            manualButton("manual.cancel").click()
            alertButton("Discard")?.click()
        }

        func advanceToExistingTrack() {
            let save = app.buttons["manual.save"]
            app.textFields["manual.track.1.1.title"].click()
            app.typeKey(.return, modifierFlags: [])
            enter("track.1.1.duration", "1:60", focused: true)
            app.typeKey(.return, modifierFlags: [])
            XCTAssertFalse(save.isEnabled)
            XCTAssertFalse(app.textFields["manual.track.1.2.title"].exists)
            app.typeKey("a", modifierFlags: .command)
            enter("track.1.1.duration", "1:20", focused: true)

            manualButton("manual.addTrack.1").click()
            XCTAssertFalse(save.isEnabled)
            app.typeKey(.return, modifierFlags: [])
            enter("track.1.2.title", "x", focused: true)
            app.typeKey(.delete, modifierFlags: [])
            app.typeKey(.return, modifierFlags: .command)
            XCTAssertFalse(save.isEnabled)
            app.textFields["manual.track.1.1.duration"].click()
            app.typeKey(.return, modifierFlags: [])
            XCTAssertFalse(app.textFields["manual.track.1.3.title"].exists)
        }

        func appendTracksWithReturn(_ titles: [String]) {
            let first = app.textFields["manual.track.1.1.title"]
            let initialTop = first.frame.minY
            let editor = window.scrollViews.containing(.textField, identifier: first.identifier).firstMatch
            for (index, title) in titles.enumerated().dropFirst() {
                enter("track.1.\(index + 1).title", title, focused: true)
                app.typeKey(.return, modifierFlags: [])
                app.typeKey(.return, modifierFlags: [])
            }

            let next = app.textFields["manual.track.1.\(titles.count + 1).title"]
            XCTAssertTrue(next.wait(for: \.isHittable, toEqual: true, timeout: 5))
            XCTAssertEqual(next.value as? String, "")
            XCTAssertLessThan(first.frame.minY, initialTop)
            XCTAssertTrue(editor.frame.insetBy(dx: -1, dy: -1).contains(next.frame))
            app.typeKey(.return, modifierFlags: [])
            XCTAssertFalse(app.textFields["manual.track.1.\(titles.count + 2).title"].exists)
            XCTAssertTrue(window.staticTexts["1 disc \u{00B7} \(titles.count) tracks"].exists)
            XCTAssertTrue(window.staticTexts["\(titles.count) tracks"].exists)
            XCTAssertTrue(app.buttons["manual.save"].isEnabled)
        }

        private var manualTrackRows: [XCUIElement] {
            tracks.buttons.allElementsBoundByIndex.filter { $0.identifier.hasPrefix("album.track.") }
        }

        var manualTrackTitles: [String] {
            manualTrackRows.map { $0.label.isEmpty ? $0.title : $0.label }
        }

        func checkManualTracks() {
            XCTAssertTrue(window.staticTexts["arc"].waitForExistence(timeout: 10))
            XCTAssertEqual(manualTrackRows.map(\.identifier), ["album.track.1.1", "album.track.1.2", "album.track.2.1"])
            XCTAssertEqual(manualTrackTitles, ["1979", "low", "ebb"])
        }

        func checkEcho(track: String) {
            XCTAssertTrue(window.staticTexts["echo"].waitForExistence(timeout: 10))
            XCTAssertEqual(manualTrackTitles, [track])
        }

        func addRatedOriginalAlbum() -> String {
            enter("title", "echo")
            manualButton("manual.save").click()
            checkEcho(track: "low")
            setAlbumGrade("A")
            backToArtists()
            let first = window.buttons["echo"]
            XCTAssertTrue(first.waitForExistence(timeout: 10))
            return first.identifier
        }

        func confirmDuplicateAlbum() {
            enter("title", "echo", after: "manual.add", "manual.chooseArtist", "iris")
            enter("year", "2008")
            enter("track.1.1.title", "new")
            capture("Manual duplicate before submission")
            manualButton("manual.save").click()
            guard alertButton("Add Anyway") != nil else { return }
            capture("Manual duplicate warning")
            guard let cancel = alertButton("Cancel") else { return }
            cancel.click()
            checkAlertDismissed("Add Anyway")
            XCTAssertEqual(draftTitles, ["echo", "new"])
            XCTAssertEqual(app.textFields["manual.year"].value as? String, "2008")
            manualButton("manual.save").click()
            guard let confirm = alertButton("Add Anyway") else { return }
            confirm.click()
            checkEcho(track: "new")
        }

        func addAlbumForNamesake() {
            enter("artistName", "iris", after: "manual.add", "manual.newArtist")
            enter("title", "echo", after: "manual.createArtist")
            enter("track.1.1.title", "sky")
            manualButton("manual.save").click()
            checkEcho(track: "sky")
        }

        func checkSeparateAlbums(originalID: String) {
            XCTAssertTrue(window.staticTexts["2 artists"].waitForExistence(timeout: 10))
            let rows = window.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'library.album.'"))
            let albums = rows.allElementsBoundByIndex
            XCTAssertEqual(albums.count, 3)
            XCTAssertEqual(Set(albums.map(\.identifier)).count, 3)
            let titles = albums.map { $0.label.isEmpty ? $0.title : $0.label }
            XCTAssertEqual(titles.sorted(), ["echo", "echo", "echo, 2008"])
            XCTAssertEqual(albums.compactMap { $0.value as? String }.sorted(), ["0/1", "0/1", "A"])
            XCTAssertEqual(window.buttons[originalID].value as? String, "A")
            XCTAssertEqual(window.buttons["echo, 2008"].value as? String, "0/1")
            capture("Manual separate albums after reopening")
        }
    }
#endif
