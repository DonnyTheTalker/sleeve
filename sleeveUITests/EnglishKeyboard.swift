import Carbon.HIToolbox
import XCTest

extension XCTestCase {
    @MainActor
    func useEnglishKeyboard() throws {
        let original = try KeyboardSource.current()
        guard !original.isEnglish else { return }
        let english = try KeyboardSource.englishLayout()

        addTeardownBlock { @MainActor in
            // Leave a subsequent manual layout change alone.
            guard try KeyboardSource.current().id == english.id else { return }
            try original.select()
        }
        try english.select()
    }
}

@MainActor
private struct KeyboardSource {
    private let source: TISInputSource
    let id: String

    private init?(_ source: TISInputSource) {
        guard let identifier = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) else { return nil }
        self.source = source
        id = Unmanaged<CFString>.fromOpaque(identifier).takeUnretainedValue() as String
    }

    var isEnglish: Bool {
        guard let property = TISGetInputSourceProperty(source, kTISPropertyInputSourceLanguages) else { return false }
        let languages = Unmanaged<AnyObject>.fromOpaque(property).takeUnretainedValue() as? [String]
        guard let primary = languages?.first else { return false }
        return Locale.Language(identifier: primary).languageCode == .english
    }

    static func current() throws -> Self {
        let current = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue()
        return try XCTUnwrap(current.flatMap(Self.init), "Cannot identify the active keyboard input source")
    }

    static func englishLayout() throws -> Self {
        let type = kTISPropertyInputSourceType as String
        let selectable = kTISPropertyInputSourceIsSelectCapable as String
        let filter: [String: Any] = [type: kTISTypeKeyboardLayout as String, selectable: true]
        let enabled = TISCreateInputSourceList(filter as CFDictionary, false)?.takeRetainedValue() as? [TISInputSource]
        let layouts = (enabled ?? []).compactMap(Self.init).filter(\.isEnglish)
        let preferred = layouts.first { $0.id == "com.apple.keylayout.US" }
            ?? layouts.first { $0.id == "com.apple.keylayout.ABC" }
            ?? layouts.first
        return try XCTUnwrap(preferred, "No enabled, selectable English keyboard layout found (e.g. US or ABC)")
    }

    func select() throws {
        let status = TISSelectInputSource(source)
        XCTAssertEqual(status, noErr, "Could not select keyboard input source \(id)")
        let selected = try Self.current()
        XCTAssertEqual(selected.id, id, "Keyboard input source did not switch to \(id)")
    }
}
