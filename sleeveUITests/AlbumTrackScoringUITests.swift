#if DEBUG
    import XCTest

    @MainActor
    extension AlbumWorkspaceUITests {
        func testTrackScoreChangesClearsAndSurvivesAlbumSwitches() {
            let song = track(2, named: "June Glass")
            checkCounts("0/5", songs: 4)
            checkValue(song, "Disc 1, track 2, Unrated")
            XCTAssertFalse(choice("S").exists)
            score("A").click()
            XCTAssertTrue(score("A").wait(for: \.isSelected, toEqual: true, timeout: 3))

            song.click()
            checkPicker("?", evidence: "Unrated track picker")
            choose("S")
            checkCounts("1/5", songs: 5)
            checkValue(song, "Disc 1, track 2, S")
            checkOrder(band("S"), song, band("A"))
            attach("Track scored S")

            song.click()
            checkPicker("S")
            choose("C")
            checkValue(song, "Disc 1, track 2, C")
            checkOrder(band("C"), song, band("D"))
            checkCounts("1/5", songs: 5)
            attach("Track changed to C")
            selectLongAlbum()
            window.buttons["album.select.0"].click()
            checkCounts("1/5", songs: 5)
            XCTAssertTrue(score("A").isSelected)
            checkOrder(band("C"), song, band("D"))

            song.click()
            checkPicker("C")
            choose("?")
            checkCounts("0/5", songs: 4)
            checkValue(song, "Disc 1, track 2, Unrated")
            checkOrder(band("?"), track(1), song, track(3), track(4), track(5))
            XCTAssertTrue(score("A").isSelected)
            attach("Track cleared")

            song.click()
            checkPicker("?")
            choose("S")
            checkCounts("1/5", songs: 5)
            track(1).click()
            choose("S")
            checkCounts("2/5", songs: 6)
            checkOrder(band("S"), song, track(1), band("A"))
            XCTAssertTrue(score("A").isSelected)
            attach("Tracks appended to S")
        }

        func testOptionUpMovesTheTrackJustScoredWithTheMouse() {
            let first = track(1, named: "Pale Sound")
            let second = track(2, named: "June Glass")
            first.click()
            choose("S")
            checkValue(first, "Disc 1, track 1, S")
            second.click()
            choose("S")
            checkValue(second, "Disc 1, track 2, S")
            checkOrder(band("S"), first, second, band("A"))
            attach("Mouse scored June Glass")

            moveUpAfterScore(second, to: 0, evidence: "Option-Up after mouse score")
            checkOrder(band("S"), second, first, band("A"))

            selectLongAlbum()
            app.typeKey(.space, modifierFlags: [])
            XCTAssertFalse(choice("S").exists)
            attach("Switched albums after track reorder")
        }

        func testMouseScoreKeepsFocusOnTheChosenDiscAcrossTiers() {
            selectLongAlbum()
            let first = track(1, named: "North Signal")
            let second = track(1, disc: 2, named: "North Signal")
            checkOrder(band("S"), first, second, band("A"))
            second.click()
            choose("A")
            checkValue(second, "Disc 2, track 1, A")
            checkOrder(band("A"), track(2), first, second, band("B"))
            attach("Mouse scored second North Signal")

            moveUpAfterScore(second, to: 1, evidence: "Option-Up on second North Signal")
            checkOrder(band("A"), track(2), second, first, band("B"))
        }

        private func moveUpAfterScore(_ song: XCUIElement, to index: Int, evidence: String) {
            app.typeKey(.upArrow, modifierFlags: .option)
            let row = tracks.buttons.element(boundBy: index)
            let moved = row.wait(for: \.identifier, toEqual: song.identifier, timeout: 3)
            attach(evidence)
            XCTAssertTrue(moved, "Expected \(song.identifier) at index \(index), found \(row.identifier)")
        }

        func testTrackPickerKeyboardAndCancellation() throws {
            let song = track(1, named: "Pale Sound")
            for escape in [true, false] {
                song.click()
                checkPicker("?")
                cancelPicker(withEscape: escape)
                checkCounts("0/5", songs: 4)
                checkOrder(band("?"), song, track(2))
                attach(escape ? "Cancelled with Escape" : "Cancelled with outside click")
            }

            score("?").click()
            app.typeKey(.tab, modifierFlags: [])
            app.typeKey(.space, modifierFlags: [])
            checkPicker("?")
            try checkPickerFocus("?", named: "Keyboard opened picker")
            app.typeKey(.leftArrow, modifierFlags: [])
            try checkPickerFocus("D", named: "Keyboard preview D")
            app.typeKey(.space, modifierFlags: [])
            checkDismissed()

            func checkScoredRow() {
                checkCounts("1/5", songs: 5)
                checkValue(song, "Disc 1, track 1, D")
                checkOrder(band("D"), song, band("?"), track(2))
                XCTAssertTrue(score("?").isSelected)
            }
            checkScoredRow()
            attach("Keyboard scored track")

            app.typeKey(.space, modifierFlags: [])
            checkPicker("D")
            app.typeKey(.leftArrow, modifierFlags: [])
            try checkPickerFocus("C", named: "Before Escape")
            cancelPicker(withEscape: true)
            checkScoredRow()

            app.typeKey(.space, modifierFlags: [])
            checkPicker("D")
            app.typeKey(.rightArrow, modifierFlags: [])
            try checkPickerFocus("?", named: "Keyboard preview clear")
            app.typeKey(.space, modifierFlags: [])
            checkDismissed()
            checkCounts("0/5", songs: 4)
            checkValue(song, "Disc 1, track 1, Unrated")
            checkOrder(band("?"), song, track(2))
            XCTAssertTrue(score("?").isSelected)
            attach("Keyboard cleared track")
        }

        func testRepeatedRecordingMovesBothPositionsAndCountsOnce() {
            selectLongAlbum()
            let first = track(1, named: "North Signal")
            let second = track(1, disc: 2, named: "North Signal")
            checkCounts("5/24", songs: 4)
            checkOrder(band("S"), first, second, band("A"))

            second.click()
            checkPicker("S")
            choose("?")
            checkCounts("3/24", songs: 3)
            checkValue(first, "Disc 1, track 1, Unrated")
            checkValue(second, "Disc 2, track 1, Unrated")
            checkOrder(band("?"), first, track(5), track(12), second, track(2, disc: 2))
            attach("Both positions cleared")

            first.click()
            checkPicker("?")
            choose("C")
            checkCounts("5/24", songs: 4)
            checkValue(first, "Disc 1, track 1, C")
            checkValue(second, "Disc 2, track 1, C")
            checkOrder(band("C"), first, second, band("D"))
            XCTAssertTrue(score("B").isSelected)
            attach("Both positions scored C")
        }

        func testNarrowTrackPickerOnWrappedTitleAndLastRow() throws {
            selectLongAlbum()
            resize(to: CGSize(width: 360, height: 600))
            let title = "The Distance Between the Lighthouse and the Last Light on the Shore"
            let song = track(5, named: title)
            tracks.scroll(byDeltaX: 0, deltaY: tracks.frame.midY - song.frame.midY)
            XCTAssertTrue(song.wait(for: \.isHittable, toEqual: true, timeout: 3))
            XCTAssertGreaterThan(song.frame.height, track(6).frame.height)
            attach("Narrow wrapped title")
            song.click()
            checkPicker("?", evidence: "Narrow track picker")
            choose("D")
            checkCounts("6/24", songs: 5)
            checkOrder(band("D"), track(4), song, band("?"))
            attach("Narrow track scored D")

            XCTAssertTrue(song.isHittable)
            song.click()
            checkPicker("D")
            app.typeKey(.leftArrow, modifierFlags: [])
            try checkPickerFocus("C", named: "Before outside click")
            cancelPicker(withEscape: false)
            checkCounts("6/24", songs: 5)
            checkValue(song, "Disc 1, track 5, D")
            checkOrder(band("D"), track(4), song, band("?"))

            resize(to: CGSize(width: 360, height: 480))
            let last = track(12, disc: 2, named: "Terminal Violet")
            tracks.scroll(byDeltaX: 0, deltaY: tracks.frame.midY - last.frame.midY)
            XCTAssertTrue(last.wait(for: \.isHittable, toEqual: true, timeout: 3))
            attach("Minimum last row")
            last.click()
            checkPicker("?", evidence: "Minimum last row picker")
            cancelPicker(withEscape: true)
            XCTAssertTrue(last.isHittable)
            attach("Minimum last row after Escape")
            app.typeKey(.space, modifierFlags: [])
            XCTAssertTrue(choice("?").wait(for: \.isSelected, toEqual: true, timeout: 3))
            cancelPicker(withEscape: true)
            checkCounts("6/24", songs: 5)
            XCTAssertTrue(score("B").isSelected)
        }

        func choice(_ name: String) -> XCUIElement {
            app.buttons["track.score.\(name)"]
        }

        private var picker: XCUIElement {
            app.popovers.containing(.button, identifier: "track.score.S").firstMatch
        }

        private func checkPickerFocus(_ expected: String, named name: String) throws {
            let screenshot = attach(name, element: picker)
            XCTAssertEqual(try focusedScores(in: screenshot, picker: picker), [expected], name)
        }

        private func checkPicker(_ selected: String, evidence: String? = nil) {
            XCTAssertTrue(choice(selected).wait(for: \.isSelected, toEqual: true, timeout: 3))
            XCTAssertEqual(scores.filter { choice($0).isSelected }, [selected])
            let buttons = scores.map { choice($0) }
            for button in buttons {
                XCTAssertTrue(button.isHittable, button.identifier)
                XCTAssertFalse(button.label.isEmpty && button.title.isEmpty, button.identifier)
            }
            let frames = buttons.map(\.frame)
            for (left, right) in zip(frames, frames.dropFirst()) {
                XCTAssertLessThanOrEqual(left.maxX, right.minX)
                XCTAssertEqual(left.midY, right.midY, accuracy: 1)
            }
            if let evidence {
                XCTAssertTrue(picker.exists)
                attach(evidence, element: picker)
            }
        }

        func choose(_ name: String) {
            let button = choice(name)
            XCTAssertTrue(button.wait(for: \.isHittable, toEqual: true, timeout: 3))
            button.click()
            checkDismissed()
        }

        private func cancelPicker(withEscape escape: Bool) {
            if escape {
                app.typeKey(.escape, modifierFlags: [])
            } else {
                app.staticTexts["Glass Meridian"].click()
            }
            checkDismissed()
        }

        private func checkDismissed() {
            let button = choice("S")
            XCTAssertTrue(!button.exists || button.waitForNonExistence(timeout: 3))
        }

        func checkCounts(_ progress: String, songs: Int) {
            for text in ["\(progress) rated", "2 albums \u{00B7} \(songs) songs rated"] {
                let label = window.staticTexts[text]
                XCTAssertTrue(label.exists || label.waitForExistence(timeout: 3), text)
            }
        }

        func checkValue(_ row: XCUIElement, _ expected: String) {
            let value = NSPredicate(format: "value == %@", expected)
            wait(for: [XCTNSPredicateExpectation(predicate: value, object: row)], timeout: 3)
        }

        func checkOrder(_ rows: XCUIElement...) {
            let centers = rows.map(\.frame.midY)
            for (upper, lower) in zip(centers, centers.dropFirst()) {
                XCTAssertLessThan(upper, lower, "Row centers: \(centers)")
            }
        }
    }
#endif
