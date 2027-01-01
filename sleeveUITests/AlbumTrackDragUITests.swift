#if DEBUG
    import XCTest

    @MainActor
    extension AlbumWorkspaceUITests {
        func testTrackDragReordersBothWaysAndRestoresEditionOrder() throws {
            grade("A").click()
            XCTAssertTrue(grade("A").wait(for: \.isSelected, toEqual: true, timeout: 3))
            checkCounts("0/5", songs: 4)
            captureDesk("Before track drag")

            drag(track(2), to: point(band("S")))
            checkCounts("1/5", songs: 5)
            checkOrder(band("S"), track(2), band("A"))
            drag(track(1), to: point(band("S")))
            checkCounts("2/5", songs: 6)
            checkOrder(band("S"), track(2), track(1), band("A"))
            try drag(track(3), to: dropBar("S"))
            checkCounts("3/5", songs: 7)
            checkOrder(band("S"), track(2), track(1), track(3), band("A"))

            reorder(track(3), over: track(1), at: 0.25)
            checkOrder(band("S"), track(2), track(3), track(1), band("A"))
            reorder(track(2), over: track(3), at: 0.75)
            checkOrder(band("S"), track(3), track(2), track(1), band("A"))
            drag(track(3), to: point(band("S")))
            checkOrder(band("S"), track(3), track(2), track(1), band("A"))
            captureDesk("Manual order in S")

            selectLongAlbum()
            window.buttons["album.select.0"].click()
            checkCounts("3/5", songs: 7)
            XCTAssertTrue(grade("A").isSelected)
            checkOrder(band("S"), track(3), track(2), track(1), band("A"))
            captureDesk("Returned to manual order in S")

            drag(track(2), to: point(track(4), at: 0.75))
            checkCounts("2/5", songs: 6)
            checkOrder(band("?"), track(2), track(4), track(5))
            try drag(track(1), to: dropBar("?"))
            checkCounts("1/5", songs: 5)
            checkOrder(band("?"), track(1), track(2), track(4), track(5))
            drag(track(3), to: point(band("?")))
            checkCounts("0/5", songs: 4)
            checkOrder(band("?"), track(1), track(2), track(3), track(4), track(5))
            XCTAssertTrue(grade("A").isSelected)
            captureDesk("Edition order restored")
        }

        func testTrackDragInsertsBetweenRatedRowsAcrossTiers() throws {
            for (index, tier) in ["B", "B", "A", "D"].enumerated() {
                let position = index + 1
                try drag(track(position), to: dropBar(tier))
                checkValue(track(position), "Disc 1, track \(position), \(tier)")
            }
            checkOrder(band("A"), track(3), band("B"), track(1), track(2), band("C"), band("D"), track(4))

            drag(track(3), to: point(track(2), at: 0.25))
            checkValue(track(3), "Disc 1, track 3, B")
            checkOrder(band("B"), track(1), track(3), track(2), band("C"), band("D"), track(4))
            drag(track(4), to: point(track(1), at: 0.75))
            checkValue(track(4), "Disc 1, track 4, B")
            checkOrder(band("B"), track(1), track(4), track(3), track(2), band("C"))
            checkCounts("4/5", songs: 8)
            XCTAssertTrue(grade("?").isSelected)
            captureDesk("Tracks inserted before and after")
        }

        func testTrackDragOutsideCancelsAndPreservesClickAndKeyboard() {
            let song = track(1, named: "Pale Sound")
            drag(song, to: point(grade("A")))
            checkCounts("0/5", songs: 4)
            checkOrder(band("?"), song, track(2), track(3), track(4), track(5))
            XCTAssertTrue(grade("?").isSelected)
            captureDesk("Cancelled outside track pane")

            song.click()
            XCTAssertTrue(choice("?").wait(for: \.isSelected, toEqual: true, timeout: 3))
            choose("D")
            checkValue(song, "Disc 1, track 1, D")
            checkOrder(band("D"), song, band("?"))
            grade("?").click()
            app.typeKey(.tab, modifierFlags: [])
            app.typeKey(.space, modifierFlags: [])
            XCTAssertTrue(choice("D").wait(for: \.isSelected, toEqual: true, timeout: 3))
            app.typeKey(.rightArrow, modifierFlags: [])
            app.typeKey(.space, modifierFlags: [])
            checkValue(song, "Disc 1, track 1, Unrated")
            XCTAssertFalse(choice("S").exists)
            checkCounts("0/5", songs: 4)
            checkOrder(band("?"), song, track(2))
            captureDesk("Keyboard clear after cancelled drag")
        }

        func testTrackDragReordersOneOccurrenceAndClearsBoth() throws {
            selectLongAlbum()
            let first = track(1, named: "North Signal")
            let second = track(1, disc: 2, named: "North Signal")
            checkOrder(band("S"), first, second, band("A"))
            reorder(second, over: first, at: 0.25)
            checkOrder(band("S"), second, first, band("A"))
            checkCounts("5/24", songs: 4)

            try drag(first, to: dropBar("C"))
            checkValue(first, "Disc 1, track 1, C")
            checkValue(second, "Disc 2, track 1, C")
            checkCounts("5/24", songs: 4)
            try drag(second, to: dropBar("?"))
            checkCounts("3/24", songs: 3)
            checkValue(first, "Disc 1, track 1, Unrated")
            checkValue(second, "Disc 2, track 1, Unrated")
            checkOrder(band("?"), first, track(5), track(12), second, track(2, disc: 2))
            XCTAssertTrue(grade("B").isSelected)
            captureDesk("Both occurrences restored across discs")
        }

        func testMinimumTrackDropBarGradesWrappedTitleIntoOffscreenTier() throws {
            selectLongAlbum()
            resize(to: CGSize(width: 360, height: 480))
            XCTAssertLessThan(window.frame.height, 540)
            let title = "The Distance Between the Lighthouse and the Last Light on the Shore"
            let song = track(5, named: title)
            tracks.scroll(byDeltaX: 0, deltaY: tracks.frame.midY - song.frame.midY)
            XCTAssertTrue(song.wait(for: \.isHittable, toEqual: true, timeout: 3))
            XCTAssertGreaterThan(song.frame.height, track(6).frame.height)
            XCTAssertLessThan(band("S").frame.maxY, tracks.frame.minY)
            captureDesk("Minimum wrapped track before drag")

            try drag(song, to: dropBar("S"))
            checkCounts("6/24", songs: 5)
            checkValue(song, "Disc 1, track 5, S")
            XCTAssertTrue(grade("B").isSelected)
            captureDesk("Minimum after offscreen drop")
            tracks.scroll(byDeltaX: 0, deltaY: 5000)
            XCTAssertTrue(band("S").wait(for: \.isHittable, toEqual: true, timeout: 3))
            checkOrder(band("S"), track(1), track(1, disc: 2), song, band("A"))
            captureDesk("Minimum appended to S")
        }

        func testShortDragInsideLastTrackDoesNotGradeOrOpenPicker() throws {
            selectLongAlbum()
            let last = track(12, disc: 2, named: "Terminal Violet")
            tracks.scroll(byDeltaX: 0, deltaY: -5000)
            XCTAssertTrue(last.wait(for: \.isHittable, toEqual: true, timeout: 3))

            // Both points are on the row, under the S cell that appears during the drag.
            let bottom = tracks.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 1))
            let start = bottom.withOffset(CGVector(dx: 0, dy: -30))
            let end = start.withOffset(CGVector(dx: 8, dy: 0))
            XCTAssertTrue(last.frame.contains(start.screenPoint))
            XCTAssertTrue(last.frame.contains(end.screenPoint))
            XCTAssertLessThan(end.screenPoint.x, tracks.frame.minX + tracks.frame.width / CGFloat(grades.count))
            drag(from: start, to: end)
            checkCounts("5/24", songs: 4)
            checkValue(last, "Disc 2, track 12, Unrated")
            checkOrder(band("?"), track(11, disc: 2), last)
            XCTAssertTrue(last.isHittable)

            // Cross the top edge of the emerging bar without leaving the same row.
            let above = bottom.withOffset(CGVector(dx: 0, dy: -42))
            let below = above.withOffset(CGVector(dx: 0, dy: 8))
            XCTAssertTrue(last.frame.contains(above.screenPoint))
            XCTAssertTrue(last.frame.contains(below.screenPoint))
            drag(from: above, to: below)
            XCTAssertEqual(last.value as? String, "Disc 2, track 12, Unrated")
            checkCounts("5/24", songs: 4)
            XCTAssertTrue(last.isHittable)

            try drag(from: start, to: dropBar("A"))
            checkCounts("6/24", songs: 5)
            checkValue(last, "Disc 2, track 12, A")
            checkOrder(band("A"), track(2), last, band("B"))
            XCTAssertTrue(grade("B").isSelected)
        }

        func testLongDragFromLastTrackIntoSameDropBarCellGradesS() {
            selectLongAlbum()
            let last = track(12, disc: 2, named: "Terminal Violet")
            tracks.scroll(byDeltaX: 0, deltaY: -5000)
            XCTAssertTrue(last.wait(for: \.isHittable, toEqual: true, timeout: 3))
            checkValue(last, "Disc 2, track 12, Unrated")

            // Travel 35 points down while staying within the first cell's horizontal bounds.
            let bottomLeft = tracks.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 1))
            let cellWidth = tracks.frame.width / CGFloat(grades.count)
            let start = bottomLeft.withOffset(CGVector(dx: 12, dy: -42))
            let end = bottomLeft.withOffset(CGVector(dx: cellWidth / 2, dy: -7))
            XCTAssertTrue(last.frame.contains(start.screenPoint))
            XCTAssertLessThan(start.screenPoint.x, tracks.frame.minX + cellWidth)
            drag(from: start, to: end)
            checkValue(last, "Disc 2, track 12, S")
            checkCounts("6/24", songs: 5)
            checkOrder(band("S"), track(1), track(1, disc: 2), last, band("A"))
            XCTAssertTrue(grade("B").isSelected)
        }

        func testOptionArrowsMoveOnlyTheFocusedOccurrenceWithinItsTier() {
            selectLongAlbum()
            let first = track(1, named: "North Signal")
            let second = track(1, disc: 2, named: "North Signal")
            let third = track(2)
            drag(third, to: point(band("S")))
            checkValue(third, "Disc 1, track 2, S")
            checkOrder(band("S"), first, second, third, band("A"))

            func move(_ key: XCUIKeyboardKey, to index: Int) {
                app.typeKey(key, modifierFlags: .option)
                // The list can scroll to keep the focused occurrence visible.
                let row = tracks.buttons.element(boundBy: index)
                XCTAssertTrue(row.wait(for: \.identifier, toEqual: second.identifier, timeout: 3))
            }

            second.click()
            XCTAssertTrue(choice("S").wait(for: \.isSelected, toEqual: true, timeout: 3))
            app.typeKey(.escape, modifierFlags: [])
            XCTAssertTrue(choice("S").waitForNonExistence(timeout: 3))
            move(.upArrow, to: 0)
            checkOrder(band("S"), second, first, third, band("A"))

            // No refocus between keys, including at the tier boundaries.
            move(.upArrow, to: 0)
            checkOrder(band("S"), second, first, third, band("A"))
            move(.downArrow, to: 1)
            checkOrder(band("S"), first, second, third, band("A"))
            move(.downArrow, to: 2)
            checkOrder(band("S"), first, third, second, band("A"))
            move(.downArrow, to: 2)
            checkOrder(band("S"), first, third, second, band("A"))
            move(.upArrow, to: 1)
            checkOrder(band("S"), first, second, third, band("A"))
            checkCounts("5/24", songs: 4)
            XCTAssertTrue(grade("B").isSelected)
        }

        private func captureDesk(_ name: String) {
            guard app.state == .runningForeground, window.isHittable, window.staticTexts["Glass Meridian"].exists else {
                return XCTFail("Expected the foreground demo window before capture")
            }
            attach(name, element: window)
        }

        private func point(_ element: XCUIElement, at height: CGFloat = 0.5) -> XCUICoordinate {
            XCTAssertTrue(element.wait(for: \.isHittable, toEqual: true, timeout: 3))
            return element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: height))
        }

        private func dropBar(_ name: String) throws -> XCUICoordinate {
            // The six targets appear only after mouse-down. Aim relative to the visible pane.
            let index = try XCTUnwrap(grades.firstIndex(of: name))
            let center = (CGFloat(index) + 0.5) / CGFloat(grades.count)
            return tracks.coordinate(withNormalizedOffset: CGVector(dx: center, dy: 1))
                .withOffset(CGVector(dx: 0, dy: -20))
        }

        private func drag(_ song: XCUIElement, to destination: XCUICoordinate) {
            XCTAssertTrue(song.wait(for: \.isHittable, toEqual: true, timeout: 3))
            let start = song.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5))
            drag(from: start, to: destination)
        }

        private func drag(from start: XCUICoordinate, to destination: XCUICoordinate) {
            start.click(forDuration: 0.1, thenDragTo: destination)
            XCTAssertFalse(choice("S").exists)
            let bar = window.staticTexts["album.drop.S"]
            XCTAssertTrue(!bar.exists || bar.waitForNonExistence(timeout: 3))
        }

        private func reorder(_ song: XCUIElement, over anchor: XCUIElement, at height: CGFloat) {
            // These adjacent single-line rows swap places without a grade or count change.
            let center = anchor.frame.midY
            drag(song, to: point(anchor, at: height))
            XCTAssertTrue(song.wait(for: \.frame.midY, toEqual: center, timeout: 3))
        }
    }
#endif
