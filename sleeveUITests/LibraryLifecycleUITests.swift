#if DEBUG
    import XCTest

    final class LibraryLifecycleUITests: XCTestCase {
        @MainActor private lazy var app = XCUIApplication()

        @MainActor
        func testReopensCreatedLibraryAfterQuit() throws {
            let original = try createLibrary()
            XCTAssertTrue(window.staticTexts["No artists yet"].waitForExistence(timeout: 10))
            try quitAndReopen(original)
            XCTAssertTrue(window.staticTexts["No artists yet"].waitForExistence(timeout: 10))
            try quit()
        }

        @MainActor
        func testReopensAlbumGradesAndManualOrderAfterQuit() throws {
            let original = try createLibrary(seedAlbum: true)
            checkTile("0/3", "0/2", filter: "", capture: "Artists before rating")
            openAlbum(.soundLines)
            XCTAssertTrue(window.buttons["album.grade.?"].isSelected)
            XCTAssertTrue(window.staticTexts["0/3 rated"].exists)
            capture("Unrated album")

            try useEnglishKeyboard()
            setAlbumGrade("A")
            gradeTrackS(1)
            gradeTrackS(2)
            XCTAssertLessThan(track(1).frame.midY, track(2).frame.midY)
            app.typeKey(.upArrow, modifierFlags: .option)
            checkSavedRatings()
            capture("Reordered before quit")
            try quitAndReopen(original)
            checkTile("A", "0/2", filter: "", capture: "Artists after reopen")
            openAlbum(.soundLines)
            checkSavedRatings()
            capture("Reordered after reopen")
            try quit()
        }

        @MainActor
        func testFilteredAlbumsRefreshOnReturnAndReopenIndependently() throws {
            let original = try createLibrary(seedAlbum: true)
            try filterPaperCoast()

            openAlbum(.soundLines)
            gradeTrackS(1)
            backToArtists()
            checkTile("1/3", "0/2", filter: "coast", capture: "Track progress")

            openAlbum(.soundLines)
            setAlbumGrade("A")
            backToArtists()
            checkTile("A", "0/2", filter: "coast", capture: "Grade replaces progress")

            openAlbum(.soundLines)
            XCTAssertTrue(window.buttons["album.grade.A"].isSelected)
            setAlbumGrade("?")
            backToArtists()
            checkTile("1/3", "0/2", filter: "coast", capture: "Cleared grade restores progress")

            openAlbum(.across)
            XCTAssertTrue(window.buttons["album.grade.?"].isSelected)
            XCTAssertTrue(window.staticTexts["0/2 rated"].exists)
            setAlbumGrade("B")
            capture("Second album graded")
            backToArtists()
            checkTile("1/3", "B", filter: "coast", capture: "Independent grades")
            try quitAndReopen(original)
            checkTile("1/3", "B", filter: "", capture: "Progress and grade after reopen")
            openAlbum(.across)
            XCTAssertTrue(window.buttons["album.grade.B"].isSelected)
            XCTAssertTrue(window.staticTexts["0/2 rated"].exists)
            backToArtists()
            XCTAssertTrue(window.staticTexts["Signal Tower"].waitForExistence(timeout: 5))
            try quit()
        }

        @MainActor func testManualAlbumCancelAndReenter() throws {
            let original = try startDraft()
            enter("title", " ")
            XCTAssertFalse(app.buttons["manual.save"].isEnabled)
            app.typeKey("a", modifierFlags: .command)
            let title = String(repeating: "w", count: 35)
            enter("title", title, focused: true)
            fitArtistTiles(width: 360, exact: true)
            XCTAssertTrue(app.buttons["manual.save"].isEnabled)
            capture("Manual narrow overflow")
            enter("artistName", "ash", after: "manual.newArtist")
            app.typeKey(.escape, modifierFlags: [])
            XCTAssertTrue(app.textFields["manual.artistName"].waitForNonExistence(timeout: 5))
            let fields = [app.textFields["manual.title"], app.textFields["manual.track.1.1.title"]]
            XCTAssertEqual(fields.map { $0.value as? String }, [title, "low"])
            app.buttons["manual.cancel"].click()
            XCTAssertTrue(window.staticTexts["No artists yet"].waitForExistence(timeout: 5))
            capture("Manual cancelled")
            app.buttons["manual.add"].click()
            XCTAssertTrue(app.buttons["manual.save"].waitForExistence(timeout: 5))
            XCTAssertEqual(fields.map { $0.value as? String }, ["", ""])
            capture("Manual re-entered")
            app.typeKey(.escape, modifierFlags: [])
            XCTAssertTrue(app.buttons["manual.save"].waitForNonExistence(timeout: 5))
            try quitAndReopen(original)
            XCTAssertTrue(window.staticTexts["No artists yet"].waitForExistence(timeout: 10))
            try quit()
        }

        @MainActor func testManualAlbumsAfterQuit() throws {
            let original = try startDraft()
            enter("title", "arc")
            enter("track.1.2.title", "1979", after: "manual.addTrack.1", focused: true)
            enter("track.2.1.title", "ebb", after: "Move track 2 on disc 1 up", "manual.addDisc")
            capture("Manual wide")
            fitArtistTiles(width: 840, exact: true)
            capture("Manual stacked")
            app.buttons["manual.save"].click()
            checkManualTracks()
            capture("Manual saved")
            gradeTrackS(1)
            backToArtists()
            XCTAssertTrue(window.staticTexts["iris"].waitForExistence(timeout: 5))
            capture("Manual nonempty")
            enter("title", "sea", after: "manual.add", "manual.chooseArtist", "iris")
            enter("year", "2008")
            enter("track.1.1.title", "new")
            enter("track.1.1.duration", "1:23")
            app.buttons["manual.save"].click()
            XCTAssertTrue(window.staticTexts["sea"].waitForExistence(timeout: 10))
            try quitAndReopen(original)
            XCTAssertTrue(window.staticTexts["1 artist"].waitForExistence(timeout: 10))
            let (sea, arc) = (window.buttons["sea, 2008"], window.buttons["arc"])
            XCTAssertEqual([sea, arc].map { $0.value as? String }, ["0/1", "1/3"])
            XCTAssertLessThan(sea.frame.midY, arc.frame.midY)
            capture("Manual reopened")
            arc.click()
            checkManualTracks()
            XCTAssertEqual(track(1).value as? String, "Disc 1, track 1, S")
            try quit()
        }

        @MainActor
        func testAlbumListScrollsIndependently() throws {
            let original = try createLibrary(seedAlbum: true)
            try quitAndReopen(original)
            XCTAssertTrue(window.textFields["Filter artists"].waitForExistence(timeout: 10))
            fitArtistTiles(exact: true)

            let neighbor = window.buttons[Album.soundLines.identifier]
            let list = window.scrollViews.descendants(matching: .scrollView).element
            let first = list.buttons[Album.beacon.identifier]
            let third = list.buttons["Beacon 3, 2013"]
            let last = list.buttons[Album.afterlight.identifier]
            XCTAssertTrue(neighbor.wait(for: \.isHittable, toEqual: true, timeout: 10))
            XCTAssertTrue(first.wait(for: \.isHittable, toEqual: true, timeout: 5))
            let anchor = neighbor.frame
            let viewport = list.frame
            let bounds = viewport.insetBy(dx: -1, dy: -1)
            let row = first.frame
            XCTAssertEqual(row.midY, anchor.midY, accuracy: 1)
            XCTAssertEqual(viewport.height, 5 * row.height, accuracy: 1)
            XCTAssertTrue(bounds.contains(row))
            XCTAssertEqual(row.minY, viewport.minY, accuracy: 1)
            XCTAssertEqual(third.frame.minY, viewport.minY + 2 * row.height, accuracy: 1)
            // A clipped lazy row can remain hittable in the accessibility tree.
            if last.exists {
                XCTAssertGreaterThanOrEqual(last.frame.minY, viewport.maxY - 1)
            }
            capture("Before scrolling Signal Tower")

            list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).hover()
            list.scroll(byDeltaX: 0, deltaY: -3 * row.height)
            let revealed = last.wait(for: \.isHittable, toEqual: true, timeout: 5)
            capture("Signal Tower scrolled beside Paper Coast")
            XCTAssertTrue(revealed, "Afterlight should be hittable after scrolling the album list")
            XCTAssertEqual(list.frame, viewport)
            XCTAssertEqual(neighbor.frame, anchor)
            if first.exists {
                XCTAssertLessThanOrEqual(first.frame.maxY, viewport.minY + 1)
            }
            XCTAssertEqual(third.frame.minY, viewport.minY, accuracy: 1)
            let bottom = last.frame
            XCTAssertTrue(bounds.contains(bottom))
            XCTAssertEqual(bottom.height, row.height, accuracy: 1)
            XCTAssertEqual(bottom.maxY, viewport.maxY, accuracy: 1)
            XCTAssertEqual(last.label.isEmpty ? last.title : last.label, Album.afterlight.rawValue)
            openAlbum(.afterlight)
            XCTAssertTrue(window.staticTexts["Signal Tower"].exists)
            capture("Afterlight opened from Signal Tower")
            try quit()
        }
    }

    @MainActor
    private extension LibraryLifecycleUITests {
        var window: XCUIElement { app.windows.firstMatch }
        var tracks: XCUIElement { window.scrollViews["album.tracks"] }

        func createLibrary(seedAlbum: Bool = false) throws -> UUID {
            continueAfterFailure = false
            app.launchArguments = ["-ApplePersistenceIgnoreState", "YES"]
            app.launchEnvironment["SLEEVE_UI_TEST"] = "lifecycle"
            app.launchEnvironment["SLEEVE_UI_TEST_SESSION"] = UUID().uuidString
            app.launchEnvironment["SLEEVE_UI_TEST_SEED_ALBUM"] = seedAlbum ? "1" : nil
            launch()
            XCTAssertTrue(window.staticTexts["Choose Library"].waitForExistence(timeout: 10))
            window.buttons["New Library…"].click()
            return try openedLibraryID()
        }

        func quitAndReopen(_ original: UUID) throws {
            try quit()
            app.launchEnvironment["SLEEVE_UI_TEST_SEED_ALBUM"] = nil
            app.launchEnvironment["SLEEVE_UI_TEST"] = "lifecycle-reopen"
            launch()
            XCTAssertEqual(try openedLibraryID(), original)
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

        enum Album: String {
            case soundLines = "Sound Lines"
            case across = "Across the Water Beyond the Last Lighthouse"
            case beacon = "Beacon 1"
            case afterlight = "Afterlight"

            var identifier: String {
                switch self {
                case .soundLines: "library.album.D5A3FF38-4058-4A66-B56F-20346ABFA07E"
                case .across: "library.album.04A7ED3A-0C09-45D6-A529-75BA4444D290"
                case .beacon: "library.album.A725A4D9-B331-4E50-BD00-A88F27BE7444"
                case .afterlight: "library.album.BCC553D3-B8DB-4294-BDA4-BCD137CBC161"
                }
            }
        }

        func fitArtistTiles(width: CGFloat = 900, exact: Bool = false) {
            let frame = window.frame
            let size = CGSize(width: width, height: 600)
            guard frame.size != size, exact || frame.width < size.width || frame.height < size.height else { return }
            let corner = window.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 1))
                .withOffset(CGVector(dx: -3, dy: -3))
            let offset = CGVector(dx: size.width - frame.width, dy: size.height - frame.height)
            corner.click(forDuration: 0.1, thenDragTo: corner.withOffset(offset))
            if exact {
                XCTAssertEqual(window.frame.width, size.width, accuracy: 2)
                XCTAssertEqual(window.frame.height, size.height, accuracy: 2)
            }
        }

        func startDraft() throws -> UUID {
            let original = try createLibrary()
            fitArtistTiles()
            XCTAssertTrue(app.buttons["manual.add"].wait(for: \.isHittable, toEqual: true, timeout: 5))
            app.buttons["manual.add"].click()
            XCTAssertTrue(app.textFields["manual.title"].wait(for: \.isHittable, toEqual: true, timeout: 5))
            capture("Manual blank")
            try useEnglishKeyboard()
            enter("artistName", "iris", after: "manual.newArtist")
            enter("track.1.1.title", "low", after: "manual.createArtist")
            return original
        }

        func enter(_ id: String, _ text: String, after buttons: String..., focused: Bool = false) {
            for name in buttons {
                let button = app.buttons[name]
                XCTAssertTrue(button.wait(for: \.isHittable, toEqual: true, timeout: 5))
                button.click()
            }
            let field = app.textFields["manual.\(id)"]
            XCTAssertTrue(field.wait(for: \.isHittable, toEqual: true, timeout: 5))
            if !focused { field.click() }
            for key in text { app.typeKey(String(key), modifierFlags: []) }
            XCTAssertEqual(field.value as? String, text)
        }

        func checkManualTracks() {
            XCTAssertTrue(window.staticTexts["arc"].waitForExistence(timeout: 10))
            let rows = tracks.buttons.allElementsBoundByIndex.filter { $0.identifier.hasPrefix("album.track.") }
            XCTAssertEqual(rows.map(\.identifier), ["album.track.1.1", "album.track.1.2", "album.track.2.1"])
            XCTAssertEqual(rows.map { $0.label.isEmpty ? $0.title : $0.label }, ["1979", "low", "ebb"])
        }

        func filterPaperCoast() throws {
            fitArtistTiles()
            let field = window.textFields["Filter artists"]
            XCTAssertTrue(field.wait(for: \.isHittable, toEqual: true, timeout: 10))
            field.click()
            XCTAssertTrue(app.wait(for: .runningForeground, timeout: 5))
            try useEnglishKeyboard()
            for key in "lines" {
                app.typeKey(String(key), modifierFlags: [])
            }
            XCTAssertTrue(window.staticTexts["No matching artists"].waitForExistence(timeout: 5))
            XCTAssertEqual(field.value as? String, "lines")
            XCTAssertFalse(window.buttons[Album.soundLines.identifier].exists)
            XCTAssertFalse(window.buttons[Album.across.identifier].exists)
            capture("Album title does not match an artist")

            field.typeKey(.escape, modifierFlags: [])
            checkTile("0/3", "0/2", filter: "", capture: "Artists restored by Escape")
            for key in "coast" {
                app.typeKey(String(key), modifierFlags: [])
            }
            checkTile("0/3", "0/2", filter: "coast", capture: "Filtered artist")
        }

        func checkTile(_ first: String, _ second: String, filter: String, capture name: String) {
            if filter.isEmpty { fitArtistTiles() }
            for (album, value) in [(Album.soundLines, first), (Album.across, second)] {
                let row = window.buttons[album.identifier]
                XCTAssertTrue(row.wait(for: \.isHittable, toEqual: true, timeout: 10))
                let year = album == .soundLines ? 2016 : 2020
                XCTAssertEqual(row.label.isEmpty ? row.title : row.label, "\(album.rawValue), \(year)")
                XCTAssertEqual(row.value as? String, value, album.rawValue)
            }
            XCTAssertLessThan(window.buttons[Album.soundLines.identifier].frame.midY,
                              window.buttons[Album.across.identifier].frame.midY)
            XCTAssertFalse(window.staticTexts["No matching artists"].exists)
            XCTAssertEqual(window.staticTexts["Signal Tower"].exists, filter.isEmpty)
            XCTAssertEqual(window.textFields["Filter artists"].value as? String, filter)
            XCTAssertEqual(window.buttons["Clear filter"].exists, !filter.isEmpty)
            capture(name)
        }

        func openAlbum(_ album: Album) {
            window.buttons[album.identifier].click()
            XCTAssertTrue(window.buttons["album.grade.A"].wait(for: \.isHittable, toEqual: true, timeout: 10))
            XCTAssertTrue(window.staticTexts[album.rawValue].exists)
        }

        func backToArtists() {
            let back = window.buttons["Artists"]
            XCTAssertTrue(back.wait(for: \.isEnabled, toEqual: true, timeout: 5))
            back.click()
        }

        func setAlbumGrade(_ value: String) {
            let grade = window.buttons["album.grade.\(value)"]
            grade.click()
            XCTAssertTrue(grade.wait(for: \.isSelected, toEqual: true, timeout: 5))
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
