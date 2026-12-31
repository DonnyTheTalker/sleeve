#if DEBUG
    import AppKit
    import XCTest

    final class AlbumWorkspaceUITests: XCTestCase {
        @MainActor private lazy var app = XCUIApplication()
        @MainActor private lazy var window = app.windows.firstMatch
        @MainActor private lazy var tracks = window.scrollViews["album.tracks"]
        private let grades = ["S", "A", "B", "C", "D", "?"]

        @MainActor
        override func setUp() async throws {
            continueAfterFailure = false
            app.launchArguments = ["-ApplePersistenceIgnoreState", "YES"]
            app.launchEnvironment["SLEEVE_UI_TEST"] = "album"
            app.launch()
            XCTAssertTrue(app.wait(for: .runningForeground, timeout: 5))
            XCTAssertTrue(window.staticTexts["Glass Meridian"].waitForExistence(timeout: 5))
            if window.frame.width < 900 || window.frame.height < 600 {
                resize(to: CGSize(width: 900, height: 600))
            }
            XCTAssertTrue(window.buttons["album.select.1"].waitForExistence(timeout: 3))
            XCTAssertTrue(grade("?").wait(for: \.isEnabled, toEqual: true, timeout: 5))
        }

        @MainActor
        func testAlbumGradeIsIndependentOfTracksAndOtherAlbums() {
            XCTAssertTrue(window.staticTexts["Tidal Print"].exists)
            XCTAssertTrue(window.staticTexts["2016"].exists)
            XCTAssertTrue(window.staticTexts["0/5 rated"].exists)
            let titles = ["Pale Sound", "June Glass", "Split Level", "Blue Quay", "Salt Index"]
            let rows = tracks.staticTexts.allElementsBoundByIndex.map {
                $0.label.isEmpty ? $0.value as? String ?? "" : $0.label
            }
            XCTAssertEqual(rows, grades + titles)
            checkGrade("?", named: "Initial")

            func revisit(expecting value: String) {
                selectLongAlbum()
                window.buttons["album.select.0"].click()
                XCTAssertTrue(window.staticTexts["0/5 rated"].waitForExistence(timeout: 3))
                checkGrade(value, named: "Returned - \(value)")
            }

            for value in ["A", "C", "?", "S", "D", "?"] {
                grade(value).click()
                checkGrade(value, named: "Album grade - \(value)")
                XCTAssertTrue(window.staticTexts["0/5 rated"].exists)
                if value == "C" || value == "?" { revisit(expecting: value) }
            }
        }

        @MainActor
        func testAccessibleDeskControls() throws {
            let name = "Album workspace"
            let workspace = window.children(matching: .group).children(matching: .group)[name]
            XCTAssertTrue(workspace.exists)
            let controls = grades.map { "album.grade.\($0)" }
                + ["album.select.0", "album.select.1", "Previous album", "Next album"]
            for control in controls {
                XCTAssertFalse(workspace.buttons[control].label.isEmpty, control)
            }

            try app.performAccessibilityAudit(for: [.action, .sufficientElementDescription]) { issue in
                // macOS also flags the disabled hosting group on the unmodified library chooser.
                guard issue.auditType == .sufficientElementDescription, let host = issue.element,
                      host.elementType == .group, !host.isEnabled, host.frame == self.window.frame,
                      host.identifier.isEmpty, host.label.isEmpty, host.title.isEmpty,
                      host.children(matching: .any).count == 1 else { return false }
                return host.children(matching: .group)[name].exists
            }
        }

        @MainActor
        func testSpaceActivatesTheFocusedGradeAndRelaunchResetsTheDemo() {
            grade("A").click()
            checkGrade("A", named: "Before Tab")
            app.typeKey(.tab, modifierFlags: [])
            attach("Keyboard focus")
            app.typeKey(.space, modifierFlags: [])
            checkGrade("B", named: "After Space")

            app.terminate()
            app.launch()
            XCTAssertTrue(app.wait(for: .runningForeground, timeout: 5))
            XCTAssertTrue(window.staticTexts["0/5 rated"].waitForExistence(timeout: 5))
            checkGrade("?", named: "Relaunched")
        }

        @MainActor
        func testReadingPositionSurvivesLayoutChanges() throws {
            let area = try XCTUnwrap(NSScreen.main).visibleFrame
            try XCTSkipUnless(area.width >= 1080, "The sidebar breakpoint needs a 1080-point work area")
            if window.frame.width < 1080 {
                resize(to: CGSize(width: min(area.width, 1120), height: window.frame.height))
            }
            selectLongAlbum()
            let original = window.frame.size
            XCTAssertGreaterThanOrEqual(original.width, 1080)
            XCTAssertLessThan(window.buttons["album.select.0"].frame.maxX, grade("S").frame.minX)
            // Keep the compact viewport short enough not to reach the end of the list.
            let height = min(768, original.height)
            let song = tracks.staticTexts["Night Mooring"]
            let row = tracks.staticTexts["Static Buoy"].frame.midY - tracks.staticTexts["Wash Line"].frame.midY
            func offset() -> CGFloat { song.frame.midY - tracks.frame.minY }
            tracks.scroll(byDeltaX: 0, deltaY: 1.5 * row - offset())
            let start = offset()
            attach("Reading - wide")
            XCTAssertEqual(start, 1.5 * row, accuracy: row)

            var offsets: [CGFloat] = []
            for width in [900, 390, 900, original.width] {
                resize(to: CGSize(width: width, height: width == original.width ? original.height : height))
                attach("Reading - \(offsets.count + 1) - \(Int(width))")
                offsets.append(offset())
                if width == 390 {
                    XCTAssertGreaterThan(tracks.frame.minY, grade("S").frame.maxY)
                } else if width == 900 {
                    XCTAssertLessThan(window.buttons["album.select.0"].frame.maxY, tracks.frame.minY)
                    XCTAssertGreaterThan(tracks.frame.minX, grade("?").frame.maxX)
                }
                XCTAssertGreaterThan(tracks.staticTexts["Terminal Violet"].frame.minY, tracks.frame.maxY)
            }
            for value in offsets {
                XCTAssertEqual(value, start, accuracy: row, "Night Mooring offsets: \(offsets)")
            }
        }

        @MainActor
        func testLongAlbumScrollsIndependentlyThroughResize() {
            let original = window.frame.size
            selectLongAlbum()
            XCTAssertTrue(window.staticTexts["Where the Last Ferries Disappear Beyond the Breakwater"].exists)
            XCTAssertEqual(tracks.staticTexts.matching(identifier: "North Signal").count, 2)
            checkGrade("B", named: "Long album")
            resize(to: CGSize(width: 900, height: 600))
            attach("Compact")
            resize(to: CGSize(width: 390, height: 600))
            checkGrade("B", named: "Narrow")
            resize(to: CGSize(width: 360, height: 480))
            XCTAssertGreaterThanOrEqual(window.frame.height, 480)
            XCTAssertLessThan(window.frame.height, 540)
            XCTAssertTrue(grades.allSatisfy { grade($0).isHittable })
            checkGrade("B", named: "Minimum")

            let last = tracks.staticTexts["Terminal Violet"]
            XCTAssertFalse(last.isHittable)
            let fixed = grade("S").frame
            tracks.scroll(byDeltaX: 0, deltaY: -5000)
            XCTAssertTrue(last.wait(for: \.isHittable, toEqual: true, timeout: 3))
            XCTAssertEqual(grade("S").frame, fixed)
            attach("Scrolled")
            grade("S").click()
            checkGrade("S", named: "Minimum graded")
            resize(to: original)
            checkGrade("S", named: "Restored")
            XCTAssertTrue(window.staticTexts["5/24 rated"].exists)
            XCTAssertTrue(last.wait(for: \.isHittable, toEqual: true, timeout: 3))
        }

        @MainActor
        private func selectLongAlbum() {
            window.buttons["album.select.1"].click()
            XCTAssertTrue(window.staticTexts["5/24 rated"].waitForExistence(timeout: 3))
            XCTAssertTrue(grade("B").isSelected)
        }

        @MainActor
        private func grade(_ name: String) -> XCUIElement {
            window.buttons["album.grade.\(name)"]
        }

        @MainActor
        private func checkGrade(_ expected: String, named name: String) {
            XCTAssertTrue(grade(expected).wait(for: \.isSelected, toEqual: true, timeout: 3))
            XCTAssertEqual(grades.filter { grade($0).isSelected }, [expected])
            attach(name)
        }

        @MainActor
        private func resize(to size: CGSize) {
            let frame = window.frame
            guard frame.size != size else { return }
            let corner = window.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 1))
                .withOffset(CGVector(dx: -3, dy: -3))
            let offset = CGVector(dx: size.width - frame.width, dy: size.height - frame.height)
            corner.click(forDuration: 0.1, thenDragTo: corner.withOffset(offset))
            XCTAssertEqual(window.frame.width, size.width, accuracy: 2)
        }

        @MainActor
        private func attach(_ name: String) {
            let attachment = XCTAttachment(screenshot: window.screenshot(), quality: .original)
            attachment.name = "Desk - \(name)"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }
#endif
