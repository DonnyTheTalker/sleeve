import AppKit
import Carbon.HIToolbox
import XCTest

final class ArtistsUITests: XCTestCase {
    @MainActor
    func testFilterUsingKeyboardOnly() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        let window = app.windows.firstMatch
        XCTAssertTrue(window.staticTexts["No artists yet"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 5))

        app.typeKey(.tab, modifierFlags: [])
        let letter = try filterText(english: "a", russian: "я")
        app.typeKey(letter, modifierFlags: [])
        XCTAssertTrue(window.staticTexts["No matching artists"].waitForExistence(timeout: 3))
        XCTAssertEqual(window.textFields["Filter artists"].value as? String, letter)
    }

    @MainActor
    func testLaunchFilterAndClear() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()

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
        let query = try filterText(english: "echo", russian: "нота")
        typeKeys(query, in: app)
        XCTAssertTrue(noMatches.waitForExistence(timeout: 3))
        XCTAssertEqual(field.value as? String, query)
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
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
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

        func checkClear(_ method: String, action: () -> Void) throws -> Int {
            let longFilter = try overflowingFilter(for: field)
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
        let letter = try filterText(english: "a", russian: "я")
        app.typeKey(letter, modifierFlags: [])
        XCTAssertEqual(field.value as? String, letter)
        XCTAssertLessThan(
            max(escapeDifference, buttonDifference), contrast / 4,
            "Prompt changed after Escape (\(escapeDifference)) or clear button (\(buttonDifference))"
        )
    }

    @MainActor
    private func filterText(english: String, russian: String) throws -> String {
        let source = try XCTUnwrap(
            TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(), "No active keyboard input source"
        )
        return try withExtendedLifetime(source) {
            let property = try XCTUnwrap(
                TISGetInputSourceProperty(source, kTISPropertyInputSourceLanguages), "Missing input languages"
            )
            // TIS lends a language array owned by the source, with its intended language first.
            let languages = Unmanaged<AnyObject>.fromOpaque(property).takeUnretainedValue() as? [String]
            let primary = try XCTUnwrap(languages?.first, "Missing keyboard input source language")
            let language = Locale.Language(identifier: primary).languageCode
            let texts: [Locale.LanguageCode: String] = [.english: english, .russian: russian]
            return try XCTUnwrap(
                language.flatMap { texts[$0] },
                "Expected an English or Russian keyboard input source, got '\(primary)'"
            )
        }
    }

    @MainActor
    private func overflowingFilter(for field: XCUIElement) throws -> String {
        let letter = try filterText(english: "w", russian: "ш")
        let longFilter = String(repeating: letter, count: 24)
        let font = NSFont.preferredFont(forTextStyle: .body)
        let textWidth = (longFilter as NSString).size(withAttributes: [.font: font]).width
        XCTAssertGreaterThan(textWidth, field.frame.width, "The query must overflow the field")
        return longFilter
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
