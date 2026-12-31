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
        func testAlbumGradeIsIndependentOfTracksAndOtherAlbums() throws {
            XCTAssertTrue(window.staticTexts["Tidal Print"].exists)
            XCTAssertTrue(window.staticTexts["2016"].exists)
            XCTAssertTrue(window.staticTexts["0/5 rated"].exists)
            let titles = ["Pale Sound", "June Glass", "Split Level", "Blue Quay", "Salt Index"]
            let rows = tracks.staticTexts.allElementsBoundByIndex.map {
                $0.label.isEmpty ? $0.value as? String ?? "" : $0.label
            }
            XCTAssertEqual(rows, grades + titles)
            checkGrade("?", named: "Initial")
            try checkHeaderBands()
            checkNavigation()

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
        func testAlbumRowsAndMinimumSizeMenuSwitchBothWays() {
            let original = window.frame.size
            selectLongAlbum()
            XCTAssertTrue(window.buttons["album.select.1"].isSelected)
            checkNavigation()
            resize(to: CGSize(width: 900, height: 600))
            window.buttons["album.select.0"].click()
            XCTAssertTrue(window.staticTexts["0/5 rated"].waitForExistence(timeout: 3))
            XCTAssertTrue(window.buttons["album.select.0"].isSelected)
            checkNavigation()
            grade("A").click()
            XCTAssertTrue(grade("A").wait(for: \.isSelected, toEqual: true, timeout: 3))

            resize(to: CGSize(width: 360, height: 480))
            XCTAssertLessThan(window.frame.height, 540)
            checkNavigation()
            let menu = window.descendants(matching: .any)["Albums"]
            XCTAssertTrue(menu.isHittable)
            menu.click()
            app.menuItems["Where the Last Ferries Disappear Beyond the Breakwater"].click()
            XCTAssertTrue(window.staticTexts["5/24 rated"].waitForExistence(timeout: 3))
            checkGrade("B", named: "Menu - switched to B")
            menu.click()
            app.menuItems["Tidal Print"].click()
            XCTAssertTrue(window.staticTexts["0/5 rated"].waitForExistence(timeout: 3))
            checkGrade("A", named: "Menu - returned to A")
            resize(to: original)
        }

        @MainActor
        func testSwitchingAlbumsClearsTheGradeFocusRing() throws {
            let initial = checkGrade("?", named: "Focus - initial")
            XCTAssertEqual(try focusedGrades(in: initial), [])
            grade("A").click()
            let clicked = checkGrade("A", named: "Focus - clicked A")
            XCTAssertEqual(try focusedGrades(in: clicked), ["A"])
            selectLongAlbum()
            let switched = checkGrade("B", named: "Focus - switched to B")
            let carried = try focusedGrades(in: switched)
            window.buttons["album.select.0"].click()
            XCTAssertTrue(window.staticTexts["0/5 rated"].waitForExistence(timeout: 3))
            let returned = checkGrade("A", named: "Focus - returned to A")
            XCTAssertEqual(carried, [], "Focus carried to the second album")
            XCTAssertEqual(try focusedGrades(in: returned), [], "Focus carried back to the first album")
        }

        @MainActor
        private func checkNavigation() {
            XCTAssertFalse(window.buttons["Previous album"].exists)
            XCTAssertFalse(window.buttons["Next album"].exists)
            XCTAssertFalse(window.staticTexts["01 / 02"].exists)
            XCTAssertFalse(window.staticTexts["02 / 02"].exists)
        }

        @MainActor
        func testAccessibleDeskControls() throws {
            let name = "Album workspace"
            let workspace = window.children(matching: .group).children(matching: .group)[name]
            XCTAssertTrue(workspace.exists)
            let controls = grades.map { "album.grade.\($0)" }
                + ["album.select.0", "album.select.1"]
            for control in controls {
                XCTAssertFalse(workspace.buttons[control].label.isEmpty, control)
            }

            try app.performAccessibilityAudit(for: [.action, .sufficientElementDescription]) { issue in
                guard issue.auditType == .sufficientElementDescription, let host = issue.element,
                      host.identifier.isEmpty, host.label.isEmpty, host.title.isEmpty else { return false }
                // A headless Mac can expose an empty system Touch Bar. Never suppress its controls.
                if host.elementType == .touchBar {
                    return self.app.children(matching: .touchBar).count == 1
                        && self.app.descendants(matching: .touchBar).count == 1
                        && host.children(matching: .any).count == 0
                }
                // macOS also flags the disabled hosting group on the unmodified library chooser.
                guard host.elementType == .group, !host.isEnabled, host.frame == self.window.frame,
                      host.children(matching: .any).count == 1 else { return false }
                return host.children(matching: .group)[name].exists
            }
        }

        @MainActor
        func testSpaceActivatesTheFocusedGradeAndRelaunchResetsTheDemo() throws {
            grade("A").click()
            checkGrade("A", named: "Before Tab")
            app.typeKey(.tab, modifierFlags: [])
            XCTAssertEqual(try focusedGrades(in: attach("Keyboard focus")), ["B"])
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
            let wide = area.width >= 1080
            if wide, window.frame.width < 1080 {
                resize(to: CGSize(width: min(area.width, 1120), height: window.frame.height))
            } else if !wide {
                resize(to: CGSize(width: 900, height: window.frame.height))
            }
            selectLongAlbum()
            let original = window.frame.size
            if wide {
                XCTAssertGreaterThanOrEqual(original.width, 1080)
                XCTAssertLessThan(window.buttons["album.select.0"].frame.maxX, grade("S").frame.minX)
            }
            // Keep the compact viewport short enough not to reach the end of the list.
            let height = min(768, original.height)
            let song = tracks.staticTexts["Night Mooring"]
            let row = tracks.staticTexts["Static Buoy"].frame.midY - tracks.staticTexts["Wash Line"].frame.midY
            func offset() -> CGFloat { song.frame.midY - tracks.frame.minY }
            tracks.scroll(byDeltaX: 0, deltaY: 1.5 * row - offset())
            let start = offset()
            attach(wide ? "Reading - wide" : "Reading - compact")
            XCTAssertEqual(start, 1.5 * row, accuracy: row)

            var offsets: [CGFloat] = []
            let widths: [CGFloat] = wide ? [900, 390, 900, original.width] : [390, original.width]
            for width in widths {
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
            let first = tracks.staticTexts.matching(identifier: "North Signal").firstMatch
            XCTAssertLessThan(tracks.staticTexts["S"].frame.maxY, first.frame.minY)
            checkGrade("B", named: "Long album")
            checkNavigation()
            resize(to: CGSize(width: 900, height: 600))
            checkNavigation()
            attach("Compact")
            resize(to: CGSize(width: 390, height: 600))
            checkNavigation()
            checkGrade("B", named: "Narrow")
            resize(to: CGSize(width: 360, height: 480))
            checkNavigation()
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
        @discardableResult
        private func checkGrade(_ expected: String, named name: String) -> XCUIScreenshot {
            XCTAssertTrue(grade(expected).wait(for: \.isSelected, toEqual: true, timeout: 3))
            XCTAssertEqual(grades.filter { grade($0).isSelected }, [expected])
            return attach(name)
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
        @discardableResult
        private func attach(_ name: String) -> XCUIScreenshot {
            let screenshot = window.screenshot()
            let attachment = XCTAttachment(screenshot: screenshot, quality: .original)
            attachment.name = "Desk - \(name)"
            attachment.lifetime = .keepAlways
            add(attachment)
            return screenshot
        }
    }

    @MainActor
    private extension AlbumWorkspaceUITests {
        func focusedGrades(in screenshot: XCUIScreenshot) throws -> [String] {
            // macOS XCTest has no hasFocus. Look for white along the top edge, clear of the letter.
            let bounds = window.frame
            let pixels = try XCTUnwrap(NSBitmapImageRep(data: screenshot.pngRepresentation))
            let scale = CGFloat(pixels.pixelsWide) / bounds.width
            let radius = Int(5 * scale)
            return try grades.filter { name in
                let frame = grade(name).frame
                let center = Int((frame.midX - bounds.minX) * scale)
                let top = Int((frame.minY - bounds.minY) * scale)
                for line in (top - radius) ... (top + radius) {
                    let color = try XCTUnwrap(pixels.colorAt(x: center, y: line)?.usingColorSpace(.sRGB))
                    // The selected "?" has a light gray fill, not a white outline.
                    if min(color.redComponent, color.greenComponent, color.blueComponent) > 0.94 { return true }
                }
                return false
            }
        }

        func checkHeaderBands() throws {
            let pane = tracks.frame
            let pixels = try XCTUnwrap(NSBitmapImageRep(data: tracks.screenshot().pngRepresentation))
            let scale = CGFloat(pixels.pixelsHigh) / pane.height
            var colors = Set<NSColor>()
            for name in grades {
                // Sample above the letter and clear of the scrollbar.
                let line = tracks.staticTexts[name].frame.midY - pane.minY - 12
                let samples = try [0.03, 0.5, 0.95].map { fraction in
                    let column = Int(Double(pixels.pixelsWide) * fraction)
                    return try XCTUnwrap(pixels.colorAt(x: column, y: Int(line * scale))?.usingColorSpace(.sRGB))
                }
                let center = samples[1]
                XCTAssertGreaterThan(center.brightnessComponent, 0.3, "Missing \(name) band")
                for edge in [samples[0], samples[2]] {
                    XCTAssertEqual(edge.redComponent, center.redComponent, accuracy: 0.05, name)
                    XCTAssertEqual(edge.greenComponent, center.greenComponent, accuracy: 0.05, name)
                    XCTAssertEqual(edge.blueComponent, center.blueComponent, accuracy: 0.05, name)
                }
                colors.insert(center)
            }
            XCTAssertEqual(colors.count, grades.count)
            XCTAssertLessThan(tracks.staticTexts["?"].frame.maxY, tracks.staticTexts["Pale Sound"].frame.minY)
        }
    }
#endif
