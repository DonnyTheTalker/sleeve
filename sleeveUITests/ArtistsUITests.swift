import AppKit
import XCTest

final class ArtistsUITests: XCTestCase {
    @MainActor private lazy var app = XCUIApplication()

    @MainActor
    override func setUp() async throws {
        continueAfterFailure = false
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES"]
        app.launchEnvironment["SLEEVE_UI_TEST"] = "artists"
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 5))
        try useEnglishKeyboard()
    }

    @MainActor
    func testFilterUsingKeyboardOnly() {
        let window = app.windows.firstMatch
        XCTAssertTrue(window.staticTexts["No artists yet"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 5))

        app.typeKey(.tab, modifierFlags: [])
        app.typeKey("a", modifierFlags: [])
        XCTAssertTrue(window.staticTexts["No matching artists"].waitForExistence(timeout: 3))
        XCTAssertEqual(window.textFields["Filter artists"].value as? String, "a")
    }

    @MainActor
    func testLaunchFilterAndClear() {
        let window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 5))
        let empty = window.staticTexts["No artists yet"]
        let count = window.staticTexts["0 artists"]
        let field = window.textFields["Filter artists"]
        let clear = window.buttons["Clear filter"]
        let noMatches = window.staticTexts["No matching artists"]

        XCTAssertTrue(empty.waitForExistence(timeout: 5))
        attach(window, named: "Artists - empty library")

        XCTAssertTrue(window.staticTexts["Artists"].exists)
        XCTAssertTrue(count.exists)
        XCTAssertTrue(field.isHittable)
        XCTAssertFalse(clear.exists)

        field.click()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 5))
        typeKeys("echo", in: app)
        XCTAssertTrue(noMatches.waitForExistence(timeout: 3))
        XCTAssertEqual(field.value as? String, "echo")
        XCTAssertFalse(empty.exists)
        XCTAssertTrue(count.exists)
        XCTAssertTrue(clear.isHittable)
        attach(window, named: "Artists - filtered")

        clear.click()
        XCTAssertTrue(empty.waitForExistence(timeout: 3))
        XCTAssertFalse(noMatches.exists)
        XCTAssertFalse(clear.exists)
    }

    @MainActor
    func testClearingScrolledFilterRestoresPromptAndKeepsFocus() throws {
        let window = app.windows.firstMatch
        let field = window.textFields["Filter artists"]
        let clear = window.buttons["Clear filter"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.click()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 5))
        attach(window, named: "Artists - focused prompt")
        let baseline = try promptProfile(field)
        let contrast = baseline.reduce(0, +)
        XCTAssertGreaterThan(contrast, baseline.count * 3, "The focused prompt must be visible")

        let longFilter = String(repeating: "w", count: 24)
        let font = NSFont.preferredFont(forTextStyle: .body)
        let textWidth = (longFilter as NSString).size(withAttributes: [.font: font]).width
        XCTAssertGreaterThan(textWidth, field.frame.width, "The query must overflow the field")

        func checkClear(_ method: String, action: () -> Void) throws -> Int {
            typeKeys(longFilter, in: app)
            XCTAssertTrue(window.staticTexts["No matching artists"].waitForExistence(timeout: 3))
            XCTAssertEqual(field.value as? String, longFilter)
            XCTAssertTrue(clear.isHittable)
            attach(window, named: "Artists - before \(method)")

            action()
            XCTAssertTrue(window.staticTexts["No artists yet"].waitForExistence(timeout: 3))
            XCTAssertFalse(clear.exists)
            attach(window, named: "Artists - after \(method)")
            XCTAssertEqual(field.value as? String, "")
            XCTAssertTrue(window.staticTexts["0 artists"].exists)
            let restored = try promptProfile(field)
            return zip(baseline, restored).reduce(0) { $0 + abs($1.0 - $1.1) }
        }

        let escapeDifference = try checkClear("Escape") { field.typeKey(.escape, modifierFlags: []) }
        let buttonDifference = try checkClear("clear button") { clear.click() }
        app.typeKey("a", modifierFlags: [])
        XCTAssertEqual(field.value as? String, "a")
        XCTAssertLessThan(
            max(escapeDifference, buttonDifference), contrast / 4,
            "Prompt changed after Escape (\(escapeDifference)) or clear button (\(buttonDifference))"
        )
    }

    @MainActor
    private func typeKeys(_ text: String, in app: XCUIApplication) {
        for key in text {
            app.typeKey(String(key), modifierFlags: [])
        }
    }

    @MainActor
    private func promptProfile(_ field: XCUIElement) throws -> [Int] {
        // Exclude the blinking caret and edges, then average vertical strips to ignore glyph smoothing.
        let screenshot = field.screenshot().image
        let image = try XCTUnwrap(screenshot.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let scale = bounds.width / field.frame.width
        let interior = bounds.insetBy(dx: 2 * scale, dy: bounds.height / 8)
        let prompt = try XCTUnwrap(image.cropping(to: interior))
        let columns = 32
        var samples = [UInt8](repeating: 0, count: columns)
        try samples.withUnsafeMutableBytes { buffer in
            let context = try XCTUnwrap(CGContext(
                data: buffer.baseAddress, width: columns, height: 1, bitsPerComponent: 8,
                bytesPerRow: columns, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
            ))
            context.interpolationQuality = .high
            context.draw(prompt, in: CGRect(x: 0, y: 0, width: columns, height: 1))
        }
        let background = try Int(XCTUnwrap(samples.min()))
        return samples.map { max(0, Int($0) - background - 3) }
    }

    @MainActor
    private func attach(_ window: XCUIElement, named name: String) {
        let attachment = XCTAttachment(screenshot: window.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
