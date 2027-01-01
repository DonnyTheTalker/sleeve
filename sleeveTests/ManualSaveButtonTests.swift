@testable import sleeve
import SwiftUI
import XCTest

final class ManualSaveButtonTests: XCTestCase {
    /// Control only key status; AppKit still manages first responders and event delivery.
    private final class TestWindow: NSWindow {
        var keyForTest = false
        override var isKeyWindow: Bool { keyForTest }
    }

    @MainActor
    func testFocusedReturnActivatesSaveOnce() throws {
        let window = TestWindow(contentRect: NSRect(x: 0, y: 0, width: 240, height: 100),
                                styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer {
            window.keyForTest = false
            window.close()
        }

        var saves = 0
        let host = NSHostingView(rootView: ManualSaveButton { saves += 1 })
        host.frame = NSRect(x: 10, y: 10, width: 220, height: 40)
        let editor = NSTextView(frame: NSRect(x: 10, y: 60, width: 220, height: 30))
        let content = try XCTUnwrap(window.contentView)
        content.addSubview(editor)
        content.addSubview(host)
        content.layoutSubtreeIfNeeded()
        let button = try XCTUnwrap(saveButton(in: host))
        XCTAssertTrue(button.isEnabled)
        XCTAssertFalse(button.isHiddenOrHasHiddenAncestor)

        window.keyForTest = true
        try pressReturn(in: window, focusing: editor)
        XCTAssertEqual(saves, 0)

        window.keyForTest = false
        try pressReturn(in: window, focusing: button)
        XCTAssertEqual(saves, 0)

        window.keyForTest = true
        try pressReturn(in: window, focusing: button)
        XCTAssertEqual(saves, 1)
    }

    @MainActor
    private func pressReturn(in window: NSWindow, focusing responder: NSView) throws {
        let event = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
            isARepeat: false, keyCode: 36
        ))
        guard event.window === window else { return XCTFail("Wrong Return event target") }
        guard responder.window === window, window.makeFirstResponder(responder), window.firstResponder === responder
        else { return XCTFail("Could not focus \(type(of: responder))") }
        window.sendEvent(event)
    }

    @MainActor
    private func saveButton(in view: NSView) -> ManualSaveButton.SaveButton? {
        if let button = view as? ManualSaveButton.SaveButton { return button }
        for child in view.subviews {
            if let button = saveButton(in: child) { return button }
        }
        return nil
    }
}
